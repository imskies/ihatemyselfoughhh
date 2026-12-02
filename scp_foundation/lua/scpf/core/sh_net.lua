--[[----------------------------------------------------------------------------
    SCPF | core.net -- one registry for every network message
    ----------------------------------------------------------------------------
    Every message is declared with a direction, an optional field schema and a
    handler. That buys us four things a pile of net.Receive calls never has:

      1. Every network string is registered in one place, server-side, before a
         client can send it.
      2. Client input is validated against a declared schema: types, integer-ness,
         ranges, string lengths, enum membership, array sizes. Unknown keys are
         rejected, so a client cannot smuggle extra data past a handler.
      3. Per-player rate limiting lives in the transport rather than in each
         handler, so a new handler cannot forget it.
      4. A handler that throws is caught and logged; it cannot kill the net
         callback chain.

    `Net.ValidateFields` is pure so the offline tests exercise exactly the code
    that runs on the server.
-----------------------------------------------------------------------------]]

if SCPF and SCPF.Net then return end

_G.SCPF = _G.SCPF or {}

local Util = SCPF.Util
local log = SCPF.Log.Child("net")

local Net = {}
SCPF.Net = Net

Net.Messages = {}
Net.Buckets = {}          -- [player] -> [messageId] -> { tokens, last }
Net.Violations = {}       -- [player] -> { count, lastLog }
Net.Enabled = true
Net.Prefix = "scpf."
Net.MaxPayloadKeys = 48
Net.MaxPayloadBytes = 8192
Net.DefaultRate = { limit = 8, window = 2 }

local VALID_DIRECTIONS = { c2s = true, s2c = true, both = true }
local VALID_FIELD_TYPES = { number = true, string = true, boolean = true, list = true }

--------------------------------------------------------------------------
-- Schema validation (pure)
--------------------------------------------------------------------------

--- @param spec table
--- @param value any
--- @param name string
--- @return boolean ok, any coerced, string|nil err
local function validateValue(spec, value, name)
	local valueType = spec.type or "string"

	if valueType == "number" then
		if not Util.IsFiniteNumber(value) then return false, nil, name .. ": expected a number" end
		if spec.int and value % 1 ~= 0 then return false, nil, name .. ": expected a whole number" end
		if spec.min and value < spec.min then return false, nil, name .. ": below minimum" end
		if spec.max and value > spec.max then return false, nil, name .. ": above maximum" end
		return true, value, nil
	end

	if valueType == "boolean" then
		if type(value) ~= "boolean" then return false, nil, name .. ": expected a boolean" end
		return true, value, nil
	end

	if valueType == "string" then
		if type(value) ~= "string" then return false, nil, name .. ": expected a string" end
		local maxLen = spec.maxLen or 128
		if #value > maxLen then return false, nil, name .. ": too long" end
		if value:find("%z") then return false, nil, name .. ": invalid character" end
		if spec.enum then
			local values = spec.enum
			if type(values) == "function" then values = values() end
			local found = false
			for i = 1, #values do
				if values[i] == value then found = true break end
			end
			if not found then return false, nil, name .. ": not an allowed value" end
		end
		if spec.pattern and not value:match(spec.pattern) then
			return false, nil, name .. ": invalid format"
		end
		if spec.sanitize then value = Util.SanitizeString(value, maxLen) end
		return true, value, nil
	end

	if valueType == "list" then
		if type(value) ~= "table" or not Util.IsArray(value) then
			return false, nil, name .. ": expected an array"
		end
		local maxItems = spec.maxItems or 32
		if #value > maxItems then return false, nil, name .. ": too many items" end
		local itemSpec = spec.item or { type = "string", maxLen = 64 }
		local out = {}
		for i = 1, #value do
			local ok, item, err = validateValue(itemSpec, value[i], name .. "[" .. i .. "]")
			if not ok then return false, nil, err end
			out[i] = item
		end
		return true, out, nil
	end

	return false, nil, name .. ": unsupported field type"
end

--- Validates a payload against a field schema. Pure, allocation-bounded, and
--- the single place client input is trusted.
--- @param fields table schema
--- @param payload any
--- @return boolean ok, table|nil clean, string|nil err
function Net.ValidateFields(fields, payload)
	if type(fields) ~= "table" then return false, nil, "no schema" end
	if payload == nil then payload = {} end
	if type(payload) ~= "table" then return false, nil, "payload must be a table" end

	local keyCount = 0
	for key in pairs(payload) do
		keyCount = keyCount + 1
		if keyCount > Net.MaxPayloadKeys then return false, nil, "payload has too many keys" end
		if type(key) ~= "string" then return false, nil, "payload keys must be strings" end
		if fields[key] == nil then return false, nil, "unexpected field " .. key end
	end

	local clean = {}
	for name, spec in pairs(fields) do
		local value = payload[name]
		if value == nil then
			if spec.required then return false, nil, "missing required field " .. name end
			clean[name] = spec.default
		else
			local ok, coerced, err = validateValue(spec, value, name)
			if not ok then return false, nil, err end
			clean[name] = coerced
		end
	end
	return true, clean, nil
end

--- Effective payload ceiling. The config value is read lazily so the operator
--- can raise or lower it without touching code, and so the constant above stays
--- a safe fallback if the config module is unavailable.
--- @return number bytes
function Net.GetMaxPayloadBytes()
	local configured = SCPF.Config and SCPF.Config.Get and SCPF.Config.Get("scpf.net.max_payload_bytes")
	if type(configured) == "number" then Net.MaxPayloadBytes = configured end
	return Net.MaxPayloadBytes
end

--- Rough serialised size guard. We do not know the exact net encoding, so this
--- is deliberately conservative: it bounds string bytes, key count and nesting.
--- @param payload table
--- @return number bytes
function Net.EstimateSize(payload)
	local bytes = 0
	local function walk(value, depth)
		if depth > 4 then return end
		local valueType = type(value)
		if valueType == "string" then
			bytes = bytes + #value
		elseif valueType == "number" or valueType == "boolean" then
			bytes = bytes + 8
		elseif valueType == "table" then
			for key, nested in pairs(value) do
				bytes = bytes + 8
				if type(key) == "string" then bytes = bytes + #key end
				walk(nested, depth + 1)
			end
		end
	end
	walk(payload, 1)
	return bytes
end

--------------------------------------------------------------------------
-- Registration
--------------------------------------------------------------------------

--- @param id string
--- @param def table
--- @return boolean ok, string|nil err
function Net.Register(id, def)
	if type(id) ~= "string" or not Util.IsIdentifier(id) then
		return false, "network id must be a dotted identifier"
	end
	if id:sub(1, #Net.Prefix) ~= Net.Prefix then
		return false, ("network id %q must start with %q"):format(id, Net.Prefix)
	end
	if Net.Messages[id] then
		return false, ("network id %q registered twice"):format(id)
	end
	if type(def) ~= "table" then return false, "definition must be a table" end

	local direction = def.direction or "s2c"
	if not VALID_DIRECTIONS[direction] then
		return false, ("%s: invalid direction %q"):format(id, tostring(direction))
	end

	local schema = def.fields
	if schema ~= nil then
		if type(schema) ~= "table" then return false, id .. ": fields must be a table" end
		for name, spec in pairs(schema) do
			if type(name) ~= "string" or #name > 48 or not name:match("^[%a_][%w_]*$") then
				return false, id .. ": invalid field name"
			end
			if type(spec) ~= "table" or not VALID_FIELD_TYPES[spec.type or "string"] then
				return false, id .. ": invalid field spec for " .. name
			end
		end
	end

	local allowC2S = direction == "c2s" or direction == "both"

	if SERVER and allowC2S and type(def.handler) ~= "function" then
		return false, id .. ": a client-to-server message needs a handler"
	end
	if CLIENT and direction ~= "c2s" and type(def.onReceive) ~= "function" then
		return false, id .. ": a server-to-client message needs an onReceive"
	end

	local record = {
		id = id,
		direction = direction,
		fields = schema,
		handler = def.handler,
		onReceive = def.onReceive,
		rate = def.rate,
		description = def.description or "",
	}
	Net.Messages[id] = record

	if SERVER then
		util.AddNetworkString(id)
	end

	Net.InstallReceiver(record)
	return true, nil
end

--- Installs the transport callback for a message in the realm that receives it.
--- @param record table
function Net.InstallReceiver(record)
	if SERVER and (record.direction == "c2s" or record.direction == "both") then
		net.Receive(record.id, function(_, ply)
			Net.DispatchServer(record, ply)
		end)
	elseif CLIENT and (record.direction == "s2c" or record.direction == "both") then
		net.Receive(record.id, function()
			local payload = {}
			if record.fields then
				local ok, read = pcall(net.ReadTable)
				payload = ok and read or {}
			end
			local ok, clean, err = Net.ValidateFields(record.fields or {}, payload)
			if not ok then
				log.Warn("dropped inbound %s: %s", record.id, tostring(err))
				return
			end
			local success, handlerErr = pcall(record.onReceive, clean)
			if not success then
				log.Error("%s client handler failed: %s", record.id, tostring(handlerErr))
			end
		end)
	end
end

--------------------------------------------------------------------------
-- Rate limiting (server)
--------------------------------------------------------------------------

--- Token bucket, one per player per message. Returns true when the message may
--- proceed. A window of <= 0 disables limiting for that message.
--- @param ply Player
--- @param record table
--- @return boolean allowed
function Net.CheckRate(ply, record)
	if not Net.Enabled then return true end
	if not IsValid(ply) then return false end

	local rate = record.rate or Net.DefaultRate
	local limit = tonumber(rate.limit) or Net.DefaultRate.limit
	local window = tonumber(rate.window) or Net.DefaultRate.window
	if limit <= 0 or window <= 0 then return true end

	local now = Util.Now()
	local buckets = Net.Buckets[ply]
	if not buckets then
		buckets = {}
		Net.Buckets[ply] = buckets
	end

	local bucket = buckets[record.id]
	if not bucket or now - bucket.last >= window then
		bucket = { tokens = limit, last = now }
		buckets[record.id] = bucket
	end

	-- Refill proportionally to elapsed time inside the window.
	local elapsed = now - bucket.last
	if elapsed > 0 then
		bucket.tokens = math.min(limit, bucket.tokens + (elapsed / window) * limit)
		bucket.last = now
	end

	if bucket.tokens < 1 then
		return false
	end
	bucket.tokens = bucket.tokens - 1
	return true
end

--- Records a rejected message and logs at most once every few seconds per
--- player, so a malicious client cannot turn the log into a denial of service.
--- @param ply Player
--- @param id string
--- @param reason string
function Net.RecordViolation(ply, id, reason)
	local record = Net.Violations[ply]
	if not record then
		record = { count = 0, lastLog = 0 }
		Net.Violations[ply] = record
	end
	record.count = record.count + 1

	local now = Util.Now()
	if now - record.lastLog > 5 then
		record.lastLog = now
		log.Warn("rejected %s from %s: %s (total %d)",
			id, Util.PlayerName(ply), tostring(reason), record.count)
	end

	if hook and hook.Run then
		hook.Run("SCPF.NetViolation", ply, id, reason)
	end
end

--- Server-side dispatch: validate, rate-limit, then call the handler safely.
--- @param record table
--- @param ply Player
function Net.DispatchServer(record, ply)
	if not IsValid(ply) or not ply:IsPlayer() then return end

	local payload = {}
	if record.fields then
		local okRead, read = pcall(net.ReadTable)
		if not okRead then
			Net.RecordViolation(ply, record.id, "unreadable payload")
			return
		end
		payload = read or {}
	end

	local ok, clean, err = Net.ValidateFields(record.fields or {}, payload)
	if not ok then
		Net.RecordViolation(ply, record.id, err)
		return
	end

	if Net.EstimateSize(clean) > Net.GetMaxPayloadBytes() then
		Net.RecordViolation(ply, record.id, "payload too large")
		return
	end

	if not Net.CheckRate(ply, record) then
		Net.RecordViolation(ply, record.id, "rate limited")
		return
	end

	local success, handlerErr = pcall(record.handler, ply, clean)
	if not success then
		log.Error("%s handler failed: %s", record.id, tostring(handlerErr))
	end
end

--------------------------------------------------------------------------
-- Sending
--------------------------------------------------------------------------

--- Sends a registered message.
--- Server: target may be a player, a table of players, or nil to broadcast.
--- Client: target is ignored and the message goes to the server.
--- @param id string
--- @param target Player|table|nil
--- @param payload table|nil
--- @return boolean ok, string|nil err
function Net.Send(id, target, payload)
	local record = Net.Messages[id]

	if not record and CLIENT then
		-- Client-to-server schemas live in server files, so the client is not sent
		-- them and cannot know the id. Permit the send (the server validates every
		-- field against its own schema) but make a typo visible once per id.
		if type(payload) ~= "table" and payload ~= nil then
			return false, "payload must be a table"
		end
		if Net.EstimateSize(payload or {}) > Net.GetMaxPayloadBytes() then
			return false, "payload too large"
		end
		Net.Unregistered = Net.Unregistered or {}
		if not Net.Unregistered[id] then
			Net.Unregistered[id] = true
			log.Debug("sending %q without a local schema (server validates it)", tostring(id))
		end
		net.Start(id)
		if payload ~= nil then net.WriteTable(payload) end
		net.SendToServer()
		return true
	end

	if not record then return false, ("unregistered network id %q"):format(tostring(id)) end

	if record.fields then
		local ok, clean, err = Net.ValidateFields(record.fields, payload or {})
		if not ok then
			-- A malformed outbound payload is a framework bug, not client input.
			log.Error("refusing to send %s: %s", id, tostring(err))
			return false, err
		end
		payload = clean
	end

	if Net.EstimateSize(payload or {}) > Net.GetMaxPayloadBytes() then
		log.Error("refusing to send %s: payload too large", id)
		return false, "payload too large"
	end

	net.Start(id)
	if record.fields then
		net.WriteTable(payload or {})
	end

	if CLIENT then
		net.SendToServer()
		return true
	end

	if target == nil then
		net.Broadcast()
	else
		net.Send(target)
	end
	return true
end

--- Convenience for the common case of sending to one player.
--- @param id string
--- @param ply Player
--- @param payload table|nil
--- @return boolean ok, string|nil err
function Net.SendTo(id, ply, payload)
	if not IsValid(ply) then return false, "invalid player" end
	return Net.Send(id, ply, payload)
end

--- Drops per-player state. Called on disconnect so buckets cannot leak.
--- @param ply Player
function Net.Clear(ply)
	Net.Buckets[ply] = nil
	Net.Violations[ply] = nil
end

--- @return table array of registered ids, sorted
function Net.GetRegistered()
	local out = {}
	for id in pairs(Net.Messages) do out[#out + 1] = id end
	table.sort(out)
	return out
end

if SERVER then
	hook.Add("PlayerDisconnected", "SCPF.Net.Cleanup", function(ply)
		Net.Clear(ply)
	end)
end

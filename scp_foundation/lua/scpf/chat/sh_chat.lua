--[[----------------------------------------------------------------------------
    SCPF | chat.shared -- channel model
    ----------------------------------------------------------------------------
    Channels are DATA, not if-chains. The server decides who hears a line; the
    client only renders what it is sent. Every function here that can be pure is
    pure, so the routing rules are testable without a running server.

    Evidence for the channel set comes from the reference: DarkRP supplies
    local/OOC chat and `darkrp_modules/looc_cmd` adds local OOC, while Atlas
    staff used SAM for announcements. The old framework had no department or
    command radio at all despite having departments, which is why researchers
    coordinated over third-party voice instead of in-game.
-----------------------------------------------------------------------------]]

if SCPF and SCPF.Chat then return end

_G.SCPF = _G.SCPF or {}

local Chat = {}
SCPF.Chat = Chat

Chat.Channels = {}
Chat.Order = {}
Chat.Aliases = {}
Chat.MaxLength = 200

--- Registers a channel. Called at file scope by the table below, and available
--- to other modules that want to add one (e.g. a future comms module).
--- @param def table
--- @return boolean ok, string|nil err
function Chat.RegisterChannel(def)
	if type(def) ~= "table" then return false, "channel must be a table" end
	if type(def.id) ~= "string" or def.id == "" then return false, "channel needs an id" end
	if Chat.Channels[def.id] then return false, "duplicate channel " .. def.id end
	if type(def.name) ~= "string" then return false, "channel needs a name" end
	if type(def.kind) ~= "string" then return false, "channel needs a kind" end

	local colour = def.colour or { 255, 255, 255 }
	if type(colour) ~= "table" or #colour < 3 then
		return false, "channel " .. def.id .. " has an invalid colour"
	end

	local channel = {
		id = def.id,
		name = def.name,
		-- tag shown in front of the message, e.g. "[OOC]"
		tag = def.tag or "",
		-- "proximity" | "local_ooc" | "global" | "department" | "staff"
		kind = def.kind,
		-- nil prefix means "the default channel", reachable without a command
		prefix = def.prefix,
		aliases = def.aliases or {},
		colour = { colour[1], colour[2], colour[3] },
		-- permission required to SPEAK (reading follows the audience rule)
		permission = def.permission,
		-- config key holding the radius, for proximity/local_ooc kinds
		radiusConfig = def.radiusConfig,
		radiusFallback = def.radiusFallback or 500,
		-- per-player seconds between lines; 0 disables
		cooldown = def.cooldown or 1,
		-- dead speakers may use it
		allowDead = def.allowDead == true,
		-- dead recipients hear it
		deadHear = def.deadHear == true,
		-- formatted as an emote ("* Name waves")
		emote = def.emote == true,
		-- never echoed back to the speaker by the client renderer
		noEcho = def.noEcho == true,
		order = def.order or (#Chat.Order + 1),
	}

	Chat.Channels[channel.id] = channel
	Chat.Order[#Chat.Order + 1] = channel.id

	for _, alias in ipairs(channel.aliases) do
		Chat.Aliases[alias:lower()] = channel.id
	end
	if channel.prefix then
		Chat.Aliases[channel.prefix:lower()] = channel.id
	end

	return true
end

--------------------------------------------------------------------------
-- Channel table
--------------------------------------------------------------------------

-- Longest aliases first when resolving, so "/lo" never matches "/l".
Chat.RegisterChannel {
	id = "ic", name = "Local", tag = "", kind = "proximity",
	colour = { 235, 235, 235 }, prefix = nil, aliases = { "/ic" },
	radiusConfig = "scpf.chat.ic_radius", radiusFallback = 500,
	cooldown = 0.8, order = 10,
}

Chat.RegisterChannel {
	id = "me", name = "Emote", tag = "", kind = "proximity", emote = true,
	colour = { 200, 200, 255 }, prefix = "/me",
	radiusConfig = "scpf.chat.ic_radius", radiusFallback = 500,
	cooldown = 1, order = 20,
}

Chat.RegisterChannel {
	id = "lo", name = "Local OOC", tag = "[LOOC]", kind = "local_ooc",
	colour = { 160, 200, 255 }, prefix = "/lo", aliases = { "/l" },
	radiusConfig = "scpf.chat.local_radius", radiusFallback = 1000,
	cooldown = 1.5, deadHear = true, order = 30,
}

Chat.RegisterChannel {
	id = "ooc", name = "OOC", tag = "[OOC]", kind = "global",
	colour = { 140, 200, 140 }, prefix = "/ooc", aliases = { "/o" },
	cooldown = 3, deadHear = true, order = 40,
}

Chat.RegisterChannel {
	id = "dept", name = "Department", tag = "[DEPT]", kind = "department",
	colour = { 255, 210, 120 }, prefix = "/d", aliases = { "/dept" },
	cooldown = 1.5, order = 50,
}

Chat.RegisterChannel {
	id = "radio", name = "Command Radio", tag = "[RADIO]", kind = "department",
	colour = { 255, 170, 90 }, prefix = "/r", aliases = { "/radio" },
	permission = "scpf.chat.radio", cooldown = 1.5, order = 60,
}

Chat.RegisterChannel {
	id = "staff", name = "Staff", tag = "[STAFF]", kind = "staff",
	colour = { 255, 110, 110 }, prefix = "/a", aliases = { "/admin" },
	permission = "scpf.staff.chat", cooldown = 0.5, deadHear = true, order = 70,
}

--------------------------------------------------------------------------
-- Pure helpers
--------------------------------------------------------------------------

--- @param value any
--- @return string
local function trim(value)
	return tostring(value or ""):gsub("^%s+", ""):gsub("%s+$", "")
end

--- Resolves what the player typed into a channel id plus a body.
--- Returns nil for an unknown slash command so other addons (DarkRP's /advert,
--- SAM's /report, ...) still get their turn.
--- @param text string
--- @return string|nil channelId, string|nil body, string|nil err
function Chat.ResolveChannel(text)
	if type(text) ~= "string" then return nil, nil, "message must be text" end

	local original = trim(text)
	if original == "" then return nil, nil, "empty message" end

	if original:sub(1, 1) ~= "/" then
		return "ic", original, nil
	end

	-- Split "prefix rest" without patterns so a message body can contain any
	-- character at all.
	local space = original:find(" ", 1, true)
	local token = space and original:sub(1, space - 1) or original
	local rest = space and trim(original:sub(space + 1)) or ""

	local channelId = Chat.Aliases[token:lower()]
	if not channelId then
		return nil, nil, "unknown command " .. token
	end

	if rest == "" then
		return channelId, "", "empty message"
	end

	return channelId, rest, nil
end

--- Length and whitespace rules for a chat body. Applied AFTER the channel
--- prefix is stripped, so the prefix never eats into the player's budget.
--- @param body string
--- @param maxLen number|nil
--- @return boolean ok, string|nil clean, string|nil err
function Chat.Clean(body, maxLen)
	if type(body) ~= "string" then return false, nil, "message must be text" end

	local clean = tostring(body)
	clean = clean:gsub("[%z\1-\31\127]", "")
	clean = clean:gsub("%s+", " ")
	clean = clean:gsub("^%s+", ""):gsub("%s+$", "")

	maxLen = maxLen or Chat.MaxLength
	if clean == "" then return false, nil, "empty message" end
	if #clean > maxLen then
		clean = clean:sub(1, maxLen)
	end

	return true, clean, nil
end

--- Squared distance between two positions. Accepts Vector or {x,y,z}.
--- @param a any
--- @param b any
--- @return number
function Chat.DistanceSq(a, b)
	if type(a) ~= "table" or type(b) ~= "table" then return math.huge end
	local ax, ay, az = a.x or a[1], a.y or a[2], a.z or a[3]
	local bx, by, bz = b.x or b[1], b.y or b[2], b.z or b[3]
	if not (ax and ay and az and bx and by and bz) then return math.huge end
	local dx, dy, dz = ax - bx, ay - by, az - bz
	return dx * dx + dy * dy + dz * dz
end

--- Radius for a channel, read from config with a safe fallback.
--- @param channel table
--- @return number
function Chat.Radius(channel)
	if not channel.radiusConfig then return 0 end
	local configured
	if SCPF.Config and SCPF.Config.Get then
		configured = SCPF.Config.Get(channel.radiusConfig)
	end
	if type(configured) ~= "number" or configured ~= configured then
		return channel.radiusFallback
	end
	return configured
end

--- Pure audience filter.
---
--- `speaker` and every recipient are RECORDS, not live players:
---   { ply=any, pos=Vector|{x,y,z}, alive=boolean, department=string|nil,
---     canStaff=boolean }
--- Keeping it record-based is what makes the routing rules unit-testable.
---
--- @param channelId string
--- @param speaker table
--- @param recipients table array of records
--- @return table array of records
function Chat.FilterAudience(channelId, speaker, recipients)
	local channel = Chat.Channels[channelId]
	if not channel then return {} end
	if type(recipients) ~= "table" then return {} end

	local out = {}
	local radiusSq = Chat.Radius(channel)
	radiusSq = radiusSq * radiusSq

	for i = 1, #recipients do
		local recipient = recipients[i]
		local include = false

		if type(recipient) == "table" and recipient.ply ~= nil then
			local aliveOk = recipient.alive ~= false or channel.deadHear

			if channel.kind == "global" then
				include = aliveOk or channel.deadHear
			elseif channel.kind == "staff" then
				include = recipient.canStaff == true and aliveOk
			elseif channel.kind == "department" then
				include = aliveOk
					and speaker.department ~= nil
					and recipient.department == speaker.department
			elseif channel.kind == "proximity" or channel.kind == "local_ooc" then
				include = aliveOk
					and Chat.DistanceSq(speaker.pos, recipient.pos) <= radiusSq
			end
		end

		if include then out[#out + 1] = recipient end
	end

	return out
end

--- Token-bucket check. `state` is a mutable table owned by the caller
--- ({ tokens, last }), so buckets can be per player per channel and cleared on
--- disconnect.
--- @param state table
--- @param now number
--- @param limit number
--- @param window number
--- @return boolean allowed, number retryAfterSeconds
function Chat.AllowRate(state, now, limit, window)
	if type(state) ~= "table" then return false, 0 end
	limit = math.max(1, math.floor(tonumber(limit) or 1))
	window = math.max(0.1, tonumber(window) or 1)

	if state.tokens == nil or state.last == nil then
		state.tokens = limit
		state.last = now
	end

	local elapsed = now - state.last
	if elapsed > 0 then
		state.tokens = math.min(limit, state.tokens + (elapsed / window) * limit)
		state.last = now
	end

	if state.tokens >= 1 then
		state.tokens = state.tokens - 1
		return true, 0
	end

	local missing = 1 - state.tokens
	local retry = (missing / limit) * window
	return false, retry
end

--- Builds the structured line the client renders. Pure.
--- @param channelId string
--- @param speakerName string
--- @param body string
--- @param opts table|nil { self=boolean, staff=boolean }
--- @return table
function Chat.BuildLine(channelId, speakerName, body, opts)
	local channel = Chat.Channels[channelId] or Chat.Channels.ic
	opts = opts or {}

	return {
		channel = channel.id,
		tag = channel.tag,
		name = tostring(speakerName or "Unknown"),
		text = tostring(body or ""),
		colour = { channel.colour[1], channel.colour[2], channel.colour[3] },
		emote = channel.emote == true,
		self = opts.self == true,
		staff = channel.id == "staff",
		stamp = os.time(),
	}
end

--- Converts a line into the colour/string argument list `chat.AddText` wants.
--- Kept pure so the client renderer has no formatting logic worth testing.
--- @param line table
--- @param ColorFn function|nil
--- @return table args
function Chat.BuildRenderArgs(line, ColorFn)
	local out = {}
	local colour = line.colour or { 255, 255, 255 }
	local function colourOf(r, g, b)
		if ColorFn then return ColorFn(r, g, b) end
		return { r, g, b }
	end

	if line.tag and line.tag ~= "" then
		out[#out + 1] = colourOf(colour[1], colour[2], colour[3])
		out[#out + 1] = line.tag .. " "
	end

	out[#out + 1] = colourOf(220, 220, 220)
	if line.emote then
		out[#out + 1] = "* " .. tostring(line.name)
	else
		out[#out + 1] = tostring(line.name)
	end
	out[#out + 1] = colourOf(160, 160, 160)
	out[#out + 1] = ": "
	out[#out + 1] = colourOf(240, 240, 240)
	out[#out + 1] = tostring(line.text)

	return out
end

--- Shared payload schema for `scpf.chat.line`, so server and client cannot
--- drift. Field names are part of the protocol.
Chat.LineFields = {
	channel = { type = "string", maxLen = 16, required = true, sanitize = false },
	tag = { type = "string", maxLen = 16, sanitize = false },
	name = { type = "string", maxLen = 64, required = true },
	text = { type = "string", maxLen = 512, required = true },
	emote = { type = "boolean" },
	staff = { type = "boolean" },
	-- colour is sent as three numbers rather than a table so the schema stays flat
	r = { type = "number", int = true, min = 0, max = 255 },
	g = { type = "number", int = true, min = 0, max = 255 },
	b = { type = "number", int = true, min = 0, max = 255 },
}

--- Splits BuildLine's nested colour into the flat network payload.
--- @param line table
--- @return table
function Chat.ToPayload(line)
	local colour = line.colour or { 255, 255, 255 }
	return {
		channel = line.channel,
		tag = line.tag or "",
		name = line.name,
		text = line.text,
		emote = line.emote == true,
		staff = line.staff == true,
		r = colour[1] or 255,
		g = colour[2] or 255,
		b = colour[3] or 255,
	}
end

--- Rebuilds a line from the validated network payload.
--- @param payload table
--- @return table
function Chat.FromPayload(payload)
	return {
		channel = payload.channel,
		tag = payload.tag or "",
		name = payload.name,
		text = payload.text,
		emote = payload.emote == true,
		staff = payload.staff == true,
		colour = { payload.r or 255, payload.g or 255, payload.b or 255 },
	}
end

--------------------------------------------------------------------------
-- Network registration
--------------------------------------------------------------------------

-- Registered in the SHARED file so both realms know the schema: the server
-- needs it to send, the client needs it to install a receiver. Registering it
-- in sv_chat.lua would leave the client with no handler at all.
--
-- Handlers are resolved at call time (`SCPF.Chat.Render`) because the client
-- renderer loads later than this file.
if SCPF.Net and SCPF.Net.Register then
	SCPF.Net.Register("scpf.chat.line", {
		direction = "s2c",
		fields = Chat.LineFields,
		onReceive = function(payload)
			if SCPF.Chat.Render then SCPF.Chat.Render(Chat.FromPayload(payload)) end
		end,
	})

	SCPF.Net.Register("scpf.chat.notice", {
		direction = "s2c",
		fields = {
			text = { type = "string", maxLen = 160, required = true },
		},
		onReceive = function(payload)
			if SCPF.Chat.Notify then SCPF.Chat.Notify(payload.text) end
		end,
	})
else
	-- Loading order guard: chat.shared must come after core.net. If a future
	-- manifest edit breaks that, say so loudly instead of sending into nil.
	SCPF.Chat.RegistrationError = "core.net not loaded before chat.shared"
end

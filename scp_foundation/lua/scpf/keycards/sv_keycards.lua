--[[----------------------------------------------------------------------------
    SCPF | keycards.server -- keypads, PINs and the one access decision
    ----------------------------------------------------------------------------
    A keypad can be configured with two independent restrictions and one PIN:

      * a required keycard level (1..6; 0 means no level restriction),
      * an access group that the player's role already grants,
      * a 4-digit PIN entered through the prompt.

    A group-only pad is group/PIN only -- it is a restriction, not a formality,
    so a carried card does not bypass it. A pad with both a level and a group
    opens on either a matching card or the group. The client never decides any
    of them: the entity asks this module, this module asks the role registry and
    the player's carried SWEPs, and only then is the linked door fired. PIN
    attempts are per player and per keypad, with a cooldown and a lockout, so the
    classic "spam four digits" bypass is gone.

    Codes live in a server-side table, not in an NW var: a client can read every
    NW var, which is exactly how the reference leaked PINs.
-----------------------------------------------------------------------------]]

if not SERVER then return end
if SCPF and SCPF.Keycards and SCPF.Keycards.Booted then return end

_G.SCPF = _G.SCPF or {}
local Keycards = SCPF.Keycards
if not Keycards or not Keycards.CanUse then return end

local log = SCPF.Log.Child("keycards")

local function cfg(id, fallback)
	if SCPF.Config and SCPF.Config.GetOr then return SCPF.Config.GetOr(id, fallback) end
	return fallback
end

local function number(id, fallback)
	local value = tonumber(cfg(id, fallback))
	if not value or value ~= value then return fallback end
	return value
end

Keycards.Booted = true
Keycards.Required = Keycards.Required or {}
Keycards.Groups = Keycards.Groups or {}
Keycards.Codes = Keycards.Codes or {}
Keycards.Attempts = Keycards.Attempts or {}

local PIN_COOLDOWN = 2
local PIN_ATTEMPTS = 3
local PIN_LOCKOUT = 30

local VALID_LEVEL = {}
for level = 0, Keycards.MaxRequired do VALID_LEVEL[level] = true end

local function audit(ply, action, target, detail)
	if SCPF.Audit and SCPF.Audit.Write then
		SCPF.Audit.Write(ply, action, target, detail)
	end
end

local function notice(ply, text)
	if not IsValid(ply) then return end
	if SCPF.Net and SCPF.Net.Send and SCPF.Net.Messages and SCPF.Net.Messages["scpf.chat.notice"] then
		SCPF.Net.Send("scpf.chat.notice", ply, { text = tostring(text) })
	else
		ply:PrintMessage(HUD_PRINTCENTER, tostring(text))
	end
end

local function validEntity(ent)
	return IsValid(ent) and ent:GetClass() == "scpf_keypad"
end

--------------------------------------------------------------------------
-- Persistence (position-keyed, because entity indices change every map load)
--------------------------------------------------------------------------

local KEYPADS_FILE = "scpf/keypads.json"
Keycards.ShuttingDown = false
Keycards.BulkRemoving = false
-- Entity indices are stable within one map load but may be reused after a map
-- change. Records carry this generation so an old index cannot match a new
-- map's keypad and delete a valid record during shutdown.
Keycards.SessionToken = Keycards.SessionToken or tostring({})
Keycards.MapSerial = Keycards.MapSerial or 0
Keycards.Generation = Keycards.SessionToken .. ":" .. tostring(Keycards.MapSerial)
-- Last known position of every keypad we have loaded or saved. EntityRemoved
-- compares this before it disappears, so a move made immediately before a
-- shutdown still tombstones the old position even when ShutDown later sees no
-- entities at all.
Keycards.Tracked = Keycards.Tracked or {}
-- A failed EntityRemoved write is retried on the next save. Keeping the
-- tombstone in memory stops a deleted pad from being recreated meanwhile.
Keycards.PendingTombstones = Keycards.PendingTombstones or {}

local function mapName()
	if type(game) == "table" and type(game.GetMap) == "function" then
		local ok, name = pcall(game.GetMap)
		if ok and type(name) == "string" then return name end
	end
	return ""
end

local function canPersist()
	return type(file) == "table" and type(file.Write) == "function"
		and type(file.Read) == "function" and type(file.Exists) == "function"
end

local function encode(value)
	if type(util) ~= "table" or type(util.TableToJSON) ~= "function" then return nil end
	local ok, json = pcall(util.TableToJSON, value, false)
	if ok and type(json) == "string" then return json end
	return nil
end

local function decode(text)
	if type(text) ~= "string" or text == "" then return nil end
	if type(util) ~= "table" or type(util.JSONToTable) ~= "function" then return nil end
	local ok, value = pcall(util.JSONToTable, text)
	if ok and type(value) == "table" then return value end
	return nil
end

--- @param ent Entity
--- @return string
local function positionKey(ent)
	local position = ent:GetPos()
	return ("%d,%d,%d"):format(math.floor(position.x), math.floor(position.y), math.floor(position.z))
end

local function recordKey(recordMap, position)
	return tostring(recordMap or "") .. "|" .. tostring(position or "")
end

--- Reads every stored record, keyed by map+position. Keeping records from other
--- maps is what lets a server switch maps without losing their keypads; loading
--- filters by the current map below.
--- @return table<string, table>|nil records, string|nil error
local function readRecords()
	if not canPersist() then return nil, "file library unavailable" end
	if not file.Exists(KEYPADS_FILE) then return {} end
	local ok, text = pcall(file.Read, KEYPADS_FILE)
	if not ok or type(text) ~= "string" then return nil, "read failed" end
	local list = decode(text)
	if type(list) ~= "table" then return nil, "parse failed" end

	local records = {}
	for i = 1, #list do
		local record = list[i]
		if type(record) == "table" then
			records[recordKey(record.map, record.pos)] = record
		end
	end
	return records
end

--- @param records table<string, table>
--- @param force boolean|nil
--- @return boolean
local function writeRecords(records, force)
	local list = {}
	for _, record in pairs(records) do list[#list + 1] = record end
	table.sort(list, function(a, b)
		return recordKey(a.map, a.pos) < recordKey(b.map, b.pos)
	end)

	-- Callers pass force=true when an empty set is an observed clear or an
	-- explicit tombstone. An unforced empty save is refused so a shutdown after
	-- the engine removed every entity cannot erase the map's records.
	if #list == 0 and force ~= true then return false end
	local json = encode(list)
	if not json then return false end
	if type(file.CreateDir) == "function" then pcall(file.CreateDir, "scpf") end
	local ok, wrote = pcall(file.Write, KEYPADS_FILE, json)
	-- GMod's file.Write returns true/false. A nil return is not a success:
	-- otherwise a read-only data directory would look like a persisted PIN.
	return ok and wrote == true
end

--- Merges the configured keypads on the current map into the stored records.
--- Other maps are preserved; a current-map keypad with no configuration removes
--- its old record (that is the clear path). When no entities exist at all (map
--- shutdown), records are preserved rather than treated as deletions.
--- @param force boolean|nil
--- @return boolean
function Keycards.SaveKeypads(force)
	local records, readError = readRecords()
	if not records then
		-- Never overwrite a file that could not be read: a transient read error
		-- or a partial JSON write must not erase every map's keypads.
		if log and log.Warn then log.Warn("refusing keypad save: %s", tostring(readError)) end
		return false
	end
	local currentMap = mapName()
	local seen = false

	-- Apply deferred removals before merging current entities. If the write
	-- fails, keep them pending for the next save.
	local pending = Keycards.PendingTombstones
	local pendingKeys = {}
	for key in pairs(pending) do
		records[key] = nil
		pendingKeys[#pendingKeys + 1] = key
	end

	-- Capture last-known positions before the scan overwrites them. This is the
	-- fallback for legacy records with no id/gen and for records loaded from an
	-- earlier server session: a live entity that moved must still drop its old
	-- position even when ShutDown is the first save after the move.
	local trackedBefore = {}
	for ent, state in pairs(Keycards.Tracked) do
		if state.map == currentMap then trackedBefore[ent] = state end
	end

	local present = {}
	local byId = {}
	local removedKeys = {}
	for _, ent in ipairs(ents.FindByClass("scpf_keypad") or {}) do
		if IsValid(ent) then
			seen = true
			local position = ent:GetPos()
			local key = recordKey(currentMap, positionKey(ent))
			present[key] = true
			local entityId = ent.EntIndex and tostring(ent:EntIndex()) or nil
			if entityId then byId[entityId] = key end
			Keycards.Tracked[ent] = { pos = positionKey(ent), map = currentMap }
			local level = Keycards.Required[ent] or 0
			local group = Keycards.Groups[ent]
			local code = Keycards.Codes[ent]
			if level > 0 or (group and group ~= "") or (code and code ~= "") then
				local angles = ent.GetAngles and ent:GetAngles() or nil
				records[key] = {
					pos = positionKey(ent),
						map = currentMap,
						id = entityId,
						gen = Keycards.Generation,
						x = position.x, y = position.y, z = position.z,
					angle = angles and angles.y or 0,
					level = level,
					group = group or "",
					code = code or "",
				}
			else
				-- The entity is still here but was explicitly cleared. Drop its
				-- old PIN/level/group instead of merging it back in.
				records[key] = nil
				removedKeys[#removedKeys + 1] = key
			end
		end
	end

	for ent, state in pairs(trackedBefore) do
		if IsValid(ent) and ent.GetPos and positionKey(ent) ~= state.pos then
			local oldKey = recordKey(state.map, state.pos)
			records[oldKey] = nil
			removedKeys[#removedKeys + 1] = oldKey
		end
	end

	-- A configured keypad that moved must not leave its old position record
	-- behind: that stale record would recreate the pad and PIN at the old spot.
	-- During shutdown entities may already be disappearing, so do not prune
	-- blindly; instead match the saved entity id. A moved pad keeps its id, so
	-- its old position record is removed even while ShuttingDown is true.
	if seen and (Keycards.ShuttingDown or Keycards.BulkRemoving) then
		for key, record in pairs(records) do
			if type(record) == "table" and tostring(record.map or "") == currentMap
				and tostring(record.gen or "") == tostring(Keycards.Generation)
				and record.id and byId[tostring(record.id)]
				and byId[tostring(record.id)] ~= key then
				records[key] = nil
				removedKeys[#removedKeys + 1] = key
			end
		end
	elseif seen then
		for key, record in pairs(records) do
			if type(record) == "table" and tostring(record.map or "") == currentMap
				and not present[key] then
				records[key] = nil
				removedKeys[#removedKeys + 1] = key
			end
		end
	end

	if not seen and not force and #pendingKeys == 0 then return false end
	-- If at least one keypad entity exists, the scan is authoritative for the
	-- current map. An empty result after clearing every pad must be written;
	-- otherwise a stale PIN survives in the file and returns on restart.
	local wrote = writeRecords(records, force == true or #pendingKeys > 0 or seen)
	if wrote then
		for i = 1, #pendingKeys do pending[pendingKeys[i]] = nil end
	else
		for i = 1, #pendingKeys do pending[pendingKeys[i]] = true end
		-- Removals that only existed in this scan must be retried too; otherwise
		-- a failed write leaves the old moved/cleared record on disk.
		for i = 1, #removedKeys do pending[removedKeys[i]] = true end
	end
	return wrote
end

--- Removes one keypad's saved record. Used by EntityRemoved so a deleted keypad
--- is not recreated on the next map load.
--- @param ent Entity
--- @return boolean
function Keycards.ForgetKeypad(ent)
	-- EntityRemoved can hand us an entity that is already invalid, but its
	-- GetPos/GetClass methods are still callable for the removal hook.
	if not ent or type(ent.GetPos) ~= "function" or not canPersist() then return false end
	if ent.GetClass and ent:GetClass() ~= "scpf_keypad" then return false end
	local oldState = Keycards.Tracked[ent]
	-- If an old-map entity is removed after a new map loaded, its record belongs
	-- to the old map. Prefer the tracked map so a same-coordinate current-map
	-- pad is not deleted by mistake.
	local key = recordKey(oldState and oldState.map or mapName(), positionKey(ent))
	local oldKey = oldState and recordKey(oldState.map, oldState.pos) or nil
	local records = readRecords()
	if not records then
		-- Remember the removal even if the file cannot be read now; a later save
		-- retries it instead of leaving the old PIN eligible to return.
		Keycards.PendingTombstones[key] = true
		if oldKey then Keycards.PendingTombstones[oldKey] = true end
		return false
	end
	records[key] = nil

	-- If the pad was moved before deletion, remove the last known old position
	-- as well. Do not prune every absent entity here: another configured pad
	-- can be temporarily unloaded and must keep its record.
	if oldKey then records[oldKey] = nil end

	local wrote = writeRecords(records, true)
	if not wrote then
		Keycards.PendingTombstones[key] = true
		if oldKey then Keycards.PendingTombstones[oldKey] = true end
	end
	return wrote
end

--- Marks an explicitly cleared keypad for retry when the immediate write
--- failed. The next SaveKeypads retries the removal before merging entities.
--- @param ent Entity
--- @return boolean
function Keycards.MarkClearPending(ent)
	if not ent or type(ent.GetPos) ~= "function" then return false end
	Keycards.PendingTombstones[recordKey(mapName(), positionKey(ent))] = true
	return true
end

--- Re-applies a saved keypad configuration to the map entity at the same
--- position. Called after entities exist, never during module load.
--- @return number applied
function Keycards.LoadKeypads()
	if not canPersist() or not file.Exists(KEYPADS_FILE) then return 0 end
	local ok, text = pcall(file.Read, KEYPADS_FILE)
	if not ok then return 0 end
	local list = decode(text)
	if type(list) ~= "table" then return 0 end

	local byPosition = {}
	for _, ent in ipairs(ents.FindByClass("scpf_keypad") or {}) do
		if IsValid(ent) then byPosition[positionKey(ent)] = ent end
	end

	local applied = 0
	local currentMap = mapName()
	for i = 1, #list do
		local record = list[i]
		-- A config from a previous map must not resurrect at the same coordinates
		-- on this map. New records always carry the map name.
		local recordMap = type(record) == "table" and tostring(record.map or "") or ""
		local tombstoned = type(record) == "table" and recordMap == currentMap
			and Keycards.PendingTombstones[recordKey(currentMap, tostring(record.pos or ""))] == true
		if type(record) == "table" and recordMap == currentMap and not tombstoned then
			local ent = byPosition[tostring(record.pos)] or nil

			-- An admin-spawned keypad has no map entity to come back to. Recreate
			-- it at the saved position so a configured level/group/PIN is not lost
			-- on restart. Map keypads are found above and reused, never duplicated.
			if not IsValid(ent) and type(ents) == "table"
				and type(ents.Create) == "function" and tonumber(record.x) and tonumber(record.y)
				and tonumber(record.z) then
				local created = ents.Create("scpf_keypad")
				if IsValid(created) then
					created:SetPos(Vector(tonumber(record.x), tonumber(record.y), tonumber(record.z)))
					if created.SetAngles then created:SetAngles(Angle(0, tonumber(record.angle) or 0, 0)) end
					created:Spawn()
					byPosition[tostring(record.pos)] = created
					ent = created
				end
			end

			if IsValid(ent) then
				Keycards.Tracked[ent] = { pos = positionKey(ent), map = currentMap }
				local level = math.Clamp(tonumber(record.level) or 0, 0, Keycards.MaxRequired)
				Keycards.Required[ent] = level
				ent:SetNWInt("SCPF.KeypadLevel", level)

				local group = tostring(record.group or "")
				if group ~= "" then Keycards.Groups[ent] = group else Keycards.Groups[ent] = nil end
				ent:SetNWString("SCPF.KeypadGroup", group)

				local code = tostring(record.code or "")
				if code:match("^%d%d%d%d$") then Keycards.Codes[ent] = code else Keycards.Codes[ent] = nil end
				applied = applied + 1
			end
		end
	end
	return applied
end

--------------------------------------------------------------------------
-- Configuration (staff)
--------------------------------------------------------------------------

--- @param ent Entity
--- @param level number
--- @return boolean ok, string|nil err
function Keycards.SetRequiredLevel(ent, level)
	if not validEntity(ent) then return false, "not a keypad" end
	local value = tonumber(level)
	if not value or value % 1 ~= 0 or not VALID_LEVEL[value] then
		return false, "level must be 0..6"
	end
	Keycards.Required[ent] = value
	ent:SetNWInt("SCPF.KeypadLevel", value)
	return true, nil
end

--- @param ent Entity
--- @param group string|nil empty/nil clears the group
--- @return boolean ok, string|nil err
function Keycards.SetAccessGroup(ent, group)
	if not validEntity(ent) then return false, "not a keypad" end
	group = tostring(group or "")
	if group ~= "" and not group:match("^[a-z][a-z0-9_]*$") then
		return false, "invalid access group"
	end
	Keycards.Groups[ent] = group ~= "" and group or nil
	ent:SetNWString("SCPF.KeypadGroup", group)
	return true, nil
end

--- @param ent Entity
--- @param code string|nil empty/nil clears the PIN
--- @return boolean ok, string|nil err
function Keycards.SetCode(ent, code)
	if not validEntity(ent) then return false, "not a keypad" end
	code = tostring(code or "")
	if code ~= "" and not code:match("^%d%d%d%d$") then
		return false, "PIN must be four digits"
	end
	Keycards.Codes[ent] = code ~= "" and code or nil
	return true, nil
end

--- @param ent Entity
--- @return number
function Keycards.GetRequiredLevel(ent)
	if not IsValid(ent) then return 0 end
	local stored = Keycards.Required[ent]
	if stored then return stored end
	local nw = ent.GetNWInt and ent:GetNWInt("SCPF.KeypadLevel", 0) or 0
	return tonumber(nw) or 0
end

--------------------------------------------------------------------------
-- Access
--------------------------------------------------------------------------

--- Every keycard level the player is carrying. SWEP classes, not inventory
--- strings: a card that is not in the player's hands/backpack cannot open a door.
--- @param ply Player
--- @return table levels
function Keycards.GetCarriedLevels(ply)
	local levels = {}
	if not IsValid(ply) then return levels end

	local seen = {}
	local function add(class)
		local level = Keycards.LevelForClass(class)
		if level and not seen[level] then
			seen[level] = true
			levels[#levels + 1] = level
		end
	end

	if ply.GetWeapons then
		local weaponsList = ply:GetWeapons() or {}
		for i = 1, #weaponsList do
			local weapon = weaponsList[i]
			if IsValid(weapon) and weapon.GetClass then add(weapon:GetClass()) end
		end
	end

	-- GetWeapons is not present in every pickled test world; HasWeapon is.
	for i = 1, #Keycards.Cards do
		local class = Keycards.Cards[i].class
		if ply.HasWeapon and ply:HasWeapon(class) then add(class) end
	end

	return levels
end

--- @param ply Player
--- @return number highest level held (0 when none, 6 for Omni)
function Keycards.GetHighestLevel(ply)
	local levels = Keycards.GetCarriedLevels(ply)
	local highest = 0
	for i = 1, #levels do
		if levels[i] > highest then highest = levels[i] end
	end
	return highest
end

--- The authoritative open check.
--- @param ply Player
--- @param ent Entity
--- @return boolean ok, string|nil reason
function Keycards.CanOpen(ply, ent)
	if not IsValid(ply) or not validEntity(ent) then return false, "invalid" end

	local required = Keycards.GetRequiredLevel(ent)
	local group = Keycards.Groups[ent]
	if group and group ~= "" then
		if SCPF.Roles and SCPF.Roles.HasAccess and SCPF.Roles.HasAccess(ply, group) then
			return true, "access group"
		end
		-- A group is a restriction, not decoration: a pad with a group and no
		-- required level must not fall through to "open" just because level 0
		-- otherwise means anyone. A level > 0 still accepts a matching card
		-- below; a group-only pad is group or PIN.
		if required <= 0 then return false, "requires access group " .. group end
	end

	if required <= 0 then return true, "open" end

	local levels = Keycards.GetCarriedLevels(ply)
	if Keycards.CanUse(levels, required) then return true, "keycard" end
	return false, ("requires %s"):format(Keycards.RequiredLabel(required))
end

--------------------------------------------------------------------------
-- PIN
--------------------------------------------------------------------------

--- @param ply Player
--- @param ent Entity
--- @param code string
--- @return boolean ok, string|nil reason
function Keycards.CheckCode(ply, ent, code)
	if not IsValid(ply) or not validEntity(ent) then return false, "invalid" end
	local stored = Keycards.Codes[ent]
	if not stored or stored == "" then return false, "no PIN on this keypad" end

	code = tostring(code or "")
	if not code:match("^%d%d%d%d$") then return false, "PIN must be four digits" end

	local now = CurTime()
	Keycards.Attempts[ply] = Keycards.Attempts[ply] or {}
	local attempts = Keycards.Attempts[ply]
	local record = attempts[ent]
	if not record then
		record = { count = 0, last = 0, lockedUntil = 0 }
		attempts[ent] = record
	end

	if record.lockedUntil and now < record.lockedUntil then
		return false, ("locked for %ds"):format(math.ceil(record.lockedUntil - now))
	end
	local cooldown = number("scpf.keycards.pin_cooldown", PIN_COOLDOWN)
	-- 0 is the "never attempted" sentinel. Without the `> 0` guard the very
	-- first PIN at server uptime is refused with "wait a moment", because
	-- CurTime() is still near zero.
	if record.last and record.last > 0 and now - record.last < cooldown then
		return false, "wait a moment"
	end
	record.last = now

	if code == stored then
		record.count = 0
		record.lockedUntil = 0
		return true, "pin"
	end

	record.count = (record.count or 0) + 1
	local maxAttempts = math.max(1, number("scpf.keycards.pin_attempts", PIN_ATTEMPTS))
	if record.count >= maxAttempts then
		record.count = 0
		record.lockedUntil = now + PIN_LOCKOUT
		return false, ("too many attempts; locked for %ds"):format(PIN_LOCKOUT)
	end
	return false, "wrong PIN"
end

--- Opens whatever the keypad is wired to. A keypad can be linked explicitly
--- (`ent.SCPFLinkedDoor`) or pick the nearest door within 200 units, which is
--- how a mapper usually places a pad beside a prop_door_rotating.
--- @param ent Entity
--- @param ply Player
--- @return boolean
function Keycards.Open(ent, ply)
	if not validEntity(ent) then return false end

	local door = ent.SCPFLinkedDoor
	if not IsValid(door) and ents and ents.FindInSphere then
		local found = ents.FindInSphere(ent:GetPos(), 200) or {}
		for i = 1, #found do
			local candidate = found[i]
			if IsValid(candidate) and candidate ~= ent then
				local class = candidate:GetClass() or ""
				if class:find("door", 1, true) then door = candidate break end
			end
		end
	end

	if IsValid(door) then
		if door.Fire then
			door:Fire("Unlock")
			door:Fire("Open")
		end
		if door.SetSaveValue then door:SetSaveValue("m_bLocked", false) end
		ent.SCPFLinkedDoor = door
	end

	local label = door and door:GetClass() or "no linked door"
	audit(ply, "keycard.open", ent, label)
	notice(ply, "Access granted.")
	hook.Run("SCPF.Keypad.Opened", ent, ply)
	return true
end

--- Sends the PIN prompt, or denies when the pad has no PIN at all.
--- @param ply Player
--- @param ent Entity
function Keycards.Prompt(ply, ent)
	if not IsValid(ply) or not validEntity(ent) then return end
	local code = Keycards.Codes[ent]
	if not code or code == "" then
		notice(ply, "Access denied.")
		audit(ply, "keycard.denied", ent, "no PIN and no matching card")
		return
	end
	if SCPF.Net and SCPF.Net.Send then
		SCPF.Net.Send("scpf.keypad.prompt", ply, {
			ent = ent:EntIndex(),
			hasCode = true,
		})
	end
end

--------------------------------------------------------------------------
-- Permission
--------------------------------------------------------------------------

if SCPF.Permissions and SCPF.Permissions.Register then
	pcall(SCPF.Permissions.Register, "scpf.staff.keycards", {
		description = "Configure keypads and keycards.",
	})
end

--------------------------------------------------------------------------
-- Networking
--------------------------------------------------------------------------

if SCPF.Net then
	SCPF.Net.Register("scpf.keypad.prompt", {
		direction = "s2c",
		fields = {
			ent = { type = "number", int = true, min = 1, max = 65535, required = true },
			hasCode = { type = "boolean" },
		},
	})

	SCPF.Net.Register("scpf.keypad.enter", {
		direction = "c2s",
		fields = {
			ent = { type = "number", int = true, min = 1, max = 65535, required = true },
			code = { type = "string", maxLen = 8, required = true },
		},
		rate = { limit = 4, window = 3 },
		handler = function(ply, payload)
			local ent = Entity and Entity(payload.ent) or nil
			if not validEntity(ent) then return end
			local ok, reason = Keycards.CheckCode(ply, ent, payload.code)
			if ok then
				Keycards.Open(ent, ply)
			else
				notice(ply, "Access denied: " .. tostring(reason))
				audit(ply, "keycard.denied", ent, tostring(reason))
			end
		end,
	})

	SCPF.Net.Register("scpf.keypad.config", {
		direction = "c2s",
		fields = {
			ent = { type = "number", int = true, min = 1, max = 65535, required = true },
			level = { type = "number", int = true, min = 0, max = 6, required = true },
			group = { type = "string", maxLen = 32 },
			code = { type = "string", maxLen = 8 },
		},
		rate = { limit = 4, window = 5 },
		handler = function(ply, payload)
			local allowed = false
			if SCPF.Permissions and SCPF.Permissions.Has then
				allowed = SCPF.Permissions.Has(ply, "scpf.staff.keycards") == true
			end
			if not allowed then
				audit(ply, "keycard.config.denied", "", tostring(payload.ent))
				return
			end

			local ent = Entity and Entity(payload.ent) or nil
			if not validEntity(ent) then return end

			local okLevel = Keycards.SetRequiredLevel(ent, payload.level)
			local okGroup = Keycards.SetAccessGroup(ent, payload.group or "")
			local okCode = Keycards.SetCode(ent, payload.code or "")
			if okLevel and okGroup and okCode then
				local stored = Keycards.SaveKeypads(true)
				local cleared = payload.level == 0 and (payload.group or "") == ""
					and (payload.code or "") == ""
				if not stored and cleared then Keycards.MarkClearPending(ent) end
				audit(ply, "keycard.config", ent,
					("level=%d group=%q pin=%s"):format(payload.level, tostring(payload.group or ""),
						(payload.code and payload.code ~= "") and "set" or "cleared"))
				notice(ply, stored and "Keypad configured."
					or "Keypad configured for this session only; data/scpf/keypads.json could not be written, so an old stored PIN may return after restart.")
			else
				notice(ply, "Could not configure the keypad.")
			end
		end,
	})
end

hook.Add("PlayerDisconnected", "SCPF.Keycards.Cleanup", function(ply)
	Keycards.Attempts[ply] = nil
end)

hook.Add("InitPostEntity", "SCPF.Keycards.LoadPersisted", function()
	Keycards.ShuttingDown = false
	Keycards.BulkRemoving = false
	Keycards.MapSerial = (Keycards.MapSerial or 0) + 1
	Keycards.Generation = Keycards.SessionToken .. ":" .. tostring(Keycards.MapSerial)
	-- Entities from the map have spawned by now; defer one tick for spawn scripts.
	timer.Simple(1, function()
		if Keycards.ShuttingDown then return end
		local applied = Keycards.LoadKeypads()
		if applied > 0 then log.Info("restored %d configured keypad(s)", applied) end
	end)
end)

-- Map cleanup (map vote, cleanup command) removes every entity without a
-- ShutDown. Treat it like a shutdown so map keypads are not tombstoned one by
-- one and can come back with their configs on the next map load.
hook.Add("PreCleanupMap", "SCPF.Keycards.CleanupStart", function()
	Keycards.BulkRemoving = true
end)

hook.Add("PostCleanupMap", "SCPF.Keycards.CleanupEnd", function()
	timer.Simple(0, function()
		Keycards.BulkRemoving = false
		if Keycards.ShuttingDown then return end
		-- CleanUpMap respawns map keypads without their configs. Re-apply the
		-- saved records before any later (or shutdown) save can treat those
		-- blank pads as explicitly cleared and erase them.
		local applied = Keycards.LoadKeypads()
		if applied > 0 and log and log.Info then
			log.Info("restored %d configured keypad(s) after map cleanup", applied)
		end
	end)
end)

-- An explicitly removed keypad should not come back on the next restart. Skip
-- this during map shutdown and bulk cleanup, when every entity is removed at
-- once and the removal is not an individual edit.
hook.Add("EntityRemoved", "SCPF.Keycards.ForgetRemoved", function(ent)
	if not ent or not ent.GetClass then return end
	if ent:GetClass() ~= "scpf_keypad" then return end

	-- Record the old position before the shutdown/cleanup guard can return.
	-- This is what lets a moved pad be removed from the file even if ShutDown
	-- runs after the entity is already gone.
	local tracked = Keycards.Tracked[ent]
	if tracked and ent.GetPos then
		local current = positionKey(ent)
		if current ~= tracked.pos then
			Keycards.PendingTombstones[recordKey(tracked.map, tracked.pos)] = true
		end
	end

	if Keycards.ShuttingDown or Keycards.BulkRemoving then
		Keycards.Tracked[ent] = nil
		return
	end
	Keycards.Required[ent] = nil
	Keycards.Groups[ent] = nil
	Keycards.Codes[ent] = nil
	local forgotten = Keycards.ForgetKeypad(ent)
	Keycards.Tracked[ent] = nil
	if not forgotten and log and log.Warn then
		log.Warn("could not persist removal of a keypad; will retry on the next save")
	end
end)

hook.Add("ShutDown", "SCPF.Keycards.SavePersisted", function()
	Keycards.ShuttingDown = true
	if not Keycards.SaveKeypads() then
		log.Warn("could not write %s on shutdown", KEYPADS_FILE)
	end
end)

log.Info("keycards ready (%d cards)", #Keycards.Cards)

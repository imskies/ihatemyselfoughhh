--[[----------------------------------------------------------------------------
    SCPF | character.server -- account session, character lifecycle, persistence
    ----------------------------------------------------------------------------
    Flow: connect -> ensure account -> list characters -> select/create one ->
    apply its role -> play -> autosave -> save on death/disconnect/shutdown.

    Ownership rules that the reference got wrong (see
    docs/recon/atlas-risk-register.md, "client-picked job/model"):
      * the SteamID64 always comes from `ply:SteamID64()`, never from a payload
      * a character id is only usable with `AND steamid64 = ?` in the query
      * the role applied is the one stored on the character row, not a value the
        client sent with "select"
      * slot, id and name are range/type/length checked before they reach SQL
-----------------------------------------------------------------------------]]

if SCPF and SCPF.Character and SCPF.Character.Booted then return end

_G.SCPF = _G.SCPF or {}
local Character = SCPF.Character
if not Character then return end
if not SERVER then return end

local log = SCPF.Log.Child("character")
local P = SCPF.Persistence

local TEAM_SPECTATOR = 1
local MAX_SLOT = Character.MaxSlot or 8

local function cfg(id, fallback)
	return SCPF.Config.GetOr(id, fallback)
end

Character.Booted = true
Character.Sessions = Character.Sessions or {}

--------------------------------------------------------------------------
-- Session helpers
--------------------------------------------------------------------------

local function session(ply)
	local existing = Character.Sessions[ply]
	if existing then return existing end
	local created = {
		account = SCPF.Util.SteamID64(ply),
		characters = {},
		active = nil,
		dirty = false,
		busy = false,
		-- Intentionally nil: 0 is truthy in Lua and would enforce the cooldown
		-- during the first seconds of server uptime.
	}
	Character.Sessions[ply] = created
	return created
end

local function encodeList(characters)
	local out = {}
	for i = 1, #characters do
		local row = characters[i]
		-- The wire schema requires numbers, and the menu/delete paths compare
		-- them, so a driver that hands back a numeric string is normalised here.
		out[i] = {
			id = tonumber(row.id) or 0,
			slot = tonumber(row.slot) or 0,
			name = row.name,
			job = row.job,
		}
	end
	if type(util) == "table" and type(util.TableToJSON) == "function" then
		return util.TableToJSON(out, false)
	end
	return "[]"
end

local function sendList(ply, characters)
	if not SCPF.Net then return end
	local current = session(ply)
	-- The net schema caps maxSlots at 8; a misconfigured value must not make
	-- every list message fail validation on the way out.
	local maxSlots = math.floor(tonumber(cfg("scpf.character.max_slots", 3)) or 3)
	if maxSlots < 1 then maxSlots = 1 end
	if maxSlots > MAX_SLOT then maxSlots = MAX_SLOT end

	SCPF.Net.Send("scpf.char.list", ply, {
		payload = encodeList(characters or current.characters),
		maxSlots = maxSlots,
	})
end

local function sendActive(ply)
	if not SCPF.Net then return end
	local active = Character.GetActive(ply)
	SCPF.Net.Send("scpf.char.active", ply, {
		active = active ~= nil,
		name = active and active.name or "",
		job = active and active.job or "",
		-- 0 means "no active character"; the client turns that into nil. The menu
		-- uses the slot to highlight the character being played.
		slot = active and active.slot or 0,
	})
end

local function notice(ply, text)
	if IsValid(ply) then
		ply:PrintMessage(HUD_PRINTCENTER, tostring(text))
	end
end

--------------------------------------------------------------------------
-- Load / save
--------------------------------------------------------------------------

--- @param ply Player
--- @return boolean ok
function Character.Save(ply)
	local current = Character.Sessions[ply]
	if not current or not current.active then return true end
	if not IsValid(ply) then return false end

	local active = current.active
	local roleId = SCPF.Roles.GetPlayerRole(ply) or active.job

	active.job = roleId

	local json, err = Character.Serialize(active.data or Character.NewData(roleId))
	if not json then
		log.Error("could not serialise character %s for %s: %s",
			tostring(active.id), SCPF.Util.PlayerName(ply), tostring(err))
		return false
	end

	local ok, saveErr = P.UpdateCharacter(active.id, current.account, active.name, roleId, json)
	if not ok then
		log.Error("save failed for character %s: %s", tostring(active.id), tostring(saveErr))
		return false
	end

	current.dirty = false
	return true
end

--- Display name for a role id, for messages about a role that cannot be used.
local function roleName(id)
	local role = SCPF.Roles.Get(id)
	return role and role.name or tostring(id)
end

--- Applies a character row to a player: role first, then identity.
--- @param ply Player
--- @param row table
--- @return boolean ok, string|nil err
local function applyCharacter(ply, row)
	local data, err = Character.Deserialize(row.data)
	if not data then
		log.Warn("character %s has unreadable data (%s); rebuilding", tostring(row.id), tostring(err))
		data = Character.NewData(row.job)
	end

	local roleId = data.job
	if not SCPF.Roles.Exists(roleId) then
		roleId = cfg("scpf.roles.default_job", "dclass")
	end

	local current = session(ply)
	current.active = {
		id = tonumber(row.id) or row.id,
		slot = tonumber(row.slot) or row.slot,
		name = row.name,
		job = roleId,
		data = data,
	}
	current.dirty = false

	-- `noCooldown` exempts the load from the role-change cooldown without
	-- clearing it: this module does not own that state.
	local applied, applyErr = SCPF.Roles.Apply(ply, roleId, { noCooldown = true })
	if not applied then
		-- The stored job can stop being joinable while the character is away:
		-- someone else holds the last seat, the grant expired, the job was
		-- removed. Refusing the whole load leaves the player unable to play at
		-- all -- the "select a character first" wall again -- so load on the
		-- default job and tell them which role they did not get.
		local wanted = roleId
		local fallback = cfg("scpf.roles.default_job", "dclass")
		if fallback == wanted or not SCPF.Roles.Exists(fallback) then
			current.active = nil
			return false, applyErr
		end

		-- The session and the cached row must carry the job actually applied, or
		-- the next Play retries the same taken seat.
		roleId = fallback
		data.job = fallback
		current.active.job = fallback

		if not SCPF.Roles.Apply(ply, fallback, { noCooldown = true }) then
			current.active = nil
			return false, applyErr
		end

		notice(ply, ("%s was not available (%s). You are on %s until you pick a role.")
			:format(roleName(wanted), tostring(applyErr), roleName(fallback)))
	end

	ply:SetNWString("SCPF.Name", row.name)
	sendActive(ply)

	hook.Run("SCPF.CharacterLoaded", ply, current.active)
	return true, nil
end

--------------------------------------------------------------------------
-- Session lifecycle
--------------------------------------------------------------------------

local function beginSession(ply)
	if not IsValid(ply) then return end

	local steam64 = SCPF.Util.SteamID64(ply)
	if not steam64 then
		log.Warn("player without a SteamID64; character system disabled for this session")
		return
	end

	local current = session(ply)
	current.account = steam64

	P.EnsureAccount(steam64, SCPF.Util.UnixTime())

	local rows, readErr = P.ListCharacters(steam64)
	if not rows then
		-- A locked or read-only database used to arrive here as "no characters",
		-- and Play then answered "No character in that slot." -- the same screen
		-- as a code bug. Say what actually happened instead.
		log.Error("could not read characters for %s: %s", steam64, tostring(readErr))
		notice(ply, "Character storage is unavailable right now. Reconnect once the server operator has fixed it.")
		ply:SetTeam(TEAM_SPECTATOR)
		return
	end
	current.characters = rows
	sendList(ply)

	local autoload = cfg("scpf.character.autoload_slot", 0)
	if autoload and autoload > 0 then
		for i = 1, #current.characters do
			if tonumber(current.characters[i].slot) == autoload then
				local ok, err = applyCharacter(ply, current.characters[i])
				if not ok then
					notice(ply, "Could not load character: " .. tostring(err))
					return
				end
				return
			end
		end
	end

	-- No character yet: keep the player out of the world until they choose.
	ply:SetTeam(TEAM_SPECTATOR)
end

hook.Add("PlayerInitialSpawn", "SCPF.Character.BeginSession", function(ply)
	timer.Simple(0.5, function()
		if not IsValid(ply) then return end
		beginSession(ply)
	end)
end)

hook.Add("PlayerDisconnected", "SCPF.Character.SaveOnExit", function(ply)
	local current = Character.Sessions[ply]
	if current then
		Character.Save(ply)
		Character.Sessions[ply] = nil
	end
end)

hook.Add("ShutDown", "SCPF.Character.SaveAll", function()
	for ply in pairs(Character.Sessions) do
		if IsValid(ply) then Character.Save(ply) end
	end
end)

hook.Add("PlayerDeath", "SCPF.Character.MarkDirty", function(ply)
	local current = Character.Sessions[ply]
	if current and current.active then
		current.dirty = true
	end
end)

-- A role change happens outside this module, but the cached character row is
-- what a second "Play" reloads, so it has to carry the new role. Without this
-- the player picked a role, pressed Play again and landed back on the blob's
-- old job.
hook.Add("SCPF.RoleChanged", "SCPF.Character.RoleSync", function(ply, roleId)
	local current = Character.Sessions[ply]
	if not current or not current.active then return end

	current.active.job = roleId
	if current.active.data then current.active.data.job = roleId end

	for i = 1, #current.characters do
		local row = current.characters[i]
		if tonumber(row.id) == tonumber(current.active.id) then
			row.job = roleId
			if current.active.data then
				local json = Character.Serialize(current.active.data)
				if json then row.data = json end
			end
			break
		end
	end
end)

hook.Add("PlayerSpawn", "SCPF.Character.RespawnGuard", function(ply)
	local current = Character.Sessions[ply]
	if not current or not current.active then
		-- Keeps a newly connected player from running around as the previous
		-- map default while the character menu is open.
		timer.Simple(0, function()
			if not IsValid(ply) then return end
			local still = Character.Sessions[ply]
			if still and not still.active then ply:SetTeam(TEAM_SPECTATOR) end
		end)
	end
end)

--------------------------------------------------------------------------
-- Autosave
--------------------------------------------------------------------------

local AUTOSAVE_NAME = "SCPF.Character.Autosave"

local function startAutosave()
	local interval = cfg("scpf.core.autosave_seconds", 300)
	if type(interval) ~= "number" or interval < 30 then interval = 300 end

	timer.Remove(AUTOSAVE_NAME)
	timer.Create(AUTOSAVE_NAME, interval, 0, function()
		for ply, current in pairs(Character.Sessions) do
			if IsValid(ply) and current.active and current.dirty then
				Character.Save(ply)
			end
		end
	end)
end

startAutosave()

--------------------------------------------------------------------------
-- Networking
--------------------------------------------------------------------------

if SCPF.Net then
	SCPF.Net.Register("scpf.char.list", {
		direction = "s2c",
		fields = {
			payload = { type = "string", maxLen = 8192 },
			maxSlots = { type = "number", int = true, min = 1, max = MAX_SLOT },
		},
	})

	SCPF.Net.Register("scpf.char.active", {
		direction = "s2c",
		fields = {
			active = { type = "boolean" },
			name = { type = "string", maxLen = 64 },
			job = { type = "string", maxLen = 48 },
			slot = { type = "number", int = true, min = 0, max = MAX_SLOT },
		},
	})

	SCPF.Net.Register("scpf.char.list.request", {
		direction = "c2s",
		fields = {},
		rate = { limit = 2, window = 5 },
		handler = function(ply)
			local current = session(ply)
			if not current.account then return end
			sendList(ply, current.characters)
		end,
	})

	SCPF.Net.Register("scpf.char.select", {
		direction = "c2s",
		fields = {
			slot = { type = "number", int = true, min = 1, max = MAX_SLOT, required = true },
		},
		rate = { limit = 3, window = 5 },
		handler = function(ply, payload)
			local current = session(ply)
			local cooldown = cfg("scpf.character.select_cooldown", 3)
			-- Only enforce the cooldown once a select has actually happened. Using
			-- 0 as the default blocked the first select for the first few seconds of
			-- server uptime, which looked like "character menu does nothing".
			if current.lastSelect and (CurTime() - current.lastSelect) < cooldown then return end
			current.lastSelect = CurTime()

			if current.busy then return end

			-- Compare as numbers: `sql.Query` hands every column back as a
			-- string, so a strict `"1" == 1` here refused every stored character
			-- with "no character in that slot".
			local slot = tonumber(payload.slot)
			local row
			for i = 1, #current.characters do
				if tonumber(current.characters[i].slot) == slot then row = current.characters[i] break end
			end

			if not row then
				notice(ply, "No character in that slot.")
				return
			end

			if current.active then Character.Save(ply) end

			current.busy = true
			local ok, err = applyCharacter(ply, row)
			current.busy = false

			if not ok then notice(ply, "Could not load character: " .. tostring(err)) end
		end,
	})

	SCPF.Net.Register("scpf.char.create", {
		direction = "c2s",
		fields = {
			slot = { type = "number", int = true, min = 1, max = MAX_SLOT, required = true },
			name = { type = "string", maxLen = 64, required = true },
		},
		rate = { limit = 3, window = 10 },
		handler = function(ply, payload)
			local current = session(ply)
			if not current.account then return end

			local maxSlots = cfg("scpf.character.max_slots", 3)
			if payload.slot > maxSlots then
				notice(ply, "That slot is not available.")
				return
			end

			for i = 1, #current.characters do
				if tonumber(current.characters[i].slot) == payload.slot then
					notice(ply, "That slot is already in use.")
					return
				end
			end
			if #current.characters >= maxSlots then
				notice(ply, "All character slots are in use.")
				return
			end

			local ok, clean, err = Character.ValidateName(payload.name)
			if not ok then
				notice(ply, tostring(err))
				return
			end

			local defaultJob = cfg("scpf.roles.default_job", "dclass")
			if not SCPF.Roles.Exists(defaultJob) then
				notice(ply, "The server has no default role configured.")
				return
			end

			local data = Character.NewData(defaultJob)
			local json, jsonErr = Character.Serialize(data)
			if not json then
				notice(ply, "Could not create character: " .. tostring(jsonErr))
				return
			end

			local id, insertErr = P.CreateCharacter(
				current.account, payload.slot, clean, defaultJob, json, SCPF.Util.UnixTime())

			if not id then
				notice(ply, "Could not create character: " .. tostring(insertErr))
				return
			end

			local rows = P.ListCharacters(current.account)
			if rows then current.characters = rows end
			sendList(ply)

			hook.Run("SCPF.CharacterCreated", ply, id, clean, defaultJob)
		end,
	})

	SCPF.Net.Register("scpf.char.delete", {
		direction = "c2s",
		fields = {
			id = { type = "number", int = true, min = 1, max = 2147483000, required = true },
		},
		rate = { limit = 2, window = 10 },
		handler = function(ply, payload)
			local current = session(ply)
			if not current.account then return end

			local owned = false
			for i = 1, #current.characters do
				if tonumber(current.characters[i].id) == payload.id then owned = true break end
			end
			if not owned then return end

			if current.active and tonumber(current.active.id) == payload.id then
				notice(ply, "You cannot delete the character you are playing.")
				return
			end

			local ok, err = P.DeleteCharacter(payload.id, current.account)
			if not ok then
				log.Error("delete failed: %s", tostring(err))
				return
			end

			local rows = P.ListCharacters(current.account)
			if rows then current.characters = rows end
			sendList(ply)

			hook.Run("SCPF.CharacterDeleted", ply, payload.id)
		end,
	})
end

--------------------------------------------------------------------------
-- Public API
--------------------------------------------------------------------------

--- @param ply Player
--- @return table characters
function Character.GetCharacters(ply)
	local current = Character.Sessions[ply]
	return current and current.characters or {}
end

--- Forces a reload of a player's character list (used by staff tools).
--- @param ply Player
function Character.Refresh(ply)
	if not IsValid(ply) then return end
	local current = session(ply)
	local rows = P.ListCharacters(current.account)
	if rows then current.characters = rows end
	sendList(ply)
end

--[[----------------------------------------------------------------------------
    SCPF | staff.replay -- bounded movement replay
    ----------------------------------------------------------------------------
    A report is usually "what happened in the last minute", not a request for a
    demo file. This module keeps a small ring buffer per player:

      * one position per second, for 60 seconds, compact arrays, server memory
        only (nothing is written to disk),
      * a handful of event markers (hurt, death, role change, chat line),
      * the last snapshot survives a disconnect until it is evicted, so staff can
        still replay a player who left after a report.

    Reading a replay requires `scpf.staff.replay`; the response carries only the
    buffer for one SteamID64. It is a staff tool, not a public feed.
-----------------------------------------------------------------------------]]

if not SERVER then return end
if SCPF and SCPF.Replay then return end

_G.SCPF = _G.SCPF or {}

local Replay = {}
SCPF.Replay = Replay

local log = SCPF.Log.Child("replay")

Replay.MaxFrames = 60
Replay.Interval = 1
Replay.MaxEvents = 12
Replay.OfflineLimit = 8
Replay.Store = {}       -- steamid64 -> { name, steamid, frames, events, updated }

if SCPF.Permissions and SCPF.Permissions.Register then
	pcall(SCPF.Permissions.Register, "scpf.staff.replay", {
		description = "Read the bounded movement replay buffer.",
	})
end

local function steamOf(ply)
	if not IsValid(ply) then return nil end
	local steam = SCPF.Util.SteamID64(ply)
	if not steam then return nil end
	return steam
end

local function notice(ply, text)
	if not IsValid(ply) then return end
	if SCPF.Net and SCPF.Net.Send and SCPF.Net.Messages
		and SCPF.Net.Messages["scpf.chat.notice"] then
		SCPF.Net.Send("scpf.chat.notice", ply, { text = tostring(text) })
	else
		ply:PrintMessage(HUD_PRINTCENTER or 4, tostring(text))
	end
end

local function entry(ply)
	local steam = steamOf(ply)
	if not steam then return nil end
	local current = Replay.Store[steam]
	if not current then
		current = { steamid = steam, name = SCPF.Util.PlayerName(ply), frames = {}, events = {}, updated = 0 }
		Replay.Store[steam] = current
	end
	current.name = SCPF.Util.PlayerName(ply)
	return current
end

local function round(value, places)
	local factor = 10 ^ (places or 0)
	return math.floor((tonumber(value) or 0) * factor + 0.5) / factor
end

--- Adds one compact frame. Pure-ish: it reads the player but owns no timers.
--- @param ply Player
function Replay.Sample(ply)
	if not IsValid(ply) then return end
	local current = entry(ply)
	if not current then return end

	local position = ply.GetPos and ply:GetPos() or nil
	if not position then return end
	local eye = ply.EyeAngles and ply:EyeAngles() or nil

	local frame = {
		round(CurTime(), 1),
		round(position.x, 1), round(position.y, 1), round(position.z, 1),
		round(eye and eye.y or 0, 0),
		math.max(0, math.floor(tonumber(ply:Health()) or 0)),
		ply:Alive() and 1 or 0,
	}
	table.insert(current.frames, frame)
	while #current.frames > Replay.MaxFrames do table.remove(current.frames, 1) end
	current.updated = CurTime()
end

--- Adds an event marker at the current time.
--- @param ply Player
--- @param text string
function Replay.Mark(ply, text)
	if not IsValid(ply) or type(text) ~= "string" then return end
	local current = entry(ply)
	if not current then return end
	table.insert(current.events, { round(CurTime(), 1), tostring(text):sub(1, 96) })
	while #current.events > Replay.MaxEvents do table.remove(current.events, 1) end
end

local function evict()
	local count, oldestSteam, oldestTime = 0, nil, nil
	for steam, current in pairs(Replay.Store) do
		count = count + 1
		local online = false
		for _, ply in ipairs(player.GetAll()) do
			if IsValid(ply) and SCPF.Util.SteamID64(ply) == steam then online = true break end
		end
		if not online and (not oldestTime or (current.updated or 0) < oldestTime) then
			oldestTime = current.updated or 0
			oldestSteam = steam
		end
	end
	-- Only offline buffers are evicted; an online player's buffer is live state.
	if count > Replay.OfflineLimit + #player.GetAll() and oldestSteam then
		Replay.Store[oldestSteam] = nil
	end
end

--- Encodes one player's buffer for an authorised admin.
--- @param steamid64 string
--- @return string|nil json
function Replay.Snapshot(steamid64)
	local current = Replay.Store[steamid64]
	if not current then return "" end

	-- Copy first: Snapshot must not consume the live buffer, or the first admin
	-- to open a replay would shorten it for every later request.
	local frames = {}
	for i = 1, #current.frames do frames[i] = current.frames[i] end

	-- Trim from the front until the envelope fits, rather than sending a message
	-- the net layer would refuse whole.
	while #frames > 0 do
		local payload = {
			name = current.name,
			steamid = current.steamid,
			frames = frames,
			events = current.events,
		}
		local ok, json = pcall(util.TableToJSON, payload, false)
		if ok and type(json) == "string" and #json <= 7000 then return json end
		table.remove(frames, 1)
	end
	return nil
end

--- Sends a snapshot to one admin. Returns false when there is nothing to send.
--- @param ply Player
--- @param steamid64 string
--- @return boolean
function Replay.Send(ply, steamid64)
	if not SCPF.Net or type(steamid64) ~= "string" then return false end
	local json = Replay.Snapshot(steamid64)
	if not json then return false end
	SCPF.Net.Send("scpf.replay.data", ply, {
		steamid = steamid64,
		payload = json,
	})
	return true
end

timer.Create("SCPF.Replay.Sample", Replay.Interval, 0, function()
	for _, ply in ipairs(player.GetAll()) do
		if IsValid(ply) then Replay.Sample(ply) end
	end
	evict()
end)

--------------------------------------------------------------------------
-- Passive event markers
--------------------------------------------------------------------------

hook.Add("PlayerInitialSpawn", "SCPF.Replay.Initial", function(ply)
	timer.Simple(0.5, function()
		if IsValid(ply) then Replay.Sample(ply) end
	end)
end)

hook.Add("PlayerHurt", "SCPF.Replay.Hurt", function(ply, attacker, health)
	Replay.Mark(ply, ("hurt to %d HP"):format(math.floor(tonumber(health) or 0)))
end)

hook.Add("PlayerDeath", "SCPF.Replay.Death", function(ply, attacker)
	Replay.Mark(ply, "died" .. (IsValid(attacker) and (" (by " .. SCPF.Util.PlayerName(attacker) .. ")") or ""))
end)

hook.Add("SCPF.RoleChanged", "SCPF.Replay.Role", function(ply, roleId)
	Replay.Mark(ply, "role -> " .. tostring(roleId))
end)

hook.Add("SCPF.Medical.Downed", "SCPF.Replay.Downed", function(ply, cause)
	Replay.Mark(ply, "downed (" .. tostring(cause or "trauma") .. ")")
end)

hook.Add("PlayerSay", "SCPF.Replay.Chat", function(ply, text)
	if type(text) == "string" and text ~= "" then
		Replay.Mark(ply, "chat: " .. text:sub(1, 80))
	end
end)

hook.Add("PlayerDisconnected", "SCPF.Replay.Disconnect", function(ply)
	local steam = steamOf(ply)
	if steam then
		local current = Replay.Store[steam]
		if current then current.updated = CurTime() end
	end
	evict()
end)

hook.Add("ShutDown", "SCPF.Replay.Shutdown", function()
	Replay.Store = {}
end)

--------------------------------------------------------------------------
-- Networking
--------------------------------------------------------------------------

if SCPF.Net then
	SCPF.Net.Register("scpf.replay.request", {
		direction = "c2s",
		fields = {
			steamid = { type = "string", maxLen = 24, required = true },
		},
		rate = { limit = 4, window = 10 },
		handler = function(ply, payload)
			local allowed = false
			if SCPF.Permissions and SCPF.Permissions.Has then
				allowed = SCPF.Permissions.Has(ply, "scpf.staff.replay") == true
			end
			if not allowed then return end
			if not Replay.Send(ply, payload.steamid) then
				notice(ply, "No replay data for that player yet.")
			end
		end,
	})

	SCPF.Net.Register("scpf.replay.data", {
		direction = "s2c",
		fields = {
			steamid = { type = "string", maxLen = 24 },
			payload = { type = "string", maxLen = 8192 },
		},
	})
end

log.Info("replay ready (%d frames, %d events)", Replay.MaxFrames, Replay.MaxEvents)

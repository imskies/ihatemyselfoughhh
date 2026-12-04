--[[----------------------------------------------------------------------------
    SCPF | staff.moderation -- bans, warnings, reports and player actions
    ----------------------------------------------------------------------------
    One module for the tools a live server cannot run without:

      * bans with expiry, stored by SteamID64 so an offline player can be banned,
      * warnings with a short history,
      * reports / sit tickets with claim and close,
      * kick, freeze, jail and slay.

    Storage is JSON under `garrysmod/data/scpf/` through `file.Write`. That is
    deliberately smaller than a new SQL table: cases are few, read at boot and
    rewritten on change; the audit trail remains the SQL-backed record of who
    did what. When `file` is unavailable (offline specs) the module keeps the
    same tables in memory and reports `memoryOnly`.

    Every entry point is server-authoritative: the panel asks, this module
    validates the actor, the target, the reason and the duration, then acts.
    Nothing here trusts a SteamID64 or report id sent by a client without
    checking it against a connected player or the stored record.
-----------------------------------------------------------------------------]]

if SCPF and SCPF.Moderation then return end

_G.SCPF = _G.SCPF or {}

local Moderation = {}
SCPF.Moderation = Moderation

local log = SCPF.Log.Child("moderation")

Moderation.Permissions = {
	ban = "scpf.staff.ban",
	unban = "scpf.staff.ban",
	kick = "scpf.staff.kick",
	warn = "scpf.staff.warn",
	reports = "scpf.staff.reports",
	freeze = "scpf.staff.freeze",
	jail = "scpf.staff.jail",
	slay = "scpf.staff.slay",
	mute = "scpf.staff.mute",
	strip = "scpf.staff.strip",
}

if SCPF.Permissions and SCPF.Permissions.Register then
	for _, permission in pairs(Moderation.Permissions) do
		pcall(SCPF.Permissions.Register, permission, {
			description = "Moderation capability: " .. permission,
		})
	end
end

local MAX_REASON = 200
local MAX_WARNS = 5000
local MAX_REPORTS = 500
local MAX_MINUTES = 525600

local FILES = {
	bans = "scpf/bans.json",
	warns = "scpf/warns.json",
	reports = "scpf/reports.json",
}

local Data = {
	bans = {},
	warns = { rows = {} },
	reports = { nextId = 1, rows = {} },
}

Moderation.Data = Data
Moderation.ReportCooldown = 60
Moderation.Muted = {}
Moderation.MaxMuteMinutes = MAX_MINUTES
Moderation.LastReport = {}

--------------------------------------------------------------------------
-- Storage
--------------------------------------------------------------------------

local function canPersist()
	return SERVER and type(file) == "table" and type(file.Write) == "function"
end

Moderation.MemoryOnly = not canPersist()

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

local function readFile(path)
	if not canPersist() or not file.Exists(path) then return nil end
	local ok, text = pcall(file.Read, path)
	if ok then return decode(text) end
	return nil
end

local function writeFile(path, value)
	if not canPersist() then return false end
	local json = encode(value)
	if not json then return false end
	if type(file.CreateDir) == "function" then pcall(file.CreateDir, "scpf") end
	local ok = pcall(file.Write, path, json)
	return ok == true
end

local function saveBans()
	return writeFile(FILES.bans, Data.bans)
end

local function saveWarns()
	return writeFile(FILES.warns, Data.warns)
end

local function saveReports()
	return writeFile(FILES.reports, {
		nextId = Data.reports.nextId,
		rows = Data.reports.rows,
	})
end

--- Reads the three case files. Expired bans are pruned from memory.
--- @return boolean ok
function Moderation.Load()
	local bans = readFile(FILES.bans)
	if type(bans) == "table" then
		for steam, row in pairs(bans) do
			if type(steam) == "string" and type(row) == "table" then
				Data.bans[steam] = {
					steamid64 = steam,
					name = tostring(row.name or ""),
					reason = tostring(row.reason or ""),
					created = tonumber(row.created) or os.time(),
					expires = tonumber(row.expires) or 0,
					actor = tostring(row.actor or ""),
				}
			end
		end
	end

	local warns = readFile(FILES.warns)
	if type(warns) == "table" and type(warns.rows) == "table" then
		Data.warns.rows = warns.rows
	end

	local reports = readFile(FILES.reports)
	if type(reports) == "table" then
		Data.reports.nextId = tonumber(reports.nextId) or 1
		if type(reports.rows) == "table" then Data.reports.rows = reports.rows end
	end

	local current = os.time()
	for steam, row in pairs(Data.bans) do
		if row.expires and row.expires > 0 and row.expires <= current then
			Data.bans[steam] = nil
		end
	end

	local banCount = 0
	for _ in pairs(Data.bans) do banCount = banCount + 1 end
	log.Info("moderation loaded (%d bans, %d warns, %d reports%s)",
		banCount, #Data.warns.rows, #Data.reports.rows, canPersist() and "" or ", memory only")
	return true
end

--------------------------------------------------------------------------
-- Shared helpers
--------------------------------------------------------------------------

local function sanitize(text, max)
	local clean = tostring(text or "")
	if SCPF.Util and SCPF.Util.SanitizeString then
		clean = SCPF.Util.SanitizeString(clean, max or MAX_REASON)
	else
		clean = clean:gsub("[%z\1-\31\127]", ""):sub(1, max or MAX_REASON)
	end
	return clean
end

local function actorIdentity(actor)
	if SCPF.Util and SCPF.Util.ActorIdentity then
		return SCPF.Util.ActorIdentity(actor)
	end
	if IsValid(actor) and actor.SteamID64 then
		return actor:SteamID64(), actor:Nick()
	end
	return "console", "console"
end

local function audit(actor, action, target, detail)
	if not (SCPF.Audit and SCPF.Audit.Write) then return end
	pcall(SCPF.Audit.Write, actor, action, target or "", detail or "")
end

local function clamp(value, low, high)
	value = tonumber(value) or low
	if value < low then return low end
	if value > high then return high end
	return value
end

local function steamOf(target)
	if type(target) == "string" then
		if target:match("^%d+$") and #target >= 15 and #target <= 20 then return target end
		return nil
	end
	if IsValid(target) and target.IsPlayer and target:IsPlayer() then
		return target:SteamID64()
	end
	return nil
end

local function playerName(target)
	if IsValid(target) and target.IsPlayer and target:IsPlayer() then return target:Nick() end
	return ""
end

--- Finds a connected player by their exact SteamID64. Never guesses.
--- @param steamid64 string
--- @return Player|nil
function Moderation.FindPlayer(steamid64)
	if type(steamid64) ~= "string" then return nil end
	local players = player.GetAll()
	for i = 1, #players do
		if players[i]:SteamID64() == steamid64 then return players[i] end
	end
	return nil
end

local function expiryText(record)
	if not record or not record.expires or record.expires <= 0 then return "permanent" end
	local remaining = math.max(0, record.expires - os.time())
	if remaining < 60 then return ("%ds"):format(math.floor(remaining)) end
	return ("%dm"):format(math.floor(remaining / 60))
end

--- Formats a ban for a kick line or the panel.
--- @param record table
--- @return string
function Moderation.FormatBan(record)
	if type(record) ~= "table" then return "Banned." end
	return ("Banned: %s (%s)"):format(tostring(record.reason or "no reason given"), expiryText(record))
end

--------------------------------------------------------------------------
-- Bans and warnings (pure state)
--------------------------------------------------------------------------

--- @param target Player|string
--- @param minutes number 0 = permanent
--- @param reason string|nil
--- @param actor Player|string|nil
--- @return boolean ok, table|string
function Moderation.Ban(target, minutes, reason, actor)
	local steam = steamOf(target)
	if not steam then return false, "invalid target" end

	local duration = tonumber(minutes)
	if duration == nil or duration % 1 ~= 0 or duration < 0 or duration > MAX_MINUTES then
		return false, "minutes must be 0.." .. MAX_MINUTES
	end

	local clean = sanitize(reason)
	if clean == "" then clean = "no reason given" end
	local actorId = actorIdentity(actor)

	local record = {
		steamid64 = steam,
		name = playerName(target),
		reason = clean,
		created = os.time(),
		expires = duration > 0 and (os.time() + duration * 60) or 0,
		actor = actorId,
	}
	Data.bans[steam] = record
	saveBans()
	audit(actor, "moderation.ban", steam, ("%d minutes: %s"):format(duration, clean))

	if Moderation.BroadcastSnapshots then Moderation.BroadcastSnapshots() end
	local ply = Moderation.FindPlayer(steam)
	if IsValid(ply) then ply:Kick(Moderation.FormatBan(record)) end
	return true, record
end

--- @param steamid64 string
--- @param atTime number|nil
--- @return table|nil record
function Moderation.IsBanned(steamid64, atTime)
	if type(steamid64) ~= "string" then return nil end
	local record = Data.bans[steamid64]
	if not record then return nil end
	if record.expires and record.expires > 0 and record.expires <= (tonumber(atTime) or os.time()) then
		return nil
	end
	return record
end

--- @param steamid64 string
--- @param actor Player|string|nil
--- @return boolean ok, string|nil err
function Moderation.Unban(steamid64, actor)
	if type(steamid64) ~= "string" or not Data.bans[steamid64] then
		return false, "no ban for that SteamID64"
	end
	Data.bans[steamid64] = nil
	saveBans()
	audit(actor, "moderation.unban", steamid64, "")
	if Moderation.BroadcastSnapshots then Moderation.BroadcastSnapshots() end
	return true, nil
end

--- @param target Player|string
--- @param reason string|nil
--- @param actor Player|string|nil
--- @return boolean ok, table|string
function Moderation.Warn(target, reason, actor)
	local steam = steamOf(target)
	if not steam then return false, "invalid target" end
	local clean = sanitize(reason)
	if clean == "" then return false, "a warning needs a reason" end

	local row = {
		steamid64 = steam,
		name = playerName(target),
		reason = clean,
		created = os.time(),
		actor = actorIdentity(actor),
	}
	table.insert(Data.warns.rows, row)
	while #Data.warns.rows > MAX_WARNS do table.remove(Data.warns.rows, 1) end
	saveWarns()
	audit(actor, "moderation.warn", steam, clean)
	if Moderation.BroadcastSnapshots then Moderation.BroadcastSnapshots() end

	local ply = Moderation.FindPlayer(steam)
	if IsValid(ply) then
		ply:PrintMessage(HUD_PRINTTALK or 3, "[SCPF] Warning: " .. clean)
	end
	return true, row
end

--- @param steamid64 string
--- @return table array newest first
function Moderation.GetWarns(steamid64)
	local out = {}
	for i = #Data.warns.rows, 1, -1 do
		if Data.warns.rows[i].steamid64 == steamid64 then
			out[#out + 1] = Data.warns.rows[i]
		end
	end
	return out
end

--------------------------------------------------------------------------
-- Mute / strip
--------------------------------------------------------------------------

--- @param target Player|string|nil
--- @return boolean
function Moderation.IsMuted(target)
	local steam = steamOf(target)
	if not steam then return false end
	local record = Moderation.Muted[steam]
	if not record then return false end
	if record.expires <= os.time() then
		Moderation.Muted[steam] = nil
		return false
	end
	return true, record.expires - os.time(), record.reason
end

--- @param target Player|string|nil
--- @param minutes number
--- @param reason string|nil
--- @param actor Player|string|nil
--- @return boolean ok, string|number
function Moderation.Mute(target, minutes, reason, actor)
	local steam = steamOf(target)
	if not steam then return false, "invalid target" end
	minutes = math.Clamp(tonumber(minutes) or 5, 1, Moderation.MaxMuteMinutes)
	local clean = sanitize(reason or "")
	if clean == "" then clean = "muted by staff" end
	Moderation.Muted[steam] = {
		expires = os.time() + math.floor(minutes * 60),
		reason = clean,
		name = playerName(target),
		actor = actorIdentity(actor),
	}
	audit(actor, "moderation.mute", steam, ("%d min: %s"):format(minutes, clean))
	local ply = Moderation.FindPlayer(steam)
	if IsValid(ply) then
		ply:PrintMessage(HUD_PRINTTALK or 3, ("[SCPF] You are muted for %d minute(s): %s"):format(minutes, clean))
	end
	return true, math.floor(minutes)
end

--- @param target Player|string|nil
--- @param actor Player|string|nil
--- @return boolean ok, string
function Moderation.Unmute(target, actor)
	local steam = steamOf(target)
	if not steam then return false, "invalid target" end
	if not Moderation.Muted[steam] then return false, "that player is not muted" end
	Moderation.Muted[steam] = nil
	audit(actor, "moderation.unmute", steam)
	local ply = Moderation.FindPlayer(steam)
	if IsValid(ply) then ply:PrintMessage(HUD_PRINTTALK or 3, "[SCPF] Your mute was lifted.") end
	return true, "mute lifted"
end

--- @param target Player|string|nil
--- @param actor Player|string|nil
--- @return boolean ok, string
function Moderation.Strip(target, actor)
	local ply = Moderation.FindPlayer(steamOf(target) or "")
	if not IsValid(ply) then return false, "invalid target" end
	if ply.StripWeapons then pcall(ply.StripWeapons, ply, true) end
	audit(actor, "moderation.strip", steamOf(ply))
	return true, "weapons stripped"
end

Moderation.LastDeath = Moderation.LastDeath or {}

--- Seconds until a simple 120-second NLR window expires for this player.
--- @param target Player|string|nil
--- @param window number|nil
--- @return number remaining, number elapsed
function Moderation.NLRRemaining(target, window)
	local steam = steamOf(target)
	if not steam then return 0, 0 end
	local at = Moderation.LastDeath[steam]
	if not at then return 0, 0 end
	local limit = math.max(1, tonumber(window) or 120)
	local elapsed = math.max(0, CurTime() - at)
	return math.max(0, limit - elapsed), elapsed
end

hook.Add("PlayerDeath", "SCPF.Moderation.NLR", function(ply)
	local steam = steamOf(ply)
	if steam then Moderation.LastDeath[steam] = CurTime() end
end)

hook.Add("SCPF.PlayerMuted", "SCPF.Moderation.MuteGate", function(ply)
	return Moderation.IsMuted(ply) and true or false
end)

-- Voice is separate from text chat; this hook is server-side in GMod.
hook.Add("PlayerCanHearPlayersVoice", "SCPF.Moderation.MuteVoice", function(listener, talker)
	if Moderation.IsMuted(talker) then return false end
end)

hook.Add("PlayerDisconnected", "SCPF.Moderation.MuteCleanup", function(ply)
	-- Expiry is time-based; nothing needs deleting on disconnect, and keeping the
	-- record means a reconnect cannot dodge a staff mute.
end)

--------------------------------------------------------------------------
-- Reports (state)
--------------------------------------------------------------------------

local function findReport(id)
	id = tonumber(id)
	for i = 1, #Data.reports.rows do
		if tonumber(Data.reports.rows[i].id) == id then return Data.reports.rows[i], i end
	end
	return nil, nil
end

--- @param ply Player
--- @param reason string
--- @return boolean ok, number|string
function Moderation.CreateReport(ply, reason)
	if not IsValid(ply) or not ply:IsPlayer() then return false, "invalid player" end

	local clean = sanitize(reason)
	if #clean < 5 then return false, "describe what happened (at least 5 characters)" end

	local steam = ply:SteamID64()
	local now = SCPF.Util and SCPF.Util.Now and SCPF.Util.Now() or CurTime()
	local cooldown = tonumber(SCPF.Config and SCPF.Config.GetOr
		and SCPF.Config.GetOr("scpf.moderation.report_cooldown", Moderation.ReportCooldown))
		or Moderation.ReportCooldown
	local last = Moderation.LastReport[ply]
	if last and now - last < cooldown then
		return false, ("wait %ds before reporting again"):format(math.ceil(cooldown - (now - last)))
	end
	Moderation.LastReport[ply] = now

	local current = os.time()
	for i = 1, #Data.reports.rows do
		local row = Data.reports.rows[i]
		if row.steamid64 == steam and row.status ~= "closed" and current - (tonumber(row.created) or 0) < 300 then
			return false, "you already have an open report"
		end
	end

	local id = Data.reports.nextId
	Data.reports.nextId = id + 1

	local row = {
		id = id,
		steamid64 = steam,
		name = ply:Nick(),
		reason = clean,
		created = current,
		status = "open",
	}
	table.insert(Data.reports.rows, row)
	while #Data.reports.rows > MAX_REPORTS do table.remove(Data.reports.rows, 1) end
	saveReports()
	audit(ply, "moderation.report", "", "#" .. id .. ": " .. clean)

	local players = player.GetAll()
	for i = 1, #players do
		local staff = players[i]
		if SCPF.Permissions and SCPF.Permissions.Has and
			SCPF.Permissions.Has(staff, Moderation.Permissions.reports) then
			staff:PrintMessage(HUD_PRINTTALK or 3,
				("[SCPF] Report #%d from %s: %s"):format(id, ply:Nick(), clean))
		end
	end

	if hook and hook.Run then hook.Run("SCPF.ReportCreated", row) end
	Moderation.BroadcastSnapshots()
	return true, id
end

--- @param id number
--- @param actor Player|string
--- @return boolean ok, table|string
function Moderation.ClaimReport(id, actor)
	local row = findReport(id)
	if not row then return false, "no report with that id" end
	if row.status ~= "open" then return false, "that report is already " .. tostring(row.status) end
	local actorId = actorIdentity(actor)
	row.status = "claimed"
	row.claimedBy = actorId
	row.claimedAt = os.time()
	saveReports()
	audit(actor, "moderation.report.claim", "", "#" .. tostring(row.id))
	Moderation.BroadcastSnapshots()
	return true, row
end

--- @param id number
--- @param actor Player|string
--- @param outcome string|nil
--- @return boolean ok, table|string
function Moderation.CloseReport(id, actor, outcome)
	local row = findReport(id)
	if not row then return false, "no report with that id" end
	if row.status == "closed" then return false, "that report is already closed" end
	row.status = "closed"
	row.closedBy = actorIdentity(actor)
	row.closedAt = os.time()
	row.outcome = sanitize(outcome or "closed", 120)
	saveReports()
	audit(actor, "moderation.report.close", "", "#" .. tostring(row.id) .. ": " .. row.outcome)
	Moderation.BroadcastSnapshots()
	return true, row
end

--- @param id number
--- @return table|nil
function Moderation.GetReport(id)
	local row = findReport(id)
	return row
end

--- @return table array
function Moderation.GetReports()
	local out = {}
	for i = 1, #Data.reports.rows do out[i] = Data.reports.rows[i] end
	return out
end

--------------------------------------------------------------------------
-- Player actions
--------------------------------------------------------------------------

--- @param ply Player
--- @param seconds number
--- @param actor Player|string|nil
--- @return boolean ok
function Moderation.Freeze(ply, seconds, actor)
	if not IsValid(ply) or not ply:IsPlayer() then return false end
	local duration = clamp(tonumber(seconds) or 0, 0, 600)
	ply:Freeze(duration > 0)
	if duration > 0 then
		ply:PrintMessage(HUD_PRINTTALK or 3, ("[SCPF] You are frozen for %ds."):format(duration))
		local name = "SCPF.Moderation.Unfreeze." .. tostring(ply:SteamID64())
		timer.Create(name, duration, 1, function()
			if IsValid(ply) then ply:Freeze(false) end
		end)
	else
		ply:PrintMessage(HUD_PRINTTALK or 3, "[SCPF] You are no longer frozen.")
	end
	audit(actor, duration > 0 and "moderation.freeze" or "moderation.unfreeze", ply, duration)
	if Moderation.BroadcastSnapshots then Moderation.BroadcastSnapshots() end
	return true
end

--- Jail is a bounded freeze. Maps without a cell still get a fair timeout.
--- @param ply Player
--- @param seconds number|nil
--- @param actor Player|string|nil
--- @return boolean ok
function Moderation.Jail(ply, seconds, actor)
	if not IsValid(ply) or not ply:IsPlayer() then return false end
	local duration = clamp(tonumber(seconds) or 60, 1, 900)
	Moderation.Freeze(ply, duration, actor)
	audit(actor, "moderation.jail", ply, duration)
	return true
end

--- @param ply Player
--- @param actor Player|string|nil
--- @return boolean ok
function Moderation.Slay(ply, actor)
	if not IsValid(ply) or not ply:IsPlayer() then return false end
	if not ply:Alive() then return false end
	ply:Kill()
	audit(actor, "moderation.slay", ply, "")
	if Moderation.BroadcastSnapshots then Moderation.BroadcastSnapshots() end
	return true
end

--- @param ply Player
--- @param reason string|nil
--- @param actor Player|string|nil
--- @return boolean ok
function Moderation.Kick(ply, reason, actor)
	if not IsValid(ply) or not ply:IsPlayer() then return false end
	local clean = sanitize(reason or "kicked by staff")
	audit(actor, "moderation.kick", ply, clean)
	if Moderation.BroadcastSnapshots then Moderation.BroadcastSnapshots() end
	ply:Kick(clean)
	return true
end

--- Moves an admin to a player for a sit.
--- @param actor Player
--- @param target Player
--- @return boolean ok
function Moderation.Goto(actor, target)
	if not IsValid(actor) or not IsValid(target) then return false end
	local pos = target:GetPos()
	actor:SetPos(Vector(pos.x + 48, pos.y + 48, pos.z + 8))
	audit(actor, "moderation.goto", target, "")
	return true
end

--------------------------------------------------------------------------
-- Snapshots for the admin panel
--------------------------------------------------------------------------

local function snapshotReports()
	local rows = {}
	local total = #Data.reports.rows
	local first = math.max(1, total - 39)
	for i = first, total do rows[#rows + 1] = Data.reports.rows[i] end
	return rows
end

local function snapshotAudit()
	local lines = {}
	if SCPF.Audit and SCPF.Audit.Recent and SCPF.Audit.Format then
		local entries = SCPF.Audit.Recent(40)
		for i = 1, #entries do lines[i] = SCPF.Audit.Format(entries[i]) end
	end
	return lines
end

local SNAPSHOT_PERMISSIONS = {
	"scpf.staff.reports", "scpf.staff.ban", "scpf.staff.warn",
	"scpf.staff.kick", "scpf.staff.freeze", "scpf.staff.jail", "scpf.staff.slay",
	"scpf.staff.mute", "scpf.staff.strip",
}

local function canViewSnapshots(ply)
	if not (SCPF.Permissions and SCPF.Permissions.Has) then return false end
	for i = 1, #SNAPSHOT_PERMISSIONS do
		if SCPF.Permissions.Has(ply, SNAPSHOT_PERMISSIONS[i]) then return true end
	end
	return false
end

local function sendSnapshot(ply)
	if not IsValid(ply) or not ply:IsPlayer() then return end
	if not canViewSnapshots(ply) then return end

	local reports = encode({ reports = snapshotReports() }) or '{"reports":[]}'
	local lines = encode({ lines = snapshotAudit() }) or '{"lines":[]}'
	if #reports > 7000 then reports = '{"reports":[]}' end
	if #lines > 7000 then lines = '{"lines":[]}' end
	SCPF.Net.Send("scpf.admin.reports", ply, { payload = reports })
	SCPF.Net.Send("scpf.admin.audit", ply, { payload = lines })
end

Moderation.SendSnapshots = sendSnapshot

function Moderation.BroadcastSnapshots()
	local players = player.GetAll()
	for i = 1, #players do sendSnapshot(players[i]) end
end

--------------------------------------------------------------------------
-- Commands
--------------------------------------------------------------------------

local function reply(actor, text)
	if IsValid(actor) and actor:IsPlayer() then
		actor:PrintMessage(HUD_PRINTTALK or 3, "[SCPF] " .. tostring(text))
	else
		print("[SCPF] " .. tostring(text))
	end
end

local function canUse(actor, permission)
	if not IsValid(actor) then return true end
	if not (SCPF.Permissions and SCPF.Permissions.Has) then return false end
	local ok, allowed = pcall(SCPF.Permissions.Has, actor, permission)
	return ok and allowed == true
end

local function register(name, def)
	if SCPF.Commands and SCPF.Commands.Register then
		local ok, err = SCPF.Commands.Register(name, def)
		if not ok then log.Error("command %s rejected: %s", name, tostring(err)) end
		return
	end
	concommand.Add(name, function(actor, _, args)
		if not canUse(actor, def.permission) then
			reply(actor, "You do not have permission to use " .. name .. ".")
			return
		end
		local ok, err = pcall(def.run, actor, args, function(text) reply(actor, text) end)
		if not ok then reply(actor, "Command failed: " .. tostring(err)) end
	end)
end

local function parsePlayer(actor, text)
	if SCPF.Commands and SCPF.Commands.ParsePlayer then
		local ply = SCPF.Commands.ParsePlayer(text)
		return ply
	end
	local steam = steamOf(text)
	if steam then return Moderation.FindPlayer(steam) end
	return nil
end

register("scpf_mute", {
	permission = Moderation.Permissions.mute,
	minArgs = 1, maxArgs = 4,
	usage = "scpf_mute <player> [minutes] [reason]",
	description = "Stop a player's text and voice chat for a bounded time.",
	run = function(actor, args, say)
		local ply = parsePlayer(actor, args[1] or "")
		if not IsValid(ply) then return say("Player not found.") end
		local minutes = tonumber(args[2] or "") or 5
		local reason = table.concat(args, " ", 3)
		local ok, result = Moderation.Mute(ply, minutes, reason, actor)
		say(ok and ("Muted " .. ply:Nick() .. " for " .. tostring(result) .. " minute(s).") or tostring(result))
	end,
})

register("scpf_unmute", {
	permission = Moderation.Permissions.mute,
	minArgs = 1, maxArgs = 2,
	usage = "scpf_unmute <player>",
	description = "Lift a staff mute.",
	run = function(actor, args, say)
		local ply = parsePlayer(actor, args[1] or "")
		if not IsValid(ply) then return say("Player not found.") end
		local ok, result = Moderation.Unmute(ply, actor)
		say(ok and ("Unmuted " .. ply:Nick() .. ".") or tostring(result))
	end,
})

register("scpf_strip", {
	permission = Moderation.Permissions.strip,
	minArgs = 1, maxArgs = 2,
	usage = "scpf_strip <player>",
	description = "Remove every weapon from a player.",
	run = function(actor, args, say)
		local ply = parsePlayer(actor, args[1] or "")
		if not IsValid(ply) then return say("Player not found.") end
		local ok, result = Moderation.Strip(ply, actor)
		say(ok and ("Stripped " .. ply:Nick() .. ".") or tostring(result))
	end,
})

register("scpf_ban", {
	permission = Moderation.Permissions.ban,
	minArgs = 2, maxArgs = 10,
	usage = "scpf_ban <player> <minutes> [reason]",
	description = "Ban a player by minutes (0 = permanent).",
	run = function(actor, args, say)
		local target = parsePlayer(actor, args[1])
		local steam = target and target:SteamID64() or steamOf(args[1])
		if not steam then say("No player matched '" .. tostring(args[1]) .. "'.") return false end
		local minutes = tonumber(args[2])
		if not minutes then say("Minutes must be a number (0 = permanent).") return false end
		local reason = table.concat(args, " ", 3)
		local ok, result = Moderation.Ban(target or steam, minutes, reason, actor)
		if not ok then say("Ban failed: " .. tostring(result)) return false end
		say(("Banned %s (%s)."):format(steam, expiryText(result)))
		return true
	end,
})

register("scpf_unban", {
	permission = Moderation.Permissions.unban,
	minArgs = 1, maxArgs = 2,
	usage = "scpf_unban <steamid64> [reason]",
	description = "Remove a stored ban.",
	run = function(actor, args, say)
		local steam = steamOf(args[1])
		if not steam then say("Expected a SteamID64.") return false end
		local ok, err = Moderation.Unban(steam, actor)
		if not ok then say("Unban failed: " .. tostring(err)) return false end
		say("Unbanned " .. steam .. ".")
		return true
	end,
})

register("scpf_warn", {
	permission = Moderation.Permissions.warn,
	minArgs = 2, maxArgs = 10,
	usage = "scpf_warn <player> <reason>",
	description = "Record a warning for an online player.",
	run = function(actor, args, say)
		local target = parsePlayer(actor, args[1])
		if not target then say("No unique player matched '" .. tostring(args[1]) .. "'.") return false end
		local ok, result = Moderation.Warn(target, table.concat(args, " ", 2), actor)
		if not ok then say("Warning failed: " .. tostring(result)) return false end
		say("Warning recorded for " .. target:Nick() .. ".")
		return true
	end,
})

register("scpf_kick", {
	permission = Moderation.Permissions.kick,
	minArgs = 1, maxArgs = 10,
	usage = "scpf_kick <player> [reason]",
	description = "Kick a player.",
	run = function(actor, args, say)
		local target = parsePlayer(actor, args[1])
		if not target then say("No unique player matched '" .. tostring(args[1]) .. "'.") return false end
		Moderation.Kick(target, table.concat(args, " ", 2), actor)
		say("Kicked " .. target:Nick() .. ".")
		return true
	end,
})

register("scpf_freeze", {
	permission = Moderation.Permissions.freeze,
	minArgs = 1, maxArgs = 2,
	usage = "scpf_freeze <player> [seconds, 0 = unfreeze]",
	description = "Freeze or unfreeze a player.",
	run = function(actor, args, say)
		local target = parsePlayer(actor, args[1])
		if not target then say("No unique player matched '" .. tostring(args[1]) .. "'.") return false end
		Moderation.Freeze(target, tonumber(args[2]) or 30, actor)
		say("Freeze updated for " .. target:Nick() .. ".")
		return true
	end,
})

register("scpf_jail", {
	permission = Moderation.Permissions.jail,
	minArgs = 1, maxArgs = 2,
	usage = "scpf_jail <player> [seconds]",
	description = "Freeze a player for a bounded jail sentence.",
	run = function(actor, args, say)
		local target = parsePlayer(actor, args[1])
		if not target then say("No unique player matched '" .. tostring(args[1]) .. "'.") return false end
		Moderation.Jail(target, tonumber(args[2]) or 60, actor)
		say("Jailed " .. target:Nick() .. ".")
		return true
	end,
})

register("scpf_slay", {
	permission = Moderation.Permissions.slay,
	minArgs = 1, maxArgs = 1,
	usage = "scpf_slay <player>",
	description = "Kill a player.",
	run = function(actor, args, say)
		local target = parsePlayer(actor, args[1])
		if not target then say("No unique player matched '" .. tostring(args[1]) .. "'.") return false end
		local ok = Moderation.Slay(target, actor)
		if not ok then say("That player is not alive.") return false end
		say("Slain " .. target:Nick() .. ".")
		return true
	end,
})

register("scpf_reports", {
	permission = Moderation.Permissions.reports,
	minArgs = 0, maxArgs = 0,
	usage = "scpf_reports",
	description = "List recent reports.",
	run = function(actor, args, say)
		local rows = Moderation.GetReports()
		local shown = 0
		for i = #rows, 1, -1 do
			local row = rows[i]
			say(("#%d [%s] %s: %s"):format(tonumber(row.id) or 0, tostring(row.status),
				tostring(row.name or "?"), tostring(row.reason or "")))
			shown = shown + 1
			if shown >= 15 then break end
		end
		if shown == 0 then say("No reports yet.") end
		return true
	end,
})

register("scpf_report_claim", {
	permission = Moderation.Permissions.reports,
	minArgs = 1, maxArgs = 1,
	usage = "scpf_report_claim <id>",
	description = "Claim a report.",
	run = function(actor, args, say)
		local ok, err = Moderation.ClaimReport(tonumber(args[1]), actor)
		if not ok then say("Claim failed: " .. tostring(err)) return false end
		say("Claimed report #" .. tostring(args[1]) .. ".")
		return true
	end,
})

register("scpf_report_close", {
	permission = Moderation.Permissions.reports,
	minArgs = 1, maxArgs = 5,
	usage = "scpf_report_close <id> [outcome]",
	description = "Close a report with an outcome.",
	run = function(actor, args, say)
		local ok, err = Moderation.CloseReport(tonumber(args[1]), actor, table.concat(args, " ", 2))
		if not ok then say("Close failed: " .. tostring(err)) return false end
		say("Closed report #" .. tostring(args[1]) .. ".")
		return true
	end,
})

register("scpf_goto", {
	permission = Moderation.Permissions.reports,
	minArgs = 1, maxArgs = 1,
	usage = "scpf_goto <player>",
	description = "Teleport to a player for a sit.",
	run = function(actor, args, say)
		local target = parsePlayer(actor, args[1])
		if not target then say("No unique player matched '" .. tostring(args[1]) .. "'.") return false end
		if not IsValid(actor) then say("Run this in game.") return false end
		Moderation.Goto(actor, target)
		say("Moved to " .. target:Nick() .. ".")
		return true
	end,
})

register("scpf_sit", {
	permission = Moderation.Permissions.reports,
	minArgs = 1, maxArgs = 1,
	usage = "scpf_sit <player>",
	description = "Teleport to a player to handle a sit (same as scpf_goto).",
	run = function(actor, args, say)
		local target = parsePlayer(actor, args[1])
		if not target then say("No unique player matched '" .. tostring(args[1]) .. "'.") return false end
		if not IsValid(actor) then say("Run this in game.") return false end
		Moderation.Goto(actor, target)
		say("At the sit with " .. target:Nick() .. ".")
		return true
	end,
})

register("scpf_nlr", {
	permission = Moderation.Permissions.reports,
	minArgs = 1, maxArgs = 1,
	usage = "scpf_nlr <player>",
	description = "Show the remaining 120-second NLR window for a player.",
	run = function(actor, args, say)
		local target = parsePlayer(actor, args[1])
		if not target then say("No unique player matched '" .. tostring(args[1]) .. "'.") return false end
		local remaining, elapsed = Moderation.NLRRemaining(target)
		if remaining <= 0 then
			say(("%s is outside the NLR window (%.0fs since death)."):format(target:Nick(), elapsed))
		else
			say(("%s has %.0fs of NLR left."):format(target:Nick(), remaining))
		end
		return true
	end,
})

--------------------------------------------------------------------------
-- Enforcement
--------------------------------------------------------------------------

hook.Add("PlayerInitialSpawn", "SCPF.Moderation.BanCheck", function(ply)
	if not IsValid(ply) then return end
	local record = Moderation.IsBanned(ply:SteamID64(), os.time())
	if record then
		ply:Kick(Moderation.FormatBan(record))
	end
end)

hook.Add("PlayerDisconnected", "SCPF.Moderation.Cleanup", function(ply)
	Moderation.LastReport[ply] = nil
end)

--------------------------------------------------------------------------
-- Network
--------------------------------------------------------------------------

local ACTION_PERMISSION = {
	kick = "kick", ban = "ban", unban = "unban", warn = "warn",
	freeze = "freeze", jail = "jail", slay = "slay",
	mute = "mute", unmute = "mute", strip = "strip",
	claim = "reports", close = "reports", goto = "reports",
}

if SCPF.Net then
	SCPF.Net.Register("scpf.admin.request", {
		direction = "c2s",
		fields = {},
		rate = { limit = 4, window = 2 },
		handler = function(ply)
			sendSnapshot(ply)
		end,
	})

	SCPF.Net.Register("scpf.admin.action", {
		direction = "c2s",
		fields = {
			action = { type = "string", maxLen = 16, required = true },
			target = { type = "string", maxLen = 64 },
			reason = { type = "string", maxLen = MAX_REASON },
			minutes = { type = "number", int = true, min = 0, max = MAX_MINUTES },
			reportId = { type = "number", int = true, min = 1, max = 2147483000 },
		},
		rate = { limit = 10, window = 2 },
		handler = function(ply, payload)
			local action = tostring(payload.action or "")
			local permissionKey = ACTION_PERMISSION[action]
			if not permissionKey then
				audit(ply, "moderation.action.denied", "", action)
				return
			end
			if not canUse(ply, Moderation.Permissions[permissionKey]) then
				audit(ply, "moderation.action.denied", "", action)
				reply(ply, "You do not have permission for that action.")
				return
			end

			local targetPly = payload.target and Moderation.FindPlayer(payload.target) or nil
			local ok, err
			if action == "kick" then
				ok = Moderation.Kick(targetPly, payload.reason, ply)
			elseif action == "ban" then
				ok, err = Moderation.Ban(targetPly or payload.target, payload.minutes or 0, payload.reason, ply)
			elseif action == "unban" then
				ok, err = Moderation.Unban(payload.target, ply)
			elseif action == "warn" then
				ok, err = Moderation.Warn(targetPly or payload.target, payload.reason, ply)
			elseif action == "freeze" then
				ok = Moderation.Freeze(targetPly, 30, ply)
			elseif action == "jail" then
				ok = Moderation.Jail(targetPly, 60, ply)
			elseif action == "slay" then
				ok = Moderation.Slay(targetPly, ply)
			elseif action == "mute" then
				ok, err = Moderation.Mute(targetPly or payload.target, payload.minutes or 5, payload.reason, ply)
			elseif action == "unmute" then
				ok, err = Moderation.Unmute(targetPly or payload.target, ply)
			elseif action == "strip" then
				ok, err = Moderation.Strip(targetPly or payload.target, ply)
			elseif action == "claim" then
				ok, err = Moderation.ClaimReport(payload.reportId, ply)
			elseif action == "close" then
				ok, err = Moderation.CloseReport(payload.reportId, ply, payload.reason)
			elseif action == "goto" then
				ok = IsValid(ply) and IsValid(targetPly) and Moderation.Goto(ply, targetPly)
			end

			if not ok then
				reply(ply, "Action failed: " .. tostring(err or "check the target and try again."))
				audit(ply, "moderation.action.failed", action, tostring(err or ""))
			end
			sendSnapshot(ply)
		end,
	})

	SCPF.Net.Register("scpf.admin.reports", {
		direction = "s2c",
		fields = { payload = { type = "string", maxLen = 7000 } },
	})

	SCPF.Net.Register("scpf.admin.audit", {
		direction = "s2c",
		fields = { payload = { type = "string", maxLen = 7000 } },
	})
end

Moderation.Load()

log.Info("moderation ready (%s)", canPersist() and "json" or "memory")

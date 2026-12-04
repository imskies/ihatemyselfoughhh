--[[----------------------------------------------------------------------------
    moderation_spec.lua -- bans, warnings, reports and `!` chat commands.

    Runs the real `staff/sv_moderation.lua` and `chat/sv_chat_commands.lua`
    against small doubles. Storage is the in-memory fallback (`file` is absent),
    which is exactly the path used when the server's data directory is not
    writable. No engine, no network.
-----------------------------------------------------------------------------]]

local ROOT = os.getenv("SCPF_ROOT") or "scp_foundation/lua/scpf/"
local passed, failed = 0, 0

local function ok(condition, label)
	if condition then
		passed = passed + 1
	else
		failed = failed + 1
		io.write("FAIL: ", label, "\n")
	end
end

local function eq(actual, expected, label)
	if actual == expected then
		passed = passed + 1
	else
		failed = failed + 1
		io.write(("FAIL: %s (expected %q, got %q)\n"):format(label, tostring(expected), tostring(actual)))
	end
end

--------------------------------------------------------------------------
-- Environment
--------------------------------------------------------------------------

_G.SCPF = { Loaded = {}, Failures = {}, Dev = { StrictGlobals = false } }
_G.SERVER = true
_G.CLIENT = false
_G.Msg = function() end
_G.HUD_PRINTTALK = 3
_G.file = nil -- force the in-memory path

local now = 1000
_G.CurTime = function() return now end

_G.hook = { Add = function() end, Run = function() end }
_G.concommand = { Add = function() end }
_G.timer = {
	Create = function() end,
	Exists = function() return false end,
	Remove = function() end,
}

local function newPlayer(id, steam, nick, admin)
	return setmetatable({
		id = id, steam = steam, nick = nick, admin = admin == true, alive = true,
	}, {
		__index = {
			IsPlayer = function() return true end,
			SteamID64 = function(self) return self.steam end,
			Nick = function(self) return self.nick end,
			UserID = function(self) return self.id end,
			Alive = function(self) return self.alive end,
			Freeze = function() end,
			Kill = function(self) self.alive = false end,
			Kick = function(self, reason) self.kicked = reason end,
			PrintMessage = function() end,
			GetPos = function() return { x = 0, y = 0, z = 0 } end,
			SetPos = function() end,
		},
	})
end

local admin = newPlayer(1, "76561198000000001", "Admin", true)
local player = newPlayer(2, "76561198000000002", "Player", false)
local players = { admin, player }

_G.IsValid = function(value) return type(value) == "table" and value.steam ~= nil end
_G.player = { GetAll = function() return players end }
_G.Vector = function(x, y, z) return { x = x, y = y, z = z } end

SCPF.Net = {
	registered = {},
	Register = function(id, def) SCPF.Net.registered[id] = def; return true end,
	Send = function() return true end,
}

SCPF.Config = {
	Get = function() return nil end,
	GetOr = function(_, fallback) return fallback end,
}

SCPF.Permissions = {
	Register = function() return true end,
	Has = function(ply, permission) return ply.admin == true end,
	IsValid = function() return true end,
}

SCPF.Commands = {
	registry = {},
	Register = function(name, def) SCPF.Commands.registry[name] = def; return true end,
	ParsePlayer = function(text)
		for _, ply in ipairs(players) do
			if ply.steam == text or ply.nick == text then return ply end
		end
		return nil
	end,
}

SCPF.Audit = {
	rows = {},
	Write = function(actor, action, target, detail)
		SCPF.Audit.rows[#SCPF.Audit.rows + 1] = {
			actor = actor, action = action, target = target, detail = detail,
		}
	end,
	Recent = function() return {} end,
	Format = function() return "" end,
}

SCPF.Chat = {
	notices = {},
	Notify = function(text) SCPF.Chat.notices[#SCPF.Chat.notices + 1] = tostring(text) end,
}

SCPF.Facility = {
	alerts = {},
	SetAlert = function(level, actor, reason)
		SCPF.Facility.alerts[#SCPF.Facility.alerts + 1] = { level = level, reason = reason }
		return true
	end,
}

assert(loadfile(ROOT .. "core/sh_log.lua"))()
assert(loadfile(ROOT .. "core/sh_util.lua"))()
assert(loadfile(ROOT .. "staff/sv_moderation.lua"))()
assert(loadfile(ROOT .. "chat/sv_chat_commands.lua"))()

local Moderation = SCPF.Moderation
local ChatCommands = SCPF.ChatCommands
ok(Moderation ~= nil, "moderation module loaded")
ok(ChatCommands ~= nil, "chat command module loaded")

--------------------------------------------------------------------------
-- Bans
--------------------------------------------------------------------------

local okBan, record = Moderation.Ban(player, 60, "rdm in d-block", admin)
ok(okBan, "ban accepted")
eq(record.steamid64, player.steam, "ban stores the SteamID64")
ok(Moderation.IsBanned(player.steam, os.time() + 60) ~= nil, "ban is active inside its window")
ok(Moderation.IsBanned(player.steam, os.time() + 3601) == nil, "ban expires after its window")

local okBad = Moderation.Ban(player, -5, "bad", admin)
ok(not okBad, "negative duration refused")

local okUnban = Moderation.Unban(player.steam, admin)
ok(okUnban, "unban accepted")
ok(Moderation.IsBanned(player.steam, os.time()) == nil, "unban removes the record")

local okPerm = Moderation.Ban(player.steam, 0, "permanent", admin)
ok(okPerm, "permanent ban accepted")
ok(Moderation.IsBanned(player.steam, os.time() + 999999) ~= nil, "permanent ban never expires")
ok(Moderation.Unban(player.steam, admin), "cleanup unban")

--------------------------------------------------------------------------
-- Warnings
--------------------------------------------------------------------------

local okWarn = Moderation.Warn(player, "left spawn without a job", admin)
ok(okWarn, "warning accepted")
eq(#Moderation.GetWarns(player.steam), 1, "warning is stored for that SteamID64")
eq(#Moderation.GetWarns("76561198000000009"), 0, "warnings are filtered by SteamID64")

--------------------------------------------------------------------------
-- Reports
--------------------------------------------------------------------------

local badReport, badErr = Moderation.CreateReport(player, "no")
ok(not badReport, "short report refused")
ok(tostring(badErr):find("describe") ~= nil, "short report explains the rule")

local okReport, reportId = Moderation.CreateReport(player, "Admin is not responding to a report")
ok(okReport, "report accepted")
eq(reportId, 1, "first report id is 1")

local again, againErr = Moderation.CreateReport(player, "spam the same report")
ok(not again, "duplicate report refused")
ok(tostring(againErr):find("open report") ~= nil or tostring(againErr):find("wait") ~= nil,
	"duplicate report explains why")

local claimed, claimErr = Moderation.ClaimReport(reportId, admin)
ok(claimed, "report can be claimed")
eq(Moderation.GetReport(reportId).status, "claimed", "claim changes the status")

local closed = Moderation.CloseReport(reportId, admin, "handled")
ok(closed, "claimed report can be closed")
eq(Moderation.GetReport(reportId).status, "closed", "close changes the status")
eq(Moderation.GetReport(reportId).outcome, "handled", "outcome is stored")

local late = Moderation.CloseReport(reportId, admin, "again")
ok(not late, "closed report cannot be closed twice")

--------------------------------------------------------------------------
-- Chat `!` commands
--------------------------------------------------------------------------

local name, args = ChatCommands.Parse("!report player is stuck in a wall")
eq(name, "report", "parser reads the command name")
eq(#args, 6, "parser keeps every argument")
eq(ChatCommands.Parse("hello") == nil, true, "plain chat is not a command")
eq(ChatCommands.Parse("!") == nil, true, "a bare bang is not a command")

local handled = ChatCommands.Handle(admin, "!code red reactor leak")
eq(handled, true, "!code is handled")
eq(#SCPF.Facility.alerts, 1, "!code reaches the facility")
eq(SCPF.Facility.alerts[1].level, "red", "!code carries the level")

local denied = ChatCommands.Handle(player, "!code black")
eq(denied, true, "a denied command is still consumed")
eq(#SCPF.Facility.alerts, 1, "a denied command changes nothing")
ok(#SCPF.Chat.notices > 0 and SCPF.Chat.notices[#SCPF.Chat.notices]:find("permission") ~= nil,
	"denial tells the player why")

now = now + 61
ChatCommands.Handle(player, "!report a second report for testing")
ok(#Moderation.GetReports() >= 2, "!report creates a ticket through the router")

--------------------------------------------------------------------------

print(("%d passed, %d failed"):format(passed, failed))
if failed > 0 then os.exit(1) end

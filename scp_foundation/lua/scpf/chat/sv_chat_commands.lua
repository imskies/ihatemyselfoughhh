--[[----------------------------------------------------------------------------
    SCPF | chat.commands -- `!` commands in the chat box
    ----------------------------------------------------------------------------
    Chat already owns `/` channel prefixes; an unrecognised `/` is deliberately
    handed back to the gamemode so DarkRP/SAM can answer it. `!` is different:
    it is not a chat prefix at all, so without this router a `!report` line is
    spoken to the room as IC text.

    The router is a request handler, not an authority:
      * the command declares its permission, re-checked on the server,
      * a per-player cooldown is enforced before the handler runs,
      * a handler that throws cannot take the chat path down,
      * unknown commands answer the player instead of leaking into IC chat.

    Commands are registered by the modules that own the action. This file only
    parses, gates, rate-limits and dispatches.
-----------------------------------------------------------------------------]]

if SCPF and SCPF.ChatCommands then return end

_G.SCPF = _G.SCPF or {}

local Commands = {}
SCPF.ChatCommands = Commands

local log = SCPF.Log.Child("chat.commands")

Commands.Registry = {}
Commands.Buckets = {}     -- [player] = [name] = last time
Commands.Denied = {}      -- [player] = last denial notice, so refusals cannot flood
Commands.Prefix = "!"
Commands.MaxArgs = 10
Commands.MaxArgLen = 120

--------------------------------------------------------------------------
-- Parsing (pure)
--------------------------------------------------------------------------

--- Splits a `!command arg...` line. Pure so the parser is unit-testable.
--- @param text string
--- @return string|nil name, table args
function Commands.Parse(text)
	if type(text) ~= "string" then return nil, {} end
	local trimmed = text:gsub("^%s+", ""):gsub("%s+$", "")
	if trimmed == "" or trimmed:sub(1, #Commands.Prefix) ~= Commands.Prefix then return nil, {} end

	local body = trimmed:sub(#Commands.Prefix + 1)
	local name, rest = body:match("^(%S*)%s*(.*)$")
	name = tostring(name or ""):lower()
	if name == "" then return nil, {} end
	if not name:match("^[%a][%w_]*$") then return nil, {} end

	local args = {}
	for word in rest:gmatch("%S+") do
		if #args >= Commands.MaxArgs then break end
		args[#args + 1] = word:sub(1, Commands.MaxArgLen)
	end
	return name, args
end

--------------------------------------------------------------------------
-- Helpers
--------------------------------------------------------------------------

local function reply(ply, text)
	if not IsValid(ply) or not ply:IsPlayer() then
		print("[SCPF] " .. tostring(text))
		return
	end
	if SCPF.Chat and SCPF.Chat.Notify then
		SCPF.Chat.Notify(text)
	else
		ply:PrintMessage(HUD_PRINTTALK or 3, "[SCPF] " .. tostring(text))
	end
end

local function hasPermission(ply, permission)
	if not permission then return true end
	if not (SCPF.Permissions and SCPF.Permissions.Has) then return false end
	local ok, allowed = pcall(SCPF.Permissions.Has, ply, permission)
	return ok and allowed == true
end

local function audit(ply, action, detail)
	if not (SCPF.Audit and SCPF.Audit.Write) then return end
	pcall(SCPF.Audit.Write, ply, action, "", tostring(detail or ""))
end

local function cooldownFor(def)
	local seconds = tonumber(def.cooldown)
	if seconds == nil then seconds = 1 end
	if seconds < 0 then seconds = 0 end
	return seconds
end

--------------------------------------------------------------------------
-- Registration and dispatch
--------------------------------------------------------------------------

--- @param name string lowercase command name, without the `!`
--- @param def table { permission, cooldown, run(ply, args, say) }
--- @return boolean ok, string|nil err
function Commands.Register(name, def)
	if type(name) ~= "string" or not name:match("^[%a][%w_]*$") then
		return false, "chat command name must be a word"
	end
	if Commands.Registry[name] then
		return false, "chat command " .. name .. " registered twice"
	end
	if type(def) ~= "table" or type(def.run) ~= "function" then
		return false, name .. ": needs a run function"
	end
	Commands.Registry[name] = {
		name = name,
		permission = def.permission,
		cooldown = cooldownFor(def),
		usage = def.usage or ("!" .. name),
		description = def.description or "",
		run = def.run,
	}
	return true, nil
end

--- Handles one chat line. Returns true when the line was consumed so the chat
--- router can suppress it.
--- @param ply Player
--- @param text string
--- @return boolean handled
function Commands.Handle(ply, text)
	if type(text) ~= "string" then return false end
	if text:sub(1, #Commands.Prefix) ~= Commands.Prefix then return false end

	local name, args = Commands.Parse(text)
	if not name then
		reply(ply, "Unknown chat command. Try !report or !code.")
		return true
	end

	local def = Commands.Registry[name]
	if not def then
		reply(ply, "Unknown chat command: !" .. name)
		return true
	end

	if not hasPermission(ply, def.permission) then
		-- A refusal is a request the client can repeat at packet rate. Notify and
		-- audit once every five seconds per player instead of once per line.
		local now = SCPF.Util.Now()
		local lastDenied = Commands.Denied[ply]
		if not lastDenied or now - lastDenied > 5 then
			Commands.Denied[ply] = now
			reply(ply, "You do not have permission to use !" .. name .. ".")
			audit(ply, "chat.command.denied", name)
		end
		return true
	end

	local now = SCPF.Util.Now()
	Commands.Buckets[ply] = Commands.Buckets[ply] or {}
	local last = Commands.Buckets[ply][name]
	if def.cooldown > 0 and last and now - last < def.cooldown then
		reply(ply, ("Please wait %.0fs before using !%s again."):format(def.cooldown - (now - last), name))
		return true
	end
	Commands.Buckets[ply][name] = now

	local ok, err = pcall(def.run, ply, args, function(message) reply(ply, message) end)
	if not ok then
		log.Error("!%s failed: %s", name, tostring(err))
		reply(ply, "That command failed; see the server console.")
		audit(ply, "chat.command.failed", name .. ": " .. tostring(err))
	end
	return true
end

hook.Add("PlayerDisconnected", "SCPF.ChatCommands.Cleanup", function(ply)
	Commands.Buckets[ply] = nil
	Commands.Denied[ply] = nil
end)

--------------------------------------------------------------------------
-- Built-in commands
--------------------------------------------------------------------------

local ALERTS = { "green", "yellow", "red", "black" }

local function validAlert(value)
	for i = 1, #ALERTS do
		if ALERTS[i] == value then return true end
	end
	return false
end

Commands.Register("code", {
	permission = "scpf.staff.facility",
	cooldown = 1,
	usage = "!code <green|yellow|red|black> [reason]",
	description = "Set the facility alert from chat.",
	run = function(ply, args, say)
		if not (SCPF.Facility and SCPF.Facility.SetAlert) then
			say("The facility module is unavailable.")
			return
		end
		local level = tostring(args[1] or ""):lower()
		if not validAlert(level) then
			say("Usage: !code <green|yellow|red|black> [reason]")
			return
		end
		local reason = table.concat(args, " ", 2)
		local ok, err = SCPF.Facility.SetAlert(level, ply, reason)
		if not ok then
			say("Alert not changed: " .. tostring(err))
			return
		end
		say("Facility alert set to " .. level:upper() .. ".")
	end,
})

Commands.Register("report", {
	cooldown = 30,
	usage = "!report <what happened>",
	description = "Send a report to online staff.",
	run = function(ply, args, say)
		if not (SCPF.Moderation and SCPF.Moderation.CreateReport) then
			say("Reports are unavailable right now.")
			return
		end
		local reason = table.concat(args, " ")
		local ok, idOrErr = SCPF.Moderation.CreateReport(ply, reason)
		if not ok then
			say("Report not sent: " .. tostring(idOrErr))
			return
		end
		say(("Report #%s sent to staff. Stay where you are unless told otherwise."):format(tostring(idOrErr)))
	end,
})

log.Info("chat commands ready (%s)", Commands.Prefix)

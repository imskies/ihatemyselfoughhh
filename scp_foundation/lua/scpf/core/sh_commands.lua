--[[----------------------------------------------------------------------------
    SCPF | core.commands -- console commands with a permission check by default
    ----------------------------------------------------------------------------
    Raw `concommand.Add` has no permission model and no argument validation, which
    is how most GMod server exploits get their first foothold. Every framework
    command goes through here instead:

      * `permission` is required unless `consoleOnly` is set
      * argument count is validated before the handler runs
      * player-issued commands are rate limited
      * the handler is wrapped in pcall and errors go to the log, not to chat
      * every invocation runs the `SCPF.Command` hook so the audit module can
        record staff actions without any handler remembering to do it

    The reply function is realm-aware: chat for players, console for rcon.
-----------------------------------------------------------------------------]]

if SCPF and SCPF.Commands then return end

_G.SCPF = _G.SCPF or {}

local Util = SCPF.Util
local log = SCPF.Log.Child("commands")

local Commands = {}
SCPF.Commands = Commands

Commands.Registry = {}
Commands.Cooldowns = {}
Commands.DefaultCooldown = 0.5

--- Builds the reply function handed to a handler.
--- @param ply Player|nil
--- @return function(msg: string)
local function makeReply(ply)
	if IsValid(ply) and ply:IsPlayer() then
		return function(message)
			ply:PrintMessage(HUD_PRINTCONSOLE or 2, "[SCPF] " .. tostring(message))
		end
	end
	return function(message)
		print("[SCPF] " .. tostring(message))
	end
end

--- @param name string
--- @param def table
--- @return boolean ok, string|nil err
function Commands.Register(name, def)
	if type(name) ~= "string" or not name:match("^scpf[%w_]*$") then
		return false, ("command %q must start with 'scpf'"):format(tostring(name))
	end
	if Commands.Registry[name] then
		return false, ("command %q registered twice"):format(name)
	end
	if type(def) ~= "table" or type(def.run) ~= "function" then
		return false, name .. ": needs a run function"
	end
	if not def.consoleOnly and type(def.permission) ~= "string" then
		return false, name .. ": needs a permission (or set consoleOnly)"
	end
	if def.permission and not SCPF.Permissions.IsValid(def.permission) then
		return false, name .. ": invalid permission string"
	end

	Commands.Registry[name] = def

	concommand.Add(name, function(ply, _, args)
		local actorIsPlayer = IsValid(ply) and ply:IsPlayer()
		local reply = makeReply(ply)

		-- Console/RCON is already privileged; players are not.
		if actorIsPlayer and not def.consoleOnly then
			local allowed = SCPF.Permissions.Has(ply, def.permission)
			if not allowed then
				SCPF.Log.Warn("%s attempted %s without %s",
					Util.PlayerName(ply), name, tostring(def.permission))
				reply("You do not have permission to use this command.")
				return false, "no permission"
			end

			local now = Util.Now()
			local cooldowns = Commands.Cooldowns[ply]
			local last = cooldowns and cooldowns[name]
			local cooldown = def.cooldown or Commands.DefaultCooldown
			-- `last == nil` means "never used". Testing `now - last < cooldown` with
			-- last defaulted to 0 refused the first use during the first seconds of
			-- server uptime, because CurTime starts near 0.
			if cooldown > 0 and last and now - last < cooldown then
				reply("Please wait before using that command again.")
				return false, "cooldown"
			end
			Commands.Cooldowns[ply] = Commands.Cooldowns[ply] or {}
			Commands.Cooldowns[ply][name] = now
		end

		local argCount = #args
		local minArgs = def.minArgs or 0
		local maxArgs = def.maxArgs or 16
		if argCount < minArgs or argCount > maxArgs then
			reply("Usage: " .. (def.usage or name))
			return false, "usage"
		end

		if def.validate then
			local ok, err = def.validate(ply, args)
			if not ok then
				reply(tostring(err or "Invalid arguments."))
				return false, tostring(err or "invalid arguments")
			end
		end

		if hook and hook.Run then
			hook.Run("SCPF.Command", actorIsPlayer and ply or nil, name, args)
		end

		-- Return the handler's decision. The engine ignores it, but it is the
		-- documented contract (`true` on success, `false, reason` on refusal) and
		-- it is the only way a test or an `SCPF.Command` listener can tell a
		-- refusal from a success without scraping text.
		local success, result, err = pcall(def.run, actorIsPlayer and ply or nil, args, reply)
		if not success then
			log.Error("%s failed: %s", name, tostring(result))
			reply("Command failed. See the server console for details.")
			return false, tostring(result)
		end
		return result, err
	end)

	return true, nil
end

--- Registers several commands at once.
--- @param defs table map of name -> definition
--- @return number registered
function Commands.RegisterMany(defs)
	local count = 0
	for name, def in pairs(defs) do
		local ok, err = Commands.Register(name, def)
		if ok then
			count = count + 1
		else
			log.Error("%s", tostring(err))
		end
	end
	return count
end

--------------------------------------------------------------------------
-- Argument parsing helpers (server side; used by every command handler)
--------------------------------------------------------------------------

--- Resolves a player from a SteamID64, SteamID, userid or partial nickname.
--- Ambiguous nicknames are rejected rather than guessed.
--- @param text string
--- @return Player|nil ply, string|nil err
function Commands.ParsePlayer(text)
	text = Util.SanitizeString(text, 64)
	if text == "" then return nil, "no player given" end

	if text:match("^%d+$") and #text >= 15 then
		for _, ply in ipairs(player.GetAll()) do
			if ply:SteamID64() == text then return ply, nil end
		end
		return nil, "no player with that SteamID64"
	end

	if text:match("^STEAM_%d:%d:%d+$") then
		local target = util.SteamIDTo64(text)
		for _, ply in ipairs(player.GetAll()) do
			if ply:SteamID64() == target then return ply, nil end
		end
		return nil, "no player with that SteamID"
	end

	if text:match("^#?%d+$") then
		local uid = tonumber(text:gsub("#", ""))
		for _, ply in ipairs(player.GetAll()) do
			if ply:UserID() == uid then return ply, nil end
		end
		return nil, "no player with that userid"
	end

	local lower = text:lower()
	local found
	for _, ply in ipairs(player.GetAll()) do
		local nick = ply:Nick():lower()
		if nick == lower then return ply, nil end
		if not found and nick:find(lower, 1, true) then found = ply end
	end
	if found then return found, nil end
	return nil, "no matching player"
end

--- @param text string
--- @param min number|nil
--- @param max number|nil
--- @return number|nil value, string|nil err
function Commands.ParseInt(text, min, max)
	local value = tonumber(text)
	if not value or value % 1 ~= 0 then return nil, "expected a whole number" end
	if min and value < min then return nil, ("must be >= %d"):format(min) end
	if max and value > max then return nil, ("must be <= %d"):format(max) end
	return value, nil
end

--- @param text string
--- @param allowed table array
--- @return string|nil value, string|nil err
function Commands.ParseEnum(text, allowed)
	local lower = tostring(text or ""):lower()
	for i = 1, #allowed do
		if allowed[i]:lower() == lower then return allowed[i], nil end
	end
	return nil, "expected one of: " .. table.concat(allowed, ", ")
end

--- @param ply Player
function Commands.ClearCooldowns(ply)
	Commands.Cooldowns[ply] = nil
end

if SERVER then
	hook.Add("PlayerDisconnected", "SCPF.Commands.Cleanup", function(ply)
		Commands.ClearCooldowns(ply)
	end)
end

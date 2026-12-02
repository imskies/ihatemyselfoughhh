--[[----------------------------------------------------------------------------
    tests/harness.lua -- boot the real addon, offline
    ----------------------------------------------------------------------------
    Loads `lua/autorun/scpf.lua` unmodified in a server realm and a client realm,
    then hands the specs a world they can drive: players, timers, the net bus and
    per-realm errors.

    This is a code-path check, not a Garry's Mod server. It proves the files
    compile, the manifest resolves, the core contracts hold and the logic runs.
    It cannot prove rendering, physics or engine serialisation.
-----------------------------------------------------------------------------]]

local Harness = {}

local function repoRoot()
	-- Tests run from the repository root via tests/run.sh.
	return ""
end

local Stub = dofile(repoRoot() .. "tests/gmod_stub.lua")

--- Boots a fresh world with both realms.
--- @param options table|nil { quiet = boolean, skipClient = boolean }
--- @return table world
function Harness.Boot(options)
	options = options or {}

	local world = Stub.NewWorld({
		root = repoRoot() .. "scp_foundation/lua/",
		quiet = options.quiet ~= false,
	})

	local ok, err = pcall(world.Load, world, "SERVER", "autorun/scpf.lua")
	if not ok then error("server boot failed: " .. tostring(err), 0) end

	if not options.skipClient then
		local clientOk, clientErr = pcall(world.Load, world, "CLIENT", "autorun/scpf.lua")
		if not clientOk then error("client boot failed: " .. tostring(clientErr), 0) end
	end

	-- Specs must never depend on a real SQLite file. The sqlite driver is still
	-- syntax-checked and its SQL is asserted separately; behaviour uses memory.
	local server = world.realms.SERVER.SCPF
	if server and server.Persistence and server.Persistence.Use and not options.keepDriver then
		pcall(server.Persistence.Use, "memory")
	end

	return world
end

--- @param world table
--- @param realm string "SERVER" | "CLIENT"
--- @return table SCPF namespace
function Harness.SCPF(world, realm)
	return world.realms[realm].SCPF
end

--- Fires a lifecycle event in both realms, as the engine would.
--- @param world table
--- @param event string
--- @return any
function Harness.Raise(world, event, ...)
	return world:Raise(event, ...)
end

--- Runs a concommand as a player (or console when ply is nil).
--- @param world table
--- @param name string
--- @param ply table|nil
--- @param args table|nil
--- @return boolean ok, any err
function Harness.Command(world, name, ply, args)
	local command = world.concommands[name]
	if not command then return false, "command not registered: " .. tostring(name) end
	-- Return what the handler decided, not merely that it did not raise. A
	-- refused command usually returns false plus a reason, and a harness that
	-- reported `true` for it would make every denial test pass by accident.
	local raised, result, err = pcall(command.callback, ply, name, args or {})
	if not raised then return false, result end
	if result == nil then return true end
	return result and true or false, err
end

--- Boot summary for a realm, or nil.
--- @param world table
--- @param realm string
--- @return table|nil
function Harness.Summary(world, realm)
	local namespace = Harness.SCPF(world, realm)
	return namespace and namespace.Modules and namespace.Modules.Summary or nil
end

--- Fails the test with every realm error recorded so far.
--- @param world table
--- @param context string
function Harness.AssertClean(world, context)
	local errors = world:Errors()
	if #errors > 0 then
		error((context or "realm errors") .. ":\n  " .. table.concat(errors, "\n  "), 2)
	end
end

return Harness

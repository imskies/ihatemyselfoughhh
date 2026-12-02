--[[----------------------------------------------------------------------------
    Minimal SCPF prelude for the roles / persistence / character specs.

    There is no Garry's Mod runtime here, so this file provides exactly the
    engine surface those three modules touch:
      * Config.Get  -> always nil, which exercises every code path's fallback
      * Net          -> recording stub, so a bad Send is visible in the spec
      * Permissions  -> registry + wildcard matcher, matching docs/CONTRACT.md
      * util.*JSON   -> a stash rather than real JSON, because the real encoder
                        only exists inside GMod. JSON correctness is therefore
                        NOT covered by these specs; the validate/serialise logic
                        around it is.

    Run with: $HOME/bin/lua tests/run_roles_persistence_character.lua
-----------------------------------------------------------------------------]]

_G.SCPF = _G.SCPF or {}
SCPF.Root = "scpf"
SCPF.Version = "test"
SCPF.Loaded = {}
SERVER = true
CLIENT = false

local ADDON = "scp_foundation/lua/"

local loaded = {}

function include(path)
	if loaded[path] then return end
	loaded[path] = true
	local chunk = assert(loadfile(ADDON .. path))
	chunk()
end

--------------------------------------------------------------------------
-- Engine stubs
--------------------------------------------------------------------------

function IsValid(value)
	return value ~= nil and value ~= false
end

function Msg(text) io.write(text) end

-- Config.Get returns nil so every module falls back to its documented default.
SCPF.Config = {
	Get = function() return nil end,
	Define = function() return true end,
	Set = function() return true end,
}

-- Network: record sends, never install receivers.
SCPF.Net = {
	Sent = {},
	Registered = {},
	Register = function(id, def) SCPF.Net.Registered[id] = def return true end,
	Send = function(id, target, payload)
		SCPF.Net.Sent[#SCPF.Net.Sent + 1] = { id = id, target = target, payload = payload }
		return true
	end,
}

-- Permissions: the contract's registry + wildcard semantics.
SCPF.Permissions = {
	Registry = {},
	Resolvers = {},
	ClientSet = {},
}

function SCPF.Permissions.Register(perm, def)
	SCPF.Permissions.Registry[perm] = def or {}
	return true
end

function SCPF.Permissions.Matches(granted, requested)
	if granted == "*" or granted == requested then return true end
	local prefix = granted:match("^(.*)%.%*$")
	if not prefix then return false end
	if #requested <= #prefix + 1 then return false end
	return requested:sub(1, #prefix + 1) == prefix .. "."
end

function SCPF.Permissions.Has(ply, perm)
	for granted in pairs(SCPF.Permissions.ClientSet) do
		if SCPF.Permissions.Matches(granted, perm) then return true end
	end
	return false
end

function SCPF.Permissions.HasAny(ply, perms)
	for i = 1, #perms do
		if SCPF.Permissions.Has(ply, perms[i]) then return true end
	end
	return false
end

function SCPF.Permissions.Invalidate() end
function SCPF.Permissions.RegisterResolver() end

-- JSON: stash the table so serialise/deserialise round-trips through the real
-- ValidateData path.
local stashed
util = {
	TableToJSON = function(t) stashed = t return "stashed" end,
	JSONToTable = function() return stashed end,
}

-- Clock used by CurTime()-based guards; specs control it explicitly.
local now = 100
function CurTime() return now end
function AdvanceClock(seconds) now = now + seconds end

--------------------------------------------------------------------------
-- Load the modules under test
--------------------------------------------------------------------------

include("scpf/core/sh_log.lua")
include("scpf/core/sh_util.lua")
include("scpf/core/sh_modules.lua")
include("scpf/roles/sh_departments.lua")
include("scpf/roles/sh_roles.lua")
include("scpf/persistence/sh_persistence.lua")
include("scpf/persistence/sv_driver_memory.lua")
include("scpf/character/sh_character.lua")

-- Silence the logger for readable spec output.
SCPF.Log.SetLevel("error")

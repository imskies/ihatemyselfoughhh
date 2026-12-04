--[[----------------------------------------------------------------------------
    SCP Foundation Framework -- addon entry point
    ----------------------------------------------------------------------------
    This is the ONLY file Garry's Mod loads automatically. It does three things:

      1. Creates the SCPF namespace (the single global this addon owns).
      2. Loads the module loader and the module manifest.
      3. Boots every module in dependency order.

    Everything else lives under lua/scpf/ and is loaded by the module loader, so
    load order is declared in exactly one place: lua/scpf/manifest.lua.

    `_G` is written explicitly so a stray local named SCPF can never silently
    shadow the namespace, and so the dev-only global leak detector in
    core/sh_modules.lua recognises this assignment as intentional.
-----------------------------------------------------------------------------]]

_G.SCPF = _G.SCPF or {}

SCPF.Root = SCPF.Root or "scpf"
-- Addon version: bump this and the fallback in core/sh_modules.lua together.
SCPF.Version = SCPF.Version or "1.1.0"
SCPF.Loaded = SCPF.Loaded or {}
SCPF.Failures = SCPF.Failures or {}

-- The loader and the manifest are the two files the entry point owns. Both are
-- sent to clients because the loader runs on the client too.
if SERVER then
	AddCSLuaFile("scpf/core/sh_modules.lua")
	AddCSLuaFile("scpf/manifest.lua")
end

include("scpf/core/sh_modules.lua")
include("scpf/manifest.lua")

SCPF.Modules.Boot(SCPF.Manifest)

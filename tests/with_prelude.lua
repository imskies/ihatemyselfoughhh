--[[----------------------------------------------------------------------------
    tests/with_prelude.lua -- run a spec that expects the shared globals
    ----------------------------------------------------------------------------
    roles_spec, persistence_spec and character_spec assume `SCPF` plus the
    `check*` helpers already exist, because they were written against
    tests/specs/_prelude.lua. This wrapper provides both, then runs the spec.

    Usage: lua tests/with_prelude.lua tests/specs/roles_spec.lua
-----------------------------------------------------------------------------]]

local specPath = arg and arg[1]
if not specPath then
	io.stderr:write("usage: lua tests/with_prelude.lua <spec.lua>\n")
	os.exit(2)
end

local Support = dofile("tests/support.lua")

local preludeOk, preludeErr = pcall(dofile, "tests/specs/_prelude.lua")
if not preludeOk then
	io.stderr:write("prelude failed: " .. tostring(preludeErr) .. "\n")
	os.exit(1)
end

local ok, err = pcall(dofile, specPath)
if not ok then
	io.stderr:write("spec failed: " .. tostring(err) .. "\n")
	os.exit(1)
end

-- These specs assert through check*() and have no summary of their own.
Support.Finish(specPath)

--[[----------------------------------------------------------------------------
    config_boot_spec.lua -- overrides must exist before boot-time consumers run

    A real defect this catches: `data/scpf/config.json` used to be read on
    `InitPostEntity`, but the persistence driver/prefix, the role backend and the
    team base are resolved at file scope. A file override for any of those was
    silently ignored. This boots the real entry point with a seeded file and
    checks the values that had already been baked in before the old load ran.
-----------------------------------------------------------------------------]]

local Stub = dofile("tests/gmod_stub.lua")

local passed, failed = 0, 0
local function eq(actual, expected, label)
	if actual == expected then passed = passed + 1 else
		failed = failed + 1
		io.write(("FAIL: %s (expected %q, got %q)\n"):format(label, tostring(expected), tostring(actual)))
	end
end

local function ok(condition, label)
	if condition then passed = passed + 1 else
		failed = failed + 1
		io.write("FAIL: ", label, "\n")
	end
end

--------------------------------------------------------------------------
-- Boot with a config file already on disk
--------------------------------------------------------------------------

local world = Stub.NewWorld({ root = "scp_foundation/lua/", quiet = true })
world.files["data/scpf/config.json"] = [[
{
	"scpf.persistence.driver": "memory",
	"scpf.persistence.table_prefix": "test_",
	"scpf.roles.team_base": 500
}
]]

world:Load("SERVER", "autorun/scpf.lua")

local S = world.realms.SERVER.SCPF
ok(S ~= nil, "the server realm booted")

eq(S.Config.Get("scpf.persistence.driver"), "memory", "the override reached the config store")
eq(S.Persistence.GetDriverId(), "memory", "persistence booted with the overridden driver")
eq(S.Persistence.Ready(), true, "the overridden driver is ready")
eq(S.Persistence.GetReport():find("memory", 1, true) ~= nil, true, "the storage report names the driver")
eq(S.Config.Get("scpf.roles.team_base"), 500, "the team-base override reached the config store")
eq(S.Roles.GetTeamIndex("dclass"), 500, "roles created teams at the overridden base")
eq(#world:Errors("SERVER"), 0, "boot produced no realm errors")

print(("%d passed, %d failed"):format(passed, failed))
if failed > 0 then os.exit(1) end

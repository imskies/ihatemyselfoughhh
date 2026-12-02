--[[ Specs for the core runtime. One world is booted and shared, because every
     case exercises a different subsystem and the config definitions must exist. ]]

local assertlib = dofile("tests/assert.lua")
local harness = dofile("tests/harness.lua")
local world = harness.Boot({ quiet = true })

local SCPF = world.realms.SERVER.SCPF
local Config = SCPF.Config
local Net = SCPF.Net
local Perms = SCPF.Permissions
local Modules = SCPF.Modules

local registered = {}
local function registerOnce(perm, def)
	if not registered[perm] then
		registered[perm] = true
		Perms.Register(perm, def)
	end
end

local cases = {
	------------------------------------------------------------------
	-- Configuration
	------------------------------------------------------------------
	["config: defaults were defined at boot"] = function(a)
		a.truthy(Config.Exists("scpf.character.max_slots"), "character.max_slots missing")
		a.truthy(Config.Exists("scpf.chat.ic_radius"), "chat.ic_radius missing")
		a.truthy(Config.Exists("scpf.scp173.speed"), "scp173.speed missing")
		a.equal(Config.Get("scpf.roles.backend"), "auto")
		a.equal(Config.Get("scpf.persistence.table_prefix"), "scpf_")
	end,

	["config: rejects invalid definitions"] = function(a)
		local ok, err = Config.Define({ id = "notscpf.x", type = "boolean", default = true, description = "x" })
		a.falsy(ok)
		a.contains(tostring(err), "scpf.*")

		ok, err = Config.Define({ id = "scpf.test.badtype", type = "wizard", default = true, description = "x" })
		a.falsy(ok, "unknown type should be rejected")

		ok, err = Config.Define({ id = "scpf.test.nodefault", type = "number", description = "x" })
		a.falsy(ok, "invalid default should be rejected")

		ok, err = Config.Define({ id = "scpf.test.noint", type = "number", int = true, default = 1.5, description = "x" })
		a.falsy(ok, "fractional default for an int setting should be rejected")

		Config.Define({ id = "scpf.test.dupe", type = "boolean", default = true, description = "x" })
		ok, err = Config.Define({ id = "scpf.test.dupe", type = "boolean", default = true, description = "x" })
		a.falsy(ok, "duplicate id should be rejected")
		a.contains(tostring(err), "duplicate")
	end,

	["config: validates numbers, strings, enums and tables"] = function(a)
		local ok, value, err = Config.Validate("number", 5, { min = 1, max = 10 })
		a.truthy(ok); a.equal(value, 5)

		ok, _, err = Config.Validate("number", 11, { min = 1, max = 10 })
		a.falsy(ok, "above max must fail"); a.contains(err, "<= 10")

		ok, _, err = Config.Validate("number", 1 / 0, {})
		a.falsy(ok, "infinity must fail")

		ok, _, err = Config.Validate("number", 2.5, { int = true })
		a.falsy(ok, "fractional int must fail")

		ok, _, err = Config.Validate("string", string.rep("x", 40), { maxLen = 32 })
		a.falsy(ok, "over-length string must fail")

		ok, _, err = Config.Validate("string", "bad id!", { pattern = "^[%a_][%w_]*$" })
		a.falsy(ok, "pattern mismatch must fail")

		ok, value = Config.Validate("enum", "red", { values = { "green", "red" } })
		a.truthy(ok); a.equal(value, "red")

		ok = Config.Validate("enum", "blue", { values = { "green", "red" } })
		a.falsy(ok, "value outside enum must fail")

		ok, value = Config.Validate("color", { r = 1, g = 2, b = 3 }, {})
		a.truthy(ok); a.equal(value.a, 255, "alpha should default to 255")

		ok = Config.Validate("color", { r = 300, g = 0, b = 0 }, {})
		a.falsy(ok, "colour channel over 255 must fail")

		ok, value = Config.Validate("list", { "a", "b" }, { item = "string", maxLen = 8 })
		a.truthy(ok); a.equal(#value, 2)

		ok = Config.Validate("list", { "a", "b" }, { item = "string", maxItems = 1 })
		a.falsy(ok, "too many list items must fail")

		ok = Config.Validate("flags", { a = true, b = false }, { keys = { "a" } })
		a.falsy(ok, "unknown flag must fail")
	end,

	["config: bad overrides are rejected, good ones applied"] = function(a)
		local before = Config.Get("scpf.core.autosave_seconds")
		local result = Config.ApplyOverrides({
			["scpf.core.autosave_seconds"] = 600,
			["scpf.core.this_does_not_exist"] = 1,
			["scpf.chat.ic_radius"] = -5,
			["scpf.character.max_slots"] = "three",
		}, "unit-test")

		a.equal(Config.Get("scpf.core.autosave_seconds"), 600, "valid override should apply")
		a.equal(result.applied, 1)
		a.equal(result.rejected, 3, "unknown, out-of-range and wrong-type must all be rejected")
		a.equal(Config.Get("scpf.chat.ic_radius"), 500, "invalid value must not replace the default")

		Config.Set("scpf.core.autosave_seconds", before, { persist = false, silent = true })
	end,

	["config: client-visible payload excludes server settings"] = function(a)
		local payload = Config.GetClientVisible()
		a.truthy(payload["scpf.hud.enabled"] ~= nil, "HUD settings should be client visible")
		a.falsy(payload["scpf.roles.backend"] ~= nil, "role backend must not be sent to clients")
		a.falsy(payload["scpf.persistence.driver"] ~= nil, "persistence driver must not be sent to clients")

		local applied = Config.ApplyClientValues({
			["scpf.roles.backend"] = "darkrp",
			["scpf.hud.enabled"] = false,
		})
		a.equal(applied, 1, "only client-visible values may be applied from a client payload")
		a.equal(Config.Get("scpf.roles.backend"), "auto", "client must not change server settings")
		Config.Set("scpf.hud.enabled", true, { silent = true })
	end,

	------------------------------------------------------------------
	-- Network schemas
	------------------------------------------------------------------
	["net: rejects unknown fields and bad types"] = function(a)
		local fields = {
			slot = { type = "number", int = true, min = 1, max = 8, required = true },
			name = { type = "string", maxLen = 12 },
			mode = { type = "string", enum = { "a", "b" } },
		}

		local ok, clean, err = Net.ValidateFields(fields, { slot = 2, name = "ok", extra = true })
		a.falsy(ok, "unknown key must be rejected"); a.contains(err, "unexpected field")

		ok, _, err = Net.ValidateFields(fields, { slot = "2" })
		a.falsy(ok, "string for a number must be rejected")

		ok, _, err = Net.ValidateFields(fields, {})
		a.falsy(ok, "missing required field must be rejected")

		ok, _, err = Net.ValidateFields(fields, { slot = 99 })
		a.falsy(ok, "out of range must be rejected")

		ok, _, err = Net.ValidateFields(fields, { slot = 1, name = string.rep("x", 13) })
		a.falsy(ok, "over-length string must be rejected")

		ok, _, err = Net.ValidateFields(fields, { slot = 1, mode = "c" })
		a.falsy(ok, "enum violation must be rejected")

		ok, clean = Net.ValidateFields(fields, { slot = 3 })
		a.truthy(ok, "valid payload should pass")
		a.equal(clean.slot, 3)
	end,

	["net: list schema bounds item count and length"] = function(a)
		local fields = {
			grants = { type = "list", maxItems = 3, item = { type = "string", maxLen = 4 } },
		}
		local ok = Net.ValidateFields(fields, { grants = { "a", "bb", "ccc" } })
		a.truthy(ok)

		ok = Net.ValidateFields(fields, { grants = { "a", "b", "c", "d" } })
		a.falsy(ok, "too many items must be rejected")

		ok = Net.ValidateFields(fields, { grants = { "aaaaa" } })
		a.falsy(ok, "over-length item must be rejected")
	end,

	["net: rate limiter allows the limit then blocks, and refills"] = function(a)
		world.clock = 100
		local ply = world:AddPlayer("76561198000000011", "RateLimited")
		local record = { id = "scpf.test.rate", rate = { limit = 2, window = 1 } }

		a.truthy(Net.CheckRate(ply, record), "first message allowed")
		a.truthy(Net.CheckRate(ply, record), "second message allowed")
		a.falsy(Net.CheckRate(ply, record), "third message must be rate limited")

		world.clock = 101.5
		a.truthy(Net.CheckRate(ply, record), "bucket must refill after the window")
	end,

	["net: outbound payloads are validated and bad ones are refused"] = function(a)
		Net.Register("scpf.test.outbound", {
			direction = "s2c",
			fields = { value = { type = "number", min = 0, max = 10 } },
		})
		local ply = world:AddPlayer("76561198000000012", "Outbound")

		local ok, err = Net.Send("scpf.test.outbound", ply, { value = 99 })
		a.falsy(ok, "out-of-range outbound payload must be refused")
		a.contains(tostring(err), "maximum")
	end,

	------------------------------------------------------------------
	-- Permissions
	------------------------------------------------------------------
	["permissions: wildcard matching is exact at the dot"] = function(a)
		a.truthy(Perms.Matches("scpf.staff.ban", "scpf.staff.ban"))
		a.truthy(Perms.Matches("scpf.staff.*", "scpf.staff.ban"))
		a.truthy(Perms.Matches("*", "anything.at.all"))
		a.falsy(Perms.Matches("scpf.staff.*", "scpf.staff"), "a wildcard must not match its own prefix")
		a.falsy(Perms.Matches("scpf.staff.*", "scpf.staffx.ban"), "prefix must end at a dot")
		a.falsy(Perms.Matches("scpf.staff.ban", "scpf.staff.ban.extra"))
	end,

	["permissions: deny by default, admin defaults, superadmin wildcard"] = function(a)
		registerOnce("scpf.test.play", { description = "test", adminByDefault = false })
		registerOnce("scpf.staff.testtool", { description = "test" })

		local normal = world:AddPlayer("76561198000000021", "Normal")
		a.falsy(Perms.Has(normal, "scpf.test.play"))
		a.falsy(Perms.Has(normal, "scpf.staff.testtool"))

		local admin = world:AddPlayer("76561198000000022", "Admin", true, false)
		a.truthy(Perms.Has(admin, "scpf.staff.testtool"), "admin should get staff defaults")
		a.falsy(Perms.Has(admin, "scpf.test.play"), "admin should not get opt-out permissions")

		local superadmin = world:AddPlayer("76561198000000023", "Root", true, true)
		a.truthy(Perms.Has(superadmin, "scpf.test.play"))
		a.equal(select(2, Perms.Has(superadmin, "anything")), "superadmin")
	end,

	["permissions: grants honour expiry"] = function(a)
		registerOnce("scpf.test.granted", { description = "test" })
		registerOnce("scpf.test.expired", { description = "test" })

		local ply = world:AddPlayer("76561198000000024", "Grantee")
		Perms.SetGrants("76561198000000024", {
			{ perm = "scpf.test.granted", expires = 0 },
			{ perm = "scpf.test.expired", expires = os.time() - 60 },
		})

		a.truthy(Perms.Has(ply, "scpf.test.granted"), "permanent grant should apply")
		a.falsy(Perms.Has(ply, "scpf.test.expired"), "expired grant must not apply")
	end,

	["permissions: a resolver grants, and a changed role revokes"] = function(a)
		registerOnce("scpf.role.alpha", { description = "test" })
		registerOnce("scpf.role.beta", { description = "test" })

		local granted = { "scpf.role.alpha" }
		Perms.RegisterResolver("test.roles", function(_, perm)
			for i = 1, #granted do
				if granted[i] == perm then return true end
			end
			return nil
		end, 10)

		local ply = world:AddPlayer("76561198000000025", "RolePlayer")
		a.truthy(Perms.Has(ply, "scpf.role.alpha"))

		granted = { "scpf.role.beta" }
		Perms.Invalidate(ply)
		a.falsy(Perms.Has(ply, "scpf.role.alpha"), "the old role's permission must stop applying")
		a.truthy(Perms.Has(ply, "scpf.role.beta"))
	end,

	------------------------------------------------------------------
	-- Module loader
	------------------------------------------------------------------
	["modules: detects cycles and unknown dependencies"] = function(a)
		local cycle = { modules = {
			{ id = "a", realm = "shared", files = {}, depends = { "b" } },
			{ id = "b", realm = "shared", files = {}, depends = { "a" } },
		} }
		local sorted, err = Modules.Prepare(cycle)
		a.falsy(sorted); a.contains(tostring(err), "cycle")

		local missing = { modules = {
			{ id = "a", realm = "shared", files = {}, depends = { "nope" } },
		} }
		sorted, err = Modules.Prepare(missing)
		a.falsy(sorted); a.contains(tostring(err), "unknown module")

		local selfDep = { modules = {
			{ id = "a", realm = "shared", files = {}, depends = { "a" } },
		} }
		sorted, err = Modules.Prepare(selfDep)
		a.falsy(sorted); a.contains(tostring(err), "itself")
	end,

	["modules: ordering puts dependencies first"] = function(a)
		local manifest = { modules = {
			{ id = "c", realm = "shared", files = {}, depends = { "b" } },
			{ id = "a", realm = "shared", files = {}, depends = {} },
			{ id = "b", realm = "shared", files = {}, depends = { "a" } },
		} }
		local sorted = Modules.Prepare(manifest)
		a.truthy(sorted)
		a.equal(sorted[1].id, "a")
		a.equal(sorted[2].id, "b")
		a.equal(sorted[3].id, "c")
	end,

	["modules: a missing file fails only that module"] = function(a)
		local ok, err = Modules.LoadFile("core/this_file_does_not_exist.lua")
		a.falsy(ok, "missing include must return false")
		a.contains(tostring(err), "include failed")
		a.truthy(SCPF.Failures["core/this_file_does_not_exist.lua"] ~= nil)
	end,

	["modules: both realms booted without failures"] = function(a)
		for _, realm in ipairs({ "SERVER", "CLIENT" }) do
			local summary = world.realms[realm].SCPF.Modules.Summary
			a.truthy(summary, realm .. " did not boot")
			a.equal(summary.failed, 0, realm .. " had failed modules")
			a.equal(summary.skipped, 0, realm .. " had skipped modules")
			a.truthy(summary.loaded > 0, realm .. " loaded nothing")
		end
	end,

	["modules: no realm errors during boot"] = function(a)
		local errors = world:Errors()
		a.equal(#errors, 0, "boot produced realm errors: " .. table.concat(errors, " | "))
	end,
}

--------------------------------------------------------------------------
-- Self-running: the suite runs every spec in its own process.
--------------------------------------------------------------------------
local Support = dofile("tests/support.lua")

local names = {}
for name in pairs(cases) do names[#names + 1] = name end
table.sort(names)

for _, name in ipairs(names) do
	local ok, err = pcall(cases[name], assertlib, harness)
	if ok then
		Support.passed = Support.passed + 1
		io.write("PASS  ", name, "\n")
	else
		Support.failed = Support.failed + 1
		local message = ("FAIL  %s\n        %s"):format(name, tostring(err))
		io.write(message, "\n")
		Support.failures[#Support.failures + 1] = message
	end
end

Support.Finish("core_spec")

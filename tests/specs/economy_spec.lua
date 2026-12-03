--[[----------------------------------------------------------------------------
    economy_spec.lua -- the single money owner

    Runs with plain Lua 5.1 and no engine. Proves the properties that matter:
    (1) the pure rule refuses an overdraft instead of clamping to zero,
    (2) a refused change writes nothing and audits nothing,
    (3) every accepted change writes the balance, one audit row and the event,
    (4) the backend choice follows config and falls back when DarkRP is absent.

    DarkRP itself is not installed here: the adapter is exercised against a
    two-function double, so this verifies the adapter's own logic and the
    registry, not a real DarkRP build.
-----------------------------------------------------------------------------]]

local ROOT = os.getenv("SCPF_ROOT") or "scp_foundation/lua/scpf/"
local passed, failed = 0, 0

local function ok(condition, label)
	if condition then passed = passed + 1 else
		failed = failed + 1
		io.write("FAIL: ", label, "\n")
	end
end

local function eq(actual, expected, label)
	if actual == expected then passed = passed + 1 else
		failed = failed + 1
		io.write(("FAIL: %s (expected %q, got %q)\n"):format(label, tostring(expected), tostring(actual)))
	end
end

--------------------------------------------------------------------------
-- Environment
--------------------------------------------------------------------------

_G.SCPF = { Loaded = {} }
_G.SERVER = true
_G.CLIENT = false
_G.Msg = function() end

local events = {}
_G.hook = {
	Add = function() end,
	Remove = function() end,
	Run = function(name, ...) events[name] = { n = select("#", ...), ... } end,
}

local overrides = {}
SCPF.Config = {
	Get = function(id) return overrides[id] end,
	GetOr = function(id, fallback)
		if overrides[id] ~= nil then return overrides[id] end
		return fallback
	end,
}

-- Audit stub: records the identity the real Audit.Write would derive, so the
-- spec checks the SteamID64 rather than object identity.
local auditRows = {}
SCPF.Audit = {
	Write = function(actor, action, target, detail)
		local id = SCPF.Util.ActorIdentity(actor)
		auditRows[#auditRows + 1] = {
			actor = id,
			action = action,
			target = SCPF.Util.SteamID64(target) or "",
			detail = detail,
		}
		return auditRows[#auditRows]
	end,
}

-- Character double: one active character per player, exactly the shape
-- Character.GetActive returns.
local sessions = {}
SCPF.Character = {
	Sessions = sessions,
	GetActive = function(ply)
		local session = sessions[ply]
		return session and session.active or nil
	end,
}

_G.IsValid = function(value) return type(value) == "table" and value.valid == true end

local function newPlayer(steam, nick)
	return setmetatable({ valid = true, steam = steam, nick = nick }, {
		__index = {
			IsPlayer = function() return true end,
			SteamID64 = function(self) return self.steam end,
			Nick = function(self) return self.nick end,
		},
	})
end

local player = newPlayer("76561198000000011", "Dr. Reyes")
local admin = newPlayer("76561198000000012", "O5 Admin")
sessions[player] = {
	active = { id = 1, slot = 1, name = "Dr. Reyes", job = "researcher", data = { currency = 50 } },
	dirty = false,
}

assert(loadfile(ROOT .. "core/sh_log.lua"))()
assert(loadfile(ROOT .. "core/sh_util.lua"))()
assert(loadfile(ROOT .. "economy/sh_economy.lua"))()
assert(loadfile(ROOT .. "economy/sv_economy.lua"))()

SCPF.Log.SetLevel("error")

local Economy = SCPF.Economy
local Compute = Economy.Compute

--------------------------------------------------------------------------
-- The rule (pure)
--------------------------------------------------------------------------

local okCredit, credited = Compute(100, 25)
ok(okCredit, "credit accepted")
eq(credited, 125, "credit adds to the balance")

local okDebit, debited = Compute(100, -40)
ok(okDebit, "debit accepted")
eq(debited, 60, "debit subtracts from the balance")

local okOverdraft, _, overdraftErr = Compute(100, -101)
eq(okOverdraft, false, "overdraft refused")
eq(overdraftErr, "insufficient funds", "overdraft explains itself")

eq(Compute(100, 0), false, "zero delta refused")
eq(Compute(-1, 10), false, "negative balance refused")
eq(Compute(0 / 0, 10), false, "NaN balance refused")
eq(Compute(10, 0 / 0), false, "NaN delta refused")
eq(Compute(10, math.huge), false, "infinite delta refused")

local okRound, rounded = Compute(0.1, 0.2)
ok(okRound, "fractional change accepted")
eq(rounded, 0.3, "fractional change rounds to hundredths")

eq(Compute(1, 0.001), false, "sub-hundredth change refused")

local okClamp, clamped = Compute(0, 2e12)
ok(okClamp, "oversized credit accepted")
eq(clamped, 1e12, "oversized credit clamps to the ceiling")
eq(Compute(1e12, 500), false, "credit at the ceiling refused")

local okCustom, custom = Compute(0, 500, 250)
ok(okCustom, "custom ceiling accepted")
eq(custom, 250, "custom ceiling clamps")

--------------------------------------------------------------------------
-- Registry
--------------------------------------------------------------------------

eq(Economy.RegisterBackend("character", { Get = function() end, Set = function() end }), false,
	"duplicate backend refused")
eq(Economy.RegisterBackend("bank", { Get = function() end }), false,
	"backend without Set refused")
eq(Economy.RegisterBackend("", { Get = function() end, Set = function() end }), false,
	"backend without an id refused")

--------------------------------------------------------------------------
-- Character backend
--------------------------------------------------------------------------

eq(Economy.Get(player), 50, "Get reads the character blob")
eq(Economy.CanAfford(player, 50), true, "CanAfford accepts an exact balance")
eq(Economy.CanAfford(player, 51), false, "CanAfford rejects one more than the balance")
eq(Economy.CanAfford(player, -1), false, "CanAfford rejects a negative amount")

local stranger = newPlayer("76561198000000013", "Class-D 1234")
eq(Economy.Get(stranger), nil, "Get without a character returns nil")
eq(Economy.CanAfford(stranger, 0), false, "CanAfford without a character is false")
eq(Economy.Apply(stranger, 10, "salary"), false, "Apply without a character refused")

--------------------------------------------------------------------------
-- Apply: the only write path
--------------------------------------------------------------------------

local auditBefore = #auditRows
local applyOk, afterCredit = Economy.Apply(player, 25, "salary")
ok(applyOk, "credit applied")
eq(afterCredit, 75, "credit returns the new balance")
eq(sessions[player].active.data.currency, 75, "credit writes the character blob")
eq(sessions[player].dirty, true, "credit marks the character dirty for the next save")

eq(#auditRows, auditBefore + 1, "credit writes exactly one audit row")
local creditRow = auditRows[#auditRows]
eq(creditRow.action, "economy.credit", "credit audit uses the credit action")
eq(creditRow.actor, "76561198000000011", "credit audit defaults to the player")
eq(creditRow.target, "76561198000000011", "credit audit targets the player")
ok(creditRow.detail:find("+25", 1, true) ~= nil, "audit detail carries the signed delta")
ok(creditRow.detail:find("salary", 1, true) ~= nil, "audit detail carries the reason")

local event = events["SCPF.EconomyChanged"]
ok(event ~= nil, "credit fires SCPF.EconomyChanged")
eq(event[2], 75, "event carries the new balance")
eq(event[3], 50, "event carries the previous balance")

local refusedOk, refusedErr = Economy.Apply(player, -500, "purchase")
eq(refusedOk, false, "overdraft refused through Apply")
eq(refusedErr, "insufficient funds", "Apply reports insufficient funds")
eq(sessions[player].active.data.currency, 75, "refused change leaves the balance alone")
eq(#auditRows, auditBefore + 1, "refused change writes no audit row")

local zeroOk = Economy.Apply(player, 0, "noop")
eq(zeroOk, false, "Apply refuses a zero delta")
eq(Economy.Apply(nil, 10, "salary"), false, "Apply refuses an invalid player")

local debitOk, afterDebit = Economy.Apply(player, -75, "purchase", admin)
ok(debitOk, "debit applied")
eq(afterDebit, 0, "debit can empty the balance")
local debitRow = auditRows[#auditRows]
eq(debitRow.action, "economy.debit", "debit audit uses the debit action")
eq(debitRow.actor, "76561198000000012", "debit audit records the acting admin")
ok(debitRow.detail:find("-75", 1, true) ~= nil, "debit detail carries the signed delta")

local messyOk = Economy.Apply(player, 5, "  pay\nroll  ")
ok(messyOk, "credit with a messy reason accepted")
local messyRow = auditRows[#auditRows]
ok(messyRow.detail:find("payroll", 1, true) ~= nil, "reason is sanitised before the audit")
ok(messyRow.detail:find("\n", 1, true) == nil, "reason carries no control characters")

--------------------------------------------------------------------------
-- Backend selection
--------------------------------------------------------------------------

eq(Economy.SelectBackend().id, "character", "without DarkRP the character backend wins")

_G.DarkRP = {
	money = 0,
	getMoney = function() return _G.DarkRP.money end,
	setMoney = function(_, amount) _G.DarkRP.money = amount end,
}

assert(loadfile(ROOT .. "economy/sv_backend_darkrp.lua"))()
Economy.ResetBackend()

eq(Economy.SelectBackend().id, "darkrp", "auto prefers DarkRP money when present")
eq(Economy.Get(player), 0, "DarkRP balance is read from DarkRP, not the blob")

local darkOk, darkBalance = Economy.Apply(player, 30, "salary")
ok(darkOk, "credit through the DarkRP backend")
eq(darkBalance, 30, "DarkRP credit returns the new balance")
eq(_G.DarkRP.money, 30, "DarkRP credit writes the DarkRP wallet")
eq(sessions[player].active.data.currency, 5, "DarkRP credit leaves the character blob alone")

eq(Economy.Apply(player, -31, "purchase"), false, "DarkRP overdraft refused")
eq(_G.DarkRP.money, 30, "DarkRP refused change leaves the wallet alone")

overrides["scpf.economy.backend"] = "character"
Economy.ResetBackend()
eq(Economy.SelectBackend().id, "character", "configured character backend overrides DarkRP")
eq(Economy.Get(player), 5, "configured character backend reads the blob")

_G.DarkRP = nil
overrides["scpf.economy.backend"] = "darkrp"
Economy.ResetBackend()
eq(Economy.SelectBackend().id, "character", "missing DarkRP falls back to the character backend")

--------------------------------------------------------------------------

print(("%d passed, %d failed"):format(passed, failed))
if failed > 0 then os.exit(1) end

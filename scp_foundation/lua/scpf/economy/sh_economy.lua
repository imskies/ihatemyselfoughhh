--[[----------------------------------------------------------------------------
    SCPF | economy.shared -- the balance rule and the backend registry
    ----------------------------------------------------------------------------
    Currency has exactly one owner. Every change goes through
    `SCPF.Economy.Apply` (server) and every balance read through `Get`; no other
    module may write `data.currency` or a DarkRP wallet.

    Why this file is separate from the server half:
      * `Compute` is the rule -- check first, clamp, round -- and is pure, so the
        specs exercise the exact code the server runs without a player, a
        database or DarkRP;
      * backends are a registry, not a branch: the character blob and DarkRP are
        two interchangeable stores registered under an id, exactly like
        persistence drivers. Adding a third store (a bank table, a licence
        server) does not touch Apply.

    The reference's worst bug class lived here: it credited before checking the
    department balance, so a withdraw loop printed money
    (docs/recon/atlas-risk-register.md 1.1). `Compute` returns the new balance or
    an error and never a half-applied result; the caller writes only on success.
-----------------------------------------------------------------------------]]

if SCPF and SCPF.Economy then return end

_G.SCPF = _G.SCPF or {}

local Util = SCPF.Util

local Economy = {}
SCPF.Economy = Economy

-- Matches the ceiling `Character.ValidateData` enforces on the persisted blob,
-- so a balance can never be written in a state the character loader rejects.
Economy.MaxBalance = 1e12

Economy.Backends = {}
Economy.Backend = nil
Economy.BackendId = nil

--------------------------------------------------------------------------
-- Backend registry
--------------------------------------------------------------------------

--- Registers a balance store. A backend is `Get(ply) -> amount|nil, err` and
--- `Set(ply, amount) -> ok, err`; `detect` says whether it can be used on this
--- server (absent means always available).
--- @param id string
--- @param adapter table
--- @return boolean ok, string|nil err
function Economy.RegisterBackend(id, adapter)
	if type(id) ~= "string" or id == "" or #id > 32 then
		return false, "economy backend id must be a short string"
	end
	if type(adapter) ~= "table" then
		return false, "economy backend must be a table"
	end
	if type(adapter.Get) ~= "function" or type(adapter.Set) ~= "function" then
		return false, id .. ": a backend needs Get and Set"
	end
	if adapter.detect ~= nil and type(adapter.detect) ~= "function" then
		return false, id .. ": detect must be a function"
	end
	if Economy.Backends[id] then
		return false, ("economy backend %q registered twice"):format(id)
	end

	adapter.id = id
	Economy.Backends[id] = adapter
	return true, nil
end

--------------------------------------------------------------------------
-- The rule (pure)
--------------------------------------------------------------------------

--- Computes the result of one balance change.
---   * a negative balance or a non-finite argument is a caller bug, not a debit
---   * a change that would go below zero is refused, never silently clamped to
---     zero (clamping would turn a refused purchase into a partial one)
---   * a change above the ceiling is clamped to it, so a bad credit cannot write
---     a balance the character loader would later reject
---   * amounts are rounded to hundredths so repeated fractional changes cannot
---     drift
--- @param balance number
--- @param delta number
--- @param max number|nil
--- @return boolean ok, number|nil newBalance, string|nil err
function Economy.Compute(balance, delta, max)
	if not Util.IsFiniteNumber(balance) or balance < 0 then
		return false, nil, "balance must be a non-negative number"
	end
	if not Util.IsFiniteNumber(delta) or delta == 0 then
		return false, nil, "delta must be a non-zero number"
	end

	local limit = Util.IsFiniteNumber(max) and max or Economy.MaxBalance
	local newBalance = Util.Round(balance + delta, 2)

	if not Util.IsFiniteNumber(newBalance) then
		return false, nil, "balance out of range"
	end
	if newBalance < 0 then
		return false, nil, "insufficient funds"
	end

	local clamped = false
	if newBalance > limit then
		newBalance = limit
		clamped = true
	end
	if newBalance == balance then
		if clamped then return false, nil, "balance is already at the limit" end
		return false, nil, "delta is below the smallest recorded unit"
	end

	return true, newBalance, nil
end

--- Drops the selected backend so the next read re-resolves it. Used by the
--- specs and by an admin rescan; it never moves money.
function Economy.ResetBackend()
	Economy.Backend = nil
	Economy.BackendId = nil
end

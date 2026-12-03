--[[----------------------------------------------------------------------------
    SCPF | economy.server -- the single money owner
    ----------------------------------------------------------------------------
    Public API (docs/CONTRACT.md):

        SCPF.Economy.Get(ply)                           -> amount|nil, err
        SCPF.Economy.CanAfford(ply, amount)             -> boolean
        SCPF.Economy.Apply(ply, delta, reason[, actor]) -> ok, newBalance|err

    `Apply` is the only write path: it reads, applies the pure rule, writes once,
    records an audit row and fires `SCPF.EconomyChanged` in that order. There is
    no yield between the read and the write, so two Apply calls in one tick
    cannot both pass the funds check, and a failed write never leaves a partial
    balance behind.

    The character backend stores the balance in the active character blob and
    only marks the session dirty; `Character.Save` remains the single SQL writer,
    so money and character data can never be persisted out of step.
-----------------------------------------------------------------------------]]

if SCPF and SCPF.Economy and SCPF.Economy.Booted then return end

_G.SCPF = _G.SCPF or {}
if not SERVER then return end

local Economy = SCPF.Economy
if not Economy then return end

local Util = SCPF.Util
local log = SCPF.Log.Child("economy")

local function cfg(id, fallback)
	if SCPF.Config and SCPF.Config.GetOr then
		return SCPF.Config.GetOr(id, fallback)
	end
	return fallback
end

--- Integer amounts print without a decimal tail; fractional ones keep hundredths.
--- @param value number
--- @return string
local function fmtAmount(value)
	if value % 1 == 0 then return ("%d"):format(value) end
	return ("%.2f"):format(value)
end

--------------------------------------------------------------------------
-- Character backend: the balance lives in the active character blob
--------------------------------------------------------------------------

--- @param ply Player
--- @return table|nil data
local function activeData(ply)
	local Character = SCPF.Character
	if not Character or type(Character.GetActive) ~= "function" then return nil end
	local active = Character.GetActive(ply)
	return active and active.data or nil
end

Economy.RegisterBackend("character", {
	detect = function()
		return SCPF.Character ~= nil and type(SCPF.Character.GetActive) == "function"
	end,

	--- @return number|nil amount, string|nil err
	Get = function(ply)
		local data = activeData(ply)
		if not data then return nil, "no active character" end
		local currency = tonumber(data.currency)
		if not currency then return nil, "character has no balance" end
		return currency, nil
	end,

	--- @return boolean ok, string|nil err
	Set = function(ply, amount)
		local data = activeData(ply)
		if not data then return nil, "no active character" end
		data.currency = amount

		-- Not saved here: the character autosave, death save and disconnect save
		-- all run through Character.Save, which serialises the whole blob. Writing
		-- from this module would be a second SQL writer for the same row.
		local sessions = SCPF.Character.Sessions
		local session = sessions and sessions[ply]
		if session then session.dirty = true end
		return true, nil
	end,
})

--------------------------------------------------------------------------
-- Backend selection
--------------------------------------------------------------------------

--- @param adapter table|nil
--- @return boolean available
local function detected(adapter)
	if not adapter then return false end
	if type(adapter.detect) ~= "function" then return true end
	local ok, result = pcall(adapter.detect)
	return ok and result == true
end

--- Resolves the configured backend once and caches it. Lazy on purpose: the
--- DarkRP adapter registers itself after this file has loaded, so resolving at
--- file scope would always pick the character store.
--- @return table|nil backend, string|nil err
function Economy.SelectBackend()
	if Economy.Backend then return Economy.Backend end

	local configured = tostring(cfg("scpf.economy.backend", "auto") or "auto")
	local darkrp = Economy.Backends.darkrp
	local chosen

	if configured == "character" then
		chosen = Economy.Backends.character
	elseif configured == "darkrp" then
		if detected(darkrp) then
			chosen = darkrp
		else
			log.Warn("economy backend is 'darkrp' but DarkRP money is unavailable; using character balances")
		end
	end

	if not chosen and configured ~= "character" and detected(darkrp) then
		chosen = darkrp
	end
	chosen = chosen or Economy.Backends.character

	if not chosen then return nil, "no economy backend registered" end

	Economy.Backend = chosen
	Economy.BackendId = chosen.id
	log.Info("economy backend: %s", tostring(chosen.id))
	return chosen
end

--------------------------------------------------------------------------
-- Public API
--------------------------------------------------------------------------

--- @param ply Player
--- @return number|nil amount, string|nil err
function Economy.Get(ply)
	if not IsValid(ply) then return nil, "invalid player" end

	local backend, backendErr = Economy.SelectBackend()
	if not backend then return nil, backendErr or "no economy backend" end

	local called, amount, readErr = pcall(backend.Get, ply)
	if not called then
		log.Error("balance read failed for %s: %s", Util.PlayerName(ply), tostring(amount))
		return nil, "balance read failed"
	end
	if not Util.IsFiniteNumber(amount) then
		return nil, readErr or "no balance"
	end

	return amount, nil
end

--- @param ply Player
--- @param amount number
--- @return boolean
function Economy.CanAfford(ply, amount)
	if not Util.IsFiniteNumber(amount) or amount < 0 then return false end
	local balance = Economy.Get(ply)
	if balance == nil then return false end
	return balance >= amount
end

--- One balance change. `delta` is signed: positive credits, negative debits.
--- `actor` is who caused it (defaults to the player) and only affects the audit
--- row; it never changes the amount.
--- @param ply Player
--- @param delta number
--- @param reason string|nil
--- @param actor Player|string|nil
--- @return boolean ok, number|string newBalanceOrErr
function Economy.Apply(ply, delta, reason, actor)
	if not IsValid(ply) then return false, "invalid player" end
	if not Util.IsFiniteNumber(delta) or delta == 0 then
		return false, "delta must be a non-zero number"
	end

	local backend, backendErr = Economy.SelectBackend()
	if not backend then return false, backendErr or "no economy backend" end

	local balance, readErr = Economy.Get(ply)
	if balance == nil then return false, readErr or "no balance" end

	local ok, newBalance, err = Economy.Compute(balance, delta)
	if not ok then return false, err end

	local called, written, writeErr = pcall(backend.Set, ply, newBalance)
	if not called then
		log.Error("balance write failed for %s: %s", Util.PlayerName(ply), tostring(written))
		return false, "balance write failed"
	end
	if written ~= true then
		return false, writeErr or "balance write failed"
	end

	local label = Util.Truncate(Util.SanitizeString(reason or "", 96), 96)
	if label == "" then label = "unspecified" end

	if SCPF.Audit and type(SCPF.Audit.Write) == "function" then
		local sign = delta > 0 and "+" or "-"
		local detail = ("%s%s -> %s (%s)"):format(sign, fmtAmount(math.abs(delta)), fmtAmount(newBalance), label)
		pcall(SCPF.Audit.Write, actor or ply,
			delta > 0 and "economy.credit" or "economy.debit", ply, detail)
	end

	if hook and hook.Run then
		hook.Run("SCPF.EconomyChanged", ply, newBalance, balance, label, actor)
	end

	log.Debug("%s %s: %s -> %s (%s)",
		delta > 0 and "credit" or "debit", Util.PlayerName(ply),
		fmtAmount(balance), fmtAmount(newBalance), label)

	return true, newBalance
end

Economy.Booted = true
log.Info("economy ready (max balance %d)", Economy.MaxBalance)

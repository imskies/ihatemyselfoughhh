--[[----------------------------------------------------------------------------
    SCPF | economy.backend.darkrp -- optional DarkRP wallet
    ----------------------------------------------------------------------------
    The only file that knows where DarkRP keeps money. It registers a backend;
    `economy.server` decides whether to use it, so the rest of the framework
    never tests for DarkRP and never reads a DarkRP var itself.

    When DarkRP money is present, the character blob's `currency` stays untouched
    (zero), so a server cannot end up with two balances for one account.

    Verification limit: DarkRP is not installed in this workspace, so the calls
    below are checked for shape against the documented API, not executed against
    a live DarkRP. `scpf_status` reports the selected backend through the log.
-----------------------------------------------------------------------------]]

if SCPF and SCPF.Economy and SCPF.Economy.HasDarkRPBackend then return end

_G.SCPF = _G.SCPF or {}
if not SERVER then return end

local Economy = SCPF.Economy
if not Economy then return end

local log = SCPF.Log.Child("economy.darkrp")

--- @return boolean
local function detect()
	if type(DarkRP) ~= "table" then return false end
	return type(DarkRP.getMoney) == "function"
		or type(DarkRP.setMoney) == "function"
		or type(DarkRP.addMoney) == "function"
end

--- @param ply Player
--- @return number|nil amount, string|nil err
local function getMoney(ply)
	if type(DarkRP.getMoney) == "function" then
		local ok, amount = pcall(DarkRP.getMoney, ply)
		if ok then return amount, nil end
	end
	if IsValid(ply) and type(ply.getDarkRPVar) == "function" then
		local ok, amount = pcall(ply.getDarkRPVar, ply, "money")
		if ok then return amount, nil end
	end
	return nil, "DarkRP did not return a balance"
end

--- @param ply Player
--- @param amount number
--- @return boolean|nil ok, string|nil err
local function setMoney(ply, amount)
	if type(DarkRP.setMoney) == "function" then
		local ok, err = pcall(DarkRP.setMoney, ply, amount)
		if ok then return true, nil end
		return nil, tostring(err)
	end
	if IsValid(ply) and type(ply.setDarkRPVar) == "function" then
		local ok, err = pcall(ply.setDarkRPVar, ply, "money", amount)
		if ok then return true, nil end
		return nil, tostring(err)
	end
	return nil, "DarkRP has no money setter"
end

local registered, err = Economy.RegisterBackend("darkrp", {
	detect = detect,
	Get = function(ply)
		if not detect() then return nil, "DarkRP money unavailable" end
		return getMoney(ply)
	end,
	Set = function(ply, amount)
		if not detect() then return nil, "DarkRP money unavailable" end
		return setMoney(ply, amount)
	end,
})

if registered then
	Economy.HasDarkRPBackend = true
	log.Info("DarkRP money backend registered")
else
	log.Error("could not register the DarkRP money backend: %s", tostring(err))
end

--[[----------------------------------------------------------------------------
    SCPF | character.client -- character list cache and request helpers
    ----------------------------------------------------------------------------
    Display only. The server decides what exists, what the player may select and
    what gets saved; this file just keeps a decoded copy for the menu.
-----------------------------------------------------------------------------]]

if SCPF and SCPF.Character and SCPF.Character.ClientReady then return end

_G.SCPF = _G.SCPF or {}
local Character = SCPF.Character
if not Character then return end

Character.ClientReady = true
Character.ClientCharacters = Character.ClientCharacters or {}
Character.ClientMaxSlots = Character.ClientMaxSlots or 3
Character.ClientActive = Character.ClientActive or nil

local log = SCPF.Log.Child("character.client")

--- @return table array of {id, slot, name, job}
function Character.GetClientCharacters()
	return Character.ClientCharacters
end

--- @return table|nil
function Character.GetClientActive()
	return Character.ClientActive
end

--- @return number
function Character.GetClientMaxSlots()
	return Character.ClientMaxSlots
end

function Character.RequestList()
	if not SCPF.Net then return end
	SCPF.Net.Send("scpf.char.list.request", nil, {})
end

--- @param slot number
function Character.Select(slot)
	slot = tonumber(slot)
	if type(slot) ~= "number" or slot % 1 ~= 0 or slot < 1 then return end
	if not SCPF.Net then return end
	SCPF.Net.Send("scpf.char.select", nil, { slot = slot })
end

--- @param slot number
--- @param name string
function Character.Create(slot, name)
	if type(slot) ~= "number" or slot % 1 ~= 0 or slot < 1 then return end
	if type(name) ~= "string" then return end
	if not SCPF.Net then return end
	SCPF.Net.Send("scpf.char.create", nil, { slot = slot, name = name })
end

--- @param id number
function Character.Delete(id)
	id = tonumber(id)
	if type(id) ~= "number" or id % 1 ~= 0 or id < 1 then return end
	if not SCPF.Net then return end
	SCPF.Net.Send("scpf.char.delete", nil, { id = id })
end

if SCPF.Net then
	SCPF.Net.Register("scpf.char.list", {
		direction = "s2c",
		fields = {
			payload = { type = "string", maxLen = 8192 },
			maxSlots = { type = "number", int = true, min = 1, max = 8 },
		},
		onReceive = function(payload)
			local decoded = {}
			if type(util) == "table" and type(util.JSONToTable) == "function" then
				local ok, parsed = pcall(util.JSONToTable, payload.payload)
				if ok and type(parsed) == "table" then decoded = parsed end
			end
			Character.ClientCharacters = decoded
			Character.ClientMaxSlots = payload.maxSlots
			hook.Run("SCPF.CharacterListUpdated", decoded)
		end,
	})

	SCPF.Net.Register("scpf.char.active", {
		direction = "s2c",
		fields = {
			active = { type = "boolean" },
			name = { type = "string", maxLen = 64 },
			job = { type = "string", maxLen = 48 },
			slot = { type = "number", int = true, min = 0, max = Character.MaxSlot or 8 },
		},
		onReceive = function(payload)
			if payload.active then
				Character.ClientActive = { name = payload.name, job = payload.job, slot = payload.slot }
			else
				Character.ClientActive = nil
			end
			hook.Run("SCPF.CharacterActiveUpdated", Character.ClientActive)
		end,
	})
end

--- Optional: let the menu ask for the list again after a reconnect.
hook.Add("InitPostEntity", "SCPF.Character.RequestOnJoin", function()
	timer.Simple(1, function()
		if Character.ClientActive == nil and #Character.ClientCharacters == 0 then
			Character.RequestList()
		end
	end)
end)

log.Debug("character client ready")

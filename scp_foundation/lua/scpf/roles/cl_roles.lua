--[[----------------------------------------------------------------------------
    SCPF | roles.client -- read-only mirror of the player's role
    ----------------------------------------------------------------------------
    The client never decides its own role, permissions or access. It keeps a
    copy purely so menus and the HUD can render the right labels without a
    round trip. Any action that matters is re-checked on the server.
-----------------------------------------------------------------------------]]

if SCPF and SCPF.Roles and SCPF.Roles.ClientReady then return end

_G.SCPF = _G.SCPF or {}
if not SCPF.Roles then return end

local Roles = SCPF.Roles
local log = SCPF.Log.Child("roles.client")

Roles.ClientRole = Roles.ClientRole or nil
Roles.ClientReady = true
Roles.CustomJobs = Roles.CustomJobs or {}   -- id -> raw definition for the editor
Roles.CustomIds = Roles.CustomIds or {}

--- Replaces the client's custom job mirror with the server's list. The same
--- `Roles.Register` used for built-ins validates each entry, so a malformed
--- message can only fail to register, never create an unvalidated role.
--- @param list table
function Roles.SetCustomJobs(list)
	for i = 1, #Roles.CustomIds do Roles.Unregister(Roles.CustomIds[i]) end
	Roles.CustomIds = {}
	Roles.CustomJobs = {}

	if type(list) ~= "table" then list = {} end
	for i = 1, #list do
		local raw = list[i]
		if type(raw) == "table" and type(raw.id) == "string"
			and raw.id:match("^custom_[a-z0-9_]+$") then
			local ok = Roles.Register(raw)
			if ok then
				Roles.CustomJobs[raw.id] = raw
				Roles.CustomIds[#Roles.CustomIds + 1] = raw.id
			end
		end
	end
	if hook and hook.Run then hook.Run("SCPF.JobsUpdated", Roles.CustomJobs) end
end

--- Ask the server for the custom job mirror (after a reconnect or a menu open).
function Roles.RequestJobs()
	if not SCPF.Net then return end
	SCPF.Net.Send("scpf.jobs.request", nil, {})
end

--- @param def table raw definition fields; colour/loadout/permissions/access
---              may be arrays or strings, the server normalises them
function Roles.SaveJob(def)
	if type(def) ~= "table" or not SCPF.Net then return end
	local colour = def.colour or { 200, 200, 200 }
	local function listText(value)
		if type(value) == "table" then return table.concat(value, ",") end
		return tostring(value or "")
	end
	SCPF.Net.Send("scpf.jobs.save", nil, {
		id = tostring(def.id or ""),
		name = tostring(def.name or ""),
		department = tostring(def.department or ""),
		rank = tonumber(def.rank) or 1,
		colourR = tonumber(colour[1]) or 200,
		colourG = tonumber(colour[2]) or 200,
		colourB = tonumber(colour[3]) or 200,
		model = tostring(def.model or ""),
		health = tonumber(def.health) or 100,
		armor = tonumber(def.armor) or 0,
		walkSpeed = tonumber(def.walkSpeed) or 240,
		runSpeed = tonumber(def.runSpeed) or 400,
		limit = tonumber(def.limit) or 0,
		salary = tonumber(def.salary) or 0,
		description = tostring(def.description or ""),
		loadout = listText(def.loadout),
		permissions = listText(def.permissions),
		access = listText(def.access),
		whitelisted = def.whitelisted == true,
	})
end

--- @param id string
function Roles.DeleteJob(id)
	if type(id) ~= "string" or not SCPF.Net then return end
	SCPF.Net.Send("scpf.jobs.delete", nil, { id = id })
end

--- @param id string
function Roles.DuplicateJob(id)
	if type(id) ~= "string" or not SCPF.Net then return end
	SCPF.Net.Send("scpf.jobs.duplicate", nil, { id = id })
end

--- @param id string
--- @param enabled boolean
function Roles.SetJobEnabled(id, enabled)
	if type(id) ~= "string" or not SCPF.Net then return end
	SCPF.Net.Send("scpf.jobs.enabled", nil, { id = id, enabled = enabled == true })
end

--- @param roleId string|nil
--- @return table|nil
function Roles.GetClientRole()
	if not Roles.ClientRole then return nil end
	return Roles.ById[Roles.ClientRole]
end

--- @return string|nil
function Roles.GetClientRoleId()
	return Roles.ClientRole
end

--- @return string
function Roles.GetClientRoleName()
	local role = Roles.GetClientRole()
	return role and role.name or "Unassigned"
end

--- Asks the server to move the local player onto a role. The reply is the
--- authoritative sync message, not this call's return value.
--- @param roleId string
function Roles.RequestChange(roleId)
	if type(roleId) ~= "string" or not Roles.ById[roleId] then return false end
	if not SCPF.Net then return false end
	SCPF.Net.Send("scpf.roles.change", nil, { role = roleId })
	return true
end

if SCPF.Net then
	SCPF.Net.Register("scpf.jobs.sync", {
		direction = "s2c",
		fields = {
			payload = { type = "string", maxLen = 8192 },
			first = { type = "boolean" },
			more = { type = "boolean" },
		},
		onReceive = function(payload)
			local list = {}
			if type(util) == "table" and type(util.JSONToTable) == "function" then
				local ok, parsed = pcall(util.JSONToTable, payload.payload)
				if ok and type(parsed) == "table" then list = parsed end
			end

			-- The server splits the mirror into chunks. `first` starts a new
			-- generation; `more` says another chunk is coming. A lone message has
			-- both false (a pre-chunk server) and is applied immediately.
			if payload.first then Roles.PendingJobs = {} end
			Roles.PendingJobs = Roles.PendingJobs or {}
			for i = 1, #list do
				Roles.PendingJobs[#Roles.PendingJobs + 1] = list[i]
			end
			if not payload.more then
				local complete = Roles.PendingJobs
				Roles.PendingJobs = {}
				Roles.SetCustomJobs(complete)
			end
		end,
	})

	SCPF.Net.Register("scpf.roles.sync", {
		direction = "s2c",
		fields = {
			role = { type = "string", maxLen = 48 },
			name = { type = "string", maxLen = 64 },
		},
		onReceive = function(payload)
			Roles.ClientRole = (payload.role ~= "" and payload.role) or nil
			log.Debug("role sync: %s", tostring(Roles.ClientRole))
			hook.Run("SCPF.RoleSynced", Roles.ClientRole)
		end,
	})
end

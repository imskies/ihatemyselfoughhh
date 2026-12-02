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

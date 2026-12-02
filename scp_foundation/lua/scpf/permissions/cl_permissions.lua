--[[----------------------------------------------------------------------------
    SCPF | permissions.client -- display-only mirror
    ----------------------------------------------------------------------------
    The client needs to know whether to draw a button, never whether to allow an
    action. This mirror exists for menus and the HUD; the server re-checks every
    request, so tampering with it gains a player nothing but a button that fails.
-----------------------------------------------------------------------------]]

if SCPF and SCPF.Permissions.ClientInstalled then return end

local Perms = SCPF.Permissions
Perms.ClientInstalled = true

SCPF.Net.Register("scpf.perms.sync", {
	direction = "s2c",
	description = "Server-to-client mirror of the player's effective permissions",
	fields = {
		grants = { type = "list", maxItems = 256,
			item = { type = "string", maxLen = 96 } },
	},
	onReceive = function(payload)
		Perms.SetClientSet(payload.grants)
		if hook and hook.Run then hook.Run("SCPF.Permissions.Changed") end
	end,
})

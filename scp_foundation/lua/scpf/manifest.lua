--[[----------------------------------------------------------------------------
    SCPF | module manifest
    ----------------------------------------------------------------------------
    THE load-order file. Add a feature by adding a module here, not by editing
    the autorun entry point or another module's includes.

    Fields:
      id      unique module id, dot namespaced
      realm   "shared" (both), "server", "client"
      files   paths relative to SCPF.Root ("scpf/")
      depends module ids that must load first; the loader sorts on this
      enabled false to disable a module without deleting it

    Rules enforced by core.modules:
      * ids are unique; unknown/self/cyclic dependencies fail at boot
      * non-client modules may not depend on client-only modules
      * a failed module skips its dependants and nothing else

    Realm note: a shared module is included *separately* in each realm, exactly
    like a GMod sh_ file. Server-only state must never be written into a shared
    module's tables at file scope -- that is how leaks between realms start.
-----------------------------------------------------------------------------]]

SCPF.Manifest = {
	version = 1,
	modules = {
		------------------------------------------------------------------
		-- Core: no gameplay knowledge, reusable by every other module
		------------------------------------------------------------------
		{ id = "core.log", realm = "shared",
			files = { "core/sh_log.lua" }, depends = {} },

		{ id = "core.util", realm = "shared",
			files = { "core/sh_util.lua" }, depends = { "core.log" } },

		{ id = "core.config", realm = "shared",
			files = { "core/sh_config.lua" }, depends = { "core.log", "core.util" } },

		{ id = "core.net", realm = "shared",
			files = { "core/sh_net.lua" }, depends = { "core.log", "core.util", "core.config" } },

		{ id = "core.permissions", realm = "shared",
			files = { "core/sh_permissions.lua" }, depends = { "core.log", "core.util" } },

		{ id = "core.integrations", realm = "shared",
			files = { "core/sh_integrations.lua" }, depends = { "core.log" } },

		{ id = "core.commands", realm = "shared",
			files = { "core/sh_commands.lua" }, depends = { "core.log", "core.permissions" } },

		------------------------------------------------------------------
		-- Configuration: schema first, values second, overrides last
		------------------------------------------------------------------
		{ id = "config.defaults", realm = "shared",
			files = { "config/sh_defaults.lua" }, depends = { "core.config" } },

		{ id = "config.store", realm = "server",
			files = { "config/sv_store.lua" },
			depends = { "config.defaults", "core.net", "core.commands" } },

		------------------------------------------------------------------
		-- Permissions implementations (shared module above owns the registry)
		------------------------------------------------------------------
		{ id = "permissions.server", realm = "server",
			files = { "permissions/sv_permissions.lua" },
			depends = { "core.permissions", "core.net" } },

		{ id = "permissions.client", realm = "client",
			files = { "permissions/cl_permissions.lua" },
			depends = { "core.permissions", "core.net" } },

		------------------------------------------------------------------
		-- Roles: definitions are data, application is server-authoritative
		------------------------------------------------------------------
		{ id = "roles.definitions", realm = "shared",
			files = { "roles/sh_departments.lua", "roles/sh_roles.lua" },
			depends = { "config.defaults", "core.permissions", "core.util" } },

		{ id = "roles.server", realm = "server",
			files = { "roles/sv_roles.lua", "roles/sv_adapter_darkrp.lua" },
			depends = { "roles.definitions", "permissions.server", "core.net", "core.commands" } },

		{ id = "roles.jobs", realm = "server",
			files = { "roles/sv_jobs.lua" },
			depends = { "roles.server", "character.shared", "audit.server", "core.net", "core.commands" } },

		{ id = "roles.client", realm = "client",
			files = { "roles/cl_roles.lua" },
			depends = { "roles.definitions", "permissions.client", "core.net" } },

		------------------------------------------------------------------
		-- Persistence: repository API + swappable drivers
		------------------------------------------------------------------
		{ id = "persistence.api", realm = "shared",
			files = { "persistence/sh_persistence.lua" },
			depends = { "core.log", "core.util" } },

		{ id = "persistence.driver.memory", realm = "server",
			files = { "persistence/sv_driver_memory.lua" },
			depends = { "persistence.api" } },

		{ id = "persistence.driver.sqlite", realm = "server",
			files = { "persistence/sv_driver_sqlite.lua" },
			depends = { "persistence.api", "config.defaults" } },

		{ id = "persistence.server", realm = "server",
			files = { "persistence/sv_persistence.lua" },
			depends = { "persistence.api", "persistence.driver.memory",
				"persistence.driver.sqlite", "config.defaults" } },

		------------------------------------------------------------------
		-- Characters: identity, save/load, respawn
		------------------------------------------------------------------
		{ id = "character.shared", realm = "shared",
			files = { "character/sh_character.lua" },
			depends = { "roles.definitions", "core.util", "core.config" } },

		{ id = "character.server", realm = "server",
			files = { "character/sv_character.lua" },
			depends = { "character.shared", "persistence.server", "roles.server",
				"permissions.server", "core.net" } },

		{ id = "character.client", realm = "client",
			files = { "character/cl_character.lua" },
			depends = { "character.shared", "core.net" } },

		------------------------------------------------------------------
		-- Medical and access control
		------------------------------------------------------------------
		{ id = "medical.shared", realm = "shared",
			files = { "medical/sh_medical.lua" }, depends = { "core.util" } },

		{ id = "medical.server", realm = "server",
			files = { "medical/sv_medical.lua" },
			depends = { "medical.shared", "character.server", "audit.server", "core.net",
				"core.commands", "permissions.server", "config.defaults" } },

		{ id = "keycards.shared", realm = "shared",
			files = { "keycards/sh_keycards.lua" }, depends = { "core.util" } },

		{ id = "keycards.server", realm = "server",
			files = { "keycards/sv_keycards.lua" },
			depends = { "keycards.shared", "roles.server", "audit.server", "core.net",
				"permissions.server", "config.defaults" } },

		------------------------------------------------------------------
		-- Chat
		------------------------------------------------------------------
		{ id = "chat.shared", realm = "shared",
			files = { "chat/sh_chat.lua" }, depends = { "core.util", "roles.definitions" } },

		{ id = "chat.server", realm = "server",
			files = { "chat/sv_chat.lua" },
			depends = { "chat.shared", "core.net", "permissions.server", "character.server" } },

		{ id = "chat.commands", realm = "server",
			files = { "chat/sv_chat_commands.lua" },
			depends = { "chat.server", "facility.server", "core.commands" } },

		{ id = "chat.client", realm = "client",
			files = { "chat/cl_chat.lua" }, depends = { "chat.shared", "core.net" } },

		------------------------------------------------------------------
		-- Interface
		------------------------------------------------------------------
		{ id = "hud.client", realm = "client",
			files = { "hud/cl_hud.lua" }, depends = { "core.net", "config.defaults" } },

		{ id = "menu.client", realm = "client",
			files = { "menu/cl_menu.lua" },
			depends = { "core.net", "roles.definitions", "character.client" } },

		{ id = "menu.scoreboard", realm = "client",
			files = { "menu/cl_scoreboard.lua" },
			depends = { "core.net", "roles.definitions" } },

		------------------------------------------------------------------
		-- Staff: audit trail first, then the commands that write to it
		------------------------------------------------------------------
		{ id = "audit.server", realm = "server",
			files = { "staff/sv_audit.lua" },
			depends = { "persistence.server", "core.log" } },

		{ id = "staff.server", realm = "server",
			files = { "staff/sv_staff.lua" },
			depends = { "core.commands", "audit.server", "character.server", "permissions.server" } },

		{ id = "staff.moderation", realm = "server",
			files = { "staff/sv_moderation.lua" },
			depends = { "staff.server", "audit.server", "core.net", "core.commands" } },

		{ id = "staff.replay", realm = "server",
			files = { "staff/sv_replay.lua" },
			depends = { "core.net", "permissions.server", "core.util" } },

		{ id = "staff.admin", realm = "client",
			files = { "staff/cl_admin.lua" },
			depends = { "core.net", "permissions.client" } },

		------------------------------------------------------------------
		-- Economy: one owner for balances, one path for every change
		------------------------------------------------------------------
		{ id = "economy.shared", realm = "shared",
			files = { "economy/sh_economy.lua" }, depends = { "core.log", "core.util" } },

		{ id = "economy.server", realm = "server",
			files = { "economy/sv_economy.lua" },
			depends = { "economy.shared", "character.server", "audit.server", "core.config" } },

		{ id = "economy.backend.darkrp", realm = "server",
			files = { "economy/sv_backend_darkrp.lua" },
			depends = { "economy.server", "core.integrations" } },

		------------------------------------------------------------------
		-- Facility + containment
		------------------------------------------------------------------
		{ id = "facility.shared", realm = "shared",
			files = { "facility/sh_facility.lua" }, depends = { "core.util", "core.config" } },

		{ id = "facility.server", realm = "server",
			files = { "facility/sv_facility.lua" },
			depends = { "facility.shared", "core.net", "permissions.server", "audit.server" } },

		{ id = "containment.shared", realm = "shared",
			files = { "containment/sh_containment.lua" },
			depends = { "roles.definitions", "facility.shared", "core.util" } },

		{ id = "containment.server", realm = "server",
			files = { "containment/sv_containment.lua" },
			depends = { "containment.shared", "facility.server", "roles.server", "audit.server" } },

		-- One shared state machine; each SCP supplies only its rule and tuning.
		{ id = "scp.base", realm = "server",
			files = { "scp/sv_scp_base.lua" },
			depends = { "containment.server", "core.config" } },

		{ id = "scp.173", realm = "server",
			files = { "scp/sv_scp_173.lua" }, depends = { "scp.base" } },

		{ id = "scp.096", realm = "server",
			files = { "scp/sv_scp_096.lua" }, depends = { "scp.base" } },

		{ id = "scp.bag", realm = "server",
			files = { "scp/sv_scp_bag.lua" }, depends = { "scp.096", "audit.server" } },
	},
}

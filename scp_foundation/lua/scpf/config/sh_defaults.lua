--[[----------------------------------------------------------------------------
    SCPF | config.defaults -- the complete configuration surface
    ----------------------------------------------------------------------------
    Data only. Every value is declared here, validated at boot, and can be
    overridden in `data/scpf/config.json` without touching Lua. Anything an admin
    might reasonably want to tune belongs here, and nothing else does: gameplay
    code should not contain magic numbers.

    `clientVisible = true` is only for values the client needs to *draw* with.
    The server never reads authority from a client value.
-----------------------------------------------------------------------------]]

local Config = SCPF.Config

Config.DefineAll({
	------------------------------------------------------------------
	-- Core
	------------------------------------------------------------------
	{ id = "scpf.core.log_level", type = "enum", default = "info",
		values = { "trace", "debug", "info", "warn", "error" },
		category = "Core", description = "Minimum level written to the console." },

	{ id = "scpf.core.debug", type = "boolean", default = false,
		category = "Core", description = "Verbose diagnostics for development servers." },

	{ id = "scpf.core.autosave_seconds", type = "number", default = 300, min = 30, max = 3600, int = true,
		category = "Core", description = "Seconds between character autosaves." },

	------------------------------------------------------------------
	-- Network
	------------------------------------------------------------------
	{ id = "scpf.net.rate_limit", type = "number", default = 8, min = 1, max = 60, int = true,
		category = "Network", description = "Default client-to-server messages per window." },

	{ id = "scpf.net.rate_window", type = "number", default = 2, min = 0.5, max = 60,
		category = "Network", description = "Default rate-limit window in seconds." },

	{ id = "scpf.net.max_payload_bytes", type = "number", default = 8192, min = 256, max = 32768, int = true,
		category = "Network", description = "Largest accepted decoded payload, in bytes." },

	------------------------------------------------------------------
	-- Persistence
	------------------------------------------------------------------
	{ id = "scpf.persistence.driver", type = "enum", default = "sqlite",
		values = { "sqlite", "memory" }, requiresRestart = true,
		category = "Persistence", description = "Storage driver. Falls back to memory if sqlite fails." },

	{ id = "scpf.persistence.table_prefix", type = "string", default = "scpf_",
		pattern = "^[%a_][%w_]*_$", minLen = 2, maxLen = 24, requiresRestart = true,
		category = "Persistence", description = "Prefix for every framework SQL table." },

	{ id = "scpf.persistence.audit_retention_days", type = "number", default = 30, min = 0, max = 3650, int = true,
		category = "Persistence", description = "Audit rows older than this are pruned at boot (0 disables)." },

	------------------------------------------------------------------
	-- Characters
	------------------------------------------------------------------
	{ id = "scpf.character.max_slots", type = "number", default = 3, min = 1, max = 8, int = true,
		category = "Characters", description = "Character slots per account." },

	{ id = "scpf.character.autoload_slot", type = "number", default = 0, min = 0, max = 8, int = true,
		category = "Characters", description = "Slot loaded automatically on join. 0 opens the selector." },

	{ id = "scpf.character.name_min", type = "number", default = 2, min = 1, max = 32, int = true,
		category = "Characters", description = "Minimum character name length." },

	{ id = "scpf.character.name_max", type = "number", default = 32, min = 2, max = 64, int = true,
		category = "Characters", description = "Maximum character name length." },

	{ id = "scpf.character.respawn_delay", type = "number", default = 5, min = 0, max = 120,
		category = "Characters", description = "Seconds before a dead character respawns." },

	{ id = "scpf.character.select_cooldown", type = "number", default = 3, min = 0, max = 60,
		category = "Characters", description = "Seconds between character selection attempts." },

	------------------------------------------------------------------
	-- Roles
	------------------------------------------------------------------
	{ id = "scpf.roles.backend", type = "enum", default = "auto", values = { "auto", "native", "darkrp" },
		category = "Roles", description = "Job backend. auto uses DarkRP when it is installed." },

	{ id = "scpf.roles.team_base", type = "number", default = 200, min = 100, max = 900, int = true,
		requiresRestart = true, category = "Roles",
		description = "First team index used when the framework creates its own teams." },

	{ id = "scpf.roles.change_cooldown", type = "number", default = 30, min = 0, max = 600,
		category = "Roles", description = "Seconds between job changes." },

	{ id = "scpf.roles.default_job", type = "string", default = "dclass", minLen = 1, maxLen = 32,
		pattern = "^[%a_][%w_]*$", category = "Roles",
		description = "Role assigned to a brand new character." },

	------------------------------------------------------------------
	-- Chat
	------------------------------------------------------------------
	{ id = "scpf.chat.enabled", type = "boolean", default = true,
		category = "Chat", description = "Master switch for framework chat channels." },

	{ id = "scpf.chat.ic_radius", type = "number", default = 500, min = 50, max = 5000,
		category = "Chat", description = "Range in units for in-character speech." },

	{ id = "scpf.chat.local_radius", type = "number", default = 1000, min = 50, max = 8000,
		category = "Chat", description = "Range in units for local out-of-character chat." },

	{ id = "scpf.chat.rate_limit", type = "number", default = 4, min = 1, max = 20, int = true,
		category = "Chat", description = "Messages per rate window per player." },

	{ id = "scpf.chat.rate_window", type = "number", default = 5, min = 1, max = 60,
		category = "Chat", description = "Chat rate-limit window in seconds." },

	{ id = "scpf.chat.allow_global_ooc", type = "boolean", default = true,
		category = "Chat", description = "Allow the global /ooc channel." },

	------------------------------------------------------------------
	-- HUD (client display only)
	------------------------------------------------------------------
	{ id = "scpf.hud.enabled", type = "boolean", default = true, clientVisible = true,
		category = "HUD", description = "Draw the framework HUD." },

	{ id = "scpf.hud.show_alert_banner", type = "boolean", default = true, clientVisible = true,
		category = "HUD", description = "Draw the facility alert banner." },

	{ id = "scpf.hud.accent_color", type = "color", default = { r = 92, g = 163, b = 255, a = 255 },
		clientVisible = true, category = "HUD", description = "Primary HUD accent colour." },

	------------------------------------------------------------------
	-- Economy
	------------------------------------------------------------------
	{ id = "scpf.economy.backend", type = "enum", default = "auto",
		values = { "auto", "character", "darkrp" }, requiresRestart = true,
		category = "Economy",
		description = "Where balances live. auto uses DarkRP money when it is installed." },

	------------------------------------------------------------------
	-- Facility
	------------------------------------------------------------------
	{ id = "scpf.facility.default_alert", type = "enum", default = "green",
		values = { "green", "yellow", "red", "black" },
		category = "Facility", description = "Alert level applied on map start." },

	{ id = "scpf.facility.alarm_sound", type = "string", default = "", maxLen = 200, allowEmpty = true,
		category = "Facility", description = "Sound path for alarms. Empty disables sound (asset is external)." },

	{ id = "scpf.facility.alarm_interval", type = "number", default = 20, min = 5, max = 300,
		category = "Facility", description = "Seconds between alarm repeats while at red or black." },

	------------------------------------------------------------------
	-- Containment
	------------------------------------------------------------------
	{ id = "scpf.containment.auto_recontain_seconds", type = "number", default = 0, min = 0, max = 3600,
		category = "Containment", description = "Automatically recontain a breach after N seconds (0 = manual)." },

	{ id = "scpf.containment.breach_alert", type = "enum", default = "red",
		values = { "yellow", "red", "black" },
		category = "Containment", description = "Alert level raised when an SCP breaches." },

	{ id = "scpf.containment.breach_cooldown", type = "number", default = 120, min = 0, max = 1800,
		category = "Containment", description = "Seconds before the same SCP may breach again." },

	------------------------------------------------------------------
	-- SCP-173
	------------------------------------------------------------------
	{ id = "scpf.scp173.freeze_when_observed", type = "boolean", default = true,
		category = "SCP-173", description = "Freeze the subject while a living player can see it." },

	{ id = "scpf.scp173.speed", type = "number", default = 420, min = 50, max = 1200,
		category = "SCP-173", description = "Run speed while unobserved." },

	{ id = "scpf.scp173.kill_range", type = "number", default = 90, min = 32, max = 400,
		category = "SCP-173", description = "Distance at which contact kills." },

	{ id = "scpf.scp173.observation_fov", type = "number", default = 100, min = 30, max = 180,
		category = "SCP-173", description = "Field of view that counts as observing the subject." },

	{ id = "scpf.scp173.observation_range", type = "number", default = 1500, min = 200, max = 6000,
		category = "SCP-173", description = "Maximum distance at which a player counts as observing." },

	{ id = "scpf.scp173.kill_cooldown", type = "number", default = 1.5, min = 0.2, max = 30,
		category = "SCP-173", description = "Seconds between contact kills per victim." },

	------------------------------------------------------------------
	-- SCP-096
	------------------------------------------------------------------
	{ id = "scpf.scp096.enrage_seconds", type = "number", default = 60, min = 5, max = 600,
		category = "SCP-096", description = "How long the subject stays enraged after being sighted." },

	{ id = "scpf.scp096.speed", type = "number", default = 600, min = 100, max = 1200,
		category = "SCP-096", description = "Run speed while enraged." },

	{ id = "scpf.scp096.kill_range", type = "number", default = 85, min = 32, max = 400,
		category = "SCP-096", description = "Distance at which the subject kills its target." },

	{ id = "scpf.scp096.kill_cooldown", type = "number", default = 1.5, min = 0.2, max = 30,
		category = "SCP-096", description = "Seconds between two kills by the same subject." },

	{ id = "scpf.scp096.sight_fov", type = "number", default = 45, min = 10, max = 120,
		category = "SCP-096", description = "Aim cone that triggers a sighting." },

	{ id = "scpf.scp096.sight_range", type = "number", default = 3000, min = 200, max = 8000,
		category = "SCP-096", description = "Maximum sighting distance." },

	------------------------------------------------------------------
	-- Staff
	------------------------------------------------------------------
	{ id = "scpf.staff.grant_max_minutes", type = "number", default = 10080, min = 0, max = 525600, int = true,
		category = "Staff", description = "Longest temporary permission grant, in minutes (0 = permanent only)." },

	------------------------------------------------------------------
	-- Containment gating (0 disables a gate)
	------------------------------------------------------------------
	{ id = "scpf.containment.min_players", type = "number", default = 2, min = 0, max = 128, int = true,
		category = "Containment",
		description = "Players required before a breach may start (0 = always allow)." },

	{ id = "scpf.scp173.interval", type = "number", default = 0.25, min = 0.05, max = 2,
		category = "SCP-173", description = "Seconds between movement/observation ticks." },

	{ id = "scpf.scp096.interval", type = "number", default = 0.2, min = 0.05, max = 2,
		category = "SCP-096", description = "Seconds between sighting checks." },

	------------------------------------------------------------------
	-- SCP combat and the 096 bag
	------------------------------------------------------------------
	{ id = "scpf.scp096.bag_chance", type = "number", default = 0.35, min = 0, max = 1,
		category = "SCP-096", description = "Chance one bag attempt succeeds (0 never, 1 always)." },

	{ id = "scpf.scp096.bag_seconds", type = "number", default = 300, min = 0, max = 3600, int = true,
		category = "SCP-096", description = "Seconds the bag stays on (0 = until removed)." },

	{ id = "scpf.scp096.bag_range", type = "number", default = 120, min = 32, max = 400,
		category = "SCP-096", description = "Maximum distance for a bag attempt." },

	{ id = "scpf.scp173.swep_range", type = "number", default = 90, min = 32, max = 300,
		category = "SCP-173", description = "Range of the 173 melee SWEP." },

	{ id = "scpf.scp173.swep_cooldown", type = "number", default = 1.5, min = 0.2, max = 10,
		category = "SCP-173", description = "Seconds between 173 SWEP attacks." },

	{ id = "scpf.scp173.swep_damage", type = "number", default = 100, min = 1, max = 1000, int = true,
		category = "SCP-173", description = "Damage dealt by the 173 SWEP." },

	{ id = "scpf.scp096.swep_range", type = "number", default = 85, min = 32, max = 300,
		category = "SCP-096", description = "Range of the 096 melee SWEP." },

	{ id = "scpf.scp096.swep_cooldown", type = "number", default = 1.5, min = 0.2, max = 10,
		category = "SCP-096", description = "Seconds between 096 SWEP attacks." },

	{ id = "scpf.scp096.swep_damage", type = "number", default = 80, min = 1, max = 1000, int = true,
		category = "SCP-096", description = "Damage dealt by the 096 SWEP." },

	------------------------------------------------------------------
	-- Medical
	------------------------------------------------------------------
	{ id = "scpf.medical.enabled", type = "boolean", default = true,
		category = "Medical", description = "Enable the medical state machine." },

	{ id = "scpf.medical.bleedout_seconds", type = "number", default = 120, min = 10, max = 900, int = true,
		category = "Medical", description = "Seconds a downed player has before dying." },

	{ id = "scpf.medical.revive_seconds", type = "number", default = 15, min = 1, max = 120, int = true,
		category = "Medical", description = "Seconds between revive attempts on the same patient." },

	{ id = "scpf.medical.revive_health", type = "number", default = 35, min = 1, max = 500, int = true,
		category = "Medical", description = "Health a revived player stands up with." },

	{ id = "scpf.medical.heal_amount", type = "number", default = 40, min = 1, max = 500, int = true,
		category = "Medical", description = "Health restored by one treatment." },

	{ id = "scpf.medical.damage_per_tick", type = "number", default = 2, min = 0, max = 50,
		category = "Medical", description = "Bleeding damage per interval while injured." },

	{ id = "scpf.medical.interval", type = "number", default = 1, min = 0.2, max = 10,
		category = "Medical", description = "Seconds between bleeding ticks." },

	{ id = "scpf.medical.down_threshold", type = "number", default = 20, min = 1, max = 100, int = true,
		category = "Medical", description = "Health at or below which a player goes down instead of dying." },

	------------------------------------------------------------------
	-- Keycards
	------------------------------------------------------------------
	{ id = "scpf.keycards.pin_cooldown", type = "number", default = 2, min = 0, max = 60,
		category = "Keycards", description = "Seconds between PIN attempts on one keypad." },

	{ id = "scpf.keycards.pin_attempts", type = "number", default = 3, min = 1, max = 20, int = true,
		category = "Keycards", description = "Wrong PIN attempts before a short lockout." },

	------------------------------------------------------------------
	-- Moderation
	------------------------------------------------------------------
	{ id = "scpf.moderation.report_cooldown", type = "number", default = 60, min = 1, max = 600, int = true,
		category = "Moderation", description = "Seconds between reports from one player." },

	------------------------------------------------------------------
	-- HUD extras
	------------------------------------------------------------------
	{ id = "scpf.hud.show_health", type = "boolean", default = true, clientVisible = true,
		category = "HUD", description = "Draw health and armour bars on the identity card." },

	{ id = "scpf.hud.show_department", type = "boolean", default = true, clientVisible = true,
		category = "HUD", description = "Draw the department line on the identity card." },

	{ id = "scpf.menu.f4_enabled", type = "boolean", default = true, clientVisible = true,
		category = "Menu", description = "Open the personnel terminal with F4." },
})

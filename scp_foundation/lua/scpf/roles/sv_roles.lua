--[[----------------------------------------------------------------------------
    SCPF | roles.server -- the only place a role is applied to a player
    ----------------------------------------------------------------------------
    Everything here is server-authoritative. The client asks "may I be this
    role?" through `scpf.roles.change`; the server decides using live player
    counts, staff status, playtime and the role's own permissions. The client's
    copy of the role table is display data only.

    Retained from the reference: a job owns a model and a kit, and a character
    must survive a job change (reference `atlas_character`).
    Redesigned: no `customCheck` closures, no direct `RPExtraTeams` reads, no
    job table that can be indexed with a client-supplied team id before it is
    validated.
-----------------------------------------------------------------------------]]

if SCPF and SCPF.Roles and SCPF.Roles.Apply then return end

_G.SCPF = _G.SCPF or {}
if not SCPF.Roles then return end

-- `Roles` is the shared registry table; the methods below are the server half.
local Roles = SCPF.Roles
local log = SCPF.Log.Child("roles")

local TEAM_SPECTATOR = 1
local DEFAULT_TEAM_BASE = 200

Roles.ActiveRole = Roles.ActiveRole or {}    -- ply -> roleId
Roles.LastChange = Roles.LastChange or {}    -- ply -> CurTime of last change
Roles.TeamIndex = Roles.TeamIndex or {}
Roles.TeamToRole = Roles.TeamToRole or {}    -- team index -> roleId

local function cfg(id, fallback)
	return SCPF.Config.GetOr(id, fallback)
end

--------------------------------------------------------------------------
-- Teams
--------------------------------------------------------------------------

--- Creates one GMod team per role. Idempotent: safe to call on a live reload.
--- @return number created
function Roles.CreateTeams()
	local base = cfg("scpf.roles.team_base", DEFAULT_TEAM_BASE)
	if type(base) ~= "number" or base < 100 then base = DEFAULT_TEAM_BASE end

	local created = 0
	local nextIndex = base

	for _, role in ipairs(Roles.GetAll()) do
		-- Reuse an existing assignment so a reload does not leak teams. A new
		-- role must take the next free index: a sorted insert (a custom job) can
		-- otherwise land on an index an existing role already owns.
		local index = Roles.TeamIndex[role.id]
		if not index then
			while Roles.TeamToRole[nextIndex] do nextIndex = nextIndex + 1 end
			index = nextIndex
			nextIndex = nextIndex + 1
		end

		local colour = Color(role.colour[1], role.colour[2], role.colour[3])
		team.SetUp(index, role.name, colour, false)

		Roles.TeamIndex[role.id] = index
		Roles.TeamToRole[index] = role.id
		created = created + 1
	end

	log.Info("created %d role teams (base %d)", created, base)
	return created
end

--- @param roleId string
--- @return number|nil
function Roles.GetTeamIndex(roleId)
	return Roles.TeamIndex[roleId]
end

--- @param ply Player
--- @return string|nil
function Roles.GetPlayerRole(ply)
	if not IsValid(ply) then return nil end
	-- A cleared player (disconnect, character unload) must not be resurrected by
	-- the team fallback: their team index is still valid until the slot frees.
	if Roles.Cleared and Roles.Cleared[ply] then return nil end
	local direct = Roles.ActiveRole[ply]
	if direct and Roles.ById[direct] then return direct end
	return Roles.TeamToRole[ply:Team()]
end

--- Live count of players currently holding a role.
--- @param roleId string
--- @return number
function Roles.CountPlayers(roleId)
	local count = 0
	for _, other in ipairs(player.GetAll()) do
		if IsValid(other) and Roles.GetPlayerRole(other) == roleId then
			count = count + 1
		end
	end
	return count
end

--------------------------------------------------------------------------
-- Access groups
--------------------------------------------------------------------------

--- @param ply Player
--- @param accessId string
--- @return boolean
function Roles.HasAccess(ply, accessId)
	local roleId = Roles.GetPlayerRole(ply)
	local role = roleId and Roles.ById[roleId]
	if not role then return false end
	if SCPF.Permissions and SCPF.Permissions.Has(ply, "scpf.access.all") then return true end
	for i = 1, #role.access do
		if role.access[i] == accessId then return true end
	end
	return false
end

--- @param ply Player
--- @return table array of access group ids
function Roles.GetPlayerAccess(ply)
	local roleId = Roles.GetPlayerRole(ply)
	local role = roleId and Roles.ById[roleId]
	if not role then return {} end
	local out = {}
	for i = 1, #role.access do out[i] = role.access[i] end
	return out
end

--------------------------------------------------------------------------
-- Join checks
--------------------------------------------------------------------------

--- @param ply Player
--- @param roleId string
--- @return boolean ok, string|nil reason
function Roles.CanJoin(ply, roleId)
	local role = Roles.ById[roleId]
	if not role then return false, "unknown role" end

	local isStaff = IsValid(ply) and (ply:IsAdmin() or ply:IsSuperAdmin())

	-- GetUTimeTotalTime is DarkRP's playtime accessor; vanilla GMod has none.
	-- Probe instead of calling so a missing integration cannot error the join.
	local playtime, playtimeKnown = 0, false
	if IsValid(ply) then
		local ok, value = pcall(ply.GetUTimeTotalTime, ply)
		if ok and type(value) == "number" then
			playtime, playtimeKnown = value, true
		end
	end

	return Roles.CheckJoin(role, {
		count = Roles.CountPlayers(roleId),
		isStaff = isStaff,
		playtime = playtime,
		playtimeKnown = playtimeKnown,
		hasPermission = function(perm)
			if not SCPF.Permissions then return false end
			return SCPF.Permissions.Has(ply, perm)
		end,
	})
end

--------------------------------------------------------------------------
-- Applying a role
--------------------------------------------------------------------------

--- Resolves a department record across the two shapes the data module may use
--- (map or accessor). Kept defensive so a renamed accessor cannot break the HUD.
--- @param departmentId string|nil
--- @return table|nil
local function resolveDepartment(departmentId)
	if not departmentId then return nil end
	local depts = SCPF.Departments
	if not depts then return nil end
	if depts.Get then
		local ok, dept = pcall(depts.Get, departmentId)
		if ok and dept then return dept end
	end
	if depts.ById then return depts.ById[departmentId] end
	return depts[departmentId]
end

--- Resolves the display name of a role's rank without assuming whether ranks
--- are stored as strings or as { name = ... } records.
--- @param role table
--- @return string
local function resolveRankName(role)
	local dept = resolveDepartment(role.department)
	local ranks = dept and dept.ranks
	if not ranks then return "" end
	local entry = ranks[(role.rank or 0) + 1] or ranks[role.rank or 0]
	if type(entry) == "table" then return tostring(entry.name or entry.title or "") end
	if entry ~= nil then return tostring(entry) end
	return ""
end

--- Pushes the display-only identity to the client. The HUD reads these NW
--- strings; nothing on the server ever reads them back for authority.
--- @param ply Player
local function syncRole(ply)
	if not IsValid(ply) then return end

	local roleId = Roles.GetPlayerRole(ply) or ""
	local role = roleId ~= "" and Roles.ById[roleId] or nil
	local dept = role and resolveDepartment(role.department) or nil

	ply:SetNWString("SCPF.Role", role and role.name or "")
	ply:SetNWString("SCPF.Department", (dept and dept.name) or (role and role.department) or "")
	ply:SetNWString("SCPF.Rank", role and resolveRankName(role) or "")

	if not SCPF.Net then return end
	SCPF.Net.Send("scpf.roles.sync", ply, {
		role = roleId,
		name = role and role.name or "",
	})
end

--- Applies a role to a player. All checks live here, not in the caller.
--- @param ply Player
--- @param roleId string
--- @param opts table|nil { force=boolean, silent=boolean }
--- @return boolean ok, string|nil err
function Roles.Apply(ply, roleId, opts)
	opts = opts or {}

	if not IsValid(ply) or not ply:IsPlayer() then return false, "invalid player" end

	local role = Roles.ById[roleId]
	if not role then return false, "unknown role" end

	local teamIndex = Roles.TeamIndex[roleId]
	if not teamIndex then return false, "role has no team (CreateTeams not run)" end

	if not opts.force then
		local ok, reason = Roles.CanJoin(ply, roleId)
		if not ok then return false, reason end

		-- A character load re-applies the role the character already owns, so it
		-- is exempt from the change cooldown -- but it must not clear it either,
		-- or re-selecting a character would be a free reset mid-cooldown. The
		-- cooldown is this module's state; nobody else writes it.
		if not opts.noCooldown then
			local cooldown = cfg("scpf.roles.change_cooldown", 30)
			local last = Roles.LastChange[ply]
			if last and (CurTime() - last) < cooldown then
				return false, ("wait %s before changing role again")
					:format(SCPF.Util.FormatDuration(cooldown - (CurTime() - last)))
			end
		end
	end

	-- Set the authoritative record *before* SetTeam, so the PlayerChangedTeam
	-- hook sees a consistent state instead of a half-applied role.
	Roles.ActiveRole[ply] = roleId
	-- A character load applies the role the character already owns; it is not a
	-- role change by the player, so it must not start the change cooldown. With
	-- the cooldown armed here, the very next click on the Roles tab was refused
	-- with "wait 30s" right after Play.
	if not opts.noCooldown then
		Roles.LastChange[ply] = CurTime()
	end
	if Roles.Cleared then Roles.Cleared[ply] = nil end

	ply:SetTeam(teamIndex)

	if SCPF.Permissions and SCPF.Permissions.Invalidate then
		SCPF.Permissions.Invalidate(ply)
	end

	-- A role change is always a full respawn: it re-runs PlayerSpawn and
	-- PlayerLoadout, which is where model/kit are actually granted.
	ply:Spawn()

	syncRole(ply)

	hook.Run("SCPF.RoleChanged", ply, roleId, role)

	if not opts.silent then
		log.Info("%s -> role %s", SCPF.Util.PlayerName(ply), roleId)
	end

	return true, nil
end

--- Clears role state without changing team (disconnect, character unload).
--- @param ply Player
function Roles.Clear(ply)
	if not IsValid(ply) then return end
	Roles.ActiveRole[ply] = nil
	Roles.LastChange[ply] = nil
	Roles.Cleared = Roles.Cleared or {}
	Roles.Cleared[ply] = true
end

--------------------------------------------------------------------------
-- Engine hooks
--------------------------------------------------------------------------

hook.Add("PlayerSpawn", "SCPF.Roles.Spawn", function(ply)
	local roleId = Roles.GetPlayerRole(ply)
	local role = roleId and Roles.ById[roleId]
	if not role then return end

	ply:SetModel(role.model)
	if role.health and role.health > 0 then ply:SetHealth(role.health) end
	if role.armor and role.armor > 0 then ply:SetArmor(role.armor) end

	if role.walkSpeed then ply:SetWalkSpeed(role.walkSpeed) end
	if role.runSpeed then ply:SetRunSpeed(role.runSpeed) end
end)

hook.Add("PlayerLoadout", "SCPF.Roles.Loadout", function(ply)
	local roleId = Roles.GetPlayerRole(ply)
	local role = roleId and Roles.ById[roleId]
	if not role then return end

	ply:StripWeapons()
	for i = 1, #role.loadout do
		local weapon = role.loadout[i]
		if weapons and weapons.Get and not weapons.Get(weapon) then
			log.Warn("role %s loadout weapon %q is not installed; skipped", role.id, weapon)
		else
			ply:Give(weapon)
		end
	end

	return true
end)

hook.Add("PlayerChangedTeam", "SCPF.Roles.TeamGuard", function(ply, oldTeam, newTeam)
	local roleId = Roles.ActiveRole[ply]
	local role = roleId and Roles.ById[roleId]

	-- A team change that did not come through Roles.Apply (admin, DarkRP, ULX)
	-- must not leave a stale role granting permissions and access.
	if role and Roles.TeamIndex[role.id] ~= newTeam then
		Roles.ActiveRole[ply] = nil
		if SCPF.Permissions and SCPF.Permissions.Invalidate then
			SCPF.Permissions.Invalidate(ply)
		end
		syncRole(ply)
		hook.Run("SCPF.RoleCleared", ply, roleId)
	end
end)

hook.Add("PlayerDisconnected", "SCPF.Roles.Cleanup", function(ply)
	Roles.Clear(ply)
end)

--------------------------------------------------------------------------
-- Networking
--------------------------------------------------------------------------

if SCPF.Net then
	SCPF.Net.Register("scpf.roles.change", {
		direction = "c2s",
		fields = {
			role = { type = "string", maxLen = 48, required = true,
				pattern = "^[a-z][a-z0-9_]*$" },
		},
		rate = { limit = 3, window = 5 },
		handler = function(ply, payload)
			if not SCPF.Character or not SCPF.Character.GetActive or not SCPF.Character.GetActive(ply) then
				-- The menu guards this too, but the server is authoritative: a client
				-- that sends the request anyway gets an answer instead of silence.
				local text = "Create or select a character before choosing a role."
				if SCPF.Net and SCPF.Net.Send then
					SCPF.Net.Send("scpf.chat.notice", ply, { text = text })
				else
					ply:PrintMessage(HUD_PRINTCENTER, text)
				end
				return
			end
			local ok, err = Roles.Apply(ply, payload.role)
			if not ok then
				ply:PrintMessage(HUD_PRINTCENTER, "Cannot change role: " .. tostring(err))
			end
		end,
	})

	SCPF.Net.Register("scpf.roles.sync", {
		direction = "s2c",
		fields = {
			role = { type = "string", maxLen = 48 },
			name = { type = "string", maxLen = 64 },
		},
	})
end

--------------------------------------------------------------------------
-- Permission integration
--------------------------------------------------------------------------

--- Role permissions for the permissions layer, exposed so the resolver in
--- `permissions/sv_permissions.lua` does not need to know the role schema.
--- @param ply Player
--- @return table array of permission strings
function Roles.GetPlayerPermissions(ply)
	local roleId = Roles.GetPlayerRole(ply)
	local role = roleId and Roles.ById[roleId]
	if not role then return {} end
	local out = {}
	for i = 1, #role.permissions do out[i] = role.permissions[i] end
	return out
end

if SCPF.Permissions and SCPF.Permissions.RegisterResolver then
	SCPF.Permissions.RegisterResolver("roles", function(ply, perm)
		local roleId = Roles.GetPlayerRole(ply)
		local role = roleId and Roles.ById[roleId]
		if not role then return nil end
		for i = 1, #role.permissions do
			if SCPF.Permissions.Matches(role.permissions[i], perm) then return true end
		end
		return nil
	end, 50)
end

--------------------------------------------------------------------------
-- Boot
--------------------------------------------------------------------------

Roles.CreateTeams()

if SCPF.Commands and SCPF.Commands.Register and SCPF.Commands.ParsePlayer then
	SCPF.Commands.Register("scpf_role", {
		permission = "scpf.staff.roles",
		minArgs = 2, maxArgs = 2,
		usage = "scpf_role <player> <roleId>",
		description = "Force a player onto a role (bypasses limits).",
		run = function(actor, args, reply)
			local target = SCPF.Commands.ParsePlayer(args[1])
			if not target then reply("no such player: " .. args[1]) return false end
			local ok, err = Roles.Apply(target, args[2], { force = true })
			if not ok then reply("failed: " .. tostring(err)) return false end
			reply(("%s -> %s"):format(SCPF.Util.PlayerName(target), args[2]))
			return true
		end,
	})
end

--[[----------------------------------------------------------------------------
    SCPF | scp.base -- the shared SCP state machine
    ----------------------------------------------------------------------------
    SCP-173 and SCP-096 were the same code twice: role tracking, a reconcile
    timer, speed restore, an observation scan, a cooldown-gated kill and
    identical lifecycle hooks. That is the duplication the research found in
    other SCP addons (GuthSCP splits one base from per-SCP behaviour; D-SCP Base
    does the same). This module is that base.

    An SCP module supplies ids, tuning, one visibility flag and one `step`:

        SCPF.SCPBase.Attach(SCP, {
            name = "SCP173",          -- hook/timer/log namespace
            roleId = "scp173",        -- role that owns the player
            scpId = "173",            -- containment definition id
            defaults = { ... },       -- fallbacks when config is absent
            configIds = { ... },      -- camelCase key -> snake_case config id
            flag = "scpf.scp173.frozen",  -- NWBool set while its state is active
            step = function(ply, state, now, breached) ... end,
        })

    The base owns:
      * one timer per SCP, created only when a tracked player exists
      * a 5s reconcile timer over players, never a per-frame Think
      * speeds restored from the *current* role, not a stale capture
      * kills that re-check scp role, range, per-victim cooldown and line of sight
      * observation scanning shared by "is anyone watching" and "who is watching"
      * a `step` error logged and isolated; it cannot kill the timer

    No option here exists for a single caller: when only one SCP needed
    different behaviour (173 freezes, 096 rages) that lives in its `step`.
-----------------------------------------------------------------------------]]

if not SERVER then return end
if SCPF.SCPBase then return end

local Base = {}
SCPF.SCPBase = Base

local Containment = SCPF.Containment

--------------------------------------------------------------------------
-- Role resolution and the pure kill rule
--------------------------------------------------------------------------

--- Resolves a player's role id, falling back to the team-index mapping.
--- @param ply Player
--- @param roleId string
--- @return string|nil
function Base.RoleOf(ply, roleId)
	if SCPF.Roles and SCPF.Roles.GetPlayerRole then
		local id = SCPF.Roles.GetPlayerRole(ply)
		if id then return id end
	end
	local index = SCPF.Roles and SCPF.Roles.TeamIndex and SCPF.Roles.TeamIndex[roleId]
	if index and ply:Team() == index then return roleId end
	return nil
end

--- True when the role id belongs to an SCP rather than Foundation personnel.
--- @param roleId string|nil
--- @return boolean
function Base.IsScpRole(roleId)
	return type(roleId) == "string" and roleId:sub(1, 3) == "scp"
end

--- Pure contact-kill rule, shared by every SCP and testable offline.
--- @param distance number
--- @param range number
--- @return boolean
function Base.CanKill(distance, range)
	if type(distance) ~= "number" or type(range) ~= "number" then return false end
	if distance ~= distance then return false end -- NaN
	return distance <= range
end

--------------------------------------------------------------------------
-- Config
--------------------------------------------------------------------------

local function configValue(id, fallback)
	if SCPF.Config and SCPF.Config.GetOr then
		return SCPF.Config.GetOr(id, fallback)
	end
	if SCPF.Config and SCPF.Config.Get then
		local value = SCPF.Config.Get(id)
		if value ~= nil then return value end
	end
	return fallback
end

--------------------------------------------------------------------------
-- Attach
--------------------------------------------------------------------------

--- Wires one SCP module table to the shared machinery.
--- @param SCP table module table (may already carry pure helpers)
--- @param spec table see the header for fields
--- @return table|nil SCP, string|nil err
function Base.Attach(SCP, spec)
	if type(SCP) ~= "table" then
		return nil, "SCP module must be a table"
	end
	if type(spec) ~= "table" or type(spec.name) ~= "string"
		or type(spec.roleId) ~= "string" or type(spec.step) ~= "function" then
		return nil, "SCP spec needs name, roleId and step"
	end

	local name = spec.name
	local defaults = spec.defaults or {}
	local configIds = spec.configIds or {}
	local flag = spec.flag
	local log = SCPF.Log and SCPF.Log.Child(spec.roleId) or nil

	SCP.ROLE_ID = spec.roleId
	SCP.SCP_ID = spec.scpId or spec.roleId
	SCP.TIMER = "SCPF." .. name .. ".Tick"
	SCP.State = SCP.State or {}

	--- Reads one tuning value. The explicit id map matters: a silent camelCase
	--- / snake_case mismatch makes a setting look configurable and do nothing.
	--- @param key string
	--- @param fallback any|nil
	--- @return any
	local function cfg(key, fallback)
		local value = defaults[key]
		if value == nil then value = fallback end
		return configValue("scpf." .. spec.roleId .. "." .. (configIds[key] or key), value)
	end
	SCP.Cfg = cfg

	local function roleOf(ply)
		return Base.RoleOf(ply, SCP.ROLE_ID)
	end

	function SCP.HasRole(ply)
		return roleOf(ply) == SCP.ROLE_ID
	end

	--------------------------------------------------------------------------
	-- Speeds and state flag
	--------------------------------------------------------------------------

	--- @param ply Player
	--- @param walk number|nil
	--- @param run number|nil
	function SCP.SetSpeeds(ply, walk, run)
		if not IsValid(ply) then return end
		if type(walk) == "number" then ply:SetWalkSpeed(math.floor(walk)) end
		if type(run) == "number" then ply:SetRunSpeed(math.floor(run)) end
	end

	--- Sets this SCP's one replicated visibility flag.
	--- @param ply Player
	--- @param value boolean
	function SCP.SetFlag(ply, value)
		if not flag or not IsValid(ply) then return end
		ply:SetNWBool(flag, value and true or false)
	end

	--- Restores the speeds of the player's *current* role. The captured base
	--- speeds are only a fallback: a role change during containment was
	--- otherwise restored with the previous job's speeds.
	--- @param ply Player
	function SCP.RestoreSpeeds(ply)
		if not IsValid(ply) then return end
		local state = SCP.State[ply]
		local roleId = SCPF.Roles and SCPF.Roles.GetPlayerRole and SCPF.Roles.GetPlayerRole(ply)
		local role = roleId and SCPF.Roles.Get and SCPF.Roles.Get(roleId)
		ply:SetWalkSpeed(role and role.walkSpeed or (state and state.baseWalk) or 240)
		ply:SetRunSpeed(role and role.runSpeed or (state and state.baseRun) or 400)
	end

	local function stateFor(ply)
		local state = SCP.State[ply]
		if not state then
			local walk = ply:GetWalkSpeed()
			local run = ply:GetRunSpeed()
			state = {
				baseWalk = (type(walk) == "number" and walk > 0) and walk or 240,
				baseRun = (type(run) == "number" and run > 0) and run or 400,
				kills = {},
			}
			SCP.State[ply] = state
		end
		return state
	end

	--- Stops tracking a player and restores them to their role's speeds.
	--- @param ply Player
	function SCP.ClearState(ply)
		if not SCP.State[ply] then return end
		if IsValid(ply) then
			SCP.RestoreSpeeds(ply)
			SCP.SetFlag(ply, false)
		end
		SCP.State[ply] = nil
	end

	--------------------------------------------------------------------------
	-- Kills
	--------------------------------------------------------------------------

	local function hasLineOfSight(a, b)
		if Containment and Containment.HasLineOfSight then
			return Containment.HasLineOfSight(a, b)
		end
		return true
	end

	--- Server-side contact kill. Re-checks everything: victim role, range,
	--- per-victim cooldown and line of sight.
	--- @param ply Player the SCP
	--- @param state table
	--- @param victim Player
	--- @return boolean killed
	function SCP.TryKill(ply, state, victim)
		if not IsValid(victim) or victim == ply or not victim:Alive() then return false end
		if Base.IsScpRole(roleOf(victim)) then return false end

		local range = tonumber(cfg("killRange")) or 90
		local cooldown = tonumber(cfg("killCooldown")) or 1.5
		local now = CurTime()
		if now - (state.kills[victim] or 0) < cooldown then return false end

		local distance = ply:GetPos():Distance(victim:GetPos())
		if not Base.CanKill(distance, range) then return false end
		if not hasLineOfSight(ply, victim) then return false end

		state.kills[victim] = now
		victim:TakeDamage(1000, ply, ply)
		if log then
			local label = SCPF.Util and SCPF.Util.PlayerName and SCPF.Util.PlayerName(victim) or "player"
			log.Debug("%s killed %s", name, tostring(label))
		end
		return true
	end

	--- Kills every eligible player in reach. Returns the number killed.
	--- @param ply Player
	--- @param state table
	--- @return number
	function SCP.KillNearby(ply, state)
		local killed = 0
		for _, victim in ipairs(player.GetAll()) do
			if IsValid(victim) and victim:Alive() and SCP.TryKill(ply, state, victim) then
				killed = killed + 1
			end
		end
		return killed
	end

	--------------------------------------------------------------------------
	-- Observation
	--------------------------------------------------------------------------

	local function isObserverCandidate(ply, other)
		return IsValid(other) and other ~= ply and other:Alive() and not other:IsBot()
			and other:Team() ~= TEAM_SPECTATOR and not Base.IsScpRole(roleOf(other))
	end

	local function scanObservers(ply, fov, range, visit)
		if not (Containment and Containment.IsObserved) then return end
		for _, other in ipairs(player.GetAll()) do
			if isObserverCandidate(ply, other) and Containment.IsObserved(other, ply, fov, range) then
				if visit(other) then return end
			end
		end
	end

	--- @param ply Player the SCP
	--- @param fov number|nil
	--- @param range number|nil
	--- @return number
	function SCP.CountObservers(ply, fov, range)
		local count = 0
		scanObservers(ply, fov, range, function()
			count = count + 1
		end)
		return count
	end

	--- First player that can see the SCP, or nil.
	--- @param ply Player the SCP
	--- @param fov number|nil
	--- @param range number|nil
	--- @return Player|nil
	function SCP.FindObserver(ply, fov, range)
		local found
		scanObservers(ply, fov, range, function(other)
			found = other
			return true
		end)
		return found
	end

	--------------------------------------------------------------------------
	-- Tick
	--------------------------------------------------------------------------

	local function isBreached()
		return Containment ~= nil and type(Containment.IsBreached) == "function"
			and Containment.IsBreached(SCP.SCP_ID) == true
	end

	local function tick()
		if not next(SCP.State) then return end

		local breached = isBreached()
		local now = CurTime()

		for ply, state in pairs(SCP.State) do
			if not IsValid(ply) or not ply:Alive() or not SCP.HasRole(ply) then
				SCP.ClearState(ply)
			else
				local ok, err = pcall(spec.step, ply, state, now, breached)
				if not ok and log then
					log.Error("%s behaviour failed: %s", name, tostring(err))
				end
			end
		end
	end

	--------------------------------------------------------------------------
	-- Lifecycle
	--------------------------------------------------------------------------

	local function ensureTimer()
		if not timer.Exists(SCP.TIMER) then
			timer.Create(SCP.TIMER, tonumber(cfg("interval")) or 0.2, 0, tick)
		end
	end

	--- Starts tracking a player if they currently hold this SCP role.
	--- @param ply Player
	function SCP.TrackPlayer(ply)
		if IsValid(ply) and ply:IsPlayer() and SCP.HasRole(ply) then
			stateFor(ply)
			ensureTimer()
		end
	end

	hook.Add("PlayerSpawn", "SCPF." .. name .. ".Track", function(ply)
		timer.Simple(0.2, function()
			if IsValid(ply) then SCP.TrackPlayer(ply) end
		end)
	end)

	-- Self-healing reconcile: picks the role up even if the roles module uses a
	-- different change hook than the one below. 5s over players, never per frame.
	local function reconcile()
		for _, ply in ipairs(player.GetAll()) do
			if IsValid(ply) and ply:Alive() and SCP.HasRole(ply) then
				SCP.TrackPlayer(ply)
			elseif SCP.State[ply] and (not IsValid(ply) or not SCP.HasRole(ply)) then
				SCP.ClearState(ply)
			end
		end
	end

	timer.Create("SCPF." .. name .. ".Reconcile", 5, 0, reconcile)

	hook.Add("SCPF.RoleChanged", "SCPF." .. name .. ".Role", function(ply)
		if not IsValid(ply) then return end
		if SCP.HasRole(ply) then
			SCP.TrackPlayer(ply)
		else
			SCP.ClearState(ply)
		end
	end)

	hook.Add("PlayerDeath", "SCPF." .. name .. ".Death", function(ply)
		if SCP.State[ply] then SCP.ClearState(ply) end
	end)

	hook.Add("PlayerDisconnected", "SCPF." .. name .. ".Disconnect", function(ply)
		SCP.State[ply] = nil
	end)

	hook.Add("ShutDown", "SCPF." .. name .. ".Shutdown", function()
		if timer.Exists(SCP.TIMER) then timer.Remove(SCP.TIMER) end
		local reconcileName = "SCPF." .. name .. ".Reconcile"
		if timer.Exists(reconcileName) then timer.Remove(reconcileName) end
		SCP.State = {}
	end)

	return SCP
end

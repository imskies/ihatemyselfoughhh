--[[----------------------------------------------------------------------------
    SCPF | containment.shared -- SCP registry, states and observation geometry
    ----------------------------------------------------------------------------
    The reference implemented "breach" as a DarkRP job switch with no global
    containment state (see docs/recon/atlas-systems.md). This module replaces
    that with an explicit, testable state machine:

        contained  --(Breach)-->  breached  --(Recontain)-->  contained

    Definitions are data. The pure helpers (ValidateDefinition, ObservationDot,
    CanTransition) carry no engine state so they can be unit tested offline.
-----------------------------------------------------------------------------]]

if SCPF and SCPF.Containment then return end

_G.SCPF = _G.SCPF or {}

local Containment = {}
SCPF.Containment = Containment

local log = SCPF.Log and SCPF.Log.Child("containment") or nil

Containment.Definitions = {}
Containment.Order = {}
Containment.States = {}        -- scpId -> { state, since, by, reason }
Containment.CLASSES = { safe = true, euclid = true, keter = true }
Containment.RECONTAIN_METHODS = { none = true, staff = true, mtf = true, auto = true }
Containment.VALID_STATES = { contained = true, breached = true }

--------------------------------------------------------------------------
-- Pure validation
--------------------------------------------------------------------------

--- @param def any
--- @return boolean ok, table|nil clean, string|nil err
function Containment.ValidateDefinition(def)
	if type(def) ~= "table" then
		return false, nil, "SCP definition must be a table"
	end
	if type(def.id) ~= "string" or not def.id:match("^[%w%-]+$") or #def.id > 16 then
		return false, nil, "SCP id must be 1-16 alphanumeric/dash characters"
	end
	if type(def.name) ~= "string" then
		return false, nil, "SCP " .. def.id .. " needs a name"
	end
	local name = def.name:sub(1, 64)
	if #name < 2 then
		return false, nil, "SCP " .. def.id .. " name is too short"
	end
	if not Containment.CLASSES[def.class] then
		return false, nil, "SCP " .. def.id .. " has invalid class (safe/euclid/keter)"
	end
	if type(def.roleId) ~= "string" or not def.roleId:match("^[%a_][%w_]*$") then
		return false, nil, "SCP " .. def.id .. " needs a valid roleId"
	end
	local recontain = def.recontain or "staff"
	if not Containment.RECONTAIN_METHODS[recontain] then
		return false, nil, "SCP " .. def.id .. " has an invalid recontain method"
	end
	local description = ""
	if def.description ~= nil then
		if type(def.description) ~= "string" then
			return false, nil, "SCP " .. def.id .. " description must be text"
		end
		description = def.description:sub(1, 512)
	end
	local chamber = nil
	if def.chamber ~= nil then
		if type(def.chamber) ~= "string" or not def.chamber:match("^[%a_][%w_]*$") then
			return false, nil, "SCP " .. def.id .. " chamber must be a spawn-group id"
		end
		chamber = def.chamber
	end

	return true, {
		id = def.id,
		name = name,
		class = def.class,
		roleId = def.roleId,
		chamber = chamber,
		recontain = recontain,
		description = description,
		breachAlert = def.breachAlert or nil,
	}, nil
end

--- @param def table
--- @return boolean ok, string|nil err
function Containment.RegisterSCP(def)
	local ok, clean, err = Containment.ValidateDefinition(def)
	if not ok then
		if log then log.Warn("%s", tostring(err)) end
		return false, err
	end
	if Containment.Definitions[clean.id] then
		local message = "SCP " .. clean.id .. " is already registered"
		if log then log.Warn("%s", message) end
		return false, message
	end
	Containment.Definitions[clean.id] = clean
	Containment.Order[#Containment.Order + 1] = clean.id
	Containment.States[clean.id] = { state = "contained", since = 0, by = "", reason = "" }
	return true
end

--- @param scpId string
--- @return table|nil
function Containment.Get(scpId)
	return Containment.Definitions[scpId]
end

--- @return table array of definitions in registration order
function Containment.GetAll()
	local out = {}
	for i = 1, #Containment.Order do
		out[#out + 1] = Containment.Definitions[Containment.Order[i]]
	end
	return out
end

--- @param scpId string
--- @return string|nil "contained" | "breached"
function Containment.GetState(scpId)
	local record = Containment.States[scpId]
	return record and record.state or nil
end

--- @return boolean
function Containment.AnyBreached()
	for _, id in ipairs(Containment.Order) do
		if Containment.GetState(id) == "breached" then return true end
	end
	return false
end

--- @return table array of breached scp ids
function Containment.GetBreached()
	local out = {}
	for _, id in ipairs(Containment.Order) do
		if Containment.GetState(id) == "breached" then out[#out + 1] = id end
	end
	return out
end

--- Guard used by both realms before applying a transition.
--- @param scpId string
--- @param toState string
--- @return boolean ok, string|nil err
function Containment.CanTransition(scpId, toState)
	if not Containment.Definitions[scpId] then
		return false, "unknown SCP '" .. tostring(scpId) .. "'"
	end
	if not Containment.VALID_STATES[toState] then
		return false, "invalid containment state '" .. tostring(toState) .. "'"
	end
	local current = Containment.GetState(scpId)
	if current == toState then
		return false, "SCP " .. scpId .. " is already " .. toState
	end
	return true
end

--- Applies a state locally. Server is the only caller that should persist this;
--- clients receive it over the network.
--- @param scpId string
--- @param state string
--- @param meta table|nil { by, reason, at }
function Containment.SetState(scpId, state, meta)
	meta = meta or {}
	Containment.States[scpId] = {
		state = state,
		since = meta.at or (SCPF.Util and SCPF.Util.UnixTime and SCPF.Util.UnixTime() or os.time()),
		by = meta.by or "",
		reason = meta.reason or "",
	}
end

--------------------------------------------------------------------------
-- Observation geometry (pure)
--------------------------------------------------------------------------

local function clamp(value, low, high)
	if value < low then return low end
	if value > high then return high end
	return value
end

--- Dot product of an observer's view direction with the direction to a point.
--- 1.0 = looking straight at it, -1.0 = looking directly away. Pure: takes raw
--- numbers so it can be tested without an engine.
--- @param ex number observer eye x
--- @param ey number observer eye y
--- @param ez number observer eye z
--- @param yaw number degrees
--- @param pitch number degrees
--- @param tx number target x
--- @param ty number target y
--- @param tz number target z
--- @return number dot in [-1, 1]
function Containment.ObservationDot(ex, ey, ez, yaw, pitch, tx, ty, tz)
	local dx, dy, dz = tx - ex, ty - ey, tz - ez
	local length = math.sqrt(dx * dx + dy * dy + dz * dz)
	if length <= 0.0001 then return 1 end
	dx, dy, dz = dx / length, dy / length, dz / length

	local yawRad = math.rad(yaw or 0)
	local pitchRad = math.rad(pitch or 0)
	local fx = math.cos(pitchRad) * math.cos(yawRad)
	local fy = math.cos(pitchRad) * math.sin(yawRad)
	local fz = -math.sin(pitchRad)

	return clamp(fx * dx + fy * dy + fz * dz, -1, 1)
end

--- True when nothing solid sits between the observer's eye and the target.
--- The target is filtered out of the trace and any hit counts as a block, so
--- world geometry and props both occlude (the old entity-only check let SCPs
--- see through walls). Returns true when no trace library exists, keeping the
--- shared observation geometry deterministic offline.
--- @param observer Player
--- @param target Entity
--- @return boolean
function Containment.HasLineOfSight(observer, target)
	if not (util and util.TraceLine) then return true end
	local eye = observer.EyePos and observer:EyePos() or observer:GetPos()
	local tr = util.TraceLine({
		start = eye,
		endpos = target:GetPos(),
		filter = { observer, target },
		mask = MASK_SOLID_BRUSHONLY or 33570827,
	})
	return not (tr and tr.Hit)
end

--- True when `observer` can see `target` within a cone and with clear line of
--- sight.
--- @param observer Player
--- @param target Entity
--- @param fovDeg number|nil total cone width in degrees
--- @param maxRange number|nil
--- @return boolean
function Containment.IsObserved(observer, target, fovDeg, maxRange)
	if not IsValid(observer) or not IsValid(target) then return false end
	fovDeg = clamp(tonumber(fovDeg) or 100, 1, 180)
	maxRange = math.max(1, tonumber(maxRange) or 1500)

	local eye = observer.EyePos and observer:EyePos() or observer:GetPos()
	local targetPos = target:GetPos()
	local distance = eye:Distance(targetPos)
	if distance > maxRange then return false end
	if distance < 1 then return true end

	local angles = observer.EyeAngles and observer:EyeAngles() or Angle(0, 0, 0)
	local dot = Containment.ObservationDot(eye.x, eye.y, eye.z, angles.y, angles.p,
		targetPos.x, targetPos.y, targetPos.z)

	-- cos(fov/2): a 100 degree cone means +/-50 degrees from the view axis.
	if dot < math.cos(math.rad(fovDeg) * 0.5) then return false end

	return Containment.HasLineOfSight(observer, target)
end

--------------------------------------------------------------------------
-- Built-in SCP definitions (data only; role ids come from roles.definitions)
--------------------------------------------------------------------------

Containment.RegisterSCP({
	id = "173",
	name = "SCP-173",
	class = "euclid",
	roleId = "scp173",
	chamber = "scp173_chamber",
	recontain = "mtf",
	description = "Concrete statue. Moves only while unobserved. Attacks by neck compression.",
})

Containment.RegisterSCP({
	id = "096",
	name = "SCP-096",
	class = "euclid",
	roleId = "scp096",
	chamber = "scp096_chamber",
	recontain = "mtf",
	description = "Humanoid. Becomes enraged when its face is observed and pursues the observer.",
})

--------------------------------------------------------------------------
-- Network contract
--------------------------------------------------------------------------

if SCPF.Net and SCPF.Net.Register then
	--- Public event line: everyone may know an SCP is out, but not the details
	--- of who authorised it or why.
	SCPF.Net.Register("scpf.containment.public", {
		direction = "s2c",
		fields = {
			scp = { type = "string", required = true, maxLen = 16 },
			name = { type = "string", maxLen = 64 },
			state = { type = "string", required = true, maxLen = 12 },
			at = { type = "number" },
		},
		onReceive = function(payload)
			if not Containment.VALID_STATES[payload.state] then return end
			Containment.SetState(payload.scp, payload.state, { at = payload.at })
			hook.Run("SCPF.Containment.PublicState", payload.scp, payload.state)
		end,
	})

	--- Staff-only detail: actor and reason. Never broadcast.
	SCPF.Net.Register("scpf.containment.state", {
		direction = "s2c",
		fields = {
			scp = { type = "string", required = true, maxLen = 16 },
			state = { type = "string", required = true, maxLen = 12 },
			by = { type = "string", maxLen = 64 },
			reason = { type = "string", maxLen = 160 },
			at = { type = "number" },
		},
		onReceive = function(payload)
			if not Containment.VALID_STATES[payload.state] then return end
			Containment.SetState(payload.scp, payload.state, payload)
		end,
	})
end

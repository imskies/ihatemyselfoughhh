--[[----------------------------------------------------------------------------
    SCPF | core.permissions -- permission strings and wildcard matching
    ----------------------------------------------------------------------------
    A permission is a dotted string: `scpf.staff.breach`. Grants may end in `.*`
    to cover a subtree. This file owns the vocabulary and the matching rules;
    the server implementation (permissions/sv_permissions.lua) owns resolution,
    caching and grants. Keeping them apart means the matching rules can be unit
    tested without a database or a player.

    Order of resolution on the server:
        1. superadmin            -> everything
        2. registered grant      -> exact or wildcard match
        3. job/role permissions  -> via a resolver registered by roles
        4. external resolvers    -> ULX/ServerGuard bridges, if installed
    Anything not granted is denied.
-----------------------------------------------------------------------------]]

if SCPF and SCPF.Permissions then return end

_G.SCPF = _G.SCPF or {}

local Util = SCPF.Util
local log = SCPF.Log.Child("permissions")

local Perms = {}
SCPF.Permissions = Perms

Perms.Registry = {}       -- perm -> { description, adminByDefault, hidden }
Perms.Resolvers = {}      -- array of { id, fn, priority }
Perms.ClientSet = {}      -- CLIENT only: mirror of the server's grants
Perms._resolve = nil      -- set by the server implementation
Perms.Cache = nil         -- set by the server implementation

local PERM_PATTERN = "^[%a_][%w_]*%.[%w_%.]*$"

--- @param perm any
--- @return boolean
function Perms.IsValid(perm)
	if type(perm) ~= "string" or #perm > 96 then return false end
	if perm == "*" then return true end
	return perm:match(PERM_PATTERN) ~= nil
end

--- True when `granted` covers `requested`.
---   "*"              covers everything
---   "scpf.staff.*"   covers "scpf.staff.ban" but not "scpf.staff" or "scpfx.y"
--- @param granted string
--- @param requested string
--- @return boolean
function Perms.Matches(granted, requested)
	if type(granted) ~= "string" or type(requested) ~= "string" then return false end
	if granted == "*" then return true end
	if granted == requested then return true end

	local prefix = granted:match("^(.*)%.%*$")
	if prefix and #requested > #prefix + 1 and requested:sub(1, #prefix + 1) == prefix .. "." then
		return true
	end
	return false
end

--- Registers a permission so it can be documented, granted by default to admins
--- and shown in tooling. Unknown permissions still work in `Has` (a grant is a
--- grant), but registering is how they become discoverable.
--- @param perm string
--- @param def table|nil
--- @return boolean ok, string|nil err
function Perms.Register(perm, def)
	if not Perms.IsValid(perm) or perm == "*" then
		return false, ("invalid permission %q"):format(tostring(perm))
	end
	if Perms.Registry[perm] then
		return false, ("permission %q registered twice"):format(perm)
	end

	def = def or {}
	local adminByDefault = def.adminByDefault
	if adminByDefault == nil then
		-- Staff permissions are admin-granted by default; gameplay permissions
		-- must opt in explicitly.
		adminByDefault = perm:sub(1, 11) == "scpf.staff."
	end

	Perms.Registry[perm] = {
		id = perm,
		description = def.description or "",
		adminByDefault = adminByDefault == true,
		hidden = def.hidden == true,
	}
	return true, nil
end

--- @param defs table map of perm -> description|table
--- @return number registered
function Perms.RegisterMany(defs)
	local count = 0
	for perm, def in pairs(defs) do
		if type(def) == "string" then def = { description = def } end
		local ok, err = Perms.Register(perm, def)
		if ok then
			count = count + 1
		else
			log.Error("%s", tostring(err))
		end
	end
	return count
end

--- @param perm string
--- @return table|nil
function Perms.GetDefinition(perm)
	return Perms.Registry[perm]
end

--- @return table array of registered permission ids, sorted
function Perms.GetRegistered()
	local out = {}
	for perm in pairs(Perms.Registry) do out[#out + 1] = perm end
	table.sort(out)
	return out
end

--- Extension point: a resolver returns true (grant), false (deny) or nil
--- (abstain, continue to the next resolver).
--- @param id string
--- @param fn function(ply, perm) -> boolean|nil
--- @param priority number|nil higher runs first, default 0
--- @return boolean ok
function Perms.RegisterResolver(id, fn, priority)
	if type(id) ~= "string" or type(fn) ~= "function" then return false end
	for i = 1, #Perms.Resolvers do
		if Perms.Resolvers[i].id == id then
			Perms.Resolvers[i].fn = fn
			Perms.Resolvers[i].priority = priority or 0
			return true
		end
	end
	Perms.Resolvers[#Perms.Resolvers + 1] = { id = id, fn = fn, priority = priority or 0 }
	table.sort(Perms.Resolvers, function(a, b)
		if a.priority == b.priority then return a.id < b.id end
		return a.priority > b.priority
	end)
	return true
end

--- @param perm string
--- @return boolean allowed, string source
function Perms.Has(ply, perm)
	if type(perm) ~= "string" or perm == "" then return false, "invalid" end
	if not IsValid(ply) then return false, "no player" end

	if Perms._resolve then
		return Perms._resolve(ply, perm)
	end

	-- Client fallback: the mirrored set is for UI gating only. The server
	-- re-checks every action, so a tampered client gains nothing.
	if CLIENT then
		for granted in pairs(Perms.ClientSet) do
			if Perms.Matches(granted, perm) then return true, "client-mirror" end
		end
		return false, "client-mirror"
	end

	return false, "unimplemented"
end

--- @param ply Player
--- @param perms table array
--- @return boolean allowed, string|nil firstMissing
function Perms.HasAll(ply, perms)
	for i = 1, #perms do
		if not Perms.Has(ply, perms[i]) then return false, perms[i] end
	end
	return true, nil
end

--- @param ply Player
--- @param perms table array
--- @return boolean allowed, string|nil matched
function Perms.HasAny(ply, perms)
	for i = 1, #perms do
		if Perms.Has(ply, perms[i]) then return true, perms[i] end
	end
	return false, nil
end

--- Replaces the client-side mirror. Called by the net sync.
--- @param grants table array of permission strings
function Perms.SetClientSet(grants)
	Perms.ClientSet = {}
	if type(grants) ~= "table" then return end
	for i = 1, #grants do
		if type(grants[i]) == "string" then Perms.ClientSet[grants[i]] = true end
	end
end

--- @return table array of mirrored grants, sorted
function Perms.GetClientSet()
	local out = {}
	for granted in pairs(Perms.ClientSet) do out[#out + 1] = granted end
	table.sort(out)
	return out
end

--[[----------------------------------------------------------------------------
    SCPF | permissions.server -- who may do what, decided on the server
    ----------------------------------------------------------------------------
    The client never decides a permission. It receives a mirror purely so menus
    can grey out buttons; every privileged action re-checks here.

    Resolution sources, in order:
      1. superadmin        -> "*"
      2. usergroup admin   -> every registered permission with adminByDefault
      3. explicit grants    -> scpf_grants rows, with expiry
      4. role permissions  -> pushed by the roles module on job change
      5. external resolvers -> ULX/ServerGuard/etc. behind an adapter

    Results are cached per player with a short TTL. The cache is invalidated
    eagerly on job change, grant change and disconnect, so the TTL only matters
    for a usergroup changed by an admin mid-session.
-----------------------------------------------------------------------------]]

if SCPF and SCPF.Permissions._resolve then return end

local Perms = SCPF.Permissions
local Util = SCPF.Util
local log = SCPF.Log.Child("permissions")

local CacheTTL = 30

Perms.Cache = {}         -- [player] -> { entries = { [grant] = true }, built = number }
Perms.Grants = {}        -- [steamid64] -> { [perm] = expiresAt|0 }


--------------------------------------------------------------------------
-- Client mirror
--------------------------------------------------------------------------

SCPF.Net.Register("scpf.perms.sync", {
	direction = "s2c",
	description = "Server-to-client mirror of the player's effective permissions",
	fields = {
		grants = { type = "list", maxItems = 256,
			item = { type = "string", maxLen = 96 } },
	},
})

--- @param ply Player
local function syncToClient(ply)
	local entries = Perms.Cache[ply] and Perms.Cache[ply].entries or {}
	local list = {}
	for granted in pairs(entries) do
		if #list < 256 then list[#list + 1] = granted end
	end
	SCPF.Net.Send("scpf.perms.sync", ply, { grants = list })
end

--------------------------------------------------------------------------
-- Building the effective set
--------------------------------------------------------------------------

--- @param ply Player
--- @param entries table
local function addGrants(steamid64, entries, now)
	local grants = Perms.Grants[steamid64]
	if not grants then return end
	for perm, expires in pairs(grants) do
		if expires == 0 or expires > now then
			entries[perm] = true
		end
	end
end

--- @param ply Player
--- @return table entries
local function build(ply)
	local entries = {}
	local steamid64 = Util.SteamID64(ply)

	if ply:IsSuperAdmin() then
		entries["*"] = true
	elseif ply:IsAdmin() then
		for perm, def in pairs(Perms.Registry) do
			if def.adminByDefault then entries[perm] = true end
		end
	end

	local now = Util.UnixTime()
	if steamid64 then
		addGrants(steamid64, entries, now)
	end

	Perms.Cache[ply] = { entries = entries, built = Util.Now() }
	syncToClient(ply)
	return entries
end

--- @param ply Player
--- @return table entries
local function getEntries(ply)
	local cached = Perms.Cache[ply]
	if cached and Util.Now() - cached.built < CacheTTL then
		return cached.entries
	end
	return build(ply)
end

--------------------------------------------------------------------------
-- Resolution
--------------------------------------------------------------------------

--- Server implementation of `Permissions.Has`.
--- @param ply Player
--- @param perm string
--- @return boolean allowed, string source
function Perms._resolve(ply, perm)
	local entries = getEntries(ply)

	for granted in pairs(entries) do
		if Perms.Matches(granted, perm) then
			if granted == "*" then return true, "superadmin" end
			if granted == perm then return true, "grant" end
			return true, "wildcard"
		end
	end

	for i = 1, #Perms.Resolvers do
		local resolver = Perms.Resolvers[i]
		local ok, result = pcall(resolver.fn, ply, perm)
		if not ok then
			log.Error("resolver %s failed: %s", tostring(resolver.id), tostring(result))
		elseif result == true then
			return true, "resolver:" .. tostring(resolver.id)
		elseif result == false then
			return false, "resolver:" .. tostring(resolver.id)
		end
	end

	return false, "default"
end

--- @param ply Player
--- @param perm string
--- @return table { allowed = boolean, source = string }
function Perms.Explain(ply, perm)
	local allowed, source = Perms.Has(ply, perm)
	return { allowed = allowed, source = source }
end

--------------------------------------------------------------------------
-- Mutation
--------------------------------------------------------------------------

--- @param ply Player
function Perms.Invalidate(ply)
	Perms.Cache[ply] = nil
end

-- Role permissions are not stored here. They arrive through the resolver that
-- `roles` registers (`Perms.RegisterResolver`), so there is exactly one path
-- from "this player has this job" to "this player holds this permission".

--- Replaces the cached grants for a player. Called after loading from storage.
--- @param steamid64 string
--- @param rows table array of { perm = string, expires = number }
--- @return number loaded
function Perms.SetGrants(steamid64, rows)
	local set = {}
	local count = 0
	for i = 1, #(rows or {}) do
		local row = rows[i]
		if type(row) == "table" and type(row.perm) == "string" and Perms.IsValid(row.perm) then
			set[row.perm] = tonumber(row.expires) or 0
			count = count + 1
		end
	end
	Perms.Grants[steamid64] = set

	for _, ply in ipairs(player.GetAll()) do
		if Util.SteamID64(ply) == steamid64 then
			Perms.Invalidate(ply)
			build(ply)
			break
		end
	end
	return count
end

--- Adds or replaces a grant and persists it when storage is available.
--- @param steamid64 string
--- @param perm string
--- @param expires number 0 for permanent, otherwise a unix timestamp
--- @param grantedBy string|nil
--- @return boolean ok, string|nil err
function Perms.Grant(steamid64, perm, expires, grantedBy)
	if not Perms.IsValid(perm) then return false, "invalid permission" end
	if not Util.IsIdentifier(perm) and perm ~= "*" then return false, "invalid permission" end
	if type(steamid64) ~= "string" or #steamid64 < 15 then return false, "invalid account" end

	expires = tonumber(expires) or 0
	if expires < 0 then return false, "invalid expiry" end

	if not Perms.Grants[steamid64] then Perms.Grants[steamid64] = {} end
	Perms.Grants[steamid64][perm] = expires

	if SCPF.Persistence and SCPF.Persistence.Ready and SCPF.Persistence.Ready() then
		local ok, err = SCPF.Persistence.SaveGrant(steamid64, perm, expires, grantedBy or "console")
		if not ok then return false, tostring(err) end
	end

	for _, ply in ipairs(player.GetAll()) do
		if Util.SteamID64(ply) == steamid64 then
			Perms.Invalidate(ply)
			build(ply)
			break
		end
	end
	return true, nil
end

--- @param steamid64 string
--- @param perm string
--- @return boolean ok, string|nil err
function Perms.Revoke(steamid64, perm)
	if Perms.Grants[steamid64] then Perms.Grants[steamid64][perm] = nil end

	if SCPF.Persistence and SCPF.Persistence.Ready and SCPF.Persistence.Ready() then
		local ok, err = SCPF.Persistence.DeleteGrant(steamid64, perm)
		if not ok then return false, tostring(err) end
	end

	for _, ply in ipairs(player.GetAll()) do
		if Util.SteamID64(ply) == steamid64 then
			Perms.Invalidate(ply)
			build(ply)
			break
		end
	end
	return true, nil
end

--- Loads grants for a joining player from storage. Safe to call before storage
--- is ready: it simply leaves the cache empty and permissions fall back to
--- usergroup and role sources.
--- @param ply Player
--- @return number loaded
function Perms.LoadGrants(ply)
	local steamid64 = Util.SteamID64(ply)
	if not steamid64 then return 0 end

	if not (SCPF.Persistence and SCPF.Persistence.Ready and SCPF.Persistence.Ready()) then
		return 0
	end

	local rows = SCPF.Persistence.ListGrants(steamid64)
	return Perms.SetGrants(steamid64, rows)
end

-- A grant is written once and has to survive a restart. Load the stored rows
-- when the account joins; before this hook existed, `LoadGrants` was defined but
-- never called, so a saved whitelist grant silently stopped working after the
-- first restart.
hook.Add("PlayerInitialSpawn", "SCPF.Permissions.LoadGrants", function(ply)
	if IsValid(ply) then Perms.LoadGrants(ply) end
end)

--- @return table array of effective grants for a player, sorted
function Perms.GetEffective(ply)
	local out = {}
	for granted in pairs(getEntries(ply)) do out[#out + 1] = granted end
	table.sort(out)
	return out
end

--------------------------------------------------------------------------
-- Cleanup
--------------------------------------------------------------------------

hook.Add("PlayerChangedTeam", "SCPF.Permissions.InvalidateTeam", function(ply)
	Perms.Invalidate(ply)
end)

hook.Add("PlayerDisconnected", "SCPF.Permissions.Cleanup", function(ply)
	Perms.Cache[ply] = nil
end)

-- Usergroups can change mid-session via ULX/SAM. The TTL handles it without a
-- per-frame scan; this timer just keeps the mirror fresh for long-lived clients.
timer.Create("SCPF.Permissions.Refresh", 30, 0, function()
	for _, ply in ipairs(player.GetAll()) do
		if Perms.Cache[ply] then
			build(ply)
		end
	end
end)

hook.Add("ShutDown", "SCPF.Permissions.Shutdown", function()
	timer.Remove("SCPF.Permissions.Refresh")
end)

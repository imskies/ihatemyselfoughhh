--[[----------------------------------------------------------------------------
    SCPF | persistence.driver.memory -- volatile driver
    ----------------------------------------------------------------------------
    Two jobs:
      1. the fallback when SQLite cannot be opened, so the server stays playable
         (characters simply do not survive a restart; the status says so)
      2. the deterministic driver used by the offline test suite

    Same interface as the SQLite driver, including the unique (steam64, slot)
    rule, so a test that passes here is meaningful for the real driver.
-----------------------------------------------------------------------------]]

if SCPF and SCPF.Persistence and SCPF.Persistence.MemoryDriver then return end

_G.SCPF = _G.SCPF or {}
local Persistence = SCPF.Persistence
if not Persistence then return end

local Memory = {}
Persistence.MemoryDriver = Memory

Memory.Accounts = {}      -- steam64 -> account row
Memory.Characters = {}    -- id -> character row
Memory.ByOwner = {}       -- steam64 -> { [id] = true }
Memory.Grants = {}        -- steam64 -> { [perm] = {expires, granted_by} }
Memory.Audit = {}         -- array, oldest first
Memory.NextId = 1

function Memory.Init()
	Memory.Accounts = {}
	Memory.Characters = {}
	Memory.ByOwner = {}
	Memory.Grants = {}
	Memory.Audit = {}
	Memory.NextId = 1
	return true
end

function Memory.Shutdown() end

--------------------------------------------------------------------------
-- Accounts
--------------------------------------------------------------------------

function Memory.EnsureAccount(steam64, now)
	if type(steam64) ~= "string" or steam64 == "" then return false end
	local existing = Memory.Accounts[steam64]
	if existing then
		existing.last_seen = now
		return true
	end
	Memory.Accounts[steam64] = {
		steamid64 = steam64,
		first_seen = now,
		last_seen = now,
	}
	return true
end

function Memory.GetAccount(steam64)
	local row = Memory.Accounts[steam64]
	if not row then return nil end
	return {
		steamid64 = row.steamid64,
		first_seen = row.first_seen,
		last_seen = row.last_seen,
	}
end

function Memory.TouchAccount(steam64, now)
	local row = Memory.Accounts[steam64]
	if not row then return false end
	row.last_seen = now
	return true
end

--------------------------------------------------------------------------
-- Characters
--------------------------------------------------------------------------

local function copyCharacter(row)
	if not row then return nil end
	return {
		id = row.id,
		steamid64 = row.steamid64,
		slot = row.slot,
		name = row.name,
		job = row.job,
		data = row.data,
		created = row.created,
		updated = row.updated,
	}
end

function Memory.ListCharacters(steam64)
	local owned = Memory.ByOwner[steam64]
	local out = {}
	if not owned then return out end
	for id in pairs(owned) do
		local row = Memory.Characters[id]
		if row then out[#out + 1] = copyCharacter(row) end
	end
	table.sort(out, function(a, b) return a.slot < b.slot end)
	return out
end

function Memory.GetCharacter(id, steam64)
	local row = Memory.Characters[id]
	if not row then return nil end
	if steam64 and row.steamid64 ~= steam64 then return nil end
	return copyCharacter(row)
end

function Memory.CreateCharacter(steam64, slot, name, job, dataJson, now)
	if type(steam64) ~= "string" or steam64 == "" then return nil, "bad steamid64" end
	if type(slot) ~= "number" or slot % 1 ~= 0 or slot < 1 then return nil, "bad slot" end

	local owned = Memory.ByOwner[steam64]
	if owned then
		for id in pairs(owned) do
			local row = Memory.Characters[id]
			if row and row.slot == slot then
				return nil, "slot already used"
			end
		end
	end

	local id = Memory.NextId
	Memory.NextId = id + 1

	Memory.Characters[id] = {
		id = id, steamid64 = steam64, slot = slot,
		name = name, job = job, data = dataJson,
		created = now, updated = now,
	}
	Memory.ByOwner[steam64] = Memory.ByOwner[steam64] or {}
	Memory.ByOwner[steam64][id] = true

	return id
end

function Memory.UpdateCharacter(id, steam64, name, job, dataJson, now)
	local row = Memory.Characters[id]
	if not row then return false, "not found" end
	if row.steamid64 ~= steam64 then return false, "not owned" end
	row.name = name
	row.job = job
	row.data = dataJson
	row.updated = now
	return true
end

function Memory.DeleteCharacter(id, steam64)
	local row = Memory.Characters[id]
	if not row then return false, "not found" end
	if row.steamid64 ~= steam64 then return false, "not owned" end

	Memory.Characters[id] = nil
	local owned = Memory.ByOwner[steam64]
	if owned then owned[id] = nil end
	return true
end

--------------------------------------------------------------------------
-- Grants
--------------------------------------------------------------------------

function Memory.ListGrants(steam64)
	local out = {}
	local owned = Memory.Grants[steam64]
	if not owned then return out end
	for perm, row in pairs(owned) do
		out[#out + 1] = { perm = perm, expires = row.expires, granted_by = row.granted_by }
	end
	table.sort(out, function(a, b) return a.perm < b.perm end)
	return out
end

function Memory.SaveGrant(steam64, perm, expires, grantedBy)
	if type(steam64) ~= "string" or type(perm) ~= "string" then return false end
	Memory.Grants[steam64] = Memory.Grants[steam64] or {}
	Memory.Grants[steam64][perm] = { expires = expires or 0, granted_by = grantedBy or "" }
	return true
end

function Memory.DeleteGrant(steam64, perm)
	local owned = Memory.Grants[steam64]
	if not owned or not owned[perm] then return false end
	owned[perm] = nil
	return true
end

--------------------------------------------------------------------------
-- Audit
--------------------------------------------------------------------------

function Memory.WriteAudit(row)
	if type(row) ~= "table" then return false end
	Memory.Audit[#Memory.Audit + 1] = {
		ts = tonumber(row.ts) or os.time(),
		actor = tostring(row.actor or ""),
		action = tostring(row.action or ""),
		target = tostring(row.target or ""),
		detail = tostring(row.detail or ""),
	}
	-- Keep the in-memory fallback bounded; SQLite keeps the full history.
	while #Memory.Audit > 1000 do table.remove(Memory.Audit, 1) end
	return true
end

function Memory.RecentAudit(limit)
	local out = {}
	local first = math.max(1, #Memory.Audit - limit + 1)
	for i = #Memory.Audit, first, -1 do out[#out + 1] = Memory.Audit[i] end
	return out
end

Persistence.RegisterDriver("memory", function() return Memory end)

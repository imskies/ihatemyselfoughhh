--[[ Persistence: repository contract against the memory driver.

     The memory and SQLite drivers implement the same interface, so these
     assertions are the correctness bar for both. SQL text itself is not
     exercised here (no engine); that is called out as a verification limit.
]]

local P = SCPF.Persistence

checkTruthy("persistence: memory driver registered", P.Drivers["memory"] ~= nil)
checkTruthy("persistence: memory driver selects", P.Use("memory"))
checkTruthy("persistence: ready after selection", P.Ready())

-- Fresh state so specs do not depend on load order.
P.Driver.Init()

-- A driver that cannot build its schema must not be reported as ready: a locked
-- or read-only database used to boot "ok" and then serve an empty character
-- list, which the player saw as "No character in that slot."
P.RegisterDriver("broken", function()
	return { Init = function() return false, "disk on fire" end }
end)
local brokenOk, brokenErr = P.Use("broken")
checkEqual("persistence: a driver whose init fails is refused", brokenOk, false)
checkTruthy("persistence: the refusal names the reason",
	brokenErr ~= nil and tostring(brokenErr):find("disk on fire", 1, true) ~= nil)
checkEqual("persistence: the working driver stays selected", P.GetDriverId(), "memory")

local STEAM = "76561198000000001"
local OTHER = "76561198000000002"

--------------------------------------------------------------------------
-- Accounts
--------------------------------------------------------------------------

checkTruthy("accounts: ensure creates", P.EnsureAccount(STEAM, 1000))

local account = P.GetAccount(STEAM)
checkTruthy("accounts: get returns the row", account ~= nil)
checkEqual("accounts: steamid round-trips", account and account.steamid64, STEAM)
checkEqual("accounts: first_seen recorded", account and account.first_seen, 1000)

P.TouchAccount(STEAM, 2000)
checkEqual("accounts: touch updates last_seen", P.GetAccount(STEAM).last_seen, 2000)
checkFalsy("accounts: unknown account is nil", P.GetAccount(OTHER))

--------------------------------------------------------------------------
-- Characters
--------------------------------------------------------------------------

local id, err = P.CreateCharacter(STEAM, 1, "A. Reyes", "researcher", '{"v":1}', 1000)
checkTruthy("characters: create returns an id", type(id) == "number", err)
checkTruthy("characters: ids are positive", (id or 0) >= 1)

local duplicate, dupErr = P.CreateCharacter(STEAM, 1, "Second", "dclass", '{"v":1}', 1000)
checkFalsy("characters: duplicate slot rejected", duplicate ~= nil)
checkTruthy("characters: duplicate slot explains why", tostring(dupErr):find("slot") ~= nil, dupErr)

local rows = P.ListCharacters(STEAM)
checkEqual("characters: list returns one row", #rows, 1)
checkEqual("characters: list keeps the name", rows[1] and rows[1].name, "A. Reyes")
checkEqual("characters: list keeps the job", rows[1] and rows[1].job, "researcher")

local second = P.CreateCharacter(STEAM, 2, "B. Vance", "dclass", '{"v":1}', 1000)
checkTruthy("characters: second slot accepted", type(second) == "number")

local sorted = P.ListCharacters(STEAM)
checkEqual("characters: list sorted by slot", sorted[1] and sorted[1].slot, 1)
checkEqual("characters: list length two", #sorted, 2)

--------------------------------------------------------------------------
-- Ownership
--------------------------------------------------------------------------

checkFalsy("ownership: other account cannot read the row", P.GetCharacter(id, OTHER) ~= nil)
checkTruthy("ownership: owner can read the row", P.GetCharacter(id, STEAM) ~= nil)

local wrongUpdate = P.UpdateCharacter(id, OTHER, "Hijacked", "dclass", '{"v":1}', 2000)
checkFalsy("ownership: other account cannot update", wrongUpdate)

local rightUpdate = P.UpdateCharacter(id, STEAM, "A. Reyes Jr", "researcher", '{"v":1}', 2000)
checkTruthy("ownership: owner can update", rightUpdate)

local wrongDelete = P.DeleteCharacter(id, OTHER)
checkFalsy("ownership: other account cannot delete", wrongDelete)
checkTruthy("ownership: row still exists after foreign delete", P.GetCharacter(id, STEAM) ~= nil)

--------------------------------------------------------------------------
-- Grants
--------------------------------------------------------------------------

checkTruthy("grants: save", P.SaveGrant(STEAM, "scpf.staff.breach", 0, "console"))
local grants = P.ListGrants(STEAM)
checkEqual("grants: list length", #grants, 1)
checkEqual("grants: perm round-trips", grants[1] and grants[1].perm, "scpf.staff.breach")

P.SaveGrant(STEAM, "scpf.staff.facility", 123456, "console")
checkEqual("grants: upsert appends", #P.ListGrants(STEAM), 2)

P.DeleteGrant(STEAM, "scpf.staff.breach")
local remaining = P.ListGrants(STEAM)
checkEqual("grants: delete removes one", #remaining, 1)
checkEqual("grants: delete keeps the other", remaining[1] and remaining[1].perm, "scpf.staff.facility")

--------------------------------------------------------------------------
-- Audit
--------------------------------------------------------------------------

P.WriteAudit({ ts = 1000, actor = STEAM, action = "test.one", target = "", detail = "first" })
P.WriteAudit({ ts = 1001, actor = STEAM, action = "test.two", target = OTHER, detail = "second" })

local audit = P.RecentAudit(10)
checkEqual("audit: both rows stored", #audit, 2)
checkEqual("audit: newest first", audit[1] and audit[1].action, "test.two")
checkEqual("audit: oldest last", audit[2] and audit[2].action, "test.one")

local limitedAudit = P.RecentAudit(1)
checkEqual("audit: limit respected", #limitedAudit, 1)
checkEqual("audit: limit returns newest", limitedAudit[1] and limitedAudit[1].action, "test.two")

--------------------------------------------------------------------------
-- Delete and degraded behaviour
--------------------------------------------------------------------------

checkTruthy("characters: owner delete succeeds", P.DeleteCharacter(id, STEAM))
checkEqual("characters: delete leaves one row", #P.ListCharacters(STEAM), 1)
checkTruthy("characters: deleted row is gone", P.GetCharacter(id, STEAM) == nil)

checkFalsy("persistence: unknown driver rejected", P.Use("nope"))
checkTruthy("persistence: still ready after a failed selection", P.Ready())
checkEqual("persistence: driver unchanged", P.GetDriverId(), "memory")

-- The memory fallback is a working store for the session; only durability is
-- lost. Modules gate their writes on Ready(), so degraded must still count.
P.Status = "degraded"
checkTruthy("persistence: the memory fallback is ready for the session", P.Ready())
P.Status = "ok"

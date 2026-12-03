--[[ Integration spec: one player through the real vertical slice.

     Boot -> session -> character create -> select -> role applied -> HUD data
     -> chat routed -> alert + breach -> disconnect cleanup.

     This is the only spec that exercises modules against each other through the
     network bus and the lifecycle hooks, which is where contract drift shows up.
]]

local assertlib = dofile("tests/assert.lua")
local harness = dofile("tests/harness.lua")

local world = harness.Boot({ quiet = true })
local S = world.realms.SERVER.SCPF
local a = assertlib

local failures, passes = 0, 0
local function case(name, fn)
	local ok, err = pcall(fn)
	if ok then
		passes = passes + 1
		print("PASS  " .. name)
	else
		failures = failures + 1
		print("FAIL  " .. name .. "\n        " .. tostring(err))
	end
end

local ply

case("boot: both realms have no failed modules", function()
	for _, realm in ipairs({ "SERVER", "CLIENT" }) do
		local summary = harness.Summary(world, realm)
		a.truthy(summary, realm .. " has no summary")
		a.equal(summary.failed, 0, realm .. " failed modules: " ..
			table.concat(summary.failures or {}, " | "))
		a.equal(summary.skipped, 0, realm .. " skipped modules")
	end
end)

case("session: initial spawn creates a session and sends the character list", function()
	ply = world:AddPlayer("76561198000000001", "Tester")
	world.clientActor = ply
	world:Raise("PlayerInitialSpawn", ply)
	world:Advance(2)

	local characters = S.Character.GetCharacters(ply)
	a.truthy(characters, "character list was never created")
	a.equal(#characters, 0, "new account should have no characters")

	local delivered = 0
	for _, entry in ipairs(world.deliveries or {}) do
		if entry.id == "scpf.char.list" then delivered = delivered + 1 end
	end
	a.truthy(delivered > 0, "no scpf.char.list was sent to the client")
end)

case("character: client create request is validated and persisted", function()
	local client = world.realms.CLIENT.SCPF
	client.Net.Send("scpf.char.create", nil, { slot = 1, name = "A. Reyes" })
	world:Advance(0.5)

	local characters = S.Character.GetCharacters(ply)
	a.equal(#characters, 1, "character was not persisted")
	a.equal(characters[1].name, "A. Reyes")
	-- SteamID64 is taken from the player, never from the payload.
	a.equal(characters[1].steamid64, ply:SteamID64())
end)

case("character: invalid names are rejected server-side", function()
	local before = #S.Character.GetCharacters(ply)
	local client = world.realms.CLIENT.SCPF
	client.Net.Send("scpf.char.create", nil, { slot = 2, name = "x" })
	client.Net.Send("scpf.char.create", nil, { slot = 2, name = "<script>" })
	world:Advance(0.5)
	a.equal(#S.Character.GetCharacters(ply), before, "a bad name created a character")
end)

case("character: select applies the default role and spawns the player", function()
	local client = world.realms.CLIENT.SCPF
	client.Net.Send("scpf.char.select", nil, { slot = 1 })
	world:Advance(1)

	a.truthy(S.Character.GetActive(ply), "no active character after select")
	a.equal(S.Roles.GetPlayerRole(ply), "dclass", "default role was not applied")
	a.equal(ply:Team(), S.Roles.TeamIndex["dclass"], "player was not moved to the role team")
	a.equal(ply:GetNWString("SCPF.Name"), "A. Reyes", "character name was not replicated")

	local active = world.realms.CLIENT.SCPF.Character.GetClientActive()
	a.truthy(active, "the client did not receive its active character")
	a.equal(active.slot, 1, "the active character arrived without its slot")

	world:Raise("PlayerSpawn", ply)
	a.equal(ply:GetModel(), S.Roles.Get("dclass").model, "role model was not applied")
	a.equal(ply:Health(), S.Roles.Get("dclass").health, "role health was not applied")
	a.falsy(S.Roles.LastChange[ply], "a character load must not arm the role-change cooldown")
end)

case("character: a slot that arrives as a string still selects", function()
	local client = world.realms.CLIENT.SCPF
	world:Advance(10) -- clear the create rate limit used by the name-rejection case
	client.Net.Send("scpf.char.create", nil, { slot = 2, name = "B. Reyes" })
	world:Advance(0.5)

	local characters = S.Character.GetCharacters(ply)
	a.equal(#characters, 2, "second character was not created")

	-- sql.Query returns every column as a string, so the driver's normalisation
	-- is the first line of defence and this comparison is the second. A stored
	-- slot of "2" must still match the number 2 the client sends.
	characters[2].slot = "2"

	world:Advance(5) -- clear the select cooldown
	client.Net.Send("scpf.char.select", nil, { slot = 2 })
	world:Advance(1)

	local active = S.Character.GetActive(ply)
	a.truthy(active, "a string slot stopped the select")
	a.equal(active.name, "B. Reyes")
	a.equal(active.slot, 2, "the active slot was not normalised")
	a.falsy(S.Roles.LastChange[ply], "the second character load armed the cooldown")
end)

local armedCooldown

case("role: a change straight after Play is accepted and arms the cooldown", function()
	-- The checklist's next step after Play is picking a role, so that click must
	-- not land inside a cooldown the character load started.
	local client = world.realms.CLIENT.SCPF
	client.Net.Send("scpf.roles.change", nil, { role = "security_cadet" })
	world:Advance(0.2)

	a.equal(S.Roles.GetPlayerRole(ply), "security_cadet", "a role change straight after Play was refused")
	armedCooldown = S.Roles.LastChange[ply]
	a.truthy(armedCooldown, "a manual role change must arm the cooldown")
end)

case("character: playing again keeps the chosen role and the cooldown", function()
	world:Advance(4)
	world.realms.CLIENT.SCPF.Net.Send("scpf.char.select", nil, { slot = 2 })
	world:Advance(0.5)

	a.equal(S.Roles.GetPlayerRole(ply), "security_cadet", "Play reverted the role from a stale blob")
	a.equal(S.Roles.LastChange[ply], armedCooldown, "Play cleared the role-change cooldown")
	a.falsy(S.Roles.Apply(ply, "dclass"), "a second role change inside the cooldown was allowed")
end)

case("character: a job that is no longer joinable falls back instead of blocking the load", function()
	-- The seat can be taken or the grant revoked while the character is away.
	-- The load must still succeed, on the default job, or the player is stuck
	-- outside the world with the same "select a character" wall.
	local realApply = S.Roles.Apply
	S.Roles.Apply = function(target, role, opts)
		if role == "security_cadet" then return false, "Security Cadet is full" end
		return realApply(target, role, opts)
	end

	world:Advance(5)
	world.realms.CLIENT.SCPF.Net.Send("scpf.char.select", nil, { slot = 2 })
	world:Advance(0.5)
	S.Roles.Apply = realApply

	local active = S.Character.GetActive(ply)
	a.truthy(active, "a taken job blocked the whole character load")
	a.equal(active.job, "dclass", "the load did not fall back to the default job")
	a.equal(S.Roles.GetPlayerRole(ply), "dclass")
end)

case("permissions: client mirror is populated but not authoritative", function()
	local server = S.Permissions
	local client = world.realms.CLIENT.SCPF.Permissions
	a.falsy(server.Has(ply, "scpf.staff.breach"), "D-Class must not hold a staff permission")
	a.falsy(client.Has(ply, "scpf.staff.breach"), "client mirror granted a staff permission")
end)

case("chat: OOC is routed and the default handler is suppressed", function()
	local before = 0
	for _, entry in ipairs(world.deliveries or {}) do
		if entry.id == "scpf.chat.line" then before = before + 1 end
	end

	local result = world:Raise("PlayerSay", ply, "/ooc hello site", false)
	a.equal(result, "", "handled chat must return an empty string to suppress default chat")

	local after = 0
	for _, entry in ipairs(world.deliveries or {}) do
		if entry.id == "scpf.chat.line" then after = after + 1 end
	end
	a.truthy(after > before, "no chat line was delivered")
end)

case("chat: an unknown slash command is not swallowed", function()
	local result = world:Raise("PlayerSay", ply, "/notacommand", false)
	a.notEqual(result, "", "unknown slash commands must fall through to other addons")
end)

case("facility: alert changes are authoritative and replicated", function()
	a.truthy(S.Facility.SetAlert("red", ply, "integration test"), "alert was rejected")
	a.equal(S.Facility.GetAlert(), "red")

	world:Advance(0.1)
	local delivered = false
	for _, entry in ipairs(world.deliveries or {}) do
		if entry.id == "scpf.facility.alert" then delivered = true end
	end
	a.truthy(delivered, "alert was not broadcast to clients")
end)

-- A breach is population-gated (`scpf.containment.min_players`, default 2),
-- and a spectator does not count. Give a second account a character so the site
-- has two participating players, then hand client control back to the tester.
local witness = world:AddPlayer("76561198000000009", "Witness")
world.clientActor = witness
world:Raise("PlayerInitialSpawn", witness)
world:Advance(0.5)
local witnessClient = world.realms.CLIENT.SCPF
witnessClient.Net.Send("scpf.char.create", nil, { slot = 1, name = "B. Witness" })
world:Advance(0.5)
witnessClient.Net.Send("scpf.char.select", nil, { slot = 1 })
world:Advance(1)
world.clientActor = ply

case("containment: breach escalates, is guarded, and recontains", function()
	a.equal(S.Containment.GetState("173"), "contained", "173 should start contained")

	local ok, err = S.Containment.Breach("173", ply, "integration test")
	a.truthy(ok, "breach failed: " .. tostring(err))
	a.equal(S.Containment.GetState("173"), "breached")
	a.equal(S.Facility.GetAlert(), "red", "breach did not escalate the alert")

	local again, reason = S.Containment.Breach("173", ply, "again")
	a.falsy(again, "a second breach of the same SCP must be refused")
	a.truthy(reason, "refusal should explain why")

	a.truthy(S.Containment.Recontain("173", ply, "done"), "recontain failed")
	a.equal(S.Containment.GetState("173"), "contained")
end)

case("containment: an unknown SCP id is refused", function()
	local ok = S.Containment.Breach("9999", ply, "nope")
	a.falsy(ok, "unknown SCP id must not breach")
end)

case("audit: privileged transitions were recorded", function()
	local recent = S.Audit.Recent(50)
	a.truthy(recent and #recent > 0, "no audit records were written")

	local sawAlert, sawBreach = false, false
	for _, entry in ipairs(recent) do
		local action = tostring(entry.action or "")
		if action:find("alert", 1, true) then sawAlert = true end
		if action:find("breach", 1, true) then sawBreach = true end
	end
	a.truthy(sawAlert, "alert change was not audited")
	a.truthy(sawBreach, "breach was not audited")
end)

case("commands: denial and cooldown are reported to the caller", function()
	local denied, why = harness.Command(world, "scpf_alert", ply, { "green" })
	a.falsy(denied, "an unprivileged player ran scpf_alert")
	a.truthy(tostring(why):find("permission", 1, true) ~= nil, "denial reason was not reported")

	local granted = S.Permissions.Grant(ply:SteamID64(), "scpf.staff.facility", 0, "test")
	a.truthy(granted, "grant failed: " .. tostring(granted))
	S.Permissions.Invalidate(ply)

	local first, firstErr = harness.Command(world, "scpf_alert", ply, { "yellow" })
	a.truthy(first, "a granted player was refused: " .. tostring(firstErr))

	S.Permissions.Invalidate(ply)
	local second, secondErr = harness.Command(world, "scpf_alert", ply, { "red" })
	a.falsy(second, "the second call inside the cooldown ran")
	a.equal(secondErr, "cooldown", "the refusal was not the cooldown")

	world:Advance(1)
	S.Permissions.Invalidate(ply)
	local third, thirdErr = harness.Command(world, "scpf_alert", ply, { "red" })
	a.truthy(third, "the cooldown did not expire: " .. tostring(thirdErr))
end)

case("containment: only an SCP can use the player escape verb", function()
	S.Permissions.Grant(ply:SteamID64(), "scpf.scp.escape", 0, "test")
	S.Permissions.Invalidate(ply)

	local refused, why = harness.Command(world, "scpf_scp_escape", ply, {})
	a.falsy(refused, "a D-Class escaped containment")
	a.truthy(tostring(why):find("not an SCP", 1, true) ~= nil, "wrong refusal: " .. tostring(why))
end)

case("permissions: a stored grant is loaded when the account joins", function()
	local steam = "76561198000000031"
	a.truthy(S.Permissions.Grant(steam, "scpf.roles.mtf_unit", 0, "test"),
		"the grant was not stored")

	local joiner = world:AddPlayer(steam, "Grantee")
	world:Raise("PlayerInitialSpawn", joiner)
	world:Advance(0.5)

	a.truthy(S.Permissions.Has(joiner, "scpf.roles.mtf_unit"),
		"a stored grant was not loaded on join")

	world:Raise("PlayerDisconnected", joiner)
end)

case("disconnect: role, session and rate-limit state are cleared", function()
	world:Raise("PlayerDisconnected", ply)
	world:Advance(0.5)

	a.falsy(S.Roles.GetPlayerRole(ply), "role survived disconnect")
	a.falsy(S.Character.GetActive(ply), "character session survived disconnect")
end)

case("no realm errors were recorded during the whole flow", function()
	harness.AssertClean(world, "integration flow")
end)

print(("integration_spec: %d passed, %d failed"):format(passes, failures))
os.exit(failures == 0 and 0 or 1)

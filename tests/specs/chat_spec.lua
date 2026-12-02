--[[----------------------------------------------------------------------------
    chat_spec.lua -- standalone spec for the chat model.

    Runnable with plain Lua 5.1 (`lua tests/specs/chat_spec.lua`) and also under
    a harness: it does not assume the GMod stub exists. It builds the minimum
    globals the shared chat file touches at load time, then exercises the pure
    routing rules.
-----------------------------------------------------------------------------]]

local ROOT = os.getenv("SCPF_ROOT") or "scp_foundation/lua/scpf/"
local passed, failed = 0, 0

local function ok(condition, label)
	if condition then
		passed = passed + 1
	else
		failed = failed + 1
		io.write("FAIL: ", label, "\n")
	end
end

local function eq(actual, expected, label)
	if actual == expected then
		passed = passed + 1
	else
		failed = failed + 1
		io.write(("FAIL: %s (expected %q, got %q)\n"):format(label, tostring(expected), tostring(actual)))
	end
end

--------------------------------------------------------------------------
-- Minimal environment
--------------------------------------------------------------------------

_G.SCPF = { Loaded = {}, Failures = {}, Dev = { StrictGlobals = false } }
_G.SERVER = true
_G.CLIENT = false

local registered = {}
_G.hook = {
	Add = function() end,
	Remove = function() end,
	Run = function() end,
}

-- Stand-ins for the modules chat depends on.
SCPF.Net = {
	Register = function(id) registered[#registered + 1] = id end,
	Send = function() end,
}

SCPF.Permissions = {
	Register = function() end,
	Has = function() return false end,
}

SCPF.Config = {
	values = {},
	Get = function(self, id)
		if type(self) == "string" then id = self end
		return SCPF.Config.values[id]
	end,
}

SCPF.Chat = nil
assert(loadfile(ROOT .. "core/sh_log.lua"))()
assert(loadfile(ROOT .. "core/sh_util.lua"))()
assert(loadfile(ROOT .. "chat/sh_chat.lua"))()

local Chat = SCPF.Chat
assert(Chat, "chat module did not define SCPF.Chat")

--------------------------------------------------------------------------
-- Channel resolution
--------------------------------------------------------------------------

local channel, body = Chat.ResolveChannel("hello there")
eq(channel, "ic", "plain text defaults to IC")
eq(body, "hello there", "plain text body preserved")

channel, body = Chat.ResolveChannel("/ooc hello")
eq(channel, "ooc", "/ooc resolves")
eq(body, "hello", "/ooc body")

channel, body = Chat.ResolveChannel("/lo local hello")
eq(channel, "lo", "/lo resolves, not /l")
eq(body, "local hello", "/lo body keeps its spaces")

channel, body = Chat.ResolveChannel("/l hi")
eq(channel, "lo", "/l alias resolves to local OOC")

channel, body = Chat.ResolveChannel("/d test subject ready")
eq(channel, "dept", "/d resolves to department")

channel, body = Chat.ResolveChannel("/r all units respond")
eq(channel, "radio", "/r resolves to radio")

channel, body = Chat.ResolveChannel("/a staff note")
eq(channel, "staff", "/a resolves to staff")

channel, body = Chat.ResolveChannel("/me waves slowly")
eq(channel, "me", "/me resolves to emote")
eq(body, "waves slowly", "/me body")

local unknown, _, err = Chat.ResolveChannel("/advert selling")
ok(unknown == nil, "unknown slash command does not claim the message")
ok(err and err:find("unknown command"), "unknown command reports why")

local emptyChannel, emptyBody, emptyErr = Chat.ResolveChannel("/ooc")
eq(emptyChannel, "ooc", "prefix-only still identifies the channel")
eq(emptyBody, "", "prefix-only has an empty body")
ok(emptyErr ~= nil, "prefix-only reports an error")

--------------------------------------------------------------------------
-- Cleaning
--------------------------------------------------------------------------

local cleanOk, cleaned = Chat.Clean("  hello   world  ")
ok(cleanOk, "normal text passes")
eq(cleaned, "hello world", "whitespace collapsed")

local long = string.rep("a", 500)
local longOk, longClean = Chat.Clean(long, 200)
ok(longOk, "over-length text is truncated, not rejected")
eq(#longClean, 200, "truncated to max length")

local nulOk = Chat.Clean("bad\0text")
ok(nulOk, "control characters do not crash")
eq(select(2, Chat.Clean("bad\0text")), "badtext", "NUL removed")

local blankOk = Chat.Clean("   ")
ok(not blankOk, "whitespace-only is refused")

--------------------------------------------------------------------------
-- Audience
--------------------------------------------------------------------------

local speaker = { pos = { 0, 0, 0 }, alive = true, department = "security" }

local recipients = {
	{ ply = "near", pos = { 100, 0, 0 }, alive = true, department = "dclass" },
	{ ply = "far", pos = { 5000, 0, 0 }, alive = true, department = "dclass" },
	{ ply = "dead-near", pos = { 100, 0, 0 }, alive = false, department = "dclass" },
	{ ply = "same-dept", pos = { 5000, 0, 0 }, alive = true, department = "security" },
	{ ply = "staff", pos = { 5000, 0, 0 }, alive = true, department = "admin", canStaff = true },
}

SCPF.Config.values["scpf.chat.ic_radius"] = 500
SCPF.Config.values["scpf.chat.local_radius"] = 1000

local function ids(list)
	local out = {}
	for i = 1, #list do out[#out + 1] = tostring(list[i].ply) end
	table.sort(out)
	return table.concat(out, ",")
end

eq(ids(Chat.FilterAudience("ic", speaker, recipients)), "near", "IC only reaches living players in radius")
eq(ids(Chat.FilterAudience("lo", speaker, recipients)), "dead-near,near", "LOOC also reaches the dead")
eq(ids(Chat.FilterAudience("dept", speaker, recipients)), "same-dept", "department reaches only the same department")
eq(ids(Chat.FilterAudience("staff", speaker, recipients)), "staff", "staff reaches only staff")
eq(ids(Chat.FilterAudience("ooc", speaker, recipients)), "dead-near,far,near,same-dept,staff",
	"OOC reaches everyone regardless of distance, including the dead")

-- A non-staff player must never receive a staff line even if they are close.
local onlyPlayer = { { ply = "civilian", pos = { 0, 0, 0 }, alive = true, department = "security" } }
eq(ids(Chat.FilterAudience("staff", speaker, onlyPlayer)), "", "non-staff never hears staff chat")

--------------------------------------------------------------------------
-- Rate limiting
--------------------------------------------------------------------------

local state = {}
local first = Chat.AllowRate(state, 100, 1, 3)
ok(first, "first message allowed")
local second, retry = Chat.AllowRate(state, 100.1, 1, 3)
ok(not second, "second message inside the window refused")
ok(retry > 0, "refusal reports a retry delay")
local third = Chat.AllowRate(state, 104, 1, 3)
ok(third, "message allowed after the window refills")

--------------------------------------------------------------------------
-- Line building
--------------------------------------------------------------------------

local line = Chat.BuildLine("staff", "Dr. Reyes", "containment check", { self = true })
eq(line.channel, "staff", "line keeps channel")
eq(line.tag, "[STAFF]", "staff tag applied")
ok(line.staff, "staff flag set")
ok(line.self, "self flag set")

local args = Chat.BuildRenderArgs(line)
ok(#args >= 5, "render args produced")
ok(type(args[1]) == "table", "render args start with a colour")

local payload = Chat.ToPayload(line)
eq(payload.r, 255, "payload flattens colour")
local restored = Chat.FromPayload(payload)
eq(restored.text, "containment check", "payload round-trips text")
eq(restored.colour[1], payload.r, "payload restores colour")

--------------------------------------------------------------------------
-- Network registration
--------------------------------------------------------------------------

local sawLine, sawNotice = false, false
for i = 1, #registered do
	if registered[i] == "scpf.chat.line" then sawLine = true end
	if registered[i] == "scpf.chat.notice" then sawNotice = true end
end
ok(sawLine, "scpf.chat.line registered on both realms")
ok(sawNotice, "scpf.chat.notice registered on both realms")

--------------------------------------------------------------------------

print(("%d passed, %d failed"):format(passed, failed))
if failed > 0 then os.exit(1) end

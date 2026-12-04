--[[ Replay: Snapshot must trim a copy, never the live ring buffer. A first
     admin opening a replay used to shorten the buffer for every later admin. ]]

timer = {
	Create = function() end,
	Exists = function() return false end,
	Remove = function() end,
}
player = { GetAll = function() return {} end }
hook = { Add = function() end }

-- Make a full buffer exceed the 7000-byte snapshot envelope so Snapshot has to
-- trim. The exact JSON does not matter to this assertion.
util.TableToJSON = function(payload)
	return string.rep("x", #(payload.frames or {}) * 200)
end

include("scpf/staff/sv_replay.lua")

local Replay = SCPF.Replay
checkTruthy("replay: module loaded", Replay ~= nil)

local frames = {}
for i = 1, Replay.MaxFrames do
	frames[i] = { i, i, i, i, 0, 100, 1 }
end
Replay.Store["STEAM:1"] = {
	steamid = "STEAM:1",
	name = "Test Subject",
	frames = frames,
	events = { { 1, "test" } },
	updated = 10,
}

local first = Replay.Snapshot("STEAM:1")
checkTruthy("replay: snapshot returns a payload", type(first) == "string" and #first > 0)
checkEqual("replay: snapshot trims the copy", #Replay.Store["STEAM:1"].frames, Replay.MaxFrames)

local second = Replay.Snapshot("STEAM:1")
checkTruthy("replay: second snapshot still returns a payload", type(second) == "string" and #second > 0)
checkEqual("replay: second snapshot did not see a shortened buffer",
	#Replay.Store["STEAM:1"].frames, Replay.MaxFrames)
checkEqual("replay: both snapshots have the same size", #first, #second)

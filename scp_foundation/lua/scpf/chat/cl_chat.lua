--[[----------------------------------------------------------------------------
    SCPF | chat.client -- renderer
    ----------------------------------------------------------------------------
    Deliberately dumb: it formats and prints. It never decides who should have
    received a line, never re-sends one, and never trusts a line's `staff` flag
    for anything except colour (the server already filtered the audience).

    Dedupe exists because a server commonly runs two chat systems during a
    migration (this framework + DarkRP's own OOC). If the same speaker says the
    same thing twice within 300 ms, the second copy is dropped rather than shown
    twice.
-----------------------------------------------------------------------------]]

if SCPF and SCPF.Chat and SCPF.Chat.Render then return end

local Chat = SCPF.Chat
if not Chat then return end

local log = SCPF.Log.Child("chat")

Chat.RadioFeed = Chat.RadioFeed or {}
Chat.RadioFeedMax = 6
Chat.DedupeWindow = 0.3
Chat.LastLine = nil

local function colour(r, g, b)
	if Color then return Color(r, g, b) end
	return { r, g, b }
end

--- Notification line from the server (rate limits, permission denials).
--- @param text string
function Chat.Notify(text)
	if not chat or not chat.AddText then return end
	chat.AddText(colour(255, 190, 90), "[SCPF] ", colour(230, 230, 230), tostring(text))
end

--- @param line table
--- @return boolean duplicate
local function isDuplicate(line)
	local last = Chat.LastLine
	local now = SCPF.Util.Now()
	if last
		and last.name == line.name
		and last.text == line.text
		and last.channel == line.channel
		and (now - last.at) <= Chat.DedupeWindow
	then
		Chat.LastLine = { name = line.name, text = line.text, channel = line.channel, at = now }
		return true
	end
	Chat.LastLine = { name = line.name, text = line.text, channel = line.channel, at = now }
	return false
end

--- Entry point called by the shared net registration.
--- @param line table
function Chat.Render(line)
	if type(line) ~= "table" then return end
	if not chat or not chat.AddText then return end
	if isDuplicate(line) then return end

	local args = Chat.BuildRenderArgs(line, colour)
	chat.AddText(unpack(args))

	if line.channel == "radio" or line.channel == "dept" or line.channel == "staff" then
		Chat.PushRadio(line)
	end
end

--- Adds a line to the HUD radio feed (newest first, bounded).
--- @param line table
function Chat.PushRadio(line)
	local feed = Chat.RadioFeed
	table.insert(feed, 1, {
		name = line.name,
		text = line.text,
		channel = line.channel,
		at = SCPF.Util.Now(),
	})
	while #feed > Chat.RadioFeedMax do table.remove(feed) end

	if SCPF.HUD and SCPF.HUD.Invalidate then SCPF.HUD.Invalidate() end
end

log.Debug("chat renderer ready")

--[[----------------------------------------------------------------------------
    SCPF | chat.client -- renderer
    ----------------------------------------------------------------------------
    Deliberately dumb: it formats and prints. It never decides who should have
    received a line, never re-sends one, and never trusts a line's `staff` flag
    for anything except colour (the server already filtered the audience).

    Presentation: every line carries a muted HH:MM stamp and its channel tag is
    rendered as a padded badge in the channel colour. The engine chat box has no
    per-word background, so this is a text badge rather than a rounded pill.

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

--- `os.date` is available in GMod and in the headless shim; fall back to no
--- timestamp rather than raising if a realm removes it.
--- @return string
local function currentStamp()
	if type(os.date) ~= "function" then return "" end
	local ok, value = pcall(os.date, "%H:%M")
	if not ok or type(value) ~= "string" then return "" end
	return value
end

--- Builds the coloured argument list for one line. The engine chat box cannot
--- draw a rounded background behind a word, so the tag is rendered as a padded
--- bracket badge in the channel colour: the closest a text-only renderer gets
--- to a pill without replacing the chat panel and its history.
--- @param line table
--- @return table
local function buildArgs(line)
	local out = {}
	local channelColour = line.colour or { 255, 255, 255 }

	local stamp = currentStamp()
	if stamp ~= "" then
		out[#out + 1] = colour(118, 124, 136)
		out[#out + 1] = "[" .. stamp .. "] "
	end

	local tag = tostring(line.tag or "")
	if tag ~= "" then
		local inner = tag:gsub("^%[", ""):gsub("%]$", "")
		out[#out + 1] = colour(channelColour[1], channelColour[2], channelColour[3])
		out[#out + 1] = "[ " .. inner .. " ] "
	end

	out[#out + 1] = colour(226, 228, 232)
	if line.emote then
		out[#out + 1] = "* " .. tostring(line.name)
	else
		out[#out + 1] = tostring(line.name)
	end
	out[#out + 1] = colour(150, 154, 162)
	out[#out + 1] = ": "
	out[#out + 1] = colour(240, 240, 240)
	out[#out + 1] = tostring(line.text)

	return out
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

	local args = buildArgs(line)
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

--[[----------------------------------------------------------------------------
    SCPF | core.util
    ----------------------------------------------------------------------------
    Defensive helpers. Everything here is pure: no hooks, no timers, no engine
    state beyond reading a player's identifiers. That keeps it usable from the
    server, the client and the offline test harness.
-----------------------------------------------------------------------------]]

if SCPF and SCPF.Util then return end

_G.SCPF = _G.SCPF or {}

local Util = {}
SCPF.Util = Util

local floor, abs, max, min = math.floor, math.abs, math.max, math.min

--------------------------------------------------------------------------
-- Numbers
--------------------------------------------------------------------------

--- True for real, finite numbers (rejects NaN, +/-inf and numeric strings).
--- @param value any
--- @return boolean
function Util.IsFiniteNumber(value)
	return type(value) == "number" and value == value and value ~= math.huge and value ~= -math.huge
end

--- @param value any
--- @return boolean
function Util.IsInteger(value)
	return Util.IsFiniteNumber(value) and value % 1 == 0
end

--- @param value number
--- @param low number
--- @param high number
--- @return number
function Util.Clamp(value, low, high)
	if value < low then return low end
	if value > high then return high end
	return value
end

--- @param value number
--- @param decimals number|nil
--- @return number
function Util.Round(value, decimals)
	local mult = 10 ^ (decimals or 0)
	return floor(value * mult + 0.5) / mult
end

--------------------------------------------------------------------------
-- Tables
--------------------------------------------------------------------------

--- Deep copy. Handles cycles so a malformed config cannot hang the copy.
--- @param source table
--- @param seen table|nil
--- @return table
function Util.Copy(source, seen)
	if type(source) ~= "table" then return source end
	seen = seen or {}
	if seen[source] then return seen[source] end

	local out = {}
	seen[source] = out
	for key, value in pairs(source) do
		out[Util.Copy(key, seen)] = Util.Copy(value, seen)
	end
	return out
end

--- Shallow-merge `over` into `base` (mutating base). Arrays are replaced, not
--- concatenated, which is what configuration overrides expect.
--- @param base table
--- @param over table
--- @return table base
function Util.Merge(base, over)
	for key, value in pairs(over) do
		if type(value) == "table" and type(base[key]) == "table" then
			Util.Merge(base[key], value)
		else
			base[key] = value
		end
	end
	return base
end

--- @param source table
--- @return table sorted array of keys (numbers first, then strings)
function Util.SortedKeys(source)
	local numbers, strings = {}, {}
	for key in pairs(source) do
		if type(key) == "number" then
			numbers[#numbers + 1] = key
		else
			strings[#strings + 1] = tostring(key)
		end
	end
	table.sort(numbers)
	table.sort(strings)
	local out = {}
	for i = 1, #numbers do out[#out + 1] = numbers[i] end
	for i = 1, #strings do out[#out + 1] = strings[i] end
	return out
end

--- True when the table is a dense 1..n array with no other keys.
--- @param source any
--- @return boolean
function Util.IsArray(source)
	if type(source) ~= "table" then return false end
	local count = 0
	for key in pairs(source) do
		if type(key) ~= "number" or key % 1 ~= 0 or key < 1 then return false end
		count = count + 1
	end
	if count == 0 then return true end
	for i = 1, count do
		if source[i] == nil then return false end
	end
	return true
end

--- @param source table
--- @return number
function Util.Count(source)
	local count = 0
	for _ in pairs(source) do count = count + 1 end
	return count
end

--- @param list table
--- @param value any
--- @return boolean
function Util.Contains(list, value)
	for i = 1, #list do
		if list[i] == value then return true end
	end
	return false
end

--------------------------------------------------------------------------
-- Strings
--------------------------------------------------------------------------

--- Removes control characters and NUL bytes, trims, and hard-truncates.
--- Used for every player-supplied display string before it reaches the engine
--- or the database.
--- @param value any
--- @param maxLen number|nil
--- @return string
function Util.SanitizeString(value, maxLen)
	if value == nil then return "" end
	local text = tostring(value)
	-- Strip NUL and every C0/C1 control character except nothing: display text
	-- never legitimately needs a control character.
	text = text:gsub("[%z\1-\31\127]", "")
	text = text:gsub("\194[\128-\159]", "") -- UTF-8 C1 controls (U+0080..U+009F)
	text = text:gsub("^%s+", ""):gsub("%s+$", "")
	text = text:gsub("%s+", " ")
	maxLen = maxLen or 256
	if #text > maxLen then
		text = text:sub(1, maxLen)
	end
	return text
end

--- Collapses a display name and validates its shape.
--- Allows letters, digits, spaces, and . ' - _ so roleplay names like
--- "Dr. A. Reyes" survive, and rejects anything that could be markup.
--- @param value any
--- @param minLen number
--- @param maxLen number
--- @return boolean ok, string|nil clean, string|nil err
function Util.ValidateDisplayName(value, minLen, maxLen)
	if type(value) ~= "string" then return false, nil, "name must be text" end
	local clean = Util.SanitizeString(value, maxLen)
	if #clean < (minLen or 2) then
		return false, nil, ("name must be at least %d characters"):format(minLen or 2)
	end
	if #clean > (maxLen or 32) then
		return false, nil, ("name must be at most %d characters"):format(maxLen or 32)
	end
	if not clean:match("^[%w%s%.'%-_]+$") then
		return false, nil, "name may only contain letters, digits, spaces and . ' - _"
	end
	if not clean:match("%a") then
		return false, nil, "name must contain a letter"
	end
	return true, clean, nil
end

--- True for strings safe to use as a namespaced identifier (config ids,
--- permission strings, module ids, network strings).
--- @param value any
--- @return boolean
function Util.IsIdentifier(value)
	return type(value) == "string" and #value <= 96 and value:match("^[%a_][%w_]*%.[%w_%.]+$") ~= nil
end

--- @param value any
--- @param maxLen number
--- @return string
function Util.Truncate(value, maxLen)
	local text = tostring(value or "")
	if #text <= maxLen then return text end
	return text:sub(1, maxLen)
end

--- Escapes a string for display in a chat line (no colour markup injection).
--- @param value any
--- @return string
function Util.ChatSafe(value)
	local text = Util.SanitizeString(value, 512)
	return text:gsub("[%^~]", "")
end

--- @param seconds number
--- @return string e.g. "2m 05s"
function Util.FormatDuration(seconds)
	seconds = max(0, floor(tonumber(seconds) or 0))
	local minutes = floor(seconds / 60)
	local remainder = seconds % 60
	if minutes >= 60 then
		local hours = floor(minutes / 60)
		return ("%dh %02dm"):format(hours, minutes % 60)
	end
	if minutes > 0 then
		return ("%dm %02ds"):format(minutes, remainder)
	end
	return ("%ds"):format(remainder)
end

--------------------------------------------------------------------------
-- Time
--------------------------------------------------------------------------

--- Wall-clock seconds. Persistence and expiry use this, not CurTime, so a
--- value written before a map change still means something afterwards.
--- @return number
function Util.UnixTime()
	return os.time()
end

--- Monotonic-ish seconds for cooldowns inside one session.
--- @return number
function Util.Now()
	if CurTime then return CurTime() end
	return os.clock()
end

--------------------------------------------------------------------------
-- Players (read-only helpers; never mutate a player from Util)
--------------------------------------------------------------------------

--- Stable 64-bit SteamID, or nil for bots/listen-host edge cases.
--- @param ply Player
--- @return string|nil
function Util.SteamID64(ply)
	if not IsValid(ply) then return nil end
	local ok, id = pcall(ply.SteamID64, ply)
	if ok and type(id) == "string" and #id >= 15 then return id end
	return nil
end

--- Safe nickname for logs and fallback display, stripped of markup.
--- @param ply Player
--- @return string
function Util.PlayerName(ply)
	if not IsValid(ply) then return "unknown" end
	local ok, nick = pcall(ply.Nick, ply)
	return Util.Truncate(Util.SanitizeString(ok and nick or "unknown", 64), 64)
end

--- One identity shape for every audit, facility and containment record.
--- Player -> SteamID64 (or "unknown" for a bot/listen-host edge case) and nickname;
--- non-empty string -> the label is both id and name ("automatic", scripted action);
--- empty string, nil or anything else -> "console", so no record is ever written
--- with a blank actor column.
--- @param actor Player|string|nil
--- @return string id, string name
function Util.ActorIdentity(actor)
	if type(actor) == "string" then
		if actor == "" then return "console", "console" end
		return actor, actor
	end

	if IsValid and IsValid(actor) and actor.IsPlayer and actor:IsPlayer() then
		return Util.SteamID64(actor) or "unknown", Util.PlayerName(actor)
	end

	return "console", "console"
end

--- @param ply Player
--- @return boolean
function Util.IsStaff(ply)
	if not IsValid(ply) then return false end
	return ply:IsAdmin() or ply:IsSuperAdmin()
end

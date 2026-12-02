--[[----------------------------------------------------------------------------
    SCPF | core.log
    ----------------------------------------------------------------------------
    A small leveled logger instead of scattered print() calls:

      * one place to change verbosity (SCPF.Config "scpf.core.log_level")
      * a bounded ring buffer so `scpf_status` and bug reports can show the last
        N lines without a log file
      * sinks, so a module can forward warnings to staff chat or a file without
        every caller knowing about it

    SECURITY: never log credentials, connection strings, full config dumps or
    player personal data. Log identifiers (SteamID64) only when the record is
    itself an audit record. `Log.Scrub` masks the most common shapes of secret
    so an accidental message does not leak one into a console log.
-----------------------------------------------------------------------------]]

if SCPF and SCPF.Log then return end

_G.SCPF = _G.SCPF or {}

local Log = {}
SCPF.Log = Log

Log.Levels = { trace = 10, debug = 20, info = 30, warn = 40, error = 50, none = 100 }
Log.Level = Log.Levels.info
Log.Buffer = {}
Log.BufferSize = 250
Log.Sinks = {}
Log.Prefix = "[SCPF]"

local LEVEL_NAMES = { [10] = "TRACE", [20] = "DEBUG", [30] = "INFO", [40] = "WARN", [50] = "ERROR" }

--- @param name string|number
--- @return number|nil
function Log.ParseLevel(name)
	if type(name) == "number" then
		for _, value in pairs(Log.Levels) do
			if value == name then return name end
		end
		return nil
	end
	if type(name) == "string" then
		return Log.Levels[name:lower()]
	end
	return nil
end

--- @param name string|number
--- @return boolean ok
function Log.SetLevel(name)
	local level = Log.ParseLevel(name)
	if not level then return false end
	Log.Level = level
	return true
end

--- Masks likely secrets so a careless log line cannot become a credential leak.
--- This is a safety net, not permission to log secrets.
--- @param text string
--- @return string
function Log.Scrub(text)
	text = tostring(text)
	-- key=value / key: "value" where the key looks secret-ish
	text = text:gsub("([%w_%-%.:]-[Pp]ass[%w_%-]*[%s]*[=:][%s]*)(%S+)", "%1***")
	text = text:gsub("([%w_%-%.:]-[Tt]oken[%w_%-]*[%s]*[=:][%s]*)(%S+)", "%1***")
	text = text:gsub("([%w_%-%.:]-[Ss]ecret[%w_%-]*[%s]*[=:][%s]*)(%S+)", "%1***")
	text = text:gsub("([%w_%-%.:]-[Kk]ey[%w_%-]*[%s]*[=:][%s]*)(%S+)", "%1***")
	-- 40+ char base64-ish blobs (Discord bot tokens, API keys)
	text = text:gsub("[%w_%-%.]{40,}", function(match)
		if match:find("%.") and #match < 60 then return match end
		return (match:sub(1, 4) .. "***")
	end)
	return text
end

--- @param sink function(levelName: string, message: string, level: number)
--- @return function remove
function Log.AddSink(sink)
	if type(sink) ~= "function" then return function() end end
	Log.Sinks[#Log.Sinks + 1] = sink
	local index = #Log.Sinks
	return function()
		Log.Sinks[index] = nil
	end
end

local function emit(levelName, message)
	local level = Log.Levels[levelName] or Log.Levels.info
	local line = ("%s[%s] %s"):format(Log.Prefix, LEVEL_NAMES[level] or levelName:upper(), message)

	Log.Buffer[#Log.Buffer + 1] = { level = levelName, message = message, time = SysTime and SysTime() or os.time() }
	while #Log.Buffer > Log.BufferSize do table.remove(Log.Buffer, 1) end

	if level >= Log.Levels.warn then
		-- GMod provides Msg/MsgC; plain Lua has print. Both must survive a
		-- message that is not a string.
		if Msg then Msg(line .. "\n") else print(line) end
	else
		if Msg then Msg(line .. "\n") else print(line) end
	end

	for i = #Log.Sinks, 1, -1 do
		local sink = Log.Sinks[i]
		local ok, err = pcall(sink, levelName, message, level)
		if not ok then
			Log.Sinks[i] = nil
			if Msg then Msg(("%s[sink] removed after error: %s\n"):format(Log.Prefix, tostring(err))) end
		end
	end

	return line
end

--- Core logging call. Formatting failures are swallowed in favour of the raw
--- format string, so a bad format spec can never take a server down.
--- @param levelName string
--- @param fmt string
--- @return string message
function Log.Write(levelName, fmt, ...)
	local level = Log.Levels[levelName] or Log.Levels.info
	if level < Log.Level then return "" end

	local message
	if select("#", ...) > 0 then
		local ok, formatted = pcall(string.format, tostring(fmt), ...)
		message = ok and formatted or tostring(fmt)
	else
		message = tostring(fmt)
	end

	message = Log.Scrub(message)
	emit(levelName, message)
	return message
end

function Log.Trace(fmt, ...) return Log.Write("trace", fmt, ...) end
function Log.Debug(fmt, ...) return Log.Write("debug", fmt, ...) end
function Log.Info(fmt, ...) return Log.Write("info", fmt, ...) end
function Log.Warn(fmt, ...) return Log.Write("warn", fmt, ...) end
function Log.Error(fmt, ...) return Log.Write("error", fmt, ...) end

--- Last N buffered entries, oldest first.
--- @param count number|nil
--- @return table
function Log.Recent(count)
	count = math.max(1, math.floor(tonumber(count) or 20))
	local out = {}
	local first = math.max(1, #Log.Buffer - count + 1)
	for i = first, #Log.Buffer do out[#out + 1] = Log.Buffer[i] end
	return out
end

--- A namespaced logger: `local log = SCPF.Log.Child("roles")` then
--- `log.Warn("...")`, which prefixes "roles: ".
--- @param tag string
--- @return table
function Log.Child(tag)
	tag = tostring(tag)
	local child = { Tag = tag }
	local function wrap(levelName)
		return function(fmt, ...)
			return Log.Write(levelName, tag .. ": " .. tostring(fmt), ...)
		end
	end
	child.Trace = wrap("trace")
	child.Debug = wrap("debug")
	child.Info = wrap("info")
	child.Warn = wrap("warn")
	child.Error = wrap("error")
	return child
end

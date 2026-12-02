--[[----------------------------------------------------------------------------
    tests/gmod_stub.lua -- a small, honest Garry's Mod API shim
    ----------------------------------------------------------------------------
    Runs the real addon files, unmodified, in two isolated Lua environments that
    behave like the server and the client realm. That is enough to execute the
    loader, config, permission, net-schema, role, persistence and chat code paths
    offline, which is far better than eyeballing them.

    What it does NOT emulate: rendering, physics, traces, the engine's net
    serialisation format, or DarkRP's internals. Anything that depends on those
    is either stubbed to a documented default or left untested, and the test
    report says so.
-----------------------------------------------------------------------------]]

local Stub = {}

local realType = type
local function isTable(value) return realType(value) == "table" end

local function deepCopy(value, seen)
	if not isTable(value) then return value end
	seen = seen or {}
	if seen[value] then return seen[value] end
	local out = {}
	seen[value] = out
	for key, item in pairs(value) do out[deepCopy(key, seen)] = deepCopy(item, seen) end
	return out
end
Stub.DeepCopy = deepCopy

--------------------------------------------------------------------------
-- Minimal JSON (util.TableToJSON / util.JSONToTable)
--------------------------------------------------------------------------

local function jsonEscape(text)
	return (text:gsub('[%c"\\]', function(char)
		local map = { ['"'] = '\\"', ['\\'] = '\\\\', ['\b'] = '\\b', ['\f'] = '\\f',
			['\n'] = '\\n', ['\r'] = '\\r', ['\t'] = '\\t' }
		return map[char] or ("\\u%04x"):format(char:byte())
	end))
end

local function isArray(value)
	local count = 0
	for key in pairs(value) do
		if realType(key) ~= "number" or key % 1 ~= 0 or key < 1 then return false end
		count = count + 1
	end
	for i = 1, count do if value[i] == nil then return false end end
	return true
end

local function jsonEncode(value, indent, level)
	level = level or 0
	local valueType = realType(value)
	if value == nil then return "null" end
	if valueType == "boolean" then return tostring(value) end
	if valueType == "number" then return tostring(value) end
	if valueType == "string" then return '"' .. jsonEscape(value) .. '"' end
	if valueType ~= "table" then return "null" end

	local pad = indent and ("\n" .. string.rep("  ", level + 1)) or ""
	local closePad = indent and ("\n" .. string.rep("  ", level)) or ""
	local parts = {}

	if isArray(value) then
		for i = 1, #value do parts[i] = jsonEncode(value[i], indent, level + 1) end
		return "[" .. pad .. table.concat(parts, "," .. (indent and " " or "")) .. closePad .. "]"
	end

	for key, item in pairs(value) do
		parts[#parts + 1] = '"' .. jsonEscape(tostring(key)) .. '":' ..
			(indent and " " or "") .. jsonEncode(item, indent, level + 1)
	end
	return "{" .. pad .. table.concat(parts, "," .. (indent and " " or "")) .. closePad .. "}"
end

local function jsonDecode(text)
	local position = 1

	local function skip()
		while position <= #text and text:sub(position, position):match("%s") do position = position + 1 end
	end

	local parseValue

	local function parseString()
		position = position + 1
		local out = {}
		while position <= #text do
			local char = text:sub(position, position)
			if char == '"' then
				position = position + 1
				return table.concat(out)
			elseif char == "\\" then
				local nextChar = text:sub(position + 1, position + 1)
				local map = { b = "\b", f = "\f", n = "\n", r = "\r", t = "\t", ['"'] = '"', ["\\"] = "\\" }
				if map[nextChar] then
					out[#out + 1] = map[nextChar]
					position = position + 2
				elseif nextChar == "u" then
					local hex = text:sub(position + 2, position + 5)
					out[#out + 1] = string.char(tonumber(hex, 16) % 256)
					position = position + 6
				else
					position = position + 2
				end
			else
				out[#out + 1] = char
				position = position + 1
			end
		end
		error("unterminated string")
	end

	local function parseNumber()
		local start = position
		while position <= #text and text:sub(position, position):match("[%-%d%.eE+]") do
			position = position + 1
		end
		return tonumber(text:sub(start, position - 1))
	end

	parseValue = function()
		skip()
		local char = text:sub(position, position)
		if char == "{" then
			position = position + 1
			local out = {}
			skip()
			if text:sub(position, position) == "}" then position = position + 1 return out end
			while true do
				skip()
				local key = parseString()
				skip()
				assert(text:sub(position, position) == ":", "expected ':'")
				position = position + 1
				out[key] = parseValue()
				skip()
				local separator = text:sub(position, position)
				position = position + 1
				if separator == "}" then return out end
				assert(separator == ",", "expected ',' or '}'")
			end
		elseif char == "[" then
			position = position + 1
			local out = {}
			skip()
			if text:sub(position, position) == "]" then position = position + 1 return out end
			while true do
				out[#out + 1] = parseValue()
				skip()
				local separator = text:sub(position, position)
				position = position + 1
				if separator == "]" then return out end
				assert(separator == ",", "expected ',' or ']'")
			end
		elseif char == '"' then
			return parseString()
		elseif text:sub(position, position + 3) == "true" then
			position = position + 4 return true
		elseif text:sub(position, position + 4) == "false" then
			position = position + 5 return false
		elseif text:sub(position, position + 3) == "null" then
			position = position + 4 return nil
		end
		return parseNumber()
	end

	local value = parseValue()
	return value
end

Stub.JSONEncode = jsonEncode
Stub.JSONDecode = jsonDecode

--------------------------------------------------------------------------
-- Vector / Color
--------------------------------------------------------------------------

local VectorMeta = {}
VectorMeta.__index = VectorMeta
function VectorMeta:Length() return math.sqrt(self.x * self.x + self.y * self.y + self.z * self.z) end
function VectorMeta:Distance(other)
	local dx, dy, dz = self.x - other.x, self.y - other.y, self.z - other.z
	return math.sqrt(dx * dx + dy * dy + dz * dz)
end
function VectorMeta:Dot(other) return self.x * other.x + self.y * other.y + self.z * other.z end
function VectorMeta:Sub(other) return setmetatable({ x = self.x - other.x, y = self.y - other.y, z = self.z - other.z }, VectorMeta) end
function VectorMeta:Add(other) return setmetatable({ x = self.x + other.x, y = self.y + other.y, z = self.z + other.z }, VectorMeta) end
function VectorMeta:Mul(scale) return setmetatable({ x = self.x * scale, y = self.y * scale, z = self.z * scale }, VectorMeta) end
function VectorMeta:GetNormalized()
	local length = self:Length()
	if length == 0 then return setmetatable({ x = 0, y = 0, z = 0 }, VectorMeta) end
	return setmetatable({ x = self.x / length, y = self.y / length, z = self.z / length }, VectorMeta)
end
function VectorMeta:__tostring() return ("Vector(%s, %s, %s)"):format(self.x, self.y, self.z) end

local function Vector(x, y, z)
	return setmetatable({ x = x or 0, y = y or 0, z = z or 0 }, VectorMeta)
end
Stub.Vector = Vector

--------------------------------------------------------------------------
-- World
--------------------------------------------------------------------------

local function makeTimerAPI(env)
	local timers = {}
	local api = {}

	function api.Create(name, delay, reps, fn)
		timers[name] = { delay = delay, remaining = delay, reps = reps or 0, fn = fn, elapsed = 0 }
	end

	function api.Remove(name) timers[name] = nil end
	function api.Exists(name) return timers[name] ~= nil end

	function api.Simple(delay, fn)
		local name = "simple." .. tostring({})
		api.Create(name, delay, 1, fn)
		return name
	end

	function api.Start(name)
		if timers[name] then timers[name].remaining = timers[name].delay end
	end

	function api.Advance(delta)
		local pending = {}
		for name in pairs(timers) do pending[#pending + 1] = name end
		for _, name in ipairs(pending) do
			local entry = timers[name]
			if entry then
				entry.remaining = entry.remaining - delta
				if entry.remaining <= 0 then
					entry.remaining = entry.remaining + math.max(entry.delay, 0.001)
					entry.elapsed = entry.elapsed + 1
					local ok, err = pcall(entry.fn)
					if not ok then env.__errors[#env.__errors + 1] = "timer " .. name .. ": " .. tostring(err) end
					if entry.reps > 0 and entry.elapsed >= entry.reps then timers[name] = nil end
				end
			end
		end
	end

	api._timers = timers
	return api
end

local function makeHookAPI(env)
	local hooks = {}
	local api = {}

	function api.Add(event, name, fn)
		hooks[event] = hooks[event] or {}
		if hooks[event][name] then env.__errors[#env.__errors + 1] = "duplicate hook " .. event .. "/" .. name end
		hooks[event][name] = fn
	end

	function api.Remove(event, name)
		if hooks[event] then hooks[event][name] = nil end
	end

	function api.GetTable() return hooks end

	function api.Call(event, ...)
		local results
		for _, fn in pairs(hooks[event] or {}) do
			local ok, a, b, c = pcall(fn, ...)
			if not ok then
				env.__errors[#env.__errors + 1] = "hook " .. event .. ": " .. tostring(a)
			elseif a ~= nil then
				results = { a, b, c }
			end
		end
		return results
	end

	function api.Run(event, ...)
		local results = api.Call(event, ...)
		return results and results[1] or nil
	end

	return api, hooks
end

local function makePlayer(world, steamid64, nick)
	local ply = {
		__valid = true,
		__steamid64 = steamid64,
		__nick = nick,
		__team = 1,
		__health = 100,
		__armor = 0,
		__nw = {},
		__table = {},
		__admin = false,
		__superadmin = false,
		__model = "models/player/police.mdl",
		__pos = Vector(0, 0, 0),
		__aim = Vector(1, 0, 0),
		__visible = {},
		__walkSpeed = 240,
		__runSpeed = 400,
		__damage = {},
		__killed = false,
		__userId = world.nextUserId,
	}
	world.nextUserId = world.nextUserId + 1
	return setmetatable(ply, world.PlayerMeta)
end

function Stub.NewWorld(options)
	options = options or {}
	local world = {
		root = options.root or "scp_foundation/lua/",
		files = {},
		logs = {},
		quiet = options.quiet ~= false,
		players = {},
		nextUserId = 1,
		concommands = {},
		convars = {},
		events = {},
		addedCSLua = {},
		netMessages = {},
	}

	world.PlayerMeta = {}
	local meta = world.PlayerMeta
	meta.__index = meta

	function meta:IsValid() return self.__valid == true end
	function meta:IsPlayer() return true end
	function meta:SteamID64() return self.__steamid64 end
	function meta:SteamID() return "STEAM_0:1:" .. tostring(tonumber(self.__steamid64:sub(-9)) or 1) end
	function meta:Nick() return self.__nick end
	function meta:Name() return self.__nick end
	function meta:UserID() return self.__userId end
	function meta:Team() return self.__team end
	function meta:SetTeam(id) self.__team = id end
	function meta:IsAdmin() return self.__admin end
	function meta:IsSuperAdmin() return self.__superadmin end
	function meta:IsBot() return false end
	function meta:IsListenServerHost() return false end
	function meta:GetObserverMode() return 0 end
	function meta:Alive() return self.__health > 0 and not self.__killed end
	function meta:Health() return self.__health end
	function meta:SetHealth(value) self.__health = value end
	function meta:Armor() return self.__armor end
	function meta:SetArmor(value) self.__armor = value end
	function meta:GetModel() return self.__model end
	function meta:SetModel(model) self.__model = model end
	function meta:SetModelScale() end
	function meta:SetViewOffset() end
	function meta:SetViewOffsetDucked() end
	function meta:SetJumpPower() end
	function meta:GetWalkSpeed() return self.__walkSpeed end
	function meta:SetWalkSpeed(value) self.__walkSpeed = value end
	function meta:GetRunSpeed() return self.__runSpeed end
	function meta:SetRunSpeed(value) self.__runSpeed = value end
	function meta:GetPos() return self.__pos end
	function meta:SetPos(position) self.__pos = position end
	function meta:EyePos() return Vector(self.__pos.x, self.__pos.y, self.__pos.z + 64) end
	function meta:GetShootPos() return self:EyePos() end
	function meta:GetAimVector() return self.__aim end
	function meta:SetEyeAngles() end
	function meta:Visible(other)
		if self.__visible[other] ~= nil then return self.__visible[other] end
		return true
	end
	function meta:SetVisible(other, value) self.__visible[other] = value end
	function meta:GetNWString(key, fallback) return self.__nw[key] or fallback end
	function meta:SetNWString(key, value) self.__nw[key] = value end
	function meta:GetNWInt(key, fallback) return self.__nw[key] or fallback end
	function meta:SetNWInt(key, value) self.__nw[key] = value end
	function meta:GetNWBool(key, fallback)
		local value = self.__nw[key]
		if value == nil then return fallback end
		return value
	end
	function meta:SetNWBool(key, value) self.__nw[key] = value end
	function meta:GetTable() return self.__table end
	function meta:SetTable(value) self.__table = value end
	function meta:PrintMessage(_, message)
		world.logs[#world.logs + 1] = "[chat][" .. self.__nick .. "] " .. tostring(message)
	end
	function meta:ChatPrint(message) self:PrintMessage(0, message) end
	function meta:StripWeapons() self.__stripped = true end
	function meta:Give(weapon) self.__weapons = self.__weapons or {}; self.__weapons[#self.__weapons + 1] = weapon end
	function meta:HasWeapon(weapon)
		for _, item in ipairs(self.__weapons or {}) do if item == weapon then return true end end
		return false
	end
	function meta:Kick(reason) self.__valid = false; self.__kicked = reason or "kicked" end
	function meta:Spawn() self.__spawned = (self.__spawned or 0) + 1; self.__health = 100 end
	function meta:TakeDamage(amount, attacker)
		self.__damage[#self.__damage + 1] = { amount = amount, attacker = attacker }
		self.__health = self.__health - amount
		if self.__health <= 0 then self.__killed = true; self.__health = 0 end
	end
	function meta:Kill() self.__health = 0; self.__killed = true end
	function meta:KillSilent() self:Kill() end
	function meta:SetUserGroup(group) self.__group = group end
	function meta:IsUserGroup(group) return self.__group == group end
	function meta:Freeze() end
	function meta:SetNoDraw() end
	function meta:SetCollisionGroup() end
	function meta:SetDSP() end

	world.Vector = Vector
	world.Color = function(r, g, b, a) return { r = r, g = g, b = b, a = a or 255 } end

	function world:AddPlayer(steamid64, nick, admin, superadmin)
		local ply = makePlayer(self, steamid64, nick)
		ply.__admin = admin == true
		ply.__superadmin = superadmin == true
		self.players[#self.players + 1] = ply
		return ply
	end

	function world:GetPlayers() return self.players end

	function world:Advance(seconds)
		-- Move the shared clock as well as timers. `Util.Now` is `CurTime`, which
		-- reads this clock, so a cooldown that never advances could never be
		-- tested (and a first-use bug hid behind exactly that).
		self.clock = (self.clock or 0) + (tonumber(seconds) or 0)
		for _, realm in pairs(self.realms) do realm.timer.Advance(seconds) end
	end

	function world:Raise(event, ...)
		-- GMod's hook.Call returns the first value a hook returned, not a table of
		-- results. Mirror that here so a spec sees exactly what the engine would.
		local results = self.realms.SERVER.hook.Call(event, ...)
		self.realms.CLIENT.hook.Call(event, ...)
		if results then return results[1], results[2], results[3] end
		return nil
	end

	-- Net bus: deliveries are deep-copied and executed on the receiving realm,
	-- which catches accidental shared-table aliasing between realms.
	function world:Deliver(fromRealmName, id, payload, sender)
		local targetName = fromRealmName == "SERVER" and "CLIENT" or "SERVER"
		local target = self.realms[targetName]
		local callbacks = self.netMessages[targetName] and self.netMessages[targetName][id]

		self.deliveries = self.deliveries or {}
		self.deliveries[#self.deliveries + 1] = { from = fromRealmName, to = targetName, id = id }

		-- The payload is materialised in the *receiving* realm, exactly as the
		-- engine would hand it over after serialisation.
		target.__netIncoming = deepCopy(payload)

		if not callbacks or #callbacks == 0 then return 0 end
		local delivered = 0
		for _, callback in ipairs(callbacks) do
			local ok, err = pcall(callback, 0, sender)
			if not ok then
				target.__errors[#target.__errors + 1] = "net " .. id .. ": " .. tostring(err)
			end
			delivered = delivered + 1
		end
		return delivered
	end

	world.realms = {}

	------------------------------------------------------------------
	-- Realm construction
	------------------------------------------------------------------
	local function makeRealm(name)
		local env = {}
		env._G = env
		env.SERVER = name == "SERVER"
		env.CLIENT = name == "CLIENT"
		env.__errors = {}
		env.__name = name

		setmetatable(env, { __index = _G })

		-- Pre-seed the namespace so a previous world (or a spec that leaked a
		-- global) can never bleed into this realm through the __index fallback.
		-- Every framework file guards with `if SCPF.X then return end`, so a
		-- shared namespace would silently skip every module and still report
		-- them as loaded.
		env.SCPF = {}

		local function log(prefix, message)
			if not world.quiet then print(prefix .. " " .. tostring(message)) end
			world.logs[#world.logs + 1] = "[" .. name .. "]" .. prefix .. " " .. tostring(message)
		end

		env.print = function(...)
			local parts = {}
			for i = 1, select("#", ...) do parts[i] = tostring((select(i, ...))) end
			log("", table.concat(parts, "\t"))
		end
		env.Msg = function(text) log("", text) end
		env.MsgC = function(_, text) log("", text) end
		env.MsgN = env.Msg
		env.PrintTable = function() end
		env.ErrorNoHalt = function(text) env.__errors[#env.__errors + 1] = tostring(text) end

		env.hook, env.__hooks = makeHookAPI(env)
		env.timer = makeTimerAPI(env)

		env.Vector = Vector
		env.Angle = function(p, y, r) return { p = p or 0, y = y or 0, r = r or 0 } end
		env.Color = world.Color
		env.IsColor = function(value) return isTable(value) and value.r ~= nil end
		env.isvector = function(value) return isTable(value) and value.x ~= nil and value.z ~= nil end

		env.IsValid = function(value)
			if not isTable(value) then return false end
			if value.__valid == false then return false end
			return true
		end

		env.team = {
			SetUp = function(id, teamName, colour)
				world.teams = world.teams or {}
				world.teams[id] = { name = teamName, color = colour }
			end,
			GetName = function(id) return world.teams and world.teams[id] and world.teams[id].name or ("Team " .. tostring(id)) end,
			GetColor = function(id) return world.teams and world.teams[id] and world.teams[id].color or { r = 255, g = 255, b = 255 } end,
			NumPlayers = function(id)
				local count = 0
				for _, ply in ipairs(world.players) do if ply:Team() == id then count = count + 1 end end
				return count
			end,
			GetAllTeams = function() return world.teams or {} end,
			GetPlayers = function(id) return world.players end,
		}
		env.TEAM_SPECTATOR = 1
		env.TEAM_UNASSIGNED = 0

		env.player = {
			GetAll = function() return world.players end,
			GetByID = function(id) return world.players[id] or world.players[1] end,
			GetHumans = function() return world.players end,
			GetBots = function() return {} end,
		}
		env.Entity = function() return nil end
		env.FindMetaTable = function() return meta end

		env.util = {
			-- Kept on the world table, not in the realm's global environment: a
			-- global here would look like a leak to the loader's own detector.
			AddNetworkString = function(id)
				local strings = env.__scpfTestWorld and env.__scpfTestWorld.netStrings or {}
				if env.__scpfTestWorld then env.__scpfTestWorld.netStrings = strings end
				strings[id] = true
			end,
			TableToJSON = function(value, pretty) return jsonEncode(value, pretty == true) end,
			JSONToTable = function(text)
				local ok, value = pcall(jsonDecode, text)
				if not ok then return nil end
				return value
			end,
			SteamIDTo64 = function(id) return id end,
			SteamIDFrom64 = function(id) return id end,
			CRC = function(text) return #tostring(text) end,
			GetModelInfo = function(path) return { model = path } end,
			IsValidModel = function(path) return type(path) == "string" and path:sub(-4) == ".mdl" end,
			IsUselessModel = function() return false end,
		}
		env.string.Replace = env.string.Replace or function(text, from, to)
			return (text:gsub(from:gsub("[%p]", "%%%0"), to))
		end
		env.string.Trim = function(text) return (text:gsub("^%s+", ""):gsub("%s+$", "")) end
		env.string.Explode = function(separator, text, withPatterns)
			local out = {}
			if text == "" then return out end
			local pattern = withPatterns and separator or (separator:gsub("[%p]", "%%%0"))
			local start = 1
			while true do
				local from, to = text:find(pattern, start)
				if not from then
					out[#out + 1] = text:sub(start)
					break
				end
				out[#out + 1] = text:sub(start, from - 1)
				start = to + 1
			end
			return out
		end
		env.string.Implode = function(separator, list) return table.concat(list, separator) end
		env.string.StartWith = function(text, prefix) return text:sub(1, #prefix) == prefix end
		env.string.EndWith = function(text, suffix) return suffix == "" or text:sub(-#suffix) == suffix end

		env.table.HasValue = function(list, value)
			for i = 1, #list do if list[i] == value then return true end end
			return false
		end
		env.table.Copy = deepCopy
		env.table.GetKeys = function(source)
			local out = {}
			for key in pairs(source) do out[#out + 1] = key end
			return out
		end
		env.table.Count = function(source)
			local count = 0
			for _ in pairs(source) do count = count + 1 end
			return count
		end
		env.table.IsEmpty = function(source) return next(source) == nil end
		env.table.Add = function(target, source)
			for _, value in ipairs(source) do target[#target + 1] = value end
			return target
		end
		env.table.Random = function(source) return source[1] end

		env.net = {
			Start = function(id) env.__net = { id = id, data = nil } end,
			WriteTable = function(value) env.__net.data = deepCopy(value) end,
			WriteString = function(value) env.__net.data = value end,
			WriteUInt = function(value) env.__net.data = value end,
			WriteInt = function(value) env.__net.data = value end,
			WriteBool = function(value) env.__net.data = value end,
			WriteEntity = function(value) env.__net.data = value end,
			ReadTable = function() return deepCopy(env.__netIncoming) end,
			ReadString = function() return env.__netIncoming end,
			ReadUInt = function() return env.__netIncoming or 0 end,
			ReadInt = function() return env.__netIncoming or 0 end,
			ReadBool = function() return env.__netIncoming == true end,
			ReadEntity = function() return env.__netIncoming end,
			Send = function(target)
				if env.SERVER then
					world:Deliver("SERVER", env.__net.id, env.__net.data, target)
				else
					world:Deliver("CLIENT", env.__net.id, env.__net.data, nil)
				end
			end,
			SendToServer = function()
				world:Deliver("CLIENT", env.__net.id, env.__net.data, world.clientActor)
			end,
			Broadcast = function()
				world:Deliver("SERVER", env.__net.id, env.__net.data, nil)
			end,
			Receive = function(id, callback)
				world.netMessages[name] = world.netMessages[name] or {}
				world.netMessages[name][id] = world.netMessages[name][id] or {}
				table.insert(world.netMessages[name][id], callback)
			end,
		}

		env.file = {
			Exists = function(path) return world.files[path] ~= nil end,
			Read = function(path) return world.files[path] end,
			Write = function(path, contents) world.files[path] = contents end,
			Append = function(path, contents) world.files[path] = (world.files[path] or "") .. contents end,
			Delete = function(path) world.files[path] = nil end,
			CreateDir = function() end,
			Find = function() return {} end,
		}

		env.sql = {
			Query = function(query)
				world.sqlLog = world.sqlLog or {}
				world.sqlLog[#world.sqlLog + 1] = query
				return {}
			end,
			SQLStr = function(value) return "'" .. tostring(value):gsub("'", "''") .. "'" end,
			Begin = function() end,
			Commit = function() end,
			LastError = function() return "" end,
		}

		env.concommand = {
			Add = function(cmdName, callback)
				world.concommands[cmdName] = { realm = name, callback = callback }
			end,
			Remove = function(cmdName) world.concommands[cmdName] = nil end,
		}
		env.concommands = world.concommands

		env.CreateConVar = function(cvarName, default, flags, help)
			local convar = {
				__value = default,
				GetName = function() return cvarName end,
				GetString = function() return tostring(convar.__value) end,
				GetInt = function() return math.floor(tonumber(convar.__value) or 0) end,
				GetFloat = function() return tonumber(convar.__value) or 0 end,
				GetBool = function() return convar.__value == true or convar.__value == "1" end,
				SetString = function(_, value) convar.__value = value end,
				SetInt = function(_, value) convar.__value = value end,
				SetFloat = function(_, value) convar.__value = value end,
				SetBool = function(_, value) convar.__value = value end,
			}
			world.convars[cvarName] = convar
			return convar
		end
		env.GetConVar = function(cvarName) return world.convars[cvarName] end
		env.GetConVarNumber = function(cvarName)
			local convar = world.convars[cvarName]
			return convar and tonumber(convar:GetString()) or 0
		end
		env.FCVAR_ARCHIVE = 8192
		env.FCVAR_NOTIFY = 256

		env.RunConsoleCommand = function(cmdName, ...)
			local command = world.concommands[cmdName]
			if command then command.callback(nil, cmdName, { ... }) end
		end

		env.game = {
			GetMap = function() return "scp_site" end,
			SinglePlayer = function() return false end,
			GetGlobalString = function(key) return world.globals and world.globals[key] or "" end,
			SetGlobalString = function(key, value) world.globals = world.globals or {}; world.globals[key] = value end,
			GetWorld = function() return { __valid = true } end,
			GetTimeScale = function() return 1 end,
		}
		env.engine = { TickInterval = function() return 1 / 66 end }

		env.chat = {
			AddText = function(...) world.chat = world.chat or {}; world.chat[#world.chat + 1] = { ... } end,
			GetChatBoxPos = function() return 0, 0 end,
		}
		env.surface = { CreateFont = function() end, SetFont = function() end, DrawText = function() end,
			GetTextSize = function(text) return #tostring(text) * 8, 16 end }
		env.draw = { SimpleText = function() end, DrawRect = function() end, RoundedBox = function() end,
			DrawLine = function() end, NoTexture = function() end }
		env.vgui = { Create = function() return { Remove = function() end } end }
		env.Material = function() return {} end

		env.timer = env.timer

		env.CurTime = function() return world.clock or 0 end
		env.RealTime = env.CurTime
		env.SysTime = function() return world.clock or 0 end

		env.AddCSLuaFile = function(path)
			if not env.SERVER then error("AddCSLuaFile is server-only") end
			world.addedCSLua[#world.addedCSLua + 1] = path
		end

		-- include() mirrors garrysmod/lua: paths are relative to that root.
		env.include = function(path)
			local filePath = world.root .. path
			local chunk, err = loadfile(filePath)
			if not chunk then error("include failed: " .. tostring(err), 0) end
			setfenv(chunk, env)
			return chunk()
		end

		env.require = function() return nil end

		return env
	end

	world.realms.SERVER = makeRealm("SERVER")
	world.realms.CLIENT = makeRealm("CLIENT")

	--- Loads a file (relative to the addon's lua root) into one realm.
	function world:Load(prefix, path)
		local realm = self.realms[prefix]
		local chunk, err = loadfile(self.root .. path)
		if not chunk then error("load failed for " .. path .. ": " .. tostring(err), 0) end
		setfenv(chunk, realm)
		local ok, result = pcall(chunk)
		if not ok then error("runtime error in " .. path .. ": " .. tostring(result), 0) end
		return result
	end

	function world:Errors(prefix)
		if prefix then return self.realms[prefix].__errors end
		local out = {}
		for _, realm in pairs(self.realms) do
			for _, entry in ipairs(realm.__errors) do out[#out + 1] = entry end
		end
		return out
	end

	function world:Reset()
		self.players = {}
		self.files = {}
		self.logs = {}
		self.concommands = {}
		self.netMessages = {}
		self.teams = {}
		self.chat = {}
	end

	return world
end

return Stub

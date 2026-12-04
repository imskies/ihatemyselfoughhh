--[[ Keypad persistence: a cleared PIN stays cleared, a record from another map
     cannot restore itself, and removing a keypad tombstones its record. ]]

local here = (arg and arg[0]) or "tests/specs/keypad_persistence_spec.lua"
local root = here:match("^(.-)tests/specs/") or ""
if root == "" then root = "./" end

_G.SCPF = {
	Log = {
		Child = function()
			return { Info = function() end, Warn = function() end, Error = function() end, Debug = function() end }
		end,
	},
	Config = { GetOr = function(_, fallback) return fallback end },
	Permissions = { Register = function() end },
	Audit = { Write = function() end },
	Net = { Register = function() end, Messages = {}, Send = function() end },
}
SERVER = true
CLIENT = false

local files, saved, pendingJson = {}, nil, nil
local function copy(value)
	if type(value) ~= "table" then return value end
	local out = {}
	for k, v in pairs(value) do out[k] = copy(v) end
	return out
end

file = {
	Exists = function(path) return files[path] ~= nil end,
	Read = function(path) return files[path] end,
	Write = function(path, text)
		files[path] = text
		saved = pendingJson and copy(pendingJson) or nil
		return true
	end,
	CreateDir = function() end,
}

util = {
	TableToJSON = function(value) pendingJson = copy(value) return "json" end,
	JSONToTable = function(text)
		if text == "CORRUPT" then return nil end
		return saved and copy(saved) or nil
	end,
}

local currentMap = "gm_test"
game = { GetMap = function() return currentMap end }
timer = { Create = function() end, Simple = function(_, fn) fn() end }
local hooks = {}
hook = {
	Add = function(event, identifier, fn)
		hooks[event] = fn
		hooks[identifier] = fn
	end,
}
function IsValid(value) return value ~= nil end
function Vector(x, y, z) return { x = x, y = y, z = z } end
function Angle(_, y, _) return { y = y } end
math.Clamp = function(value, low, high)
	if value < low then return low end
	if value > high then return high end
	return value
end

local keypads = {}
local nextKeypadIndex = 0
local function keypad(x, y, z)
	nextKeypadIndex = nextKeypadIndex + 1
	local ent = { x = x, y = y, z = z, nw = {}, index = nextKeypadIndex }
	function ent:GetClass() return "scpf_keypad" end
	function ent:EntIndex() return self.index end
	function ent:GetPos() return { x = self.x, y = self.y, z = self.z } end
	function ent:GetAngles() return { y = 0 } end
	function ent:SetPos(position) self.x, self.y, self.z = position.x, position.y, position.z end
	function ent:SetAngles() end
	function ent:Spawn() end
	function ent:SetNWInt(key, value) self.nw[key] = value end
	function ent:SetNWString(key, value) self.nw[key] = value end
	return ent
end

ents = {
	FindByClass = function() return keypads end,
	Create = function()
		local ent = keypad(0, 0, 0)
		keypads[#keypads + 1] = ent
		return ent
	end,
}

dofile(root .. "scp_foundation/lua/scpf/keycards/sh_keycards.lua")
dofile(root .. "scp_foundation/lua/scpf/keycards/sv_keycards.lua")

local K = SCPF.Keycards
local passed, failed = 0, 0
local function check(name, cond)
	if cond then passed = passed + 1 else
		failed = failed + 1
		io.write("FAIL " .. name .. "\n")
	end
end

local pad = keypad(100, 200, 300)
keypads = { pad }
K.Required[pad] = 3
K.Groups[pad] = "checkpoint_lcz"
K.Codes[pad] = "1234"
check("save current map keypad", K.SaveKeypads(true))
check("record file exists", file.Exists("scpf/keypads.json"))

-- A restart applies the current-map record.
K.Required, K.Groups, K.Codes = {}, {}, {}
check("load applies record", K.LoadKeypads() == 1)
check("level restored", K.Required[pad] == 3)
check("pin restored", K.Codes[pad] == "1234")

-- Switching maps must not apply the old map's PIN to a matching position.
currentMap = "gm_other"
local otherPad = keypad(100, 200, 300)
keypads = { otherPad }
K.Required, K.Groups, K.Codes = {}, {}, {}
check("old-map record is not applied", K.LoadKeypads() == 0)
check("old-map pin stays absent", K.Codes[otherPad] == nil)

-- Clearing the keypad removes its old record. Saving with force is the explicit
-- clear path; LoadKeypads must not restore the PIN.
currentMap = "gm_test"
keypads = { pad }
K.Required[pad] = 0
K.Groups[pad] = nil
K.Codes[pad] = nil
check("clear saves an empty record set", K.SaveKeypads(true))
K.Required, K.Groups, K.Codes = {}, {}, {}
check("cleared keypad is not reloaded", K.LoadKeypads() == 0)

-- Removing a keypad tombstones the record, so it is not recreated on restart.
K.Required[pad] = 4
K.Codes[pad] = "9999"
K.SaveKeypads(true)
check("forget removes one record", K.ForgetKeypad(pad))
K.Required, K.Groups, K.Codes = {}, {}, {}
check("removed keypad does not return", K.LoadKeypads() == 0)

-- A read/parse failure must not be mistaken for "no records": refusing the
-- save preserves every other map's file instead of rebuilding it empty.
K.Required[pad] = 2
K.Codes[pad] = "2222"
check("seed a record for read-failure test", K.SaveKeypads(true))
local realRead = file.Read
file.Read = function() return nil end
check("read failure refuses save", not K.SaveKeypads(true))
file.Read = realRead
check("read failure keeps the file", file.Exists("scpf/keypads.json"))

-- An unforced empty save (map shutdown after entities vanished) must not erase
-- the record; the same map can restore it next boot.
keypads = {}
check("unforced empty save refuses", not K.SaveKeypads())
keypads = { pad }
K.Required, K.Groups, K.Codes = {}, {}, {}
check("shutdown preserved the record", K.LoadKeypads() == 1)
check("shutdown preserved the pin", K.Codes[pad] == "2222")

-- The actual EntityRemoved hook, not just ForgetKeypad, must tombstone a pad.
K.Required[pad] = 4
K.Codes[pad] = "3333"
K.SaveKeypads(true)
hooks["SCPF.Keycards.ForgetRemoved"](pad)
K.Required, K.Groups, K.Codes = {}, {}, {}
check("EntityRemoved removes the record", K.LoadKeypads() == 0)

-- A map cleanup removes every entity without ShutDown; skip tombstones so the
-- map's configured pads survive into the next load.
K.Required[pad] = 4
K.Codes[pad] = "4444"
K.SaveKeypads(true)
hooks["PreCleanupMap"]()
keypads = {}
hooks["SCPF.Keycards.ForgetRemoved"](pad)
hooks["PostCleanupMap"]()
keypads = { pad }
K.Required, K.Groups, K.Codes = {}, {}, {}
check("cleanup keeps map records", K.LoadKeypads() == 1)
check("cleanup keeps the pin", K.Codes[pad] == "4444")

-- A failed tombstone write is retained and retried; deleting the last pad must
-- eventually write [] rather than resurrect the old PIN.
K.Required[pad] = 4
K.Codes[pad] = "5555"
K.SaveKeypads(true)
local realWrite = file.Write
file.Write = function() return false end
check("failed tombstone reports failure", not K.ForgetKeypad(pad))
check("failed tombstone is pending", next(K.PendingTombstones) ~= nil)
file.Write = realWrite
keypads = {}
check("retry writes the tombstone", K.SaveKeypads())
K.Required, K.Groups, K.Codes = {}, {}, {}
check("retried removal stays removed", K.LoadKeypads() == 0)

-- A moved keypad keeps its new position record but must drop the old one.
K.Required[pad] = 3
K.Codes[pad] = "7777"
K.SaveKeypads(true)
pad.x = 500
keypads = { pad }
check("moved keypad saves", K.SaveKeypads(true))
check("moved keypad leaves one record", #saved == 1)
check("moved record is at the new position", saved[1] and saved[1].pos == "500,200,300")
keypads = { pad }
K.Required, K.Groups, K.Codes = {}, {}, {}
check("moved keypad restores at new position", K.LoadKeypads() == 1)
check("moved keypad keeps its pin", K.Codes[pad] == "7777")

-- Moving and then deleting before any save must remove the old-position record
-- too, or a restart recreates the pad at the old spot with the old PIN.
pad.x = 100
keypads = { pad }
K.Required[pad] = 3
K.Codes[pad] = "1212"
K.SaveKeypads(true)
pad.x = 500
keypads = { pad }
hooks["SCPF.Keycards.ForgetRemoved"](pad)
keypads = {}
K.Required, K.Groups, K.Codes = {}, {}, {}
check("moved-then-deleted pad has no old record", K.LoadKeypads() == 0)

-- Malformed JSON is a read failure, not an empty file.
keypads = { pad }
K.Required[pad] = 3
K.Codes[pad] = "8888"
K.SaveKeypads(true)
files["scpf/keypads.json"] = "CORRUPT"
check("corrupt JSON refuses save", not K.SaveKeypads(true))
check("corrupt JSON is left in place", files["scpf/keypads.json"] == "CORRUPT")

-- A removal that cannot read the file is retried once the file is readable.
local realRead2 = file.Read
file.Read = function() return nil end
check("unreadable removal reports failure", not K.ForgetKeypad(pad))
check("unreadable removal is pending", next(K.PendingTombstones) ~= nil)
file.Read = realRead2
files["scpf/keypads.json"] = "[]"
saved = {}
keypads = {}
check("pending removal can be flushed", K.SaveKeypads())
K.Required, K.Groups, K.Codes = {}, {}, {}
check("unreadable removal stays removed", K.LoadKeypads() == 0)

-- Shutdown is the path that used to keep the old-position record: the saved
-- entity id follows the keypad to its new position, so the old key is removed
-- even though ShuttingDown is true.
pad.x = 100
keypads = { pad }
K.Required[pad] = 3
K.Codes[pad] = "9090"
K.SaveKeypads(true)
pad.x = 500
K.ShuttingDown = true
check("shutdown saves after a move", K.SaveKeypads())
K.ShuttingDown = false
check("shutdown move leaves one record", #saved == 1)
check("shutdown move record is at the new position", saved[1] and saved[1].pos == "500,200,300")
keypads = { pad }
K.Required, K.Groups, K.Codes = {}, {}, {}
check("shutdown-moved pad restores at new position", K.LoadKeypads() == 1)
check("shutdown-moved pad keeps its pin", K.Codes[pad] == "9090")

-- An existing but unconfigured keypad is an authoritative empty scan, even
-- without force: a shutdown save must not leave the cleared record behind.
pad.x = 100
K.Required[pad] = 4
K.Codes[pad] = "6060"
K.SaveKeypads(true)
K.Required[pad] = 0
K.Groups[pad] = nil
K.Codes[pad] = nil
check("unconfigured live pad saves empty", K.SaveKeypads())
keypads = {}
K.Required, K.Groups, K.Codes = {}, {}, {}
check("unconfigured live pad does not reload", K.LoadKeypads() == 0)

-- The real ShutDown hook, after the moved entity is already removed, still
-- drops the tracked old position. This is the entity-gone ordering.
pad.x = 100
keypads = { pad }
K.Required[pad] = 3
K.Codes[pad] = "9191"
K.SaveKeypads(true)
pad.x = 500
K.ShuttingDown = true
hooks["SCPF.Keycards.ForgetRemoved"](pad)
keypads = {}
hooks["ShutDown"]()
K.ShuttingDown = false
K.Required, K.Groups, K.Codes = {}, {}, {}
check("ShutDown after entity removal drops old record", K.LoadKeypads() == 0)

-- A record from an older build has no id/gen; LoadKeypads still tracks its
-- position, so the same move-after-removal path cannot resurrect its PIN.
saved = { {
	pos = "100,200,300", map = "gm_test", x = 100, y = 200, z = 300,
	angle = 0, level = 3, group = "", code = "3030",
} }
files["scpf/keypads.json"] = "json"
pad.x = 100
keypads = { pad }
K.Required, K.Groups, K.Codes = {}, {}, {}
check("legacy record loads", K.LoadKeypads() == 1)
pad.x = 500
K.ShuttingDown = true
hooks["SCPF.Keycards.ForgetRemoved"](pad)
keypads = {}
hooks["ShutDown"]()
K.ShuttingDown = false
K.Required, K.Groups, K.Codes = {}, {}, {}
check("legacy record cannot resurrect after move", K.LoadKeypads() == 0)

-- Legacy/new-session records with the entity still present during shutdown:
-- trackedBefore must remove the old position even without id/gen matching.
saved = { {
	pos = "100,200,300", map = "gm_test", x = 100, y = 200, z = 300,
	angle = 0, level = 3, group = "", code = "2020",
} }
files["scpf/keypads.json"] = "json"
pad.x = 100
keypads = { pad }
K.Required, K.Groups, K.Codes = {}, {}, {}
check("legacy live record loads", K.LoadKeypads() == 1)
pad.x = 500
K.ShuttingDown = true
check("legacy live shutdown save", K.SaveKeypads())
K.ShuttingDown = false
check("legacy live shutdown leaves one record", #saved == 1)
check("legacy live record is at new position", saved[1] and saved[1].pos == "500,200,300")

saved = { {
	pos = "100,200,300", map = "gm_test", id = pad.index, gen = "old-session:0",
	x = 100, y = 200, z = 300, angle = 0, level = 3, group = "", code = "4040",
} }
files["scpf/keypads.json"] = "json"
pad.x = 100
keypads = { pad }
K.Required, K.Groups, K.Codes = {}, {}, {}
check("old-generation record loads", K.LoadKeypads() == 1)
pad.x = 500
K.ShuttingDown = true
check("old-generation shutdown save", K.SaveKeypads())
K.ShuttingDown = false
check("old-generation shutdown leaves one record", #saved == 1)
check("old-generation record is at new position", saved[1] and saved[1].pos == "500,200,300")

-- A failed write during a moved save must leave the old-position removal as a
-- pending tombstone so it is retried, not merely lost with the in-memory scan.
pad.x = 100
keypads = { pad }
K.Required[pad] = 3
K.Codes[pad] = "8181"
K.SaveKeypads(true)
pad.x = 500
local realWrite2 = file.Write
file.Write = function() return false end
K.ShuttingDown = true
check("moved save reports write failure", not K.SaveKeypads())
K.ShuttingDown = false
check("moved old position is pending", next(K.PendingTombstones) ~= nil)
file.Write = realWrite2
keypads = {}
check("moved pending tombstone flushes", K.SaveKeypads())
K.Required, K.Groups, K.Codes = {}, {}, {}
check("failed moved save leaves no old record", K.LoadKeypads() == 0)

-- A read failure during delete must queue both the current and tracked old
-- position, otherwise a readable file can resurrect the moved PIN later.
pad.x = 100
keypads = { pad }
K.Required[pad] = 3
K.Codes[pad] = "7171"
K.SaveKeypads(true)
pad.x = 500
local realRead3 = file.Read
file.Read = function() return nil end
check("unreadable moved delete reports failure", not K.ForgetKeypad(pad))
check("unreadable moved delete is pending", next(K.PendingTombstones) ~= nil)
file.Read = realRead3
keypads = {}
check("moved delete flushes", K.SaveKeypads())
K.Required, K.Groups, K.Codes = {}, {}, {}
check("unreadable moved delete leaves no old record", K.LoadKeypads() == 0)

print(("%d passed, %d failed"):format(passed, failed))
os.exit(failed == 0 and 0 or 1)

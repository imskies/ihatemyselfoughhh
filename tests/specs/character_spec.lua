--[[ Characters: name policy, data shape, validate/serialise round trip. ]]

local Character = SCPF.Character

--------------------------------------------------------------------------
-- Names
--------------------------------------------------------------------------

local ok, clean = Character.ValidateName("Dr. A. Reyes")
checkTruthy("name: roleplay name accepted", ok)
checkEqual("name: sanitised", clean, "Dr. A. Reyes")

checkTruthy("name: apostrophe and hyphen accepted", Character.ValidateName("O'Neil-Smith"))
checkTruthy("name: too short rejected", not Character.ValidateName("A"))
checkTruthy("name: too long rejected", not Character.ValidateName(string.rep("a", 40)))
checkTruthy("name: markup rejected", not Character.ValidateName("<script>alert(1)</script>"))
checkTruthy("name: digits-only rejected", not Character.ValidateName("12345"))
checkTruthy("name: empty rejected", not Character.ValidateName(""))
checkTruthy("name: non-string rejected", not Character.ValidateName(42))

local okPadded, padded = Character.ValidateName("  A.   Reyes  ")
checkTruthy("name: surrounding whitespace trimmed", okPadded)
checkEqual("name: internal whitespace collapsed", padded, "A. Reyes")

local okControls, controlClean = Character.ValidateName("A.\1 Reyes")
checkTruthy("name: control characters stripped", okControls)
checkEqual("name: control characters gone", controlClean, "A. Reyes")

--------------------------------------------------------------------------
-- Data shape
--------------------------------------------------------------------------

local fresh = Character.NewData("researcher")
checkEqual("data: job recorded", fresh.job, "researcher")
checkEqual("data: xp starts at zero", fresh.xp, 0)
checkEqual("data: currency starts at zero", fresh.currency, 0)
checkEqual("data: version recorded", fresh.v, Character.DataVersion)

checkTruthy("data: unknown job rejected", not Character.ValidateData({ job = "wizard" }))
checkTruthy("data: non-table rejected", not Character.ValidateData("nope"))
checkTruthy("data: negative xp rejected", not Character.ValidateData({ job = "dclass", xp = -1 }))
checkTruthy("data: non-boolean flag dropped",
	(next(select(2, Character.ValidateData({ job = "dclass", flags = { cheat = "yes" } })).flags) == nil))

local okData, cleanData = Character.ValidateData({
	job = "dclass",
	xp = 12,
	currency = 5,
	flags = { tutorial_done = true, junk = "string" },
	inventory = { "keycard_l1", "../bad", 42 },
	unknown_field = "should be dropped",
})
checkTruthy("data: valid blob accepted", okData)
checkEqual("data: xp preserved", cleanData and cleanData.xp, 12)
checkEqual("data: one valid flag kept", cleanData and SCPF.Util.Count(cleanData.flags), 1)
checkEqual("data: one valid inventory entry kept", cleanData and #cleanData.inventory, 1)
checkFalsy("data: unknown top-level field dropped", cleanData and cleanData.unknown_field ~= nil)

--------------------------------------------------------------------------
-- Serialisation
--------------------------------------------------------------------------

local json, err = Character.Serialize(cleanData)
checkTruthy("serialise: succeeds", type(json) == "string", err)
checkEqual("serialise: encoded payload", json, "stashed")

local decoded, decodeErr = Character.Deserialize(json)
checkTruthy("deserialise: succeeds", decoded ~= nil, decodeErr)
checkEqual("deserialise: job round-trips", decoded and decoded.job, "dclass")
checkEqual("deserialise: xp round-trips", decoded and decoded.xp, 12)

checkFalsy("serialise: bad job refuses", Character.Serialize({ job = "wizard" }) ~= nil)
checkFalsy("deserialise: empty refuses", Character.Deserialize("") ~= nil)
checkFalsy("deserialise: non-string refuses", Character.Deserialize(123) ~= nil)

--------------------------------------------------------------------------
-- Display
--------------------------------------------------------------------------

checkEqual("display: name shown", Character.GetDisplayName("A. Reyes"), "A. Reyes")
checkEqual("display: empty falls back", Character.GetDisplayName(""), "Unknown")
checkEqual("display: nil falls back", Character.GetDisplayName(nil), "Unknown")

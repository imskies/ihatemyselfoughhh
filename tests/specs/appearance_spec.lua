--[[ Appearance: allowlisted models, skin bounds, description hygiene, and the
     pre-1.1 data shape still loading. ]]

local Character = SCPF.Character

local default = Character.ValidateAppearance(nil)
checkTruthy("appearance: absent table becomes a default", default ~= nil)
checkEqual("appearance: default model is the role model", default and default.model, "")
checkEqual("appearance: default skin", default and default.skin, 0)
checkEqual("appearance: default description", default and default.description, "")

local accepted = Character.ValidateAppearance({
	model = "models/player/barney.mdl",
	skin = 3,
	description = "  A tired  researcher.  ",
})
checkTruthy("appearance: allowlisted model accepted", accepted ~= nil)
checkEqual("appearance: model preserved", accepted and accepted.model, "models/player/barney.mdl")
checkEqual("appearance: skin preserved", accepted and accepted.skin, 3)
checkEqual("appearance: description whitespace collapsed", accepted and accepted.description,
	"A tired researcher.")

checkFalsy("appearance: unknown model refused",
	Character.ValidateAppearance({ model = "models/player/wizard.mdl" }) ~= nil)
checkFalsy("appearance: model path outside the list refused",
	Character.ValidateAppearance({ model = "models/props/cs_office/chair.mdl" }) ~= nil)
checkFalsy("appearance: negative skin refused",
	Character.ValidateAppearance({ skin = -1 }) ~= nil)
checkFalsy("appearance: fractional skin refused",
	Character.ValidateAppearance({ skin = 1.5 }) ~= nil)
checkFalsy("appearance: oversized description refused",
	Character.ValidateAppearance({ description = string.rep("a", Character.MaxDescription + 1) }) ~= nil)
checkFalsy("appearance: markup refused",
	Character.ValidateAppearance({ description = "<script>" }) ~= nil)

local shaped = Character.ValidateAppearance({
	model = "models/player/barney.mdl",
	bodygroups = { ["0"] = 1, ["3"] = 2 },
	height = 1.05,
})
checkTruthy("appearance: bodygroups and height accepted", shaped ~= nil)
checkEqual("appearance: bodygroup stored by string key", shaped and shaped.bodygroups["3"], 2)
checkEqual("appearance: height rounded", shaped and shaped.height, 1.05)

checkFalsy("appearance: bodygroup index out of range refused",
	Character.ValidateAppearance({ bodygroups = { ["16"] = 1 } }) ~= nil)
checkFalsy("appearance: bodygroup value out of range refused",
	Character.ValidateAppearance({ bodygroups = { ["0"] = 32 } }) ~= nil)
checkFalsy("appearance: height outside the cap refused",
	Character.ValidateAppearance({ height = 1.2 }) ~= nil)
checkEqual("appearance: bodygroup parse", Character.ParseBodygroups("0:1, 3:2, bad")["3"], 2)
checkEqual("appearance: bodygroup format sorts", Character.FormatBodygroups({ ["3"] = 2, ["0"] = 1 }), "0:1,3:2")

local fresh = Character.NewData("researcher", accepted)
checkTruthy("appearance: new data carries an appearance", fresh.appearance ~= nil)
checkEqual("appearance: new data preserves the model", fresh.appearance.model, "models/player/barney.mdl")

local oldOk, old = Character.ValidateData({ job = "researcher", xp = 0 })
checkTruthy("appearance: pre-1.1 data validates", oldOk)
checkEqual("appearance: missing appearance gets a default", old and old.appearance.model, "")

local ok, clean = Character.ValidateData({
	job = "researcher",
	appearance = { model = "models/player/alyx.mdl", skin = 2, description = "Lab coat." },
})
checkTruthy("appearance: data with appearance validates", ok)
checkEqual("appearance: data preserves the model", clean and clean.appearance.model,
	"models/player/alyx.mdl")
checkEqual("appearance: data preserves the skin", clean and clean.appearance.skin, 2)

checkEqual("appearance: role model fallback", Character.ResolveModel(
	{ model = "" }, { model = "models/player/police.mdl" }), "models/player/police.mdl")
checkEqual("appearance: custom model wins", Character.ResolveModel(
	{ model = "models/player/alyx.mdl" }, { model = "models/player/police.mdl" }),
	"models/player/alyx.mdl")

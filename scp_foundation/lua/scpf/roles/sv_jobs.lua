--[[----------------------------------------------------------------------------
    SCPF | roles.jobs -- the in-game job creator
    ----------------------------------------------------------------------------
    Custom jobs are ordinary role definitions registered at runtime. That is
    deliberate: a created job uses the same validation, the same join checks,
    the same team and the same loadout path as a built-in one, so there is no
    second, weaker way to become a role.

    Rules:
      * only `scpf.staff.jobs` may create, edit or delete,
      * the id is generated once and never changes; editing is keyed by it,
      * `*`, staff and permission-administration grants are refused so a job
        cannot quietly become a second superadmin,
      * a deleted job releases its players to the default job first,
      * at most 16 custom jobs; the client mirror is chunked because a full list
        can exceed one net message.

    Storage is `data/scpf/jobs.json`; when `file` is unavailable the module
    keeps the same list in memory and reports `memoryOnly` (offline tests).
-----------------------------------------------------------------------------]]

if not SERVER then return end
if SCPF and SCPF.Jobs then return end

_G.SCPF = _G.SCPF or {}

local Jobs = {}
SCPF.Jobs = Jobs

local Roles = SCPF.Roles
local log = SCPF.Log.Child("jobs")

if SCPF.Permissions and SCPF.Permissions.Register then
	pcall(SCPF.Permissions.Register, "scpf.staff.jobs", {
		description = "Create, edit and delete custom jobs.",
	})
end

Jobs.MaxJobs = 16
Jobs.File = "scpf/jobs.json"
Jobs.Definitions = {}        -- id -> raw definition (client editor needs it)
Jobs.MemoryOnly = true
Jobs.Booted = false

local function canPersist()
	return type(file) == "table" and type(file.Write) == "function"
end

local function encode(value)
	if type(util) ~= "table" or type(util.TableToJSON) ~= "function" then return nil end
	local ok, json = pcall(util.TableToJSON, value, false)
	if ok and type(json) == "string" then return json end
	return nil
end

local function decode(text)
	if type(text) ~= "string" or text == "" then return nil end
	if type(util) ~= "table" or type(util.JSONToTable) ~= "function" then return nil end
	local ok, value = pcall(util.JSONToTable, text)
	if ok and type(value) == "table" then return value end
	return nil
end

local function persist()
	if not canPersist() then return false end
	local list = {}
	for _, def in pairs(Jobs.Definitions) do list[#list + 1] = def end
	table.sort(list, function(a, b) return tostring(a.id) < tostring(b.id) end)

	local json = encode(list)
	if not json then return false end
	if type(file.CreateDir) == "function" then pcall(file.CreateDir, "scpf") end
	local ok = pcall(file.Write, Jobs.File, json)
	Jobs.MemoryOnly = not ok
	return ok == true
end

local function trim(text)
	return (tostring(text or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function hasPermission(ply, permission)
	if not IsValid(ply) then return true end -- console / server caller
	if not (SCPF.Permissions and SCPF.Permissions.Has) then return false end
	local ok, allowed = pcall(SCPF.Permissions.Has, ply, permission)
	return ok and allowed == true
end

local function notice(ply, text)
	if not IsValid(ply) then return end
	if SCPF.Net and SCPF.Net.Send and SCPF.Net.Messages
		and SCPF.Net.Messages["scpf.chat.notice"] then
		SCPF.Net.Send("scpf.chat.notice", ply, { text = tostring(text) })
	else
		ply:PrintMessage(HUD_PRINTCENTER or 4, tostring(text))
	end
end

local function audit(actor, action, detail)
	if not (SCPF.Audit and SCPF.Audit.Write) then return end
	pcall(SCPF.Audit.Write, actor, action, "", tostring(detail or ""))
end

--------------------------------------------------------------------------
-- Pure helpers (specs exercise these without an engine)
--------------------------------------------------------------------------

--- Splits a comma/space separated list field into a clean array.
--- @param text any
--- @return table
function Jobs.SplitList(text)
	local out = {}
	if type(text) == "table" then
		for i = 1, #text do
			local value = trim(text[i])
			if value ~= "" then out[#out + 1] = value end
		end
		return out
	end
	for piece in tostring(text or ""):gmatch("[^,;%s]+") do
		local value = trim(piece)
		if value ~= "" then out[#out + 1] = value end
	end
	return out
end

--- @param text string
--- @return string
function Jobs.Slug(text)
	local slug = tostring(text or ""):lower():gsub("[^a-z0-9]+", "_")
	slug = slug:gsub("^_+", ""):gsub("_+$", "")
	if slug == "" then slug = "job" end
	if #slug > 32 then slug = slug:sub(1, 32):gsub("_+$", "") end
	return slug
end

--- @param id string
--- @return boolean
function Jobs.IsCustomId(id)
	return type(id) == "string" and id:match("^custom_[a-z0-9_]+$") ~= nil
end

--- Builds the definition the registry will see. Returns nil plus a reason for
--- anything the job editor is not allowed to set.
--- @param raw table
--- @param id string|nil existing id when editing
--- @return table|nil def, string|nil err
function Jobs.BuildDefinition(raw, id)
	if type(raw) ~= "table" then return nil, "job data must be a table" end

	local name = trim(raw.name)
	if name == "" or #name > 48 then
		return nil, "job name must be 1..48 characters"
	end

	local model = trim(raw.model)
	if model == "" then model = "models/player/police.mdl" end
	if SCPF.Character and SCPF.Character.ModelSet and not SCPF.Character.ModelSet[model] then
		return nil, "that model is not in the allowed player model list"
	end

	local permissions = Jobs.SplitList(raw.permissions)
	for i = 1, #permissions do
		local permission = permissions[i]
		if permission == "*" or permission == "scpf.access.all"
			or permission:match("^scpf%.staff%.") or permission:match("^scpf%.permissions%.") then
			return nil, "permission " .. permission .. " cannot be granted to a custom job"
		end
	end

	local loadout = Jobs.SplitList(raw.loadout)
	-- Reject a class the server cannot give. Without this a typo becomes a job
	-- that silently loads with a missing weapon every time it is taken.
	if type(weapons) == "table" and type(weapons.Get) == "function" then
		for i = 1, #loadout do
			if not weapons.Get(loadout[i]) then
				return nil, "loadout weapon is not installed: " .. loadout[i]
			end
		end
	end
	local access = Jobs.SplitList(raw.access)

	local def = {
		id = id,
		name = name,
		department = trim(raw.department),
		rank = tonumber(raw.rank) or 1,
		colour = {
			tonumber(raw.colourR) or 200,
			tonumber(raw.colourG) or 200,
			tonumber(raw.colourB) or 200,
		},
		model = model,
		health = tonumber(raw.health) or 100,
		armor = tonumber(raw.armor) or 0,
		walkSpeed = tonumber(raw.walkSpeed) or 240,
		runSpeed = tonumber(raw.runSpeed) or 400,
		limit = tonumber(raw.limit) or 0,
		salary = tonumber(raw.salary) or 0,
		description = trim(raw.description):sub(1, 200),
		loadout = loadout,
		permissions = permissions,
		access = access,
		whitelisted = raw.whitelisted == true,
		disabled = raw.disabled == true,
	}

	local ok, err = Roles.ValidateDefinition(def)
	if not ok then return nil, err end
	return def, nil
end

--------------------------------------------------------------------------
-- Client mirror
--------------------------------------------------------------------------

--- Sends the raw custom definitions to one player or every player. The client
--- registers them through the same `Roles.Register` it uses for built-ins.
--- Jobs are chunked because one maxed-out definition can approach the payload
--- ceiling; the client accumulates chunks until `more` is false.
--- @param target Player|nil
function Jobs.Send(target)
	if not SCPF.Net then return end
	local list = {}
	for _, def in pairs(Jobs.Definitions) do list[#list + 1] = def end
	table.sort(list, function(a, b) return tostring(a.id) < tostring(b.id) end)

	local chunks, current, size = {}, {}, 0
	local function flush()
		if #current == 0 then return end
		chunks[#chunks + 1] = "[" .. table.concat(current, ",") .. "]"
		current, size = {}, 0
	end

	for i = 1, #list do
		local encoded = encode(list[i])
		if encoded then
			-- Keep headroom under the 8192-byte network ceiling for the envelope.
			if size + #encoded > 6000 then flush() end
			current[#current + 1] = encoded
			size = size + #encoded + 1
		end
	end
	flush()

	if #chunks == 0 then
		SCPF.Net.Send("scpf.jobs.sync", target,
			{ payload = "[]", first = true, more = false })
		return
	end

	for i = 1, #chunks do
		SCPF.Net.Send("scpf.jobs.sync", target, {
			payload = chunks[i],
			first = i == 1,
			more = i < #chunks,
		})
	end
end

function Jobs.Broadcast()
	Jobs.Send(nil)
end

--------------------------------------------------------------------------
-- CRUD
--------------------------------------------------------------------------

--- @param actor Player|nil
--- @param raw table
--- @return boolean ok, string|nil err, string|nil id
function Jobs.Save(actor, raw)
	if not hasPermission(actor, "scpf.staff.jobs") then
		audit(actor, "job.denied", "save")
		return false, "you do not have permission to edit jobs"
	end
	if type(raw) ~= "table" then return false, "job data must be a table" end

	local editingId = trim(raw.id)
	local existing = editingId ~= "" and Jobs.Definitions[editingId] or nil
	if editingId ~= "" and not existing then
		return false, "that custom job no longer exists"
	end

	local id = existing and editingId or nil
	if not id then
		if SCPF.Util.Count and SCPF.Util.Count(Jobs.Definitions) >= Jobs.MaxJobs then
			return false, ("at most %d custom jobs are allowed"):format(Jobs.MaxJobs)
		end
		local base = "custom_" .. Jobs.Slug(raw.name)
		id = base
		local suffix = 2
		while Roles.Exists(id) do
			id = base .. "_" .. suffix
			suffix = suffix + 1
		end
	end

	local def, err = Jobs.BuildDefinition(raw, id)
	if not def then return false, err end

	if existing then
		-- Unregister then register, and put the old definition back if the new
		-- one cannot be registered, so a failed edit never removes a live job.
		Roles.Unregister(id)
		local ok, registerErr = Roles.Register(def)
		if not ok then
			Roles.Register(existing)
			return false, tostring(registerErr)
		end
	else
		local ok, registerErr = Roles.Register(def)
		if not ok then return false, tostring(registerErr) end
	end

	Jobs.Definitions[id] = def
	Roles.CreateTeams()
	local stored = persist()
	Jobs.Broadcast()

	audit(actor, existing and "job.edit" or "job.create", id .. " (" .. def.name .. ")")
	log.Info("%s custom job %s (%s)", existing and "edited" or "created", id, def.name)
	if not stored then
		log.Warn("custom job %s is live but %s could not be written", id, Jobs.File)
		return true, "saved for this session only; " .. Jobs.File .. " could not be written", id
	end
	return true, nil, id
end

--- @param actor Player|nil
--- @param id string
--- @return boolean ok, string|nil err
function Jobs.Delete(actor, id)
	if not hasPermission(actor, "scpf.staff.jobs") then
		audit(actor, "job.denied", "delete")
		return false, "you do not have permission to edit jobs"
	end
	id = trim(id)
	if not Jobs.Definitions[id] or not Roles.Exists(id) then
		return false, "that custom job no longer exists"
	end

	local defaultJob = SCPF.Config.GetOr("scpf.roles.default_job", "dclass")
	if not defaultJob or defaultJob == id then defaultJob = "dclass" end

	-- Release holders before the role disappears. `force` bypasses limits; the
	-- player is moved, not left on a team whose role no longer validates.
	for _, ply in ipairs(player.GetAll()) do
		if IsValid(ply) and Roles.GetPlayerRole(ply) == id then
			if not Roles.Apply(ply, defaultJob, { force = true, silent = true }) then
				return false, "could not move a player off that job"
			end
			notice(ply, "Your custom job was removed by staff. You are on " .. Roles.GetName(defaultJob) .. ".")
		end
	end

	Roles.Unregister(id)
	Jobs.Definitions[id] = nil
	local teamIndex = Roles.TeamIndex[id]
	if teamIndex then
		Roles.TeamIndex[id] = nil
		Roles.TeamToRole[teamIndex] = nil
	end

	local stored = persist()
	Jobs.Broadcast()
	audit(actor, "job.delete", id)
	log.Info("deleted custom job %s", id)
	if not stored then
		return true, "deleted for this session only; " .. Jobs.File .. " could not be written"
	end
	return true, nil
end

--- Converts a stored definition back into the flat shape the editor/net schema
--- uses, so edit/duplicate/enable all take the same validation path.
--- @param def table
--- @return table
function Jobs.ToRaw(def)
	return {
		name = def.name,
		department = def.department,
		rank = def.rank,
		colourR = def.colour and def.colour[1],
		colourG = def.colour and def.colour[2],
		colourB = def.colour and def.colour[3],
		model = def.model,
		health = def.health,
		armor = def.armor,
		walkSpeed = def.walkSpeed,
		runSpeed = def.runSpeed,
		limit = def.limit,
		salary = def.salary,
		description = def.description,
		loadout = def.loadout,
		permissions = def.permissions,
		access = def.access,
		whitelisted = def.whitelisted,
		disabled = def.disabled,
	}
end

--- Enables or disables a custom job without losing its definition. A disabled
--- job stays in the editor and on the client mirror but cannot be taken.
--- @param actor Player|nil
--- @param id string
--- @param enabled boolean
--- @return boolean ok, string|nil err
function Jobs.SetEnabled(actor, id, enabled)
	if not hasPermission(actor, "scpf.staff.jobs") then
		audit(actor, "job.denied", enabled and "enable" or "disable")
		return false, "you do not have permission to edit jobs"
	end
	local source = Jobs.Definitions[trim(id)]
	if not source then return false, "that custom job no longer exists" end

	local raw = Jobs.ToRaw(source)
	raw.id = trim(id)
	raw.disabled = enabled ~= true
	return Jobs.Save(actor, raw)
end

--- Clones a custom job as a new definition. The source stays live; the copy
--- gets a fresh id and the normal validation path.
--- @param actor Player|nil
--- @param id string
--- @return boolean ok, string|nil err, string|nil newId
function Jobs.Duplicate(actor, id)
	if not hasPermission(actor, "scpf.staff.jobs") then
		audit(actor, "job.denied", "duplicate")
		return false, "you do not have permission to edit jobs"
	end
	local source = Jobs.Definitions[trim(id)]
	if not source then return false, "that custom job no longer exists" end

	local raw = Jobs.ToRaw(source)
	raw.name = tostring(source.name or "Job") .. " Copy"
	raw.disabled = false
	return Jobs.Save(actor, raw)
end

--- @return table array sorted by id
function Jobs.GetAll()
	local out = {}
	for _, def in pairs(Jobs.Definitions) do out[#out + 1] = def end
	table.sort(out, function(a, b) return tostring(a.id) < tostring(b.id) end)
	return out
end

--------------------------------------------------------------------------
-- Load
--------------------------------------------------------------------------

local function load()
	if not canPersist() or not file.Exists(Jobs.File) then return 0 end
	local ok, text = pcall(file.Read, Jobs.File)
	if not ok then return 0 end
	local list = decode(text)
	if type(list) ~= "table" then
		log.Warn("custom job file is not a list; ignoring it")
		return 0
	end

	local loaded = 0
	for i = 1, math.min(#list, Jobs.MaxJobs) do
		local raw = list[i]
		if type(raw) == "table" then
			local id = trim(raw.id)
			if Jobs.IsCustomId(id) and not Roles.Exists(id) then
				local def, err = Jobs.BuildDefinition(raw, id)
				if def then
					local registered, registerErr = Roles.Register(def)
					if registered then
						Jobs.Definitions[id] = def
						loaded = loaded + 1
					else
						log.Warn("custom job %s refused: %s", id, tostring(registerErr))
					end
				else
					log.Warn("custom job %s is invalid: %s", id, tostring(err))
				end
			end
		end
	end
	return loaded
end

Jobs.MemoryOnly = not canPersist()
local loaded = load()
if loaded > 0 then Roles.CreateTeams() end
Jobs.Booted = true
log.Info("job creator ready (%d custom, memoryOnly=%s)", loaded, tostring(Jobs.MemoryOnly))

--------------------------------------------------------------------------
-- Networking
--------------------------------------------------------------------------

if SCPF.Net then
	SCPF.Net.Register("scpf.jobs.sync", {
		direction = "s2c",
		fields = {
			payload = { type = "string", maxLen = 8192 },
			first = { type = "boolean" },
			more = { type = "boolean" },
		},
	})

	local fields = {
		id = { type = "string", maxLen = 48 },
		name = { type = "string", maxLen = 48, required = true },
		department = { type = "string", maxLen = 32, required = true },
		rank = { type = "number", int = true, min = 1, max = 20, required = true },
		colourR = { type = "number", int = true, min = 0, max = 255 },
		colourG = { type = "number", int = true, min = 0, max = 255 },
		colourB = { type = "number", int = true, min = 0, max = 255 },
		model = { type = "string", maxLen = 96 },
		health = { type = "number", int = true, min = 1, max = 10000 },
		armor = { type = "number", int = true, min = 0, max = 10000 },
		walkSpeed = { type = "number", int = true, min = 0, max = 2000 },
		runSpeed = { type = "number", int = true, min = 0, max = 2000 },
		limit = { type = "number", int = true, min = 0, max = 128 },
		salary = { type = "number", int = true, min = 0, max = 1000000 },
		description = { type = "string", maxLen = 200 },
		loadout = { type = "string", maxLen = 512 },
		permissions = { type = "string", maxLen = 512 },
		access = { type = "string", maxLen = 256 },
		whitelisted = { type = "boolean" },
	}

	SCPF.Net.Register("scpf.jobs.request", {
		direction = "c2s",
		fields = {},
		rate = { limit = 4, window = 10 },
		handler = function(ply)
			Jobs.Send(ply)
		end,
	})

	SCPF.Net.Register("scpf.jobs.save", {
		direction = "c2s",
		fields = fields,
		rate = { limit = 5, window = 10 },
		handler = function(ply, payload)
			local ok, err = Jobs.Save(ply, payload)
			if ok then
				notice(ply, err and ("Job saved. " .. tostring(err)) or "Job saved.")
			else
				notice(ply, "Job not saved: " .. tostring(err))
			end
		end,
	})

	SCPF.Net.Register("scpf.jobs.delete", {
		direction = "c2s",
		fields = {
			id = { type = "string", maxLen = 48, required = true },
		},
		rate = { limit = 3, window = 10 },
		handler = function(ply, payload)
			local ok, err = Jobs.Delete(ply, payload.id)
			if ok then
				notice(ply, err and ("Job deleted. " .. tostring(err)) or "Job deleted.")
			else
				notice(ply, "Job not deleted: " .. tostring(err))
			end
		end,
	})

	SCPF.Net.Register("scpf.jobs.enabled", {
		direction = "c2s",
		fields = {
			id = { type = "string", maxLen = 48, required = true },
			enabled = { type = "boolean", required = true },
		},
		rate = { limit = 3, window = 10 },
					handler = function(ply, payload)
				local ok, err = Jobs.SetEnabled(ply, payload.id, payload.enabled == true)
				if ok then
					local action = payload.enabled and "Job enabled." or "Job disabled."
					notice(ply, err and (action .. " " .. tostring(err)) or action)
				else
					notice(ply, "Job state not changed: " .. tostring(err))
				end
			end,
	})

	SCPF.Net.Register("scpf.jobs.duplicate", {
		direction = "c2s",
		fields = {
			id = { type = "string", maxLen = 48, required = true },
		},
		rate = { limit = 3, window = 10 },
		handler = function(ply, payload)
			local ok, err = Jobs.Duplicate(ply, payload.id)
			if ok then
				notice(ply, err and ("Job duplicated. " .. tostring(err)) or "Job duplicated.")
			else
				notice(ply, "Job not duplicated: " .. tostring(err))
			end
		end,
	})
end

-- A late joiner needs the mirror; the menu can also ask on open through a fresh
-- connection, but pushing after initial spawn covers the normal join path.
hook.Add("PlayerInitialSpawn", "SCPF.Jobs.Sync", function(ply)
	timer.Simple(2, function()
		if IsValid(ply) then Jobs.Send(ply) end
	end)
end)

if SCPF.Commands and SCPF.Commands.Register then
	SCPF.Commands.Register("scpf_job_enable", {
		permission = "scpf.staff.jobs",
		minArgs = 2, maxArgs = 2,
		usage = "scpf_job_enable <custom id> <1|0>",
		description = "Enable or disable a custom job.",
		run = function(actor, args, reply)
			local enabled = tostring(args[2]) == "1" or tostring(args[2]):lower() == "true"
			local ok, err = Jobs.SetEnabled(actor, args[1], enabled)
			reply(ok and (enabled and "enabled " or "disabled ") .. args[1] or ("failed: " .. tostring(err)))
			return ok
		end,
	})

	SCPF.Commands.Register("scpf_job_duplicate", {
		permission = "scpf.staff.jobs",
		minArgs = 1, maxArgs = 1,
		usage = "scpf_job_duplicate <custom id>",
		description = "Clone a custom job.",
		run = function(actor, args, reply)
			local ok, err = Jobs.Duplicate(actor, args[1])
			reply(ok and ("duplicated " .. args[1]) or ("failed: " .. tostring(err)))
			return ok
		end,
	})

	SCPF.Commands.Register("scpf_job_delete", {
		permission = "scpf.staff.jobs",
		minArgs = 1, maxArgs = 1,
		usage = "scpf_job_delete <custom id>",
		description = "Delete a custom job.",
		run = function(actor, args, reply)
			local ok, err = Jobs.Delete(actor, args[1])
			reply(ok and ("deleted " .. args[1]) or ("failed: " .. tostring(err)))
			return ok
		end,
	})
end

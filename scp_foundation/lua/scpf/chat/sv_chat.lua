--[[----------------------------------------------------------------------------
    SCPF | chat.server -- authoritative routing
    ----------------------------------------------------------------------------
    The client never says who should hear a message. It sends text; the server:

      1. resolves the channel from the prefix,
      2. checks the speaker may use that channel (permission + dead/alive),
      3. sanitises and length-limits the body,
      4. rate-limits per player per channel,
      5. builds recipient RECORDS and runs the shared pure audience filter,
      6. sends the line only to the survivors.

    `/staff` is never sent to a player without `scpf.staff.chat`, and staff lines
    are written to the audit log so moderation has a record that cannot be
    edited by the client.

    Evidence for the shape: the reference had no department radio, and its HUD
    copied whole chat lines into networked strings replicated to everyone
    (`atlas_hud/.../sv_scprphud.lua:21-33`), which is both a leak and a bandwidth
    problem. Targeted sends fix both.
-----------------------------------------------------------------------------]]

if SCPF and SCPF.Chat and SCPF.Chat.Routing then return end

local Chat = SCPF.Chat
if not Chat then return end

local log = SCPF.Log.Child("chat")

Chat.Routing = {}
local Routing = Chat.Routing

Routing.Buckets = {}      -- [ply] = { [channelId] = { tokens, last } }
Routing.Dirty = {}        -- [ply] = true when a bucket exists (cleanup hint)
Routing.Enabled = true

local MAX_TEXT_LEN = 200
local DEFAULT_COOLDOWN = 1

local function configNumber(key, fallback)
	if not (SCPF.Config and SCPF.Config.Get) then return fallback end
	local value = SCPF.Config.Get(key)
	if type(value) ~= "number" or value ~= value then return fallback end
	return value
end

local function configBool(key, fallback)
	if not (SCPF.Config and SCPF.Config.Get) then return fallback end
	local value = SCPF.Config.Get(key)
	if type(value) ~= "boolean" then return fallback end
	return value
end

local function permissionAllowed(ply, permission)
	if not permission then return true end
	if not (SCPF.Permissions and SCPF.Permissions.Has) then return false end
	local ok, allowed = pcall(SCPF.Permissions.Has, ply, permission)
	return ok and allowed == true
end

--------------------------------------------------------------------------
-- Recipient records
--------------------------------------------------------------------------

--- @param ply Player
--- @return table|nil record
local function recordFor(ply)
	if not IsValid(ply) or not ply:IsPlayer() then return nil end

	local record = {
		ply = ply,
		pos = ply:GetPos(),
		alive = ply:Alive(),
		canStaff = permissionAllowed(ply, "scpf.staff.chat"),
	}

	if SCPF.Roles and SCPF.Roles.GetPlayerRole then
		local roleId = SCPF.Roles.GetPlayerRole(ply)
		local role = roleId and SCPF.Roles.Get and SCPF.Roles.Get(roleId)
		if role then
			record.department = role.department
			record.roleId = role.id
		end
	end

	return record
end

local function allRecords()
	local out = {}
	local players = player.GetAll()
	for i = 1, #players do
		local record = recordFor(players[i])
		if record then out[#out + 1] = record end
	end
	return out
end

--------------------------------------------------------------------------
-- Public API used by PlayerSay
--------------------------------------------------------------------------

--- Core entry point. Returns "" when the line was handled (suppressing the
--- default chat), nil when another addon should deal with it.
--- @param ply Player
--- @param text string
--- @return string|nil
function Routing.HandleSay(ply, text)
	if not IsValid(ply) or not ply:IsPlayer() then return nil end
	if type(text) ~= "string" or text == "" then return nil end

	-- `!` is not a chat channel. Commands are handled before the channel path
	-- (and even when channel routing is disabled), and the line is suppressed
	-- so `!report` never reaches the room as in-character speech. Without a
	-- command module the line falls through unchanged.
	if text:sub(1, 1) == "!" then
		local commands = SCPF.ChatCommands
		if commands and commands.Handle and commands.Handle(ply, text) then return "" end
		return nil
	end

	-- Moderation owns the mute state; chat only asks. This runs after `!` so a
	-- muted player can still file a report through the command path, and before
	-- the Enabled switch so disabling custom routing is not a mute bypass.
	if hook.Run("SCPF.PlayerMuted", ply) then
		SCPF.Net.Send("scpf.chat.notice", ply, { text = "You are muted and cannot use chat." })
		return ""
	end

	if not Routing.Enabled then return nil end

	-- A leading '/' that we do not own must fall through to DarkRP/SAM/other.
	local channelId, body, resolveErr = Chat.ResolveChannel(text)
	if not channelId then
		if text:sub(1, 1) == "/" and resolveErr then
			-- Unknown command: stay silent so the owning addon answers.
			return nil
		end
		return nil
	end

	local channel = Chat.Channels[channelId]
	if not channel then return nil end

	-- Dead players: only channels that opt in.
	if not ply:Alive() and not channel.allowDead then
		SCPF.Net.Send("scpf.chat.notice", ply, {
			text = "You cannot use " .. channel.name .. " chat while dead.",
		})
		return ""
	end

	if not permissionAllowed(ply, channel.permission) then
		SCPF.Net.Send("scpf.chat.notice", ply, {
			text = "You do not have access to " .. channel.name .. " chat.",
		})
		return ""
	end

	local maxLen = math.floor(configNumber("scpf.chat.max_length", MAX_TEXT_LEN))
	local ok, clean, cleanErr = Chat.Clean(body, maxLen)
	if not ok then
		if cleanErr == "empty message" then return "" end
		return ""
	end

	local cooldown = channel.cooldown or DEFAULT_COOLDOWN
	if cooldown > 0 then
		Routing.Buckets[ply] = Routing.Buckets[ply] or {}
		local bucket = Routing.Buckets[ply][channelId]
		if not bucket then
			-- Start full: a bucket created with zero tokens rejected every player's
			-- first message in a channel.
			bucket = { tokens = 1, last = SCPF.Util.Now() }
			Routing.Buckets[ply][channelId] = bucket
		end
		Routing.Dirty[ply] = true

		local allowed, retry = Chat.AllowRate(bucket, SCPF.Util.Now(), 1, cooldown)
		if not allowed then
			SCPF.Net.Send("scpf.chat.notice", ply, {
				text = ("Please wait %.1fs before using %s chat again."):format(retry, channel.name),
			})
			return ""
		end
	end

	local speaker = recordFor(ply)
	if not speaker then return "" end

	local speakerName = ply:Nick()
	if SCPF.Character and SCPF.Character.GetActive then
		local active = SCPF.Character.GetActive(ply)
		if active and type(active.name) == "string" and active.name ~= "" then
			speakerName = active.name
		end
	end
	speakerName = SCPF.Util.SanitizeString(speakerName, 48)

	local line = Chat.BuildLine(channelId, speakerName, clean, { self = false })
	line.pos = speaker.pos

	local recipients = Chat.FilterAudience(channelId, speaker, allRecords())

	-- Staff chat is a staff record: log before delivery so an error in the
	-- network layer cannot lose the only evidence of what was said.
	if channelId == "staff" and SCPF.Audit and SCPF.Audit.Write then
		SCPF.Audit.Write(ply, "chat.staff", "", clean)
	end

	local payload = Chat.ToPayload(line)
	for i = 1, #recipients do
		local recipient = recipients[i].ply
		if IsValid(recipient) and recipient:IsPlayer() then
			SCPF.Net.Send("scpf.chat.line", recipient, payload)
		end
	end

	-- Always echo to the speaker so the UI confirms the line was accepted.
	SCPF.Net.Send("scpf.chat.line", ply, payload)

	-- Radio traffic is shown in the HUD feed as well as chat.
	if channelId == "radio" or channelId == "dept" then
		hook.Run("SCPF.Chat.Radio", ply, channelId, clean)
	end

	return ""
end

--------------------------------------------------------------------------
-- Wiring
--------------------------------------------------------------------------

-- Both chat messages are registered in the shared file (sh_chat.lua) so the
-- client installs receivers too; this file only routes.
hook.Add("PlayerSay", "SCPF.Chat.PlayerSay", function(ply, text)
	return Routing.HandleSay(ply, text)
end)

hook.Add("PlayerDisconnected", "SCPF.Chat.Cleanup", function(ply)
	Routing.Buckets[ply] = nil
	Routing.Dirty[ply] = nil
end)

hook.Add("ShutDown", "SCPF.Chat.Shutdown", function()
	Routing.Buckets = {}
	Routing.Dirty = {}
end)

log.Info("chat routing ready (%d channels)", #Chat.Order)

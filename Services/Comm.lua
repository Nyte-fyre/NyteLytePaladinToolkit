local _, PK = ...

-- Addon-message channel for the Blessing Manager (prefix NLPT).
-- Outgoing messages are queued and only sent when all of these hold:
--  * the client allows addon messages (not in combat on Forever, probe #2),
--  * not in a boss encounter,
--  * the player is in a group (PARTY or RAID; never whispers or public chat).
-- The queue drains slowly (one message every 0.25s). Duplicate keys replace
-- older queued messages, so a burst of grid edits sends only the latest row.
-- Incoming messages fire PK_COMM_MESSAGE(text, senderShortName, senderRaw).

local Compat = PK.Compat
local Comm = { prefix = "NLPT", queue = {}, order = {}, prefixes = {}, inEncounter = false }
-- What happened on the wire, for /ptk sync and bug reports (copied into the
-- saved data on logout).
Comm.stats = { sent = 0, received = 0, echoes = 0, ignored = 0 }
PK.Comm = Comm

local SEND_INTERVAL = 0.25
local ticker

local INSTANCE_GROUP = _G.LE_PARTY_CATEGORY_INSTANCE or 2

function Comm:Channel()
	-- Battleground and group-finder groups only hear INSTANCE_CHAT.
	if IsInGroup and IsInGroup(INSTANCE_GROUP) then
		return "INSTANCE_CHAT"
	end
	if IsInRaid and IsInRaid() then
		return "RAID"
	elseif IsInGroup and IsInGroup() then
		return "PARTY"
	end
	return nil
end

-- Returns true, or false and a short reason.
function Comm:CanSend()
	if self.inEncounter then
		return false, "boss encounter"
	end
	if not self:Channel() then
		return false, "not in a group"
	end
	return Compat.CanSendAddonMessages()
end

-- Queues a message. key: optional; a newer message with the same key replaces it.
-- prefix: optional, another addon's channel (PallyPower's REQ).
function Comm:Send(text, key, prefix)
	if type(text) ~= "string" or #text > 250 or not self:Channel() then
		return -- nothing to sync with when solo
	end
	key = key or text
	if not self.queue[key] then
		self.order[#self.order + 1] = key
	end
	self.queue[key] = text
	self.prefixes[key] = prefix
	self:StartTicker()
end

function Comm:Pending()
	return #self.order
end

function Comm:Flush()
	if #self.order == 0 then
		if ticker then
			ticker:Cancel()
			ticker = nil
		end
		return
	end
	local can, why = self:CanSend()
	if not can then
		self.stats.blocked = why
		if not self:Channel() then
			-- Not in a group: nothing to sync with; drop the queue.
			self.queue, self.order, self.prefixes = {}, {}, {}
		end
		return
	end
	self.stats.blocked = nil
	local key = table.remove(self.order, 1)
	local text, prefix = self.queue[key], self.prefixes[key] or self.prefix
	self.queue[key], self.prefixes[key] = nil, nil
	local send = Compat.Resolve("C_ChatInfo.SendAddonMessage")
	if send and text then
		local ok, result = pcall(send, prefix, text, self:Channel())
		local s = self.stats
		s.sent = s.sent + 1
		-- SendAddonMessage returns an Enum.SendAddonMessageResult (0 = success).
		s.lastResult = ok and (Compat.IsSecret(result) and "<secret>" or tostring(result)) or ("error: " .. tostring(result))
		s.lastSent = text:match("^(%u+)")
		s.lastSentAt = time()
		PK:Debug("Comm send %s -> %s", tostring(text), s.lastResult)
	end
end

function Comm:StartTicker()
	if not ticker and C_Timer.NewTicker then
		ticker = C_Timer.NewTicker(SEND_INTERVAL, function()
			Comm:Flush()
		end)
	elseif not C_Timer.NewTicker then
		self:Flush()
	end
end

-- Short name for a sender ("Name-Realm" -> "Name" on the same realm).
function Comm.ShortName(name)
	if type(name) ~= "string" then
		return nil
	end
	if Ambiguate then
		local ok, short = pcall(Ambiguate, name, "none")
		if ok and type(short) == "string" then
			return short
		end
	end
	return (name:match("^([^-]+)")) or name
end

-- Full name (Forever names have two parts; UnitName returns only the first).
function Comm.PlayerName()
	return Compat.UnitDisplayName("player") or UnitName("player")
end

PK:On("PK_READY", Comm, function()
	local register = Compat.Resolve("C_ChatInfo.RegisterAddonMessagePrefix")
	if register then
		pcall(register, Comm.prefix)
	end
end)

PK:RegisterEvent("CHAT_MSG_ADDON", Comm, function(_, _, prefix, text, channel, sender)
	if Compat.IsSecret(prefix) or prefix ~= Comm.prefix then
		return
	end
	local s = Comm.stats
	if Compat.IsSecret(text) or Compat.IsSecret(sender) or type(text) ~= "string" then
		s.ignored = s.ignored + 1
		s.lastIgnored = "secret or non-text payload"
		return
	end
	if channel ~= "PARTY" and channel ~= "RAID" and channel ~= "INSTANCE_CHAT" then
		s.ignored = s.ignored + 1
		s.lastIgnored = "channel " .. tostring(channel)
		return
	end
	local short = Comm.ShortName(sender)
	if not short or short == Comm.PlayerName() or short == Compat.UnitDisplayName("player") then
		s.echoes = s.echoes + 1 -- our own message coming back
		return
	end
	s.received = s.received + 1
	s.lastFrom = short
	s.lastFromRaw = tostring(sender)
	s.lastReceived = text:match("^(%u+)")
	s.lastReceivedAt = time()
	PK:Debug("Comm recv from %s (%s): %s", short, tostring(sender), text)
	PK:Fire("PK_COMM_MESSAGE", text, short, tostring(sender))
end)

PK:RegisterEvent("PLAYER_LOGOUT", Comm, function()
	if PK.db then
		PK.db.commStats = Comm.stats
		local bm = PK.modules.BlessingManager
		PK.db.rowStats = bm and bm.rowStats or nil
	end
end)

PK:RegisterEvent("ENCOUNTER_START", Comm, function()
	Comm.inEncounter = true
end)
PK:RegisterEvent("ENCOUNTER_END", Comm, function()
	Comm.inEncounter = false
	Comm:StartTicker()
end)
PK:On("PK_ENCOUNTER_OVER", Comm, function()
	Comm.inEncounter = false
	Comm:StartTicker()
end)
PK:RegisterEvent("PLAYER_REGEN_ENABLED", Comm, function()
	Comm:StartTicker()
end)

-- Boss fight state ---------------------------------------------------------------------------

do
	-- Boss fight state with a backup for a missing ENCOUNTER_END (seen on
	-- Jarien and Sothos: the end never came, so every mob counted as a boss and
	-- syncing stayed blocked). While a fight is on, look every 2 seconds:
	--  * the game's own check said "in progress" earlier in this fight and has
	--    said "no" for 5 seconds: over.
	--  * nobody in the group has been fighting for 20 seconds: over.
	-- Time spent dead doesn't count (the others may fight on out of range).
	-- Fires PK_ENCOUNTER_OVER(reason) only when the backup ended it.

	local Enc = { active = false }
	PK.Encounter = Enc

	local CHECK_EVERY, GAME_SAYS_NO, QUIET = 2, 5, 20
	local ticker

	-- Value, or nil if the call is missing, fails or is secret.
	local function safe(fn, ...)
		if not fn then
			return nil
		end
		local ok, v = pcall(fn, ...)
		if not ok or Compat.IsSecret(v) then
			return nil
		end
		return v
	end

	local function groupFighting()
		if Compat.InCombat() then
			return true
		end
		local raid = safe(IsInRaid)
		for i = 1, raid and 40 or 4 do
			if safe(UnitAffectingCombat, (raid and "raid" or "party") .. i) == true then
				return true
			end
		end
		return false
	end

	local function stop()
		Enc.active = false
		if ticker then
			ticker:Cancel()
			ticker = nil
		end
	end

	function Enc:Check()
		if not self.active then
			return
		end
		local now = GetTime()
		local inProgress = safe(Compat.Resolve("C_InstanceEncounter.IsEncounterInProgress"))
		if inProgress == true then
			self.sawInProgress = true
		end
		if inProgress == false and self.sawInProgress then
			self.noSince = self.noSince or now
		else
			self.noSince = nil
		end
		if groupFighting() or safe(UnitIsDeadOrGhost, "player") == true then
			self.quietSince = nil
		else
			self.quietSince = self.quietSince or now
		end
		local reason = (self.noSince and now - self.noSince >= GAME_SAYS_NO and "game says over")
			or (self.quietSince and now - self.quietSince >= QUIET and "nobody fighting")
		if reason then
			stop()
			PK:Fire("PK_ENCOUNTER_OVER", reason)
		end
	end

	PK:RegisterEvent("ENCOUNTER_START", Enc, function()
		stop()
		Enc.active, Enc.sawInProgress, Enc.noSince, Enc.quietSince = true, false, nil, nil
		if C_Timer.NewTicker then
			ticker = C_Timer.NewTicker(CHECK_EVERY, function()
				Enc:Check()
			end)
		end
	end)
	PK:RegisterEvent("ENCOUNTER_END", Enc, stop)
end

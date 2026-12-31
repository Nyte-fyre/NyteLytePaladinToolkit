local _, PK = ...

-- Boss fight state with a backup for a missing ENCOUNTER_END (seen on
-- Jarien and Sothos: the end never came, so every mob counted as a boss and
-- syncing stayed blocked). While a fight is on, look every 2 seconds:
--  * the game's own check said "in progress" earlier in this fight and has
--    said "no" for 5 seconds: over.
--  * nobody in the group has been fighting for 20 seconds: over.
-- Time spent dead doesn't count (the others may fight on out of range).
-- Fires PK_ENCOUNTER_OVER(reason) only when the backup ended it.

local Compat = PK.Compat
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

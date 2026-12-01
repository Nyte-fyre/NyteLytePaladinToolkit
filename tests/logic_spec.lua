-- Pure-logic unit tests (Serializer, SpecDecision, Config helpers).
local P = NyteLytePaladinToolkit
local S, D, C = P.Serializer, P.SpecDecision, P.Config

local function deepEqual(a, b)
	if type(a) ~= type(b) then
		return false
	end
	if type(a) ~= "table" then
		return a == b
	end
	for k, v in pairs(a) do
		if not deepEqual(v, b[k]) then
			return false
		end
	end
	for k in pairs(b) do
		if a[k] == nil then
			return false
		end
	end
	return true
end

-- Serializer round trip
local sample = {
	str = "pipes | and \"quotes\" and \n newlines and ünïcode",
	empty = "",
	n = { 0, -1, 3.25, 1e10, -0.000123, 123456789012 },
	flags = { yes = true, no = false },
	nested = { a = { b = { c = { "deep" } } } },
	[7] = "numeric key",
}
local encoded = assert(S.Encode(sample))
local decoded = assert(S.Decode(encoded))
assert(deepEqual(sample, decoded), "serializer round trip")
assert(S.Encode({ f = function() end }) == nil, "functions rejected")
local cyc = {}
cyc.self = cyc
assert(S.Encode(cyc) == nil, "cycles rejected")
assert(S.Encode({ x = 0 / 0 }) == nil, "NaN rejected")

-- Base64 at every padding length
for len = 0, 9 do
	local str = string.sub("abcdefghi", 1, len) .. string.char(0, 255)
	assert(S.Base64Decode(S.Base64Encode(str)) == str, "base64 length " .. len)
end
assert(S.Base64Decode("ab$=") == nil, "bad base64 char")
assert(S.Base64Decode("abc") == nil, "bad base64 length")

-- Decode rejections
assert(S.Decode(nil) == nil)
assert(S.Decode("NLPT:9:00000000:QUJD") == nil, "future version rejected")
local okPayload = "NLPT:1:" .. S.Checksum("n1;") .. ":" .. S.Base64Encode("n1;")
assert(select(2, S.Decode(okPayload)):find("profile"), "non-table payload rejected")
local trailing = "{}x"
assert(S.Decode("NLPT:1:" .. S.Checksum(trailing) .. ":" .. S.Base64Encode(trailing)) == nil, "extra data rejected")
local badStr = "{s99:ab}"
assert(S.Decode("NLPT:1:" .. S.Checksum(badStr) .. ":" .. S.Base64Encode(badStr)) == nil, "bad string length rejected")

-- SpecDecision
local r = D.Decide("auto", { talentPoints = { holy = 11, prot = 0, ret = 2 } })
assert(r.spec == "holy" and r.confidence == "high" and r.method == "talent points")
r = D.Decide("auto", { talentPoints = { holy = 3, prot = 2, ret = 0 } })
assert(r.spec == "holy" and r.confidence == "low")
r = D.Decide("auto", { talentPoints = { holy = 5, prot = 5 }, knownSpecSpells = { ret = 1 } })
assert(r.spec == "ret" and r.method == "known spells", "tie falls through to known spells")
r = D.Decide("auto", { knownSpecSpells = { holy = 1, prot = 1 } })
assert(r.spec == "holy" and r.confidence == "none", "tie + nothing else = fallback")
r = D.Decide("prot", { talentPoints = { ret = 31 } })
assert(r.spec == "prot" and r.confidence == "manual" and r.detected.spec == "ret", "manual wins, detection kept")
r = D.Decide("bogus", {})
assert(r.mode == "auto", "invalid mode treated as auto")
assert(D.NextMode("auto") == "holy" and D.NextMode("ret") == "auto" and D.NextMode("x") == "auto")

assert(D.SpecForTalentX(1620) == "holy" and D.SpecForTalentX(5620) == "prot" and D.SpecForTalentX(10880) == "ret")
assert(D.SpecForTalentX(nil) == nil, "no x, no tree")

-- Config helpers
local target = { a = 1, list = { "x" }, sub = { keep = false } }
C.FillDefaults(target, { a = 2, b = 3, list = { "x", "y", "z" }, sub = { keep = true, add = 1 } })
assert(target.a == 1 and target.b == 3, "fill keeps existing, adds missing")
assert(#target.list == 1, "lists are not merged")
assert(target.sub.keep == false and target.sub.add == 1, "nested fill")
local db = C.Migrate({})
assert(db.version == 5 and db.profiles and db.profileKeys, "migrate from nothing")
local oldHoly = C.DeepCopy(P.Presets.previousCooldownLists.holy[1])
db = C.Migrate({ version = 1, profileKeys = {}, profiles = {
	untouched = { cooldownLists = { holy = oldHoly } },
	edited = { cooldownLists = { holy = { "HOLY_SHOCK" } } },
} })
assert(db.profiles.untouched.cooldownLists.holy[7] == "HAMMER_OF_JUSTICE", "untouched default list upgraded")
assert(#db.profiles.edited.cooldownLists.holy == 1, "edited list left alone")

-- Blessings: auto-suggest
local BL = P.Blessings
local set = function(...)
	local t = {}
	for _, k in ipairs({ ... }) do
		t[k] = true
	end
	return t
end
local sug = BL.Suggest({
	{ name = "Bee", blessings = set("BLESSING_MIGHT", "BLESSING_WISDOM"), auras = set("AURA_DEVOTION") },
	{ name = "Ay", blessings = set("BLESSING_KINGS", "BLESSING_MIGHT", "BLESSING_WISDOM"),
		auras = set("AURA_DEVOTION", "AURA_RETRIBUTION") },
})
assert(sug.Ay.classes.WARRIOR == "BLESSING_KINGS" and sug.Bee.classes.WARRIOR == "BLESSING_MIGHT", "warriors: Kings + Might")
assert(sug.Ay.classes.MAGE == "BLESSING_WISDOM" and sug.Bee.classes.MAGE == nil, "mages: Wisdom, never Might")
assert(sug.Ay.classes.ROGUE == "BLESSING_MIGHT" and sug.Bee.classes.ROGUE == nil, "rogues: Might; Bee has no Kings")
for _, class in ipairs(BL.CLASSES) do
	assert(sug.Ay.classes[class] == nil or sug.Ay.classes[class] ~= sug.Bee.classes[class], "no doubled blessing on " .. class)
end
assert(sug.Ay.aura == "AURA_DEVOTION" and sug.Bee.aura == nil, "distinct auras (Bee only knows Devotion)")
local unknown = BL.Suggest({ { name = "NoAddon" } })
assert(unknown.NoAddon.classes.WARRIOR == "BLESSING_MIGHT", "no-addon paladins assumed to know Might/Wisdom")

-- Blessings: message round trip and validation
local rowMsg = BL.Decode(BL.EncodeRow("Ay", { classes = sug.Ay.classes, aura = "AURA_RETRIBUTION", seq = 4, ts = 99 }))
assert(rowMsg.type == "ROW" and rowMsg.paladin == "Ay" and rowMsg.seq == 4 and rowMsg.ts == 99, "row header")
assert(rowMsg.aura == "AURA_RETRIBUTION" and rowMsg.classes.WARRIOR == "BLESSING_KINGS", "row body")
local hello = BL.Decode(BL.EncodeHello("0.4.0|x", set("BLESSING_KINGS"), set("AURA_DEVOTION")))
assert(hello.type == "HELLO" and hello.blessings.BLESSING_KINGS and hello.auras.AURA_DEVOTION, "hello")
assert(#BL.EncodeRow(string.rep("N", 48), { classes = sug.Ay.classes, aura = "AURA_DEVOTION", seq = 99999, ts = 1790235093 }) < 255,
	"rows fit in one addon message")
assert(BL.Decode("ROW|1|2|ba,d||") == nil and BL.Decode("ROW|1|2|a=b||") == nil, "names with , or = rejected")
assert(BL.Decode("ROW|1|2|" .. string.rep("x", 60) .. "||") == nil, "overlong names rejected")
assert(BL.Decode("NOPE|1") == nil and BL.Decode(nil) == nil, "unknown/nil rejected")
local junk = BL.Decode("ROW|1|2|Ay|ZZ|WA=ZZ,XX=KI,MA=WI")
assert(junk and junk.aura == nil and junk.classes.WARRIOR == nil and junk.classes.MAGE == "BLESSING_WISDOM", "unknown codes dropped")

-- Blessings: conflict rules
local A = {}
assert(BL.ApplyRow(A, "Ay", { classes = {}, seq = 1, ts = 10 }, { sender = "Ay" }))
assert(not BL.ApplyRow(A, "Ay", { classes = {}, seq = 2, ts = 10 }, { sender = "Bee" }), "no editing others without lead")
assert(BL.ApplyRow(A, "Ay", { classes = {}, seq = 2, ts = 5 }, { sender = "Lead", senderIsLeader = true }), "leader may edit")
assert(not BL.ApplyRow(A, "Ay", { classes = {}, seq = 1, ts = 50 }, { sender = "Ay" }), "lower seq loses")
assert(not BL.ApplyRow(A, "Ay", { classes = {}, seq = 2, ts = 4 }, { sender = "Ay" }), "same seq, older ts loses")
assert(not BL.ApplyRow(A, "Ay", { classes = {}, seq = 2, ts = 5 }, { sender = "Ay" }), "tie: leader's version wins")

-- Blessings: picking the buff button's target
local now = 1000
local MIGHT = "BLESSING_MIGHT"
local assign = { Me = { classes = { ROGUE = MIGHT, WARRIOR = MIGHT } } }
local members = {
	{ unit = "party1", name = "Dead", class = "ROGUE", usable = false, buffs = {} },
	{ unit = "party2", name = "Blind", class = "ROGUE", usable = true, buffs = nil },
	{ unit = "party3", name = "Mage", class = "MAGE", usable = true, buffs = {} },
	{ unit = "party4", name = "Rogue", class = "ROGUE", usable = true, buffs = {} },
	{ unit = "party5", name = "Warr", class = "WARRIOR", usable = true, buffs = { [MIGHT] = now + 100 } },
}
local who, key, left, why = BL.PickTarget(assign, "Me", members, now, 300, true)
assert(who.name == "Rogue" and key == MIGHT and left == nil and why == "missing", "missing first; skips dead/unreadable/unassigned")
assert(BL.CountNeeding(assign, "Me", members, now, 300) == 3, "dead rogue, rogue, and the expiring warrior")
members[4].buffs = { [MIGHT] = now + 3000 }
who, key, left, why = BL.PickTarget(assign, "Me", members, now, 300, false)
assert(who.name == "Warr" and left == 100 and why == "expiring", "then the one about to expire")
members[5].buffs = { [MIGHT] = now + 2000 }
assert(BL.PickTarget(assign, "Me", members, now, 300, false) == nil, "nobody needs it and refreshLowest off")
local _
who, _, left, why = BL.PickTarget(assign, "Me", members, now, 300, true)
assert(who.name == "Warr" and left == 2000 and why == "lowest", "refreshLowest: the lowest timer")
members[5].buffs = { [MIGHT] = 0 }
who = BL.PickTarget(assign, "Me", members, now, 300, true)
assert(who.name == "Rogue", "permanent buffs never count as lowest")
assert(BL.Remaining({ buffs = { [MIGHT] = now - 5 } }, MIGHT, now) == nil, "expired = missing")

-- Blessings: pre-pull report
local rep = {
	{ name = "Gone", class = "ROGUE", buffs = {} },
	{ name = "Soon", class = "ROGUE", buffs = { [MIGHT] = now + 120 } },
	{ name = "Sooner", class = "WARRIOR", buffs = { [MIGHT] = now + 30 } },
	{ name = "Fine", class = "ROGUE", buffs = { [MIGHT] = now + 3000 } },
	{ name = "Blind", class = "ROGUE", buffs = nil },
	{ name = "Mage", class = "MAGE", buffs = {} },
}
local miss, exp = BL.Report(assign, "Me", rep, now, 600)
assert(#miss == 1 and miss[1] == "Gone", "report: missing")
assert(#exp == 2 and exp[1].name == "Sooner" and exp[2].name == "Soon", "report: expiring, soonest first")

-- Exceptions (per-player overrides)
local G1, G2 = "Player-4620-01058718", "Player-4618-00E29498"
local KINGS, SALV = "BLESSING_KINGS", "BLESSING_SALVATION"
local ex = { Me = { classes = { WARRIOR = SALV }, overrides = { [G1] = KINGS, [G2] = BL.NONE } } }
assert(BL.AssignedFor(ex, "Me", "WARRIOR", G1) == KINGS, "exception wins")
assert(BL.AssignedFor(ex, "Me", "WARRIOR", G2) == nil, "NONE = don't buff")
assert(BL.AssignedFor(ex, "Me", "WARRIOR", "Player-1-OTHER") == SALV, "others keep the class Blessing")
assert(BL.AssignedFor(ex, "Me", "WARRIOR") == SALV, "no target: class Blessing")
local big = { classes = {}, overrides = {}, seq = 99999, ts = 1790235093 }
for _, class in ipairs(BL.CLASSES) do
	big.classes[class] = "BLESSING_WISDOM"
end
for i = 1, 10 do
	big.overrides[string.format("Player-4620-%08X", i)] = (i % 2 == 0) and KINGS or BL.NONE
end
local encoded = BL.EncodeRow("Player-4618-00E29498", big)
assert(#encoded < 255, "full row with max exceptions fits one message (" .. #encoded .. ")")
local dec = BL.Decode(encoded)
local n = 0
for _, v in pairs(dec.overrides) do
	n = n + 1
	assert(v == KINGS or v == BL.NONE)
end
assert(n == BL.MAX_OVERRIDES, "exceptions capped at " .. BL.MAX_OVERRIDES .. ", got " .. n)
local A2 = {}
assert(BL.ApplyRow(A2, "Player-1-ME", dec, { sender = "Player-1-ME" }))
n = 0
for _ in pairs(A2["Player-1-ME"].overrides) do
	n = n + 1
end
assert(n == BL.MAX_OVERRIDES, "ApplyRow keeps exceptions")
assert(BL.Decode("ROW|1|2|Player-1-ME|DE|WA=KI|4620-0105=ZZ,bad=KI").overrides["Player-4620-0105"] == nil,
	"bad exception codes dropped")
assert(next(BL.Decode("ROW|1|2|Player-1-ME|DE|WA=KI").overrides) == nil, "0.6.1 rows still decode")

-- Tank-aware suggestion: the tank never keeps Salvation.
local tankSug = BL.Suggest({
	{ name = "A", blessings = set(KINGS, "BLESSING_MIGHT", SALV) },
	{ name = "B", blessings = set(SALV, "BLESSING_LIGHT") },
}, { tanks = { { guid = G1, class = "DRUID" } } })
local salvOwner = tankSug.A.classes.DRUID == SALV and "A" or (tankSug.B.classes.DRUID == SALV and "B")
assert(salvOwner, "someone gives druids Salvation")
local alt = tankSug[salvOwner].overrides[G1]
assert(alt and alt ~= SALV, "the tank druid gets an exception instead of Salvation: " .. tostring(alt))
local noTank = BL.Suggest({ { name = "A", blessings = set(KINGS, SALV) } })
assert(next(noTank.A.overrides) == nil, "no tanks, no exceptions")

-- Coverage across paladins
local covA = { P1 = { classes = { ROGUE = "BLESSING_MIGHT" } }, P2 = { classes = { ROGUE = KINGS } } }
local covM = {
	{ name = "Rog", class = "ROGUE", buffs = { BLESSING_MIGHT = now + 1000 } },
	{ name = "Pri", class = "PRIEST", buffs = {} },
	{ name = "Blind", class = "ROGUE", buffs = nil },
}
local gaps, unc = BL.Coverage(covA, { "P1", "P2" }, covM, now)
assert(#gaps == 1 and gaps[1].name == "Rog" and gaps[1].missing[1] == KINGS, "Rog lacks P2's Kings")
assert(unc.PRIEST and not unc.ROGUE, "priests uncovered")

-- A Spanish client (Wowhead report, 0.12.0): the spellbook and the game's
-- names are Spanish, so only spells with an ID in Data/Spells.lua resolve.
do
	local SPANISH = {
		[19742] = "Bendición de Sabiduría", [20217] = "Bendición de los Reyes", [21082] = "Sello del Cruzado",
		[679] = "Golpe Sagrado", [853] = "Martillo de justicia", [19740] = "Bendición del poderío",
		[20271] = "Sentencia", [20375] = "Sello de orden", [21084] = "Sello de rectitud",
		[1022] = "Bendición de protección", [465] = "Aura de devoción",
	}
	local realName = P.Compat.GetSpellName
	P.Compat.GetSpellName = function(id) return SPANISH[id] end
	local book = {}
	for id, name in pairs(SPANISH) do
		book[#book + 1] = { name = name, spellID = id, itemType = "Spell" }
	end
	local index = P.Spells.IndexSpellbook(book)
	for _, key in ipairs({ "BLESSING_WISDOM", "BLESSING_KINGS", "SEAL_CRUSADER", "HOLY_STRIKE", "HAMMER_OF_JUSTICE",
		"BLESSING_MIGHT", "JUDGEMENT", "SEAL_COMMAND", "SEAL_RIGHTEOUSNESS", "BLESSING_PROTECTION", "AURA_DEVOTION" }) do
		local r = P.Spells.Resolve(P.Spells.byKey[key], index)
		assert(r.known and r.method == "spellbook", "Spanish client resolves " .. key)
	end
	P.Compat.GetSpellName = realName
	-- every registry entry the addon relies on has an ID to resolve by
	local noId = {}
	for _, e in ipairs(P.Spells.list) do
		if not e.ids and not e.verify then noId[#noId + 1] = e.key end
	end
	assert(#noId == 0, "registry entries without an ID: " .. table.concat(noId, ", "))
end

LOGIC_OK = true

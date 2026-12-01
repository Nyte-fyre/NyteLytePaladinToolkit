"""Upgrade test: settings written by an older release carry over with nothing lost.

  python tests/upgrade_test.py <old addon folder> [<account SavedVariables file>]

1. Runs the OLD release (e.g. the CurseForge 0.12.0 copy) against the mocks,
   changes many settings through its own code (spec mode, module toggles,
   edited cooldown lists, sounds, options, per-spec positions and sizes, a
   second profile), logs out and writes its saved variables out as text.
2. Optionally also builds a 0.12.0-shaped file from a real account file's
   NyteLytePaladinToolkitBackup (the copy taken before the NyteCore move).
3. Loads each into the CURRENT addon and checks: no Lua errors; every old
   value of every profile still there and unchanged; each spec's frame
   position and size; the active profile per character; /reload (logout,
   save, load again) keeps everything; another character keeps its profile;
   a lost account file is restored from the character backup.

Nothing here touches the game folder: files are only read.
"""
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import run_tests as rt  # noqa: E402

CURRENT = rt.ROOT

# The old release is run against the CURRENT mocks.
_read = rt.read
rt.read = lambda path: _read(os.path.join(CURRENT, "tests", "mocks.lua")
                             if path.replace("\\", "/").endswith("tests/mocks.lua") else path)

LUA_HELPERS = r"""
local function dump(v, ind)
  ind = ind or ""
  local t = type(v)
  if t == "string" then return string.format("%q", v) end
  if t == "number" then return string.format("%.17g", v) end
  if t == "boolean" then return tostring(v) end
  if t ~= "table" then return "nil" end
  local keys = {}
  for k in pairs(v) do keys[#keys + 1] = k end
  table.sort(keys, function(a, b)
    if type(a) == type(b) then return a < b end
    return type(a) == "number"
  end)
  local out, inner = { "{" }, ind .. "  "
  for _, k in ipairs(keys) do
    local kk = type(k) == "string" and string.format("[%q]", k) or ("[" .. tostring(k) .. "]")
    out[#out + 1] = inner .. kk .. " = " .. dump(v[k], inner) .. ","
  end
  out[#out + 1] = ind .. "}"
  return table.concat(out, "\n")
end
function UPGRADE_DUMP()
  local parts = {}
  for _, name in ipairs({ "NyteLytePaladinToolkitDB", "NyteLytePaladinToolkitBackup", "NyteLytePaladinToolkitCharDB" }) do
    if _G[name] ~= nil then parts[#parts + 1] = name .. " = " .. dump(_G[name]) end
  end
  return table.concat(parts, "\n")
end
function UPGRADE_COPY(v)
  if type(v) ~= "table" then return v end
  local t = {}
  for k, x in pairs(v) do t[k] = UPGRADE_COPY(x) end
  return t
end
-- every value in `old` is in `new`, unchanged; returns a list of problems
function UPGRADE_COMPARE(old, new, path, out)
  out = out or {}
  for k, v in pairs(old) do
    local p = path .. "." .. tostring(k)
    if type(v) == "table" then
      if type(new[k]) ~= "table" then out[#out + 1] = "missing " .. p
      else UPGRADE_COMPARE(v, new[k], p, out) end
    elseif new[k] ~= v then
      out[#out + 1] = "changed " .. p .. ": " .. tostring(v) .. " -> " .. tostring(new[k])
    end
  end
  return out
end
"""

# Settings a heavy 0.12.0 user would have changed, through 0.12.0's own code.
CUSTOMIZE_OLD = r"""
local P = NyteLytePaladinToolkit
local C = P.Config
local function slash(m) SlashCmdList.NYTELYTEPALADINTOOLKIT(m) end
MOCK.fire("ADDON_LOADED", "NyteLytePaladinToolkit")
MOCK.fire("PLAYER_LOGIN")
MOCK.runTimers()
assert(P.profile and C:GetProfileName() == "Default", "old addon started")
slash("ret")
C:SetModuleEnabled("TankKit", "ret", true)
C:SetModuleEnabled("SealTracker", "holy", false)
P.profile.cooldownLists.holy = { "HOLY_SHOCK", "LAY_ON_HANDS" }
local r = P.profile.cooldownLists.ret
r[1], r[2] = r[2], r[1]
P.profile.alerts.sound = false
P.profile.alerts.expiringThresholdSec = 45
P.Sounds:Set("missing", "ALARM")
P.Sounds:Set("rf", "CUSTOM2")
local ms = function(m) return C:GetModuleSettings(m) end
ms("BuffSentinel").showAll = true
ms("SealTracker").showBar = false
ms("CooldownHUD").twoRows = true
ms("BlessingManager").useGreater = false
ms("TankKit").rfSound = false
P.profile.blessing.autoSuggest = false
P.profile.blessing.refreshMinutes = 10
C:SetLayout("holy", "CooldownHUD", "CENTER", 40, -210)
C:SetScale("holy", "CooldownHUD", 1.3)
C:SetLayout("ret", "SealTracker", "CENTER", -25, -140)
C:SetScale("ret", "SealTracker", 0.75)
C:SetLayout("prot", "TankKit", "CENTER", 0, 160)
C:SetLayout("ret", "BlessingManager", "CENTER", 410, 55)
-- a second profile, used by this character; another character stays on Default
C:SetProfile("Raid")
P.profile.specMode = "prot"
C:SetModuleEnabled("BuffSentinel", "prot", false)
NyteLytePaladinToolkitDB.profileKeys["Player-1-ALTIE"] = "Default"
MOCK.fire("PLAYER_LOGOUT")
local errs = #P.errorList + #MOCK.errorsRaised
assert(errs == 0, "old addon raised errors: " .. tostring(MOCK.errorsRaised[1] or (P.errorList[1] and P.errorList[1].msg)))
"""

UPGRADE_CHECKS = r"""
local P = NyteLytePaladinToolkit
OLD_DB = UPGRADE_COPY(NyteLytePaladinToolkitDB)
OLD_CHAR = UPGRADE_COPY(NyteLytePaladinToolkitCharDB)
MOCK.fire("ADDON_LOADED", "NyteLytePaladinToolkit")
MOCK.fire("PLAYER_LOGIN")
MOCK.runTimers()
local problems = {}
local function bad(msg) problems[#problems + 1] = msg end
local errs = #P.errorList + #MOCK.errorsRaised
if errs > 0 then bad("Lua error: " .. tostring(MOCK.errorsRaised[1] or (P.errorList[1] and P.errorList[1].msg))) end
local db = P.Config.ncdb
if not (db and db.ready) then bad("settings didn't load") end
if db:GetProfileName() ~= EXPECT_PROFILE then bad("character is on " .. tostring(db:GetProfileName()) .. ", expected " .. EXPECT_PROFILE) end
if P.profile.specMode ~= OLD_DB.profiles[EXPECT_PROFILE].specMode then bad("spec mode changed") end
-- the one-time backup holds the old settings
local B = NyteLytePaladinToolkitBackup
if not B then bad("no backup variable") else
  for _, msg in ipairs(UPGRADE_COMPARE(OLD_DB.profiles, B.profiles, "backup.profiles")) do bad(msg) end
end
-- every profile: every old value kept, every position and size where it was
local SPECS = { "holy", "prot", "ret" }
local checkedPositions = 0
for name, oldProfile in pairs(OLD_DB.profiles) do
  assert(P.NC:SetProfileAll(name))
  for _, msg in ipairs(UPGRADE_COMPARE(oldProfile, P.profile, "profiles." .. name)) do bad(msg) end
  local mode = P.profile.specMode
  for _, spec in ipairs(SPECS) do
    P.SpecProfile:SetMode(spec)
    for module, l in pairs((oldProfile.layout or {})[spec] or {}) do
      P.Frames:GetAnchor(module)
      local x, y, point, scale = P.NC:GetMoverPosition(P.Frames.MoverID(module))
      if x == nil then
        -- nothing saved: the spec's default must equal the old spot
        local d = P.Presets.LayoutFor(spec)[module]
        x, y, point = d.x, d.y, "CENTER"
      end
      checkedPositions = checkedPositions + 1
      if x ~= l.x or y ~= l.y or point ~= (l.point or "CENTER") then
        bad(string.format("%s/%s/%s moved: %s,%s -> %s,%s", name, spec, module, tostring(l.x), tostring(l.y), tostring(x), tostring(y)))
      end
      local want = P.Config.ClampScale(l.scale or 1)
      if math.abs(P.Frames:GetScale(module) - want) > 1e-9 then
        bad(string.format("%s/%s/%s size %s -> %s", name, spec, module, tostring(want), tostring(P.Frames:GetScale(module))))
      end
    end
  end
  P.profile.specMode = mode
end
assert(P.NC:SetProfileAll(EXPECT_PROFILE))
P:Fire("PK_PROFILE_CHANGED")
CHECKED_POSITIONS = checkedPositions
BEFORE_RELOAD = UPGRADE_COPY(P.profile)
MOCK.fire("PLAYER_LOGOUT")
errs = #P.errorList + #MOCK.errorsRaised
if errs > 0 then bad("Lua error: " .. tostring(MOCK.errorsRaised[1] or (P.errorList[1] and P.errorList[1].msg))) end
PROBLEMS = table.concat(problems, "\n")
"""

RELOAD_CHECKS = r"""
local P = NyteLytePaladinToolkit
local takenAt = NyteLytePaladinToolkitBackup and NyteLytePaladinToolkitBackup.takenAt
MOCK.fire("ADDON_LOADED", "NyteLytePaladinToolkit")
MOCK.fire("PLAYER_LOGIN")
MOCK.runTimers()
local problems = {}
local function bad(msg) problems[#problems + 1] = msg end
local errs = #P.errorList + #MOCK.errorsRaised
if errs > 0 then bad("Lua error: " .. tostring(MOCK.errorsRaised[1] or (P.errorList[1] and P.errorList[1].msg))) end
if P.Config.ncdb:GetProfileName() ~= EXPECT_PROFILE then bad("after reload: on profile " .. tostring(P.Config.ncdb:GetProfileName())) end
for _, msg in ipairs(UPGRADE_COMPARE(EXPECTED, P.profile, "reload")) do bad(msg) end
for _, msg in ipairs(UPGRADE_COMPARE(P.profile, EXPECTED, "reload(extra)")) do bad(msg) end
if NyteLytePaladinToolkitBackup.takenAt ~= takenAt then bad("backup rewritten on reload") end
MOCK.fire("PLAYER_LOGOUT")
PROBLEMS = table.concat(problems, "\n")
"""

OTHER_CHAR_CHECKS = r"""
local P = NyteLytePaladinToolkit
MOCK.fire("ADDON_LOADED", "NyteLytePaladinToolkit")
MOCK.fire("PLAYER_LOGIN")
MOCK.runTimers()
local problems = {}
local errs = #P.errorList + #MOCK.errorsRaised
if errs > 0 then problems[#problems + 1] = "Lua error: " .. tostring(MOCK.errorsRaised[1] or (P.errorList[1] and P.errorList[1].msg)) end
if P.Config.ncdb:GetProfileName() ~= ALT_PROFILE then
  problems[#problems + 1] = "other character is on " .. tostring(P.Config.ncdb:GetProfileName()) .. ", expected " .. ALT_PROFILE
end
PROBLEMS = table.concat(problems, "\n")
"""

LOST_FILE_CHECKS = r"""
local P = NyteLytePaladinToolkit
local want = UPGRADE_COPY(NyteLytePaladinToolkitCharDB.profile)
local name = NyteLytePaladinToolkitCharDB.profileName
NyteLytePaladinToolkitDB = nil
MOCK.fire("ADDON_LOADED", "NyteLytePaladinToolkit")
MOCK.fire("PLAYER_LOGIN")
MOCK.runTimers()
local problems = {}
local errs = #P.errorList + #MOCK.errorsRaised
if errs > 0 then problems[#problems + 1] = "Lua error: " .. tostring(MOCK.errorsRaised[1] or (P.errorList[1] and P.errorList[1].msg)) end
if P.Config.ncdb:GetProfileName() ~= name then problems[#problems + 1] = "restored onto " .. tostring(P.Config.ncdb:GetProfileName()) end
for _, msg in ipairs(UPGRADE_COMPARE(want, P.profile, "restored")) do problems[#problems + 1] = msg end
PROBLEMS = table.concat(problems, "\n")
"""


def runtime(root, prelude=""):
    rt.ROOT = root
    rt.TOC = os.path.join(root, "NyteLytePaladinToolkit.toc")
    lua = rt.new_runtime([])
    rt.ROOT = CURRENT
    rt.TOC = os.path.join(CURRENT, "NyteLytePaladinToolkit.toc")
    lua.execute(LUA_HELPERS)
    if prelude:
        lua.execute(prelude)
    return lua


def as_character(guid, name):
    g, n = repr(guid), repr(name)  # plain names: a Python repr is a valid Lua string
    return (
        "local realGUID, realName, realGetUnitName = UnitGUID, UnitName, GetUnitName\n"
        f"UnitGUID = function(u) if u == 'player' then return {g} end return realGUID(u) end\n"
        f"UnitName = function(u) if u == 'player' then return {n} end return realName(u) end\n"
        f"GetUnitName = function(u, ...) if u == 'player' then return {n} end "
        "return realGetUnitName and realGetUnitName(u, ...) end\n"
    )


def check(label, lua, code, extra=""):
    if extra:
        lua.execute(extra)
    lua.execute(code)
    problems = lua.globals().PROBLEMS
    ok = not problems
    print(f"[{'PASS' if ok else 'FAIL'}] {label}")
    if not ok:
        for line in str(problems).split("\n")[:25]:
            print("   ", line)
    return ok


def upgrade(label, saved, expect_profile, guid, name, alt=None):
    """saved: Lua source of the old saved variables. Returns failures."""
    failed = 0
    me = as_character(guid, name)
    lua = runtime(CURRENT, me)
    lua.execute(saved)
    lua.execute("EXPECT_PROFILE = %r" % expect_profile)
    ok = check(f"{label}: upgrade keeps every value, profile and position", lua, UPGRADE_CHECKS)
    failed += 0 if ok else 1
    print(f"    ({lua.globals().CHECKED_POSITIONS} spec/frame positions checked)")
    after = lua.globals().UPGRADE_DUMP()
    # /reload
    lua2 = runtime(CURRENT, me)
    lua2.execute(after)
    lua2.execute("EXPECT_PROFILE = %r" % expect_profile)
    lua2.execute("EXPECTED = UPGRADE_COPY(NyteLytePaladinToolkitCharDB.backup)")
    failed += 0 if check(f"{label}: /reload and relog keep everything", lua2, RELOAD_CHECKS) else 1
    after2 = lua2.globals().UPGRADE_DUMP()
    # another character on the same account (fresh character file)
    if alt:
        alt_guid, alt_name, alt_profile = alt
        account_only = after2.split("NyteLytePaladinToolkitCharDB =")[0]
        lua3 = runtime(CURRENT, as_character(alt_guid, alt_name))
        lua3.execute(account_only)
        lua3.execute("ALT_PROFILE = %r" % alt_profile)
        failed += 0 if check(f"{label}: another character keeps its profile", lua3, OTHER_CHAR_CHECKS) else 1
    return failed


def old_saved(old_root):
    lua = runtime(old_root)
    lua.execute(CUSTOMIZE_OLD)
    return lua.globals().UPGRADE_DUMP()


def real_saved(sv_file):
    """A 0.12.0-shaped file rebuilt from a real account file's backup copy."""
    lua = runtime(CURRENT)
    with open(sv_file, encoding="utf-8") as f:
        lua.execute(f.read())
    lua.execute(r"""
local B = NyteLytePaladinToolkitBackup
assert(B and B.profiles, "that file has no NyteLytePaladinToolkitBackup")
local cur = NyteLytePaladinToolkitDB or {}
NyteLytePaladinToolkitDB = { version = B.version, profileKeys = B.profileKeys, profiles = B.profiles,
  meta = cur.meta, errors = {}, oathLog = cur.oathLog, buffLog = cur.buffLog }
NyteLytePaladinToolkitCharDB = B.character
NyteLytePaladinToolkitBackup = nil
REAL_GUID, REAL_PROFILE = next(B.profileKeys)
""")
    g = lua.globals()
    return g.UPGRADE_DUMP(), g.REAL_GUID, g.REAL_PROFILE


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        return 2
    old_root = sys.argv[1]
    failed = 0
    saved = old_saved(old_root)
    print("[PASS] old release ran, changed settings and saved them")
    failed += upgrade("0.12.0 user", saved, "Raid", "Player-1-TESTER", "Tester",
                      alt=("Player-1-ALTIE", "Altie", "Default"))
    lua = runtime(CURRENT, as_character("Player-1-TESTER", "Tester"))
    lua.execute(saved)
    failed += 0 if check("0.12.0 user: account file lost, character backup restores", lua, LOST_FILE_CHECKS) else 1
    if len(sys.argv) > 2:
        real, guid, profile = real_saved(sys.argv[2])
        failed += upgrade("real 0.12.0 settings", real, profile, guid, "Real Char")
    print("ALL PASS" if failed == 0 else f"{failed} FAILED")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())

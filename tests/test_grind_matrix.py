"""Offline test for Grind Matrix. Runs Core.lua in Lua 5.1 against stubs of the
Forever API (signatures from Gethe/wow-ui-source forever branch docs: Unit,
PlayerScript, QuestLog, TaxiMap, ChatInfo, System). This is not the client.

Usage: python tests/test_grind_matrix.py   (requires lupa)
"""
import pathlib
import sys

import lupa.lua51 as lua51

ADDON = pathlib.Path(__file__).resolve().parents[1]

STUBS = r"""
printed = {}
DEFAULT_CHAT_FRAME = { AddMessage = function(_, m) printed[#printed + 1] = m end }
SlashCmdList = {}
UISpecialFrames = {}
Enum = { FlightPathState = { Current = 0, Reachable = 1, Unreachable = 2 } }
INVSLOT_AMMO = 0
local secretSet = setmetatable({}, { __mode = "k" })
function Secret()
  local p = newproxy(true)
  local mt = getmetatable(p)
  local function boom() error("SECRET MISUSE") end
  for _, m in ipairs({"__add","__sub","__mul","__div","__lt","__le","__concat","__index","__len","__call","__unm","__pow","__eq"}) do mt[m] = boom end
  secretSet[p] = true
  return p
end
function issecretvalue(v) return secretSet[v] == true end
restricted = false
local function maybe(v) if restricted then return Secret() end return v end

now = 1000000
function time() return now end
function date(f, t) return os.date(f, t) end

local W = {}
function W:SetScript(n, f) self.scripts[n] = f end
function W:GetScript(n) return self.scripts[n] end
function W:RegisterEvent(e) end
function W:SetText(t) if issecretvalue(t) then error("secret text") end self.text = t end
function W:GetText() return self.text end
function W:Show() self.shown = true end
function W:Hide() self.shown = false end
function W:IsShown() return self.shown ~= false end
function W:SetShown(v) if issecretvalue(v) then error("secret shown") end self.shown = v and true or false end
function W:CreateTexture() return NewWidget() end
function W:CreateFontString() return NewWidget() end
function W:GetPoint() return "TOP", nil, "TOP", 0, -30 end
function NewWidget()
  return setmetatable({ scripts = {} }, { __index = function(t, k) return W[k] or function() end end })
end
eventFrames = {}
function CreateFrame(kind, name)
  local w = NewWidget()
  if name then _G[name] = w end
  eventFrames[#eventFrames + 1] = w
  return w
end
UIParent = NewWidget()
GameTooltip = NewWidget()
MerchantFrame = NewWidget()
MerchantFrame.shown = false

player = { xp = 1000, max = 5000, level = 16, money = 10000, ammo = 500, ammoID = 2512, usesAmmo = true }
function UnitXP() return maybe(player.xp) end
function UnitXPMax() return maybe(player.max) end
function UnitLevel() return maybe(player.level) end
function GetMoney() return maybe(player.money) end
rested = nil
function GetXPExhaustion() return maybe(rested) end
function UnitUsesAmmo() return maybe(player.usesAmmo) end
function GetInventoryItemCount(u, slot) assert(slot == INVSLOT_AMMO) return maybe(player.ammo) end
function GetInventoryItemID(u, slot) return maybe(player.ammoID) end

log = {}
complete = {}
C_QuestLog = {
  GetNumQuestLogEntries = function() return maybe(#log), maybe(#log) end,
  GetInfo = function(i) local q = log[i] if not q then return nil end
    return { title = maybe(q.title), questID = maybe(q.id), isHeader = maybe(q.header == true) } end,
  IsComplete = function(id) return maybe(complete[id] == true) end,
  GetTitleForQuestID = function(id) return nil end,
}

C_Map = {
  GetBestMapForUnit = function() return maybe(1429) end,
  GetMapInfo = function(id) if id == 1415 then return { mapType = 2 } end return { mapType = 3, parentMapID = 1415 } end,
}
knownNodes = {}
C_TaxiMap = { GetAllTaxiNodes = function(id) assert(id == 1415, "not the continent") return knownNodes end }

items = {
  [2318] = { name = "Light Leather", price = 15, quality = 1, class = 7, sub = "Leather" },
  [4865] = { name = "Ruined Pelt", price = 5, quality = 0, class = 15, sub = "Junk" },
  [2589] = { name = "Linen Cloth", price = 13, quality = 1, class = 7, sub = "Cloth" },
  [2447] = { name = "Peacebloom", price = 4, quality = 1, class = 7, sub = "Herb" },
}
uncached = {}
loadRequests = {}
C_Item = {
  GetItemInfoInstant = function(id) local i = items[id] if not i then return nil end
    return id, "Trade Goods", maybe(i.sub), "", 0, maybe(i.class), 0 end,
  RequestLoadItemDataByID = function(id) loadRequests[#loadRequests + 1] = id end,
  GetItemInfo = function(id) local i = items[id] if not i or uncached[id] then return nil end
    return i.name, "link", maybe(i.quality), 1, 1, "Trade Goods", i.sub, 20, "", 0, maybe(i.price), i.class, 0, 0, 0, nil, false, "" end,
}
function Link(id, name) return "|cffffffff|Hitem:" .. id .. "::::::::17:::::|h[" .. (name or items[id].name) .. "]|h|r" end

skillList = {
  { name = "Professions", isHeader = true },
  { skillID = 393, name = "Skinning", rank = 80, maxRank = 150 },
  { skillID = 165, name = "Leatherworking", rank = 1, maxRank = 75 },
  { name = "Weapon Skills", isHeader = true },
  { skillID = 45, name = "Bows", rank = 78, maxRank = 85 },
  { name = "Armor Proficiencies", isHeader = true },
  { skillID = 413, name = "Mail", rank = 1, maxRank = 1 },
}
hiddenSkill = {}
local function SkillCopy(e) local t = {} for k, v in pairs(e) do t[k] = maybe(v) end t.isHeader = maybe(e.isHeader == true) return t end
C_SkillInfo = {
  GetNumSkillLines = function() return maybe(#skillList) end,
  GetSkillLineInfo = function(i) if hiddenSkill[i] or not skillList[i] then return nil end return SkillCopy(skillList[i]) end,
  GetSkillLineInfoByID = function(id) for _, e in ipairs(skillList) do if e.skillID == id then return SkillCopy(e) end end end,
}

playerClass = "HUNTER"
function UnitClass() return "Hunter", playerClass end
partyNames = {}
function UnitName(unit)
  if unit == "player" then return "Hero" end
  local i = unit:match("^party(%d)$")
  return i and partyNames[tonumber(i)] or nil
end
function IsInRaid() return false end
inInstance = false
function IsInInstance() return inInstance, inInstance and "party" or "none" end
spells = { [6991] = "Feed Pet", [5384] = "Feign Death", [1499] = "Freezing Trap", [13165] = "Aspect of the Hawk",
  [1243] = "Power Word: Fortitude", [2050] = "Lesser Heal", [133] = "Fireball", [8690] = "Hearthstone",
  [5487] = "Bear Form", [768] = "Cat Form" }
helpful = { [1243] = true, [2050] = true }
C_Spell = {
  GetSpellName = function(id) return spells[id] end,
  IsSpellHelpful = function(id) return maybe(helpful[id] == true) end,
}
forms = {}
activeForm = 0
function GetNumShapeshiftForms() return #forms end
function GetShapeshiftFormInfo(i) return 0, maybe(activeForm == i), true, forms[i] end
castN = 0
function Cast(id, target)
  castN = castN + 1
  local guid = "Cast-3-0-0-0-" .. id .. "-" .. castN
  Fire("UNIT_SPELLCAST_SENT", "player", target or "", guid, id)
  Fire("UNIT_SPELLCAST_SUCCEEDED", "player", guid, id)
end

function Fire(event, ...)
  for _, f in ipairs(eventFrames) do
    if f.scripts.OnEvent then f.scripts.OnEvent(f, event, ...) end
  end
end
function Tick()
  for _, f in ipairs(eventFrames) do
    if f.scripts.OnUpdate then f.scripts.OnUpdate(f, 1.5) end
  end
end
"""

fails = []


def check(name, cond):
    print(("PASS " if cond else "FAIL ") + name)
    if not cond:
        fails.append(name)


CORE = (ADDON / "Core.lua").read_text(encoding="utf-8")


def load(lua):
    """Load Core.lua as the client would after login or /reload (new frames, same saved table)."""
    lua.execute("eventFrames = {}")
    chunk = lua.eval("function(src) return assert(loadstring(src, 'Core.lua')) end")(CORE)
    chunk("GrindMatrix", lua.table())
    lua.execute('Fire("ADDON_LOADED", "GrindMatrix")')
    return lua.globals().GrindMatrix


def errors(lua):
    return [str(m) for m in lua.eval("printed").values() if "error" in str(m)]


lua = lua51.LuaRuntime(unpack_returned_tuples=True)
lua.execute(STUBS)
g = lua.globals()
ns = load(lua)
lua.execute('log = { { title = "Zone header", id = 1, header = true }, { title = "Kobold Camp Cleanup", id = 101 } }')
lua.execute('Fire("PLAYER_ENTERING_WORLD", true, false)')
s = ns.Session()
check("session starts at login", s is not None and s.start == 1000000 and s.startLevel == 16)
check("summary bar shows", "Session" in (g.GrindMatrixBar.text.text or ""))

# XP and level roll over.
lua.execute('player.xp = 1600; Fire("PLAYER_XP_UPDATE", "player")')
check("XP gain counted", s.xp == 600)
lua.execute('player.xp = 200; player.max = 6000; Fire("PLAYER_XP_UPDATE", "player")')
check("roll over into the next level counted", s.xp == 600 + (5000 - 1600) + 200)
lua.execute('player.level = 17; Fire("PLAYER_LEVEL_UP", 17, 0, 0, 0, 0, 0, 0, 0, 0); Fire("PLAYER_XP_UPDATE", "player")')
check("level up counted once, no extra XP", s.levels == 1 and s.endLevel == 17 and s.xp == 4200)

# Ammo.
lua.execute('player.ammo = 480; Tick()')
check("ammo fired counted", s.ammo == 20)
lua.execute('player.ammo = 1480; Tick()')
check("buying ammo is not counted", s.ammo == 20)
lua.execute('restricted = true; player.ammo = 1470; Tick(); restricted = false')
check("secret ammo count is skipped", s.ammo == 20)
lua.execute('Tick()')
check("shots counted once readable again", s.ammo == 30)
lua.execute('MerchantFrame.shown = true; player.ammo = 1270; Tick(); MerchantFrame.shown = false')
check("selling ammo at a vendor is not counted", s.ammo == 30)
lua.execute('player.ammoID = 2516; player.ammo = 200; Tick()')
check("swapping ammo type is not counted", s.ammo == 30)
lua.execute('player.ammo = 190; Fire("UNIT_INVENTORY_CHANGED", "player")')
check("inventory event samples ammo", s.ammo == 40)

# Money (ammo purchase above spent nothing because money is stubbed separately).
lua.execute('player.money = 15000; Fire("PLAYER_MONEY")')
lua.execute('player.money = 12000; Fire("PLAYER_MONEY")')
check("money earned and spent", s.earned == 5000 and s.spent == 3000)

# Quests.
lua.execute('complete[101] = true; Fire("QUEST_LOG_UPDATE"); Tick()')
check("objective completion recorded with title", s.completed[1] is not None
      and s.completed[1].title == "Kobold Camp Cleanup")
lua.execute('Fire("QUEST_ACCEPTED", 102); log[3] = { title = "Deliver the Note", id = 102 }; complete[102] = true; Tick()')
check("quest that is complete on accept is not an objective completion", len(list(s.completed.values())) == 1)
lua.execute('log[2] = nil; Fire("QUEST_TURNED_IN", 101, 450, 300)')
t = s.turnedIn[1]
check("turn in recorded with cached title, XP and money", t.title == "Kobold Camp Cleanup" and t.xp == 450 and t.money == 300)
check("quest XP and money tallied", s.questXP == 450 and s.questMoney == 300 and s.accepted == 1)
lua.execute('restricted = true; Fire("QUEST_TURNED_IN", Secret(), Secret(), Secret()); restricted = false')
check("secret turn in payload does not raise", not errors(lua) and len(list(s.turnedIn.values())) == 2)

# Kills from the XP chat line.
lua.execute('Fire("CHAT_MSG_COMBAT_XP_GAIN", "Kobold Vermin dies, you gain 45 experience. (+45 exp Rested bonus)")')
lua.execute('Fire("CHAT_MSG_COMBAT_XP_GAIN", "Kobold Vermin dies, you gain 40 experience.")')
lua.execute('Fire("CHAT_MSG_COMBAT_XP_GAIN", "You gain 450 experience.")')
lua.execute('Fire("CHAT_MSG_COMBAT_XP_GAIN", Secret())')
check("kills parsed, quest XP line and secret text ignored",
      s.kills == 2 and s.killXP == 85 and s.killNames["Kobold Vermin"] == 2)
# Kills to level. So far: 4200 XP, 450 of it from quests, 2 kills, 200 of 6000 into the level.
ktl = ns.KillsToLevel(s)
check("kills to level from non quest XP per kill", ktl is not None and ktl[0] == 4 and abs(ktl[1] - 1875) < 1e-6)
check("kills to level in the bar", "Kills to lvl|r |cff33ff66~4|r" in ns.SummaryText(s))
check("kills to level on the Now tab", any(l.left == "Kills to level" and l.right.startswith("about 4") and "1,875 XP a kill" in l.right
                                           for l in ns.BuildLines("Now", s, True).values()))
check("kills card says how many more", ns.Cards(s, True)[4].sub == "about 4 more to level"
      and "to level" not in ns.Cards(s, False)[4].sub)
fresh_session = lua.eval('GrindMatrix.NewSessionTable()')
check("no estimate before the first kill", ns.KillsToLevel(fresh_session) is None
      and "Kills to lvl" not in ns.SummaryText(fresh_session)
      and any(l.left == "Kills to level" and l.right == "after the first kill" for l in ns.BuildLines("Now", fresh_session, True).values())
      and "to level" not in ns.Cards(fresh_session, True)[4].sub)
only_quests = lua.eval('(function() local t = GrindMatrix.NewSessionTable(); t.kills, t.killXP, t.xp, t.questXP = 2, 100, 300, 300; return t end)()')
check("falls back to the chat line XP when the bar only shows quest XP", ns.KillsToLevel(only_quests)[0] == 116)
nearly = lua.eval('(function() local t = GrindMatrix.NewSessionTable(); t.kills, t.xp = 1, 90000; return t end)()')
check("never less than one kill", ns.KillsToLevel(nearly)[0] == 1)
lua.execute('restricted = true')
check("secret XP gives no estimate", ns.KillsToLevel(s) is None)
lua.execute('restricted = false; player.max = 0')
check("level cap gives no estimate", ns.KillsToLevel(s) is None)
lua.execute('player.max = 6000')
check("client format string becomes a pattern",
      ns.PatternFrom("%s dies, you gain %d experience.") == "^(.+) dies, you gain (%d+) experience%.")

# Loot, materials and crafting.
lua.execute('Fire("CHAT_MSG_LOOT", "You receive loot: " .. Link(2318) .. "x3.")')
check("stacked loot counted with value and material",
      s.loot.count == 3 and s.loot.value == 45 and s.loot.mats["Leather"] == 3
      and s.loot["items"]["Light Leather"].count == 3)
lua.execute('Fire("CHAT_MSG_LOOT", "You receive loot: " .. Link(4865) .. ".")')
check("grey junk valued, not a material",
      s.loot.count == 4 and s.loot.value == 50 and s.loot.junk == 5 and s.loot.mats["Junk"] is None)
lua.execute('uncached[2589] = true; Fire("CHAT_MSG_LOOT", "You receive loot: " .. Link(2589) .. "x2.")')
check("uncached item waits for a price", s.loot.value == 50 and ns.PendingCount() == 1 and s.loot.mats["Cloth"] == 2)
check("uncached item is asked for and kept on the session",
      lua.eval("loadRequests[#loadRequests]") == 2589 and s.loot.unpriced["Linen Cloth"] == 2)
# 1.2.3: item events for other items must not use up the wait (they used to, 60 of them lost the price).
lua.execute('for i = 1, 200 do Fire("GET_ITEM_INFO_RECEIVED", 2318, true) end')
check("other items' events do not use up the wait", ns.PendingCount() == 1)
lua.execute('uncached[2589] = nil; Fire("GET_ITEM_INFO_RECEIVED", 2318, true)')
check("another item's event does not price it", s.loot.value == 50 and ns.PendingCount() == 1)
lua.execute('uncached[2589] = true; Tick(); Tick(); uncached[2589] = nil; Fire("GET_ITEM_INFO_RECEIVED", 2589, true)')
check("price applied once the item is cached", s.loot.value == 76 and ns.PendingCount() == 0)
check("priced item leaves the session's waiting list", s.loot.unpriced["Linen Cloth"] is None)
lua.execute('Fire("CHAT_MSG_LOOT", "Bob receives loot: " .. Link(2447) .. ".")')
lua.execute('Fire("CHAT_MSG_LOOT", "You receive item: " .. Link(2447) .. ".")')
lua.execute('Fire("CHAT_MSG_LOOT", Secret())')
check("other players, pushed items and secret text ignored", s.loot.count == 6 and not errors(lua))
lua.execute('Fire("CHAT_MSG_LOOT", "You create: " .. Link(9001, "Light Armor Kit") .. "."); '
            'Fire("CHAT_MSG_LOOT", "You create: " .. Link(9001, "Light Armor Kit") .. "x2.")')
check("crafted items counted, not as loot",
      s.crafted.count == 3 and s.crafted["items"]["Light Armor Kit"] == 3 and s.loot.count == 6)
check("multi pattern matches the stack count",
      ns.PatternFrom("You receive loot: %sx%d.") == "^You receive loot: (.+)x(%d+)%.")

# Skills: every profession and weapon skill, collapsed headers included.
check("skills baselined at login", s.skills[393].start == 80 and s.skills[45].start == 78 and ns.SkillGains(s) == 0)
lua.execute('skillList[2].rank = 83; Fire("CHAT_MSG_SKILL", "Your skill in Skinning has increased to 83."); Tick()')
check("profession skill up counted", ns.SkillGains(s) == 3 and s.skills[393].rank == 83)
lua.execute('hiddenSkill[5] = true; skillList[5].rank = 80; Fire("SKILL_LINES_CHANGED"); Tick()')
check("skill under a collapsed header still read by ID", s.skills[45].rank == 80 and ns.SkillGains(s) == 5)
lua.execute('hiddenSkill[5] = nil')
skill_lines = [(l.left, l.right, l.kind) for l in ns.BuildLines("Skills", s, True).values()]
check("Skills tab groups by the client's headers with bars",
      any("PROFESSIONS" in x[0] and x[2] == "header" for x in skill_lines)
      and any(x[0] == "   Skinning" and x[1].startswith("83 / 150") and "+3" in x[1] and x[2] == "bar" for x in skill_lines)
      and any("WEAPON SKILLS" in x[0] for x in skill_lines))
check("max rank 1 skills left out", not any("Mail" in x[0] for x in skill_lines))
loot_lines = [(l.left, l.right) for l in ns.BuildLines("Loot", s, True).values()]
check("Loot tab lists materials, crafted and top items",
      any(x[0] == "   Leather" and x[1] == "x3" for x in loot_lines)
      and any("Light Armor Kit" in x[0] for x in loot_lines)
      and any("Light Leather" in x[0] for x in loot_lines))

# Class quirks, casts and helping others.
check("session remembers the class", s["class"] == "HUNTER")
lua.execute('Cast(6991); Cast(6991); Cast(5384); Cast(1499); Cast(13165); Cast(8690); Cast(133)')
check("hunter quirks counted", s.quirks["Pets fed"] == 2 and s.quirks["Feign Deaths"] == 1
      and s.quirks["Traps set"] == 1 and s.quirks["Aspect swaps"] == 1 and s.quirks["Hearthstones"] == 1)
check("every cast counted for the top list", s.casts["Feed Pet"] == 2 and s.casts["Fireball"] == 1)
lua.execute('Fire("UNIT_SPELLCAST_SUCCEEDED", "party1", "x", 6991); Fire("UNIT_SPELLCAST_SUCCEEDED", "player", Secret(), Secret())')
check("other units and secret casts ignored", s.casts["Feed Pet"] == 2 and not errors(lua))
lua.execute('spells[836] = "LOGINEFFECT"; Cast(836)')
check("the client's own login cast is not counted", s.casts["LOGINEFFECT"] is None)
lua.execute('Cast(1243, "Randompally"); Cast(1243, "Randompally"); Cast(2050, "Otherguy-Stormrage"); Cast(2050, "Otherguy"); Cast(133, "Hogger")')
h = s.helped
check("helpful casts on strangers counted, people unique, harmful ignored",
      h.strangers == 4 and h.people == 2 and h.spells["Power Word: Fortitude"] == 2)
lua.execute('partyNames[1] = "Buddy"; Cast(1243, "Buddy"); inInstance = true; Cast(2050, "Buddy"); Cast(1243, "Hero"); inInstance = false')
check("group buffs split outside and inside dungeons, self casts ignored",
      h.groupOutside == 1 and h.groupInside == 1 and h.strangers == 4)
# A form change in the first seconds after login is the client catching up (a paladin's aura).
lua.execute('forms = { 5487, 768 }; activeForm = 1; Fire("UPDATE_SHAPESHIFT_FORM")')
check("form reported right after login is not a shapeshift", s.shifts == 0 and s.forms["Bear Form"] is None)
lua.execute('activeForm = 0; Fire("UPDATE_SHAPESHIFT_FORM"); now = now + 11')
lua.execute('forms = { 5487, 768 }; activeForm = 1; Fire("UPDATE_SHAPESHIFT_FORM"); activeForm = 2; Fire("UPDATE_SHAPESHIFT_FORM"); '
            'Fire("UPDATE_SHAPESHIFT_FORM"); activeForm = 0; Fire("UPDATE_SHAPESHIFT_FORM"); activeForm = 1; Fire("UPDATE_SHAPESHIFT_FORM")')
check("shapeshifts counted per form, leaving a form not counted",
      s.shifts == 3 and s.forms["Bear Form"] == 2 and s.forms["Cat Form"] == 1)
class_lines = [(l.left, l.right) for l in ns.BuildLines("Class", s, True).values()]
check("Class tab shows quirks, forms, samaritan and top casts",
      any("HUNTER QUIRKS" in x[0] for x in class_lines)
      and any(x[0] == "   Pets fed" and x[1] == "2" for x in class_lines)
      and any(x[0] == "   Bear Form" and x[1] == "x2" for x in class_lines)
      and any(x[0] == "Strangers helped in the wild" and x[1].startswith("2") for x in class_lines)
      and any("MOST CAST SPELLS" in x[0] for x in class_lines))
lua.execute('playerClass = "DRUID"')
druid = lua.eval('(function() local t = GrindMatrix.NewSessionTable(); t.class = "DRUID"; return t end)()')
druid_lines = [l.left for l in ns.BuildLines("Class", druid, True).values()]
check("other classes get their own quirks", any("DRUID QUIRKS" in x for x in druid_lines) and "   Innervates" in druid_lines)
lua.execute('playerClass = "HUNTER"')

# Deaths and flight paths.
lua.execute('Fire("PLAYER_DEAD")')
check("death counted", s.deaths == 1)
lua.execute('knownNodes = { { name = "Stormwind, Elwynn", state = 0 }, { name = "Lakeshire, Redridge", state = 2 } }; Fire("TAXIMAP_OPENED", 0)')
check("first flight map only remembers known paths", len(list(s.flights.values())) == 0)
lua.execute('knownNodes = { { name = "Stormwind, Elwynn", state = 1 }, { name = "Sentinel Hill, Westfall", state = 0 }, { name = "Lakeshire, Redridge", state = 2 } }; Fire("TAXIMAP_OPENED", 0)')
check("new flight path learned, unreachable ignored",
      len(list(s.flights.values())) == 1 and s.flights[1].name == "Sentinel Hill, Westfall")

# The old style flight map lists paths you have not learned as DISTANT. Only CURRENT and
# REACHABLE are yours, so learning one of the DISTANT ones later is a new path.
lua.execute('''knownNodes = {}
taxi = { { "Stormwind, Elwynn", "CURRENT" }, { "Sentinel Hill, Westfall", "REACHABLE" },
  { "Darkshire, Duskwood", "DISTANT" }, { "Booty Bay, Stranglethorn", "UNREACHABLE" }, { "Nowhere", "NONE" } }
function NumTaxiNodes() return #taxi end
function TaxiNodeName(i) return taxi[i][1] end
function TaxiNodeGetType(i) return taxi[i][2] end
GrindMatrixDB.flightKnown = {}
Fire("TAXIMAP_OPENED", 0)''')
known = lua.eval('GrindMatrixDB.flightKnown["1415"]')
check("flight map: only CURRENT and REACHABLE count as known",
      sorted(known.keys()) == ["Sentinel Hill, Westfall", "Stormwind, Elwynn"] and len(list(s.flights.values())) == 1)
lua.execute('taxi[3][2] = "REACHABLE"; Fire("TAXIMAP_OPENED", 0)')
check("a DISTANT path that becomes REACHABLE is a new flight path",
      len(list(s.flights.values())) == 2 and s.flights[1].name == "Darkshire, Duskwood")
lua.execute('NumTaxiNodes, TaxiNodeName, TaxiNodeGetType = nil, nil, nil')

# Rates.
check("no rate before two minutes", ns.Rate(s.xp, 60) is None)
lua.execute('now = now + 1789')   # 11 seconds already went by in the form test: 1800 in all
check("XP per hour", abs(ns.Rate(s.xp, ns.Elapsed(s, True)) - s.xp * 2) < 1e-6)
ttl = ns.TimeToLevel(s)
check("time to level from current rate", ttl is not None and abs(ttl - (6000 - 200) / (s.xp * 2) * 3600) < 1e-6)

# Panel.
lua.execute('SlashCmdList.GRINDMATRIX("")')
check("/grind opens the window", g.GrindMatrixPanel.shown is True)
now_lines = [l.left for l in ns.BuildLines("Now", s, True).values()]
check("Now tab lists the totals", "XP gained" in now_lines and "Ammo fired" in now_lines and "Time to level at this rate" in now_lines)
quest_lines = [l.left for l in ns.BuildLines("Quests", s, True).values()]
check("Quests tab lists turn ins", any("Kobold Camp Cleanup" in x for x in quest_lines))
kill_lines = [(l.left, l.right) for l in ns.BuildLines("Kills", s, True).values()]
check("Kills tab lists counts", ("   Kobold Vermin", "x2") in kill_lines)
lua.execute('SlashCmdList.GRINDMATRIX("")')
cards = ns.Cards(s, True)
check("four cards with XP rate first", len(list(cards.values())) == 4 and cards[1].label == "XP / HOUR"
      and cards[1].value == ns.Commas(s.xp * 2))
for tab in ["Now", "Quests", "Kills", "Loot", "Skills", "Class", "Bests", "History"]:
    ns.tab = tab
    lua.execute("GrindMatrix.Refresh(); Tick()")
check("every tab renders in the window without errors", not errors(lua))
lua.execute('SlashCmdList.GRINDMATRIX("loot")')
check("/grind loot opens the Loot tab", ns.tab == "Loot" and g.GrindMatrixPanel.shown is True)
ns.tab = "Now"
lua.execute('SlashCmdList.GRINDMATRIX("")')
check("/grind again closes it", g.GrindMatrixPanel.shown is False)

# Reload keeps the session.
xp_before = s.xp
ns = load(lua)
lua.execute('Fire("PLAYER_ENTERING_WORLD", false, true)')
s2 = ns.Session()
check("/reload keeps the running session", s2.start == 1000000 and s2.xp == xp_before)
lua.execute('player.xp = 300; Fire("PLAYER_XP_UPDATE", "player")')
check("tracking continues after reload", s2.xp == xp_before + 100)
check("no errors so far", not errors(lua))

# A fresh login archives it (more than the 15 minutes a relog may take).
lua.execute('now = now + 901')
ns = load(lua)
lua.execute('Fire("PLAYER_ENTERING_WORLD", true, false)')
hist = ns.History()
check("login archives the last session", len(list(hist.values())) == 1 and hist[1].xp == xp_before + 100)
check("new session is empty", ns.Session().xp == 0 and ns.Session().start == g.now)

# Flight paths saved by the old rule (every listed node counted as known) are dropped once.
lua.execute('GrindMatrixDB.flightRule = nil; GrindMatrixDB.flightKnown = { ["1415"] = { ["Booty Bay, Stranglethorn"] = true } }')
ns = load(lua)
lua.execute('Fire("PLAYER_ENTERING_WORLD", false, true)')
check("flight paths kept by the old rule are dropped",
      lua.eval('next(GrindMatrixDB.flightKnown) == nil and GrindMatrixDB.flightRule == 2'))
ns = load(lua)
lua.execute('Fire("PLAYER_ENTERING_WORLD", false, true); GrindMatrixDB.flightKnown["1415"] = { ["Stormwind, Elwynn"] = true }')
ns = load(lua)
lua.execute('Fire("PLAYER_ENTERING_WORLD", false, true)')
check("flight paths kept by the current rule survive a reload",
      lua.eval('GrindMatrixDB.flightKnown["1415"]["Stormwind, Elwynn"] == true'))

# Personal records and the compare against last session.
recs = {r.label: r for r in ns.Records().values()}
check("records come from past sessions",
      recs["Most kills"].best == 2 and recs["Most loot value"].best == 76 and recs["Most skill ups"].best == 5
      and recs["Best XP per hour (15 min or more)"].best is not None)
check("empty session is not a new record", not recs["Most kills"].isNew)
lua.execute('GrindMatrix.Session().kills = 3')
recs = {r.label: r for r in ns.Records().values()}
check("beating a record flags NEW", recs["Most kills"].isNew)
best_lines = [(l.left, l.right) for l in ns.BuildLines("Bests", ns.Session(), True).values()]
check("Bests tab shows NEW", any("NEW" in x[1] for x in best_lines))
lua.execute('GrindMatrix.Session().kills = 0; now = now + 600')
lua.execute('GrindMatrix.Session().xp = 1')
cards = ns.Cards(ns.Session(), True)
check("XP card compares with the last session", "vs last" in cards[1].sub)

# Sessions saved by 1.0.0 have no loot or skills; they still load and show.
lua.execute('table.insert(GrindMatrixDB.history, { start = 1, last = 4000, xp = 5, levels = 0, ammo = 0, kills = 9, '
            'deaths = 0, earned = 0, spent = 0, questXP = 0, killXP = 0, questMoney = 0, accepted = 0, '
            'killNames = {}, completed = {}, turnedIn = {}, flights = {} })')
ns = load(lua)
lua.execute('Fire("PLAYER_ENTERING_WORLD", false, true)')
old = ns.History()[len(list(ns.History().values()))]
check("old session gets the new fields", old.loot.count == 0 and old.crafted.count == 0)
ns.BuildLines("History", ns.Session(), True)
ns.BuildLines("Loot", old, False)
ns.Records()
check("old session shows without errors", not errors(lua))
lua.execute('table.remove(GrindMatrixDB.history); GrindMatrix.Session().xp = 0')

# History tab and opening a past session.
lua.execute('SlashCmdList.GRINDMATRIX("history")')
check("/grind history opens on History", ns.tab == "History" and g.GrindMatrixPanel.shown is True)
hl = ns.BuildLines("History", ns.Session(), True)
hl[2].onClick()
check("clicking a past session opens it", ns.viewing == 1 and ns.tab == "Now")
lua.execute("GrindMatrix.Refresh()")
past_lines = [l.left for l in ns.BuildLines("Now", hist[1], False).values()]
check("past view has a back link", "Past session" in past_lines[0])
check("refresh with a past session has no errors", not errors(lua))

# Empty sessions are not archived, history is capped at 20.
lua.execute('SlashCmdList.GRINDMATRIX("new")')
check("empty session not archived", len(list(ns.History().values())) == 1)
for i in range(25):
    lua.execute('GrindMatrix.Session().xp = 10; SlashCmdList.GRINDMATRIX("new")')
check("history keeps 20", len(list(ns.History().values())) == 20)
lua.execute('SlashCmdList.GRINDMATRIX("clear")')
check("clear needs yes", len(list(ns.History().values())) == 20)
lua.execute('SlashCmdList.GRINDMATRIX("clear yes")')
check("clear yes empties history", len(list(ns.History().values())) == 0)

# Everything secret: nothing raises, nothing counted.
s3 = ns.Session()
lua.execute('printed = {}; restricted = true; player.xp = 5000; player.ammo = 1; player.money = 1')
lua.execute('Tick(); Fire("PLAYER_XP_UPDATE", "player"); Fire("PLAYER_MONEY"); Fire("PLAYER_LEVEL_UP", Secret()); Fire("TAXIMAP_OPENED", 0); Fire("QUEST_LOG_UPDATE"); Tick(); SlashCmdList.GRINDMATRIX("")')
check("secret values do not raise", not errors(lua))
check("secret values are not counted", s3.xp == 0 and s3.ammo == 0 and s3.earned == 0 and s3.spent == 0)
lua.execute("restricted = false")

# XP not loaded at login: no fake gain.
lua2 = lua51.LuaRuntime(unpack_returned_tuples=True)
lua2.execute(STUBS)
lua2.execute("player.max = 0; player.xp = 0")
ns2 = load(lua2)
lua2.execute('Fire("PLAYER_ENTERING_WORLD", true, false); player.max = 5000; player.xp = 2500; Tick()')
check("late XP load is not counted as gained", ns2.Session().xp == 0)

text = CORE + (ADDON / "GrindMatrix.toc").read_text(encoding="utf-8")
check("no em or en dashes", chr(0x2014) not in text and chr(0x2013) not in text)

# Loot pricing across a /reload, in its own client so the session above is not disturbed.
lua = lua51.LuaRuntime(unpack_returned_tuples=True)
lua.execute(STUBS)
ns = load(lua)
lua.execute('restricted = false; Fire("PLAYER_ENTERING_WORLD", true, false)')
s = ns.Session()
# A /reload drops the in-memory list. It comes back from the session and is priced by the tick.
lua.execute('uncached[2447] = true; Fire("CHAT_MSG_LOOT", "You receive loot: " .. Link(2447) .. "x3.")')
check("uncached item waits (reload run)", ns.PendingCount() == 1 and s.loot.value == 0)
ns = load(lua)
lua.execute('Fire("PLAYER_ENTERING_WORLD", false, true)')
s = ns.Session()
check("waiting item survives a reload", ns.PendingCount() == 1 and s.loot.unpriced["Peacebloom"] == 3)
lua.execute('uncached[2447] = nil; Tick()')
check("restored item priced by the tick", s.loot.value == 12 and ns.PendingCount() == 0)
lua.execute('Fire("PLAYER_ENTERING_WORLD", false, false)')
check("a zone change does not queue it twice", ns.PendingCount() == 0)
# Only the tick counts a try, and after 60 of them the entry is dropped from memory but kept on the session.
lua.execute('uncached[2447] = true; Fire("CHAT_MSG_LOOT", "You receive loot: " .. Link(2447) .. ".")')
lua.execute('for i = 1, 59 do Tick() end')
check("still waiting after 59 ticks", ns.PendingCount() == 1)
lua.execute('Tick()')
check("dropped from memory after 60 ticks, kept for next login",
      ns.PendingCount() == 0 and s.loot.unpriced["Peacebloom"] == 1)
lua.execute('uncached[2447] = nil')
ns = load(lua)
lua.execute('Fire("PLAYER_ENTERING_WORLD", false, true); Tick()')
s = ns.Session()
check("priced at the next load", s.loot.value == 16 and ns.PendingCount() == 0)
check("no script errors in the reload run", errors(lua) == [])


def count(table):
    return len(list(table.values())) if table is not None else 0


def now_line(ns, s, left):
    for line in ns.BuildLines("Now", s, True).values():
        if line.left == left:
            return line.right
    return None


# 1.3.0, in its own client: recent rate, rested XP, time per level, a session that survives a relog.
lua = lua51.LuaRuntime(unpack_returned_tuples=True)
lua.execute(STUBS)
g = lua.globals()
lua.execute('player.max = 1000000')
ns = load(lua)
lua.execute('Fire("PLAYER_ENTERING_WORLD", true, false)')
s = ns.Session()
lua.execute('function Play(steps, xp) for i = 1, steps do now = now + 10; player.xp = player.xp + xp; Tick() end end')
check("no recent rate at the start", ns.RecentRate(s) is None and now_line(ns, s, "   over the last 10 minutes") == "after 2 minutes")
# 20 minutes at 3,600 XP an hour, then 10 minutes at 18,000 an hour.
lua.execute('Play(120, 10); Play(60, 50)')
check("session rate is the average", abs(ns.Rate(s.xp, ns.Elapsed(s, True)) - 8400) < 1e-6)
check("recent rate is the last 10 minutes only", abs(ns.RecentRate(s) - 18000) < 1e-6)
check("recent rate keeps only the samples it needs", 55 <= count(s.recent) <= 62)
check("recent rate on the Now tab", now_line(ns, s, "   over the last 10 minutes") == "18,000")
check("recent rate in the bar", "(8,400/h, now 18.0k/h)" in ns.SummaryText(s))
lua.execute('Play(60, 0)')
check("recent rate falls to nothing when you stop", ns.RecentRate(s) == 0)
past = lua.eval('(function() local t = GrindMatrix.NewSessionTable(); t.xp = 5; return t end)()')
check("a past session has no recent or rested line",
      not any(l.left in ("   over the last 10 minutes", "Rested XP") for l in ns.BuildLines("Now", past, False).values()))

# Rested XP.
check("no rested XP reads none", now_line(ns, s, "Rested XP") == "none")
lua.execute('rested = 250000')
check("rested XP shown with its share of a level", (now_line(ns, s, "Rested XP") or "").startswith("250,000")
      and "25% of a level" in now_line(ns, s, "Rested XP"))
lua.execute('restricted = true')
check("secret rested XP leaves the line out", ns.Rested() is None)
lua.execute('restricted = false; GetXPExhaustion = nil')
check("a client without the call leaves the line out", now_line(ns, s, "Rested XP") is None)

# Time per level. The test ticks are 10 seconds apart and a tick adds 5 at most: 240 ticks so far.
clock = ns.LevelTime()
check("level clock runs, first level marked as partly seen", clock.level == 16 and clock.played == 1200 and clock.partial is True)
check("time on this level on the Now tab", (now_line(ns, s, "   time on level 16") or "").startswith("20m 00s")
      and "since the addon began" in now_line(ns, s, "   time on level 16"))
lua.execute('player.level = 17; Fire("PLAYER_LEVEL_UP", 17)')
splits = ns.Splits()
check("level up files the level's time", count(splits) == 1 and splits[1].level == 16 and splits[1].seconds == 1200
      and splits[1].partial is True)
check("new level starts at zero, fully seen", ns.LevelTime().level == 17 and ns.LevelTime().played == 0
      and ns.LevelTime().partial is None)
lua.execute('player.level = 16; now = now + 1; Tick(); player.level = 17')
check("a client still reporting the old level does not undo it", ns.LevelTime().level == 17 and ns.LevelTime().played == 1)
lua.execute('for i = 1, 10 do now = now + 1; Tick() end')
lua.execute('player.level = 18; now = now + 1; Tick()')
splits = ns.Splits()
check("a level up with no event is still filed", count(splits) == 2 and splits[1].level == 17 and splits[1].seconds == 12
      and splits[1].partial is None and ns.LevelTime().level == 18)
lua.execute('player.level = 20; Fire("PLAYER_LEVEL_UP", 20)')
splits = ns.Splits()
check("two levels at once is marked as partly seen", splits[1].level == 18 and splits[1].partial is True
      and ns.LevelTime().level == 20)
check("last level's time on the Now tab", (now_line(ns, s, "   level 18 took") or "").startswith("0m 00s"))
best = [(l.left, l.right, l.kind) for l in ns.BuildLines("Bests", s, True).values()]
check("Bests tab lists time per level", any("TIME PER LEVEL" in x[0] for x in best)
      and any(x[0] == "   Level 17 to 18" and x[1] == "0m 12s" and x[2] == "bar" for x in best)
      and any(x[0] == "   Level 16 to 17" and "part" in x[1] for x in best))
lua.execute('restricted = true; Tick(); Fire("PLAYER_LEVEL_UP", Secret()); restricted = false')
check("secret level changes nothing", count(ns.Splits()) == 3 and ns.LevelTime().level == 20)
lua.execute('for l = 21, 90 do player.level = l; Fire("PLAYER_LEVEL_UP", l) end')
check("time per level keeps 60", count(ns.Splits()) == 60 and ns.Splits()[1].level == 89)

# A /reload keeps the level clock and the session.
lua.execute('now = now + 1; Tick()')
played_before = ns.LevelTime().played
ns = load(lua)
lua.execute('Fire("PLAYER_ENTERING_WORLD", false, true)')
s = ns.Session()
check("level clock survives a reload", ns.LevelTime().level == 90 and ns.LevelTime().played == played_before
      and count(ns.Splits()) == 60)

# A relog within 15 minutes carries the session on, and the time away is not play time.
lua.execute('Tick()')
start, xp_before, played = s.start, s.xp, ns.Elapsed(s, True)
lua.execute('now = now + 300')
ns = load(lua)
lua.execute('printed = {}; Fire("PLAYER_ENTERING_WORLD", true, false)')
s = ns.Session()
check("a quick relog carries the session on", s.start == start and s.xp == xp_before and count(ns.History()) == 0)
check("time logged out is not played time", s.away == 300 and ns.Elapsed(s, True) == played)
check("the recent rate does not span the gap", ns.RecentRate(s) is None and count(s.recent) <= 1)
check("the relog is announced", any("carrying on the session you left 5m 00s ago" in str(m) for m in lua.eval("printed").values()))
lua.execute('player.xp = player.xp + 100; Fire("PLAYER_XP_UPDATE", "player")')
check("tracking continues after the relog", s.xp == xp_before + 100)

# Longer than that, and the login starts a new session.
lua.execute('Tick(); now = now + 901')
ns = load(lua)
lua.execute('Fire("PLAYER_ENTERING_WORLD", true, false)')
hist = ns.History()
check("a late login starts a new session", ns.Session().start == g.now and count(hist) == 1 and hist[1].xp == xp_before + 100)
check("the archived session keeps its time away and drops its samples", hist[1].away == 300 and hist[1].recent is None
      and ns.Elapsed(hist[1], False) == played)

# /grind resume sets the window, and 0 is the old behaviour.
lua.execute('SlashCmdList.GRINDMATRIX("resume 0"); GrindMatrix.Session().xp = 10; Tick(); now = now + 5')
ns = load(lua)
lua.execute('Fire("PLAYER_ENTERING_WORLD", true, false)')
check("resume 0: every login starts fresh", ns.Session().xp == 0 and count(ns.History()) == 2)
lua.execute('SlashCmdList.GRINDMATRIX("resume 30")')
check("resume 30 is saved", lua.eval("GrindMatrixDB.resumeMinutes") == 30)
lua.execute('SlashCmdList.GRINDMATRIX("resume soon"); SlashCmdList.GRINDMATRIX("resume 999"); SlashCmdList.GRINDMATRIX("resume")')
check("bad resume values are refused", lua.eval("GrindMatrixDB.resumeMinutes") == 30)
lua.execute('GrindMatrix.Session().xp = 10; Tick(); now = now + 1700')
ns = load(lua)
lua.execute('Fire("PLAYER_ENTERING_WORLD", true, false)')
check("resume 30: a login 28 minutes later carries on", ns.Session().xp == 10 and ns.Session().away == 1700)
lua.execute('GrindMatrixDB.resumeMinutes = nil')
ns = load(lua)
lua.execute('Fire("PLAYER_ENTERING_WORLD", false, true)')
check("a missing setting gets the 15 minute default", lua.eval("GrindMatrixDB.resumeMinutes") == 15)
check("no script errors in the 1.3.0 run", errors(lua) == [])

print("ALL PASS" if not fails else f"{len(fails)} FAILED")
sys.exit(1 if fails else 0)

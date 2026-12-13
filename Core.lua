-- Grind Matrix for WoW: Forever (interface 16001). MIT License, see LICENSE.
-- Tracks one play session (since login, or since /grind new): XP and XP per
-- hour, time to level, kills to level, levels, quests completed and turned in, ammo fired,
-- kills, money, loot and its vendor value, materials by type, crafted items,
-- skill ups in every profession and weapon skill, deaths and flight paths.
-- Keeps the last 20 sessions and personal records across them.
-- Every value read from the client goes through Plain(), so a secret value is
-- treated as missing and is never compared or added up.
--
-- Also: the XP rate over the last 10 minutes, beside the session average. A
-- session that carries on when you log back in within /grind resume minutes
-- (15 unless changed; time logged out is not counted as played). The time each
-- level took, from the addon's own clock, kept per character. Rested XP, from
-- GetXPExhaustion, the call Forever's own XP bar makes
-- (Blizzard_StatusTrackingBar/Shared/ExpBar.lua, Gethe/wow-ui-source branch forever).

local NS = {}
GrindMatrix = NS

local HISTORY_MAX = 20
local TICK_SECONDS = 1
local MIN_RATE_SECONDS = 120
local BEST_RATE_SECONDS = 900
local RECENT_SECONDS = 600      -- the window of the recent XP rate
local RECENT_STEP = 10          -- seconds between the samples it is made from
local RESUME_MINUTES = 15       -- a login this soon after the last logout carries the session on
local CLOCK_GAP = 5             -- the most one tick adds to the level clock
local SPLITS_MAX = 60
local ROWS = 16
local ROW_HEIGHT = 18
local PANEL_WIDTH = 580
local PANEL_HEIGHT = 524
local HEADER_HEIGHT = 58
local INNER = PANEL_WIDTH - 28
local TABS = { "Now", "Quests", "Kills", "Loot", "Skills", "Class", "Bests", "History" }
local FONT = "Fonts\\ARIALN.TTF"

-- Matrix palette.
local C = {
	white = "|cffe8ffe8",
	bright = "|cffb8ffc8",
	green = "|cff33ff66",
	mid = "|cff22bb4c",
	dim = "|cff1a7a36",
}
local RGB = {
	bright = { 0.72, 1, 0.78 },
	green = { 0.2, 1, 0.4 },
	mid = { 0.13, 0.73, 0.3 },
	dim = { 0.1, 0.48, 0.21 },
}

local function IsSecret(value)
	return issecretvalue ~= nil and issecretvalue(value) or false
end

local function Plain(value)
	if value == nil or IsSecret(value) then
		return nil
	end
	return value
end

local function Call(fn, ...)
	if type(fn) ~= "function" then
		return nil
	end
	local ok, a, b, c = pcall(fn, ...)
	if not ok then
		return nil
	end
	return a, b, c
end

-- Every return value, for functions with long return lists (GetItemInfo).
local function CallAll(fn, ...)
	if type(fn) ~= "function" then
		return nil
	end
	local result = { pcall(fn, ...) }
	if not result[1] then
		return nil
	end
	table.remove(result, 1)
	return result
end

local function Num(value)
	value = Plain(value)
	if type(value) == "number" then
		return value
	end
	return nil
end

local function Str(value)
	value = Plain(value)
	if type(value) == "string" and value ~= "" then
		return value
	end
	return nil
end

local function Print(message)
	if DEFAULT_CHAT_FRAME then
		DEFAULT_CHAT_FRAME:AddMessage(C.green .. "Grind Matrix:|r " .. message)
	end
end

local errorsSeen = {}
local function Safe(label, fn, ...)
	local ok, err = pcall(fn, ...)
	if not ok and not errorsSeen[label] then
		errorsSeen[label] = true
		Print(label .. " error: " .. tostring(err))
	end
end

local function Now()
	return Call(time) or 0
end

-- Formatting ------------------------------------------------------------------

function NS.Commas(n)
	n = math.floor((n or 0) + 0.5)
	local sign = n < 0 and "-" or ""
	local s = tostring(math.abs(n))
	local out = s:reverse():gsub("(%d%d%d)", "%1,"):reverse()
	if out:sub(1, 1) == "," then
		out = out:sub(2)
	end
	return sign .. out
end

function NS.Short(n)
	n = n or 0
	if math.abs(n) >= 1000000 then
		return string.format("%.1fm", n / 1000000)
	elseif math.abs(n) >= 10000 then
		return string.format("%.1fk", n / 1000)
	end
	return NS.Commas(n)
end

function NS.Duration(seconds)
	seconds = math.max(0, math.floor(seconds or 0))
	local h = math.floor(seconds / 3600)
	local m = math.floor((seconds % 3600) / 60)
	if h > 0 then
		return string.format("%dh %02dm", h, m)
	end
	return string.format("%dm %02ds", m, seconds % 60)
end

-- Bright digits, dim unit letters.
function NS.Money(copper)
	copper = math.floor(math.abs(copper or 0))
	local g = math.floor(copper / 10000)
	local s = math.floor((copper % 10000) / 100)
	local c = copper % 100
	local parts = {}
	if g > 0 then
		parts[#parts + 1] = C.bright .. g .. "|r" .. C.dim .. "g|r"
	end
	if s > 0 or g > 0 then
		parts[#parts + 1] = C.bright .. s .. "|r" .. C.dim .. "s|r"
	end
	parts[#parts + 1] = C.bright .. c .. "|r" .. C.dim .. "c|r"
	return table.concat(parts, " ")
end

function NS.SignedMoney(copper)
	copper = copper or 0
	if copper < 0 then
		return C.bright .. "-|r" .. NS.Money(copper)
	end
	return C.bright .. "+|r" .. NS.Money(copper)
end

local function Stamp(t)
	return Call(date, "%b %d %H:%M", t) or "?"
end

-- Saved data ------------------------------------------------------------------

local db
local base = {}
local questState = {}
local questTitles = {}
local questsDirty = true
local questsBaselined = false
local skillsDirty = true
local killPattern
local lootPatterns
local pending = {}

local function ReadLevel()
	return Num(Call(UnitLevel, "player"))
end

-- Fill in fields added after 1.0.0, so old saved sessions still display.
function NS.Normalize(s)
	s.killNames = s.killNames or {}
	s.completed = s.completed or {}
	s.turnedIn = s.turnedIn or {}
	s.flights = s.flights or {}
	s.loot = s.loot or {}
	s.loot.count = s.loot.count or 0
	s.loot.value = s.loot.value or 0
	s.loot.junk = s.loot.junk or 0
	s.loot.items = s.loot.items or {}
	s.loot.mats = s.loot.mats or {}
	s.crafted = s.crafted or {}
	s.crafted.count = s.crafted.count or 0
	s.crafted.items = s.crafted.items or {}
	s.skills = s.skills or {}
	s.casts = s.casts or {}
	s.quirks = s.quirks or {}
	s.forms = s.forms or {}
	s.shifts = s.shifts or 0
	s.helped = s.helped or {}
	s.helped.strangers = s.helped.strangers or 0
	s.helped.people = s.helped.people or 0
	s.helped.groupOutside = s.helped.groupOutside or 0
	s.helped.groupInside = s.helped.groupInside or 0
	s.helped.names = s.helped.names or {}
	s.helped.spells = s.helped.spells or {}
	return s
end

function NS.NewSessionTable()
	local level = ReadLevel()
	local t = Now()
	return NS.Normalize({
		start = t, last = t,
		startLevel = level, endLevel = level, levels = 0,
		xp = 0, questXP = 0, killXP = 0,
		ammo = 0, kills = 0, killNames = {},
		deaths = 0, earned = 0, spent = 0, questMoney = 0,
		accepted = 0, completed = {}, turnedIn = {}, flights = {},
	})
end

-- Bumped when the rule for db.flightKnown changes, so old names are dropped
-- and the next flight map seeds the list again.
local FLIGHT_RULE = 2

local function Defaults()
	db.history = db.history or {}
	if db.flightRule ~= FLIGHT_RULE then
		db.flightKnown, db.flightRule = {}, FLIGHT_RULE
	end
	db.flightKnown = db.flightKnown or {}
	db.bar = db.bar or { point = "TOP", x = 0, y = -30 }
	if db.locked == nil then
		db.locked = true
	end
	if db.barShown == nil then
		db.barShown = true
	end
	if type(db.resumeMinutes) ~= "number" then
		db.resumeMinutes = RESUME_MINUTES
	end
	if type(db.splits) ~= "table" then
		db.splits = {}
	end
	if db.current then
		NS.Normalize(db.current)
	end
	for _, past in ipairs(db.history) do
		NS.Normalize(past)
	end
end

function NS.SkillGains(s)
	local total = 0
	for _, skill in pairs(s.skills or {}) do
		if skill.rank and skill.start and skill.rank > skill.start then
			total = total + (skill.rank - skill.start)
		end
	end
	return total
end

function NS.HasActivity(s)
	return s.xp > 0 or s.ammo > 0 or s.kills > 0 or s.earned > 0 or s.spent > 0 or s.deaths > 0
		or #s.turnedIn > 0 or #s.completed > 0 or #s.flights > 0 or s.accepted > 0
		or s.loot.count > 0 or s.crafted.count > 0 or NS.SkillGains(s) > 0
		or s.shifts > 0 or next(s.casts) ~= nil
end

local function Session()
	return db and db.current
end
NS.Session = Session

function NS.History()
	return db and db.history or {}
end

-- Samplers --------------------------------------------------------------------

local function ReadAmmo()
	if Plain(Call(UnitUsesAmmo, "player")) ~= true then
		return nil, nil
	end
	local slot = Num(INVSLOT_AMMO)
	if not slot then
		return nil, nil
	end
	local count = Num(Call(GetInventoryItemCount, "player", slot))
	local id = Num(Call(GetInventoryItemID, "player", slot))
	return count, id
end

local function AtVendor()
	return MerchantFrame ~= nil and Plain(Call(MerchantFrame.IsShown, MerchantFrame)) == true
end

-- Read the current values without counting anything.
function NS.Baseline()
	base.xp = Num(Call(UnitXP, "player"))
	base.max = Num(Call(UnitXPMax, "player"))
	if not base.max or base.max <= 0 then
		-- XP not loaded yet: the first real reading becomes the baseline.
		base.xp, base.max = nil, nil
	end
	base.level = ReadLevel()
	base.money = Num(Call(GetMoney))
	base.ammoCount, base.ammoID = ReadAmmo()
	base.ready = true
end

function NS.SampleXP()
	local s = Session()
	local xp = Num(Call(UnitXP, "player"))
	local max = Num(Call(UnitXPMax, "player"))
	if not s or not xp or not max or max <= 0 then
		return
	end
	if base.xp then
		local gained = 0
		if xp > base.xp then
			gained = xp - base.xp
		elseif xp < base.xp and base.max then
			-- Rolled over into the next level.
			gained = base.max - base.xp + xp
		end
		s.xp = s.xp + gained
	end
	base.xp, base.max = xp, max
	local level = ReadLevel()
	if level then
		s.endLevel = level
	end
end

-- Time per level ---------------------------------------------------------------
-- The addon's own clock: db.levelTime counts the seconds you were logged in at
-- your level, across sessions, and a level up files that time in db.splits.
-- The first level it sees was already under way, so that one is marked partial.

local lastClock

-- A level above the clock's level was reached: file the level that ended.
local function LevelReached(level)
	local clock = db.levelTime
	if type(clock) == "table" and type(clock.level) == "number" and level > clock.level then
		table.insert(db.splits, 1, {
			level = clock.level, seconds = clock.played or 0, t = Now(),
			-- More than one level at once means some of it went by unwatched.
			partial = (clock.partial or level > clock.level + 1) and true or nil,
		})
		while #db.splits > SPLITS_MAX do
			table.remove(db.splits)
		end
		db.levelTime = { level = level, played = 0 }
	end
end

function NS.LevelClock()
	local t = Now()
	local dt = lastClock and math.min(math.max(0, t - lastClock), CLOCK_GAP) or 0
	lastClock = t
	local level = ReadLevel()
	if not level then
		return
	end
	local clock = db.levelTime
	if type(clock) ~= "table" or type(clock.level) ~= "number" then
		db.levelTime = { level = level, played = 0, partial = true }
		return
	end
	clock.played = (clock.played or 0) + dt
	-- A level up the event did not report (or reported late). A lower level is
	-- the client lagging behind the event, and is left alone.
	if level > clock.level then
		LevelReached(level)
	end
end

function NS.Splits()
	return db and db.splits or {}
end

function NS.LevelTime()
	return db and db.levelTime or nil
end

function NS.OnLevelUp(level)
	local s = Session()
	level = Num(level) or ReadLevel()
	if not s or not level then
		return
	end
	if base.level and level > base.level then
		s.levels = s.levels + (level - base.level)
	end
	base.level = level
	s.endLevel = level
	LevelReached(level)
end

-- Rested XP, or nil when the client has no such call or hides the number.
function NS.Rested()
	if type(GetXPExhaustion) ~= "function" then
		return nil
	end
	local ok, value = pcall(GetXPExhaustion)
	if not ok or IsSecret(value) then
		return nil
	end
	return type(value) == "number" and value or 0
end

-- Recent rate -------------------------------------------------------------------
-- A sample of the session's XP every RECENT_STEP seconds, kept for the last
-- RECENT_SECONDS. The recent rate is the XP gained since the oldest sample.

function NS.SampleRecent(s)
	local t = Now()
	local list = s.recent or {}
	s.recent = list
	local newest = list[#list]
	if not newest or t - newest.t >= RECENT_STEP then
		list[#list + 1] = { t = t, xp = s.xp }
	end
	-- Keep one sample at or beyond the window's edge, so the window is full.
	while list[2] and t - list[2].t >= RECENT_SECONDS do
		table.remove(list, 1)
	end
end

function NS.RecentRate(s)
	local first = s.recent and s.recent[1]
	if not first then
		return nil
	end
	local span = Now() - first.t
	if span < MIN_RATE_SECONDS then
		return nil
	end
	return math.max(0, s.xp - first.xp) / span * 3600
end

function NS.SampleMoney()
	local s = Session()
	local money = Num(Call(GetMoney))
	if not s or not money then
		return
	end
	if base.money then
		local delta = money - base.money
		if delta > 0 then
			s.earned = s.earned + delta
		elseif delta < 0 then
			s.spent = s.spent - delta
		end
	end
	base.money = money
end

function NS.SampleAmmo()
	local s = Session()
	if not s then
		return
	end
	local count, id = ReadAmmo()
	if not count then
		-- Unreadable (no ranged weapon, or a secret value): keep the old count so
		-- the shots are counted once it can be read again.
		return
	end
	if base.ammoCount and id == base.ammoID and count < base.ammoCount and not AtVendor() then
		s.ammo = s.ammo + (base.ammoCount - count)
	end
	base.ammoCount, base.ammoID = count, id
end

-- Quests ----------------------------------------------------------------------

local function QuestTitle(questID)
	return questTitles[questID] or Plain(Call(C_QuestLog and C_QuestLog.GetTitleForQuestID, questID))
		or ("Quest " .. tostring(questID))
end

function NS.ScanQuests()
	local s = Session()
	if not s or not C_QuestLog then
		return
	end
	local count = Num(Call(C_QuestLog.GetNumQuestLogEntries))
	if not count then
		return
	end
	for index = 1, count do
		local info = Call(C_QuestLog.GetInfo, index)
		if type(info) == "table" and Plain(info.isHeader) ~= true then
			local id = Num(info.questID)
			if id then
				local title = Plain(info.title)
				if type(title) == "string" and title ~= "" then
					questTitles[id] = title
				end
				local complete = Plain(Call(C_QuestLog.IsComplete, id)) == true
				if questsBaselined and questState[id] == false and complete then
					table.insert(s.completed, 1, { id = id, title = QuestTitle(id), t = Now() })
				end
				questState[id] = complete
			end
		end
	end
	questsBaselined = true
end

function NS.OnTurnIn(questID, xp, money)
	local s = Session()
	if not s then
		return
	end
	questID = Num(questID)
	xp, money = Num(xp) or 0, Num(money) or 0
	table.insert(s.turnedIn, 1, {
		id = questID, title = questID and QuestTitle(questID) or "Quest", xp = xp, money = money, t = Now(),
	})
	if xp > 0 then
		s.questXP = s.questXP + xp
	end
	if money > 0 then
		s.questMoney = s.questMoney + money
	end
	if questID then
		questState[questID] = nil
	end
end

-- Kills -----------------------------------------------------------------------

-- "%s dies, you gain %d experience." becomes a match pattern. The client's own
-- string is used when present; the English text is the fallback.
function NS.PatternFrom(format)
	if type(format) ~= "string" then
		return nil
	end
	local p = format:gsub("([%(%)%.%%%+%-%*%?%[%]%^%$])", "%%%1")
	p = p:gsub("%%%%s", "(.+)")
	p = p:gsub("%%%%d", "(%%d+)")
	return "^" .. p
end

-- A client format string, or the English text when it is missing, secret or
-- uses positional arguments.
local function ClientPattern(global, english)
	local format = Plain(global)
	if type(format) ~= "string" or format:find("%$") then
		format = english
	end
	return NS.PatternFrom(format)
end

local function KillPattern()
	if not killPattern then
		killPattern = ClientPattern(COMBATLOG_XPGAIN_FIRSTPERSON, "%s dies, you gain %d experience.")
	end
	return killPattern
end

function NS.OnXPMessage(text)
	local s = Session()
	text = Plain(text)
	if not s or type(text) ~= "string" then
		return
	end
	local name, amount = text:match(KillPattern())
	if not name then
		return
	end
	s.kills = s.kills + 1
	s.killNames[name] = (s.killNames[name] or 0) + 1
	s.killXP = s.killXP + (tonumber(amount) or 0)
end

-- Loot ------------------------------------------------------------------------

-- The "x5" forms come first, since the single form would also match them.
local function LootPatterns()
	if not lootPatterns then
		lootPatterns = {
			{ p = ClientPattern(LOOT_ITEM_SELF_MULTIPLE, "You receive loot: %sx%d."), kind = "loot" },
			{ p = ClientPattern(LOOT_ITEM_SELF, "You receive loot: %s."), kind = "loot" },
			{ p = ClientPattern(LOOT_ITEM_CREATED_SELF_MULTIPLE, "You create: %sx%d."), kind = "craft" },
			{ p = ClientPattern(LOOT_ITEM_CREATED_SELF, "You create: %s."), kind = "craft" },
		}
	end
	return lootPatterns
end

local function ItemAPI(name)
	return (C_Item and C_Item[name]) or _G[name]
end

-- Category from the client's own item subtype text ("Leather", "Herb",
-- "Metal & Stone", "Cloth"...), so nothing is tied to one profession.
local function MaterialType(itemID)
	local r = CallAll(ItemAPI("GetItemInfoInstant"), itemID)
	if not r then
		return nil
	end
	local classID = Num(r[6])
	local subType = Str(r[3])
	local classes = Enum and Enum.ItemClass
	local tradegoods = classes and classes.Tradegoods or 7
	local reagent = classes and classes.Reagent or 5
	if subType and (classID == tradegoods or classID == reagent) then
		return subType
	end
	return nil
end

-- Sell price and quality, or nil while the item is not cached yet.
local function ItemPrice(itemID)
	local r = CallAll(ItemAPI("GetItemInfo"), itemID)
	if not r then
		return nil
	end
	local price = Num(r[11])
	if not price then
		return nil
	end
	return price, Num(r[3])
end

local function ApplyPrice(s, name, count, price, quality)
	local value = price * count
	local item = s.loot.items[name]
	if item then
		item.value = item.value + value
	end
	s.loot.value = s.loot.value + value
	if quality == 0 then
		s.loot.junk = s.loot.junk + value
	end
end

-- Seconds an uncached item waits for its price before it is left for the
-- next login.
local PRICE_TRIES = 60

-- The amount is also kept on the session (loot.unpriced), so a /reload does
-- not lose it, and the client is asked to load the item.
local function QueuePrice(s, itemID, name, count)
	pending[#pending + 1] = { s = s, id = itemID, name = name, count = count, tries = 0 }
	s.loot.unpriced = s.loot.unpriced or {}
	s.loot.unpriced[name] = (s.loot.unpriced[name] or 0) + count
	Call(ItemAPI("RequestLoadItemDataByID"), itemID)
end

function NS.AddLoot(s, itemID, name, count)
	s.loot.count = s.loot.count + count
	local item = s.loot.items[name]
	if not item then
		item = { count = 0, value = 0, id = itemID }
		s.loot.items[name] = item
	end
	item.count = item.count + count
	if itemID then
		local material = MaterialType(itemID)
		if material then
			s.loot.mats[material] = (s.loot.mats[material] or 0) + count
		end
		local price, quality = ItemPrice(itemID)
		if price then
			ApplyPrice(s, name, count, price, quality)
		else
			QueuePrice(s, itemID, name, count)
		end
	end
end

-- Items that were not cached when looted get priced once the client has them.
-- With an itemID (the client just loaded that item) only that item is tried.
-- Only the one second tick counts a try, so a burst of item events for other
-- items can never use up an entry's waiting time.
function NS.PricePending(itemID, counted)
	if #pending == 0 then
		return
	end
	itemID = Num(itemID)
	local left = {}
	for _, entry in ipairs(pending) do
		local price, quality
		if not itemID or itemID == entry.id then
			price, quality = ItemPrice(entry.id)
		end
		if price then
			ApplyPrice(entry.s, entry.name, entry.count, price, quality)
			local unpriced = entry.s.loot.unpriced
			if unpriced then
				local rest = (unpriced[entry.name] or 0) - entry.count
				unpriced[entry.name] = rest > 0 and rest or nil
			end
		else
			if counted then
				entry.tries = entry.tries + 1
			end
			if entry.tries < PRICE_TRIES then
				left[#left + 1] = entry
			end
		end
	end
	pending = left
end

-- After a /reload the waiting list is gone, so it is rebuilt from the session.
function NS.RestorePending(s)
	for name, count in pairs(s and s.loot.unpriced or {}) do
		local item = s.loot.items[name]
		local itemID = item and Num(item.id)
		count = Num(count)
		if itemID and count and count > 0 then
			pending[#pending + 1] = { s = s, id = itemID, name = name, count = count, tries = 0 }
			Call(ItemAPI("RequestLoadItemDataByID"), itemID)
		end
	end
end

function NS.PendingCount()
	return #pending
end

function NS.OnLootMessage(text)
	local s = Session()
	text = Plain(text)
	if not s or type(text) ~= "string" then
		return
	end
	for _, entry in ipairs(LootPatterns()) do
		local link, count = text:match(entry.p)
		if link then
			count = tonumber(count) or 1
			local itemID = tonumber(link:match("item:(%d+)"))
			local name = link:match("%[(.-)%]") or link
			if entry.kind == "craft" then
				s.crafted.count = s.crafted.count + count
				s.crafted.items[name] = (s.crafted.items[name] or 0) + count
			else
				NS.AddLoot(s, itemID, name, count)
			end
			return
		end
	end
end

-- Skills ----------------------------------------------------------------------

-- Every skill line the client lists: primary and secondary professions,
-- weapon skills and the rest, grouped under the client's own headers.
local function RecordSkill(s, info, header, order)
	local id = Num(info.skillID)
	local rank = Num(info.rank)
	if not id or not rank then
		return nil
	end
	local skill = s.skills[id]
	if not skill then
		skill = { start = rank }
		s.skills[id] = skill
	end
	skill.name = Str(info.name) or skill.name or ("Skill " .. id)
	skill.rank = rank
	skill.max = Num(info.maxRank) or skill.max
	if header and header ~= "" then
		skill.header = header
	end
	if order then
		skill.order = order
	end
	return id
end

function NS.ScanSkills()
	local s = Session()
	local api = C_SkillInfo
	if not s or not api then
		return
	end
	local seen = {}
	local count = Num(Call(api.GetNumSkillLines))
	local header = ""
	for index = 1, count or 0 do
		local info = Call(api.GetSkillLineInfo, index)
		if type(info) == "table" then
			if Plain(info.isHeader) == true then
				header = Str(info.name) or ""
			else
				local id = RecordSkill(s, info, header, index)
				if id then
					seen[id] = true
				end
			end
		end
	end
	-- Skills under a collapsed header are not listed; read them by ID.
	for id, skill in pairs(s.skills) do
		if not seen[id] then
			local info = Call(api.GetSkillLineInfoByID, id)
			if type(info) == "table" then
				RecordSkill(s, info, skill.header, nil)
			end
		end
	end
end

local function SortedSkills(s)
	local list = {}
	for id, skill in pairs(s.skills) do
		if (skill.max or 0) > 1 then
			list[#list + 1] = { id = id, skill = skill }
		end
	end
	table.sort(list, function(a, b)
		local oa, ob = a.skill.order or 9999, b.skill.order or 9999
		if oa ~= ob then
			return oa < ob
		end
		return (a.skill.name or "") < (b.skill.name or "")
	end)
	return list
end

-- Class quirks ----------------------------------------------------------------

-- Fun counters per class, matched on the spell name the client gives for each
-- of your own successful casts. Lua patterns, English client names.
local QUIRKS = {
	WARRIOR = {
		{ "Charges and Intercepts", { "^Charge$", "^Intercept$" } },
		{ "Battle Shouts", { "^Battle Shout$" } },
		{ "Taunts", { "^Taunt$", "^Mocking Blow$", "^Challenging Shout$" } },
		{ "Executes", { "^Execute$" } },
		{ "Times enraged on purpose", { "^Bloodrage$", "^Berserker Rage$" } },
	},
	ROGUE = {
		{ "Pockets picked", { "^Pick Pocket$" } },
		{ "Locks picked", { "^Pick Lock$" } },
		{ "Saps", { "^Sap$" } },
		{ "Vanishes", { "^Vanish$" } },
		{ "Times stealthed", { "^Stealth$" } },
		{ "Blinded someone", { "^Blind$" } },
	},
	HUNTER = {
		{ "Pets fed", { "^Feed Pet$" } },
		{ "Feign Deaths", { "^Feign Death$" } },
		{ "Traps set", { "Trap$" } },
		{ "Aspect swaps", { "^Aspect of" } },
		{ "Pets revived", { "^Revive Pet$" } },
		{ "Pets called or dismissed", { "^Call Pet$", "^Dismiss Pet$" } },
		{ "Times tamed something", { "^Tame Beast$" } },
	},
	MAGE = {
		{ "Things turned into sheep", { "^Polymorph" } },
		{ "Food and water conjured", { "^Conjure" } },
		{ "Blinks", { "^Blink$" } },
		{ "Portals and teleports", { "^Portal:", "^Teleport:" } },
		{ "Ice Blocks", { "^Ice Block$" } },
		{ "Frost Novas", { "^Frost Nova$" } },
	},
	WARLOCK = {
		{ "Life Taps", { "^Life Tap$" } },
		{ "Demons summoned", { "^Summon Imp$", "^Summon Voidwalker$", "^Summon Succubus$", "^Summon Felhunter$", "^Inferno$", "^Ritual of Doom$" } },
		{ "Fears", { "^Fear$", "^Howl of Terror$", "^Death Coil$" } },
		{ "Souls drained", { "^Drain Soul$" } },
		{ "Healthstones made", { "^Create Healthstone" } },
		{ "Summoning rituals", { "^Ritual of Summoning$" } },
	},
	PRIEST = {
		{ "Shields thrown", { "^Power Word: Shield$" } },
		{ "Fades", { "^Fade$" } },
		{ "Resurrections", { "^Resurrection$" } },
		{ "Mind Controls", { "^Mind Control$" } },
		{ "Psychic Screams", { "^Psychic Scream$" } },
		{ "Mind Visions", { "^Mind Vision$" } },
	},
	PALADIN = {
		{ "Bubbles", { "^Divine Shield$", "^Divine Protection$" } },
		{ "Lay on Hands", { "^Lay on Hands$" } },
		{ "Blessings handed out", { "^Blessing of", "^Greater Blessing of" } },
		{ "Seal swaps", { "^Seal of" } },
		{ "Judgements", { "^Judgement$" } },
		{ "Redemptions", { "^Redemption$" } },
	},
	SHAMAN = {
		{ "Totems dropped", { "Totem$" } },
		{ "Ghost Wolf trips", { "^Ghost Wolf$" } },
		{ "Reincarnations", { "^Reincarnation$" } },
		{ "Purges", { "^Purge$" } },
		{ "Ancestral Spirits", { "^Ancestral Spirit$" } },
		{ "Far Sights", { "^Far Sight$" } },
	},
	DRUID = {
		{ "Innervates", { "^Innervate$" } },
		{ "Rebirths", { "^Rebirth$" } },
		{ "Moonfires", { "^Moonfire$" } },
		{ "Thorns handed out", { "^Thorns$" } },
		{ "Hibernates", { "^Hibernate$" } },
		{ "Roots", { "^Entangling Roots$" } },
	},
}
local EVERYONE = {
	{ "Hearthstones", { "^Hearthstone$" } },
	{ "Food and drink", { "^Food$", "^Drink$", "^Refreshment$" } },
	{ "Bandages", { "^First Aid$" } },
}

local function ClassToken()
	local _, token = Call(UnitClass, "player")
	return Str(token)
end

local function Matches(name, patterns)
	for _, pattern in ipairs(patterns) do
		if name:find(pattern) then
			return true
		end
	end
	return false
end

local function ShortName(name)
	return (name:gsub("%-.*$", ""))
end

local function PlayerName()
	return Str(Call(UnitName, "player"))
end

local function InGroup(name)
	name = ShortName(name)
	for i = 1, 4 do
		if Str(Call(UnitName, "party" .. i)) == name then
			return true
		end
	end
	if Plain(Call(IsInRaid)) == true then
		for i = 1, 40 do
			if Str(Call(UnitName, "raid" .. i)) == name then
				return true
			end
		end
	end
	return false
end

local function InInstance()
	return Plain(Call(IsInInstance)) == true
end

local sentTargets = {}
local sentCount = 0

-- UNIT_SPELLCAST_SENT carries the target's name; keep it until the cast lands.
function NS.OnCastSent(unit, target, castGUID)
	if Plain(unit) ~= "player" then
		return
	end
	castGUID, target = Str(castGUID), Str(target)
	if not castGUID then
		return
	end
	if sentCount > 50 then
		sentTargets, sentCount = {}, 0
	end
	sentTargets[castGUID] = target or false
	sentCount = sentCount + 1
end

function NS.OnCastSucceeded(unit, castGUID, spellID)
	local s = Session()
	if not s or Plain(unit) ~= "player" then
		return
	end
	spellID = Num(spellID)
	local name = spellID and Str(Call(C_Spell and C_Spell.GetSpellName, spellID))
	castGUID = Str(castGUID)
	local target = castGUID and sentTargets[castGUID]
	if castGUID then
		sentTargets[castGUID] = nil
	end
	-- The client casts a spell called LOGINEFFECT on you at every login. It is
	-- not something you did.
	if not name or name == "LOGINEFFECT" then
		return
	end
	s.casts[name] = (s.casts[name] or 0) + 1
	for _, quirk in ipairs(QUIRKS[s.class or ""] or {}) do
		if Matches(name, quirk[2]) then
			s.quirks[quirk[1]] = (s.quirks[quirk[1]] or 0) + 1
		end
	end
	for _, quirk in ipairs(EVERYONE) do
		if Matches(name, quirk[2]) then
			s.quirks[quirk[1]] = (s.quirks[quirk[1]] or 0) + 1
		end
	end
	-- Helpful spells landed on someone else.
	if target and Plain(Call(C_Spell and C_Spell.IsSpellHelpful, spellID)) == true then
		local who = ShortName(target)
		if who ~= PlayerName() then
			local helped = s.helped
			if InGroup(who) then
				if InInstance() then
					helped.groupInside = helped.groupInside + 1
				else
					helped.groupOutside = helped.groupOutside + 1
				end
			else
				helped.strangers = helped.strangers + 1
				if not helped.names[who] then
					helped.names[who] = true
					helped.people = helped.people + 1
				end
				helped.spells[name] = (helped.spells[name] or 0) + 1
			end
		end
	end
end

-- The active form's spell, from the same calls Forever's stance bar uses.
local function ActiveForm()
	local count = Num(Call(GetNumShapeshiftForms)) or 0
	for i = 1, count do
		local r = CallAll(GetShapeshiftFormInfo, i)
		if r and Plain(r[2]) == true then
			local spellID = Num(r[4])
			return spellID or i, spellID and Str(Call(C_Spell and C_Spell.GetSpellName, spellID)) or ("Form " .. i)
		end
	end
	return nil, nil
end

-- Seconds after a login or /reload in which a form change is the client
-- catching up, not you shifting.
local FORM_SETTLE_SECONDS = 10

function NS.BaselineForm()
	base.form = ActiveForm()
	base.formReady = true
	base.formAt = Now()
end

function NS.OnFormChanged()
	local s = Session()
	if not s then
		return
	end
	local form, name = ActiveForm()
	-- A paladin who logs in with an aura up would be counted as one shapeshift:
	-- the form is not readable yet when the session starts.
	local settling = base.formAt and Now() - base.formAt < FORM_SETTLE_SECONDS
	if base.formReady and not settling and form and form ~= base.form then
		s.shifts = s.shifts + 1
		s.forms[name] = (s.forms[name] or 0) + 1
	end
	base.form = form
	base.formReady = true
end

-- Flight paths ----------------------------------------------------------------

local function ContinentMap(mapID)
	for _ = 1, 6 do
		local info = mapID and Call(C_Map and C_Map.GetMapInfo, mapID)
		if type(info) ~= "table" then
			return nil
		end
		if Plain(info.mapType) == 2 then
			return mapID
		end
		mapID = Num(info.parentMapID)
	end
	return nil
end

-- Names of the flight paths you know, read while the flight map is open.
-- Forever opens the old style TaxiFrame (Blizzard_UIPanels_Game/Shared/TaxiFrame.lua),
-- which lists nodes with NumTaxiNodes / TaxiNodeName / TaxiNodeGetType.
-- C_TaxiMap.GetAllTaxiNodes for the continent is read as well.
function NS.KnownTaxiNames(continent)
	local names = {}
	local count = Num(Call(NumTaxiNodes))
	if count and TaxiNodeName and TaxiNodeGetType then
		for index = 1, count do
			local name = Str(Call(TaxiNodeName, index))
			local kind = Plain(Call(TaxiNodeGetType, index))
			-- Only CURRENT and REACHABLE are paths you have. The flight map also
			-- lists paths you have not learned, as DISTANT. Counting those as known
			-- would mean a newly learned path is never new.
			if name and (kind == "CURRENT" or kind == "REACHABLE") then
				names[name] = true
			end
		end
	end
	local nodes = continent and Call(C_TaxiMap and C_TaxiMap.GetAllTaxiNodes, continent)
	if type(nodes) == "table" then
		local states = Enum and Enum.FlightPathState
		local current = states and states.Current or 0
		local reachable = states and states.Reachable or 1
		for _, node in ipairs(nodes) do
			local name = Str(node.name)
			local state = Plain(node.state)
			if name and (state == current or state == reachable) then
				names[name] = true
			end
		end
	end
	return names
end

-- The first look at a continent only remembers what is known; after that a new
-- name is a new path. Without a continent the names are kept under one key.
function NS.OnTaxiMap()
	local s = Session()
	if not s then
		return
	end
	local here = Num(Call(C_Map and C_Map.GetBestMapForUnit, "player"))
	local continent = here and ContinentMap(here)
	local names = NS.KnownTaxiNames(continent)
	if next(names) == nil then
		return
	end
	local key = tostring(continent or "all")
	local known = db.flightKnown[key]
	local seeded = known ~= nil
	known = known or {}
	for name in pairs(names) do
		if seeded and not known[name] then
			table.insert(s.flights, 1, { name = name, t = Now() })
		end
		known[name] = true
	end
	db.flightKnown[key] = known
end

-- Sessions --------------------------------------------------------------------

function NS.Archive()
	local s = Session()
	if s then
		-- Only the live session needs its rate samples.
		s.recent = nil
	end
	if s and NS.HasActivity(s) then
		table.insert(db.history, 1, s)
		while #db.history > HISTORY_MAX do
			table.remove(db.history)
		end
	end
	db.current = nil
end

function NS.StartSession()
	NS.Archive()
	db.current = NS.NewSessionTable()
	db.current.class = ClassToken()
	NS.Baseline()
	NS.BaselineForm()
	questsBaselined = false
	questState = {}
	questsDirty = true
	skillsDirty = true
	NS.viewing = nil
end

-- Seconds played. s.away is the time spent logged out in the middle of a
-- session that was carried on, and is not play time.
function NS.Elapsed(s, live)
	local away = s.away or 0
	if live then
		return math.max(0, Now() - s.start - away)
	end
	return math.max(0, (s.last or s.start) - s.start - away)
end

-- A /reload, or a login soon after the last logout: the saved session goes on.
-- The gap since it was last seen is set aside, and the rate samples from
-- before a real gap are dropped, since the recent rate must not span it.
function NS.ResumeSession(s)
	local gap = math.max(0, Now() - (s.last or s.start))
	s.away = (s.away or 0) + gap
	if gap > RECENT_STEP * 2 then
		s.recent = nil
	end
	s.last = Now()
	return gap
end

-- True when a login should carry the saved session on instead of starting anew.
function NS.CanResume(s)
	local minutes = db.resumeMinutes or 0
	return s ~= nil and minutes > 0 and Now() - (s.last or s.start) <= minutes * 60
end

function NS.Rate(amount, seconds)
	if seconds < MIN_RATE_SECONDS then
		return nil
	end
	return amount / seconds * 3600
end

function NS.TimeToLevel(s)
	local xp = Num(Call(UnitXP, "player"))
	local max = Num(Call(UnitXPMax, "player"))
	local rate = NS.Rate(s.xp, NS.Elapsed(s, true))
	if not xp or not max or not rate or rate <= 0 or max <= 0 then
		return nil
	end
	return (max - xp) / rate * 3600
end

-- Roughly how many more kills fill the level, and the XP one kill has been
-- worth. A kill's worth is this session's XP that did not come from quest
-- turn ins, divided by its kills, so it is read from the XP bar itself and
-- rested XP is in it. Nil before the first kill, or when XP can't be read.
function NS.KillsToLevel(s)
	local xp = Num(Call(UnitXP, "player"))
	local max = Num(Call(UnitXPMax, "player"))
	if not xp or not max or max <= 0 or s.kills <= 0 then
		return nil
	end
	local gained = s.xp - s.questXP
	if gained <= 0 then
		gained = s.killXP
	end
	if gained <= 0 then
		return nil
	end
	local each = gained / s.kills
	return math.max(1, math.ceil((max - xp) / each)), each
end

local function SortedCounts(map)
	local list = {}
	for name, count in pairs(map) do
		list[#list + 1] = { name = name, count = count }
	end
	table.sort(list, function(a, b)
		if a.count ~= b.count then
			return a.count > b.count
		end
		return a.name < b.name
	end)
	return list
end

-- The session to compare against: the one before the session being shown.
local function PreviousSession(live)
	local history = NS.History()
	if live then
		return history[1]
	end
	return NS.viewing and history[NS.viewing + 1] or nil
end

-- Personal records ------------------------------------------------------------

local function SessionRate(s, live)
	local elapsed = NS.Elapsed(s, live)
	if elapsed < BEST_RATE_SECONDS then
		return nil
	end
	return s.xp / elapsed * 3600
end

local RECORDS = {
	{ label = "Best XP per hour (15 min or more)", get = function(s, live) return SessionRate(s, live) end, show = NS.Commas },
	{ label = "Most XP in a session", get = function(s) return s.xp end, show = NS.Commas },
	{ label = "Most kills", get = function(s) return s.kills end, show = NS.Commas },
	{ label = "Most quests turned in", get = function(s) return #s.turnedIn end, show = NS.Commas },
	{ label = "Most loot value", get = function(s) return s.loot.value end, show = NS.Money },
	{ label = "Best net money", get = function(s) return s.earned - s.spent end, show = NS.SignedMoney },
	{ label = "Most skill ups", get = function(s) return NS.SkillGains(s) end, show = NS.Commas },
	{ label = "Most items crafted", get = function(s) return s.crafted.count end, show = NS.Commas },
	{ label = "Most strangers helped", get = function(s) return s.helped.people end, show = NS.Commas },
	{ label = "Most shapeshifts", get = function(s) return s.shifts end, show = NS.Commas },
	{ label = "Longest session", get = function(s, live) return NS.Elapsed(s, live) end, show = NS.Duration },
}

-- One row per record: the best past session, this session, and whether this
-- session beats it.
function NS.Records()
	local s = Session()
	local out = {}
	for _, def in ipairs(RECORDS) do
		local best, when
		for _, past in ipairs(NS.History()) do
			local value = def.get(past, false)
			if value and value > 0 and (not best or value > best) then
				best, when = value, past.start
			end
		end
		local current = s and def.get(s, true) or nil
		out[#out + 1] = {
			label = def.label, show = def.show, best = best, when = when, current = current,
			isNew = current ~= nil and current > 0 and (best == nil or current > best),
		}
	end
	return out
end

-- Summary ---------------------------------------------------------------------

-- One-line summary for the bar.
function NS.SummaryText(s)
	local elapsed = NS.Elapsed(s, true)
	local rate = NS.Rate(s.xp, elapsed)
	local sep = C.dim .. "  //  |r"
	local parts = { C.bright .. "Session|r " .. C.green .. NS.Duration(elapsed) .. "|r" }
	local recent = NS.RecentRate(s)
	parts[#parts + 1] = C.mid .. "XP|r " .. C.green .. NS.Short(s.xp)
		.. (rate and (" (" .. NS.Short(rate) .. "/h" .. (recent and (", now " .. NS.Short(recent) .. "/h") or "") .. ")") or "")
		.. "|r"
	local toLevel = NS.TimeToLevel(s)
	if toLevel then
		parts[#parts + 1] = C.mid .. "Lvl in|r " .. C.green .. NS.Duration(toLevel) .. "|r"
	end
	local killsLeft = NS.KillsToLevel(s)
	if killsLeft then
		parts[#parts + 1] = C.mid .. "Kills to lvl|r " .. C.green .. "~" .. NS.Commas(killsLeft) .. "|r"
	end
	parts[#parts + 1] = C.mid .. "Quests|r " .. C.green .. #s.turnedIn .. "|r"
	if s.ammo > 0 or Plain(Call(UnitUsesAmmo, "player")) == true then
		parts[#parts + 1] = C.mid .. "Ammo|r " .. C.green .. NS.Commas(s.ammo) .. "|r"
	end
	parts[#parts + 1] = C.mid .. "Kills|r " .. C.green .. s.kills .. "|r"
	local gains = NS.SkillGains(s)
	if gains > 0 then
		parts[#parts + 1] = C.mid .. "Skill|r " .. C.green .. "+" .. gains .. "|r"
	end
	parts[#parts + 1] = NS.SignedMoney(s.earned - s.spent)
	return table.concat(parts, sep)
end

local function Percent(now, before)
	if not now or not before or before <= 0 then
		return nil
	end
	local p = math.floor((now - before) / before * 100 + 0.5)
	return (p >= 0 and "+" or "") .. p .. "% vs last"
end

-- The four cards at the top of the window: { label, value, sub }.
function NS.Cards(s, live)
	local elapsed = NS.Elapsed(s, live)
	local rate = NS.Rate(s.xp, elapsed)
	local prev = PreviousSession(live)
	local prevRate = prev and NS.Rate(prev.xp, NS.Elapsed(prev, false))
	local cards = {}
	cards[1] = {
		label = "XP / HOUR",
		value = rate and NS.Commas(rate) or "--",
		sub = Percent(rate, prevRate) or (rate and "first to compare" or "after 2 minutes"),
	}
	if live then
		local toLevel = NS.TimeToLevel(s)
		cards[2] = { label = "TIME TO LEVEL", value = toLevel and NS.Duration(toLevel) or "--",
			sub = "level " .. tostring(ReadLevel() or "?") .. (s.levels > 0 and (", +" .. s.levels .. " today") or "") }
	else
		cards[2] = { label = "LEVELS", value = "+" .. s.levels,
			sub = "level " .. tostring(s.startLevel or "?") .. " to " .. tostring(s.endLevel or "?") }
	end
	cards[3] = { label = "NET MONEY", value = NS.SignedMoney(s.earned - s.spent),
		sub = "loot worth " .. NS.Money(s.loot.value) }
	local killsLeft = live and NS.KillsToLevel(s)
	cards[4] = { label = "KILLS", value = NS.Commas(s.kills),
		sub = killsLeft and ("about " .. NS.Commas(killsLeft) .. " more to level")
			or (#s.turnedIn .. " quests, " .. NS.SkillGains(s) .. " skill ups") }
	return cards
end

-- Lines for the panel: { left, right, onClick, kind, frac, gain }.
-- kind "header" draws a section title; kind "bar" draws a progress bar where
-- frac is the filled part and gain the part earned this session.
function NS.BuildLines(tab, s, live)
	local lines = {}
	local function add(left, right, onClick)
		local line = { left = left or "", right = right or "", onClick = onClick }
		lines[#lines + 1] = line
		return line
	end
	local function header(text, right)
		local line = add(C.green .. "// " .. text:upper() .. "|r", right and (C.dim .. right .. "|r") or "")
		line.kind = "header"
		return line
	end
	local function bar(left, right, frac, gain)
		local line = add(left, right)
		line.kind = "bar"
		line.frac = math.max(0, math.min(1, frac or 0))
		line.gain = math.max(0, math.min(line.frac, gain or 0))
		return line
	end
	if not live and tab ~= "History" then
		add(C.bright .. "Past session from " .. Stamp(s.start) .. "|r", C.green .. "< back to live|r", function()
			NS.viewing = nil
		end)
	end
	if tab == "Now" then
		local elapsed = NS.Elapsed(s, live)
		local rate = NS.Rate(s.xp, elapsed)
		header("Progress")
		add("Played", NS.Duration(elapsed))
		add("XP gained", NS.Commas(s.xp))
		local other = math.max(0, s.xp - s.questXP - s.killXP)
		add("   from quests / kills / other",
			NS.Commas(s.questXP) .. " / " .. NS.Commas(s.killXP) .. " / " .. NS.Commas(other))
		add("XP per hour", rate and NS.Commas(rate) or "after 2 minutes")
		if live then
			local recent = NS.RecentRate(s)
			add("   over the last 10 minutes", recent and NS.Commas(recent) or "after 2 minutes")
			local rested = NS.Rested()
			if rested then
				local max = Num(Call(UnitXPMax, "player"))
				add("Rested XP", rested > 0 and (NS.Commas(rested)
					.. ((max and max > 0) and (C.dim .. "  (" .. math.floor(rested / max * 100 + 0.5) .. "% of a level)|r") or ""))
					or "none")
			end
			local toLevel = NS.TimeToLevel(s)
			add("Time to level at this rate", toLevel and NS.Duration(toLevel) or "--")
			local killsLeft, each = NS.KillsToLevel(s)
			add("Kills to level", killsLeft and ("about " .. NS.Commas(killsLeft) .. C.dim .. "  (" .. NS.Commas(each) .. " XP a kill)|r")
				or "after the first kill")
		end
		local levelText = tostring(s.startLevel or "?")
		if s.levels > 0 then
			levelText = levelText .. " to " .. tostring(s.endLevel or "?") .. " (+" .. s.levels .. ")"
		end
		add("Level", levelText)
		if live then
			local clock = NS.LevelTime()
			if clock then
				add("   time on level " .. tostring(clock.level), NS.Duration(clock.played or 0)
					.. (clock.partial and (C.dim .. "  (since the addon began counting)|r") or ""))
			end
			local last = NS.Splits()[1]
			if last then
				add("   level " .. last.level .. " took", NS.Duration(last.seconds)
					.. (last.partial and (C.dim .. "  (part of it)|r") or ""))
			end
		end
		add("Quests turned in", tostring(#s.turnedIn))
		add("   accepted / objectives done", s.accepted .. " / " .. #s.completed)
		add("Skill ups", tostring(NS.SkillGains(s)))
		header("Combat")
		local perKill = s.kills > 0 and s.ammo > 0 and string.format(" (%.1f ammo each)", s.ammo / s.kills) or ""
		add("Kills", s.kills .. perKill)
		local ammoRate = NS.Rate(s.ammo, elapsed)
		add("Ammo fired", NS.Commas(s.ammo) .. (ammoRate and (" (" .. NS.Commas(ammoRate) .. "/h)") or ""))
		add("Deaths", tostring(s.deaths))
		header("Economy")
		add("Money earned", NS.Money(s.earned) .. "  (quests " .. NS.Money(s.questMoney) .. ")")
		add("Money spent", NS.Money(s.spent))
		add("Net", NS.SignedMoney(s.earned - s.spent))
		add("Items looted", s.loot.count .. "  worth " .. NS.Money(s.loot.value))
		add("Items crafted", tostring(s.crafted.count))
		header("Travel")
		add("Flight paths learned", tostring(#s.flights))
		for _, f in ipairs(s.flights) do
			add("   " .. f.name, "")
		end
	elseif tab == "Quests" then
		header("Turned in (" .. #s.turnedIn .. ")", "XP   money")
		if #s.turnedIn == 0 then
			add("   none yet", "")
		end
		for _, q in ipairs(s.turnedIn) do
			add("   " .. q.title, "+" .. NS.Commas(q.xp) .. "   " .. NS.Money(q.money))
		end
		header("Objectives done (" .. #s.completed .. ")")
		if #s.completed == 0 then
			add("   none yet", "")
		end
		for _, q in ipairs(s.completed) do
			add("   " .. q.title, Stamp(q.t))
		end
	elseif tab == "Kills" then
		local kills = SortedCounts(s.killNames)
		header("Kills that gave XP (" .. s.kills .. ")", "count")
		if #kills == 0 then
			add("   none yet", "")
		end
		local top = kills[1] and kills[1].count or 1
		for _, k in ipairs(kills) do
			bar("   " .. k.name, "x" .. k.count, k.count / top, 0)
		end
	elseif tab == "Loot" then
		header("Loot")
		add("Items looted", NS.Commas(s.loot.count))
		add("Vendor value", NS.Money(s.loot.value))
		add("   of which grey junk", NS.Money(s.loot.junk))
		if live and NS.PendingCount() > 0 then
			add("   pricing " .. NS.PendingCount() .. " items not cached yet", "")
		end
		local mats = SortedCounts(s.loot.mats)
		header("Materials by type")
		if #mats == 0 then
			add("   none yet", "")
		end
		local topMat = mats[1] and mats[1].count or 1
		for _, m in ipairs(mats) do
			bar("   " .. m.name, "x" .. m.count, m.count / topMat, 0)
		end
		local crafted = SortedCounts(s.crafted.items)
		header("Crafted (" .. s.crafted.count .. ")")
		if #crafted == 0 then
			add("   none yet", "")
		end
		for _, c in ipairs(crafted) do
			add("   " .. c.name, "x" .. c.count)
		end
		local items = {}
		for name, item in pairs(s.loot.items) do
			items[#items + 1] = { name = name, count = item.count, value = item.value }
		end
		table.sort(items, function(a, b)
			if a.value ~= b.value then
				return a.value > b.value
			end
			return a.name < b.name
		end)
		header("Top items by value")
		if #items == 0 then
			add("   none yet", "")
		end
		for i = 1, math.min(10, #items) do
			add("   " .. items[i].name .. C.dim .. "  x" .. items[i].count .. "|r", NS.Money(items[i].value))
		end
	elseif tab == "Skills" then
		local skills = SortedSkills(s)
		if #skills == 0 then
			header("Skills")
			add("   no skills read yet", "")
		end
		local lastHeader
		for _, entry in ipairs(skills) do
			local skill = entry.skill
			local group = skill.header or "Skills"
			if group ~= lastHeader then
				header(group)
				lastHeader = group
			end
			local gained = math.max(0, (skill.rank or 0) - (skill.start or 0))
			local max = skill.max or 1
			bar("   " .. skill.name,
				(skill.rank or 0) .. " / " .. max .. (gained > 0 and (C.bright .. "  +" .. gained .. "|r") or ""),
				(skill.rank or 0) / max, gained / max)
		end
	elseif tab == "Bests" then
		local history = NS.History()
		header("Personal records", #history .. " past sessions")
		for _, r in ipairs(NS.Records()) do
			local bestText = r.best and r.show(r.best) or "--"
			add(r.label, bestText .. (r.when and (C.dim .. "  " .. Stamp(r.when) .. "|r") or ""))
			if r.current then
				local frac = r.best and r.best > 0 and math.max(0, r.current) / r.best or (r.current > 0 and 1 or 0)
				bar(C.dim .. "   this session|r",
					r.show(r.current) .. (r.isNew and (C.white .. "  NEW|r") or ""), frac, 0)
			end
		end
		-- Time per level, newest first, as bars against the longest one.
		local splits = NS.Splits()
		header("Time per level", "logged in time")
		if #splits == 0 then
			add("   none yet, the first shows at your next level up", "")
		end
		local longest = 1
		for _, split in ipairs(splits) do
			longest = math.max(longest, split.seconds or 0)
		end
		for _, split in ipairs(splits) do
			bar("   Level " .. split.level .. " to " .. (split.level + 1),
				NS.Duration(split.seconds) .. (split.partial and (C.dim .. "  part|r") or ""),
				(split.seconds or 0) / longest, 0)
		end
	elseif tab == "Class" then
		local className = s.class and ((s.class):sub(1, 1) .. (s.class):sub(2):lower()) or "Class"
		header(className .. " quirks")
		local quirks = QUIRKS[s.class or ""] or {}
		if #quirks == 0 then
			add("   no quirks known for this class", "")
		end
		for _, quirk in ipairs(quirks) do
			add("   " .. quirk[1], NS.Commas(s.quirks[quirk[1]] or 0))
		end
		if s.shifts > 0 or next(s.forms) then
			header("Forms and stances")
			add("Times shapeshifted", NS.Commas(s.shifts))
			local forms = SortedCounts(s.forms)
			local topForm = forms[1] and forms[1].count or 1
			for _, f in ipairs(forms) do
				bar("   " .. f.name, "x" .. f.count, f.count / topForm, 0)
			end
		end
		local helped = s.helped
		header("Good samaritan")
		add("Strangers helped in the wild", helped.people .. C.dim .. "  (" .. helped.strangers .. " casts)|r")
		add("Group buffs and heals outside dungeons", NS.Commas(helped.groupOutside))
		add("Group buffs and heals inside dungeons", NS.Commas(helped.groupInside))
		local gifts = SortedCounts(helped.spells)
		for i = 1, math.min(5, #gifts) do
			add(C.dim .. "   " .. gifts[i].name .. " on strangers|r", "x" .. gifts[i].count)
		end
		header("Everyone")
		for _, quirk in ipairs(EVERYONE) do
			add("   " .. quirk[1], NS.Commas(s.quirks[quirk[1]] or 0))
		end
		local casts = SortedCounts(s.casts)
		header("Most cast spells")
		if #casts == 0 then
			add("   none yet", "")
		end
		local topCast = casts[1] and casts[1].count or 1
		for i = 1, math.min(8, #casts) do
			bar("   " .. casts[i].name, "x" .. casts[i].count, casts[i].count / topCast, 0)
		end
	elseif tab == "History" then
		local history = NS.History()
		header("Past sessions (" .. #history .. "), click one to open it")
		if #history == 0 then
			add("   none yet, a session is saved when you log in again or type /grind new", "")
		end
		for index, past in ipairs(history) do
			local elapsed = NS.Elapsed(past, false)
			local rate = NS.Rate(past.xp, elapsed)
			add(Stamp(past.start) .. C.dim .. "   " .. NS.Duration(elapsed) .. "|r",
				NS.Short(past.xp) .. " XP" .. (rate and (" (" .. NS.Short(rate) .. "/h)") or "")
					.. C.dim .. "   " .. #past.turnedIn .. " Q   " .. past.kills .. " kills   " .. "|r"
					.. NS.Money(past.loot.value),
				function()
					NS.viewing = index
					NS.tab = "Now"
				end)
		end
	end
	return lines
end

-- UI --------------------------------------------------------------------------

local ui = {}
NS.tab = "Now"
NS.viewing = nil
local scrollOffset = 0

local function ViewedSession()
	if NS.viewing and db.history[NS.viewing] then
		return db.history[NS.viewing], false
	end
	NS.viewing = nil
	return Session(), true
end

local function Fill(frame, r, g, b, a, layer)
	local texture = frame:CreateTexture(nil, layer or "BACKGROUND")
	texture:SetAllPoints()
	texture:SetColorTexture(r, g, b, a)
	return texture
end

-- A one pixel frame line, pushed outwards by "out" pixels for the glow.
local function Border(frame, r, g, b, a, out)
	out = out or 0
	local lines = {}
	local function line(p1, p2, horizontal)
		local t = frame:CreateTexture(nil, "BORDER")
		t:SetColorTexture(r, g, b, a)
		t:SetPoint(p1, frame, p1, (p1:find("LEFT") and -out or out), (p1:find("TOP") and out or -out))
		t:SetPoint(p2, frame, p2, (p2:find("LEFT") and -out or out), (p2:find("TOP") and out or -out))
		if horizontal then
			t:SetHeight(1)
		else
			t:SetWidth(1)
		end
		lines[#lines + 1] = t
	end
	line("TOPLEFT", "TOPRIGHT", true)
	line("BOTTOMLEFT", "BOTTOMRIGHT", true)
	line("TOPLEFT", "BOTTOMLEFT", false)
	line("TOPRIGHT", "BOTTOMRIGHT", false)
	return lines
end

local function Text(parent, size, color, layer)
	local fs = parent:CreateFontString(nil, layer or "OVERLAY", "GameFontHighlightSmall")
	Call(fs.SetFont, fs, FONT, size or 12, "")
	color = color or RGB.green
	fs:SetTextColor(color[1], color[2], color[3])
	return fs
end

local function Gradient(texture, r1, g1, b1, a1, r2, g2, b2, a2)
	if CreateColor then
		Call(texture.SetGradient, texture, "HORIZONTAL", CreateColor(r1, g1, b1, a1), CreateColor(r2, g2, b2, a2))
	end
end

local function MakeButton(parent, label, width, onClick)
	local button = CreateFrame("Button", nil, parent)
	button:SetSize(width, 22)
	button.bg = Fill(button, 0.2, 1, 0.4, 0.04)
	Border(button, RGB.dim[1], RGB.dim[2], RGB.dim[3], 0.9)
	button.text = Text(button, 12, RGB.green)
	button.text:SetPoint("CENTER")
	button.text:SetText(label)
	button:SetScript("OnClick", function()
		Safe("Button", onClick)
		Safe("Refresh", NS.Refresh)
	end)
	button:SetScript("OnEnter", function(self)
		self.bg:SetColorTexture(0.2, 1, 0.4, 0.16)
		self.text:SetTextColor(RGB.bright[1], RGB.bright[2], RGB.bright[3])
	end)
	button:SetScript("OnLeave", function(self)
		self.bg:SetColorTexture(0.2, 1, 0.4, 0.04)
		self.text:SetTextColor(RGB.green[1], RGB.green[2], RGB.green[3])
	end)
	return button
end

-- After a drag the client picks its own anchor and relative point, so both are saved.
local function SaveBarPoint()
	local point, _, relPoint, x, y = ui.bar:GetPoint()
	db.bar = { point = point or "TOP", relPoint = relPoint or point or "TOP", x = x or 0, y = y or -30 }
end

local function BuildBar()
	local bar = CreateFrame("Button", "GrindMatrixBar", UIParent)
	ui.bar = bar
	bar:SetSize(360, 22)
	bar:SetPoint(db.bar.point, UIParent, db.bar.relPoint or db.bar.point, db.bar.x, db.bar.y)
	bar:SetFrameStrata("MEDIUM")
	Fill(bar, 0, 0.03, 0.01, 0.82)
	Border(bar, RGB.mid[1], RGB.mid[2], RGB.mid[3], 0.7)
	Border(bar, RGB.green[1], RGB.green[2], RGB.green[3], 0.12, 1)
	bar.text = Text(bar, 12, RGB.green)
	bar.text:SetPoint("CENTER")
	bar:SetMovable(true)
	bar:EnableMouse(true)
	bar:SetClampedToScreen(true)
	bar:RegisterForDrag("LeftButton")
	bar:RegisterForClicks("LeftButtonUp", "RightButtonUp")
	bar:SetScript("OnDragStart", function(self)
		if not db.locked or (IsShiftKeyDown and IsShiftKeyDown()) then
			self:StartMoving()
		end
	end)
	bar:SetScript("OnDragStop", function(self)
		self:StopMovingOrSizing()
		SaveBarPoint()
	end)
	bar:SetScript("OnClick", function(_, button)
		if button == "RightButton" then
			NS.tab = "History"
			NS.ShowPanel(true)
		else
			NS.TogglePanel()
		end
	end)
	bar:SetScript("OnEnter", function(self)
		if not GameTooltip then
			return
		end
		GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
		GameTooltip:AddLine("Grind Matrix", RGB.green[1], RGB.green[2], RGB.green[3])
		GameTooltip:AddLine("Left click: open the window", 1, 1, 1)
		GameTooltip:AddLine("Right click: past sessions", 1, 1, 1)
		GameTooltip:AddLine(db.locked and "Shift drag to move" or "Drag to move", 1, 1, 1)
		GameTooltip:Show()
	end)
	bar:SetScript("OnLeave", function()
		if GameTooltip then
			GameTooltip:Hide()
		end
	end)
end

-- Falling code in the header. Only runs while the window is open.
local RAIN_CHARS = "0101010110ABCDEFXZ23456789$#@&*+=<>:;"
local function RainString(length)
	local parts = {}
	for i = 1, length do
		local index = math.random(#RAIN_CHARS)
		local color
		if i == length then
			color = C.white
		elseif i >= length - 1 then
			color = "|cff66ff88"
		elseif i > length - 4 then
			color = "|cff22bb44"
		else
			color = "|cff0e5c22"
		end
		parts[i] = color .. RAIN_CHARS:sub(index, index) .. "|r"
	end
	return table.concat(parts, "\n")
end

local function ResetDrop(drop, scatter)
	drop.length = math.random(4, 9)
	drop.speed = math.random(28, 75)
	drop.y = scatter and math.random(0, HEADER_HEIGHT + 90) or -math.random(0, 60)
	drop.fs:SetText(RainString(drop.length))
end

local function BuildRain(parent)
	local rain = CreateFrame("Frame", nil, parent)
	ui.rain = rain
	rain:SetPoint("TOPLEFT", 1, -1)
	rain:SetPoint("TOPRIGHT", -1, -1)
	rain:SetHeight(HEADER_HEIGHT)
	Call(rain.SetClipsChildren, rain, true)
	rain:SetAlpha(0.55)
	rain.drops = {}
	for x = 6, PANEL_WIDTH - 12, 14 do
		local drop = { x = x }
		drop.fs = Text(rain, 11, RGB.green, "ARTWORK")
		Call(drop.fs.SetSpacing, drop.fs, -1)
		ResetDrop(drop, true)
		rain.drops[#rain.drops + 1] = drop
	end
	local since, flicker = 0, 0
	rain:SetScript("OnUpdate", function(_, elapsed)
		since = since + (elapsed or 0)
		if since < 0.033 then
			return
		end
		flicker = flicker + since
		for _, drop in ipairs(rain.drops) do
			drop.y = drop.y + drop.speed * since
			if drop.y > HEADER_HEIGHT + drop.length * 12 then
				ResetDrop(drop, false)
			elseif flicker > 0.12 then
				drop.fs:SetText(RainString(drop.length))
			end
			drop.fs:ClearAllPoints()
			drop.fs:SetPoint("BOTTOMLEFT", rain, "TOPLEFT", drop.x, -drop.y)
		end
		if flicker > 0.12 then
			flicker = 0
		end
		ui.cursorOn = (math.floor((Call(GetTime) or 0) * 2) % 2) == 0
		since = 0
	end)
	-- Fade the bottom of the rain into the panel.
	local fade = rain:CreateTexture(nil, "OVERLAY")
	fade:SetPoint("BOTTOMLEFT")
	fade:SetPoint("BOTTOMRIGHT")
	fade:SetHeight(18)
	fade:SetColorTexture(0, 0.02, 0.008, 0.9)
	if CreateColor then
		Call(fade.SetGradient, fade, "VERTICAL", CreateColor(0, 0.02, 0.008, 1), CreateColor(0, 0.02, 0.008, 0))
	end
end

local function BuildCard(parent, index)
	local width = (INNER - 3 * 8) / 4
	local card = CreateFrame("Frame", nil, parent)
	card:SetSize(width, 56)
	card:SetPoint("TOPLEFT", 14 + (index - 1) * (width + 8), -HEADER_HEIGHT - 6)
	Fill(card, 0.2, 1, 0.4, 0.05)
	Border(card, RGB.dim[1], RGB.dim[2], RGB.dim[3], 0.8)
	local accent = card:CreateTexture(nil, "ARTWORK")
	accent:SetPoint("TOPLEFT", 1, -1)
	accent:SetPoint("TOPRIGHT", -1, -1)
	accent:SetHeight(2)
	accent:SetColorTexture(RGB.green[1], RGB.green[2], RGB.green[3], 0.8)
	Gradient(accent, 0.2, 1, 0.4, 0.9, 0.2, 1, 0.4, 0.05)
	card.label = Text(card, 10, RGB.mid)
	card.label:SetPoint("TOPLEFT", 8, -7)
	card.value = Text(card, 18, RGB.bright)
	card.value:SetPoint("TOPLEFT", 8, -20)
	card.sub = Text(card, 10, RGB.dim)
	card.sub:SetPoint("BOTTOMLEFT", 8, 6)
	card.sub:SetPoint("BOTTOMRIGHT", -6, 6)
	card.sub:SetJustifyH("LEFT")
	return card
end

local function BuildPanel()
	local panel = CreateFrame("Frame", "GrindMatrixPanel", UIParent)
	ui.panel = panel
	panel:SetSize(PANEL_WIDTH, PANEL_HEIGHT)
	panel:SetPoint("CENTER")
	panel:SetFrameStrata("DIALOG")
	panel:SetMovable(true)
	panel:EnableMouse(true)
	panel:SetClampedToScreen(true)
	panel:RegisterForDrag("LeftButton")
	panel:SetScript("OnDragStart", panel.StartMoving)
	panel:SetScript("OnDragStop", panel.StopMovingOrSizing)
	Fill(panel, 0, 0.02, 0.008, 0.96)
	Border(panel, RGB.green[1], RGB.green[2], RGB.green[3], 0.75)
	Border(panel, RGB.green[1], RGB.green[2], RGB.green[3], 0.18, 1)
	Border(panel, RGB.green[1], RGB.green[2], RGB.green[3], 0.07, 3)
	-- Scanlines.
	for y = 2, PANEL_HEIGHT - 2, 3 do
		local line = panel:CreateTexture(nil, "BACKGROUND", nil, 1)
		line:SetPoint("TOPLEFT", 1, -y)
		line:SetPoint("TOPRIGHT", -1, -y)
		line:SetHeight(1)
		line:SetColorTexture(0.2, 1, 0.4, 0.022)
	end
	panel:Hide()
	if type(UISpecialFrames) == "table" then
		table.insert(UISpecialFrames, "GrindMatrixPanel")
	end

	BuildRain(panel)

	-- Title layer sits above the rain (child frames draw over parent text).
	local head = CreateFrame("Frame", nil, panel)
	head:SetPoint("TOPLEFT")
	head:SetPoint("TOPRIGHT")
	head:SetHeight(HEADER_HEIGHT)
	local rainLevel = Num(Call(ui.rain.GetFrameLevel, ui.rain))
	if rainLevel then
		head:SetFrameLevel(rainLevel + 2)
	end
	panel.title = Text(head, 22, RGB.bright)
	panel.title:SetPoint("TOPLEFT", 14, -10)
	panel.title:SetText("GRIND" .. C.green .. "_" .. "|r" .. "MATRIX")
	panel.subtitle = Text(head, 12, RGB.green)
	panel.subtitle:SetPoint("TOPLEFT", 15, -36)

	local close = MakeButton(head, "X", 24, function()
		panel:Hide()
	end)
	close:SetPoint("TOPRIGHT", -10, -10)

	ui.cards = {}
	for i = 1, 4 do
		ui.cards[i] = BuildCard(panel, i)
	end

	-- Level progress, with the part earned this session shown brighter.
	local xpBar = CreateFrame("Frame", nil, panel)
	ui.xpBar = xpBar
	xpBar:SetPoint("TOPLEFT", 14, -HEADER_HEIGHT - 70)
	xpBar:SetSize(INNER, 16)
	Fill(xpBar, 0.2, 1, 0.4, 0.06)
	Border(xpBar, RGB.dim[1], RGB.dim[2], RGB.dim[3], 0.8)
	xpBar.fill = xpBar:CreateTexture(nil, "ARTWORK", nil, 1)
	xpBar.fill:SetPoint("TOPLEFT", 1, -1)
	xpBar.fill:SetPoint("BOTTOMLEFT", 1, 1)
	xpBar.fill:SetColorTexture(0.08, 0.45, 0.18, 0.9)
	Gradient(xpBar.fill, 0.04, 0.25, 0.1, 0.9, 0.1, 0.6, 0.24, 0.95)
	xpBar.gain = xpBar:CreateTexture(nil, "ARTWORK", nil, 2)
	xpBar.gain:SetColorTexture(0.25, 1, 0.45, 0.85)
	xpBar.gain:SetHeight(14)
	xpBar.text = Text(xpBar, 11, RGB.bright)
	xpBar.text:SetPoint("CENTER")

	ui.tabs = {}
	local tabWidth = (INNER - (#TABS - 1) * 4) / #TABS
	for index, name in ipairs(TABS) do
		local tab = CreateFrame("Button", nil, panel)
		tab:SetSize(tabWidth, 22)
		tab:SetPoint("TOPLEFT", 14 + (index - 1) * (tabWidth + 4), -HEADER_HEIGHT - 94)
		tab.bg = Fill(tab, 0.2, 1, 0.4, 0)
		tab.underline = tab:CreateTexture(nil, "ARTWORK")
		tab.underline:SetPoint("BOTTOMLEFT")
		tab.underline:SetPoint("BOTTOMRIGHT")
		tab.underline:SetHeight(2)
		tab.underline:SetColorTexture(RGB.green[1], RGB.green[2], RGB.green[3], 1)
		tab.text = Text(tab, 12, RGB.dim)
		tab.text:SetPoint("CENTER")
		tab.text:SetText(name:upper())
		tab.name = name
		tab:SetScript("OnClick", function()
			NS.tab = name
			scrollOffset = 0
			Safe("Refresh", NS.Refresh)
		end)
		tab:SetScript("OnEnter", function(self)
			if not self.active then
				self.text:SetTextColor(RGB.green[1], RGB.green[2], RGB.green[3])
			end
		end)
		tab:SetScript("OnLeave", function(self)
			if not self.active then
				self.text:SetTextColor(RGB.dim[1], RGB.dim[2], RGB.dim[3])
			end
		end)
		ui.tabs[#ui.tabs + 1] = tab
	end
	local rule = panel:CreateTexture(nil, "BORDER")
	rule:SetPoint("TOPLEFT", 14, -HEADER_HEIGHT - 117)
	rule:SetSize(INNER, 1)
	rule:SetColorTexture(RGB.dim[1], RGB.dim[2], RGB.dim[3], 0.8)

	local top = -HEADER_HEIGHT - 122
	local barLeft, barWidth = 250, 150
	ui.rows = {}
	for i = 1, ROWS do
		local row = CreateFrame("Button", nil, panel)
		row:SetSize(INNER, ROW_HEIGHT)
		row:SetPoint("TOPLEFT", 14, top - (i - 1) * ROW_HEIGHT)
		row.stripe = Fill(row, 0.2, 1, 0.4, (i % 2 == 0) and 0.025 or 0)
		row.hl = Fill(row, 0.2, 1, 0.4, 0, "ARTWORK")
		row.divider = row:CreateTexture(nil, "ARTWORK")
		row.divider:SetPoint("BOTTOMLEFT", 4, 1)
		row.divider:SetPoint("BOTTOMRIGHT", -4, 1)
		row.divider:SetHeight(1)
		row.divider:SetColorTexture(RGB.dim[1], RGB.dim[2], RGB.dim[3], 0.7)
		Gradient(row.divider, 0.1, 0.48, 0.21, 0.9, 0.1, 0.48, 0.21, 0)
		row.barBg = row:CreateTexture(nil, "ARTWORK", nil, 1)
		row.barBg:SetPoint("LEFT", barLeft, 0)
		row.barBg:SetSize(barWidth, 8)
		row.barBg:SetColorTexture(0.2, 1, 0.4, 0.08)
		row.barFill = row:CreateTexture(nil, "ARTWORK", nil, 2)
		row.barFill:SetPoint("LEFT", barLeft, 0)
		row.barFill:SetHeight(8)
		row.barFill:SetColorTexture(0.1, 0.55, 0.22, 0.9)
		Gradient(row.barFill, 0.05, 0.3, 0.12, 0.9, 0.12, 0.7, 0.28, 0.95)
		row.barGain = row:CreateTexture(nil, "ARTWORK", nil, 3)
		row.barGain:SetHeight(8)
		row.barGain:SetColorTexture(0.3, 1, 0.5, 0.95)
		row.barWidth, row.barLeft = barWidth, barLeft
		row.left = Text(row, 12, RGB.green)
		row.left:SetPoint("LEFT", 4, 0)
		row.left:SetJustifyH("LEFT")
		row.right = Text(row, 12, RGB.bright)
		row.right:SetPoint("RIGHT", -4, 0)
		row.right:SetJustifyH("RIGHT")
		row:SetScript("OnClick", function(self)
			if self.onClick then
				Safe("Row", self.onClick)
				scrollOffset = 0
				Safe("Refresh", NS.Refresh)
			end
		end)
		row:SetScript("OnEnter", function(self)
			if self.onClick then
				self.hl:SetColorTexture(0.2, 1, 0.4, 0.12)
			end
		end)
		row:SetScript("OnLeave", function(self)
			self.hl:SetColorTexture(0.2, 1, 0.4, 0)
		end)
		ui.rows[i] = row
	end

	panel:EnableMouseWheel(true)
	panel:SetScript("OnMouseWheel", function(_, delta)
		scrollOffset = math.max(0, scrollOffset - delta * 3)
		Safe("Refresh", NS.Refresh)
	end)

	ui.scrollHint = Text(panel, 10, RGB.dim)
	ui.scrollHint:SetPoint("BOTTOMRIGHT", -14, 40)

	local newButton = MakeButton(panel, "> NEW SESSION", 130, function()
		NS.StartSession()
		Print("started a new session. The last one is under History.")
	end)
	newButton:SetPoint("BOTTOMLEFT", 14, 12)
	local reportButton = MakeButton(panel, "> REPORT TO CHAT", 130, function()
		NS.Report()
	end)
	reportButton:SetPoint("LEFT", newButton, "RIGHT", 8, 0)
	ui.lockButton = MakeButton(panel, "> UNLOCK BAR", 130, function()
		db.locked = not db.locked
	end)
	ui.lockButton:SetPoint("LEFT", reportButton, "RIGHT", 8, 0)
end

local function RefreshXPBar(s, live)
	local bar = ui.xpBar
	local width = INNER - 2
	local xp = Num(Call(UnitXP, "player"))
	local max = Num(Call(UnitXPMax, "player"))
	if not live or not xp or not max or max <= 0 then
		bar.fill:SetWidth(1)
		bar.fill:Hide()
		bar.gain:Hide()
		bar.text:SetText(live and "" or ("level " .. tostring(s.startLevel or "?") .. " to "
			.. tostring(s.endLevel or "?") .. "   " .. NS.Commas(s.xp) .. " XP"))
		return
	end
	local fraction = xp / max
	bar.fill:SetShown(fraction > 0)
	bar.fill:SetWidth(math.max(1, fraction * width))
	local gainedHere = s.levels > 0 and xp or math.min(xp, s.xp)
	if gainedHere > 0 then
		bar.gain:ClearAllPoints()
		bar.gain:SetPoint("LEFT", bar, "LEFT", 1 + (xp - gainedHere) / max * width, 0)
		bar.gain:SetWidth(math.max(1, gainedHere / max * width))
		bar.gain:Show()
	else
		bar.gain:Hide()
	end
	bar.text:SetText(string.format("LVL %s   %s / %s   %d%%   +%s this session",
		tostring(ReadLevel() or "?"), NS.Commas(xp), NS.Commas(max), math.floor(fraction * 100), NS.Commas(s.xp)))
end

local function Subtitle(s, live)
	if not live then
		return C.dim .. "> archive  //  |r" .. Stamp(s.start) .. C.dim .. "  //  |r" .. NS.Duration(NS.Elapsed(s, false))
	end
	local name = Str(Call(UnitName, "player")) or "player"
	local className = Str(Call(UnitClass, "player")) or ""
	local cursor = ui.cursorOn and "_" or " "
	return C.dim .. "> |r" .. name .. C.dim .. "  //  |r" .. "level " .. tostring(ReadLevel() or "?") .. " "
		.. className .. C.dim .. "  //  uptime |r" .. NS.Duration(NS.Elapsed(s, true)) .. C.bright .. cursor .. "|r"
end

local function RefreshRow(row, line)
	row.left:SetText(line and line.left or "")
	row.right:SetText(line and line.right or "")
	row.onClick = line and line.onClick or nil
	row:SetShown(line ~= nil)
	if not line then
		return
	end
	local isHeader = line.kind == "header"
	row.divider:SetShown(isHeader)
	local isBar = line.kind == "bar"
	row.barBg:SetShown(isBar)
	row.barFill:SetShown(isBar and line.frac > 0)
	row.barGain:SetShown(isBar and line.gain > 0)
	if isBar then
		row.barFill:SetWidth(math.max(1, line.frac * row.barWidth))
		if line.gain > 0 then
			row.barGain:ClearAllPoints()
			row.barGain:SetPoint("LEFT", row, "LEFT", row.barLeft + (line.frac - line.gain) * row.barWidth, 0)
			row.barGain:SetWidth(math.max(1, line.gain * row.barWidth))
		end
	end
end

function NS.Refresh()
	if not ui.panel or not ui.panel:IsShown() then
		return
	end
	local s, live = ViewedSession()
	if not s then
		return
	end
	ui.panel.subtitle:SetText(Subtitle(s, live))
	for _, tab in ipairs(ui.tabs) do
		tab.active = tab.name == NS.tab
		tab.bg:SetColorTexture(0.2, 1, 0.4, tab.active and 0.1 or 0)
		tab.underline:SetShown(tab.active)
		local color = tab.active and RGB.bright or RGB.dim
		tab.text:SetTextColor(color[1], color[2], color[3])
	end
	ui.lockButton.text:SetText(db.locked and "> UNLOCK BAR" or "> LOCK BAR")
	for i, card in ipairs(NS.Cards(s, live)) do
		ui.cards[i].label:SetText(card.label)
		ui.cards[i].value:SetText(card.value)
		ui.cards[i].sub:SetText(card.sub)
	end
	RefreshXPBar(s, live)
	local lines = NS.BuildLines(NS.tab, s, live)
	scrollOffset = math.max(0, math.min(scrollOffset, #lines - ROWS))
	for i, row in ipairs(ui.rows) do
		RefreshRow(row, lines[i + scrollOffset])
	end
	if #lines > ROWS then
		ui.scrollHint:SetText(string.format("scroll for more  [%d to %d of %d]",
			scrollOffset + 1, math.min(#lines, scrollOffset + ROWS), #lines))
	else
		ui.scrollHint:SetText("")
	end
end

function NS.UpdateBar()
	if not ui.bar then
		return
	end
	local s = Session()
	ui.bar:SetShown(db.barShown and s ~= nil)
	if s then
		ui.bar.text:SetText(NS.SummaryText(s))
		local width = Plain(ui.bar.text:GetStringWidth())
		if type(width) == "number" then
			ui.bar:SetWidth(width + 24)
		end
	end
end

function NS.ShowPanel(show)
	if not ui.panel then
		return
	end
	ui.panel:SetShown(show)
	scrollOffset = 0
	if show then
		Safe("Refresh", NS.Refresh)
	end
end

function NS.TogglePanel()
	NS.ShowPanel(not ui.panel:IsShown())
end

function NS.Report()
	local s = Session()
	if not s then
		return
	end
	Print(NS.SummaryText(s))
	if #s.turnedIn > 0 then
		local names = {}
		for i = 1, math.min(5, #s.turnedIn) do
			names[#names + 1] = s.turnedIn[i].title
		end
		Print("Latest quests: " .. table.concat(names, ", "))
	end
	if s.loot.count > 0 or s.crafted.count > 0 then
		Print("Looted " .. s.loot.count .. " items worth " .. NS.Money(s.loot.value)
			.. ", crafted " .. s.crafted.count)
	end
	local ups = {}
	for _, entry in ipairs(SortedSkills(s)) do
		local gained = (entry.skill.rank or 0) - (entry.skill.start or 0)
		if gained > 0 then
			ups[#ups + 1] = entry.skill.name .. " +" .. gained
		end
	end
	if #ups > 0 then
		Print("Skill ups: " .. table.concat(ups, ", "))
	end
	local quirks = {}
	for _, entry in ipairs(SortedCounts(s.quirks)) do
		if #quirks < 4 then
			quirks[#quirks + 1] = entry.name .. " " .. entry.count
		end
	end
	if s.shifts > 0 then
		quirks[#quirks + 1] = "shapeshifted " .. s.shifts
	end
	if s.helped.people > 0 then
		quirks[#quirks + 1] = "helped " .. s.helped.people .. " strangers"
	end
	if #quirks > 0 then
		Print("Quirks: " .. table.concat(quirks, ", "))
	end
	if s.deaths > 0 or #s.flights > 0 then
		Print("Deaths " .. s.deaths .. ", flight paths learned " .. #s.flights)
	end
end

-- Events ----------------------------------------------------------------------

local handlers = {}
local frame = CreateFrame("Frame")
local sinceTick = 0

function NS.Tick()
	local s = Session()
	if not s then
		return
	end
	s.last = Now()
	if not base.ready then
		NS.Baseline()
	end
	NS.SampleAmmo()
	NS.SampleMoney()
	NS.SampleXP()
	NS.SampleRecent(s)
	NS.LevelClock()
	if questsDirty then
		questsDirty = false
		NS.ScanQuests()
	end
	if skillsDirty then
		skillsDirty = false
		NS.ScanSkills()
	end
	NS.PricePending(nil, true)
	NS.UpdateBar()
	NS.Refresh()
end

function handlers.ADDON_LOADED(name)
	if name ~= "GrindMatrix" then
		return
	end
	GrindMatrixDB = GrindMatrixDB or {}
	db = GrindMatrixDB
	Defaults()
	Safe("Bar", BuildBar)
	Safe("Window", BuildPanel)
end

local started = false
function handlers.PLAYER_ENTERING_WORLD(isInitialLogin)
	if not db then
		return
	end
	if not started then
		started = true
		local login = Plain(isInitialLogin) == true
		if not db.current or (login and not NS.CanResume(db.current)) then
			NS.StartSession()
			Print("tracking this session. /grind opens the window.")
		else
			-- A /reload keeps the running session, and so does a quick relog.
			local gap = NS.ResumeSession(db.current)
			NS.Baseline()
			NS.BaselineForm()
			db.current.class = db.current.class or ClassToken()
			NS.RestorePending(db.current)
			if login then
				Print("carrying on the session you left " .. NS.Duration(gap)
					.. " ago. /grind new starts a fresh one, /grind resume 0 always starts fresh.")
			else
				Print("tracking this session. /grind opens the window.")
			end
		end
	end
	questsDirty = true
	skillsDirty = true
	NS.Tick()
end

function handlers.PLAYER_XP_UPDATE()
	NS.SampleXP()
end

function handlers.PLAYER_LEVEL_UP(level)
	NS.OnLevelUp(level)
end

function handlers.PLAYER_MONEY()
	NS.SampleMoney()
end

function handlers.PLAYER_DEAD()
	local s = Session()
	if s then
		s.deaths = s.deaths + 1
	end
end

function handlers.QUEST_ACCEPTED()
	local s = Session()
	if s then
		s.accepted = s.accepted + 1
	end
	questsDirty = true
end

function handlers.QUEST_LOG_UPDATE()
	questsDirty = true
end

function handlers.QUEST_TURNED_IN(questID, xp, money)
	NS.OnTurnIn(questID, xp, money)
end

function handlers.CHAT_MSG_COMBAT_XP_GAIN(text)
	NS.OnXPMessage(text)
end

function handlers.CHAT_MSG_LOOT(text)
	NS.OnLootMessage(text)
end

function handlers.CHAT_MSG_SKILL()
	skillsDirty = true
end

function handlers.SKILL_LINES_CHANGED()
	skillsDirty = true
end

function handlers.GET_ITEM_INFO_RECEIVED(itemID)
	NS.PricePending(itemID)
end

function handlers.UNIT_SPELLCAST_SENT(unit, target, castGUID, spellID)
	NS.OnCastSent(unit, target, castGUID, spellID)
end

function handlers.UNIT_SPELLCAST_SUCCEEDED(unit, castGUID, spellID)
	NS.OnCastSucceeded(unit, castGUID, spellID)
end

function handlers.UPDATE_SHAPESHIFT_FORM()
	NS.OnFormChanged()
end

function handlers.TAXIMAP_OPENED()
	NS.OnTaxiMap()
end

function handlers.UNIT_INVENTORY_CHANGED(unit)
	if Plain(unit) == "player" then
		NS.SampleAmmo()
	end
end

function handlers.PLAYER_LOGOUT()
	local s = Session()
	if s then
		s.last = Now()
	end
end

frame:SetScript("OnEvent", function(_, event, ...)
	Safe(event, handlers[event], ...)
end)
for event in pairs(handlers) do
	frame:RegisterEvent(event)
end
frame:SetScript("OnUpdate", function(_, elapsed)
	sinceTick = sinceTick + (elapsed or 0)
	if sinceTick >= TICK_SECONDS then
		sinceTick = 0
		Safe("Tick", NS.Tick)
	end
end)

-- Slash commands --------------------------------------------------------------

SLASH_GRINDMATRIX1 = "/grind"
SLASH_GRINDMATRIX2 = "/grindmatrix"
SlashCmdList.GRINDMATRIX = function(message)
	if not db then
		return
	end
	local command, rest = (message or ""):lower():match("^%s*(%S*)%s*(.-)%s*$")
	local tabs = { now = "Now", quests = "Quests", kills = "Kills", loot = "Loot", skills = "Skills", class = "Class", bests = "Bests" }
	if command == "" then
		NS.TogglePanel()
	elseif tabs[command] then
		NS.tab = tabs[command]
		NS.ShowPanel(true)
	elseif command == "new" then
		NS.StartSession()
		Print("started a new session. The last one is under History.")
	elseif command == "report" then
		NS.Report()
	elseif command == "history" then
		NS.tab = "History"
		NS.ShowPanel(true)
	elseif command == "bar" then
		db.barShown = not db.barShown
		Print("summary bar " .. (db.barShown and "shown" or "hidden") .. ".")
	elseif command == "lock" or command == "unlock" then
		db.locked = command == "lock"
		Print("summary bar " .. (db.locked and "locked (Shift drag still moves it)" or "unlocked, drag to move") .. ".")
	elseif command == "resume" then
		local minutes = tonumber(rest)
		if minutes and minutes >= 0 and minutes <= 240 then
			db.resumeMinutes = math.floor(minutes)
		elseif rest ~= "" then
			Print("give minutes from 0 to 240, for example /grind resume 15.")
		end
		Print(db.resumeMinutes > 0
			and ("a login within " .. db.resumeMinutes .. " minutes of your last logout carries the session on.")
			or "every login starts a fresh session.")
	elseif command == "clear" then
		if rest == "yes" then
			db.history = {}
			NS.viewing = nil
			Print("past sessions cleared.")
		else
			Print("type /grind clear yes to delete every past session.")
		end
	else
		Print("/grind (window) | loot | skills | class | bests | history | new | report | bar | lock | unlock | resume N | clear yes")
	end
	NS.UpdateBar()
	Safe("Refresh", NS.Refresh)
end

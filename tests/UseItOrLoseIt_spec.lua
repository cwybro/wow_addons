-- Run from the repo root: lua tests/run.lua

package.path = "tests/?.lua;" .. package.path
local T = require("support")
local test, equal, contains, lacks, plain = T.test, T.equal, T.contains, T.lacks, T.plain

----------------------------------------------------------------------
-- A fake WoW client
----------------------------------------------------------------------

local MEDAL, FUNDS, HONOR, SOULBOUND, SWORD, POTION, VENOMSTONE, HELM, OLD_SPARK, OLDER_SPARK =
    1, 2, 3, 4, 5, 6, 7, 8, 9, 10
local WARBOUND_BINDING, SOULBOUND_BINDING = 1, 3
local MEDAL_SPELL = 900
local BACKPACK, BAG, BANK_TAB, WARBAND_TAB = 0, 1, 6, 15
local DAY = 24 * 60 * 60

local ITEMS = {
    [MEDAL] = { name = "Medal of Conquest", expansion = 11, binding = WARBOUND_BINDING, spell = MEDAL_SPELL,
        text = { "Use: Gain 50 Conquest.\n\nMust be used during |cffffffffMidnight Season 2|r." } },
    [FUNDS] = { name = "Finery Funds", expansion = 11, binding = WARBOUND_BINDING,
        text = { '"Can be exchanged with Andra at The Bazaar in Silvermoon City for an outfit of your choice."' } },
    [HONOR] = { name = "Mark of Honor", expansion = 6, binding = WARBOUND_BINDING,
        text = { "Exchanged for legacy weapons and armor at Player vs. Player vendors." } },
    [SOULBOUND] = { name = "Soulbound Thing", expansion = 11, binding = SOULBOUND_BINDING, text = { "Use: Nothing." } },
    [SWORD] = { name = "Warbound Sword", expansion = 11, binding = WARBOUND_BINDING, equippable = true, text = {} },
    [POTION] = { name = "Warbound Potion", expansion = 11, binding = WARBOUND_BINDING, text = { "Use: Heal." } },
    [VENOMSTONE] = { name = "Ascendant Venomstone", expansion = 11, binding = SOULBOUND_BINDING, text = {
        "Midnight Season 2",
        "Use: Consume 10 Ascendant Venomstones to increase the item level of an item from Midnight Season 2.",
        '"Acquired from powerful Midnight Season 2 enemies."' } },
    [HELM] = { name = "Season Helm", expansion = 11, binding = SOULBOUND_BINDING, equippable = true,
        text = { "Midnight Season 2" } },
    [OLD_SPARK] = { name = "Spark of Radiance", expansion = 11, binding = SOULBOUND_BINDING,
        text = { "Midnight Season 1" } },
    [OLDER_SPARK] = { name = "Splintered Spark of Dreams", expansion = 9, binding = SOULBOUND_BINDING,
        text = { "Dragonflight Season 3" } },
}

local game           -- the client's state; replaced before each test
local chat = {}      -- lines printed since the last call to Chat()
local timers = {}
local frames = {}
local tooltipLines = {}

T.setup = function()
    game = {
        bags = {},             -- [bag] = { { itemID, count }, ... }
        now = 1000000000,
        pvpSeason = 42,
        displaySeason = 2,
        inCombat = false,
        shift = false,
        uncached = {},         -- [itemID] = true while the item hasn't loaded
        spellLoaded = true,
        spellCanLoad = true,
        slotReads = 0,         -- how many bag slots the addon has looked at
    }
    chat, timers, frames, tooltipLines = {}, {}, {}, {}
    UseItOrLoseItDB, UseItOrLoseItFrame, UseItOrLoseItMinimapButton = nil, nil, nil
end

print = function(line) chat[#chat + 1] = line end
time = function() return game.now end
date = function() return "2026-12-29" end
tinsert = table.insert
strtrim = function(text) return (text:gsub("^%s+", ""):gsub("%s+$", "")) end
math.atan2 = math.atan2 or math.atan -- removed after Lua 5.2

Enum = {
    TooltipDataLineType = { ItemBinding = 20 },
    TooltipDataItemBinding = { Account = WARBOUND_BINDING, BnetAccount = 2, Soulbound = SOULBOUND_BINDING,
        BindToAccount = 4, BindToBnetAccount = 5, BindOnPickup = 6 },
    BagIndex = { ReagentBag = 5 },
    BankType = { Character = 0, Account = 2 },
}
EXPANSION_NAME11 = "Midnight"
RAID_CLASS_COLORS, ITEM_QUALITY_COLORS, SlashCmdList, UISpecialFrames = {}, {}, {}, {}

C_Timer = { After = function(_, callback) timers[#timers + 1] = callback end }
C_Item = {
    IsEquippableItem = function(itemID) return ITEMS[itemID].equippable or false end,
    IsItemDataCachedByID = function(itemID) return not game.uncached[itemID] end,
    RequestLoadItemDataByID = function() end,
    GetItemSpell = function(itemID)
        if ITEMS[itemID].spell then return "spell", ITEMS[itemID].spell end
    end,
    GetItemInfo = function(itemID)
        local item = ITEMS[itemID]
        return item.name, "link", 3, 1, 1, "", "", 1, "", 100 + itemID, 0, 0, 0, 1, item.expansion
    end,
}
C_Spell = {
    IsSpellDataCached = function() return game.spellLoaded end,
    RequestLoadSpellData = function() game.spellLoaded = game.spellCanLoad end,
}
C_Container = {
    GetContainerNumSlots = function(bag) return game.bags[bag] and 6 or 0 end,
    GetContainerItemInfo = function(bag, slot)
        game.slotReads = game.slotReads + 1
        local stack = game.bags[bag][slot]
        return stack and { itemID = stack[1], stackCount = stack[2], iconFileID = 1 }
    end,
}
C_TooltipInfo = {
    GetBagItem = function(bag, slot)
        local item = ITEMS[game.bags[bag][slot][1]]
        local lines = { { type = 0, leftText = item.name }, { type = 20, bonding = item.binding, leftText = "" } }
        -- "Use:" text is missing until its spell has loaded.
        if not item.spell or game.spellLoaded then
            for _, text in ipairs(item.text) do lines[#lines + 1] = { type = 0, leftText = text } end
        end
        return { lines = lines }
    end,
}
C_Bank = {
    CanViewBank = function() return true end,
    FetchPurchasedBankTabIDs = function(bankType)
        return bankType == Enum.BankType.Character and { BANK_TAB } or { WARBAND_TAB }
    end,
}
C_MythicPlus = { GetCurrentUIDisplaySeason = function() return game.displaySeason end }
GetCurrentArenaSeason = function() return game.pvpSeason end
GetExpansionLevel = function() return 11 end
InCombatLockdown = function() return game.inCombat end
IsShiftKeyDown = function() return game.shift end
UnitName = function() return game.character end
UnitClass = function() return "Class", "CLASS" end
GetRealmName = function() return "Realm" end
GetCursorPosition = function() return 500, 600 end

GameTooltip = T.widget()
GameTooltip.AddDoubleLine = function(_, left) tooltipLines[#tooltipLines + 1] = plain(left) end
GameTooltip_Hide = function() end
Minimap = T.widget()
Minimap.GetWidth = function() return 200 end
Minimap.GetEffectiveScale = function() return 1 end
Minimap.GetCenter = function() return 500, 500 end
CreateFrame = function(_, name)
    local frame = T.widget()
    frames[#frames + 1] = frame
    if name then _G[name] = frame end
    return frame
end

----------------------------------------------------------------------
-- Driving the addon
----------------------------------------------------------------------

local function RunTimers()
    for _ = 1, 20 do
        local due = timers
        timers = {}
        if #due == 0 then return end
        for _, callback in ipairs(due) do callback() end
    end
    error("timers never settled")
end

local function Fire(event, ...)
    frames[1].scripts.OnEvent(frames[1], event, ...) -- the addon's event frame
    RunTimers()
end

local function Login(character, bags)
    game.character = character
    game.bags = bags or game.bags
    frames, timers = {}, {}
    T.load("addons/UseItOrLoseIt/UseItOrLoseIt.lua", "UseItOrLoseIt")
    Fire("ADDON_LOADED", "UseItOrLoseIt")
    Fire("PLAYER_ENTERING_WORLD", true)
end

-- Everything printed since the last call, without colours.
local function Chat()
    local text = plain(table.concat(chat, "\n"))
    chat = {}
    return text
end

local function Slash(command) SlashCmdList.USEITORLOSEIT(command) end

local function OpenWindow()
    Slash("")
    return UseItOrLoseItFrame
end

-- The names of the items the window lists, in order.
local function Listed()
    local names = {}
    for _, row in ipairs(UseItOrLoseItFrame.rows) do
        if row:IsShown() then names[#names + 1] = plain(row.name.text):match("^(.-) x%d") end
    end
    return table.concat(names, ", ")
end

local function ShowAll()
    local check = UseItOrLoseItFrame.showAll
    check:SetChecked(true)
    check.scripts.OnClick(check)
end

local function ClickRow(index, button)
    local row = UseItOrLoseItFrame.rows[index]
    row.scripts.OnClick(row, button)
end

local function ClickFilter(index)
    local button = UseItOrLoseItFrame.filters[index]
    button.scripts.OnClick(button)
end

----------------------------------------------------------------------
-- Finding items
----------------------------------------------------------------------

test("reminds about season items and exchange tokens at login", function()
    Login("Healer", { [BACKPACK] = { { MEDAL, 3 }, { MEDAL, 2 }, { FUNDS, 1 } } })
    local text = Chat()
    contains(text, "Medal of Conquest x5 - you have 5")
    contains(text, "Finery Funds x1 - you have 1")
end)

test("leaves out gear, plain soulbound items and old-expansion tokens", function()
    Login("Healer", { [BACKPACK] = { { SWORD, 1 }, { HELM, 1 }, { SOULBOUND, 1 }, { POTION, 1 }, { HONOR, 20 } } })
    equal(Chat(), "")
end)

test("waits for Use: text before deciding an item has no season", function()
    game.spellLoaded = false
    Login("Healer", { [BACKPACK] = { { MEDAL, 5 } } })
    contains(Chat(), "Medal of Conquest x5")
    equal(UseItOrLoseItDB.items[MEDAL].season, "Midnight Season 2")
end)

test("still counts an item whose Use: text never loads", function()
    game.spellLoaded, game.spellCanLoad = false, false
    Login("Healer", { [BACKPACK] = { { MEDAL, 5 } } })
    equal(UseItOrLoseItDB.chars["Healer-Realm"].bags[MEDAL], 5)
end)

test("picks up an item that loads late", function()
    game.uncached[POTION] = true
    Login("Healer", { [BACKPACK] = { { POTION, 1 } } })
    equal(UseItOrLoseItDB.chars["Healer-Realm"].bags[POTION], nil)
    game.uncached[POTION] = nil
    Fire("BAG_UPDATE_DELAYED")
    equal(UseItOrLoseItDB.chars["Healer-Realm"].bags[POTION], 1)
end)

----------------------------------------------------------------------
-- Keeping saved counts right
----------------------------------------------------------------------

test("shows an alt what other characters and banks hold", function()
    Login("Healer", { [BACKPACK] = { { MEDAL, 5 } }, [BANK_TAB] = { { MEDAL, 1 } }, [WARBAND_TAB] = { { MEDAL, 2 } } })
    Fire("BANKFRAME_OPENED")
    Chat()
    Login("Rogue", { [BACKPACK] = {} })
    contains(Chat(), "Medal of Conquest x8 - Warband Bank and 2 more")
    Slash("list")
    contains(Chat(), "Warband Bank x2, Healer x5, Healer (bank) x1")
end)

test("counts this character's bags and bank together in the login reminder", function()
    Login("Healer", { [BACKPACK] = { { MEDAL, 5 } }, [BANK_TAB] = { { MEDAL, 1 } }, [WARBAND_TAB] = {} })
    Fire("BANKFRAME_OPENED")
    Login("Rogue", { [BACKPACK] = { { MEDAL, 3 } } })
    Chat()
    Login("Healer", { [BACKPACK] = { { MEDAL, 5 } } })
    contains(Chat(), "Medal of Conquest x9 - you have 6")
end)

test("names the only holder in the login reminder", function()
    Login("Healer", { [BACKPACK] = { { MEDAL, 5 } } })
    Chat()
    Login("Rogue", { [BACKPACK] = {} })
    contains(Chat() .. "\n", "Medal of Conquest x5 - Healer\n")
end)

test("keeps bank counts when a tab hasn't loaded or the bank is closed", function()
    Login("Healer", { [BACKPACK] = {}, [BANK_TAB] = { { MEDAL, 1 } }, [WARBAND_TAB] = { { FUNDS, 2 } } })
    Fire("BANKFRAME_OPENED")
    game.bags[WARBAND_TAB] = nil
    Fire("BAG_UPDATE_DELAYED")
    equal(UseItOrLoseItDB.warband[FUNDS], 2)
    Fire("BANKFRAME_CLOSED")
    game.bags[BANK_TAB] = nil
    Fire("BAG_UPDATE_DELAYED")
    equal(UseItOrLoseItDB.chars["Healer-Realm"].bank[MEDAL], 1)
end)

test("waits until combat ends to scan", function()
    Login("Healer", { [BACKPACK] = { { MEDAL, 5 } } })
    game.inCombat = true
    game.bags[BACKPACK] = {}
    Fire("BAG_UPDATE_DELAYED")
    equal(UseItOrLoseItDB.chars["Healer-Realm"].bags[MEDAL], 5)
    game.inCombat = false
    Fire("PLAYER_REGEN_ENABLED")
    equal(UseItOrLoseItDB.chars["Healer-Realm"].bags[MEDAL], nil)
end)

test("forgets a character, but not the one being played", function()
    Login("Healer", { [BACKPACK] = {} })
    Login("Rogue", { [BACKPACK] = {} })
    Slash("forget healer-realm")
    equal(UseItOrLoseItDB.chars["Healer-Realm"], nil)
    Slash("forget rogue-realm")
    contains(Chat(), "can't forget")
end)

----------------------------------------------------------------------
-- Soulbound season items
----------------------------------------------------------------------

test("reminds about soulbound items once a week", function()
    Login("Main", { [BACKPACK] = { { VENOMSTONE, 21 } } })
    contains(Chat(), "Ascendant Venomstone x21 (2 uses ready) - you have 21")
    game.now = game.now + 6 * DAY
    Login("Main")
    lacks(Chat(), "Venomstone")
    game.now = game.now + 2 * DAY
    Login("Main")
    contains(Chat(), "Venomstone")
end)

test("doesn't pool soulbound items across characters", function()
    Login("Main", { [BACKPACK] = { { VENOMSTONE, 9 } } })
    Login("Alt", { [BACKPACK] = { { VENOMSTONE, 9 } } })
    lacks(Chat(), "Venomstone")
    OpenWindow()
    contains(UseItOrLoseItFrame.rows[1].name.text, "needs 10")
end)

test("only suggests banking items that can go in the Warband Bank", function()
    Login("Main", { [BACKPACK] = { { VENOMSTONE, 21 }, { MEDAL, 5 } }, [BANK_TAB] = {}, [WARBAND_TAB] = {} })
    Chat()
    Fire("BANKFRAME_OPENED")
    local text = Chat()
    contains(text, "Medal of Conquest x5")
    lacks(text, "Venomstone")
end)

----------------------------------------------------------------------
-- Past seasons
----------------------------------------------------------------------

test("doesn't treat leftovers from earlier seasons as current", function()
    Login("Main", { [BACKPACK] = { { OLD_SPARK, 3 }, { OLDER_SPARK, 1 } } })
    equal(Chat(), "")
    OpenWindow()
    equal(Listed(), "")
    ShowAll()
    equal(Listed(), "Spark of Radiance, Splintered Spark of Dreams")
end)

test("stops reminding when the season changes", function()
    Login("Main", { [BACKPACK] = { { MEDAL, 5 } } })
    Chat()
    game.displaySeason = 3
    Login("Main")
    equal(Chat(), "")
end)

test("falls back to the PvP season when the game reports no season name", function()
    game.displaySeason = nil
    Login("Main", { [BACKPACK] = { { MEDAL, 5 } } })
    contains(Chat(), "Medal of Conquest")
    game.pvpSeason = 43
    Login("Main")
    equal(Chat(), "")
end)

----------------------------------------------------------------------
-- Window, filters and overrides
----------------------------------------------------------------------

local MIXED_BAGS = {
    [BACKPACK] = { { MEDAL, 5 }, { FUNDS, 1 }, { HONOR, 9 }, { POTION, 1 } },
    [BAG] = { { VENOMSTONE, 21 }, { OLD_SPARK, 3 }, { OLDER_SPARK, 1 } },
}

test("filters by expansion and season, and remembers the choice", function()
    Login("Main", MIXED_BAGS)
    OpenWindow()
    ShowAll()
    ClickFilter(2)
    equal(Listed(), "Medal of Conquest, Ascendant Venomstone, Finery Funds, Spark of Radiance, Warbound Potion")
    ClickFilter(3)
    equal(Listed(), "Medal of Conquest, Ascendant Venomstone")
    Login("Alt", { [BACKPACK] = {} })
    equal(UseItOrLoseItDB.filter, "season")
end)

test("searches items and characters, including hidden sections", function()
    Login("Main", MIXED_BAGS)
    Slash("find VENOM")
    equal(Listed(), "Ascendant Venomstone")
    Slash("find potion")
    equal(Listed(), "Warbound Potion")
    Slash("find 100%") -- not treated as a pattern
    equal(Listed(), "")
    equal(UseItOrLoseItFrame.empty:IsShown(), true)
    Slash("find main")
    contains(Listed(), "Medal of Conquest")
end)

test("pins, mutes and ignores items, and undoes it", function()
    Login("Main", { [BACKPACK] = { { MEDAL, 5 } } })
    OpenWindow()
    ClickRow(1, "LeftButton")
    equal(UseItOrLoseItDB.overrides[MEDAL], "pin")
    game.shift = true
    ClickRow(1, "LeftButton")
    equal(UseItOrLoseItDB.overrides[MEDAL], "mute")
    ClickRow(1, "LeftButton")
    equal(UseItOrLoseItDB.overrides[MEDAL], nil)
    ClickRow(1, "RightButton")
    equal(UseItOrLoseItDB.overrides[MEDAL], "ignore")
    equal(Listed(), "")
end)

test("doesn't remind about muted items", function()
    Login("Main", { [BACKPACK] = { { MEDAL, 5 }, { VENOMSTONE, 21 } } })
    UseItOrLoseItDB.overrides = { [MEDAL] = "mute", [VENOMSTONE] = "mute" }
    game.now = game.now + 8 * DAY
    Chat()
    Login("Main")
    equal(Chat(), "")
end)

test("lists pins, then season items, then tokens in the minimap tooltip", function()
    Login("Main", MIXED_BAGS)
    UseItOrLoseItDB.overrides[POTION] = "pin"
    local button = UseItOrLoseItMinimapButton
    button.scripts.OnEnter(button)
    equal(table.concat(tooltipLines, ", "),
        "Warbound Potion, Ascendant Venomstone, Medal of Conquest, Finery Funds")
end)

test("moves and hides the minimap button", function()
    Login("Main", { [BACKPACK] = {} })
    local button = UseItOrLoseItMinimapButton
    button.scripts.OnDragStart(button)
    button.scripts.OnUpdate(button)
    button.scripts.OnDragStop(button)
    equal(math.floor(UseItOrLoseItDB.minimapAngle + 0.5), 90)
    equal(button.scripts.OnUpdate, nil)
    Slash("minimap")
    equal(button:IsShown(), false)
end)

----------------------------------------------------------------------
-- Performance
----------------------------------------------------------------------

test("scans once for a burst of bag events", function()
    Login("Main", MIXED_BAGS)
    game.slotReads = 0
    Fire("BAG_UPDATE_DELAYED")
    local oneScan = game.slotReads
    game.slotReads = 0
    for _ = 1, 50 do frames[1].scripts.OnEvent(frames[1], "BAG_UPDATE_DELAYED") end
    RunTimers()
    equal(game.slotReads, oneScan)
end)

T.finish()

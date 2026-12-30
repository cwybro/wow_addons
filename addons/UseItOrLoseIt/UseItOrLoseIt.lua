-- UseItOrLoseIt: track warbound and season items that are easy to forget until
-- the season or expansion they belong to is over.

local ADDON_NAME = ...
local PREFIX = "|cff33ccffUse It or Lose It|r: "

-- Items are recognised by tooltip wording rather than by ID, because Blizzard
-- makes a new item each season (every "Medal of Conquest" has its own ID).
-- These patterns are English; on other clients, pin items by hand instead.
local SEASON_PATTERNS = {
    "used during ([^%.]-Season %d+)",
    "end of ([^%.]-Season %d+)",
    "^(%a[^%.]- Season %d+)$", -- a line of its own, under the item's name
}
local PER_USE_PATTERN = "Consume (%d+) " -- "Consume 10 Ascendant Venomstones to..."
local EXCHANGE_PATTERN = "[Ee]xchanged? "

local LINE_BINDING = Enum.TooltipDataLineType.ItemBinding
local Binding = Enum.TooltipDataItemBinding
local WARBOUND = {
    [Binding.Account] = true,
    [Binding.BnetAccount] = true,
    [Binding.BindToAccount] = true,
    [Binding.BindToBnetAccount] = true,
}
local SOULBOUND = {
    [Binding.Soulbound] = true,
    [Binding.BindOnPickup] = true,
}

local LAST_BAG = Enum.BagIndex.ReagentBag
local WARBAND = "Warband Bank"
local MAX_SCAN_RETRIES = 5
local MAX_REMINDER_LINES = 6
local SOULBOUND_REMINDER_INTERVAL = 7 * 24 * 60 * 60 -- one week, in seconds

local db                    -- UseItOrLoseItDB
local me                    -- this character's entry in db.chars
local myKey                 -- "Name-Realm"
local bankOpen = false
local bankReminderShown = false
local scanRetries = 0
local UI                    -- main frame (created lazily)
local UpdateUI              -- forward decl

local function Print(msg) print(PREFIX .. msg) end

----------------------------------------------------------------------
-- Classifying items
----------------------------------------------------------------------

local function CurrentSeason()
    return GetCurrentArenaSeason and GetCurrentArenaSeason() or 0
end

-- Updates db.items for a warbound item or a soulbound season item. Returns
-- whether the item is one of those, or nil if the client hasn't loaded the item yet. On the last try, missing
-- "Use:" text is tolerated so the item is at least counted.
local function Inspect(bag, slot, info, lastTry)
    local itemID = info.itemID
    if C_Item.IsEquippableItem(itemID) then return false end
    if not C_Item.IsItemDataCachedByID(itemID) then
        C_Item.RequestLoadItemDataByID(itemID)
        return nil
    end
    -- "Use:" text, where the season is named, loads separately from the item.
    local _, spellID = C_Item.GetItemSpell(itemID)
    if spellID and not lastTry and not C_Spell.IsSpellDataCached(spellID) then
        C_Spell.RequestLoadSpellData(spellID)
        return nil
    end
    local data = C_TooltipInfo.GetBagItem(bag, slot)
    if not data or not data.lines then return nil end

    local warbound, soulbound, season, note, perUse = false, false, nil, nil, nil
    for _, line in ipairs(data.lines) do
        if line.type == LINE_BINDING then
            warbound = warbound or WARBOUND[line.bonding] or false
            soulbound = soulbound or SOULBOUND[line.bonding] or false
        end
        local text = (line.leftText or ""):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""):gsub("%s+", " ")
        for _, pattern in ipairs(SEASON_PATTERNS) do
            season = season or text:match(pattern)
        end
        perUse = perUse or tonumber(text:match(PER_USE_PATTERN))
        if not note and text:find(EXCHANGE_PATTERN) then
            note = text:gsub('^[%s"]+', ""):gsub('[%s"]+$', "")
        end
    end
    if not warbound and not (soulbound and season) then return false end

    local name, _, quality, _, _, _, _, _, _, icon, _, _, _, _, expansion = C_Item.GetItemInfo(itemID)
    local item = db.items[itemID] or {}
    db.items[itemID] = item
    -- Scans that give up waiting for text can miss the season line, so that
    -- doesn't erase one we already know, unless the item itself changed
    -- (unused medals turn into "Cracked" ones once their season ends).
    if item.name and name and item.name ~= name then
        item.season, item.seasonID, item.note, item.perUse = nil, nil, nil, nil
    end
    item.name = name or item.name or info.itemName or ("item:" .. itemID)
    item.quality = quality or item.quality or 1
    item.icon = icon or item.icon or info.iconFileID
    item.expansion = expansion or item.expansion
    item.note = note or item.note
    item.perUse = perUse or item.perUse
    item.soulbound = not warbound
    item.season = season or item.season
    if item.season and not item.seasonID and CurrentSeason() > 0 then
        item.seasonID = CurrentSeason()
    end
    return true
end

-- "Midnight Season 2", built the way Blizzard's Mythic+ window titles itself,
-- or nil if the game doesn't report a season.
local function CurrentSeasonName()
    local number = C_MythicPlus.GetCurrentUIDisplaySeason()
    local expansion = _G["EXPANSION_NAME" .. GetExpansionLevel()]
    return number and expansion and ("%s Season %d"):format(expansion, number)
end

local function IsSeasonOver(item)
    if not item.season then return false end
    local current = CurrentSeasonName()
    if current then return item.season:sub(-#current) ~= current end
    -- Otherwise, see if the PvP season moved on since the item was first seen.
    local now = CurrentSeason()
    return item.seasonID ~= nil and now > 0 and now ~= item.seasonID
end

-- The window's filter buttons.
local FILTERS = {
    { key = "all", label = "All", matches = function() return true end },
    { key = "expansion", label = "Current expansion", matches = function(item)
        return item.expansion == GetExpansionLevel()
    end },
    { key = "season", label = "Current season", matches = function(item)
        return item.season ~= nil and not IsSeasonOver(item)
    end },
}

-- "season", "soulbound", "token", "pinned", "past", "other" or "ignored"
local function Category(itemID)
    local override, item = db.overrides[itemID], db.items[itemID]
    if override == "ignore" then return "ignored" end
    if IsSeasonOver(item) then return override == "pin" and "pinned" or "past" end
    if item.soulbound then return "soulbound" end
    if item.season then return "season" end
    if item.note then return "token" end
    if override == "pin" then return "pinned" end
    return "other"
end

-- Worth a chat reminder at every login: a live warbound season item, a token
-- from the current expansion, or anything pinned by hand.
local function IsUrgent(itemID)
    local item, category, override = db.items[itemID], Category(itemID), db.overrides[itemID]
    if category == "ignored" or override == "mute" then return false end
    if override == "pin" then return true end
    return category == "season"
        or (category == "token" and item.expansion == GetExpansionLevel())
end

-- Soulbound season items are often saved up on purpose, so they get a quieter
-- reminder, and only once a character has enough of them to use.
local function IsSoulboundReady(itemID, entry)
    return Category(itemID) == "soulbound" and db.overrides[itemID] == nil
        and entry.uses > 0
end

----------------------------------------------------------------------
-- Scanning
----------------------------------------------------------------------

-- Returns {itemID = count} and whether every item could be read. Returns nil
-- if a tab that must have slots reports none (its contents haven't loaded).
local function ScanContainers(bags, mustHaveSlots, lastTry)
    local counts, complete = {}, true
    for _, bag in ipairs(bags) do
        local slots = C_Container.GetContainerNumSlots(bag) or 0
        if slots == 0 and mustHaveSlots then return nil, false end
        for slot = 1, slots do
            local info = C_Container.GetContainerItemInfo(bag, slot)
            if info and info.itemID then
                local warbound = Inspect(bag, slot, info, lastTry)
                if warbound then
                    counts[info.itemID] = (counts[info.itemID] or 0) + info.stackCount
                elseif warbound == nil then
                    complete = false
                end
            end
        end
    end
    return counts, complete
end

local function CarriedBags()
    local bags = {}
    for bag = 0, LAST_BAG do bags[#bags + 1] = bag end
    return bags
end

local ScheduleScan -- forward decl
local RemindAtBank -- forward decl

local function Scan()
    if not me then return end
    if InCombatLockdown() then return end -- PLAYER_REGEN_ENABLED rescans

    local allComplete = true
    local lastTry = scanRetries >= MAX_SCAN_RETRIES
    -- Keep the previous snapshot rather than storing a half-loaded one.
    local function Store(owner, key, bags, mustHaveSlots)
        local counts, complete = ScanContainers(bags, mustHaveSlots, lastTry)
        if counts and (complete or lastTry) then owner[key] = counts end
        allComplete = allComplete and complete
    end

    Store(me, "bags", CarriedBags(), false)
    me.lastSeen = time()
    if bankOpen then
        -- A remote warband bank can be viewed without the character bank.
        if C_Bank.CanViewBank(Enum.BankType.Character) then
            Store(me, "bank", C_Bank.FetchPurchasedBankTabIDs(Enum.BankType.Character), true)
        end
        if C_Bank.CanViewBank(Enum.BankType.Account) then
            Store(db, "warband", C_Bank.FetchPurchasedBankTabIDs(Enum.BankType.Account), true)
        end
    end

    if allComplete or lastTry then
        scanRetries = 0
        if bankOpen then RemindAtBank() end
    else
        scanRetries = scanRetries + 1
        ScheduleScan(1)
    end
    UpdateUI()
end

-- Bag events come in bursts; coalesce them.
local scanPending = false
ScheduleScan = function(delay)
    if scanPending then return end
    scanPending = true
    C_Timer.After(delay or 0.3, function()
        scanPending = false
        Scan()
    end)
end

----------------------------------------------------------------------
-- Who has what
----------------------------------------------------------------------

local function CharLabel(key)
    local char = db.chars[key]
    local color = RAID_CLASS_COLORS[char.class]
    local name = char.realm == me.realm and char.name or key
    return color and color:WrapTextInColorCode(name) or name
end

-- Returns {itemID = {total = n, uses = n, holders = {{label, count}, ...}}},
-- listing the current character first, then the warband bank, then everyone
-- else. "uses" is how many times the item can be used with what's on hand;
-- soulbound items can't be pooled, so each character counts separately.
local function Collect()
    local found = {}
    local function Add(counts, label)
        for itemID, count in pairs(counts or {}) do
            if db.items[itemID] then
                local entry = found[itemID] or { total = 0, uses = 0, holders = {} }
                found[itemID] = entry
                entry.total = entry.total + count
                entry.holders[#entry.holders + 1] = { label = label, count = count }
            end
        end
    end
    local function AddChar(key)
        local bags, bank = db.chars[key].bags or {}, db.chars[key].bank or {}
        Add(bags, CharLabel(key))
        Add(bank, CharLabel(key) .. " (bank)")
        for itemID, entry in pairs(found) do
            local item = db.items[itemID]
            if item.soulbound then
                local count = (bags[itemID] or 0) + (bank[itemID] or 0)
                entry.uses = entry.uses + math.floor(count / (item.perUse or 1))
            end
        end
    end

    AddChar(myKey)
    Add(db.warband, "|cff00ccff" .. WARBAND .. "|r")
    local others = {}
    for key in pairs(db.chars) do
        if key ~= myKey then others[#others + 1] = key end
    end
    table.sort(others)
    for _, key in ipairs(others) do AddChar(key) end
    for itemID, entry in pairs(found) do
        local item = db.items[itemID]
        if not item.soulbound then entry.uses = math.floor(entry.total / (item.perUse or 1)) end
    end
    return found
end

local function HoldersText(entry)
    local parts = {}
    for i, holder in ipairs(entry.holders) do
        parts[i] = ("%s x%d"):format(holder.label, holder.count)
    end
    return table.concat(parts, ", ")
end

local function ItemName(itemID)
    local item = db.items[itemID]
    local color = ITEM_QUALITY_COLORS[item.quality]
    return (color and color.hex or "|cffffffff") .. item.name .. "|r"
end

-- "2 uses ready" or "needs 10", for items consumed several at a time.
local function UsesText(itemID, entry)
    local perUse = db.items[itemID].perUse or 1
    if perUse == 1 then return nil end
    if entry.uses == 0 then return "needs " .. perUse end
    return ("%d use%s ready"):format(entry.uses, entry.uses == 1 and "" or "s")
end

local function TagText(itemID)
    local item = db.items[itemID]
    if item.season then
        if IsSeasonOver(item) then return "|cffff4040" .. item.season .. " (season over)|r" end
        return "|cffff8000" .. item.season .. "|r"
    end
    local expansion = item.expansion and _G["EXPANSION_NAME" .. item.expansion]
    return expansion and ("|cff999999" .. expansion .. "|r") or ""
end

-- Lists pins first, then items with a season deadline, then everything else.
local function UrgencyRank(itemID)
    if db.overrides[itemID] == "pin" then return 1 end
    return db.items[itemID].season and 2 or 3
end

-- Sorted by name, or by urgency and then name.
local function SortedIDs(found, include, byUrgency)
    local ids = {}
    for itemID in pairs(found) do
        if include(itemID) then ids[#ids + 1] = itemID end
    end
    table.sort(ids, function(a, b)
        if byUrgency then
            local rankA, rankB = UrgencyRank(a), UrgencyRank(b)
            if rankA ~= rankB then return rankA < rankB end
        end
        local nameA, nameB = db.items[a].name, db.items[b].name
        if nameA ~= nameB then return nameA < nameB end
        return a < b
    end)
    return ids
end

----------------------------------------------------------------------
-- Reminders
----------------------------------------------------------------------

local function PrintItems(ids, describe)
    for i, itemID in ipairs(ids) do
        if i > MAX_REMINDER_LINES then
            print(("  ...and %d more, see /uiol"):format(#ids - MAX_REMINDER_LINES))
            return
        end
        print("  " .. describe(itemID))
    end
end

local function DescribeHoldings(found)
    return function(itemID)
        local tag, uses = TagText(itemID), UsesText(itemID, found[itemID])
        return ("%s%s: %s%s"):format(ItemName(itemID), tag ~= "" and (" - " .. tag) or "",
            HoldersText(found[itemID]), uses and (" (" .. uses .. ")") or "")
    end
end

-- Kept to one chat line per item; the window has the full breakdown.
local function SummarizeHoldings(found)
    return function(itemID)
        local entry = found[itemID]
        local mine = ((me.bags or {})[itemID] or 0) + ((me.bank or {})[itemID] or 0)
        local where = mine > 0 and ("you have %d"):format(mine) or entry.holders[1].label
        if mine == 0 and #entry.holders > 1 then
            where = ("%s and %d more"):format(where, #entry.holders - 1)
        end
        local uses = UsesText(itemID, entry)
        return ("%s x%d%s - %s"):format(ItemName(itemID), entry.total, uses and (" (" .. uses .. ")") or "", where)
    end
end

local function RemindAtLogin()
    if not db.remind then return end
    local found = Collect()
    local ids = SortedIDs(found, IsUrgent, true)
    if #ids > 0 then
        Print("don't forget these (details: /uiol):")
        PrintItems(ids, SummarizeHoldings(found))
    end

    if time() - (db.soulboundRemindedAt or 0) < SOULBOUND_REMINDER_INTERVAL then return end
    local ready = SortedIDs(found, function(itemID) return IsSoulboundReady(itemID, found[itemID]) end)
    if #ready == 0 then return end
    db.soulboundRemindedAt = time()
    Print("soulbound season items ready to use (weekly reminder, shift-click one in /uiol to mute it):")
    PrintItems(ready, SummarizeHoldings(found))
end

-- At a bank, point out what this character could hand to the others.
RemindAtBank = function()
    if not db.remind or bankReminderShown then return end
    if not C_Bank.CanViewBank(Enum.BankType.Account) then return end
    bankReminderShown = true
    local ids = SortedIDs(me.bags or {}, function(itemID)
        return not db.items[itemID].soulbound and IsUrgent(itemID)
    end, true)
    if #ids == 0 then return end
    Print("you're carrying these. Put them in the Warband Bank if another character needs them:")
    PrintItems(ids, function(itemID)
        return ("%s x%d"):format(ItemName(itemID), me.bags[itemID])
    end)
end

----------------------------------------------------------------------
-- UI
----------------------------------------------------------------------

local WIDTH, ROW_HEIGHT, HEADER_HEIGHT = 480, 38, 24
local SECTIONS = {
    { key = "season",  title = "Use before the season ends" },
    { key = "soulbound", title = "Soulbound season items" },
    { key = "token",   title = "Exchange at a vendor" },
    { key = "pinned",  title = "Pinned" },
    { key = "past",    title = "Left over from past seasons", extra = true },
    { key = "other",   title = "Other warbound items", extra = true },
    { key = "ignored", title = "Ignored", extra = true },
}

local function ToggleOverride(itemID, value)
    db.overrides[itemID] = db.overrides[itemID] ~= value and value or nil
    UpdateUI()
end

local function Row_OnClick(self, button)
    if button == "RightButton" then
        ToggleOverride(self.itemID, "ignore")
    elseif IsShiftKeyDown() then
        ToggleOverride(self.itemID, "mute")
    else
        ToggleOverride(self.itemID, "pin")
    end
end

local function Row_OnEnter(self)
    local override = db.overrides[self.itemID]
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:SetItemByID(self.itemID)
    GameTooltip:AddLine(" ")
    for _, holder in ipairs(self.entry.holders) do
        GameTooltip:AddDoubleLine(holder.label, holder.count, 1, 1, 1, 1, 1, 1)
    end
    GameTooltip:AddLine(" ")
    GameTooltip:AddLine(override == "pin" and "Left-click to unpin" or "Left-click to pin (remind me at every login)", 0.6, 0.6, 0.6)
    GameTooltip:AddLine(override == "mute" and "Shift-click to unmute" or "Shift-click to mute (keep listed, no reminders)", 0.6, 0.6, 0.6)
    GameTooltip:AddLine(override == "ignore" and "Right-click to stop ignoring" or "Right-click to ignore", 0.6, 0.6, 0.6)
    GameTooltip:Show()
end

local function CreateRow(parent)
    local row = CreateFrame("Button", nil, parent)
    row:SetSize(WIDTH - 60, ROW_HEIGHT)
    row:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    row:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")

    row.icon = row:CreateTexture(nil, "ARTWORK")
    row.icon:SetSize(30, 30)
    row.icon:SetPoint("LEFT", 2, 0)

    row.tag = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    row.tag:SetPoint("TOPRIGHT", -4, -5)

    row.name = row:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    row.name:SetPoint("TOPLEFT", row.icon, "TOPRIGHT", 8, -1)
    row.name:SetPoint("RIGHT", row.tag, "LEFT", -6, 0)
    row.name:SetJustifyH("LEFT")
    row.name:SetWordWrap(false)

    row.holders = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    row.holders:SetPoint("BOTTOMLEFT", row.icon, "BOTTOMRIGHT", 8, 1)
    row.holders:SetPoint("RIGHT", -4, 0)
    row.holders:SetJustifyH("LEFT")
    row.holders:SetWordWrap(false)

    row:SetScript("OnClick", Row_OnClick)
    row:SetScript("OnEnter", Row_OnEnter)
    row:SetScript("OnLeave", GameTooltip_Hide)
    return row
end

local function MakeCheck(parent, text, key)
    local check = CreateFrame("CheckButton", nil, parent, "UICheckButtonTemplate")
    check:SetSize(24, 24)
    check:SetScript("OnClick", function(self)
        db[key] = self:GetChecked() and true or false
        UpdateUI()
    end)
    local label = check:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    label:SetPoint("LEFT", check, "RIGHT", 2, 1)
    label:SetText(text)
    return check
end

local function CreateUI()
    local f = CreateFrame("Frame", "UseItOrLoseItFrame", UIParent, "BackdropTemplate")
    f:SetSize(WIDTH, 480)
    f:SetPoint("CENTER")
    f:SetFrameStrata("DIALOG")
    f:SetBackdrop({
        bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
        edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
        tile = true, tileSize = 32, edgeSize = 32,
        insets = { left = 11, right = 12, top = 12, bottom = 11 },
    })
    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", f.StartMoving)
    f:SetScript("OnDragStop", f.StopMovingOrSizing)
    f:SetClampedToScreen(true)
    f:Hide()
    tinsert(UISpecialFrames, "UseItOrLoseItFrame") -- close with Escape

    local title = f:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    title:SetPoint("TOP", 0, -18)
    title:SetText("Use It or Lose It")

    local close = CreateFrame("Button", nil, f, "UIPanelCloseButton")
    close:SetPoint("TOPRIGHT", -6, -6)

    f.search = CreateFrame("EditBox", nil, f, "SearchBoxTemplate")
    f.search:SetSize(WIDTH - 72, 20)
    f.search:SetPoint("TOPLEFT", 30, -46)
    f.search:SetAutoFocus(false)
    f.search:HookScript("OnTextChanged", function() UpdateUI() end)

    f.filters = {}
    for i, filter in ipairs(FILTERS) do
        local button = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
        button:SetSize(134, 22)
        button:SetPoint("TOPLEFT", 24 + (i - 1) * 140, -72)
        button:SetText(filter.label)
        button:SetScript("OnClick", function()
            db.filter = filter.key
            UpdateUI()
        end)
        f.filters[i] = button
    end

    local scroll = CreateFrame("ScrollFrame", nil, f, "UIPanelScrollFrameTemplate")
    scroll:SetPoint("TOPLEFT", 20, -102)
    scroll:SetPoint("BOTTOMRIGHT", -38, 68)
    f.content = CreateFrame("Frame", nil, scroll)
    f.content:SetSize(WIDTH - 60, 1)
    scroll:SetScrollChild(f.content)

    f.empty = f.content:CreateFontString(nil, "OVERLAY", "GameFontDisable")
    f.empty:SetPoint("TOPLEFT", 8, -12)
    f.empty:SetWidth(WIDTH - 80)
    f.empty:SetJustifyH("LEFT")

    f.status = f:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    f.status:SetPoint("BOTTOMLEFT", 24, 48)

    f.showAll = MakeCheck(f, "Show other, past and ignored items", "showAll")
    f.showAll:SetPoint("BOTTOMLEFT", 20, 18)
    f.remind = MakeCheck(f, "Remind me at login and at the bank", "remind")
    f.remind:SetPoint("BOTTOMLEFT", 240, 18)

    f.rows, f.headers = {}, {}
    f:SetScript("OnShow", function() UpdateUI() end)
    return f
end

-- Matches the item's name, its season or expansion, or who has it.
local function MatchesSearch(itemID, entry, search)
    local text = table.concat({ ItemName(itemID), TagText(itemID), HoldersText(entry) }, "\n")
    text = text:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""):lower()
    return text:find(search, 1, true) ~= nil
end

local OVERRIDE_LABELS = { pin = " |cffffd100(pinned)|r", mute = " |cff999999(muted)|r" }

UpdateUI = function()
    if not UI or not UI:IsShown() or not me then return end
    local found = Collect()
    local y, rowCount, headerCount = 0, 0, 0
    local search = strtrim(UI.search:GetText() or ""):lower()
    local filter = FILTERS[1]
    for i, candidate in ipairs(FILTERS) do
        if candidate.key == db.filter then
            filter = candidate
            UI.filters[i]:LockHighlight()
        else
            UI.filters[i]:UnlockHighlight()
        end
    end

    for _, section in ipairs(SECTIONS) do
        -- A search looks through the hidden sections too.
        local ids = (section.extra and not db.showAll and search == "") and {}
            or SortedIDs(found, function(itemID)
                return Category(itemID) == section.key and filter.matches(db.items[itemID])
                    and (search == "" or MatchesSearch(itemID, found[itemID], search))
            end)
        if #ids > 0 then
            headerCount = headerCount + 1
            local header = UI.headers[headerCount]
            if not header then
                header = UI.content:CreateFontString(nil, "OVERLAY", "GameFontNormal")
                UI.headers[headerCount] = header
            end
            header:SetPoint("TOPLEFT", 4, -y - 6)
            header:SetText(section.title)
            header:Show()
            y = y + HEADER_HEIGHT
        end
        for _, itemID in ipairs(ids) do
            rowCount = rowCount + 1
            local row = UI.rows[rowCount] or CreateRow(UI.content)
            UI.rows[rowCount] = row
            row.itemID, row.entry = itemID, found[itemID]
            row.icon:SetTexture(db.items[itemID].icon)
            local uses = UsesText(itemID, row.entry)
            row.name:SetText(("%s x%d%s%s"):format(ItemName(itemID), row.entry.total,
                uses and ((row.entry.uses > 0 and " |cff00ff00" or " |cff999999") .. uses .. "|r") or "",
                OVERRIDE_LABELS[db.overrides[itemID]] or ""))
            row.tag:SetText(TagText(itemID))
            row.holders:SetText(HoldersText(row.entry))
            row:SetPoint("TOPLEFT", 0, -y)
            row:Show()
            y = y + ROW_HEIGHT
        end
    end
    for i = rowCount + 1, #UI.rows do UI.rows[i]:Hide() end
    for i = headerCount + 1, #UI.headers do UI.headers[i]:Hide() end
    UI.content:SetHeight(math.max(y, 1))
    UI.empty:SetShown(rowCount == 0)
    UI.empty:SetText((search ~= "" or filter.key ~= "all")
        and "No tracked items match. Try another search, or the All filter."
        or "Nothing found yet. Log in to each character once, and open a bank to include it.")

    local chars = 0
    for _ in pairs(db.chars) do chars = chars + 1 end
    UI.status:SetText(("%d character%s scanned. Not scanned yet: %s"):format(chars, chars == 1 and "" or "s",
        (not me.bank and not db.warband) and "this character's bank, Warband Bank"
        or not me.bank and "this character's bank"
        or not db.warband and WARBAND
        or "none"))
    UI.showAll:SetChecked(db.showAll)
    UI.remind:SetChecked(db.remind)
end

local function ToggleUI()
    UI = UI or CreateUI()
    UI:SetShown(not UI:IsShown())
end

-- Addon compartment (minimap addon menu) entry; referenced from the TOC.
function UseItOrLoseIt_OnAddonCompartmentClick()
    ToggleUI()
end

----------------------------------------------------------------------
-- Minimap button
----------------------------------------------------------------------

local minimapButton

local function PlaceMinimapButton()
    local angle = math.rad(db.minimapAngle)
    local radius = Minimap:GetWidth() / 2 + 8
    minimapButton:ClearAllPoints()
    minimapButton:SetPoint("CENTER", Minimap, "CENTER", math.cos(angle) * radius, math.sin(angle) * radius)
end

local function FollowCursor()
    local x, y = GetCursorPosition()
    local scale = Minimap:GetEffectiveScale()
    local centerX, centerY = Minimap:GetCenter()
    db.minimapAngle = math.deg(math.atan2(y / scale - centerY, x / scale - centerX))
    PlaceMinimapButton()
end

local function MinimapButton_OnEnter(self)
    GameTooltip:SetOwner(self, "ANCHOR_LEFT")
    GameTooltip:AddLine("Use It or Lose It")
    local found = Collect()
    local ids = SortedIDs(found, function(itemID)
        return IsUrgent(itemID) or IsSoulboundReady(itemID, found[itemID])
    end, true)
    for i = 1, math.min(#ids, MAX_REMINDER_LINES) do
        GameTooltip:AddDoubleLine(ItemName(ids[i]), "x" .. found[ids[i]].total, 1, 1, 1, 1, 1, 1)
    end
    if #ids > MAX_REMINDER_LINES then
        GameTooltip:AddLine(("...and %d more"):format(#ids - MAX_REMINDER_LINES), 0.6, 0.6, 0.6)
    elseif #ids == 0 then
        GameTooltip:AddLine("Nothing to use up right now.", 1, 1, 1)
    end
    GameTooltip:AddLine(" ")
    GameTooltip:AddLine("Click to open. Drag to move.", 0.6, 0.6, 0.6)
    GameTooltip:AddLine("Hide with /uiol minimap", 0.6, 0.6, 0.6)
    GameTooltip:Show()
end

local function CreateMinimapButton()
    local b = CreateFrame("Button", "UseItOrLoseItMinimapButton", Minimap)
    b:SetSize(31, 31)
    b:SetFrameStrata("MEDIUM")
    b:SetFrameLevel(8)
    b:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight", "ADD")

    local background = b:CreateTexture(nil, "BACKGROUND")
    background:SetTexture("Interface\\Minimap\\UI-Minimap-Background")
    background:SetSize(24, 24)
    background:SetPoint("CENTER")

    local icon = b:CreateTexture(nil, "ARTWORK")
    icon:SetTexture("Interface\\Icons\\INV_Misc_PocketWatch_01") -- same as the TOC
    icon:SetTexCoord(0.07, 0.93, 0.07, 0.93)
    icon:SetSize(18, 18)
    icon:SetPoint("CENTER")

    local border = b:CreateTexture(nil, "OVERLAY")
    border:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
    border:SetSize(53, 53)
    border:SetPoint("TOPLEFT")

    b:RegisterForDrag("LeftButton")
    b:SetScript("OnClick", ToggleUI)
    b:SetScript("OnEnter", MinimapButton_OnEnter)
    b:SetScript("OnLeave", GameTooltip_Hide)
    b:SetScript("OnDragStart", function(self)
        GameTooltip:Hide()
        self:SetScript("OnUpdate", FollowCursor)
    end)
    b:SetScript("OnDragStop", function(self) self:SetScript("OnUpdate", nil) end)
    return b
end

local function UpdateMinimapButton()
    if db.hideMinimap and not minimapButton then return end
    minimapButton = minimapButton or CreateMinimapButton()
    minimapButton:SetShown(not db.hideMinimap)
    PlaceMinimapButton()
end

----------------------------------------------------------------------
-- Slash commands
----------------------------------------------------------------------

local function Forget(name)
    for key in pairs(db.chars) do
        if key:lower() == name:lower() then
            if key == myKey then
                Print("can't forget the character you're playing.")
                return
            end
            db.chars[key] = nil
            Print("forgot " .. key .. ".")
            UpdateUI()
            return
        end
    end
    Print("no character called \"" .. name .. "\". Use the full Name-Realm shown by /uiol chars.")
end

SLASH_USEITORLOSEIT1 = "/useitorloseit"
SLASH_USEITORLOSEIT2 = "/uiol"
SlashCmdList.USEITORLOSEIT = function(msg)
    local cmd, rest = (msg or ""):match("^%s*(%S*)%s*(.-)%s*$")
    cmd = cmd:lower()
    if cmd == "" or cmd == "show" then
        ToggleUI()
    elseif cmd == "find" and rest ~= "" then
        UI = UI or CreateUI()
        UI:Show()
        UI.search:SetText(rest)
        UpdateUI()
    elseif cmd == "list" then
        local found = Collect()
        local ids = SortedIDs(found, function(itemID)
            local category = Category(itemID)
            return category ~= "other" and category ~= "past" and category ~= "ignored"
        end)
        Print(#ids > 0 and "tracked items:" or "nothing found yet.")
        local describe = DescribeHoldings(found)
        for _, itemID in ipairs(ids) do print("  " .. describe(itemID)) end
    elseif cmd == "remind" then
        db.remind = not db.remind
        Print("reminders " .. (db.remind and "on" or "off"))
        UpdateUI()
    elseif cmd == "minimap" then
        db.hideMinimap = not db.hideMinimap
        Print("minimap button " .. (db.hideMinimap and "hidden" or "shown"))
        UpdateMinimapButton()
    elseif cmd == "chars" then
        Print("characters:")
        for key, char in pairs(db.chars) do
            print(("  %s, last seen %s"):format(key, date("%Y-%m-%d", char.lastSeen)))
        end
    elseif cmd == "forget" and rest ~= "" then
        Forget(rest)
    else
        Print("commands: /uiol [show | find text | list | remind | minimap | chars | forget Name-Realm]")
    end
end

----------------------------------------------------------------------
-- Events
----------------------------------------------------------------------

local events = CreateFrame("Frame")
events:RegisterEvent("ADDON_LOADED")
events:RegisterEvent("PLAYER_ENTERING_WORLD")
events:RegisterEvent("BAG_UPDATE_DELAYED")
events:RegisterEvent("PLAYER_REGEN_ENABLED")
events:RegisterEvent("BANKFRAME_OPENED")
events:RegisterEvent("BANKFRAME_CLOSED")

events:SetScript("OnEvent", function(_, event, arg1)
    if event == "ADDON_LOADED" then
        if arg1 ~= ADDON_NAME then return end
        UseItOrLoseItDB = UseItOrLoseItDB or {}
        db = UseItOrLoseItDB
        db.items = db.items or {}         -- [itemID] = name, icon, season, ...
        db.chars = db.chars or {}         -- ["Name-Realm"] = { bags = {}, bank = {} }
        db.overrides = db.overrides or {} -- [itemID] = "pin", "mute" or "ignore"
        if db.remind == nil then db.remind = true end
        db.filter = db.filter or "all"
        db.minimapAngle = db.minimapAngle or 200 -- degrees, counterclockwise from the right
    elseif event == "PLAYER_ENTERING_WORLD" then
        if not me then
            local name, realm = UnitName("player"), GetRealmName()
            myKey = name .. "-" .. realm
            me = db.chars[myKey] or {}
            db.chars[myKey] = me
            me.name, me.realm, me.class = name, realm, select(2, UnitClass("player"))
            me.lastSeen = time()
            UpdateMinimapButton()
        end
        ScheduleScan(1)
        if arg1 then -- a fresh login, not a /reload or a loading screen
            -- Scan again first: tooltip text may still be loading the first time.
            C_Timer.After(8, function()
                Scan()
                RemindAtLogin()
            end)
        end
    elseif event == "BANKFRAME_OPENED" then
        bankOpen = true
        ScheduleScan()
    elseif event == "BANKFRAME_CLOSED" then
        bankOpen = false
    else
        ScheduleScan()
    end
end)

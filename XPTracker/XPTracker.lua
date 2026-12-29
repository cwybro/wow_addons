-- XPTracker
-- Tracks XP gained over a session (until you hit Reset) and per instance run.
-- Shows XP/hour and estimated time to next level based on the session rate.
-- When you leave an instance (delve, dungeon, scenario...) a summary is printed to chat.
--
-- Session and current run survive /reload and logout (time only counts while logged in).
--
-- /xpt              toggle window
-- /xpt reset        reset the session
-- /xpt runs         print recent instance runs to chat
-- /xpt clearruns    clear instance run history
-- /xpt resetpos     reset window position
-- /xpt pause        pause / resume tracking
-- /xpt afk          toggle auto-pause while flagged AFK (on by default)
--
-- While paused (manually or AFK), neither time nor XP is counted for the session
-- or the current run. Gaining XP while manually paused resumes tracking automatically.

local ADDON_NAME = ...

local MAX_RUNS     = 25   -- history kept
local SHOWN_RUNS   = 6    -- rows in the Runs panel
local MIN_RUN_SECS = 20   -- runs shorter than this with no XP are discarded
local DELVE_DIFFICULTY_ID = 208

-- Layout
local FRAME_W  = 270
local PAD      = 12
local TITLE_H  = 26
local BAR_H    = 16
local ROW_H    = 15
local BTN_H    = 22
local RUN_ROW_H = 14

local db
local frame, bar, restBar, barText
local rows = {}
local runHeader, runRows = nil, {}
local runsPanel, runLines = nil, {}
local runsToggle, pauseButton, statusText

local lastXP, lastMax, lastLevel   -- nil until PLAYER_ENTERING_WORLD
local lastTick

---------------------------------------------------------------------------
-- Formatting
---------------------------------------------------------------------------

local function FormatNumber(n)
    n = n or 0
    if n >= 1e6 then
        return ("%.2fM"):format(n / 1e6)
    elseif n >= 1e4 then
        return ("%.1fk"):format(n / 1e3)
    end
    return BreakUpLargeNumbers and BreakUpLargeNumbers(math.floor(n)) or tostring(math.floor(n))
end

local function FormatTime(s)
    if not s or s ~= s or s == math.huge then return "--" end
    s = math.floor(s)
    local h = math.floor(s / 3600)
    local m = math.floor((s % 3600) / 60)
    local sec = s % 60
    if h > 0 then
        return ("%dh %02dm"):format(h, m)
    elseif m > 0 then
        return ("%dm %02ds"):format(m, sec)
    end
    return ("%ds"):format(sec)
end

local function Rate(xp, elapsed)
    if not elapsed or elapsed < 1 then return 0 end
    return xp / elapsed * 3600
end

local function Print(msg)
    print("|cff66ccffXPTracker|r: " .. msg)
end

---------------------------------------------------------------------------
-- State helpers
---------------------------------------------------------------------------

local function IsMaxLevel()
    if IsXPUserDisabled and IsXPUserDisabled() then return true end
    if IsPlayerAtEffectiveMaxLevel and IsPlayerAtEffectiveMaxLevel() then return true end
    return (UnitXPMax("player") or 0) == 0
end

local function IsAFKPaused()
    return db.autoPauseAFK and UnitIsAFK("player")
end

local function IsPaused()
    return db.paused or IsAFKPaused()
end

local function SetPaused(paused)
    db.paused = paused and true or false
    Print(db.paused and "paused." or "resumed.")
end

local function NewSession()
    return { xp = 0, elapsed = 0, levels = 0, startedAt = time() }
end

local function ResetSession()
    db.session = NewSession()
    Print("session reset.")
end

local function RunLabel(run)
    local kind
    if run.difficultyID == DELVE_DIFFICULTY_ID then
        kind = "Delve"
    elseif run.difficultyName and run.difficultyName ~= "" then
        kind = run.difficultyName
    else
        kind = run.instanceType
    end
    if kind and kind ~= "" then
        return ("%s (%s)"):format(run.name or "?", kind)
    end
    return run.name or "?"
end

local function RunSummary(run)
    return ("%s - |cffffffff%s XP|r in %s (%s/hr)"):format(
        RunLabel(run), FormatNumber(run.xp), FormatTime(run.elapsed),
        FormatNumber(Rate(run.xp, run.elapsed)))
end

local function FinishRun()
    local run = db.currentRun
    if not run then return end
    db.currentRun = nil
    run.endedAt = time()

    if run.xp <= 0 and run.elapsed < MIN_RUN_SECS then return end

    table.insert(db.runs, 1, run)
    while #db.runs > MAX_RUNS do table.remove(db.runs) end
    Print("finished " .. RunSummary(run))
end

local function StartRun(name, instanceType, difficultyID, difficultyName, instanceID)
    db.currentRun = {
        name = name,
        instanceType = instanceType,
        difficultyID = difficultyID,
        difficultyName = difficultyName,
        instanceID = instanceID,
        xp = 0,
        elapsed = 0,
        startedAt = time(),
        level = UnitLevel("player"),
    }
end

-- Called on zone changes: start / continue / end instance runs.
local function CheckInstance()
    local inInstance, instanceType = IsInInstance()
    if inInstance and instanceType ~= "none" then
        local name, iType, difficultyID, difficultyName, _, _, _, instanceID = GetInstanceInfo()
        local run = db.currentRun
        if run and run.instanceID == instanceID then
            return -- same instance (reload, relog, or zone change within it)
        end
        FinishRun()
        StartRun(name, iType or instanceType, difficultyID, difficultyName, instanceID)
    else
        FinishRun()
    end
end

local function OnXPUpdate()
    if not lastXP then return end
    local cur, max = UnitXP("player"), UnitXPMax("player")
    local level = UnitLevel("player")

    local gained
    local levelsUp = 0
    if level > lastLevel or cur < lastXP then
        -- leveled up: remainder of the old level + progress into the new one
        gained = math.max(0, lastMax - lastXP) + cur
        levelsUp = math.max(1, level - lastLevel)
    else
        gained = cur - lastXP
    end
    lastXP, lastMax, lastLevel = cur, max, level

    -- forgot to unpause? earning XP means you're playing again
    if gained > 0 and db.paused then
        db.paused = false
        Print("XP gained while paused - resumed tracking.")
    end
    if IsPaused() then return end

    db.session.levels = db.session.levels + levelsUp
    if gained > 0 then
        db.session.xp = db.session.xp + gained
        if db.currentRun then
            db.currentRun.xp = db.currentRun.xp + gained
        end
    end
end

---------------------------------------------------------------------------
-- UI
---------------------------------------------------------------------------

local function SavePosition()
    local point, _, relPoint, x, y = frame:GetPoint()
    db.point = { point, relPoint, x, y }
end

local function RestorePosition()
    frame:ClearAllPoints()
    if db.point then
        local p = db.point
        frame:SetPoint(p[1], UIParent, p[2], p[3], p[4])
    else
        frame:SetPoint("CENTER", UIParent, "CENTER", 300, 150)
    end
end

local function CreateRow(parent, y, label)
    local l = parent:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    l:SetPoint("TOPLEFT", PAD, y)
    l:SetText(label)
    l:SetTextColor(0.75, 0.75, 0.75)

    local v = parent:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    v:SetPoint("TOPRIGHT", -PAD, y)
    v:SetJustifyH("RIGHT")
    return { label = l, value = v }
end

local function LayoutHeight()
    local h = TITLE_H + BAR_H + 8 + 4 * ROW_H + 10 + ROW_H + 3 * ROW_H + 10 + BTN_H + PAD
    if db.showRuns then
        h = h + 8 + ROW_H + SHOWN_RUNS * RUN_ROW_H
    end
    return h
end

local function Refresh()
    if not frame or not frame:IsShown() then return end

    local s = db.session
    local maxLevel = IsMaxLevel()
    local cur, max = UnitXP("player"), UnitXPMax("player")
    local rested = GetXPExhaustion() or 0
    local rate = Rate(s.xp, s.elapsed)

    -- pause state
    if db.paused then
        statusText:SetText("|cffff8800PAUSED|r")
    elseif IsAFKPaused() then
        statusText:SetText("|cffff8800AFK - paused|r")
    else
        statusText:SetText("")
    end
    pauseButton:SetText(db.paused and "Resume" or "Pause")

    -- level bar
    if maxLevel then
        bar:SetMinMaxValues(0, 1)
        bar:SetValue(1)
        restBar:SetValue(0)
        barText:SetText(("Level %d - max level"):format(UnitLevel("player")))
    else
        bar:SetMinMaxValues(0, max)
        bar:SetValue(cur)
        restBar:SetMinMaxValues(0, max)
        restBar:SetValue(math.min(max, cur + rested))
        local txt = ("Level %d - %.1f%%"):format(UnitLevel("player"), cur / max * 100)
        if rested > 0 then
            txt = txt .. (" |cff88aaff(+%.0f%% rested)|r"):format(rested / max * 100)
        end
        barText:SetText(txt)
    end

    -- session
    rows.time.value:SetText(FormatTime(s.elapsed))
    local gainedTxt = FormatNumber(s.xp)
    if s.levels > 0 then
        gainedTxt = gainedTxt .. (" |cff00ff00(+%d lvl)|r"):format(s.levels)
    end
    rows.gained.value:SetText(gainedTxt)
    rows.rate.value:SetText(FormatNumber(rate) .. " / hr")

    if maxLevel then
        rows.ttl.value:SetText("--")
    else
        local remaining = max - cur
        local eta = rate > 0 and (remaining / rate * 3600) or nil
        rows.ttl.value:SetText(("%s XP  |cffffd100%s|r"):format(
            FormatNumber(remaining), eta and FormatTime(eta) or "--"))
    end

    -- current / last instance run
    local run = db.currentRun
    if run then
        runHeader:SetText("|cff00ff00In instance:|r " .. RunLabel(run))
        runRows.time.value:SetText(FormatTime(run.elapsed))
        runRows.xp.value:SetText(FormatNumber(run.xp))
        runRows.rate.value:SetText(FormatNumber(Rate(run.xp, run.elapsed)) .. " / hr")
    elseif db.runs[1] then
        run = db.runs[1]
        runHeader:SetText("|cffaaaaaaLast run:|r " .. RunLabel(run))
        runRows.time.value:SetText(FormatTime(run.elapsed))
        runRows.xp.value:SetText(FormatNumber(run.xp))
        runRows.rate.value:SetText(FormatNumber(Rate(run.xp, run.elapsed)) .. " / hr")
    else
        runHeader:SetText("|cffaaaaaaNo instance runs yet|r")
        runRows.time.value:SetText("--")
        runRows.xp.value:SetText("--")
        runRows.rate.value:SetText("--")
    end

    -- runs panel
    runsPanel:SetShown(db.showRuns)
    runsToggle:SetText(db.showRuns and "Hide runs" or "Runs")
    if db.showRuns then
        for i = 1, SHOWN_RUNS do
            local line = runLines[i]
            local r = db.runs[i]
            if r then
                line.name:SetText(RunLabel(r))
                line.value:SetText(("%s  |cff999999%s|r"):format(FormatNumber(r.xp), FormatTime(r.elapsed)))
                line.run = r
                line:Show()
            else
                line:Hide()
            end
        end
        runsPanel.empty:SetShown(#db.runs == 0)
    end

    frame:SetHeight(LayoutHeight())
end

local function CreateRunLine(parent, i)
    local line = CreateFrame("Frame", nil, parent)
    line:SetHeight(RUN_ROW_H)
    line:SetPoint("TOPLEFT", 0, -ROW_H - (i - 1) * RUN_ROW_H)
    line:SetPoint("TOPRIGHT", 0, -ROW_H - (i - 1) * RUN_ROW_H)
    line:EnableMouse(true)

    line.value = line:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    line.value:SetPoint("RIGHT")
    line.value:SetJustifyH("RIGHT")

    line.name = line:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    line.name:SetPoint("LEFT")
    line.name:SetPoint("RIGHT", line.value, "LEFT", -6, 0)
    line.name:SetJustifyH("LEFT")
    line.name:SetWordWrap(false)
    line.name:SetTextColor(0.8, 0.8, 0.8)

    line:SetScript("OnEnter", function(self)
        local r = self.run
        if not r then return end
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText(RunLabel(r))
        GameTooltip:AddDoubleLine("XP", FormatNumber(r.xp), 0.8, 0.8, 0.8, 1, 1, 1)
        GameTooltip:AddDoubleLine("Duration", FormatTime(r.elapsed), 0.8, 0.8, 0.8, 1, 1, 1)
        GameTooltip:AddDoubleLine("XP / hr", FormatNumber(Rate(r.xp, r.elapsed)), 0.8, 0.8, 0.8, 1, 1, 1)
        if r.level then
            GameTooltip:AddDoubleLine("Level at start", r.level, 0.8, 0.8, 0.8, 1, 1, 1)
        end
        if r.startedAt then
            GameTooltip:AddDoubleLine("Started", date("%b %d %H:%M", r.startedAt), 0.8, 0.8, 0.8, 1, 1, 1)
        end
        GameTooltip:Show()
    end)
    line:SetScript("OnLeave", GameTooltip_Hide)
    return line
end

StaticPopupDialogs["XPTRACKER_CONFIRM_RESET"] = {
    text = "Reset XP Tracker session?\n\nSession time, XP gained and XP/hour will be cleared. Instance run history is kept.",
    button1 = YES,
    button2 = NO,
    OnAccept = function() ResetSession(); Refresh() end,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
    preferredIndex = 3,
}

local function CreateUI()
    frame = CreateFrame("Frame", "XPTrackerFrame", UIParent, "BackdropTemplate")
    frame:SetWidth(FRAME_W)
    frame:SetFrameStrata("MEDIUM")
    frame:SetClampedToScreen(true)
    frame:SetMovable(true)
    frame:EnableMouse(true)
    frame:RegisterForDrag("LeftButton")
    frame:SetScript("OnDragStart", frame.StartMoving)
    frame:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        SavePosition()
    end)
    frame:SetBackdrop({
        bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
        edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
        tile = true, tileSize = 16, edgeSize = 14,
        insets = { left = 3, right = 3, top = 3, bottom = 3 },
    })
    frame:SetBackdropColor(0.05, 0.05, 0.08, 0.92)
    frame:SetBackdropBorderColor(0.5, 0.5, 0.55, 1)

    local title = frame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    title:SetPoint("TOPLEFT", PAD, -8)
    title:SetText("XP Tracker")

    statusText = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    statusText:SetPoint("LEFT", title, "RIGHT", 8, 0)

    local close = CreateFrame("Button", nil, frame, "UIPanelCloseButton")
    close:SetPoint("TOPRIGHT", 2, 2)
    close:SetScale(0.85)

    -- level progress bar (rested shown as a lighter bar behind)
    local y = -TITLE_H
    local barBg = frame:CreateTexture(nil, "BACKGROUND", nil, 1)
    barBg:SetPoint("TOPLEFT", PAD, y)
    barBg:SetPoint("TOPRIGHT", -PAD, y)
    barBg:SetHeight(BAR_H)
    barBg:SetColorTexture(0, 0, 0, 0.6)

    restBar = CreateFrame("StatusBar", nil, frame)
    restBar:SetAllPoints(barBg)
    restBar:SetStatusBarTexture("Interface\\TargetingFrame\\UI-StatusBar")
    restBar:SetStatusBarColor(0.25, 0.4, 0.9, 0.45)

    bar = CreateFrame("StatusBar", nil, frame)
    bar:SetAllPoints(barBg)
    bar:SetFrameLevel(restBar:GetFrameLevel() + 1)
    bar:SetStatusBarTexture("Interface\\TargetingFrame\\UI-StatusBar")
    bar:SetStatusBarColor(0.6, 0.2, 0.85, 1)

    barText = bar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    barText:SetPoint("CENTER")

    -- session rows
    y = y - BAR_H - 8
    rows.time   = CreateRow(frame, y, "Session time");            y = y - ROW_H
    rows.gained = CreateRow(frame, y, "XP gained");               y = y - ROW_H
    rows.rate   = CreateRow(frame, y, "XP / hour");               y = y - ROW_H
    rows.ttl    = CreateRow(frame, y, "To next level");           y = y - ROW_H

    -- divider
    y = y - 4
    local div = frame:CreateTexture(nil, "ARTWORK")
    div:SetPoint("TOPLEFT", PAD, y)
    div:SetPoint("TOPRIGHT", -PAD, y)
    div:SetHeight(1)
    div:SetColorTexture(1, 1, 1, 0.15)
    y = y - 6

    -- instance run
    runHeader = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    runHeader:SetPoint("TOPLEFT", PAD, y)
    runHeader:SetPoint("TOPRIGHT", -PAD, y)
    runHeader:SetJustifyH("LEFT")
    runHeader:SetWordWrap(false)
    y = y - ROW_H
    runRows.time = CreateRow(frame, y, "Duration");  y = y - ROW_H
    runRows.xp   = CreateRow(frame, y, "XP");        y = y - ROW_H
    runRows.rate = CreateRow(frame, y, "XP / hour"); y = y - ROW_H

    -- buttons: Reset | Pause | Runs
    local BTN_W = (FRAME_W - PAD * 2 - 12) / 3
    local reset = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
    reset:SetSize(BTN_W, BTN_H)
    reset:SetPoint("TOPLEFT", PAD, y - 10)
    reset:SetText("Reset")
    reset:SetScript("OnClick", function() StaticPopup_Show("XPTRACKER_CONFIRM_RESET") end)
    reset:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:SetText("Reset session")
        GameTooltip:AddLine("Clears session time, XP gained and XP/hour.", 1, 1, 1, true)
        GameTooltip:AddLine("The current instance run keeps tracking.", 0.7, 0.7, 0.7, true)
        GameTooltip:Show()
    end)
    reset:SetScript("OnLeave", GameTooltip_Hide)

    pauseButton = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
    pauseButton:SetSize(BTN_W, BTN_H)
    pauseButton:SetPoint("TOP", 0, y - 10)
    pauseButton:SetScript("OnClick", function() SetPaused(not db.paused); Refresh() end)
    pauseButton:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:SetText("Pause tracking")
        GameTooltip:AddLine("Stops the clock and XP counting for the session and current run.", 1, 1, 1, true)
        GameTooltip:AddLine("Resumes automatically if you gain XP.", 0.7, 0.7, 0.7, true)
        GameTooltip:AddLine(("Auto-pause while AFK: %s  (/xpt afk)"):format(
            db.autoPauseAFK and "|cff00ff00on|r" or "|cffff4444off|r"), 0.7, 0.7, 0.7, true)
        GameTooltip:Show()
    end)
    pauseButton:SetScript("OnLeave", GameTooltip_Hide)

    runsToggle = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
    runsToggle:SetSize(BTN_W, BTN_H)
    runsToggle:SetPoint("TOPRIGHT", -PAD, y - 10)
    runsToggle:SetScript("OnClick", function()
        db.showRuns = not db.showRuns
        Refresh()
    end)

    -- runs history panel
    runsPanel = CreateFrame("Frame", nil, frame)
    runsPanel:SetPoint("TOPLEFT", PAD, y - 10 - BTN_H - 8)
    runsPanel:SetPoint("TOPRIGHT", -PAD, y - 10 - BTN_H - 8)
    runsPanel:SetHeight(ROW_H + SHOWN_RUNS * RUN_ROW_H)

    local hdr = runsPanel:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    hdr:SetPoint("TOPLEFT")
    hdr:SetText("Recent runs")

    runsPanel.empty = runsPanel:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    runsPanel.empty:SetPoint("TOPLEFT", 0, -ROW_H)
    runsPanel.empty:SetText("Enter a delve or dungeon to record a run")

    for i = 1, SHOWN_RUNS do
        runLines[i] = CreateRunLine(runsPanel, i)
    end

    frame:SetScript("OnHide", function() db.shown = false end)
    frame:SetScript("OnShow", function() db.shown = true; Refresh() end)

    RestorePosition()
    frame:SetShown(db.shown ~= false)
    Refresh()
end

---------------------------------------------------------------------------
-- Timer: accumulates elapsed time (only while logged in) and refreshes UI
---------------------------------------------------------------------------

local function Tick()
    local now = GetTime()
    local dt = lastTick and (now - lastTick) or 0
    lastTick = now
    -- guard against huge jumps (e.g. client hitch); cap at 10s per tick
    if dt > 0 and dt < 10 and not IsPaused() then
        db.session.elapsed = db.session.elapsed + dt
        if db.currentRun then
            db.currentRun.elapsed = db.currentRun.elapsed + dt
        end
    end
    Refresh()
end

---------------------------------------------------------------------------
-- Events / init
---------------------------------------------------------------------------

local events = CreateFrame("Frame")
events:RegisterEvent("ADDON_LOADED")
events:SetScript("OnEvent", function(self, event, arg1)
    if event == "ADDON_LOADED" then
        if arg1 ~= ADDON_NAME then return end
        self:UnregisterEvent("ADDON_LOADED")

        XPTrackerDB = XPTrackerDB or {}
        db = XPTrackerDB
        db.session = db.session or NewSession()
        db.runs = db.runs or {}
        if db.autoPauseAFK == nil then db.autoPauseAFK = true end

        CreateUI()
        if db.paused then
            Print("tracking is paused (/xpt pause to resume).")
        end

        self:RegisterEvent("PLAYER_ENTERING_WORLD")
        self:RegisterEvent("ZONE_CHANGED_NEW_AREA")
        self:RegisterEvent("PLAYER_XP_UPDATE")
        self:RegisterEvent("PLAYER_LEVEL_UP")
        self:RegisterEvent("UPDATE_EXHAUSTION")
        self:RegisterEvent("PLAYER_FLAGS_CHANGED") -- AFK flag on/off

        lastTick = GetTime()
        C_Timer.NewTicker(1, Tick)

    elseif event == "PLAYER_ENTERING_WORLD" then
        if not lastXP then
            lastXP, lastMax, lastLevel = UnitXP("player"), UnitXPMax("player"), UnitLevel("player")
        end
        -- instance info can lag slightly behind the loading screen
        C_Timer.After(1, function() CheckInstance(); Refresh() end)

    elseif event == "ZONE_CHANGED_NEW_AREA" then
        CheckInstance()
        Refresh()

    elseif event == "PLAYER_XP_UPDATE" then
        OnXPUpdate()
        Refresh()

    else -- PLAYER_LEVEL_UP, UPDATE_EXHAUSTION, PLAYER_FLAGS_CHANGED
        Refresh()
    end
end)

---------------------------------------------------------------------------
-- Slash commands
---------------------------------------------------------------------------

SLASH_XPTRACKER1 = "/xpt"
SLASH_XPTRACKER2 = "/xptracker"
SlashCmdList.XPTRACKER = function(msg)
    msg = (msg or ""):lower():match("^%s*(.-)%s*$")
    if not frame then return end
    if msg == "reset" then
        ResetSession()
        Refresh()
    elseif msg == "runs" then
        if #db.runs == 0 then
            Print("no instance runs recorded.")
        else
            Print("recent runs:")
            for i = 1, math.min(10, #db.runs) do
                print(("  %d. %s"):format(i, RunSummary(db.runs[i])))
            end
        end
    elseif msg == "clearruns" then
        wipe(db.runs)
        Print("run history cleared.")
        Refresh()
    elseif msg == "resetpos" then
        db.point = nil
        RestorePosition()
        frame:Show()
    elseif msg == "pause" then
        SetPaused(not db.paused)
        Refresh()
    elseif msg == "afk" then
        db.autoPauseAFK = not db.autoPauseAFK
        Print("auto-pause while AFK " .. (db.autoPauseAFK and "enabled." or "disabled."))
        Refresh()
    elseif msg == "help" then
        Print("/xpt [reset | pause | afk | runs | clearruns | resetpos]")
    else
        frame:SetShown(not frame:IsShown())
    end
end

-- ColorSequence
-- Left-click a color button to add it to the sequence.
-- Right-click a color button to change its color.
-- Right-click a swatch in the sequence to remove it.
-- Reset clears the sequence.  /cseq toggles the window.

local ADDON_NAME = ...

local DEFAULT_COLORS = {
    { r = 0.90, g = 0.20, b = 0.20 }, -- red
    { r = 0.20, g = 0.55, b = 0.95 }, -- blue
    { r = 0.25, g = 0.80, b = 0.30 }, -- green
    { r = 0.95, g = 0.85, b = 0.20 }, -- yellow
}

-- Layout
local BTN_SIZE   = 44
local BTN_GAP    = 6
local SW_SIZE    = 18
local SW_GAP     = 3
local PER_ROW    = 10
local PAD        = 12
local TITLE_H    = 26
local RESET_H    = 22

local SEQ_W   = PER_ROW * SW_SIZE + (PER_ROW - 1) * SW_GAP
local BTNS_W  = 4 * BTN_SIZE + 3 * BTN_GAP
local FRAME_W = math.max(SEQ_W, BTNS_W) + PAD * 2

local db
local sequence = {}      -- list of button indices (1-4), so recoloring updates the sequence too
local swatches = {}
local colorButtons = {}
local frame, seqArea, emptyText, countText

---------------------------------------------------------------------------
-- Helpers
---------------------------------------------------------------------------

local function GetColor(i)
    local c = db.colors[i]
    return c.r, c.g, c.b
end

local function Refresh() end -- forward declaration, defined below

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
        frame:SetPoint("CENTER", UIParent, "CENTER", 0, 150)
    end
end

---------------------------------------------------------------------------
-- Color picker (supports both the new 10.2.5+ API and the older one)
---------------------------------------------------------------------------

local function OpenColorPicker(i)
    local c = db.colors[i]
    local prev = { r = c.r, g = c.g, b = c.b }

    local function apply()
        local r, g, b = ColorPickerFrame:GetColorRGB()
        c.r, c.g, c.b = r, g, b
        Refresh()
    end

    local function cancel()
        c.r, c.g, c.b = prev.r, prev.g, prev.b
        Refresh()
    end

    if ColorPickerFrame.SetupColorPickerAndShow then
        ColorPickerFrame:SetupColorPickerAndShow({
            r = c.r, g = c.g, b = c.b,
            hasOpacity = false,
            swatchFunc = apply,
            cancelFunc = cancel,
        })
    else
        ColorPickerFrame.hasOpacity = false
        ColorPickerFrame.func = apply
        ColorPickerFrame.cancelFunc = cancel
        ColorPickerFrame.previousValues = prev
        ColorPickerFrame:SetColorRGB(c.r, c.g, c.b)
        ColorPickerFrame:Hide()
        ColorPickerFrame:Show()
    end
end

---------------------------------------------------------------------------
-- Sequence
---------------------------------------------------------------------------

local function RemoveAt(pos)
    table.remove(sequence, pos)
    Refresh()
end

local function GetSwatch(n)
    local s = swatches[n]
    if s then return s end

    s = CreateFrame("Button", nil, seqArea)
    s:SetSize(SW_SIZE, SW_SIZE)
    s:RegisterForClicks("RightButtonUp")

    s.border = s:CreateTexture(nil, "BACKGROUND")
    s.border:SetAllPoints()
    s.border:SetColorTexture(0, 0, 0, 1)

    s.fill = s:CreateTexture(nil, "ARTWORK")
    s.fill:SetPoint("TOPLEFT", 1, -1)
    s.fill:SetPoint("BOTTOMRIGHT", -1, 1)

    s:SetScript("OnClick", function(self) RemoveAt(self.pos) end)
    s:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:SetText(("Step %d"):format(self.pos))
        GameTooltip:AddLine("Right-click to remove", 0.7, 0.7, 0.7)
        GameTooltip:Show()
    end)
    s:SetScript("OnLeave", GameTooltip_Hide)

    swatches[n] = s
    return s
end

local function AddToSequence(i)
    table.insert(sequence, i)
    Refresh()
end

local function ResetSequence()
    wipe(sequence)
    Refresh()
end

---------------------------------------------------------------------------
-- Refresh / layout
---------------------------------------------------------------------------

Refresh = function()
    if not frame then return end

    for i, btn in ipairs(colorButtons) do
        btn.fill:SetColorTexture(GetColor(i))
    end

    local count = #sequence
    for n = 1, math.max(count, #swatches) do
        if n <= count then
            local s = GetSwatch(n)
            local row = math.floor((n - 1) / PER_ROW)
            local col = (n - 1) % PER_ROW
            s:ClearAllPoints()
            s:SetPoint("TOPLEFT", col * (SW_SIZE + SW_GAP), -row * (SW_SIZE + SW_GAP))
            s.fill:SetColorTexture(GetColor(sequence[n]))
            s.pos = n
            s:Show()
        else
            swatches[n]:Hide()
        end
    end

    emptyText:SetShown(count == 0)
    countText:SetText(count > 0 and ("%d steps"):format(count) or "")

    local rows = math.max(1, math.ceil(count / PER_ROW))
    local seqH = rows * SW_SIZE + (rows - 1) * SW_GAP
    seqArea:SetHeight(seqH)
    frame:SetHeight(TITLE_H + BTN_SIZE + PAD + seqH + PAD + RESET_H + PAD)
end

---------------------------------------------------------------------------
-- UI construction
---------------------------------------------------------------------------

local function CreateColorButton(parent, i)
    local b = CreateFrame("Button", nil, parent)
    b:SetSize(BTN_SIZE, BTN_SIZE)
    b:RegisterForClicks("LeftButtonUp", "RightButtonUp")

    b.border = b:CreateTexture(nil, "BACKGROUND")
    b.border:SetAllPoints()
    b.border:SetColorTexture(0, 0, 0, 1)

    b.fill = b:CreateTexture(nil, "ARTWORK")
    b.fill:SetPoint("TOPLEFT", 2, -2)
    b.fill:SetPoint("BOTTOMRIGHT", -2, 2)

    local hl = b:CreateTexture(nil, "HIGHLIGHT")
    hl:SetAllPoints(b.fill)
    hl:SetColorTexture(1, 1, 1, 0.25)

    local pushed = b:CreateTexture(nil, "OVERLAY")
    pushed:SetAllPoints(b.fill)
    pushed:SetColorTexture(0, 0, 0, 0.3)
    b:SetPushedTexture(pushed)

    b:SetScript("OnClick", function(_, button)
        if button == "RightButton" then
            OpenColorPicker(i)
        else
            AddToSequence(i)
        end
    end)
    b:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:SetText(("Color %d"):format(i))
        GameTooltip:AddLine("Left-click: add to sequence", 1, 1, 1)
        GameTooltip:AddLine("Right-click: change color", 1, 1, 1)
        GameTooltip:Show()
    end)
    b:SetScript("OnLeave", GameTooltip_Hide)

    return b
end

local function CreateUI()
    frame = CreateFrame("Frame", "ColorSequenceFrame", UIParent, "BackdropTemplate")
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
    title:SetText("Color Sequence")

    countText = frame:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    countText:SetPoint("LEFT", title, "RIGHT", 8, 0)

    local close = CreateFrame("Button", nil, frame, "UIPanelCloseButton")
    close:SetPoint("TOPRIGHT", 2, 2)
    close:SetScale(0.85)

    -- 4 color buttons, centered
    local startX = (FRAME_W - BTNS_W) / 2
    for i = 1, 4 do
        local b = CreateColorButton(frame, i)
        b:SetPoint("TOPLEFT", startX + (i - 1) * (BTN_SIZE + BTN_GAP), -TITLE_H)
        colorButtons[i] = b
    end

    -- sequence area (fills left to right, wraps to new rows)
    seqArea = CreateFrame("Frame", nil, frame)
    seqArea:SetWidth(SEQ_W)
    seqArea:SetPoint("TOP", 0, -(TITLE_H + BTN_SIZE + PAD))

    emptyText = seqArea:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    emptyText:SetPoint("CENTER")
    emptyText:SetText("Click colors to build a sequence")

    -- reset
    local reset = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
    reset:SetSize(90, RESET_H)
    reset:SetPoint("BOTTOM", 0, PAD)
    reset:SetText("Reset")
    reset:SetScript("OnClick", ResetSequence)

    frame:SetScript("OnHide", function() db.shown = false end)
    frame:SetScript("OnShow", function() db.shown = true end)

    RestorePosition()
    Refresh()
    frame:SetShown(db.shown ~= false)
end

---------------------------------------------------------------------------
-- Init
---------------------------------------------------------------------------

local loader = CreateFrame("Frame")
loader:RegisterEvent("ADDON_LOADED")
loader:SetScript("OnEvent", function(self, _, name)
    if name ~= ADDON_NAME then return end
    self:UnregisterEvent("ADDON_LOADED")

    ColorSequenceDB = ColorSequenceDB or {}
    db = ColorSequenceDB
    db.colors = db.colors or {}
    for i = 1, 4 do
        local d = DEFAULT_COLORS[i]
        db.colors[i] = db.colors[i] or { r = d.r, g = d.g, b = d.b }
    end

    CreateUI()
end)

SLASH_COLORSEQUENCE1 = "/cseq"
SLASH_COLORSEQUENCE2 = "/colorsequence"
SlashCmdList.COLORSEQUENCE = function(msg)
    msg = (msg or ""):lower():match("^%s*(.-)%s*$")
    if not frame then return end
    if msg == "reset" then
        ResetSequence()
    elseif msg == "resetcolors" then
        for i = 1, 4 do
            local d = DEFAULT_COLORS[i]
            db.colors[i] = { r = d.r, g = d.g, b = d.b }
        end
        Refresh()
    elseif msg == "resetpos" then
        db.point = nil
        RestorePosition()
        frame:Show()
    else
        frame:SetShown(not frame:IsShown())
    end
end

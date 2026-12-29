-- SoundProfiles: save / auto-apply / revert sound settings per output device.

local ADDON_NAME = ...
local PREFIX = "|cff33ccffSoundProfiles|r: "

local GetCVar = (C_CVar and C_CVar.GetCVar) or GetCVar
local SetCVar = (C_CVar and C_CVar.SetCVar) or SetCVar

-- Sound CVars captured in a profile. Any that don't exist on the running
-- client are skipped automatically, so it's safe to list newer ones here.
-- (Sound_OutputDriverIndex/Name are intentionally NOT included: the device is
-- the profile key, not part of the profile.)
local CVARS = {
    -- master toggles
    "Sound_EnableAllSound",
    "Sound_EnableSFX",
    "Sound_EnableMusic",
    "Sound_EnableAmbience",
    "Sound_EnableDialog",
    "Sound_EnableErrorSpeech",
    "Sound_EnableEmoteSounds",
    "Sound_EnablePetSounds",
    "Sound_EnablePetBattleMusic",
    "Sound_EnableSoundWhenGameIsInBG",
    "Sound_EnableReverb",
    "Sound_EnablePositionalLowPassFilter",
    "Sound_EnableDSPEffects",
    "Sound_ZoneMusicNoDelay",
    "Sound_ListenerAtCharacter",
    "Sound_EnableEncounterWarningsSounds",
    -- volumes
    "Sound_MasterVolume",
    "Sound_SFXVolume",
    "Sound_MusicVolume",
    "Sound_AmbienceVolume",
    "Sound_DialogVolume",
    "Sound_EncounterWarningsVolume",
}

local db                 -- SoundProfilesDB
local currentDevice      -- name of the active output device
local sessionBaseline    -- snapshot taken when the device was first seen this session
local UI                 -- main frame (created lazily)

local function Print(msg) print(PREFIX .. msg) end

----------------------------------------------------------------------
-- Device + CVar helpers
----------------------------------------------------------------------

local function GetCurrentDeviceName()
    local idx = tonumber(GetCVar("Sound_OutputDriverIndex")) or 0
    local name
    if Sound_GameSystem_GetOutputDriverNameByIndex then
        name = Sound_GameSystem_GetOutputDriverNameByIndex(idx)
    end
    if not name or name == "" then
        name = GetCVar("Sound_OutputDriverName")
    end
    if not name or name == "" then
        name = (idx == 0) and "System Default" or ("Device #" .. idx)
    end
    return name
end

local function Snapshot()
    local t = {}
    for _, cvar in ipairs(CVARS) do
        local v = GetCVar(cvar)
        if v ~= nil then t[cvar] = v end
    end
    return t
end

local function ApplySettings(settings)
    for cvar, value in pairs(settings) do
        if GetCVar(cvar) ~= nil and GetCVar(cvar) ~= value then
            SetCVar(cvar, value)
        end
    end
end

local function ValuesEqual(a, b)
    if a == b then return true end
    local na, nb = tonumber(a), tonumber(b)
    return na ~= nil and nb ~= nil and math.abs(na - nb) < 0.001
end

-- Returns the list of CVars whose current value differs from `settings`.
local function Diff(settings)
    local changed = {}
    if not settings then return changed end
    for cvar, saved in pairs(settings) do
        local cur = GetCVar(cvar)
        if cur ~= nil and not ValuesEqual(cur, saved) then
            changed[#changed + 1] = cvar
        end
    end
    return changed
end

local function GetProfile(device)
    return db.profiles[device or currentDevice]
end

-- What "Revert" goes back to: the saved profile, or if there isn't one,
-- whatever the settings were when this device was detected this session.
local function GetRevertTarget()
    local p = GetProfile()
    if p then return p.settings, "saved profile" end
    return sessionBaseline, "settings from when this device was detected"
end

----------------------------------------------------------------------
-- Actions
----------------------------------------------------------------------

local UpdateUI -- forward decl

local function SaveCurrent()
    db.profiles[currentDevice] = { settings = Snapshot(), savedAt = time() }
    Print(("Saved sound profile for |cffffd100%s|r."):format(currentDevice))
    UpdateUI()
end

local function Revert()
    local target, label = GetRevertTarget()
    if not target then Print("Nothing to revert to.") return end
    ApplySettings(target)
    Print(("Reverted to %s for |cffffd100%s|r."):format(label, currentDevice))
    UpdateUI()
end

local function DeleteProfile(device)
    device = device or currentDevice
    if not db.profiles[device] then
        Print(("No profile saved for |cffffd100%s|r."):format(device))
        return
    end
    db.profiles[device] = nil
    Print(("Deleted profile for |cffffd100%s|r."):format(device))
    UpdateUI()
end

local function CheckDevice(isInitial)
    local name = GetCurrentDeviceName()
    if name == currentDevice then UpdateUI() return end

    local previous = currentDevice
    currentDevice = name
    sessionBaseline = Snapshot() -- captured BEFORE auto-apply so Revert can undo it

    local profile = GetProfile()
    if db.autoApply and profile then
        ApplySettings(profile.settings)
        Print(("Detected |cffffd100%s|r — applied saved profile."):format(name))
    elseif previous or isInitial then
        if profile then
            Print(("Detected |cffffd100%s|r (auto-apply is off)."):format(name))
        elseif previous then
            Print(("Detected |cffffd100%s|r — no saved profile yet. Use /sndp to save one."):format(name))
        end
    end
    UpdateUI()
end

-- Device changes can fire several events in a burst; coalesce them.
local pendingCheck = false
local function ScheduleDeviceCheck()
    if pendingCheck then return end
    pendingCheck = true
    C_Timer.After(0.5, function()
        pendingCheck = false
        CheckDevice(false)
    end)
end

----------------------------------------------------------------------
-- Confirmation popups
----------------------------------------------------------------------

StaticPopupDialogs["SOUNDPROFILES_OVERWRITE"] = {
    text = "Overwrite the saved sound profile for\n|cffffd100%s|r\nwith your current settings?",
    button1 = OKAY or "Okay",
    button2 = CANCEL or "Cancel",
    OnAccept = function() SaveCurrent() end,
    timeout = 0, whileDead = true, hideOnEscape = true, preferredIndex = 3,
}

StaticPopupDialogs["SOUNDPROFILES_DELETE"] = {
    text = "Delete the saved sound profile for\n|cffffd100%s|r?",
    button1 = DELETE or "Delete",
    button2 = CANCEL or "Cancel",
    OnAccept = function(_, device) DeleteProfile(device) end,
    timeout = 0, whileDead = true, hideOnEscape = true, preferredIndex = 3,
}

local function RequestSave()
    if GetProfile() then
        StaticPopup_Show("SOUNDPROFILES_OVERWRITE", currentDevice)
    else
        SaveCurrent()
    end
end

local function RequestDelete()
    if not GetProfile() then return end
    local dialog = StaticPopup_Show("SOUNDPROFILES_DELETE", currentDevice)
    if dialog then dialog.data = currentDevice end
end

----------------------------------------------------------------------
-- UI
----------------------------------------------------------------------

local function MakeButton(parent, text, width, onClick)
    local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    b:SetSize(width, 24)
    b:SetText(text)
    b:SetScript("OnClick", onClick)
    return b
end

local function CreateUI()
    local f = CreateFrame("Frame", "SoundProfilesFrame", UIParent, "BackdropTemplate")
    f:SetSize(360, 300)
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
    tinsert(UISpecialFrames, "SoundProfilesFrame") -- close with Escape

    local title = f:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    title:SetPoint("TOP", 0, -18)
    title:SetText("Sound Profiles")

    local close = CreateFrame("Button", nil, f, "UIPanelCloseButton")
    close:SetPoint("TOPRIGHT", -6, -6)

    local deviceLabel = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    deviceLabel:SetPoint("TOPLEFT", 24, -48)
    deviceLabel:SetText("Output device:")

    f.device = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    f.device:SetPoint("TOPLEFT", deviceLabel, "BOTTOMLEFT", 0, -4)
    f.device:SetWidth(312)
    f.device:SetJustifyH("LEFT")

    f.profileStatus = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    f.profileStatus:SetPoint("TOPLEFT", f.device, "BOTTOMLEFT", 0, -10)
    f.profileStatus:SetWidth(312)
    f.profileStatus:SetJustifyH("LEFT")

    f.dirtyStatus = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    f.dirtyStatus:SetPoint("TOPLEFT", f.profileStatus, "BOTTOMLEFT", 0, -4)
    f.dirtyStatus:SetWidth(312)
    f.dirtyStatus:SetJustifyH("LEFT")

    local auto = CreateFrame("CheckButton", nil, f, "UICheckButtonTemplate")
    auto:SetPoint("TOPLEFT", f.dirtyStatus, "BOTTOMLEFT", -4, -8)
    auto:SetSize(26, 26)
    auto:SetScript("OnClick", function(self)
        db.autoApply = self:GetChecked() and true or false
        Print("Auto-apply on device change: " .. (db.autoApply and "|cff00ff00on|r" or "|cffff4040off|r"))
    end)
    local autoText = auto:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    autoText:SetPoint("LEFT", auto, "RIGHT", 2, 1)
    autoText:SetText("Auto-detect device and apply its profile")
    f.auto = auto

    f.saveBtn   = MakeButton(f, "Save",   100, RequestSave)
    f.revertBtn = MakeButton(f, "Revert", 100, Revert)
    f.deleteBtn = MakeButton(f, "Delete", 100, RequestDelete)
    f.saveBtn:SetPoint("TOPLEFT", auto, "BOTTOMLEFT", 4, -10)
    f.revertBtn:SetPoint("LEFT", f.saveBtn, "RIGHT", 6, 0)
    f.deleteBtn:SetPoint("LEFT", f.revertBtn, "RIGHT", 6, 0)

    local listLabel = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    listLabel:SetPoint("TOPLEFT", f.saveBtn, "BOTTOMLEFT", 0, -14)
    listLabel:SetText("Saved profiles:")

    f.list = f:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    f.list:SetPoint("TOPLEFT", listLabel, "BOTTOMLEFT", 0, -4)
    f.list:SetWidth(312)
    f.list:SetJustifyH("LEFT")
    f.list:SetJustifyV("TOP")
    f.list:SetMaxLines(6)

    -- Poll while visible so "unsaved changes" tracks the Blizzard sliders live.
    f:SetScript("OnShow", function(self)
        UpdateUI()
        self.ticker = C_Timer.NewTicker(0.5, UpdateUI)
    end)
    f:SetScript("OnHide", function(self)
        if self.ticker then self.ticker:Cancel() self.ticker = nil end
    end)

    return f
end

UpdateUI = function()
    if not UI or not UI:IsShown() or not currentDevice then return end

    UI.device:SetText(currentDevice)
    UI.auto:SetChecked(db.autoApply)

    local profile = GetProfile()
    if profile then
        UI.profileStatus:SetText("Saved profile: |cff00ff00yes|r  (" .. date("%Y-%m-%d %H:%M", profile.savedAt) .. ")")
        UI.deleteBtn:Enable()
    else
        UI.profileStatus:SetText("Saved profile: |cffff8000none for this device|r")
        UI.deleteBtn:Disable()
    end

    local target, label = GetRevertTarget()
    local changed = Diff(target)
    if #changed > 0 then
        UI.dirtyStatus:SetText(("|cffff8000%d unsaved change%s|r vs %s"):format(
            #changed, #changed == 1 and "" or "s", label))
        UI.revertBtn:Enable()
    else
        UI.dirtyStatus:SetText(profile and "|cff00ff00Matches saved profile|r" or "No changes since device was detected")
        UI.revertBtn:Disable()
    end

    local names = {}
    for name in pairs(db.profiles) do names[#names + 1] = name end
    table.sort(names)
    for i, name in ipairs(names) do
        names[i] = (name == currentDevice) and ("|cffffd100• " .. name .. "|r") or ("• " .. name)
    end
    UI.list:SetText(#names > 0 and table.concat(names, "\n") or "(none yet)")
end

local function ToggleUI()
    UI = UI or CreateUI()
    UI:SetShown(not UI:IsShown())
end

-- Addon compartment (minimap addon menu) entry; referenced from the TOC.
function SoundProfiles_OnAddonCompartmentClick()
    ToggleUI()
end

----------------------------------------------------------------------
-- Slash commands
----------------------------------------------------------------------

SLASH_SOUNDPROFILES1 = "/soundprofiles"
SLASH_SOUNDPROFILES2 = "/sndp"
SlashCmdList.SOUNDPROFILES = function(msg)
    local cmd, rest = (msg or ""):match("^%s*(%S*)%s*(.-)%s*$")
    cmd = cmd:lower()
    if cmd == "" or cmd == "show" then
        ToggleUI()
    elseif cmd == "save" then
        SaveCurrent()
    elseif cmd == "revert" then
        Revert()
    elseif cmd == "auto" then
        if rest == "on" then db.autoApply = true
        elseif rest == "off" then db.autoApply = false
        else db.autoApply = not db.autoApply end
        Print("Auto-apply on device change: " .. (db.autoApply and "on" or "off"))
        UpdateUI()
    elseif cmd == "list" then
        Print("Current device: |cffffd100" .. tostring(currentDevice) .. "|r")
        local any = false
        for name, p in pairs(db.profiles) do
            any = true
            print("  - " .. name .. "  (saved " .. date("%Y-%m-%d %H:%M", p.savedAt) .. ")")
        end
        if not any then print("  (no saved profiles)") end
    elseif cmd == "delete" then
        DeleteProfile(rest ~= "" and rest or nil)
    else
        Print("commands: /sndp [show | save | revert | auto [on|off] | list | delete [device name]]")
    end
end

----------------------------------------------------------------------
-- Events
----------------------------------------------------------------------

local events = CreateFrame("Frame")
events:RegisterEvent("ADDON_LOADED")
events:RegisterEvent("PLAYER_LOGIN")
events:RegisterEvent("SOUND_DEVICE_UPDATE")
events:RegisterEvent("CVAR_UPDATE")

events:SetScript("OnEvent", function(_, event, arg1)
    if event == "ADDON_LOADED" then
        if arg1 ~= ADDON_NAME then return end
        SoundProfilesDB = SoundProfilesDB or {}
        db = SoundProfilesDB
        db.profiles = db.profiles or {}
        if db.autoApply == nil then db.autoApply = true end
    elseif event == "PLAYER_LOGIN" then
        CheckDevice(true)
    elseif not db or not currentDevice then
        return
    elseif event == "SOUND_DEVICE_UPDATE" then
        ScheduleDeviceCheck()
    elseif event == "CVAR_UPDATE" and type(arg1) == "string" then
        local name = arg1:lower()
        if name == "sound_outputdriverindex" or name == "sound_outputdrivername" then
            ScheduleDeviceCheck()
        elseif name:find("^sound_") then
            UpdateUI()
        end
    end
end)

-- https://luacheck.readthedocs.io/en/stable/config.html
-- Run from the repo root: luacheck .

std = "lua51" -- the version WoW uses
max_line_length = 140
ignore = { "212/self" } -- event handlers often don't need self

-- Game API the addons read. Add to this list when you use something new; check
-- the spelling first, since catching typos is the point of the list.
read_globals = {
    -- namespaces and tables
    "C_Bank", "C_CVar", "C_Container", "C_Item", "C_MythicPlus", "C_PvP", "C_SeasonInfo",
    "C_SpecializationInfo", "C_Spell", "C_Timer", "C_TooltipInfo", "Enum", "ITEM_QUALITY_COLORS",
    "PVPUtil", "RAID_CLASS_COLORS",
    -- frames
    "CreateFrame", "GameTooltip", "GameTooltip_Hide", "Minimap", "StaticPopup_Show", "UIParent",
    "UISpecialFrames",
    -- functions
    "BreakUpLargeNumbers", "GetCVar", "GetCurrentArenaSeason", "GetCursorPosition", "GetExpansionLevel",
    "GetInstanceInfo", "GetPersonalRatedInfo", "GetRealmName", "GetTime", "GetXPExhaustion",
    "InCombatLockdown", "IsInInstance", "IsPlayerAtEffectiveMaxLevel", "IsShiftKeyDown",
    "IsXPUserDisabled", "RequestRatedInfo", "SetCVar", "Sound_GameSystem_GetOutputDriverNameByIndex",
    "UnitClass", "UnitGUID", "UnitIsAFK", "UnitLevel", "UnitName", "UnitXP", "UnitXPMax",
    "date", "issecretvalue", "strtrim", "time", "tinsert", "wipe",
    -- text
    "CANCEL", "DELETE", "NO", "OKAY", "YES",
}

-- Tables the game expects addons to add to.
globals = { "ColorPickerFrame", "SlashCmdList", "StaticPopupDialogs" }

-- The only globals each addon may create.
for _, addon in ipairs({ "ClimbRate", "ColorSequence", "SoundProfiles", "UseItOrLoseIt", "XPTracker" }) do
    files["addons/" .. addon .. "/*.lua"] = {
        globals = {
            addon .. "DB",
            addon .. "_OnAddonCompartmentClick",
            "SLASH_" .. addon:upper() .. "1",
            "SLASH_" .. addon:upper() .. "2",
        },
    }
end

-- Specs build a fake game client out of globals.
files["tests/*.lua"] = { ignore = { "11.", "12.", "14." } }

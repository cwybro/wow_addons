-- Run from the repo root: lua tests/run.lua

package.path = "tests/?.lua;" .. package.path
local T = require("support")
local test, equal, contains, lacks, plain = T.test, T.equal, T.contains, T.lacks, T.plain

----------------------------------------------------------------------
-- A fake WoW client
----------------------------------------------------------------------

-- Remember where things are placed, to read the window from top to bottom.
local BasicWidget = T.widget
T.widget = function()
    local widget = BasicWidget()
    widget.SetPoint = function(_, ...) widget.point = { ... } end
    return widget
end

local SHUFFLE, BLITZ, ARENA_2V2, ARENA_3V3 = 7, 9, 1, 2
local RESTORATION, BALANCE = 105, 102
local SPECS = {
    { id = RESTORATION, name = "Restoration", role = "HEALER" },
    { id = BALANCE, name = "Balance", role = "DAMAGER" },
}
-- Rating needed to leave each rank, and the rank that leads to (0 for none).
local TIERS = {
    { name = "Unranked", ascendRating = 1000, ascendTier = 2 },
    { name = "Combatant I", ascendRating = 1200, ascendTier = 3 },
    { name = "Combatant II", ascendRating = 1400, ascendTier = 4 },
    { name = "Challenger I", ascendRating = 1600, ascendTier = 5 },
    { name = "Elite", ascendRating = 0, ascendTier = 0 },
}
local DAY = 24 * 60 * 60

-- Hidden values claim to be numbers, but using one is an error.
local SECRET = setmetatable({}, { __add = function() error("used a secret value") end })
local realType = type
type = function(value) return value == SECRET and "number" or realType(value) end
issecretvalue = function(value) return value == SECRET end

local game           -- the client's state; replaced before each test
local chat = {}      -- lines printed since the last call to Chat()
local timers = {}
local frames = {}
local lines = {}     -- graph lines
local tooltip = {}

T.setup = function()
    game = {
        now = 1798500000,
        season = 42,
        seasonEndsIn = 0,
        character = "Alt",
        spec = 1,
        server = {},       -- the real ratings; see OnServer
        cache = {},        -- what the client currently holds, by bracket
        serverIsLate = false, -- answers arrive, but still with the old numbers
    }
    chat, timers, frames, lines, tooltip = {}, {}, {}, {}, {}
    ClimbRateDB, ClimbRateFrame, ClimbRateMinimapButton = nil, nil, nil
end

print = function(line) chat[#chat + 1] = line end
time = function() return math.floor(game.now) end
date = function(format, when) return os.date("!" .. format, when) end
tinsert = table.insert
math.atan2 = math.atan2 or math.atan -- removed after Lua 5.2

RAID_CLASS_COLORS, SlashCmdList, UISpecialFrames = {}, {}, {}
for i, tier in ipairs(TIERS) do _G["PVP_RANK_" .. i .. "_NAME"] = tier.name end

C_Timer = { After = function(delay, callback) timers[#timers + 1] = { at = game.now + delay, callback = callback } end }
C_SeasonInfo = { GetTimeUntilCurrentPVPSeasonEnd = function() return game.seasonEndsIn end }
PVPUtil = { GetCurrentSeasonText = function() return "Midnight Season " .. (game.season - 40) end }
GetCurrentArenaSeason = function() return game.season end
C_SpecializationInfo = {
    GetSpecialization = function() return game.spec end,
    GetSpecializationInfo = function(index)
        local spec = SPECS[index]
        return spec.id, spec.name, "", 1, spec.role
    end,
}
UnitName = function() return game.character end
UnitClass = function() return "Druid", "DRUID" end
UnitGUID = function() return "Player-1" end
GetRealmName = function() return "Realm" end
GetCursorPosition = function() return 500, 600 end

local function TierFor(rating)
    for i, tier in ipairs(TIERS) do
        if rating < tier.ascendRating then return i end
    end
    return #TIERS
end

GetPersonalRatedInfo = function(bracket)
    local held = game.cache[bracket]
    if not held then return 0, 0, 0, 0, 0, 0, 0, 0, false, nil, nil, 0, 0, 0, 0 end
    return held.rating, held.best, 0, held.games, held.wins, 0, 0, 0, false, TierFor(held.rating), nil,
        held.rounds, held.roundsWon, 0, 0
end
C_PvP = {
    GetPvpTierInfo = function(id)
        local tier = TIERS[id]
        return tier and { pvpTierEnum = id, ascendRating = tier.ascendRating, ascendTier = tier.ascendTier }
    end,
    IsRatedSoloShuffle = function() return game.match == SHUFFLE end,
    IsRatedSoloRBG = function() return game.match == BLITZ end,
    -- Hidden until the match is over. Always 0 in 2v2 and 3v3.
    GetScoreInfoByPlayerGuid = function() return game.match and { postmatchMMR = game.mmr } end,
}

GameTooltip = T.widget()
GameTooltip.SetOwner = function() tooltip = {} end
GameTooltip.AddLine = function(_, text) tooltip[#tooltip + 1] = plain(text) end
GameTooltip.AddDoubleLine = function(_, left, right) tooltip[#tooltip + 1] = plain(left) .. ": " .. plain(tostring(right)) end
GameTooltip_Hide = function() end
UIParent = T.widget()
Minimap = T.widget()
Minimap.GetWidth = function() return 200 end
Minimap.GetEffectiveScale = function() return 1 end
Minimap.GetCenter = function() return 500, 500 end
CreateFrame = function(_, name)
    local frame = T.widget()
    frames[#frames + 1] = frame
    if name then _G[name] = frame end
    frame.CreateLine = function()
        local line = T.widget()
        line.SetStartPoint = function(_, _, _, x, y) line.from = { x, y } end
        line.SetEndPoint = function(_, _, _, x, y) line.to = { x, y } end
        lines[#lines + 1] = line
        return line
    end
    return frame
end

----------------------------------------------------------------------
-- Driving the addon
----------------------------------------------------------------------

local function Fire(event, ...)
    frames[1].scripts.OnEvent(frames[1], event, ...) -- the addon's event frame
end

-- Lets time pass, running timers in the order they're due.
local function Wait(seconds)
    local stop = game.now + seconds
    while true do
        local nextIndex
        for i, timer in ipairs(timers) do
            if timer.at <= stop and (not nextIndex or timer.at < timers[nextIndex].at) then nextIndex = i end
        end
        if not nextIndex then break end
        local timer = table.remove(timers, nextIndex)
        game.now = timer.at
        timer.callback()
    end
    game.now = stop
end

-- The server's numbers for the current character, spec, season and bracket.
-- 2v2 and 3v3 have one rating for every spec.
local function OnServer(bracket)
    local spec = (bracket == ARENA_2V2 or bracket == ARENA_3V3) and "any" or game.spec
    local key = table.concat({ game.character, spec, game.season, bracket }, "/")
    game.server[key] = game.server[key] or { rating = 0, best = 0, games = 0, wins = 0, rounds = 0, roundsWon = 0 }
    return game.server[key]
end

local function SetServer(bracket, values)
    local stats = OnServer(bracket)
    for field, value in pairs(values) do stats[field] = value end
    stats.best = math.max(stats.best, stats.rating)
end

RequestRatedInfo = function()
    C_Timer.After(0.2, function()
        if not game.serverIsLate then
            for _, bracket in ipairs({ SHUFFLE, BLITZ, ARENA_2V2, ARENA_3V3 }) do
                local copy = {}
                for field, value in pairs(OnServer(bracket)) do copy[field] = value end
                game.cache[bracket] = copy
            end
        end
        Fire("PVP_RATED_STATS_UPDATE")
    end)
end

local function EnterWorld()
    Fire("PLAYER_ENTERING_WORLD", false)
    Wait(10)
end

local function Login(character)
    game.character = character
    game.cache = {}
    frames, timers = {}, {}
    T.load("addons/ClimbRate/ClimbRate.lua", "ClimbRate")
    Fire("ADDON_LOADED", "ClimbRate")
    EnterWorld()
end

local function SwitchSpec(index)
    game.spec = index
    Fire("PLAYER_SPECIALIZATION_CHANGED", "player")
end

-- Plays one match. `won` is rounds for a shuffle, or whether any other match was won.
local function Play(bracket, ratingChange, won)
    game.match, game.mmr = bracket, SECRET
    Wait(600)
    local stats = OnServer(bracket)
    stats.rating = stats.rating + ratingChange
    stats.best = math.max(stats.best, stats.rating)
    stats.games = stats.games + 1
    if bracket == SHUFFLE then
        stats.rounds, stats.roundsWon = stats.rounds + 6, stats.roundsWon + won
    elseif won then
        stats.wins = stats.wins + 1
    end
    Fire("PVP_MATCH_COMPLETE", 0, 600) -- the scoreboard is still hidden at this moment
    game.mmr = (bracket == SHUFFLE or bracket == BLITZ) and stats.rating + 100 or 0
    Wait(10)
    game.match = nil
    EnterWorld()
end

local function PlayMany(count, bracket, ratingChange, won)
    for _ = 1, count do Play(bracket, ratingChange, won) end
end

local function Record(spec, bracket, season, character)
    local data = ClimbRateDB.seasons[season or 42]
    local specs = data and data.records[(character or game.character) .. "-Realm"]
    return specs and specs[spec] and specs[spec][bracket]
end

local function Slash(command) SlashCmdList.CLIMBRATE(command) end

-- Everything printed since the last call, without colours.
local function Chat()
    local text = plain(table.concat(chat, "\n"))
    chat = {}
    return text
end

local function OpenWindow()
    Slash("")
    Wait(1)
    return ClimbRateFrame
end

local function VisibleRows()
    local rows = {}
    for _, row in ipairs(ClimbRateFrame.rows) do
        if row:IsShown() then rows[#rows + 1] = row end
    end
    return rows
end

local function Cell(rowIndex, column) return plain(tostring(VisibleRows()[rowIndex].cells[column].text)) end

-- The window's headers and rows from top to bottom, as { text, row }.
local function Shown()
    local shown = {}
    for _, header in ipairs(ClimbRateFrame.headers) do
        if header:IsShown() then shown[#shown + 1] = { y = header.point[3], text = plain(header.text) } end
    end
    for _, row in ipairs(VisibleRows()) do
        shown[#shown + 1] = { y = row.point[3], text = plain(row.cells.name.text), row = row }
    end
    table.sort(shown, function(a, b) return a.y > b.y end)
    return shown
end

-- The row names under a header, in order; nil if the header isn't there.
local function Section(title)
    local names
    for _, item in ipairs(Shown()) do
        if not item.row then
            if names then break end
            if item.text == title then names = {} end
        elseif names then
            names[#names + 1] = item.text
        end
    end
    return names and table.concat(names, ", ")
end

-- The characters in the Blitz list, in order.
local function Listed() return (Section("Battleground Blitz"):gsub(" Restoration", "")) end

local function HoverRow(index)
    local row = VisibleRows()[index]
    row.scripts.OnEnter(row)
    return table.concat(tooltip, "\n")
end

local function ClickColumn(column)
    local header = ClimbRateFrame.columns[column]
    header.scripts.OnClick(header)
end

----------------------------------------------------------------------
-- Reading and saving ratings
----------------------------------------------------------------------

test("picks up a season already under way", function()
    SetServer(BLITZ, { rating = 1210, best = 1250, games = 30, wins = 17 })
    Login("Alt")
    local record = Record(RESTORATION, BLITZ)
    equal(record.rating, 1210)
    equal(record.best, 1250)
    equal(record.rank, "Combatant II")
    equal(record.nextRating, 1400)
    equal(#record.points, 1)
end)

test("saves nothing for a spec without rated games", function()
    Login("Alt")
    equal(next(ClimbRateDB.seasons), nil)
    OpenWindow()
    equal(ClimbRateFrame.empty:IsShown(), true)
end)

test("ignores numbers that arrive before it has asked for them", function()
    Login("Alt")
    game.cache[BLITZ] = { rating = 900, best = 900, games = 5, wins = 2, rounds = 0, roundsWon = 0 }
    SwitchSpec(2)
    Fire("PVP_RATED_STATS_UPDATE")
    equal(next(ClimbRateDB.seasons), nil)
end)

test("records each match, and matchmaking rating once it's readable", function()
    Login("Alt")
    Play(BLITZ, 40, true)
    Play(BLITZ, 30, true)
    local record = Record(RESTORATION, BLITZ)
    equal(record.rating, 70)
    equal(record.mmr, 170)
    equal(#record.points, 2)
end)

test("keeps shuffle rounds apart from matches", function()
    Login("Alt")
    PlayMany(11, SHUFFLE, 20, 4)
    local record = Record(RESTORATION, SHUFFLE)
    equal(record.games, 11)
    equal(record.rounds, 66)
    OpenWindow()
    equal(Cell(1, "games"), "11")
    equal(Cell(1, "winRate"), "67%")
end)

test("doesn't file the old spec's numbers under the new one", function()
    SetServer(BLITZ, { rating = 1210, games = 30, wins = 17 })
    Login("Alt")
    game.serverIsLate = true
    SwitchSpec(2)
    SetServer(BLITZ, { rating = 900, games = 12, wins = 5 })
    Wait(2.5) -- answered, but still with the old spec's numbers
    equal(Record(BALANCE, BLITZ), nil)
    game.serverIsLate = false
    Wait(6)
    equal(Record(BALANCE, BLITZ).rating, 900)
    equal(Record(RESTORATION, BLITZ).rating, 1210)
end)

test("ignores a rating that suddenly reads as zero", function()
    SetServer(BLITZ, { rating = 1210, games = 30, wins = 17 })
    Login("Alt")
    game.cache[BLITZ].rating = 0
    Fire("PVP_RATED_STATS_UPDATE")
    equal(Record(RESTORATION, BLITZ).rating, 1210)
end)

test("updates the last point when only the rating is corrected", function()
    Login("Alt")
    PlayMany(2, BLITZ, 100, true)
    game.cache[BLITZ].rating = 190
    Fire("PVP_RATED_STATS_UPDATE")
    local points = Record(RESTORATION, BLITZ).points
    equal(#points, 2)
    equal(points[2][3], 190)
end)

test("needs a lower match count confirmed before believing it", function()
    Login("Alt")
    PlayMany(5, BLITZ, 10, true)
    game.cache[BLITZ].games, game.cache[BLITZ].rating = 3, 30
    Fire("PVP_RATED_STATS_UPDATE")
    equal(Record(RESTORATION, BLITZ).games, 5)
    Fire("PVP_RATED_STATS_UPDATE")
    equal(Record(RESTORATION, BLITZ).games, 3)
    equal(#Record(RESTORATION, BLITZ).points, 3)
end)

----------------------------------------------------------------------
-- 2v2 and 3v3
----------------------------------------------------------------------

test("records 2v2 and 3v3 matches", function()
    Login("Alt")
    PlayMany(2, ARENA_2V2, 40, true)
    Play(ARENA_3V3, 30, false)
    OpenWindow()
    equal(Section("Alt"), "2v2 Arena, 3v3 Arena")
    equal(Section("2v2 Arena"), "Alt")
    equal(Section("3v3 Arena"), "Alt")
    equal(Cell(1, "rating"), "80")
    equal(Cell(1, "games"), "2")
    equal(Cell(1, "winRate"), "100%")
    local text = HoverRow(1)
    contains(text, "Alt\n2v2 Arena, Midnight Season 2")
    contains(text, "Won 2 of 2 matches")
    lacks(text, "Matchmaking rating")
end)

test("lists an arena rating once, whichever specs were played", function()
    SetServer(ARENA_3V3, { rating = 1500, games = 40, wins = 22 })
    Login("Alt")
    SwitchSpec(2)
    Wait(10)
    Play(ARENA_3V3, 15, true)
    SwitchSpec(1)
    Wait(10)
    OpenWindow()
    equal(Section("Alt"), "3v3 Arena")
    equal(Section("3v3 Arena"), "Alt")
    equal(Cell(1, "rating"), "1515")
end)

-- An unchanged arena rating must not look like the old spec's numbers.
test("reads the new spec straight away when only arenas were played", function()
    SetServer(ARENA_2V2, { rating = 1500, games = 40, wins = 22 })
    Login("Alt")
    SwitchSpec(2)
    SetServer(BLITZ, { rating = 900, games = 12, wins = 5 })
    Wait(2.5)
    equal(Record(BALANCE, BLITZ).rating, 900)
end)

test("puts arenas after the current spec and before the others", function()
    SetServer(BLITZ, { rating = 1300, games = 30, wins = 17 })
    SetServer(ARENA_2V2, { rating = 1500, games = 40, wins = 22 })
    Login("Alt")
    SwitchSpec(2)
    SetServer(BLITZ, { rating = 900, games = 12, wins = 5 })
    Wait(10)
    OpenWindow()
    equal(Section("Alt"), "Balance Blitz, 2v2 Arena, Restoration Blitz")
end)

test("prints arenas and shows them in the minimap tooltip", function()
    SetServer(ARENA_2V2, { rating = 1350, games = 40, wins = 22 })
    Login("Alt")
    Chat()
    Slash("list")
    contains(Chat(), "2v2 Arena: Alt, 1350 (Combatant II, 50 to Challenger I), 40 matches, 55% won")
    Slash("raw")
    contains(Chat(), "2v2 Arena: rating 1350, best 1350, matches 40, matches won 22")
    ClimbRateMinimapButton.scripts.OnEnter(ClimbRateMinimapButton)
    contains(table.concat(tooltip, "\n"), "2v2 Arena: 1350")
end)

----------------------------------------------------------------------
-- Judging progress
----------------------------------------------------------------------

test("doesn't judge pace or win rate from a few matches", function()
    Login("Alt")
    PlayMany(5, BLITZ, 15, true)
    OpenWindow()
    equal(Cell(1, "pace"), "too few matches")
    contains(VisibleRows()[1].cells.winRate.text, "|cff808080") -- grey
    contains(HoverRow(1), "Too few to judge")
end)

test("reports a climb, with an estimate for the next rank", function()
    SetServer(BLITZ, { rating = 1210, games = 30, wins = 17 })
    Login("Alt")
    for i = 1, 12 do Play(BLITZ, i % 4 == 0 and -8 or 14, i % 4 ~= 0) end
    OpenWindow()
    equal(Cell(1, "pace"), "+8.5, climbing")
    local text = HoverRow(1)
    contains(text, "Last 12 matches: +102 rating, +8.5 per match")
    contains(text, "At this pace, Challenger I: about 11 more matches")
end)

test("calls alternating wins and losses steady", function()
    SetServer(BLITZ, { rating = 1210, games = 30, wins = 17 })
    Login("Alt")
    for i = 1, 20 do Play(BLITZ, i % 2 == 0 and -12 or 12, i % 2 == 1) end
    OpenWindow()
    equal(Cell(1, "pace"), "+0.0, steady")
    lacks(HoverRow(1), "At this pace")
end)

test("reports a fall", function()
    SetServer(BLITZ, { rating = 1500, games = 30, wins = 17 })
    Login("Alt")
    for i = 1, 12 do Play(BLITZ, i % 4 == 0 and 8 or -14, i % 4 == 0) end
    OpenWindow()
    contains(Cell(1, "pace"), "falling")
end)

test("bases the pace on the latest matches only", function()
    Login("Alt")
    PlayMany(10, BLITZ, 100, true)
    PlayMany(20, BLITZ, -5, false)
    OpenWindow()
    equal(Cell(1, "pace"), "-5.0, falling")
end)

test("shows the range a win rate could really be", function()
    SetServer(SHUFFLE, { rating = 1771, games = 9, rounds = 54, roundsWon = 23 })
    Login("Alt")
    OpenWindow()
    contains(HoverRow(1), "Won 23 of 54 rounds: 42.6%\nLikely true win rate: 30 to 56%")
end)

test("shows the distance to the next rank, or none at the top", function()
    SetServer(BLITZ, { rating = 1350, games = 30, wins = 17 })
    SetServer(SHUFFLE, { rating = 2400, games = 60, rounds = 360, roundsWon = 200 })
    Login("Alt")
    OpenWindow()
    equal(Cell(1, "toNext"), "Elite")
    equal(Cell(2, "toNext"), "Combatant II, 50 to Challenger I")
end)

----------------------------------------------------------------------
-- Seasons
----------------------------------------------------------------------

test("records nothing between seasons", function()
    SetServer(BLITZ, { rating = 1210, games = 30, wins = 17 })
    Login("Alt")
    game.cache[BLITZ].rating = 1300
    game.season = 0
    Fire("PVP_RATED_STATS_UPDATE")
    equal(ClimbRateDB.seasons[0], nil)
    equal(Record(RESTORATION, BLITZ).rating, 1210)
    OpenWindow()
    contains(ClimbRateFrame.status.text, "No PvP season is active")
end)

test("doesn't file last season's numbers under a new season", function()
    SetServer(BLITZ, { rating = 1210, games = 30, wins = 17 })
    Login("Alt")
    game.season, game.serverIsLate = 43, true
    EnterWorld()
    equal(ClimbRateDB.seasons[43], nil)
end)

test("compares with last season at the same number of matches", function()
    SetServer(BLITZ, { rating = 1200, games = 28, wins = 15 })
    Login("Alt")
    PlayMany(4, BLITZ, 10, true)
    game.season = 43
    SetServer(BLITZ, { rating = 1250, games = 29, wins = 16 })
    EnterWorld()
    Play(BLITZ, 20, true)
    OpenWindow()
    equal(ClimbRateFrame.season.text, "Midnight Season 3")
    contains(HoverRow(1), "Midnight Season 2\nLast recorded: 1240 after 32 matches (best 1240)\n"
        .. "After 30 matches: 1220 (this season +50)")
    ClimbRateFrame.older.scripts.OnClick()
    equal(ClimbRateFrame.season.text, "Midnight Season 2")
    equal(Cell(1, "rating"), "1240")
end)

test("says when the season ends only if the game knows", function()
    Login("Alt")
    OpenWindow()
    lacks(ClimbRateFrame.status.text, "Season ends")
    game.seasonEndsIn = 45 * DAY + 100
    ClimbRateFrame.scripts.OnShow(ClimbRateFrame)
    contains(ClimbRateFrame.status.text, "Season ends in 45 days")
end)

----------------------------------------------------------------------
-- Window, commands and minimap button
----------------------------------------------------------------------

local function LoginThree()
    SetServer(BLITZ, { rating = 1300, games = 40, wins = 18 })
    Login("Alt")
    game.character = "Main"
    SetServer(BLITZ, { rating = 1550, games = 60, wins = 33 })
    Login("Main")
    game.character = "Newbie"
    SetServer(BLITZ, { rating = 1390, games = 4, wins = 4 })
    Login("Newbie")
end

test("lists characters side by side and sorts by any column", function()
    LoginThree()
    OpenWindow()
    equal(Listed(), "Main, Newbie, Alt")
    ClickColumn("name")
    equal(Listed(), "Alt, Main, Newbie")
    ClickColumn("games")
    equal(Listed(), "Main, Alt, Newbie")
    ClickColumn("toNext")
    equal(Listed(), "Newbie, Main, Alt")
end)

test("sorts win rates with too few matches last, either way", function()
    LoginThree()
    OpenWindow()
    ClickColumn("winRate")
    equal(Listed(), "Main, Alt, Newbie")
    ClickColumn("winRate")
    equal(Listed(), "Alt, Main, Newbie")
end)

test("keeps the character being played on top, whatever the sort", function()
    LoginThree() -- playing Newbie
    OpenWindow()
    for _, column in ipairs({ "rating", "name", "toNext", "games", "winRate", "pace" }) do
        for _ = 1, 2 do -- each direction
            ClickColumn(column)
            equal(Shown()[1].text, "Newbie")
            equal(Section("Newbie"), "Restoration Blitz")
        end
    end
    equal(Cell(1, "rating"), "1390")
end)

test("marks the character being played in the bracket lists", function()
    LoginThree()
    OpenWindow()
    ClickColumn("games") -- rows are reused, so the mark has to move
    ClickColumn("games")
    local marked = {}
    for _, item in ipairs(Shown()) do
        if item.row and item.row.mine:IsShown() then marked[#marked + 1] = item.text end
    end
    equal(table.concat(marked, ", "), "Newbie Restoration")
end)

test("leaves out the top section for a character without rated matches", function()
    LoginThree()
    Login("Fresh")
    OpenWindow()
    equal(Section("Fresh"), nil)
    equal(Shown()[1].text, "Battleground Blitz")
    contains(plain(ClimbRateFrame.graph.title.text), "Main Restoration")
end)

test("puts the current spec first, and follows a switch", function()
    SetServer(SHUFFLE, { rating = 1500, games = 20, rounds = 120, roundsWon = 60 })
    SetServer(BLITZ, { rating = 1300, games = 30, wins = 17 })
    Login("Alt")
    SwitchSpec(2)
    SetServer(BLITZ, { rating = 900, games = 12, wins = 5 })
    Wait(10)
    OpenWindow()
    equal(Section("Alt"), "Balance Blitz, Restoration Shuffle, Restoration Blitz")
    contains(plain(ClimbRateFrame.graph.title.text), "Alt Balance, Battleground Blitz")
    SwitchSpec(1)
    Wait(10)
    equal(Section("Alt"), "Restoration Shuffle, Restoration Blitz, Balance Blitz")
end)

test("shows the character's own numbers for an older season", function()
    LoginThree()
    game.season = 43
    game.character = "Alt"
    SetServer(BLITZ, { rating = 700, games = 5, wins = 3 })
    Login("Alt")
    game.character = "Newbie"
    Login("Newbie") -- hasn't played the new season
    OpenWindow()
    equal(Section("Newbie"), nil)
    ClimbRateFrame.older.scripts.OnClick()
    equal(Section("Newbie"), "Restoration Blitz")
    equal(Cell(1, "rating"), "1390")
end)

test("graphs the character being played until another row is clicked", function()
    LoginThree()
    OpenWindow()
    contains(plain(ClimbRateFrame.graph.title.text), "Newbie Restoration")
    for _, item in ipairs(Shown()) do
        if item.text == "Main Restoration" then item.row.scripts.OnClick(item.row) end
    end
    contains(plain(ClimbRateFrame.graph.title.text), "Main Restoration")
    ClickColumn("name")
    contains(plain(ClimbRateFrame.graph.title.text), "Main Restoration")
end)

test("draws a graph that stays inside its panel", function()
    Login("Alt")
    PlayMany(3, BLITZ, 25, true)
    OpenWindow()
    equal(#lines, 2)
    for _, line in ipairs(lines) do
        for _, point in ipairs({ line.from, line.to }) do
            equal(point[1] >= 0 and point[1] <= 660 and point[2] >= 0 and point[2] <= 96, true)
        end
    end
end)

test("prints the season and the game's own numbers", function()
    LoginThree()
    Chat()
    Slash("list")
    contains(Chat(), "Battleground Blitz: Main Restoration, 1550 (Challenger I, 50 to Elite), 60 matches, 55% won")
    Slash("raw")
    contains(Chat(), "Battleground Blitz: rating 1390, best 1390, matches 4")
end)

test("forgets a character in every season, but not the one being played", function()
    LoginThree()
    Slash("forget alt-realm")
    equal(Record(RESTORATION, BLITZ, 42, "Alt"), nil)
    equal(ClimbRateDB.chars["Alt-Realm"], nil)
    Chat()
    Slash("forget newbie-realm")
    contains(Chat(), "can't forget")
end)

test("opens from the addon compartment and closes again", function()
    Login("Alt")
    ClimbRate_OnAddonCompartmentClick()
    equal(ClimbRateFrame:IsShown(), true)
    ClimbRate_OnAddonCompartmentClick()
    equal(ClimbRateFrame:IsShown(), false)
end)

test("shows this spec in the minimap tooltip, and moves and hides the button", function()
    SetServer(BLITZ, { rating = 1350, games = 30, wins = 17 })
    Login("Alt")
    local button = ClimbRateMinimapButton
    button.scripts.OnEnter(button)
    contains(table.concat(tooltip, "\n"), "Battleground Blitz: 1350 (Combatant II, 50 to Challenger I)")
    button.scripts.OnDragStart(button)
    button.scripts.OnUpdate(button)
    button.scripts.OnDragStop(button)
    equal(math.floor(ClimbRateDB.minimapAngle + 0.5), 90)
    equal(button.scripts.OnUpdate, nil)
    Slash("minimap")
    equal(button:IsShown(), false)
end)

T.finish()

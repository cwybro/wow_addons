-- ClimbRate: how each character and spec is doing in rated PvP this season,
-- and how fast its rating is moving.

local ADDON_NAME = ...
local PREFIX = "|cff33ccffClimb Rate|r: "

-- Keys are the bracket indexes GetPersonalRatedInfo takes (see
-- CONQUEST_BRACKET_INDEXES in Blizzard's Constants.lua). A shuffle match is
-- six rounds, so it needs fewer matches than Blitz to say as much.
--   window:   how many recent matches the pace covers
--   minPace:  matches needed before a pace is shown
--   minTries: rounds (shuffle) or matches (the rest) before a win rate counts
--   shared:   one rating for the whole character, whatever spec it's in
local SHUFFLE, BLITZ, ARENA_2V2, ARENA_3V3 = 7, 9, 1, 2
local BRACKETS = {
    [SHUFFLE] = { title = "Solo Shuffle", short = "Shuffle", window = 10, minPace = 5, minTries = 60, unit = "rounds" },
    [BLITZ] = { title = "Battleground Blitz", short = "Blitz", window = 20, minPace = 10, minTries = 20, unit = "matches" },
    [ARENA_2V2] = { title = "2v2 Arena", short = "2v2 Arena", window = 20, minPace = 10, minTries = 20, unit = "matches", shared = true },
    [ARENA_3V3] = { title = "3v3 Arena", short = "3v3 Arena", window = 20, minPace = 10, minTries = 20, unit = "matches", shared = true },
}
local BRACKET_ORDER = { SHUFFLE, BLITZ, ARENA_2V2, ARENA_3V3 }
local NO_SPEC = 0           -- saved in place of a spec ID for shared brackets

local MIN_STEPS = 5         -- separate rating changes needed to judge a trend
local TREND_ERRORS = 2      -- how many standard errors from zero counts as a trend
local WEEK = 7 * 24 * 60 * 60
local MAX_STALE_RETRIES = 3

local db                    -- ClimbRateDB
local myKey                 -- "Name-Realm"
local readySpec             -- spec we have asked the server about since switching to it
local lastRead              -- { spec = id, [bracket] = signature } from the last good read
local staleRetries = 0
local viewSeason            -- season shown in the window; nil means the latest
local UI                    -- main frame (created lazily)
local UpdateUI              -- forward decl

local function Print(msg) print(PREFIX .. msg) end

----------------------------------------------------------------------
-- Reading the client
----------------------------------------------------------------------

-- Scoreboard values are "secret" to addons during a match; doing maths on or
-- saving one is an error, so treat them as missing.
local function Num(value)
    if issecretvalue and issecretvalue(value) then return nil end
    return type(value) == "number" and value or nil
end

-- 0 between seasons, or before the client knows.
local function CurrentSeason()
    return GetCurrentArenaSeason and Num(GetCurrentArenaSeason()) or 0
end

local function CurrentSpec()
    local index = C_SpecializationInfo.GetSpecialization()
    if not index then return nil end
    local id, name, _, icon, role = C_SpecializationInfo.GetSpecializationInfo(index)
    if not id or id == 0 or not name then return nil end
    return id, name, icon, role
end

local function RankName(tierInfo)
    return tierInfo and _G["PVP_RANK_" .. tierInfo.pvpTierEnum .. "_NAME"]
end

-- The current spec's numbers for a bracket, or nil if they can't be read yet.
local function ReadBracket(bracket)
    local rating, best, _, games, wins, _, _, _, _, tier, ladder, rounds, roundsWon = GetPersonalRatedInfo(bracket)
    local info = {
        rating = Num(rating), best = Num(best), games = Num(games), wins = Num(wins),
        rounds = Num(rounds), roundsWon = Num(roundsWon), ladder = Num(ladder),
    }
    if not (info.rating and info.best and info.games and info.wins) then return nil end
    if bracket == SHUFFLE and not (info.rounds and info.roundsWon) then return nil end

    tier = Num(tier)
    local tierInfo = tier and C_PvP.GetPvpTierInfo(tier)
    if tierInfo then
        info.rank = RankName(tierInfo)
        local nextInfo = tierInfo.ascendTier and C_PvP.GetPvpTierInfo(tierInfo.ascendTier)
        if nextInfo and nextInfo.pvpTierEnum ~= tierInfo.pvpTierEnum and tierInfo.ascendRating > 0 then
            info.nextRank, info.nextRating = RankName(nextInfo), tierInfo.ascendRating
        end
    end
    return info
end

local function Signature(info)
    return table.concat({ info.rating, info.best, info.games, info.wins, info.rounds or 0, info.roundsWon or 0 }, ":")
end

----------------------------------------------------------------------
-- Saving
----------------------------------------------------------------------

-- The spec a bracket's numbers are saved under.
local function SavedSpec(bracket, spec)
    return BRACKETS[bracket].shared and NO_SPEC or spec
end

local function FindRecord(season, key, spec, bracket)
    local data = db.seasons[season]
    local specs = data and data.records[key]
    local brackets = specs and specs[spec]
    return brackets and brackets[bracket]
end

local function MakeRecord(season, key, spec, bracket)
    local data = db.seasons[season] or { records = {} }
    db.seasons[season] = data
    data.name = PVPUtil and PVPUtil.GetCurrentSeasonText and PVPUtil.GetCurrentSeasonText() or data.name
    local specs = data.records[key] or {}
    data.records[key] = specs
    local brackets = specs[spec] or {}
    specs[spec] = brackets
    -- points: one { time, games, rating } per change, oldest first
    brackets[bracket] = brackets[bracket] or { games = 0, rating = 0, points = {} }
    return brackets[bracket]
end

-- The most recent earlier season with games for this character, spec and bracket.
local function PreviousRecord(season, key, spec, bracket)
    local bestID, bestRecord
    for id in pairs(db.seasons) do
        if id < season and (not bestID or id > bestID) then
            local record = FindRecord(id, key, spec, bracket)
            if record and record.games > 0 then bestID, bestRecord = id, record end
        end
    end
    return bestRecord, bestID
end

local function SaveBracket(season, spec, bracket, info)
    if info.games == 0 then return end
    local record = FindRecord(season, myKey, spec, bracket)
    local signature = Signature(info)

    -- Right after a season starts the client can still hold last season's numbers.
    local previous = PreviousRecord(season, myKey, spec, bracket)
    if previous and signature == Signature(previous) then return end

    if record and record.games > 0 then
        -- A rating doesn't fall to nothing; that's a half-loaded reply.
        if info.rating == 0 and record.rating > 100 then return end
        -- Games played can't go down within a season. If the server repeats
        -- it, the saved numbers were the wrong ones, so replace them.
        if info.games < record.games then
            if record.doubt ~= signature then
                record.doubt = signature
                return
            end
            while #record.points > 0 and record.points[#record.points][2] > info.games do
                table.remove(record.points)
            end
        end
    end

    record = MakeRecord(season, myKey, spec, bracket)
    record.doubt = nil
    record.rank, record.nextRank, record.nextRating, record.ladder = nil, nil, nil, nil
    for field, value in pairs(info) do record[field] = value end
    record.seen = time()

    local last = record.points[#record.points]
    if last and last[2] == info.games then
        last[3] = info.rating
    else
        record.points[#record.points + 1] = { time(), info.games, info.rating }
    end
end

local function RequestStats()
    readySpec = CurrentSpec()
    if readySpec then RequestRatedInfo() end
end

-- Runs when the server answers a rated stats request, whoever asked.
local function ReadStats()
    local spec, name, icon, role = CurrentSpec()
    -- Solo ratings are only given for the current spec, and still describe the
    -- old one just after switching. Wait for an answer to our own request.
    if not spec or spec ~= readySpec then return end

    local read, stale = { spec = spec }, false
    local infos = {}
    for bracket in pairs(BRACKETS) do
        local info = ReadBracket(bracket)
        if info then
            infos[bracket], read[bracket] = info, Signature(info)
            if not BRACKETS[bracket].shared and lastRead and lastRead.spec ~= spec and info.games > 0
                and lastRead[bracket] == read[bracket] then
                stale = true
            end
        end
    end
    if stale and staleRetries < MAX_STALE_RETRIES then
        staleRetries = staleRetries + 1
        C_Timer.After(2, RequestStats)
        return
    end
    staleRetries = 0
    lastRead = read

    -- Between seasons there's no telling which season the numbers belong to.
    local season = CurrentSeason()
    if season == 0 then return end
    db.specs[spec] = { name = name, icon = icon, role = role }
    for bracket, info in pairs(infos) do SaveBracket(season, SavedSpec(bracket, spec), bracket, info) end
    UpdateUI()
end

-- Hidden matchmaking rating, which only the final scoreboard shows. Returns
-- false if it isn't readable yet. Arenas only give a team average, so they're
-- left out.
local function SaveMMR(season, spec, bracket)
    local info = C_PvP.GetScoreInfoByPlayerGuid(UnitGUID("player"))
    if not info or (issecretvalue and issecretvalue(info)) then return false end
    local mmr = Num(info.postmatchMMR)
    if not mmr or mmr <= 0 then return false end
    MakeRecord(season, myKey, spec, bracket).mmr = mmr
    return true
end

local function OnMatchComplete()
    local bracket = C_PvP.IsRatedSoloShuffle() and SHUFFLE or C_PvP.IsRatedSoloRBG() and BLITZ
    if not bracket then return end
    local season, spec = CurrentSeason(), CurrentSpec()
    if season > 0 and spec and not SaveMMR(season, spec, bracket) then
        C_Timer.After(1, function() SaveMMR(season, spec, bracket) end)
    end
    C_Timer.After(2, RequestStats)
end

----------------------------------------------------------------------
-- The numbers
----------------------------------------------------------------------

-- Wins, tries: rounds for Solo Shuffle, matches for the rest.
local function WinCounts(record, bracket)
    if bracket == SHUFFLE then return record.roundsWon, record.rounds end
    return record.wins, record.games
end

-- 95% Wilson interval: the range the true win rate plausibly lies in.
local function WinRange(wins, tries)
    local z = 1.96
    local p, zz = wins / tries, z * z / tries
    local middle = (p + zz / 2) / (1 + zz)
    local spread = z * math.sqrt(p * (1 - p) / tries + zz / (4 * tries)) / (1 + zz)
    return math.max(0, middle - spread), math.min(1, middle + spread)
end

-- Rating change per match over the most recent matches the addon saw.
-- Returns { games, change, perGame, enough, trend }.
local function Pace(record, bracket)
    local points, rules = record.points, BRACKETS[bracket]
    local last = #points
    if last == 0 then return { games = 0, change = 0, enough = false } end
    local first = last
    while first > 1 and points[first - 1][2] >= points[last][2] - rules.window do first = first - 1 end

    local games = points[last][2] - points[first][2]
    local change = points[last][3] - points[first][3]
    local pace = { games = games, change = change, enough = false }
    if games < rules.minPace or last - first < MIN_STEPS then return pace end
    pace.enough = true
    pace.perGame = change / games

    -- Is that more than ordinary ups and downs would produce? Steps can cover
    -- several matches if some were played without the addon.
    local sum = 0
    for i = first + 1, last do
        local n = points[i][2] - points[i - 1][2]
        sum = sum + (points[i][3] - points[i - 1][3] - n * pace.perGame) ^ 2 / n
    end
    local standardError = math.sqrt(sum / (last - first - 1) / games)
    if math.abs(pace.perGame) <= TREND_ERRORS * standardError then
        pace.trend = "steady"
    else
        pace.trend = pace.perGame > 0 and "climbing" or "falling"
    end
    return pace
end

-- Rating change in the past week, and the time it's measured from.
local function WeekChange(record)
    local points = record.points
    local from
    for _, point in ipairs(points) do
        if from and point[1] > time() - WEEK then break end
        from = point
    end
    if not from or from == points[#points] then return nil end
    return points[#points][3] - from[3], from[1]
end

-- Rating once this many matches had been played, if the addon was watching.
local function RatingAtGames(record, games)
    local found
    for _, point in ipairs(record.points) do
        if point[2] > games then break end
        found = point
    end
    if found and games - found[2] <= 5 then return found[3], found[2] end
end

local function LatestSeason()
    local latest
    for id in pairs(db.seasons) do latest = math.max(latest or id, id) end
    return latest
end

local function SeasonName(id)
    return db.seasons[id].name or ("PvP season " .. id)
end

local function CharLabel(key)
    local char = db.chars[key]
    local mine = db.chars[myKey]
    local name = char and (char.realm == mine.realm and char.name) or key
    local color = char and RAID_CLASS_COLORS[char.class]
    return color and color:WrapTextInColorCode(name) or name
end

-- One entry per character and spec that has played the bracket in the season.
local function Entries(season, bracket)
    local entries = {}
    local data = db.seasons[season]
    for key, specs in pairs(data and data.records or {}) do
        for spec, brackets in pairs(specs) do
            local record = brackets[bracket]
            if record and record.games > 0 then
                local wins, tries = WinCounts(record, bracket)
                entries[#entries + 1] = {
                    season = season, bracket = bracket, key = key, spec = spec, record = record,
                    wins = wins, tries = tries, pace = Pace(record, bracket),
                    winRate = tries > 0 and wins / tries or nil,
                    enoughWins = tries >= BRACKETS[bracket].minTries,
                }
            end
        end
    end
    return entries
end

-- Entries without enough data for the chosen column go last either way.
local SORT_VALUES = {
    name = function(e) return e.key end,
    rating = function(e) return e.record.rating end,
    toNext = function(e) return e.record.nextRating and e.record.nextRating - e.record.rating end,
    games = function(e) return e.record.games end,
    winRate = function(e) return e.enoughWins and e.winRate or nil end,
    pace = function(e) return e.pace.enough and e.pace.perGame or nil end,
}

local function SortEntries(entries)
    local value = SORT_VALUES[db.sort]
    table.sort(entries, function(a, b)
        local x, y = value(a), value(b)
        if x ~= y then
            if x == nil or y == nil then return y == nil end
            if db.sortAscending then return x < y end
            return x > y
        end
        if a.record.rating ~= b.record.rating then return a.record.rating > b.record.rating end
        if a.key ~= b.key then return a.key < b.key end
        return a.spec < b.spec
    end)
    return entries
end

-- The character being played: the spec they're in, then shared brackets, then
-- their other specs.
local function MyEntries(entriesByBracket)
    local mine, currentSpec = {}, CurrentSpec()
    for order, bracket in ipairs(BRACKET_ORDER) do
        for _, entry in ipairs(entriesByBracket[bracket]) do
            if entry.key == myKey then
                entry.order = order
                mine[#mine + 1] = entry
            end
        end
    end
    table.sort(mine, function(a, b)
        if a.spec == b.spec then return a.order < b.order end
        if a.spec == currentSpec or b.spec == currentSpec then return a.spec == currentSpec end
        return a.spec < b.spec
    end)
    return mine
end

----------------------------------------------------------------------
-- Wording
----------------------------------------------------------------------

local GREY = "|cff808080"
local TREND_COLORS = { climbing = "|cff40ff40", falling = "|cffff6060", steady = "|cffffffff" }

local function SpecName(entry)
    local spec = db.specs[entry.spec]
    return spec and spec.name
end

local function EntryName(entry)
    local spec = SpecName(entry)
    return CharLabel(entry.key) .. (spec and " " .. spec or "")
end

local function RankText(record)
    local rank = record.rank or "?"
    if not record.nextRating then return rank end
    return ("%s, %d to %s"):format(rank, math.max(0, record.nextRating - record.rating), record.nextRank or "next rank")
end

local function WinText(entry)
    if not entry.winRate then return GREY .. "-|r" end
    return ("%s%.0f%%|r"):format(entry.enoughWins and "|cffffffff" or GREY, entry.winRate * 100)
end

local function PaceText(entry)
    local pace = entry.pace
    if not pace.enough then return GREY .. "too few matches|r" end
    return ("%s%+.1f, %s|r"):format(TREND_COLORS[pace.trend], pace.perGame, pace.trend)
end

----------------------------------------------------------------------
-- UI
----------------------------------------------------------------------

local WIDTH, HEIGHT, ROW_HEIGHT, HEADER_HEIGHT = 720, 500, 24, 26
local LIST_WIDTH = WIDTH - 60
local GRAPH_HEIGHT = 96
local MAX_GRAPH_POINTS = 100
local COLUMNS = {
    { key = "name",    title = "Character and spec",  x = 4,   width = 190 },
    { key = "rating",  title = "Rating",              x = 198, width = 44 },
    { key = "toNext",  title = "Rank",                x = 246, width = 190 },
    { key = "games",   title = "Matches",             x = 440, width = 52 },
    { key = "winRate", title = "Win rate",            x = 496, width = 54 },
    { key = "pace",    title = "Rating per match",    x = 554, width = 104 },
}

local function SameEntry(a, b)
    return a and b and a.key == b.key and a.spec == b.spec and a.bracket == b.bracket
end

local function Row_OnEnter(self)
    local entry = self.entry
    local record, pace, rules = entry.record, entry.pace, BRACKETS[entry.bracket]
    local tip = GameTooltip
    local function Line(label, value) tip:AddDoubleLine(label, value, 1, 0.82, 0, 1, 1, 1) end
    local function Note(text) tip:AddLine(text, 0.6, 0.6, 0.6, true) end

    tip:SetOwner(self, "ANCHOR_RIGHT")
    tip:AddLine(EntryName(entry))
    tip:AddLine(rules.title .. ", " .. SeasonName(entry.season), 1, 1, 1)
    Line("Rating", ("%d (season best %d)"):format(record.rating, record.best))
    if record.mmr then Line("Matchmaking rating, last match", record.mmr) end
    if record.ladder then Line(rules.shared and "Ladder position" or "Spec ladder position", record.ladder) end
    Line("Rank", RankText(record))

    tip:AddLine(" ")
    Line("Matches", record.games)
    if entry.winRate then
        local low, high = WinRange(entry.wins, entry.tries)
        Line(("Won %d of %d %s"):format(entry.wins, entry.tries, rules.unit), ("%.1f%%"):format(entry.winRate * 100))
        Line("Likely true win rate", ("%.0f to %.0f%%"):format(low * 100, high * 100))
        if not entry.enoughWins then Note(("Too few to judge: counts from %d %s."):format(rules.minTries, rules.unit)) end
    end

    tip:AddLine(" ")
    if pace.enough then
        Line(("Last %d matches"):format(pace.games), ("%+d rating, %+.1f per match"):format(pace.change, pace.perGame))
        if pace.trend == "steady" then
            Note("Steady: no more than normal ups and downs.")
        elseif pace.trend == "climbing" and record.nextRating and record.nextRating > record.rating then
            Line("At this pace, " .. (record.nextRank or "next rank"),
                ("about %d more matches"):format(math.ceil((record.nextRating - record.rating) / pace.perGame)))
        end
    else
        Note(("Pace needs at least %d matches recorded by this addon in %d or more updates. So far: %d."):format(
            rules.minPace, MIN_STEPS, pace.games))
    end
    if entry.season == CurrentSeason() then
        local change, since = WeekChange(record)
        if change then Line("Since " .. date("%b %d", since), ("%+d rating"):format(change)) end
    end
    Line("Season average", ("%+.1f per match from 0"):format(record.rating / record.games))

    local previous, previousID = PreviousRecord(entry.season, entry.key, entry.spec, entry.bracket)
    if previous then
        tip:AddLine(" ")
        tip:AddLine(SeasonName(previousID), 1, 1, 1)
        Line("Last recorded", ("%d after %d matches (best %d)"):format(previous.rating, previous.games, previous.best))
        local rating, games = RatingAtGames(previous, record.games)
        if rating then Line(("After %d matches"):format(games), ("%d (this season %+d)"):format(rating, record.rating - rating)) end
    end
    tip:AddLine(" ")
    Note("Updated " .. date("%Y-%m-%d", record.seen) .. ". Click to show its graph.")
    tip:Show()
end

local function CreateRow(parent)
    local row = CreateFrame("Button", nil, parent)
    row:SetSize(LIST_WIDTH, ROW_HEIGHT)
    row:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
    row.selected = row:CreateTexture(nil, "BACKGROUND")
    row.selected:SetAllPoints()
    row.selected:SetColorTexture(1, 1, 1, 0.08)
    -- Marks the character being played in the bracket lists.
    row.mine = row:CreateTexture(nil, "ARTWORK")
    row.mine:SetSize(2, ROW_HEIGHT - 6)
    row.mine:SetPoint("LEFT")
    row.mine:SetColorTexture(1, 0.82, 0, 0.9)
    row.icon = row:CreateTexture(nil, "ARTWORK")
    row.icon:SetSize(18, 18)
    row.icon:SetPoint("LEFT", 4, 0)
    row.cells = {}
    for i, column in ipairs(COLUMNS) do
        local cell = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        local indent = i == 1 and 24 or 0
        cell:SetPoint("LEFT", column.x + indent, 0)
        cell:SetWidth(column.width - indent)
        cell:SetJustifyH("LEFT")
        cell:SetWordWrap(false)
        row.cells[column.key] = cell
    end
    row:SetScript("OnClick", function(self)
        UI.selected = self.entry
        UpdateUI()
    end)
    row:SetScript("OnEnter", Row_OnEnter)
    row:SetScript("OnLeave", GameTooltip_Hide)
    return row
end

-- Rating against matches played, with the previous season in grey behind it.
local function DrawGraph(entry)
    local graph = UI.graph
    for _, line in ipairs(graph.lines) do line:Hide() end
    graph.high:SetText("")
    graph.low:SetText("")
    if not entry then
        graph.title:SetText("")
        return
    end
    local previous = PreviousRecord(entry.season, entry.key, entry.spec, entry.bracket)
    local label = ("%s, %s: rating by matches played"):format(EntryName(entry), BRACKETS[entry.bracket].title)
    local points = entry.record.points
    if #points < 2 then
        graph.title:SetText(label .. GREY .. " (appears after more matches)|r")
        return
    end
    local comparing = previous and #previous.points > 1
    graph.title:SetText(label .. (comparing and GREY .. " (grey: previous season)|r" or ""))

    local series = { points }
    if comparing then series[2] = previous.points end
    local minX, maxX, minY, maxY = math.huge, -math.huge, math.huge, -math.huge
    for _, list in ipairs(series) do
        for _, point in ipairs(list) do
            minX, maxX = math.min(minX, point[2]), math.max(maxX, point[2])
            minY, maxY = math.min(minY, point[3]), math.max(maxY, point[3])
        end
    end
    graph.high:SetText(maxY)
    graph.low:SetText(minY)

    local width, height = LIST_WIDTH - 50, GRAPH_HEIGHT - 30
    local function Position(point)
        return 42 + (point[2] - minX) / math.max(1, maxX - minX) * width,
            6 + (point[3] - minY) / math.max(1, maxY - minY) * height
    end
    local used = 0
    for index = #series, 1, -1 do
        local list = series[index]
        local step = math.max(1, math.ceil((#list - 1) / MAX_GRAPH_POINTS))
        local i = 1
        while i < #list do
            local after = math.min(i + step, #list)
            used = used + 1
            local line = graph.lines[used] or graph:CreateLine(nil, "ARTWORK")
            graph.lines[used] = line
            line:SetThickness(index == 1 and 2 or 1)
            if index == 1 then line:SetColorTexture(0.2, 0.8, 1, 1) else line:SetColorTexture(0.5, 0.5, 0.5, 0.8) end
            line:SetStartPoint("BOTTOMLEFT", graph, Position(list[i]))
            line:SetEndPoint("BOTTOMLEFT", graph, Position(list[after]))
            line:Show()
            i = after
        end
    end
end

local function SeasonList()
    local ids = {}
    for id in pairs(db.seasons) do ids[#ids + 1] = id end
    table.sort(ids)
    return ids
end

local function StepSeason(direction)
    local ids = SeasonList()
    for i, id in ipairs(ids) do
        if id == (viewSeason or LatestSeason()) and ids[i + direction] then
            viewSeason = ids[i + direction]
            break
        end
    end
    UpdateUI()
end

local function MakeButton(parent, text, width, onClick)
    local button = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    button:SetSize(width, 20)
    button:SetText(text)
    button:SetScript("OnClick", onClick)
    return button
end

local function CreateUI()
    local f = CreateFrame("Frame", "ClimbRateFrame", UIParent, "BackdropTemplate")
    f:SetSize(WIDTH, HEIGHT)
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
    tinsert(UISpecialFrames, "ClimbRateFrame") -- close with Escape

    local title = f:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    title:SetPoint("TOP", 0, -18)
    title:SetText("Climb Rate")
    f.season = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    f.season:SetPoint("TOP", title, "BOTTOM", 0, -5)
    f.older = MakeButton(f, "<", 24, function() StepSeason(-1) end)
    f.older:SetPoint("RIGHT", f.season, "LEFT", -6, 0)
    f.newer = MakeButton(f, ">", 24, function() StepSeason(1) end)
    f.newer:SetPoint("LEFT", f.season, "RIGHT", 6, 0)
    local close = CreateFrame("Button", nil, f, "UIPanelCloseButton")
    close:SetPoint("TOPRIGHT", -6, -6)

    f.columns = {}
    for _, column in ipairs(COLUMNS) do
        local header = CreateFrame("Button", nil, f)
        header:SetSize(column.width, 18)
        header:SetPoint("TOPLEFT", 20 + column.x, -58)
        header.text = header:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        header.text:SetPoint("LEFT")
        header:SetScript("OnClick", function()
            if db.sort == column.key then
                db.sortAscending = not db.sortAscending
            else
                -- Names read A to Z, and the closest next rank matters most.
                db.sort, db.sortAscending = column.key, column.key == "name" or column.key == "toNext"
            end
            UpdateUI()
        end)
        f.columns[column.key] = header
    end

    local scroll = CreateFrame("ScrollFrame", nil, f, "UIPanelScrollFrameTemplate")
    scroll:SetPoint("TOPLEFT", 20, -78)
    scroll:SetPoint("BOTTOMRIGHT", -38, GRAPH_HEIGHT + 46)
    f.content = CreateFrame("Frame", nil, scroll)
    f.content:SetSize(LIST_WIDTH, 1)
    scroll:SetScrollChild(f.content)

    f.empty = f.content:CreateFontString(nil, "OVERLAY", "GameFontDisable")
    f.empty:SetPoint("TOPLEFT", 8, -12)
    f.empty:SetWidth(LIST_WIDTH - 20)
    f.empty:SetJustifyH("LEFT")
    f.empty:SetText("Nothing recorded yet. Log in to each character, and switch to each spec you play once.")

    f.graph = CreateFrame("Frame", nil, f)
    f.graph:SetSize(LIST_WIDTH, GRAPH_HEIGHT)
    f.graph:SetPoint("BOTTOMLEFT", 20, 38)
    f.graph.lines = {}
    f.graph.title = f.graph:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    f.graph.title:SetPoint("TOPLEFT", 4, 0)
    f.graph.high = f.graph:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    f.graph.high:SetPoint("TOPLEFT", 4, -18)
    f.graph.low = f.graph:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    f.graph.low:SetPoint("BOTTOMLEFT", 4, 2)

    f.status = f:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    f.status:SetPoint("BOTTOMLEFT", 24, 20)

    f.rows, f.headers = {}, {}
    f:SetScript("OnShow", function()
        RequestStats()
        UpdateUI()
    end)
    return f
end

local function StatusText()
    if CurrentSeason() == 0 then return "No PvP season is active, so nothing is being recorded." end
    -- 0 when Blizzard hasn't set an end date.
    local left = C_SeasonInfo and C_SeasonInfo.GetTimeUntilCurrentPVPSeasonEnd
        and Num(C_SeasonInfo.GetTimeUntilCurrentPVPSeasonEnd()) or 0
    local ends = left > 0 and ("Season ends in %d days. "):format(math.floor(left / 86400)) or ""
    return ends .. "Grey win rates have too few matches to compare. Hover a row for details."
end

UpdateUI = function()
    if not UI or not UI:IsShown() or not myKey then return end
    local season = viewSeason or LatestSeason()
    local ids = SeasonList()
    UI.season:SetText(season and SeasonName(season) or "")
    UI.older:SetShown(#ids > 1)
    UI.newer:SetShown(#ids > 1)
    UI.older:SetEnabled(season ~= ids[1])
    UI.newer:SetEnabled(season ~= ids[#ids])
    for _, column in ipairs(COLUMNS) do
        UI.columns[column.key].text:SetText((db.sort == column.key and "|cffffffff" or "|cffffd100") .. column.title .. "|r")
    end

    local y, rowCount, headerCount = 0, 0, 0
    local graphed, first
    local function AddHeader(text)
        headerCount = headerCount + 1
        local header = UI.headers[headerCount] or UI.content:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        UI.headers[headerCount] = header
        header:SetPoint("TOPLEFT", 4, -y - 8)
        header:SetText(text)
        header:Show()
        y = y + HEADER_HEIGHT
    end
    local function AddRow(entry, name, marked)
        rowCount = rowCount + 1
        local row = UI.rows[rowCount] or CreateRow(UI.content)
        UI.rows[rowCount] = row
        row.entry = entry
        first = first or entry
        if SameEntry(entry, UI.selected) then graphed = entry end
        local spec, char = db.specs[entry.spec], db.chars[entry.key]
        row.icon:SetTexture(spec and spec.icon or char and "Interface\\Icons\\ClassIcon_" .. char.class)
        row.mine:SetShown(marked)
        row.cells.name:SetText(name)
        row.cells.rating:SetText(entry.record.rating)
        row.cells.toNext:SetText(RankText(entry.record))
        row.cells.games:SetText(entry.record.games)
        row.cells.winRate:SetText(WinText(entry))
        row.cells.pace:SetText(PaceText(entry))
        row:SetPoint("TOPLEFT", 0, -y)
        row:Show()
        y = y + ROW_HEIGHT
    end

    local entriesByBracket = {}
    for _, bracket in ipairs(BRACKET_ORDER) do
        entriesByBracket[bracket] = season and SortEntries(Entries(season, bracket)) or {}
    end
    -- First, so it's also what the graph shows until a row is clicked.
    local mine = MyEntries(entriesByBracket)
    if #mine > 0 then AddHeader(CharLabel(myKey)) end
    for _, entry in ipairs(mine) do
        local spec = SpecName(entry)
        AddRow(entry, (spec and spec .. " " or "") .. BRACKETS[entry.bracket].short, false)
    end
    for _, bracket in ipairs(BRACKET_ORDER) do
        local entries = entriesByBracket[bracket]
        if #entries > 0 then AddHeader(BRACKETS[bracket].title) end
        for _, entry in ipairs(entries) do
            AddRow(entry, EntryName(entry), entry.key == myKey)
        end
    end
    graphed = graphed or first
    for i, row in ipairs(UI.rows) do
        if i > rowCount then row:Hide() else row.selected:SetShown(SameEntry(row.entry, graphed)) end
    end
    for i = headerCount + 1, #UI.headers do UI.headers[i]:Hide() end
    UI.content:SetHeight(math.max(y, 1))
    UI.empty:SetShown(rowCount == 0)
    UI.status:SetText(StatusText())
    DrawGraph(graphed)
end

local function ToggleUI()
    if not myKey then return end
    UI = UI or CreateUI()
    UI:SetShown(not UI:IsShown())
end

-- Addon compartment (minimap addon menu) entry; referenced from the TOC.
function ClimbRate_OnAddonCompartmentClick()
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
    GameTooltip:AddLine("Climb Rate")
    local season, spec = LatestSeason(), CurrentSpec()
    local shown = false
    for _, bracket in ipairs(BRACKET_ORDER) do
        local record = season and spec and FindRecord(season, myKey, SavedSpec(bracket, spec), bracket)
        if record and record.games > 0 then
            shown = true
            GameTooltip:AddDoubleLine(BRACKETS[bracket].title, ("%d (%s)"):format(record.rating, RankText(record)),
                1, 0.82, 0, 1, 1, 1)
        end
    end
    if not shown then GameTooltip:AddLine("No rated matches recorded for this spec.", 1, 1, 1) end
    GameTooltip:AddLine(" ")
    GameTooltip:AddLine("Click to open. Drag to move.", 0.6, 0.6, 0.6)
    GameTooltip:AddLine("Hide with /climb minimap", 0.6, 0.6, 0.6)
    GameTooltip:Show()
end

local function CreateMinimapButton()
    local b = CreateFrame("Button", "ClimbRateMinimapButton", Minimap)
    b:SetSize(31, 31)
    b:SetFrameStrata("MEDIUM")
    b:SetFrameLevel(8)
    b:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight", "ADD")

    local background = b:CreateTexture(nil, "BACKGROUND")
    background:SetTexture("Interface\\Minimap\\UI-Minimap-Background")
    background:SetSize(24, 24)
    background:SetPoint("CENTER")

    local icon = b:CreateTexture(nil, "ARTWORK")
    icon:SetTexture("Interface\\Icons\\INV_BannerPVP_02") -- same as the TOC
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

local function PrintSeason()
    local season = LatestSeason()
    if not season then
        Print("nothing recorded yet.")
        return
    end
    Print(SeasonName(season))
    for _, bracket in ipairs(BRACKET_ORDER) do
        for _, entry in ipairs(SortEntries(Entries(season, bracket))) do
            print(("  %s: %s, %d (%s), %d matches, %s won, %s"):format(BRACKETS[bracket].title,
                EntryName(entry), entry.record.rating, RankText(entry.record),
                entry.record.games, WinText(entry), PaceText(entry)))
        end
    end
end

-- What the game itself reports for this spec, to compare with its own tooltip.
local function PrintRaw()
    local spec, name = CurrentSpec()
    Print(("season %d, spec %s (%s)"):format(CurrentSeason(), tostring(spec), tostring(name)))
    for _, bracket in ipairs(BRACKET_ORDER) do
        local info = ReadBracket(bracket)
        print("  " .. BRACKETS[bracket].title .. ": " .. (info
            and ("rating %d, best %d, matches %d, matches won %d, rounds %d, rounds won %d, next rank at %s"):format(
                info.rating, info.best, info.games, info.wins, info.rounds or 0, info.roundsWon or 0,
                tostring(info.nextRating))
            or "not readable yet"))
    end
end

local function Forget(name)
    for key in pairs(db.chars) do
        if key:lower() == name:lower() then
            if key == myKey then
                Print("can't forget the character you're playing.")
                return
            end
            db.chars[key] = nil
            for _, data in pairs(db.seasons) do data.records[key] = nil end
            Print("forgot " .. key .. " in every season.")
            UpdateUI()
            return
        end
    end
    Print("no character called \"" .. name .. "\". Use the full Name-Realm, such as " .. myKey .. ".")
end

SLASH_CLIMBRATE1 = "/climbrate"
SLASH_CLIMBRATE2 = "/climb"
SlashCmdList.CLIMBRATE = function(msg)
    if not myKey then return end
    local cmd, rest = (msg or ""):match("^%s*(%S*)%s*(.-)%s*$")
    cmd = cmd:lower()
    if cmd == "" or cmd == "show" then
        ToggleUI()
    elseif cmd == "list" then
        PrintSeason()
    elseif cmd == "raw" then
        PrintRaw()
    elseif cmd == "minimap" then
        db.hideMinimap = not db.hideMinimap
        Print("minimap button " .. (db.hideMinimap and "hidden" or "shown"))
        UpdateMinimapButton()
    elseif cmd == "chars" then
        Print("characters:")
        for key in pairs(db.chars) do print("  " .. key) end
    elseif cmd == "forget" and rest ~= "" then
        Forget(rest)
    else
        Print("commands: /climb [show | list | raw | minimap | chars | forget Name-Realm]")
    end
end

----------------------------------------------------------------------
-- Events
----------------------------------------------------------------------

local events = CreateFrame("Frame")
events:RegisterEvent("ADDON_LOADED")
events:RegisterEvent("PLAYER_ENTERING_WORLD")
events:RegisterEvent("PVP_RATED_STATS_UPDATE")
events:RegisterEvent("PVP_MATCH_COMPLETE")
events:RegisterUnitEvent("PLAYER_SPECIALIZATION_CHANGED", "player")

events:SetScript("OnEvent", function(_, event, arg1)
    if event == "ADDON_LOADED" then
        if arg1 ~= ADDON_NAME then return end
        ClimbRateDB = ClimbRateDB or {}
        db = ClimbRateDB
        db.chars = db.chars or {}     -- ["Name-Realm"] = name, realm, class
        db.specs = db.specs or {}     -- [specID] = name, icon, role
        db.seasons = db.seasons or {} -- [id].records["Name-Realm"][specID or NO_SPEC][bracket]
        db.sort = SORT_VALUES[db.sort] and db.sort or "rating"
        db.minimapAngle = db.minimapAngle or 230 -- degrees, counterclockwise from the right
    elseif event == "PLAYER_ENTERING_WORLD" then
        if not myKey then
            local name, realm = UnitName("player"), GetRealmName()
            myKey = name .. "-" .. realm
            db.chars[myKey] = { name = name, realm = realm, class = select(2, UnitClass("player")) }
            UpdateMinimapButton()
        end
        C_Timer.After(3, RequestStats) -- also covers leaving a match
    elseif event == "PLAYER_SPECIALIZATION_CHANGED" then
        if CurrentSpec() ~= readySpec then
            readySpec = nil
            C_Timer.After(2, RequestStats)
        end
    elseif event == "PVP_MATCH_COMPLETE" then
        OnMatchComplete()
    elseif event == "PVP_RATED_STATS_UPDATE" and myKey then
        ReadStats()
    end
end)

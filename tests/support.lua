-- Shared helpers for the specs: a tiny test runner and a stand-in for WoW's
-- frames. Specs define whatever game API their addon calls.

local M = {}

local realPrint = print
local passed, failed = 0, 0

-- Runs one test. `setup`, if a spec sets it, runs first.
function M.test(name, fn)
    if M.setup then M.setup() end
    local ok, err = xpcall(fn, debug.traceback)
    if ok then
        passed = passed + 1
    else
        failed = failed + 1
        realPrint("FAIL  " .. name .. "\n" .. tostring(err))
    end
end

-- Call at the end of each spec.
function M.finish()
    realPrint(("%d passed, %d failed"):format(passed, failed))
    os.exit(failed == 0 and 0 or 1)
end

function M.equal(actual, expected)
    if actual ~= expected then
        error(("expected %s, got %s"):format(tostring(expected), tostring(actual)), 2)
    end
end

function M.contains(text, part)
    if not text:find(part, 1, true) then
        error(("expected to find %q in:\n%s"):format(part, text), 2)
    end
end

function M.lacks(text, part)
    if text:find(part, 1, true) then
        error(("did not expect %q in:\n%s"):format(part, text), 2)
    end
end

-- Removes WoW colour codes.
function M.plain(text)
    return (text:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""))
end

-- A frame, font string or texture. It remembers its scripts, text and whether
-- it's shown; any other method (SetPoint, SetSize...) does nothing.
function M.widget()
    local widget = { scripts = {}, shown = true }
    local methods = {}
    function methods:SetScript(event, handler) self.scripts[event] = handler end
    methods.HookScript = methods.SetScript
    function methods:IsShown() return self.shown end
    function methods:SetShown(shown)
        local wasShown = self.shown
        self.shown = shown and true or false
        if self.shown and not wasShown and self.scripts.OnShow then self.scripts.OnShow(self) end
    end
    function methods:Show() self:SetShown(true) end
    function methods:Hide() self:SetShown(false) end
    function methods:SetText(text) self.text = text end
    function methods:GetText() return self.text end
    function methods:SetChecked(checked) self.checked = checked end
    function methods:GetChecked() return self.checked end
    function methods:CreateFontString() return M.widget() end
    methods.CreateTexture = methods.CreateFontString

    return setmetatable(widget, { __index = function(_, key)
        if methods[key] then return methods[key] end
        -- WoW methods are capitalised; the addon's own fields aren't.
        if type(key) == "string" and key:match("^%u") then return function() end end
    end })
end

-- Loads an addon file the way WoW does, passing its name.
function M.load(path, addonName)
    assert(loadfile(path))(addonName, {})
end

return M

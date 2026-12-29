-- Runs every tests/*_spec.lua in its own Lua process, because each spec sets up
-- its own fake WoW client in the global environment.
-- Usage, from the repo root: lua tests/run.lua

local lua = arg[-1] or "lua"
local listing = assert(io.popen("ls tests/*_spec.lua"))
local count, failed = 0, 0
for spec in listing:lines() do
    count = count + 1
    print("== " .. spec)
    io.stdout:flush() -- keep this above the output of the spec itself
    local status = os.execute(('"%s" "%s"'):format(lua, spec))
    -- Lua 5.1 returns the exit status; later versions return true or nil.
    if status ~= 0 and status ~= true then failed = failed + 1 end
end
listing:close()

assert(count > 0, "no specs found; run this from the repo root")
print(("%d of %d spec files passed"):format(count - failed, count))
os.exit(failed == 0 and 0 or 1)

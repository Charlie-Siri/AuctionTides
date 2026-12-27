-- Offline check of the herb-price cutoff. Run from the addon folder: luajit tests/market_shift.lua
local dir = arg[1] or "."
local CUT = 499334
local frames = {}
function CreateFrame()
    local f = setmetatable({ scripts = {} }, { __index = function() return function() end end })
    f.SetScript = function(self, k, fn) self.scripts[k] = fn end
    frames[#frames + 1] = f
    return f
end
C_Timer = { After = function() end, NewTicker = function() end, NewTimer = function() return { Cancel = function() end } end }
function strtrim(s) return (s:gsub("^%s+", ""):gsub("%s+$", "")) end
function wipe(t) for k in pairs(t) do t[k] = nil end return t end
function time() return (CUT + 100) * 3600 end
date = os.date
function GetTime() return 100 end
function GetRealmName() return "" end
function UnitFactionGroup() return "Horde" end
function UnitName() return "Tester" end
function GetBuildInfo() return "1.60.1" end
SlashCmdList = {}
-- 1 herb, 2 cloth, 3 potion, 4 dye made from the herb, 5 cloth item using the dye, 6 cloth item
local CLASS = { [1] = { 7, 9 }, [2] = { 7, 5 }, [3] = { 0, 1 }, [4] = { 7, 11 }, [5] = { 4, 1 }, [6] = { 4, 1 } }
C_Item = { GetItemInfoInstant = function(id) return id, nil, nil, nil, 1, CLASS[id][1], CLASS[id][2] end,
    GetItemInfo = function(id) return "Item" .. id end }
function print() end
local function R(output, reagent) return { output = output, learned = false, reagents = { { ids = { reagent }, qty = 1 } } } end
AuctionTidesCharDB = { professions = { Tailoring = { recipes = { [50] = R(5, 4), [40] = R(4, 1), [60] = R(6, 2) } } } }
local ns = {}
for _, f in ipairs({ "Log.lua", "Locale.lua", "Core.lua", "History.lua", "MarketShift.lua", "Recipes.lua", "Watch.lua", "Analysis.lua" }) do
    assert(loadfile(dir .. "/" .. f))("AuctionTides", ns)
end
for _, f in ipairs(frames) do if f.scripts.OnEvent then f.scripts.OnEvent(f, "ADDON_LOADED", "AuctionTides") end end
for id = 1, 6 do
    for h = CUT - 60, CUT + 100, 10 do ns.Record(id, h < CUT and 100 or 50, 10, 0, h) end
end
ns.RefreshHerbBased()

local checks, failed = 0, 0
local function Check(name, ok)
    checks = checks + 1
    if not ok then failed = failed + 1; io.write("FAIL: ", name, "\n") end
end
for _, id in ipairs({ 1, 3, 4, 5 }) do
    Check("herb-based item " .. id .. " drops the old samples", ns.IgnoredSamples(id) == 6 and ns.Series(id).h[1] == CUT)
    Check("item " .. id .. " typical price is the new one", ns.Analyze(id).typical == 50)
end
for _, id in ipairs({ 2, 6 }) do Check("item " .. id .. " keeps everything", ns.IgnoredSamples(id) == 0 and #ns.Series(id).h == 17) end
ns.Record(1, 40, 5, 0, CUT + 101)
Check("a new sample shows up", ns.Series(1).p[#ns.Series(1).p] == 40)
ns.FlushHistory(false)
Check("old samples stay in the saved history", ns.Realm().series[1]:match("^(%d+)") == tostring(CUT - 60))
ns.SetShift(false)
Check("off: every sample is back", #ns.Series(1).h == 18)
io.write(("%d checks, %d failed\n"):format(checks, failed))
os.exit(failed == 0 and 0 or 1)

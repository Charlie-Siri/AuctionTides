-- Offline check of Auction Tides' trend and rebound verdicts on synthetic markets.
local dir = arg[1] or "."   -- run from the addon folder: luajit tests/trend_sim.lua
local frames = {}
local function Frame()
    local f = { scripts = {} }
    function f:SetScript(k, fn) self.scripts[k] = fn end
    setmetatable(f, { __index = function() return function() end end })
    frames[#frames + 1] = f
    return f
end
function CreateFrame() return Frame() end
C_Timer = { After = function() end, NewTicker = function() end }
C_AuctionHouse = setmetatable({}, { __index = function() return function() end end })
function hooksecurefunc() end
function strtrim(s) return (s:gsub("^%s+", ""):gsub("%s+$", "")) end
function wipe(t) for k in pairs(t) do t[k] = nil end return t end
NOW = os.time()
function time() return NOW end
date = os.date
function GetTime() return 100 end
function debugprofilestop() return 0 end
function GetRealmName() return "Forever" end
function UnitFactionGroup() return "Horde" end
function UnitName() return "Tester" end
function GetBuildInfo() return "1.60.1" end
SlashCmdList = {}
C_Item = { GetItemInfoInstant = function(id) return id, nil, nil, nil, 134400, 7, 9 end,
    GetItemInfo = function(id) return "Item" .. id, nil, 1, nil, nil, nil, nil, 200 end }
function GetItemInfo(id) return "Item" .. id, "|cffffffff|Hitem:" .. id .. "|h[Item" .. id .. "]|h|r", 1, 1, 1, "Trade Goods", "Herb", 200 end
function GetItemInfoInstant(id) return id, "Trade Goods", "Herb", "", 134400, 7, 9 end
function print() end
local ns = {}
for _, f in ipairs({ "Log.lua", "Locale.lua", "Core.lua", "Progress.lua", "History.lua", "MarketShift.lua", "Recipes.lua", "Watch.lua", "Analysis.lua" }) do
    assert(loadfile(dir .. "/" .. f))("AuctionTides", ns)
end
for _, f in ipairs(frames) do if f.scripts.OnEvent then f.scripts.OnEvent(f, "ADDON_LOADED", "AuctionTides") end end
assert(ns.db, "db loaded")
ns.db.settings.ignoreOldHerbPrices = false   -- the simulated herbs need their whole 28 days
ns.Category = function(id) return "reagent", "Herbs" end
ns.ItemStack = function() return 20 end

math.randomseed(7)
local function noise(k) return 1 + (math.random() - 0.5) * k end
local DAY = 24
local nowH = ns.HourNow()
-- Weekly pattern: Tuesday morning cheap, Saturday evening dear.
local function weekly(h)
    local t = os.date("*t", h * 3600)
    local f = 1
    if t.wday == 3 and t.hour >= 8 and t.hour < 12 then f = 0.9 end
    if t.wday == 7 and t.hour >= 20 then f = 1.1 end
    return f
end
-- base(h) gives the market level; dips(h) an extra factor. Samples every 3 h for 28 days, then "now" at price nowPrice.
local function Make(id, base, extra, nowFactor)
    for h = nowH - 28 * DAY, nowH - 3, 3 do
        ns.Record(id, base(h) * weekly(h) * (extra and extra(h) or 1) * noise(0.04), 200, 0, h)
    end
    ns.Record(id, base(nowH) * weekly(nowH) * nowFactor, 150, 0, nowH)
    ns.dataVersion = ns.dataVersion + 1
end
-- dips of -15% lasting 6 hours every 3.5 days, then back to normal
local function dipsRecover(h) return (h % 84) < 6 and 0.85 or 1 end

Make(1, function() return 10000 end, dipsRecover, 0.86)                                         -- A: flat, recovering dips, dip now
Make(2, function(h) return 10000 * math.exp(math.log(0.92) * (h - nowH) / 168) end, nil, 1.0)  -- B: falling 8%/wk, price on trend
Make(3, function(h) return 10000 * math.exp(math.log(0.92) * (h - nowH) / 168) end, nil, 0.88) -- C: falling and a dip now
Make(4, function(h) return 10000 * math.exp(math.log(1.06) * (h - nowH) / 168) end, nil, 0.88) -- D: rising 6%/wk, dip now
-- E: staircase: drops 12% every 5 days and stays there
Make(5, function(h) return 10000 * 0.88 ^ math.floor((h - (nowH - 28 * DAY)) / 120) end, nil, 0.87)

local fails, n = 0, 0
local function check(cond, what) n = n + 1; if not cond then fails = fails + 1; io.write("FAIL: ", what, "\n") end end
local function show(id, label)
    local a = ns.Advice(id)
    local t = a.trend
    io.write(("%s: action=%s signal=%s dev=%s devTyp=%s trend=%s %s dips n=%d up=%d\n   reason: %s\n   evidence: %s\n"):format(
        label, tostring(a.action), tostring(a.signal), a.dev and ("%+.0f%%"):format(a.dev * 100) or "-",
        a.devTypical and ("%+.0f%%"):format(a.devTypical * 100) or "-", t and t.state or "-", t and ("%+.1f%%/wk"):format(t.perWeek * 100) or "",
        a.r.dips.n, a.r.dips.up, tostring(a.reason), tostring(a.evidence)))
    return a
end
local A = show(1, "A flat+recovering dips")
check(A.action == "buy" and A.signal == "rebound", "A: buy, rebound")
check(A.trend and A.trend.state == "flat", "A: flat trend")
local B = show(2, "B falling, on trend")
check(B.action ~= "buy", "B: no buy when the price just follows a falling trend")
check(B.devTypical and B.devTypical < -0.05, "B: but it IS below the 2-week typical (the old rule would have said buy)")
local C = show(3, "C falling + dip")
check(C.action == "wait" and C.signal == "falling", "C: wait (falling)")
local D = show(4, "D rising + dip")
check(D.action == "buy" and D.signal == "rebound", "D: buy, rebound (rising trend)")
local E = show(5, "E staircase down")
check(E.action ~= "buy", "E: not a buy")
local plan, hold = ns.BuySellPlan(A)
check(plan and ns.CellLabel(plan.cell) == "Sat 20-24", "A: come back to sell Saturday 20-24 (got " .. tostring(plan and ns.CellLabel(plan.cell)) .. ")")
check(plan and plan.hours >= hold and hold >= 12, "A: the sell plan waits for the dip to recover")
check(plan and ns.AfterCut(plan.price) > A.price, "A: selling then beats today's price after the AH cut")
local now = ns.NowActions()
check(#now.wait >= 1, "Now view lists the wait")
print = io.write
io.write(("%d checks, %d failed\n"):format(n, fails))
os.exit(fails == 0 and 0 or 1)

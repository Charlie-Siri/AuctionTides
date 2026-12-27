-- Analysis: when is each item cheap or expensive?
--
-- AH prices drift (new content, inflation, a farmer quitting), so raw averages per weekday would mostly show the
-- trend. Like a seasonal index on a stock chart, every sample is compared with the item's own baseline around it:
--     baseline = geometric mean of the item's prices within 3.5 days either side (a full week, so the weekly
--                pattern itself averages out of the baseline)
--     index    = ln(price / baseline)          (-0.10 is about 10% below its usual price at that point in time)
-- The indexes are grouped by day of week x 4-hour block of your local time (7 x 6 cells) and the median taken.
--
-- Sparse data: you only scan when you're at the AH, so many cells have few samples. Each item's cell is blended
-- with the pattern of its group (all Herbs, all your Alchemy crafts...) in proportion to how many samples the item
-- has there (empirical Bayes shrinkage): a new item follows its group, an item with lots of data follows itself.
--
-- Trend: a price below its 2-week median is no bargain if the item keeps falling. So each item also gets a trend
-- line (Theil-Sen: the median slope between every pair of days, which ignores outliers) through its daily prices
-- with the weekly pattern taken out. "Below usual" then means below where the trend line plus this time of the
-- week's usual offset says the price should be now. And its history is searched for earlier dips and spikes of the
-- same size: did the price go up again (or fall back) in the next 4 days? That record decides whether a buy is a
-- dip that recovers ("rebound"), a falling market ("wait"), or not proven yet.
local _, ns = ...
local log = ns.Logger("Analysis")
local L = ns.L

local BLOCK_HOURS = 4
local BLOCKS = 24 / BLOCK_HOURS
local CELLS = 7 * BLOCKS
local WINDOW = 84            -- hours either side of a sample for its baseline
local MIN_WINDOW = 4         -- samples needed in the window
local MIN_SPAN = 60          -- and the window must cover this many hours
local CLAMP = 1.0            -- ignore anything beyond e^±1 (x2.7) of baseline as a typo/outlier
local TYPICAL_HOURS = 14 * 24
local SHRINK = 3             -- group weight, in samples
local GROUP_MIN = 6          -- group cells need this many samples to be used
local FRESH_HOURS = 2        -- the newest price counts as "now" for this long
ns.FRESH_HOURS = FRESH_HOURS
local AH_CUT = 0.05
local TREND_HOURS = 14 * 24  -- the trend line fits this much history
local TREND_MIN_DAYS = 4     -- days with prices needed for a trend
local TREND_MIN_SPAN = 5     -- and they must span this many days
local TREND_FLAT = 0.03      -- under 3% a week either way counts as flat
local TREND_AGREE = 0.65     -- share of day pairs that must agree with the slope's direction
local TREND_REACH = 48       -- hours the trend line may be extended past its last day
local REF_HOURS = 7 * 24     -- a past dip/spike is measured against the week before it
local AFTER_MIN, AFTER_MAX = 12, 96   -- and judged by the prices 12 h to 4 days later
local REBOUND_UP = 1.05      -- "went up again": later prices at least 5% above the dip price (covers the AH cut)
local REBOUND_DOWN = 0.97    -- "kept falling": later prices 3%+ below it
ns.TREND_HOURS, ns.AFTER_MAX = TREND_HOURS, AFTER_MAX

ns.BLOCKS, ns.BLOCK_HOURS, ns.CELLS = BLOCKS, BLOCK_HOURS, CELLS
ns.DAYS = { L["Mon"], L["Tue"], L["Wed"], L["Thu"], L["Fri"], L["Sat"], L["Sun"] }
-- The client's date() names days and months in English.
function ns.DayText(t, fmt) return ("%s %s"):format(ns.DAYS[(date("*t", t).wday + 5) % 7 + 1], date(fmt, t)) end
ns.DAY_NAMES = { L["Monday"], L["Tuesday"], L["Wednesday"], L["Thursday"], L["Friday"], L["Saturday"], L["Sunday"] }

---------------------------------------------------------------------------
-- Time cells
---------------------------------------------------------------------------
local cellOfHour = {}
-- Cell 1..42 of an hour slot (local time): (day - 1) * BLOCKS + block, Monday first.
function ns.CellOf(hour)
    local c = cellOfHour[hour]
    if c then return c end
    local t = date("*t", hour * 3600)
    local day = (t.wday + 5) % 7 + 1
    c = (day - 1) * BLOCKS + math.floor(t.hour / BLOCK_HOURS) + 1
    cellOfHour[hour] = c
    return c
end

function ns.CellDayBlock(c) return math.floor((c - 1) / BLOCKS) + 1, (c - 1) % BLOCKS + 1 end

function ns.BlockLabel(b)
    return ("%02d-%02d"):format((b - 1) * BLOCK_HOURS, b * BLOCK_HOURS)
end

function ns.CellLabel(c, long)
    local d, b = ns.CellDayBlock(c)
    return ("%s %s"):format(long and ns.DAY_NAMES[d] or ns.DAYS[d], ns.BlockLabel(b))
end

-- Hours from now until cell c next starts (0 if we're in it).
function ns.HoursUntil(c)
    local now = ns.HourNow()
    for i = 0, 7 * 24 do
        if ns.CellOf(now + i) == c then return i end
    end
    return nil
end

-- "now", "next in 13h", "next in 5d"
function ns.NextText(c)
    local h = ns.HoursUntil(c)
    if h == nil then return "" end
    if h == 0 then return "|cffffffff" .. L["now"] .. "|r" end
    if h < 24 then return (L["next in %dh"]):format(h) end
    return (L["next in %dd"]):format(math.floor(h / 24 + 0.5))
end

function ns.WhenText(c)
    local h = ns.HoursUntil(c)
    if h == nil then return ns.CellLabel(c) end
    if h == 0 then return L["now"] end
    if h < 24 then return (L["in %dh (%s)"]):format(h, ns.CellLabel(c)) end
    return (L["%s (in %dd)"]):format(ns.CellLabel(c), math.floor(h / 24 + 0.5))
end

---------------------------------------------------------------------------
-- Stats helpers
---------------------------------------------------------------------------
local function Median(list)
    local n = #list
    if n == 0 then return nil end
    local copy = {}
    for i = 1, n do copy[i] = list[i] end
    table.sort(copy)
    if n % 2 == 1 then return copy[(n + 1) / 2] end
    return (copy[n / 2] + copy[n / 2 + 1]) / 2
end
ns.Median = Median

local function Summarize(lists, size)
    local out = {}
    for i = 1, size do
        local l = lists[i]
        if l and #l > 0 then out[i] = { m = Median(l), n = #l } end
    end
    return out
end

---------------------------------------------------------------------------
-- Per-item analysis
---------------------------------------------------------------------------
local cache = {}   -- [itemID] = result (with .version)

-- Seasonal indexes of one series: fills cellLists[c] with ln(value / baseline). valueOf(i) returns a positive
-- number or nil to skip the sample.
local function Seasonal(s, valueOf, cellLists)
    local H, L = {}, {}
    for i = 1, #s.h do
        local v = valueOf(i)
        if v then H[#H + 1] = s.h[i]; L[#L + 1] = math.log(v) end
    end
    local n, used = #H, 0
    local lo, hi, sum = 1, 0, 0
    for i = 1, n do
        while hi < n and H[hi + 1] <= H[i] + WINDOW do hi = hi + 1; sum = sum + L[hi] end
        while H[lo] < H[i] - WINDOW do sum = sum - L[lo]; lo = lo + 1 end
        local count = hi - lo + 1
        if count >= MIN_WINDOW and H[hi] - H[lo] >= MIN_SPAN then
            local idx = L[i] - sum / count
            if idx > CLAMP then idx = CLAMP elseif idx < -CLAMP then idx = -CLAMP end
            local c = ns.CellOf(H[i])
            local list = cellLists[c]
            if not list then list = {}; cellLists[c] = list end
            list[#list + 1] = idx
            used = used + 1
        end
    end
    return used
end

-- The item's own seasonal offset for an hour (0 where it has too few samples to say).
local function OwnIndex(r, h)
    local c = r.cell[ns.CellOf(h)]
    return (c and c.n >= 3) and c.m or 0
end

-- Trend line over the last 2 weeks: daily medians of ln(price) minus the seasonal offset, Theil-Sen slope.
local function Trend(s, r, now)
    local byDay = {}
    for i = 1, #s.h do
        if s.p[i] > 0 and now - s.h[i] <= TREND_HOURS then
            local d = math.floor(s.h[i] / 24)
            byDay[d] = byDay[d] or {}
            table.insert(byDay[d], math.log(s.p[i]) - OwnIndex(r, s.h[i]))
        end
    end
    local xs = {}
    for d in pairs(byDay) do xs[#xs + 1] = d end
    table.sort(xs)
    if #xs < TREND_MIN_DAYS or xs[#xs] - xs[1] < TREND_MIN_SPAN then return nil end
    local ys = {}
    for k, d in ipairs(xs) do ys[k] = Median(byDay[d]) end
    local slopes = {}
    for a = 1, #xs - 1 do
        for b = a + 1, #xs do slopes[#slopes + 1] = (ys[b] - ys[a]) / (xs[b] - xs[a]) end
    end
    local slope = Median(slopes)
    local agree = 0
    for _, v in ipairs(slopes) do if (v > 0) == (slope > 0) and v ~= 0 then agree = agree + 1 end end
    local res = {}
    for k = 1, #xs do res[k] = ys[k] - slope * (xs[k] + 0.5) end
    local t = { slope = slope, perWeek = math.exp(slope * 7) - 1, days = #xs, agree = agree / #slopes,
        intercept = Median(res), firstHour = xs[1] * 24, lastHour = (xs[#xs] + 1) * 24 }
    if t.agree >= TREND_AGREE and t.perWeek <= -TREND_FLAT then t.state = "falling"
    elseif t.agree >= TREND_AGREE and t.perWeek >= TREND_FLAT then t.state = "rising"
    else t.state = "flat" end
    return t
end

-- The trend line's price (no weekly offset) at an hour; not extended more than 2 days past its data.
function ns.TrendPrice(t, hour)
    return math.exp(t.intercept + t.slope * math.min(hour, t.lastHour + TREND_REACH) / 24)
end

-- Earlier dips and spikes as big as the buy/sell thresholds, and what the price did in the 4 days after each.
local function Episodes(s, r)
    local set = ns.db.settings
    local dipAt, spikeAt = math.log(1 - set.buyThreshold), math.log(1 + set.sellThreshold)
    local H, V, P = {}, {}, {}
    for i = 1, #s.h do
        if s.p[i] > 0 then
            H[#H + 1], P[#P + 1] = s.h[i], s.p[i]
            V[#V + 1] = math.log(s.p[i]) - OwnIndex(r, s.h[i])
        end
    end
    local dips = { n = 0, up = 0, down = 0, moves = {}, hours = {} }
    local spikes = { n = 0, back = 0, higher = 0, moves = {} }
    local lastDip, lastSpike = -math.huge, -math.huge
    local lo, sum = 1, 0
    for i = 1, #H do
        -- trailing week before sample i: [H[i] - REF_HOURS, H[i])
        if i > 1 then sum = sum + V[i - 1] end
        while lo < i and H[lo] < H[i] - REF_HOURS do sum = sum - V[lo]; lo = lo + 1 end
        local count = i - lo
        if count >= 4 and H[i - 1] - H[lo] >= 24 then
            local dev = V[i] - sum / count
            local isDip = dev <= dipAt and H[i] - lastDip >= 24
            local isSpike = dev >= spikeAt and H[i] - lastSpike >= 24
            if isDip or isSpike then
                local after, recovered = {}, nil
                for j = i + 1, #H do
                    if H[j] > H[i] + AFTER_MAX then break end
                    if H[j] > H[i] + AFTER_MIN then after[#after + 1] = P[j] end
                    if isDip and not recovered and P[j] >= P[i] * REBOUND_UP then recovered = H[j] - H[i] end
                end
                if #after > 0 then
                    local move = Median(after) / P[i]
                    if isDip then
                        lastDip = H[i]
                        dips.n = dips.n + 1
                        dips.moves[#dips.moves + 1] = move - 1
                        if move >= REBOUND_UP then dips.up = dips.up + 1 elseif move <= REBOUND_DOWN then dips.down = dips.down + 1 end
                        if recovered then dips.hours[#dips.hours + 1] = recovered end
                    else
                        lastSpike = H[i]
                        spikes.n = spikes.n + 1
                        spikes.moves[#spikes.moves + 1] = move - 1
                        if move <= 1 / REBOUND_UP then spikes.back = spikes.back + 1 elseif move >= 1 / REBOUND_DOWN then spikes.higher = spikes.higher + 1 end
                    end
                end
            end
        end
    end
    dips.median, spikes.median = Median(dips.moves), Median(spikes.moves)
    dips.recoverHours = Median(dips.hours)   -- how long earlier dips took to get 5% above the dip price
    return dips, spikes
end

function ns.Analyze(itemID)
    local r = cache[itemID]
    if r and r.version == ns.dataVersion then return r end
    local s = ns.Series(itemID)
    if not s or #s.h == 0 then cache[itemID] = nil return nil end
    local now = ns.HourNow()
    r = { version = ns.dataVersion, itemID = itemID, samples = #s.h, priceLists = {}, qtyLists = {} }

    r.used = Seasonal(s, function(i) return s.p[i] > 0 and s.p[i] or nil end, r.priceLists)
    Seasonal(s, function(i) return s.q[i] + 1 end, r.qtyLists)   -- +1: "not listed" is a real (low) supply value
    r.cell = Summarize(r.priceLists, CELLS)
    r.qcell = Summarize(r.qtyLists, CELLS)

    -- Typical price and supply over the last two weeks (all history if there's nothing that recent).
    local recentP, allP, recentQ, weeks = {}, {}, {}, {}
    local priced = 0
    for i = 1, #s.h do
        if s.p[i] > 0 then
            priced = priced + 1
            allP[#allP + 1] = s.p[i]
            if now - s.h[i] <= TYPICAL_HOURS then recentP[#recentP + 1] = s.p[i] end
            r.lastPriced = i
        end
        if now - s.h[i] <= TYPICAL_HOURS then recentQ[#recentQ + 1] = s.q[i] end
        weeks[math.floor(s.h[i] / 168)] = true
    end
    r.priced = priced
    r.typical = Median(#recentP >= 3 and recentP or allP)
    r.typicalQty = Median(recentQ)
    r.weeks = ns.CountKeys(weeks)
    r.first, r.lastHour = s.h[1], s.h[#s.h]
    local i = #s.h
    r.last = { h = s.h[i], p = s.p[i], q = s.q[i], d = s.d[i] }
    if r.lastPriced then
        local j = r.lastPriced
        r.lastPrice = { h = s.h[j], p = s.p[j], q = s.q[j], d = s.d[j] }
    end
    r.trend = Trend(s, r, now)
    r.dips, r.spikes = Episodes(s, r)
    cache[itemID] = r
    return r
end

---------------------------------------------------------------------------
-- Group patterns (pooled over all items of a group)
---------------------------------------------------------------------------
local patterns = { version = -1 }

local function GroupKey(itemID)
    local cat, group = ns.Category(itemID)
    return cat .. ":" .. (group or "?"), cat
end

local function BuildPatterns()
    if patterns.version == ns.dataVersion then return patterns end
    local started = debugprofilestop and debugprofilestop() or 0
    local pools, catPools, items = {}, {}, 0
    for itemID in pairs(ns.Realm().series) do
        local r = ns.Analyze(itemID)
        if r and r.used > 0 then
            items = items + 1
            local key, cat = GroupKey(itemID)
            pools[key] = pools[key] or {}
            catPools[cat] = catPools[cat] or {}
            for c, list in pairs(r.priceLists) do
                for _, target in ipairs({ pools[key], catPools[cat] }) do
                    local t = target[c]
                    if not t then t = {}; target[c] = t end
                    for k = 1, #list do t[#t + 1] = list[k] end
                end
            end
        end
    end
    patterns = { version = ns.dataVersion, group = {}, cat = {} }
    for key, lists in pairs(pools) do patterns.group[key] = Summarize(lists, CELLS) end
    for cat, lists in pairs(catPools) do patterns.cat[cat] = Summarize(lists, CELLS) end
    log.debug("Patterns rebuilt: %d items with seasonal data, %d groups, in %.0f ms", items, ns.CountKeys(pools),
        (debugprofilestop and debugprofilestop() or 0) - started)
    return patterns
end

-- The pattern of an item's group (falls back to its whole category cell by cell).
function ns.GroupPattern(itemID)
    local p = BuildPatterns()
    local key, cat = GroupKey(itemID)
    return p.group[key], p.cat[cat], key
end

function ns.CategoryPattern(cat) return BuildPatterns().cat[cat] end
function ns.GroupPatternByKey(key) return BuildPatterns().group[key] end
function ns.GroupKeys()
    local keys = {}
    for key in pairs(BuildPatterns().group) do keys[#keys + 1] = key end
    table.sort(keys)
    return keys
end

-- Blend of the item's own cell and its group's: returns index, item samples, and where it came from.
local function Blend(own, group, catCell)
    local g = (group and group.n >= GROUP_MIN and group) or (catCell and catCell.n >= GROUP_MIN and catCell) or nil
    if own and g then return (own.n * own.m + SHRINK * g.m) / (own.n + SHRINK), own.n, "blend" end
    if own then return own.m, own.n, "item" end
    if g then return g.m, 0, "group" end
    return nil, 0, nil
end

---------------------------------------------------------------------------
-- Advice: what the data says about buying/selling an item, and when
---------------------------------------------------------------------------
local adviceCache = {}
ns.ACTION_NAMES = { buy = L["BUY"], sell = L["SELL"], wait = L["WAIT"] }

function ns.Advice(itemID)
    local nowHour = ns.HourNow()
    local a = adviceCache[itemID]
    if a and a.version == ns.dataVersion and a.hour == nowHour and a.settings == ns.settingsVersion then return a end
    local r = ns.Analyze(itemID)
    if not r then return nil end
    local group, cat = ns.GroupPattern(itemID)
    a = { version = ns.dataVersion, hour = nowHour, settings = ns.settingsVersion, itemID = itemID, r = r, est = {}, src = {} }

    local minE, maxE, minC, maxC, cellsKnown = nil, nil, nil, nil, 0
    for c = 1, CELLS do
        local e, n, src = Blend(r.cell[c], group and group[c], cat and cat[c])
        a.est[c], a.src[c] = e, src
        if e then
            cellsKnown = cellsKnown + 1
            if not minE or e < minE then minE, minC = e, c end
            if not maxE or e > maxE then maxE, maxC = e, c end
        end
    end
    a.cellsKnown = cellsKnown
    if minC then
        a.buyCell, a.buyPct = minC, math.exp(minE) - 1
        a.sellCell, a.sellPct = maxC, math.exp(maxE) - 1
        a.swing = math.exp(maxE) - math.exp(minE)
    end

    -- Day-of-week and time-of-day on their own (more samples each than a single cell).
    local function Marginal(count, pick)
        local out = {}
        for k = 1, count do
            local vals = {}
            for c = 1, CELLS do if pick(c) == k and a.est[c] then vals[#vals + 1] = a.est[c] end end
            local m = Median(vals)
            out[k] = m and (math.exp(m) - 1) or nil
        end
        return out
    end
    a.dayPct = Marginal(7, function(c) return (ns.CellDayBlock(c)) end)
    a.blockPct = Marginal(BLOCKS, function(c) return select(2, ns.CellDayBlock(c)) end)

    a.nowCell = ns.CellOf(nowHour)
    a.nowPct = a.est[a.nowCell] and (math.exp(a.est[a.nowCell]) - 1) or nil

    -- How sure: own seasonal samples and weeks covered.
    if r.used >= 40 and r.weeks >= 3 then a.confidence = "high"
    elseif r.used >= 12 and r.weeks >= 2 then a.confidence = "medium"
    else a.confidence = "low" end

    -- Where the price should be now: the trend line plus this time of the week's usual offset (without a trend,
    -- the 2-week typical plus that offset). A price that just follows a falling market is not "below usual".
    local t = r.trend
    if t then a.expected = ns.TrendPrice(t, nowHour) * math.exp(a.est[a.nowCell] or 0)
    elseif r.typical then a.expected = r.typical * (1 + (a.nowPct or 0)) end
    a.trend = t

    -- The newest price, if it's recent enough to count as "now".
    local lp = r.lastPrice
    if lp and a.expected and nowHour - lp.h <= FRESH_HOURS then
        a.price = lp.p
        a.dev = lp.p / a.expected - 1
        a.devTypical = r.typical and lp.p / r.typical - 1
    end
    a.unlisted = r.last and r.last.p == 0 and nowHour - r.last.h <= FRESH_HOURS

    local s = ns.db.settings
    local stack = math.min(ns.ItemStack(itemID), ns.DEPTH)
    a.lot = stack
    if a.dev and a.dev <= -s.buyThreshold then
        a.action, a.reason = "buy", (t and L["%d%% below where its trend says it should be now"] or L["%d%% below its usual price for this time"]):format(math.floor(-a.dev * 100 + 0.5))
    elseif a.dev and a.dev >= s.sellThreshold then
        a.action, a.reason = "sell", (t and L["%d%% above where its trend says it should be now"] or L["%d%% above its usual price for this time"]):format(math.floor(a.dev * 100 + 0.5))
    elseif a.unlisted and r.typical then
        a.action, a.reason = "sell", L["nobody is selling it right now"]
    elseif not a.dev and a.buyCell and a.nowPct and a.buyPct <= -0.04 and a.nowPct <= a.buyPct + 0.01 then
        a.action, a.reason, a.seasonal = "buy", L["this is usually its cheapest time (no fresh price: scan to confirm)"], true
    elseif not a.dev and a.sellCell and a.nowPct and a.sellPct >= 0.04 and a.nowPct >= a.sellPct - 0.01 then
        a.action, a.reason, a.seasonal = "sell", L["this is usually its most expensive time (no fresh price: scan to confirm)"], true
    end
    if a.action == "buy" then ns.BuyVerdict(a)
    elseif a.action == "sell" then ns.SellVerdict(a) end
    if a.action and r.typical then
        local price = a.price or a.expected or r.typical
        a.impact = math.abs(price - (a.expected or r.typical)) * stack
        if a.unlisted then a.impact = r.typical * stack * 0.2 end
    end
    adviceCache[itemID] = a
    return a
end

---------------------------------------------------------------------------
-- When to come back and sell
---------------------------------------------------------------------------
local PLAN_DAYS = 7
local MIN_HOLD = 12          -- a dip needs time to recover: no sale planned in the first 12 hours after a buy

-- The best upcoming 4-hour slot to sell in, within a week: expected price = trend line at that hour (or the
-- 2-week typical) x that slot's usual offset. A later slot must beat an earlier one by 1% to win, so the plan
-- doesn't wait days for a crumb. fromHours: earliest start (0 = this slot counts).
-- Returns { hour, cell, price, hours } or nil when the item has no day/time pattern yet.
function ns.SellPlan(a, fromHours)
    local now = ns.HourNow()
    local best, prev
    for h = now + (fromHours or 0), now + PLAN_DAYS * 24 do
        local c = ns.CellOf(h)
        if c ~= prev then
            prev = c
            local base = a.trend and ns.TrendPrice(a.trend, h) or a.r.typical
            local e = a.est[c]
            if base and e then
                local price = base * math.exp(e)
                if not best or price > best.price * 1.01 then
                    -- start of that slot (the first hour of its 4-hour block)
                    local start = h - (tonumber(date("%H", h * 3600)) % BLOCK_HOURS)
                    best = { hour = math.max(start, now), cell = c, price = price, hours = math.max(start, now) - now }
                end
            end
        end
    end
    return best
end

-- For a buy: when to come back. Waits for the dip to recover (earlier dips' median time, at least 12 h).
function ns.BuySellPlan(a)
    local hold = math.max(MIN_HOLD, a.r.dips.recoverHours or 0)
    return ns.SellPlan(a, hold), hold
end

-- "now", "in 5h", "in 3d" (rounded) for an hour offset.
function ns.InText(hours)
    if hours <= 0 then return L["now"] end
    if hours < 24 then return (L["in %dh"]):format(hours) end
    return (L["in %dd"]):format(math.floor(hours / 24 + 0.5))
end

function ns.HoursText(hours)
    if hours < 24 then return ("%dh"):format(hours) end
    return ("%dd"):format(math.floor(hours / 24 + 0.5))
end

-- Net per unit after the AH cut, selling at price.
function ns.AfterCut(price) return price * (1 - AH_CUT) end

---------------------------------------------------------------------------
-- Verdicts: will it go up again after you buy? (and for sales: will it fall back?)
---------------------------------------------------------------------------
local function P(v) return ("%+.0f%%"):format(v * 100) end

-- One line about the trend, for the detail panel and chat.
function ns.TrendText(t)
    if not t then return nil end
    local word = t.state == "falling" and L["|cffff6060falling|r"] or t.state == "rising" and L["|cff40ff40rising|r"] or L["flat"]
    return (L["Trend %s, %s a week over %d days with prices (%d%% of day pairs agree)"]):format(word, P(t.perWeek), t.days,
        math.floor(t.agree * 100 + 0.5))
end

-- a.signal for a buy: "rebound" (dip in a steady or rising market that has recovered before), "unproven" (no record
-- yet) or, turning the action into "wait", a falling market or dips that kept falling.
function ns.BuyVerdict(a)
    local t, d = a.r.trend, a.r.dips
    local rate = d.n > 0 and d.up / d.n or nil
    local record = d.n > 0 and (L["after earlier dips like this it went up again %d of %d times (median %s within 4 days)"]):format(
        d.up, d.n, P(d.median or 0)) or nil
    if t and t.state == "falling" then
        a.action, a.signal = "wait", "falling"
        a.evidence = (L["the price is falling %s a week, so it will likely be cheaper later: wait until it levels off"]):format(P(-t.perWeek):gsub("^%+", ""))
        a.short = (L["falling %d%%/wk"]):format(math.floor(-t.perWeek * 100 + 0.5))
    elseif d.n >= 3 and rate < 0.4 then
        a.action, a.signal = "wait", "dropping"
        a.evidence = record .. L[": dips like this usually kept going"]
        a.short = (L["up %d of %d"]):format(d.up, d.n)
    elseif (d.n >= 3 and rate >= 0.6) or (t and t.state == "rising" and (d.n < 3 or rate >= 0.4)) then
        a.signal = "rebound"
        local parts = {}
        if d.n >= 3 then parts[#parts + 1] = record end
        if t and t.state == "rising" then parts[#parts + 1] = (L["the trend is rising %s a week"]):format(P(t.perWeek)) end
        a.evidence = table.concat(parts, L[", and "])
        a.short = d.n >= 3 and (L["rebounds %d/%d"]):format(d.up, d.n) or L["rising trend"]
    else
        a.signal = "unproven"
        a.evidence = (record and (record .. L[": a mixed record"]) or L["no earlier dips like this to learn from yet"])
            .. (t and L["; the trend is flat"] or L["; not enough days for a trend yet"])
        a.short = L["unproven"]
    end
end

-- a.signal for a sale: "rising" (it may still go up: holding could pay more), "fallsback" (spikes like this
-- faded before: sell now), or nothing to add.
function ns.SellVerdict(a)
    local t, sp = a.r.trend, a.r.spikes
    if t and t.state == "rising" then
        a.signal = "rising"
        a.evidence = (L["the price is still rising %s a week: holding a few days may pay more"]):format(P(t.perWeek))
        a.short = (L["rising %d%%/wk"]):format(math.floor(t.perWeek * 100 + 0.5))
    elseif sp.n >= 3 and sp.back / sp.n >= 0.6 then
        a.signal = "fallsback"
        a.evidence = (L["after %d earlier spikes like this it fell back %d times (median %s within 4 days): sell while it lasts"]):format(
            sp.n, sp.back, P(sp.median or 0))
        a.short = (L["fades %d/%d"]):format(sp.back, sp.n)
    elseif t and t.state == "falling" then
        a.signal = "falling"
        a.evidence = (L["the market is falling %s a week: selling sooner beats later"]):format(P(-t.perWeek):gsub("^%+", ""))
        a.short = L["falling: sell"]
    end
end

ns.settingsVersion = 0
ns.Listen("SETTINGS", function() ns.settingsVersion = ns.settingsVersion + 1 end)
-- DATA also covers recipe/watch changes, which move items between groups: recompute everything.
ns.Listen("DATA", function() ns.dataVersion = ns.dataVersion + 1 end)

---------------------------------------------------------------------------
-- Crafting: reagent cost vs. sale, now and with the best timing
---------------------------------------------------------------------------
-- A reagent's unit price now (fresh sample, else typical), at its best buy time, and where the price came from.
local function ReagentPrice(itemID)
    local a = ns.Advice(itemID)
    if a and a.r.typical then
        local now = a.price or a.r.typical
        local best = a.buyPct and a.r.typical * (1 + a.buyPct) or a.r.typical
        return now, math.min(best, now), a.price and L["AH now"] or L["AH typical"]
    end
    -- No AH history: what a vendor asks for it.
    local vendor = ns.VendorBuyPrice(itemID)
    if vendor then return vendor, vendor, L["vendor"] end
    return nil
end
ns.ReagentPrice = ReagentPrice

-- Best (cheapest now) of this character's recipes for an item, with costs and margins.
function ns.CraftMargin(itemID)
    local recipes = ns.RecipesFor(itemID)
    if not recipes then return nil end
    local out = ns.Advice(itemID)
    local best
    for _, entry in ipairs(recipes) do
        local recipe = entry.recipe
        local cost, costBest, complete, parts = 0, 0, true, {}
        for _, slot in ipairs(recipe.reagents) do
            local pick, pickNow, pickBest, pickSrc
            for _, id in ipairs(slot.ids) do
                local now, bestP, src = ReagentPrice(id)
                if now and (not pickNow or now < pickNow) then pick, pickNow, pickBest, pickSrc = id, now, bestP, src end
            end
            if pickNow then
                cost = cost + pickNow * slot.qty
                costBest = costBest + pickBest * slot.qty
                parts[#parts + 1] = { itemID = pick, qty = slot.qty, now = pickNow, best = pickBest, src = pickSrc }
            else
                complete = false
                parts[#parts + 1] = { itemID = slot.ids[1], qty = slot.qty }
            end
        end
        local yield = (recipe.qmin + recipe.qmax) / 2
        local m = { recipeID = entry.id, recipe = recipe, prof = entry.prof, parts = parts, complete = complete,
            cost = complete and cost or nil, costBest = complete and costBest or nil, yield = yield }
        if out and out.r.typical then
            local saleNow = (out.price or out.r.typical) * yield * (1 - AH_CUT)
            local saleBest = out.r.typical * (1 + math.max(out.sellPct or 0, out.dev or -1)) * yield * (1 - AH_CUT)
            m.saleNow, m.saleBest = saleNow, math.max(saleBest, saleNow)
            if complete then
                m.marginNow = saleNow - cost
                m.marginBest = m.saleBest - costBest
            end
        end
        if not best or (m.marginNow or -math.huge) > (best.marginNow or -math.huge) then best = m end
    end
    return best
end

---------------------------------------------------------------------------
-- The "Now" view: actions for this hour
---------------------------------------------------------------------------
function ns.NowActions()
    local buy, sell, craft, soon, wait = {}, {}, {}, {}, {}
    local seen = {}
    for _, cat in ipairs({ "reagent", "craft" }) do
        for _, id in ipairs(ns.ListItems(cat)) do
            if not seen[id] then
                seen[id] = true
                local a = ns.Advice(id)
                if a then
                    local entry = { itemID = id, cat = cat, a = a }
                    if a.action == "buy" then buy[#buy + 1] = entry
                    elseif a.action == "sell" then sell[#sell + 1] = entry
                    elseif a.action == "wait" then wait[#wait + 1] = entry end
                    -- Coming up in the next 24 h: an item's best buy/sell time, if timing matters for it.
                    if a.buyCell and a.buyPct <= -0.05 and a.r.typical then
                        local h = ns.HoursUntil(a.buyCell)
                        if h and h > 0 and h <= 24 then
                            soon[#soon + 1] = { itemID = id, cat = cat, a = a, kind = "buy", hours = h, cell = a.buyCell,
                                pct = a.buyPct, impact = a.r.typical * -a.buyPct * a.lot }
                        end
                    end
                    if a.sellCell and a.sellPct >= 0.05 and a.r.typical then
                        local h = ns.HoursUntil(a.sellCell)
                        if h and h > 0 and h <= 24 then
                            soon[#soon + 1] = { itemID = id, cat = cat, a = a, kind = "sell", hours = h, cell = a.sellCell,
                                pct = a.sellPct, impact = a.r.typical * a.sellPct * a.lot }
                        end
                    end
                end
                if cat == "craft" then
                    local m = ns.CraftMargin(id)
                    if m and m.marginNow and m.marginNow > 0 then
                        craft[#craft + 1] = { itemID = id, cat = cat, a = a, m = m, impact = m.marginNow }
                    end
                end
            end
        end
    end
    local function byImpact(x, y) return ((x.impact or (x.a and x.a.impact)) or 0) > ((y.impact or (y.a and y.a.impact)) or 0) end
    -- Proven rebounds first, then by how much money is at stake.
    table.sort(buy, function(x, y)
        local px, py = x.a.signal == "rebound" and 1 or 0, y.a.signal == "rebound" and 1 or 0
        if px ~= py then return px > py end
        return byImpact(x, y)
    end)
    table.sort(sell, byImpact)
    table.sort(wait, byImpact)
    table.sort(craft, byImpact)
    table.sort(soon, function(x, y)
        if x.hours ~= y.hours then return x.hours < y.hours end
        return (x.impact or 0) > (y.impact or 0)
    end)
    return { buy = buy, sell = sell, craft = craft, soon = soon, wait = wait }
end

---------------------------------------------------------------------------
-- Chat output
---------------------------------------------------------------------------
function ns.PrintItem(itemID)
    local a = ns.Advice(itemID)
    if not a then return ns.Print(L["No price history for %s yet."], ns.ItemLink(itemID)) end
    local r = a.r
    ns.Print(L["%s: %d samples over %d week(s), typical %s, confidence %s."], ns.ItemLink(itemID), r.samples, r.weeks,
        ns.Money(r.typical), L[a.confidence])
    if a.buyCell then
        print((L["  Cheapest: %s (%s)   Most expensive: %s (%s)"]):format(ns.WhenText(a.buyCell), ns.Pct(a.buyPct, true),
            ns.WhenText(a.sellCell), ns.Pct(a.sellPct, false)))
    else
        print(L["  Not enough data yet for day/time patterns: scan at different times of the day and week."])
    end
    if a.price then print((L["  Now: %s (%s vs expected now, %s vs 2-week typical)"]):format(ns.Money(a.price),
        ns.Pct(a.dev, true), ns.Pct(a.devTypical or a.dev, true))) end
    if a.trend then print("  " .. ns.TrendText(a.trend) .. ".") end
    if a.action then print(("  -> %s: %s%s."):format(ns.ACTION_NAMES[a.action], a.reason, a.evidence and ("; " .. a.evidence) or "")) end
    local m = ns.CraftMargin(itemID)
    if m and m.marginNow then
        print((L["  Craft: cost %s, sells %s, margin now %s, with best timing %s"]):format(ns.Money(m.cost),
            ns.Money(m.saleNow), ns.Money(m.marginNow), ns.Money(m.marginBest)))
    end
end

function ns.PrintBest()
    local now = ns.NowActions()
    local function list(title, entries, limit, fmt)
        if #entries == 0 then return end
        ns.Print(title)
        for i = 1, math.min(limit, #entries) do print("  " .. fmt(entries[i])) end
    end
    ns.PrintSell(true)
    list(L["|cff40ff40Buy now:|r"], now.buy, 6, function(e)
        return ("%s %s - %s; %s"):format(ns.ItemLink(e.itemID), e.a.price and ns.Money(e.a.price) or "", e.a.reason, e.a.evidence or "")
    end)
    list(L["|cffffd040Selling high:|r"], now.sell, 6, function(e)
        return ("%s %s - %s%s"):format(ns.ItemLink(e.itemID), e.a.price and ns.Money(e.a.price) or "", e.a.reason,
            e.a.evidence and ("; " .. e.a.evidence) or "")
    end)
    list(L["|cffff6060Cheap but wait:|r"], now.wait, 4, function(e)
        return ("%s %s - %s"):format(ns.ItemLink(e.itemID), e.a.price and ns.Money(e.a.price) or "", e.a.evidence or "")
    end)
    list(L["|cff80c0ffCraft and sell now:|r"], now.craft, 5, function(e)
        return (L["%s margin %s each craft"]):format(ns.ItemLink(e.itemID), ns.Money(e.m.marginNow))
    end)
    list(L["Coming up (24 h):"], now.soon, 5, function(e)
        return ("%s %s %s (%s)"):format(e.kind == "buy" and L["Buy"] or L["Sell"], ns.ItemLink(e.itemID), ns.WhenText(e.cell),
            ns.Pct(e.pct, e.kind == "buy"))
    end)
    if #now.buy + #now.sell + #now.craft + #now.soon + #now.wait + #ns.SellList().now == 0 then
        ns.Print(ns.LastScan() and L["Nothing stands out right now. Patterns need a couple of weeks of scans at different times."]
            or L["Nothing stands out right now. Open the Auction House to record your first scan."])
    end
end

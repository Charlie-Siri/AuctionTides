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
local _, ns = ...
local log = ns.Logger("Analysis")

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
local AH_CUT = 0.05

ns.BLOCKS, ns.BLOCK_HOURS, ns.CELLS = BLOCKS, BLOCK_HOURS, CELLS
ns.DAYS = { "Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun" }
ns.DAY_NAMES = { "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday" }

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
    if h == 0 then return "|cffffffffnow|r" end
    if h < 24 then return ("next in %dh"):format(h) end
    return ("next in %dd"):format(math.floor(h / 24 + 0.5))
end

function ns.WhenText(c)
    local h = ns.HoursUntil(c)
    if h == nil then return ns.CellLabel(c) end
    if h == 0 then return "now" end
    if h < 24 then return ("in %dh (%s)"):format(h, ns.CellLabel(c)) end
    return ("%s (in %dd)"):format(ns.CellLabel(c), math.floor(h / 24 + 0.5))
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

    -- The newest price, if it's recent enough to count as "now".
    local lp = r.lastPrice
    if lp and r.typical and nowHour - lp.h <= FRESH_HOURS then
        a.price = lp.p
        a.dev = lp.p / r.typical - 1
    end
    a.unlisted = r.last and r.last.p == 0 and nowHour - r.last.h <= FRESH_HOURS

    local s = ns.db.settings
    local stack = math.min(ns.ItemStack(itemID), ns.DEPTH)
    a.lot = stack
    if a.dev and a.dev <= -s.buyThreshold then
        a.action, a.reason = "buy", ("%d%% below its 2-week typical"):format(math.floor(-a.dev * 100 + 0.5))
    elseif a.dev and a.dev >= s.sellThreshold then
        a.action, a.reason = "sell", ("%d%% above its 2-week typical"):format(math.floor(a.dev * 100 + 0.5))
    elseif a.unlisted and r.typical then
        a.action, a.reason = "sell", "nobody is selling it right now"
    elseif not a.dev and a.buyCell and a.nowPct and a.buyPct <= -0.04 and a.nowPct <= a.buyPct + 0.01 then
        a.action, a.reason, a.seasonal = "buy", "this is usually its cheapest time (no fresh price: scan to confirm)", true
    elseif not a.dev and a.sellCell and a.nowPct and a.sellPct >= 0.04 and a.nowPct >= a.sellPct - 0.01 then
        a.action, a.reason, a.seasonal = "sell", "this is usually its most expensive time (no fresh price: scan to confirm)", true
    end
    if a.action and r.typical then
        local price = a.price or (r.typical * (1 + (a.nowPct or 0)))
        a.impact = math.abs(price - r.typical) * stack
        if a.unlisted then a.impact = r.typical * stack * 0.2 end
    end
    adviceCache[itemID] = a
    return a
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
        return now, math.min(best, now), a.price and "AH now" or "AH typical"
    end
    -- No AH history: a vendor price VendorPrinter recorded, if it's installed.
    local vp = _G.VendorPrinterDB
    local vendor = vp and vp.vendorUnlimited and vp.vendorUnlimited[itemID]
    if vendor then return vendor, vendor, "vendor" end
    return nil
end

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
    local buy, sell, craft, soon = {}, {}, {}, {}
    local seen = {}
    for _, cat in ipairs({ "reagent", "craft" }) do
        for _, id in ipairs(ns.ListItems(cat)) do
            if not seen[id] then
                seen[id] = true
                local a = ns.Advice(id)
                if a then
                    local entry = { itemID = id, cat = cat, a = a }
                    if a.action == "buy" then buy[#buy + 1] = entry
                    elseif a.action == "sell" then sell[#sell + 1] = entry end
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
    table.sort(buy, byImpact)
    table.sort(sell, byImpact)
    table.sort(craft, byImpact)
    table.sort(soon, function(x, y)
        if x.hours ~= y.hours then return x.hours < y.hours end
        return (x.impact or 0) > (y.impact or 0)
    end)
    return { buy = buy, sell = sell, craft = craft, soon = soon }
end

---------------------------------------------------------------------------
-- Chat output
---------------------------------------------------------------------------
function ns.PrintItem(itemID)
    local a = ns.Advice(itemID)
    if not a then return ns.Print("No price history for %s yet.", ns.ItemLink(itemID)) end
    local r = a.r
    ns.Print("%s: %d samples over %d week(s), typical %s, confidence %s.", ns.ItemLink(itemID), r.samples, r.weeks,
        ns.Money(r.typical), a.confidence)
    if a.buyCell then
        print(("  Cheapest: %s (%s)   Most expensive: %s (%s)"):format(ns.WhenText(a.buyCell), ns.Pct(a.buyPct, true),
            ns.WhenText(a.sellCell), ns.Pct(a.sellPct, false)))
    else
        print("  Not enough data yet for day/time patterns: scan at different times of the day and week.")
    end
    if a.price then print(("  Now: %s (%s vs typical)"):format(ns.Money(a.price), ns.Pct(a.dev, true))) end
    if a.action then print(("  -> %s: %s"):format(a.action:upper(), a.reason)) end
    local m = ns.CraftMargin(itemID)
    if m and m.marginNow then
        print(("  Craft: cost %s, sells %s, margin now %s, with best timing %s"):format(ns.Money(m.cost),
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
    list("|cff40ff40Buy now:|r", now.buy, 6, function(e)
        return ("%s %s - %s"):format(ns.ItemLink(e.itemID), e.a.price and ns.Money(e.a.price) or "", e.a.reason)
    end)
    list("|cffffd040Sell now:|r", now.sell, 6, function(e)
        return ("%s %s - %s"):format(ns.ItemLink(e.itemID), e.a.price and ns.Money(e.a.price) or "", e.a.reason)
    end)
    list("|cff80c0ffCraft and sell now:|r", now.craft, 5, function(e)
        return ("%s margin %s each craft"):format(ns.ItemLink(e.itemID), ns.Money(e.m.marginNow))
    end)
    list("Coming up (24 h):", now.soon, 5, function(e)
        return ("%s %s %s (%s)"):format(e.kind == "buy" and "Buy" or "Sell", ns.ItemLink(e.itemID), ns.WhenText(e.cell),
            ns.Pct(e.pct, e.kind == "buy"))
    end)
    if #now.buy + #now.sell + #now.craft + #now.soon == 0 then
        ns.Print("Nothing stands out right now. %s", ns.LastScan() and "Patterns need a couple of weeks of scans at different times."
            or "Open the Auction House to record your first scan.")
    end
end

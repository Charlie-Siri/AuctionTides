-- History: price samples per item, one per hour at most.
--
-- A sample is { hour, min price, quantity listed, depth price }:
--   hour   = time() / 3600, rounded down (hour slots since the epoch)
--   min    = cheapest unit price listed (copper); 0 = searched and not listed
--   qty    = units listed in total
--   depth  = average unit price of the cheapest 20 units (only full scans have it); 0 = unknown
--
-- Saved as one compact string per item ("h,p,q,d;h,p,q,d;..."), decoded on first use and written back at logout:
-- a SavedVariables table of numbers would be several times bigger on disk.
local _, ns = ...
local log = ns.Logger("History")
local L = ns.L

local DEPTH = 20
ns.DEPTH = DEPTH

local cache = {}       -- [itemID] = { h = {}, p = {}, q = {}, d = {} }
local dirty = {}       -- [itemID] = true when cache differs from the saved string
ns.dataVersion = 0     -- bumped whenever samples change; analysis caches compare against it

function ns.HourNow() return math.floor(time() / 3600) end

local function Decode(text)
    local s = { h = {}, p = {}, q = {}, d = {} }
    if text then
        local n = 0
        for h, p, q, d in text:gmatch("(%d+),(%d*),(%d*),(%d*)") do
            n = n + 1
            s.h[n], s.p[n], s.q[n], s.d[n] = tonumber(h), tonumber(p) or 0, tonumber(q) or 0, tonumber(d) or 0
        end
    end
    return s
end

local function Encode(s, oldest)
    local parts = {}
    for i = 1, #s.h do
        if s.h[i] >= oldest then
            parts[#parts + 1] = ("%d,%s,%d,%s"):format(s.h[i], s.p[i] > 0 and ("%d"):format(s.p[i]) or "",
                s.q[i], s.d[i] > 0 and ("%d"):format(s.d[i]) or "")
        end
    end
    return #parts > 0 and table.concat(parts, ";") or nil, #parts
end

-- Every saved sample of an item, or nil if it has none.
local function AllSamples(itemID)
    local s = cache[itemID]
    if s then return s end
    local text = ns.Realm().series[itemID]
    if not text then return nil end
    s = Decode(text)
    cache[itemID] = s
    return s
end

local views = {}       -- [itemID] = copy of the samples that count, for items with a cutoff (MarketShift.lua)

-- An item's samples, or nil if it has none. Read only: for some items this is a copy without the outdated ones.
function ns.Series(itemID)
    local s = AllSamples(itemID)
    local from = s and ns.ShiftHour(itemID)
    if not from or not s.h[1] or s.h[1] >= from then return s end
    local v = views[itemID]
    if v then return v end
    v = { h = {}, p = {}, q = {}, d = {} }
    for i = 1, #s.h do
        if s.h[i] >= from then
            local n = #v.h + 1
            v.h[n], v.p[n], v.q[n], v.d[n] = s.h[i], s.p[i], s.q[i], s.d[i]
        end
    end
    views[itemID] = v
    return v
end

function ns.IgnoredSamples(itemID)
    local s = AllSamples(itemID)
    return s and #s.h - #ns.Series(itemID).h or 0
end

function ns.ForgetViews()
    wipe(views)
    ns.dataVersion = ns.dataVersion + 1
end

-- Record one observation. Several in the same hour keep the newest (and an earlier depth price if the new one has none).
function ns.Record(itemID, minPrice, qty, depth, hour)
    hour = hour or ns.HourNow()
    minPrice = minPrice and math.floor(minPrice + 0.5) or 0
    depth = depth and math.floor(depth + 0.5) or 0
    qty = qty or 0
    local s = AllSamples(itemID)
    if not s then
        s = { h = {}, p = {}, q = {}, d = {} }
        cache[itemID] = s
    end
    local n = #s.h
    if n > 0 and s.h[n] == hour then
        s.p[n], s.q[n] = minPrice, qty
        if depth > 0 then s.d[n] = depth end
    elseif n == 0 or s.h[n] < hour then
        n = n + 1
        s.h[n], s.p[n], s.q[n], s.d[n] = hour, minPrice, qty, depth
    else
        -- Older than the newest sample (clock moved back): insert in order.
        local at = n
        while at > 1 and s.h[at - 1] > hour do at = at - 1 end
        if s.h[at] == hour then
            s.p[at], s.q[at] = minPrice, qty
            if depth > 0 then s.d[at] = depth end
        else
            table.insert(s.h, at, hour); table.insert(s.p, at, minPrice)
            table.insert(s.q, at, qty); table.insert(s.d, at, depth)
        end
        log.debug("Sample for %s at hour %d is older than the newest (%d): inserted in order", ns.ItemLabel(itemID), hour, s.h[#s.h])
    end
    dirty[itemID] = true
    views[itemID] = nil
    -- Register a new item right away so lists and scans see it; its string is written at logout.
    ns.Realm().series[itemID] = ns.Realm().series[itemID] or ""
end

-- Scan bookkeeping, also used by the coverage view.
function ns.RecordScan(kind, items, listed)
    local scans = ns.Realm().scans
    scans[#scans + 1] = { time(), kind, items, listed }
    while #scans > 3000 do table.remove(scans, 1) end
    ns.dataVersion = ns.dataVersion + 1
    log.info("Scan recorded: %s, %d items, %d listed, %d items with history now", kind, items, listed or 0,
        ns.CountKeys(ns.Realm().series))
    ns.Fire("DATA")
end

function ns.LastScan()
    local scans = ns.Realm().scans
    return scans[#scans]
end

-- The newest full or quick scan (prices for your tracked items), not just someone's AH search.
function ns.LastPriceScan()
    local scans = ns.Realm().scans
    for i = #scans, 1, -1 do
        if scans[i][2] == "full" or scans[i][2] == "quick" then return scans[i] end
    end
end

-- Write changed series back to their strings and drop samples past the retention window.
function ns.FlushHistory(trimAll)
    local realm = ns.Realm()
    local oldest = ns.HourNow() - (ns.db.settings.retentionDays or 120) * 24
    local written, removed, samples = 0, 0, 0
    local targets = dirty
    if trimAll then
        -- Only items whose oldest sample is past the window (or empty leftovers) need decoding.
        targets = {}
        for id, text in pairs(realm.series) do
            local first = tonumber(text:match("^(%d+)"))
            if dirty[id] or not first or first < oldest then targets[id] = true end
        end
    end
    for itemID in pairs(targets) do
        local s = AllSamples(itemID)
        if s then
            local text, n = Encode(s, oldest)
            realm.series[itemID] = text
            if not text then
                cache[itemID] = nil
                removed = removed + 1
            elseif n < #s.h then
                cache[itemID] = nil   -- decode again (trimmed) on next use
            end
            written, samples = written + 1, samples + n
        end
    end
    wipe(dirty)
    log.info("History saved: %d items written (%d samples), %d items dropped (no samples in %d days)",
        written, samples, removed, ns.db.settings.retentionDays or 120)
end

function ns.ResetHistory()
    local key = ns.RealmKey()
    ns.db.realms[key] = nil
    wipe(cache)
    wipe(dirty)
    wipe(views)
    ns.dataVersion = ns.dataVersion + 1
    log.warn("History for %s deleted by the user", key)
end

function ns.PrintStats()
    local realm = ns.Realm()
    local items, samples, bytes = 0, 0, 0
    for id, text in pairs(realm.series) do
        items = items + 1
        local s = AllSamples(id)
        samples = samples + (s and #s.h or 0)
        bytes = bytes + #text
    end
    local first, last = nil, ns.LastScan()
    if realm.scans[1] then first = realm.scans[1][1] end
    ns.Print(L["%s: %d items, %d price samples (%.1f KB saved at last logout), %d scans since %s, last %s."], ns.RealmKey(), items,
        samples, bytes / 1024, #realm.scans, first and date("%Y-%m-%d", first) or "-",
        last and ns.DayText(last[1], "%H:%M") or L["never"])
    ns.Print(L["Tracked: %d crafts/reagents from recipes, %d watched by hand, %d ignored."],
        ns.CountKeys(ns.db.tracked), ns.CountKeys(ns.db.watch), ns.CountKeys(ns.db.ignore))
end

ns.On("PLAYER_LOGOUT", function()
    ns.FlushHistory(false)
    log.info("Logout/reload: data saved")
end)
-- Retention trim once per session, a few seconds after login.
ns.Listen("LOGIN", function() ns.After(5, "TrimHistory", function() ns.FlushHistory(true) end) end)

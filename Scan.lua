-- Scan: gets prices into History three ways.
--   1. Full AH scans (ReplicateItems), ours or another addon's (e.g. the shared "Scan the AH?" prompt, AHScanAsk.lua).
--      Every listing of every tracked or gathered item: cheapest price, quantity, and the 20-unit depth price.
--   2. Quick scan: batched browse searches (50 items per request) for every tracked item. No cooldown, a few seconds.
--   3. Passive: any browse results that show tracked items (your own AH searches, other addons' scans).
-- Other addons' searches share the same result events, so before each quick-scan request we wait until the AH
-- has been quiet for a moment; results that aren't ours are never read as ours.
local _, ns = ...
local log = ns.Logger("Scan")

local FULL_THROTTLE = 15 * 60   -- the server allows one full scan per 15 minutes
local FULL_TIMEOUT = 90
local CHUNK = 2000              -- full-scan listings processed per frame
local BATCH_SIZE = 50
local BATCH_TIMEOUT = 10
local BATCH_RETRIES = 2
local QUIET = 2.5               -- seconds without other AH searches before we send ours
local AUTO_DELAY = 3            -- after the AH opens, give other addons a moment to start their scans
local AUTO_QUICK_AGE = 45 * 60  -- auto quick scan only if the newest scan is older than this

local PRICE_SORT = (Enum and Enum.AuctionHouseSortOrder and Enum.AuctionHouseSortOrder.Price) or 0
local SORTS = { { sortOrder = PRICE_SORT, reverseSort = false } }

ns.ahOpen = false
local replicate = nil      -- nil | "waiting" (ours requested) | "arriving" | "reading"
local lastRead = -math.huge   -- GetTime() of our last full-scan read (not 0: GetTime can be small after a restart)
local quick = nil          -- running quick scan
local lastForeign = 0      -- GetTime() of the last AH search result that wasn't ours

function ns.FullCooldown() return math.max(0, FULL_THROTTLE - (time() - (ns.db.fullRequested or 0))) end
function ns.IsScanning() return replicate ~= nil or quick ~= nil end
function ns.IsFullScanning() return replicate ~= nil end
-- The running quick scan's label (what), "" for a scan of every tracked item, nil when none runs.
function ns.QuickScanWhat() return quick and (quick.what or "") end
function ns.QuickScanProgress()
    if not quick then return nil end
    return math.min((quick.batch - 1) * BATCH_SIZE, #quick.items), #quick.items
end

function ns.ScanStatus()
    if replicate == "waiting" then return "Full scan: waiting for the server" end
    if replicate then return "Reading full scan" end
    if quick then
        if quick.waiting then return "Quick scan: waiting for other AH searches" end
        return ("Quick scan%s %d/%d"):format(quick.what and (" (" .. quick.what .. ")") or "",
            math.min((quick.batch - 1) * BATCH_SIZE, #quick.items), #quick.items)
    end
    return nil
end

-- Average unit price of the cheapest `depth` units, and the cheapest unit price.
local function DepthPrice(listings, depth)
    table.sort(listings, function(a, b) return a[1] < b[1] end)
    local taken, total = 0, 0
    for _, listing in ipairs(listings) do
        local take = math.min(listing[2], depth - taken)
        total = total + listing[1] * take
        taken = taken + take
        if taken >= depth then break end
    end
    return total / taken, listings[1][1]
end

---------------------------------------------------------------------------
-- Full scan
---------------------------------------------------------------------------
function ns.StartFullScan(manual)
    local function refuse(reason, chat)
        log.info("Full scan not started (%s): %s", manual and "manual" or "auto", reason)
        if manual and chat then ns.Print(chat) end
    end
    if not (C_AuctionHouse and C_AuctionHouse.ReplicateItems) then
        return refuse("ReplicateItems missing", "This client has no full AH scan. /tides scan checks just your items.")
    end
    if not ns.ahOpen then return refuse("AH closed", "Open the Auction House first.") end
    if replicate then return refuse("full scan already " .. replicate, "A full scan is already running.") end
    if quick then return refuse("quick scan running", "A quick scan is running; try again when it's done.") end
    local cd = ns.FullCooldown()
    if cd > 0 then
        return refuse(("cooldown %ds"):format(cd), ("Next full scan in %d:%02d. /tides scan checks just your items (no cooldown)."):format(
            math.floor(cd / 60), cd % 60))
    end
    ns.db.fullRequested = time()
    replicate = "waiting"
    log.info("Full scan requested (%s)", manual and "manual" or "auto")
    ns.Print("Full AH scan requested...")
    ns.Progress.Start("Full AH scan")
    ns.Progress.Phase("downloading", 0, "waiting for server")
    ns.OurAHCall(C_AuctionHouse.ReplicateItems)
    ns.After(FULL_TIMEOUT, "FullTimeout", function()
        if replicate == "waiting" then
            replicate = nil
            log.warn("Full scan: no REPLICATE_ITEM_LIST_UPDATE within %ds", FULL_TIMEOUT)
            ns.Progress.Finish("Full scan: no answer from the server")
            ns.Print("The AH sent no scan data. /tides scan checks just your items.")
            ns.Fire("STATE")
        end
    end)
    ns.Fire("STATE")
end

local function ReadReplicate(ours)
    replicate = "reading"
    local started = GetTime()
    local total = C_AuctionHouse.GetNumReplicateItems() or 0
    local byItem, index, skipped = {}, 0, 0
    log.info("Reading full scan (%s): %d listings, chunks of %d", ours and "ours" or "another addon's", total, CHUNK)
    if not ns.Progress.IsActive() then ns.Progress.Start("Full AH scan") end
    ns.Progress.Phase("reading listings", total)

    local function finish()
        local hour, recorded, depthCount = ns.HourNow(), 0, 0
        for itemID, listings in pairs(byItem) do
            local units = 0
            for _, l in ipairs(listings) do units = units + l[2] end
            local depth, min = DepthPrice(listings, ns.DEPTH)
            ns.Record(itemID, min, units, depth, hour)
            recorded = recorded + 1
            if units >= ns.DEPTH then depthCount = depthCount + 1 end
        end
        -- Tracked items missing from a full scan aren't listed at all: that's a data point too (no supply).
        local unlisted = 0
        for _, itemID in ipairs(ns.ScanList()) do
            if not byItem[itemID] then
                ns.Record(itemID, 0, 0, 0, hour)
                unlisted = unlisted + 1
            end
        end
        replicate, lastRead = nil, GetTime()
        log.info("Full scan read in %.1fs: %d listings (%d skipped), %d items recorded (%d with %d+ units), %d tracked items not listed",
            GetTime() - started, total, skipped, recorded, depthCount, ns.DEPTH, unlisted)
        ns.Progress.Finish(("Full scan: %d items recorded"):format(recorded))
        ns.Print("Recorded prices of %d items from the full AH scan (%d tracked items not listed).", recorded, unlisted)
        ns.RecordScan("full", recorded + unlisted, recorded)
        ns.Fire("STATE")
    end

    local function step()
        if replicate ~= "reading" then return end
        local last = math.min(index + CHUNK, total)
        for i = index, last - 1 do
            local _, _, count, _, _, _, _, _, _, buyout, _, _, _, _, _, _, itemID = C_AuctionHouse.GetReplicateItemInfo(i)
            if itemID and buyout and buyout > 0 and count and count > 0 then
                if ns.ShouldRecord(itemID) then
                    local list = byItem[itemID]
                    if not list then list = {}; byItem[itemID] = list end
                    list[#list + 1] = { buyout / count, count }
                end
            else
                skipped = skipped + 1
            end
        end
        index = last
        ns.Progress.Update(index, total)
        if index < total then ns.After(0, "FullChunk", step) else finish() end
    end
    step()
end

-- The data streams in and the event fires several times: read it once, after it settles.
local settleToken
ns.On("REPLICATE_ITEM_LIST_UPDATE", function()
    if replicate == "reading" then return end
    local ours = replicate == "waiting"
    if not ours and GetTime() - lastRead < 60 then return end   -- stragglers of a scan we already read
    if not ours then
        ns.db.fullRequested = time()   -- another addon's scan: the server cooldown is shared
        log.info("Full scan data arriving from another addon's request")
    end
    replicate = "arriving"
    local token = {}
    settleToken = token
    ns.After(1, "ReplicateSettle", function() if settleToken == token then ReadReplicate(ours) end end)
    ns.Fire("STATE")
end)

---------------------------------------------------------------------------
-- Quick scan (batched browse search)
---------------------------------------------------------------------------
local SendBatch

local function FinishQuick(stopped, reason)
    local q = quick
    if not q then return end
    quick = nil
    local seconds = GetTime() - q.started
    log.info("Quick scan%s %s%s after %.1fs: %d items in %d batches, %d listed, %d not listed, %d batch timeouts, %d foreign result sets ignored, %d batches resent after overlapping another request, %.1fs waiting for other searches",
        q.what and (" of " .. q.what) or "", stopped and "stopped" or "finished", reason and (" (" .. reason .. ")") or "", seconds, #q.items, #q.batches,
        q.listed, q.unlisted, q.timeouts, q.foreign, q.overlaps, q.waited)
    if stopped then
        ns.Progress.Finish("Quick scan stopped" .. (reason and (" (" .. reason .. ")") or ""))
        if q.manual then ns.Print("Quick scan stopped%s.", reason and (" (" .. reason .. ")") or "") end
    else
        ns.Progress.Finish(("Quick scan done in %s"):format(ns.Progress.FormatDuration(seconds)))
        ns.Print("Quick scan%s done in %s: %d items, %d listed.", q.what and (" of " .. q.what) or "",
            ns.Progress.FormatDuration(seconds), #q.items, q.listed)
        if q.timeouts > 0 then
            ns.Print("|cffffb040Warning:|r %d batch(es) got no answer; those items have no sample this time. /tides log has details.", q.timeouts)
        end
    end
    if q.listed + q.unlisted > 0 then ns.RecordScan("quick", q.listed + q.unlisted, q.listed) end
    if q.onDone then ns.SafeCall("QuickScanDone", q.onDone, stopped, q) end
    ns.Fire("STATE")
end

function ns.StopQuickScan(reason) if quick then FinishQuick(true, reason) end end

local function FinishBatch(timedOut)
    local q = quick
    local batch = q.batches[q.batch]
    q.token = nil
    if timedOut and q.retries < BATCH_RETRIES then
        q.retries = q.retries + 1
        log.warn("Quick batch %d/%d: no complete answer in %ds, retry %d/%d", q.batch, #q.batches, BATCH_TIMEOUT, q.retries, BATCH_RETRIES)
        return ns.After(0, "RetryBatch", function() SendBatch(true) end)
    end
    local hour, listed, unlisted = ns.HourNow(), 0, 0
    if timedOut then
        q.timeouts = q.timeouts + 1
        log.warn("Quick batch %d/%d: gave up after %d retries, %d items get no sample", q.batch, #q.batches, BATCH_RETRIES, #batch)
    else
        for _, itemID in ipairs(batch) do
            local r = q.results[itemID]
            if r then
                ns.Record(itemID, r.min, r.qty, nil, hour)
                listed = listed + 1
            else
                ns.Record(itemID, 0, 0, nil, hour)
                unlisted = unlisted + 1
            end
        end
    end
    q.listed, q.unlisted = q.listed + listed, q.unlisted + unlisted
    log.info("Quick batch %d/%d: %d items, %d listed, %d not listed in %.2fs (%d pages)", q.batch, #q.batches, #batch,
        listed, unlisted, GetTime() - q.sentAt, q.pages)
    ns.Progress.Update(math.min(q.batch * BATCH_SIZE, #q.items), #q.items)
    if q.batch < #q.batches then
        q.batch, q.retries = q.batch + 1, 0
        ns.After(0, "NextBatch", function() SendBatch(false) end)
    else
        FinishQuick(false)
    end
end

-- Wait until other AH searches have been quiet for QUIET seconds and the server accepts a request, then fn().
local function WhenQuiet(fn)
    local q = quick
    local waitStart = GetTime()
    local function try()
        if quick ~= q then return end
        if not ns.ahOpen then return FinishQuick(true, "AH closed") end
        local busy = GetTime() - lastForeign < QUIET or replicate ~= nil
        local throttled = C_AuctionHouse.IsThrottledMessageSystemReady and not C_AuctionHouse.IsThrottledMessageSystemReady()
        if busy or throttled then
            if busy and not q.waiting and GetTime() - waitStart > 1 then
                q.waiting = true
                log.info("Quick scan waiting: another addon or you are searching the AH")
                ns.Progress.Phase("waiting for other AH searches", 0, "waiting")
                ns.Fire("STATE")
            end
            return ns.After(0.25, "QuietWait", try)
        end
        if q.waiting then
            q.waiting = false
            ns.Progress.Phase("prices", #q.items)
            ns.Progress.Update(math.min((q.batch - 1) * BATCH_SIZE, #q.items), #q.items)
        end
        q.waited = q.waited + (GetTime() - waitStart)
        fn(GetTime() - waitStart)
    end
    try()
end

SendBatch = function(isRetry)
    local q = quick
    if not q then return end
    WhenQuiet(function(waited)
        local batch = q.batches[q.batch]
        local keys, set = {}, {}
        for _, itemID in ipairs(batch) do
            keys[#keys + 1] = C_AuctionHouse.MakeItemKey(itemID)
            set[itemID] = true
        end
        local token = {}
        q.token, q.set, q.results, q.pages, q.sentAt = token, set, {}, 0, GetTime()
        log.debug("Quick batch %d/%d%s: %d item keys sent (waited %.2fs)", q.batch, #q.batches, isRetry and " (retry)" or "",
            #keys, waited)
        ns.OurAHCall(C_AuctionHouse.SearchForItemKeys, keys, SORTS)
        ns.After(BATCH_TIMEOUT, "BatchTimeout", function()
            if quick == q and q.token == token then FinishBatch(true) end
        end)
    end)
end

-- items/what/onDone are optional: scan just these items (e.g. your auctions, AHPrice.lua), name them in chat
-- ("Quick scan of your auctions..."), and call onDone(stopped, scan) at the end. Without them: every tracked item.
function ns.StartQuickScan(manual, items, what, onDone)
    local function refuse(reason, chat)
        log.info("Quick scan not started (%s): %s", manual and "manual" or "auto", reason)
        if manual and chat then ns.Print(chat) end
    end
    local AH = C_AuctionHouse
    if not (AH and AH.SearchForItemKeys and AH.GetBrowseResults and AH.MakeItemKey) then
        return refuse("SearchForItemKeys/GetBrowseResults missing", "This client can't search several items at once; use /tides full.")
    end
    if quick then
        if manual then FinishQuick(true, "stopped by you") end   -- running it again stops it
        return
    end
    if not ns.ahOpen then return refuse("AH closed", "Open the Auction House first.") end
    if replicate then return refuse("full scan " .. replicate, "A full scan is running; it covers every item.") end
    items = items or ns.ScanList()
    if #items == 0 then
        if what then return refuse("no items given (" .. what .. ")", ("Nothing to scan: no %s."):format(what)) end
        return refuse("nothing tracked yet",
            "Nothing to scan yet: open your profession windows (or /tides full once) so I know which items to follow.")
    end
    quick = { items = items, batches = {}, batch = 1, retries = 0, started = GetTime(), manual = manual,
        what = what, onDone = onDone,
        listed = 0, unlisted = 0, timeouts = 0, foreign = 0, overlaps = 0, waited = 0 }
    for i = 1, #items, BATCH_SIZE do
        local batch = {}
        for j = i, math.min(i + BATCH_SIZE - 1, #items) do batch[#batch + 1] = items[j] end
        quick.batches[#quick.batches + 1] = batch
    end
    log.info("Quick scan started (%s%s): %d items in %d batches", manual and "manual" or "auto",
        what and (", " .. what) or "", #items, #quick.batches)
    ns.Print("Quick scan of %d %s...", #items, what and ("items (" .. what .. ")") or "items")
    ns.Progress.Start(what and ("Quick scan: " .. what) or "Quick scan")
    ns.Progress.Phase("prices", #items)
    SendBatch(false)
    ns.Fire("STATE")
end

---------------------------------------------------------------------------
-- Other addons' (and your own) AH requests. Results come back on shared events with nothing saying who asked,
-- so we watch the requests themselves: our quick scan only sends once nobody else has had one out for QUIET
-- seconds, and a batch of ours that overlaps someone else's request is thrown away and resent later.
---------------------------------------------------------------------------
local sendingOurs = false
function ns.OurAHCall(fn, ...)
    sendingOurs = true
    local ok, err = pcall(fn, ...)
    sendingOurs = false
    if not ok then error(err, 0) end
end

local function OnAnyRequest(name)
    if sendingOurs then return end
    lastForeign = GetTime()
    if name == "ReplicateItems" and ns.db then
        ns.db.fullRequested = time()   -- the server's 15-minute full-scan cooldown is shared
        log.info("Another addon requested a full AH scan: its data will be read when it arrives")
    end
    local q = quick
    if q and q.token then
        q.token = nil
        q.overlaps = q.overlaps + 1
        log.info("Quick batch %d/%d: someone else sent %s while ours was out; discarded, resending when the AH is free",
            q.batch, #q.batches, name)
        ns.After(0, "ResendBatch", function() if quick == q then SendBatch(true) end end)
    end
end

do
    local hooked = {}
    for _, name in ipairs({ "SearchForItemKeys", "SendBrowseQuery", "SendSearchQuery", "SendSellSearchQuery",
        "RequestMoreBrowseResults", "ReplicateItems" }) do
        if C_AuctionHouse and type(C_AuctionHouse[name]) == "function" then
            hooksecurefunc(C_AuctionHouse, name, function() OnAnyRequest(name) end)
            hooked[#hooked + 1] = name
        end
    end
    log.debug("Watching AH requests: %s", table.concat(hooked, ", "))
end

---------------------------------------------------------------------------
-- Browse results: ours (quick scan) or anyone's (passive samples)
---------------------------------------------------------------------------
local passive = { items = {}, count = 0 }

local function FlushPassive()
    if passive.count == 0 then return end
    log.info("Passive samples from AH searches: %d items recorded", passive.count)
    ns.RecordScan("browse", passive.count, passive.count)
    passive = { items = {}, count = 0 }
end

-- Fold results into { [itemID] = { min, qty } } (an item can appear under several keys).
local function Collect(results, filter)
    local out, n = {}, 0
    for _, r in ipairs(results) do
        local itemID = r.itemKey and r.itemKey.itemID
        if itemID and r.minPrice and r.minPrice > 0 and filter(itemID) then
            local prev = out[itemID]
            if prev then
                prev.min = math.min(prev.min, r.minPrice)
                prev.qty = prev.qty + (r.totalQuantity or 0)
            else
                out[itemID] = { min = r.minPrice, qty = r.totalQuantity or 0 }
                n = n + 1
            end
        end
    end
    return out, n
end

local function RecordPassive(results)
    local found, n = Collect(results, ns.ShouldRecord)
    if n == 0 then return end
    local hour = ns.HourNow()
    for itemID, r in pairs(found) do
        ns.Record(itemID, r.min, r.qty, nil, hour)
        if not passive.items[itemID] then
            passive.items[itemID] = true
            passive.count = passive.count + 1
        end
    end
    log.debug("Passive: %d tracked items in someone's AH search results", n)
    ns.Debounce("passiveFlush", 5, FlushPassive)
end

local function OnBrowse()
    local results = C_AuctionHouse.GetBrowseResults() or {}
    local q = quick
    if q and q.token then
        local mine, n = Collect(results, function(id) return q.set[id] end)
        if #results > 0 and n == 0 then
            -- Someone else's search answered while ours is out: not ours, keep waiting.
            q.foreign = q.foreign + 1
            lastForeign = GetTime()
            log.debug("Quick batch %d: %d browse results with none of our items: someone else's search, ignored", q.batch, #results)
            RecordPassive(results)
            return
        end
        for id, r in pairs(mine) do
            local prev = q.results[id]
            if prev then prev.min = math.min(prev.min, r.min); prev.qty = prev.qty + r.qty else q.results[id] = r end
        end
        q.pages = q.pages + 1
        if C_AuctionHouse.HasFullBrowseResults and not C_AuctionHouse.HasFullBrowseResults() then
            log.debug("Quick batch %d: page %d read, requesting more", q.batch, q.pages)
            ns.OurAHCall(C_AuctionHouse.RequestMoreBrowseResults)
        else
            FinishBatch(false)
        end
        return
    end
    lastForeign = GetTime()
    RecordPassive(results)
end
ns.On("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", OnBrowse)
ns.On("AUCTION_HOUSE_BROWSE_RESULTS_ADDED", OnBrowse)
-- Item searches are never ours: they only mean someone else is using the AH right now.
ns.On("COMMODITY_SEARCH_RESULTS_UPDATED", function() lastForeign = GetTime() end)
ns.On("ITEM_SEARCH_RESULTS_UPDATED", function() lastForeign = GetTime() end)

---------------------------------------------------------------------------
-- AH open / close
---------------------------------------------------------------------------
local openToken

-- Age in seconds of the newest full or quick scan (browse samples don't count), or nil if none.
local function NewestScanAge()
    local scans = ns.Realm().scans
    for i = #scans, math.max(1, #scans - 20), -1 do
        if scans[i][2] ~= "browse" then return time() - scans[i][1] end
    end
    return nil
end

-- What a scan on opening the AH would do now: full (off cooldown), quick (prices stale), both or neither.
local function ScanWanted()
    local age = NewestScanAge()
    local full = ns.FullCooldown() == 0
    local stale = age == nil or age > AUTO_QUICK_AGE
    return full, stale, age
end

local function AgeText(age)
    if not age then return "no scan yet" end
    if age < 3600 then return ("prices %d min old"):format(math.floor(age / 60)) end
    if age < 2 * 86400 then return ("prices %d h old"):format(math.floor(age / 3600)) end
    return ("prices %d days old"):format(math.floor(age / 86400))
end

-- Settings "scanOnOpen": "ask" (the shared AHScanAsk prompt), "auto" (scan right away, as autoFull/autoScan
-- allow) or "off".
local function AskToScan()
    local full, stale, age = ScanWanted()
    local offers = {}
    if full then
        offers[#offers + 1] = { kind = "full", label = "Full scan", run = function()
            log.info("Prompt: full scan picked")
            ns.StartFullScan(true)
        end }
    end
    if stale then
        offers[#offers + 1] = { kind = "quick", label = "Quick scan", run = function()
            log.info("Prompt: quick scan picked")
            ns.StartQuickScan(true)
        end, tip = "Just your tracked items: a few seconds, no cooldown." }
    end
    if #offers == 0 then
        log.info("Scan prompt: nothing to offer (full scan on cooldown %ds, %s)", ns.FullCooldown(), AgeText(age))
        return
    end
    log.info("Scan prompt: offering full=%s quick=%s (%s)", tostring(full), tostring(stale), AgeText(age))
    AHScanAsk.Offer("AuctionTides", offers, AgeText(age))
end

AHScanAsk.OnChoice("AuctionTides", function(choice) log.info("Scan prompt answered: %s", choice) end)

local function AutoScan()
    if replicate then
        log.info("Auto-scan decision: none (a full scan is already %s)", replicate)
    elseif quick then
        log.info("Auto-scan decision: none (quick scan running)")
    elseif ns.db.settings.autoFull and ns.FullCooldown() == 0 then
        log.info("Auto-scan decision: full scan (off cooldown, no other addon started one)")
        ns.StartFullScan(false)
    elseif ns.db.settings.autoScan then
        local _, stale, age = ScanWanted()
        if stale then
            log.info("Auto-scan decision: quick scan (%s)", AgeText(age))
            ns.StartQuickScan(false)
        else
            log.info("Auto-scan decision: none (%s)", AgeText(age))
        end
    else
        log.info("Auto-scan decision: none (autoFull and autoScan off)")
    end
end

ns.On("AUCTION_HOUSE_SHOW", function()
    ns.ahOpen = true
    local token = {}
    openToken = token
    local mode = ns.db.settings.scanOnOpen
    local last = ns.LastScan()
    log.info("AH opened: scanOnOpen=%s autoFull=%s autoScan=%s, full cooldown %ds, last scan %s", tostring(mode),
        tostring(ns.db.settings.autoFull), tostring(ns.db.settings.autoScan), ns.FullCooldown(),
        last and (time() - last[1] .. "s ago (" .. last[2] .. ")") or "never")
    if mode == "ask" then
        AskToScan()
    elseif mode == "auto" then
        ns.After(AUTO_DELAY, "AutoScan", function()
            if openToken == token and ns.ahOpen then AutoScan() end
        end)
    else
        log.info("Scan on open: off")
    end
    ns.Fire("STATE")
end)

ns.On("AUCTION_HOUSE_CLOSED", function()
    ns.ahOpen = false
    log.info("AH closed")
    if quick then FinishQuick(true, "AH closed") end
    FlushPassive()
    ns.Fire("STATE")
end)

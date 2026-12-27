-- AuctionsScan: live prices for the items you have up, so the Auctions tab's AH Price column (AHPrice.lua) shows
-- who undercuts you right now.
--
-- Quick scans read the browse list, which gives one cheapest price per item, and that price can lag behind: on WoW
-- Forever it kept showing your own old price while someone already sold for less (seen 2026-12-09). Searching the
-- item itself (what the AH does when you click it) lists every auction as it is now, and marks yours. So:
--   * "Scan auctions" (VendorPrinter's AH panel, through AuctionTidesAPI) and /tides auctions search each item you
--     have up, one by one (the server allows about one search every second or two).
--   * Any search of an item you have up, yours included (clicking it in the Buy tab, the Sell tab looking it up),
--     refreshes its live price for free.
-- A live price is the cheapest listing that isn't yours. AHPrice prefers it over scan samples until a newer full
-- scan comes along (full scans read every listing, so they're current too).
local _, ns = ...
local log = ns.Logger("AuctionsScan")
local L = ns.L

local ITEM_TIMEOUT = 5          -- seconds to wait for one item's results
local OWNED_WAIT = 3            -- seconds to wait for the server to list your auctions
local KEEP_LIVE = 3 * 86400     -- live prices older than this are dropped
local WHAT = "your auctions"

local PRICE_SORT = (Enum and Enum.AuctionHouseSortOrder and Enum.AuctionHouseSortOrder.Price) or 0
local SORTS = { { sortOrder = PRICE_SORT, reverseSort = false } }

local scan = nil          -- the running scan
local asking = nil        -- token while we wait for the server to list your auctions
local ownedFresh = false  -- the owned list has arrived since the AH opened

---------------------------------------------------------------------------
-- Live prices
---------------------------------------------------------------------------
local function Live()
    local realm = ns.Realm()
    realm.live = realm.live or {}
    return realm.live
end

local fullAt, fullCount = 0, -1
local function LastFullScan()
    local scans = ns.Realm().scans
    if #scans ~= fullCount then
        fullCount, fullAt = #scans, 0
        for i = #scans, 1, -1 do
            if scans[i][2] == "full" then fullAt = scans[i][1]; break end
        end
    end
    return fullAt
end

-- { t, other (cheapest unit price not yours, 0 = nobody else sells it), otherQty, min, qty, mine } or nil.
function ns.LivePrice(itemID)
    local e = ns.db and Live()[itemID]
    if not e or e.t < LastFullScan() then return nil end
    return e
end

local function Prune()
    local live, now, dropped = Live(), time(), 0
    for id, e in pairs(live) do
        if now - e.t > KEEP_LIVE then live[id], dropped = nil, dropped + 1 end
    end
    if dropped > 0 then log.info("Live prices: %d older than %d days dropped", dropped, KEEP_LIVE / 86400) end
end

-- Listings as { unit, qty, mine } (mine = how many of those units are yours).
local function CommodityListings(itemID)
    local out = {}
    for i = 1, C_AuctionHouse.GetNumCommoditySearchResults(itemID) or 0 do
        local r = C_AuctionHouse.GetCommoditySearchResultInfo(itemID, i)
        local qty = r and r.quantity or 0
        if r and r.unitPrice and qty > 0 then
            local mine = r.numOwnerItems or (r.containsOwnerItem and qty) or 0
            out[#out + 1] = { unit = r.unitPrice, qty = qty, mine = math.min(mine, qty) }
        end
    end
    return out
end

local function ItemListings(itemKey)
    local out = {}
    for i = 1, C_AuctionHouse.GetNumItemSearchResults(itemKey) or 0 do
        local r = C_AuctionHouse.GetItemSearchResultInfo(itemKey, i)
        local qty = r and r.quantity or 0
        if r and r.buyoutAmount and r.buyoutAmount > 0 and qty > 0 then
            out[#out + 1] = { unit = r.buyoutAmount / qty, qty = qty, mine = r.containsOwnerItem and qty or 0 }
        end
    end
    return out
end

local function Store(itemID, listings)
    local e = { t = time(), other = 0, otherQty = 0, min = 0, qty = 0, mine = 0 }
    for _, l in ipairs(listings) do
        e.qty, e.mine = e.qty + l.qty, e.mine + l.mine
        if e.min == 0 or l.unit < e.min then e.min = l.unit end
        local others = l.qty - l.mine
        if others > 0 then
            if e.other == 0 or l.unit < e.other - 0.5 then e.other, e.otherQty = l.unit, others
            elseif l.unit <= e.other + 0.5 then e.otherQty = e.otherQty + others end
        end
    end
    Live()[itemID] = e
    return e
end

local function Describe(e)
    if e.qty == 0 then return "nothing listed" end
    local other = e.other > 0 and ("cheapest from others %s (%d units)"):format(ns.Money(e.other), e.otherQty)
        or "nobody else sells it"
    return ("%s; %d units listed, %d yours, cheapest overall %s"):format(other, e.qty, e.mine, ns.Money(e.min))
end

---------------------------------------------------------------------------
-- The scan
---------------------------------------------------------------------------
local NextItem

-- After the scan: one chat line on where you stand, auction by auction (the same verdict as the Bid column).
local function Summary()
    local under, top, alone, none, names, more = 0, 0, 0, 0, {}, false
    for i = 1, (C_AuctionHouse.GetNumOwnedAuctions and C_AuctionHouse.GetNumOwnedAuctions() or 0) do
        local auction = C_AuctionHouse.GetOwnedAuctionInfo(i)
        local info = ns.AHPriceInfo(auction)
        if info then
            if info.state == "undercut" then
                under = under + 1
                local name = auction.itemLink or ns.ItemLink(info.itemID)
                if not tContains(names, name) then
                    if #names < 5 then names[#names + 1] = name else more = true end
                end
            elseif info.state == "tied" or info.state == "cheapest" then top = top + 1
            elseif info.state == "alone" then alone = alone + 1
            else none = none + 1 end
        end
    end
    log.info("Your auctions after the scan: %d undercut, %d cheapest or tied, %d only seller, %d without a price",
        under, top, alone, none)
    local rest = top > 0 and (L[", %d cheapest"]):format(top) or ""
    if alone > 0 then rest = rest .. (L[", %d with no other seller"]):format(alone) end
    if under > 0 then
        ns.Print(L["Your auctions: |cffff5555%d undercut|r (%s%s)%s. Red rows on the Auctions tab."], under,
            table.concat(names, ", "), more and ", ..." or "", rest)
    elseif top + alone > 0 then
        ns.Print(L["Your auctions: |cff55ff55none undercut|r%s."], rest)
    end
end

local function Finish(stopped, reason)
    local s = scan
    if not s then return end
    scan = nil
    local seconds = GetTime() - s.started
    local searched = s.found + s.empty
    log.info("Auctions scan %s%s after %.1fs: %d of %d items searched (%d listed, %d nothing listed), %d timeouts, %.1fs waiting for the server",
        stopped and "stopped" or "finished", reason and (" (" .. reason .. ")") or "", seconds, searched, #s.items,
        s.found, s.empty, s.timeouts, s.waited)
    if searched > 0 then ns.RecordScan("search", searched, s.found) end
    if stopped then
        local text = reason and (L["Auctions scan stopped (%s)"]):format(L[reason]) or L["Auctions scan stopped"]
        ns.Progress.Finish(text)
        if s.manual then ns.Print("%s.", text) end
    else
        ns.Progress.Finish((L["Auctions scan done in %s"]):format(ns.Progress.FormatDuration(seconds)))
        if s.timeouts > 0 then
            ns.Print(L["|cffffb040Warning:|r %d item(s) got no answer and keep their old price. /tides log has details."], s.timeouts)
        end
        Summary()
    end
    ns.RefreshAHPrice()
    ns.Fire("STATE")
end

local function Searched(itemID, listings)
    local s = scan
    s.token = nil
    local e = Store(itemID, listings)
    ns.Record(itemID, e.min, e.qty)
    if e.qty > 0 then s.found = s.found + 1 else s.empty = s.empty + 1 end
    log.info("Search %d/%d %s: %s (%.2fs)", s.index, #s.items, ns.ItemLabel(itemID), Describe(e), GetTime() - s.sentAt)
    ns.RefreshAHPrice()
    ns.After(0, "NextSearch", NextItem)   -- leave the event handler before sending the next search
end

local function Send()
    local s, cur = scan, scan.current
    local waitStart = GetTime()
    local function try()
        if scan ~= s or s.current ~= cur then return end
        if not ns.ahOpen then return Finish(true, "AH closed") end
        if C_AuctionHouse.IsThrottledMessageSystemReady and not C_AuctionHouse.IsThrottledMessageSystemReady() then
            return ns.After(0.2, "SearchThrottle", try)
        end
        local waited = GetTime() - waitStart
        s.waited = s.waited + waited
        local token = {}
        s.token, s.sentAt = token, GetTime()
        log.debug("Search %d/%d %s: sent (waited %.2fs for the server)", s.index, #s.items, ns.ItemLabel(cur.id), waited)
        ns.OurAHCall(C_AuctionHouse.SendSearchQuery, cur.key, SORTS, true)
        ns.After(ITEM_TIMEOUT, "SearchTimeout", function()
            if scan == s and s.token == token then
                s.token = nil
                s.timeouts = s.timeouts + 1
                log.warn("Search %d/%d %s: no answer within %ds, keeping its old price", s.index, #s.items,
                    ns.ItemLabel(cur.id), ITEM_TIMEOUT)
                NextItem()
            end
        end)
    end
    try()
end

NextItem = function()
    local s = scan
    if not s then return end
    ns.Progress.Update(s.index, #s.items)
    s.index = s.index + 1
    s.current = s.items[s.index]
    if not s.current then return Finish(false) end
    Send()
end

local function Begin(entries, source, manual)
    asking = nil
    if not ns.ahOpen then return log.info("Auctions scan dropped: the AH closed while asking for your auctions") end
    log.info("Auctions scan: %d item(s) from %s", #entries, source)
    if #entries == 0 then
        if manual then ns.Print(L["You have no auctions up: nothing to scan."]) end
        return ns.Fire("STATE")
    end
    Prune()
    scan = { items = entries, index = 0, started = GetTime(), manual = manual,
        found = 0, empty = 0, timeouts = 0, waited = 0 }
    ns.Print(L["Scan auctions: searching the %d items you have up, one by one..."], #entries)
    ns.Progress.Start(L["Scan auctions"])
    ns.Progress.Phase(L["live prices"], #entries)
    NextItem()
    ns.Fire("STATE")
end

-- One { id, key } per item you have up (not sold), keeping the auction's own item key.
local function CurrentEntries()
    local seen, out = {}, {}
    for i = 1, (C_AuctionHouse.GetNumOwnedAuctions and C_AuctionHouse.GetNumOwnedAuctions() or 0) do
        local a = C_AuctionHouse.GetOwnedAuctionInfo(i)
        local id = a and not ns.IsSoldAuction(a) and a.itemKey and a.itemKey.itemID
        if id and not seen[id] then
            seen[id] = true
            out[#out + 1] = { id = id, key = a.itemKey }
        end
    end
    return out
end

local function RememberedEntries()
    local out = {}
    for id in pairs(ns.Realm().listed or {}) do out[#out + 1] = { id = id, key = C_AuctionHouse.MakeItemKey(id) } end
    table.sort(out, function(a, b) return a.id < b.id end)
    return out
end

function ns.IsAuctionsScanning() return asking ~= nil or scan ~= nil end

function ns.StartAuctionsScan(manual)
    if asking then
        asking = nil
        log.info("Auctions scan stopped by you while asking for your auctions")
        if manual then ns.Print("%s.", L["Auctions scan stopped"]) end
        return ns.Fire("STATE")
    end
    if scan then return Finish(true, "stopped by you") end   -- clicking again stops it
    local function refuse(reason, chat)
        log.info("Auctions scan not started: %s", reason)
        if manual and chat then ns.Print(chat) end
    end
    if not ns.ahOpen then return refuse("AH closed", L["Open the Auction House first."]) end
    if not (C_AuctionHouse.SendSearchQuery and C_AuctionHouse.MakeItemKey) then
        return refuse("SendSearchQuery missing", L["This client can't search the AH item by item."])
    end
    if not (C_AuctionHouse.GetNumOwnedAuctions and C_AuctionHouse.GetOwnedAuctionInfo) then
        return Begin(RememberedEntries(), "the remembered list (this client can't list your auctions)", manual)
    end
    if ownedFresh or not C_AuctionHouse.QueryOwnedAuctions then
        ns.RememberListed()
        return Begin(CurrentEntries(), ownedFresh and "the Auctions tab" or "the client's list (no query API)", manual)
    end
    -- Nobody asked for your auctions since the AH opened: ask, then scan what comes back.
    local token = { manual = manual }
    asking = token
    log.info("Auctions scan: asking the server for your auctions first")
    C_AuctionHouse.QueryOwnedAuctions({})
    ns.After(OWNED_WAIT, "OwnedWait", function()
        if asking ~= token then return end
        log.warn("Auctions scan: no answer about your auctions within %ds, using the remembered list", OWNED_WAIT)
        Begin(RememberedEntries(), "the remembered list (no answer)", manual)
    end)
    ns.Fire("STATE")
end

---------------------------------------------------------------------------
-- Search results: our scan's, or anyone's search of an item you have up
---------------------------------------------------------------------------
local function OnResults(itemID, read)
    if not (itemID and ns.db) then return end
    local s = scan
    if s and s.token and s.current and s.current.id == itemID then return Searched(itemID, read()) end
    if not ns.IsListed(itemID) then return end
    local listings = read()
    if #listings == 0 then return end   -- may still be loading; an empty answer only counts in our own scan
    local e = Store(itemID, listings)
    log.info("Live price from an AH search of %s (yours or another addon's): %s", ns.ItemLabel(itemID), Describe(e))
    ns.RefreshAHPrice()
end

ns.On("COMMODITY_SEARCH_RESULTS_UPDATED", function(_, itemID)
    OnResults(itemID, function() return CommodityListings(itemID) end)
end)
ns.On("ITEM_SEARCH_RESULTS_UPDATED", function(_, itemKey)
    if type(itemKey) == "table" then OnResults(itemKey.itemID, function() return ItemListings(itemKey) end) end
end)
ns.On("OWNED_AUCTIONS_UPDATED", function()
    ownedFresh = true
    if asking then
        ns.RememberListed()
        Begin(CurrentEntries(), "the server's answer", asking.manual)
    end
end)
ns.On("AUCTION_HOUSE_CLOSED", function()
    ownedFresh = false
    if asking then asking = nil; log.info("Auctions scan dropped: AH closed while asking for your auctions") end
    if scan then Finish(true, "AH closed") end
end)

---------------------------------------------------------------------------
-- For other addons' buttons (VendorPrinter's AH panel). Versioned so callers can check what they get.
---------------------------------------------------------------------------
AuctionTidesAPI = AuctionTidesAPI or {}
AuctionTidesAPI.version = 2
function AuctionTidesAPI.ScanMyAuctions()
    log.info("Auctions scan requested by another addon")
    ns.SafeCall("ScanMyAuctions", ns.StartAuctionsScan, true)
end
-- Button text, whether it can be clicked, a tooltip line, and whether our scan is running.
function AuctionTidesAPI.MyAuctionsScanState()
    if asking then return L["Stop (asking)"], true, L["Asking the server for your auctions. Click to stop."], true end
    if scan then
        return (L["Stop %d/%d"]):format(math.max(scan.index - 1, 0), #scan.items), true,
            L["Searching the items you have up, one by one. Click to stop."], true
    end
    local tip = L["Searches each item you have up, live (like clicking it in the AH), so the Auctions tab's AH Price column shows the cheapest price from someone else: red when it's below yours. About 2 s per item, no cooldown."]
    return L["Scan auctions"], ns.ahOpen == true, tip
end

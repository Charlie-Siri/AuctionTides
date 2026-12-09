-- AHPrice: on the AH's Auctions tab, the Bid column (hardly anyone bids) shows instead what the same quantity costs at
-- the AH's cheapest price, from the newest scan, so you can see at a glance whether you've been undercut:
--   red    someone sells it for less than you
--   green  you're the cheapest (or tied: the scan's cheapest is often your own auction)
--   gray   no price yet, or nothing was listed when the scan ran (it ran before you posted)
-- A price older than FRESH_HOURS gets its age after it ("~5h"): scan again to be sure. Hovering the row explains it.
-- The header reads "AH Price". Auctions someone has bid on keep Blizzard's bid (that's money); sold ones keep theirs.
--
-- The items you have up are remembered (ns.Realm().listed) so every full and quick scan records their price even if
-- nothing else tracks them (see ns.ShouldRecord and ns.ScanList).
--
-- Blizzard's lists refill every row on each scroll or refresh and hand out cells from pools shared by every list, so
-- the price hangs on the row (never on a cell) at an offset measured from the row's current Bid cell; rows are redone
-- the frame after Blizzard fills one (ScrollBox OnInitializedFrame) and every TICK. Hiding the Bid cell's own amount
-- is safe: Blizzard's Populate shows or hides it again whenever it fills the cell.
local _, ns = ...
local log = ns.Logger("AHPrice")

local TICK = 0.25
local KEEP_LISTED = 3 * 86400   -- an item not seen on your Auctions tab for this long is forgotten (auctions last 48 h)
local HEADER = "AH Price"
local RED, GREEN, GRAY, DIM = "|cffff5555", "|cff55ff55", "|cff888888", "|cff9d9d9d"

local driver, list
local dirty = false
local bidRight            -- the Bid column's right edge, from the row's right (all rows share it)
local hiddenCells = {}    -- [cell] = true: Bid cells whose amount we hid
local warnedNoCell, warnedRegister = false, false

local function On() return ns.db and ns.db.settings.ahPrice end

---------------------------------------------------------------------------
-- Your listed items
---------------------------------------------------------------------------
function ns.IsListed(itemID)
    local listed = ns.db and ns.Realm().listed
    return listed and listed[itemID] ~= nil
end

local function IsSold(a) return a.status == (Enum and Enum.AuctionStatus and Enum.AuctionStatus.Sold or 1) end

local function RememberListed()
    if not (C_AuctionHouse.GetNumOwnedAuctions and C_AuctionHouse.GetOwnedAuctionInfo) then return end
    local realm = ns.Realm()
    realm.listed = realm.listed or {}
    local listed, now, added = realm.listed, time(), 0
    for i = 1, C_AuctionHouse.GetNumOwnedAuctions() do
        local a = C_AuctionHouse.GetOwnedAuctionInfo(i)
        local id = a and not IsSold(a) and a.itemKey and a.itemKey.itemID
        if id then
            if not listed[id] then added = added + 1 end
            listed[id] = now
        end
    end
    local dropped = 0
    for id, at in pairs(listed) do
        if now - at > KEEP_LISTED then listed[id], dropped = nil, dropped + 1 end
    end
    if added + dropped > 0 then
        if ns.InvalidateWatch then ns.InvalidateWatch() end
        log.info("Items you have on the AH: %d new, %d forgotten, %d now (their prices are recorded by every scan)",
            added, dropped, ns.CountKeys(listed))
    end
end

---------------------------------------------------------------------------
-- The AH price
---------------------------------------------------------------------------
local function AgeText(seconds)
    if seconds < 3600 then return ("%d min"):format(math.max(1, math.floor(seconds / 60))) end
    return ("%d h"):format(math.floor(seconds / 3600))
end

-- The cheapest unit price in the newest sample (0 = nothing listed), and when it was seen.
local function Market(itemID)
    local s = ns.Series(itemID)
    local n = s and #s.h or 0
    if n == 0 then return nil end
    local hour = s.h[n]
    -- Samples keep the hour; the scan that took it knows the minute.
    local seenAt = hour * 3600 + 1800
    local scans = ns.Realm().scans
    for i = #scans, 1, -1 do
        local t = scans[i][1]
        if math.floor(t / 3600) == hour then seenAt = t; break end
        if math.floor(t / 3600) < hour then break end
    end
    return s.p[n], math.min(seenAt, time()), s.q[n]
end

-- What a row shows, or nil to leave Blizzard's cell alone.
local function Info(d)
    if type(d) ~= "table" or IsSold(d) or d.bidder then return nil end
    local itemID = d.itemKey and d.itemKey.itemID
    if not itemID then return nil end
    local quantity = math.max(1, d.quantity or 1)
    local info = { itemID = itemID, quantity = quantity, yours = d.buyoutAmount and d.buyoutAmount / quantity }
    local unit, seenAt, listedQty = Market(itemID)
    if not unit then
        info.text, info.state = GRAY .. "no scan|r", "none"
        return info
    end
    info.unit, info.age, info.listedQty = unit, time() - seenAt, listedQty
    info.stale = info.age > (ns.FRESH_HOURS or 2) * 3600
    local age = info.stale and ("  " .. DIM .. "~" .. AgeText(info.age):gsub(" ", "") .. "|r") or ""
    if unit == 0 then
        info.text, info.state = GRAY .. "none listed|r" .. age, "unlisted"
        return info
    end
    if info.yours and unit < info.yours - 0.5 then info.state = "undercut"
    elseif info.yours and unit <= info.yours + 0.5 then info.state = "tied"
    else info.state = "cheapest" end
    local color = info.state == "undercut" and RED or GREEN
    info.text = color .. ns.Money(unit * quantity) .. "|r" .. age
    return info
end

---------------------------------------------------------------------------
-- The Bid column
---------------------------------------------------------------------------
local function RowCells(row)
    local cells = {}
    for _, cell in ipairs(type(row.cells) == "table" and row.cells or {}) do
        if type(cell) == "table" and cell.GetParent and cell:GetParent() == row then cells[#cells + 1] = cell end
    end
    if #cells == 0 then cells = { row:GetChildren() } end
    return cells
end

-- The row's Bid cell right now: the leftmost shown cell with an amount (Buyout is the other). Never kept: cells move.
local function BidCell(row)
    local best, bestLeft
    for _, cell in ipairs(RowCells(row)) do
        if cell.MoneyDisplay and cell:IsShown() then
            local left = cell:GetLeft()
            if left and (not bestLeft or left < bestLeft) then best, bestLeft = cell, left end
        end
    end
    return best
end

local function Measure(row)
    local cell = BidCell(row)
    local cellRight, rowRight = cell and cell:GetRight(), row:GetRight()
    if cellRight and rowRight then bidRight = cellRight - rowRight end
    return cell
end

local function Label(row)
    local fs = row.tidesAHPrice
    if not fs then
        fs = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        fs:SetJustifyH("RIGHT")
        row.tidesAHPrice = fs
    end
    return fs
end

local function Clear(row)
    row.tidesAHInfo = nil
    if row.tidesAHPrice then row.tidesAHPrice:Hide() end
end

local function RestoreCells()
    for cell in pairs(hiddenCells) do
        if cell.rowData and cell.rowData.bidAmount and not IsSold(cell.rowData) and cell.MoneyDisplay then cell.MoneyDisplay:Show() end
    end
    wipe(hiddenCells)
end

local function ShowRow(row)
    local d = row.rowData or (row.GetRowData and row:GetRowData())
    local info = On() and Info(d)
    if not info then return Clear(row) end
    local cell = Measure(row)
    if not bidRight then
        dirty = true
        return Clear(row)
    end
    if cell and cell.MoneyDisplay:IsShown() then
        cell.MoneyDisplay:Hide()
        hiddenCells[cell] = true
    end
    local fs = Label(row)
    fs:ClearAllPoints()
    fs:SetPoint("RIGHT", row, "RIGHT", bidRight - 4, 0)
    fs:SetText(info.text)
    fs:Show()
    row.tidesAHInfo = info
end

local function Header(on)
    local box = list and list.HeaderContainer
    if not box then return end
    for _, h in ipairs({ box:GetChildren() }) do
        local text = h.GetText and h:GetText()
        if text and h:IsShown() then
            if on and text ~= HEADER and text:lower():find("bid") then
                h.tidesHeader = text
                h:SetText(HEADER)
            elseif not on and text == HEADER and h.tidesHeader then
                h:SetText(h.tidesHeader)
            end
        end
    end
end

local function EachRow(fn)
    local box = list and list.ScrollBox
    if not box then return end
    if box.ForEachFrame then box:ForEachFrame(fn)
    elseif box.GetFrames then for _, row in ipairs(box:GetFrames()) do fn(row) end end
end

local function Update()
    dirty = false
    if not (list and list:IsVisible()) then return end
    Header(On())
    if not On() then
        EachRow(Clear)
        RestoreCells()
        return
    end
    local shown, withData = 0, 0
    EachRow(function(row)
        if row.rowData then withData = withData + 1 end
        ShowRow(row)
        if row.tidesAHInfo then shown = shown + 1 end
    end)
    if withData > 0 and not bidRight and not warnedNoCell then
        warnedNoCell = true
        log.warn("Auctions tab: no Bid cell found in the rows; AH prices can't show")
    end
end

---------------------------------------------------------------------------
-- Tooltip: hovering a row says where the price comes from
---------------------------------------------------------------------------
local function AddTooltip(tooltip, data)
    local owner = tooltip.GetOwner and tooltip:GetOwner()
    local info = owner and (owner.tidesAHInfo or (owner.GetParent and owner:GetParent() and owner:GetParent().tidesAHInfo))
    if not (info and On() and data and data.id == info.itemID) then return end
    local head = "|cff4fc3f7Auction Tides|r "
    if info.state == "none" then
        tooltip:AddLine(head .. "no AH price yet: scan the AH (/tides scan)", 0.8, 0.8, 0.8, true)
    elseif info.state == "unlisted" then
        tooltip:AddLine(head .. ("nobody was selling it at the scan %s ago (before you posted?)"):format(AgeText(info.age)), 0.8, 0.8, 0.8, true)
    else
        tooltip:AddLine(head .. ("AH price: %s each, the cheapest in the scan %s ago"):format(ns.Money(info.unit), AgeText(info.age)), 1, 1, 1)
        if info.quantity > 1 then
            tooltip:AddLine(("  %d of them at that price: %s"):format(info.quantity, ns.Money(info.unit * info.quantity)), 0.8, 0.8, 0.8)
        end
        if info.yours then
            if info.state == "undercut" then
                tooltip:AddLine(("  Undercut: you ask %s each, %s more"):format(ns.Money(info.yours), ns.Money(info.yours - info.unit)), 1, 0.35, 0.35)
            elseif info.state == "tied" then
                tooltip:AddLine(("  You're the cheapest at %s each (or tied with someone)"):format(ns.Money(info.yours)), 0.35, 1, 0.35)
            else
                tooltip:AddLine(("  You're the cheapest: you ask %s each"):format(ns.Money(info.yours)), 0.35, 1, 0.35)
            end
        end
    end
    if info.stale then tooltip:AddLine("  That price is old: scan again to be sure", 0.6, 0.6, 0.6) end
    tooltip:Show()
end

if TooltipDataProcessor and TooltipDataProcessor.AddTooltipPostCall and Enum and Enum.TooltipDataType then
    TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Item, function(tooltip, data)
        if tooltip == GameTooltip then ns.SafeCall("AHPriceTooltip", AddTooltip, tooltip, data) end
    end)
end

---------------------------------------------------------------------------
-- Scan your auctions: a quick scan of just the items you have up, to refresh the Bid column right now.
-- /tides auctions, or other addons' buttons through AuctionTidesAPI (VendorPrinter's AH panel: "Scan auctions").
-- Blizzard only knows your auctions after asking the server (the Auctions tab asks when you open it), so if nobody
-- has asked since the AH opened we ask first and wait for the answer, falling back to the remembered list.
---------------------------------------------------------------------------
local OWNED_WAIT = 3
local ownedFresh = false   -- the owned list has arrived since the AH opened
local asking = nil         -- token while we wait for our owned-auctions request

local function CurrentAuctionItems()
    local seen, items = {}, {}
    for i = 1, (C_AuctionHouse.GetNumOwnedAuctions and C_AuctionHouse.GetNumOwnedAuctions() or 0) do
        local a = C_AuctionHouse.GetOwnedAuctionInfo(i)
        local id = a and not IsSold(a) and a.itemKey and a.itemKey.itemID
        if id and not seen[id] then seen[id] = true; items[#items + 1] = id end
    end
    return items
end

local function RememberedItems()
    local items = {}
    for id in pairs(ns.Realm().listed or {}) do items[#items + 1] = id end
    table.sort(items)
    return items
end

-- After the scan: one chat line on where you stand, auction by auction (the same verdict as the Bid column).
local function Summary(stopped)
    if stopped then return end
    local under, top, none, names, more = 0, 0, 0, {}, false
    for i = 1, (C_AuctionHouse.GetNumOwnedAuctions and C_AuctionHouse.GetNumOwnedAuctions() or 0) do
        local auction = C_AuctionHouse.GetOwnedAuctionInfo(i)
        local info = Info(auction)
        if info then
            if info.state == "undercut" then
                under = under + 1
                local name = auction.itemLink or ns.ItemLink(info.itemID) or ns.ItemName(info.itemID) or ("item " .. info.itemID)
                if not tContains(names, name) then
                    if #names < 5 then names[#names + 1] = name else more = true end
                end
            elseif info.state == "tied" or info.state == "cheapest" then top = top + 1
            else none = none + 1 end
        end
    end
    log.info("Your auctions after the scan: %d undercut, %d cheapest or tied, %d without a price", under, top, none)
    if under > 0 then
        ns.Print("Your auctions: |cffff5555%d undercut|r (%s%s), %d cheapest. Red rows on the Auctions tab.", under,
            table.concat(names, ", "), more and ", ..." or "", top)
    elseif top > 0 then
        ns.Print("Your auctions: |cff55ff55none undercut|r, %d cheapest or tied.", top)
    end
    dirty = true
end

local function ScanItems(items, source)
    asking = nil
    if not ns.ahOpen then return log.info("Auctions scan dropped: the AH closed while asking for your auctions") end
    if ns.IsScanning() then
        log.info("Auctions scan dropped: another scan started while asking for your auctions (it covers them)")
        return ns.Fire("STATE")
    end
    log.info("Auctions scan: %d item(s) from %s", #items, source)
    if #items == 0 then
        ns.Print("You have no auctions up: nothing to scan.")
        ns.Fire("STATE")
        return
    end
    ns.StartQuickScan(true, items, "your auctions", Summary)
end

function ns.IsAuctionsScanning() return asking ~= nil or ns.QuickScanWhat() == "your auctions" end

function ns.StartAuctionsScan(manual)
    if asking then
        asking = nil
        log.info("Auctions scan stopped by you while asking for your auctions")
        ns.Print("Auctions scan stopped.")
        return ns.Fire("STATE")
    end
    local running = ns.QuickScanWhat()
    if running == "your auctions" then return ns.StopQuickScan("stopped by you") end   -- clicking again stops it
    local function refuse(reason, chat)
        log.info("Auctions scan not started: %s", reason)
        if manual and chat then ns.Print(chat) end
    end
    if not ns.ahOpen then return refuse("AH closed", "Open the Auction House first.") end
    if ns.IsFullScanning() then return refuse("full scan running", "A full scan is running: it covers your auctions too.") end
    if running then return refuse("quick scan running", "A quick scan is running: it covers your auctions too.") end
    if not (C_AuctionHouse.GetNumOwnedAuctions and C_AuctionHouse.GetOwnedAuctionInfo) then
        return ScanItems(RememberedItems(), "the remembered list (this client can't list your auctions)")
    end
    if ownedFresh or not C_AuctionHouse.QueryOwnedAuctions then
        RememberListed()
        return ScanItems(CurrentAuctionItems(), ownedFresh and "the Auctions tab" or "the client's list (no query API)")
    end
    -- Nobody asked for your auctions since the AH opened: ask, then scan what comes back.
    local token = {}
    asking = token
    log.info("Auctions scan: asking the server for your auctions first")
    C_AuctionHouse.QueryOwnedAuctions({})
    ns.After(OWNED_WAIT, "OwnedWait", function()
        if asking ~= token then return end
        log.warn("Auctions scan: no answer about your auctions within %ds, using the remembered list", OWNED_WAIT)
        ScanItems(RememberedItems(), "the remembered list (no answer)")
    end)
    ns.Fire("STATE")
end

ns.On("OWNED_AUCTIONS_UPDATED", function()
    ownedFresh = true
    if asking then
        RememberListed()
        ScanItems(CurrentAuctionItems(), "the server's answer")
    end
end)
ns.On("AUCTION_HOUSE_CLOSED", function()
    ownedFresh = false
    if asking then asking = nil; log.info("Auctions scan dropped: AH closed while asking for your auctions") end
end)

-- For other addons' buttons (VendorPrinter's AH panel). Versioned so callers can check what they get.
AuctionTidesAPI = AuctionTidesAPI or {}
AuctionTidesAPI.version = 1
function AuctionTidesAPI.ScanMyAuctions()
    log.info("Auctions scan requested by another addon")
    ns.SafeCall("ScanMyAuctions", ns.StartAuctionsScan, true)
end
-- Button text, whether it can be clicked, and a tooltip line.
function AuctionTidesAPI.MyAuctionsScanState()
    if asking then return "Stop (asking)", true, "Asking the server for your auctions. Click to stop." end
    if ns.QuickScanWhat() == "your auctions" then
        local done, total = ns.QuickScanProgress()
        return ("Stop %d/%d"):format(done, total), true, "Scanning the items you have up. Click to stop."
    end
    local tip = "Quick-scans just the items you have up (a few seconds, no cooldown), so the Auctions tab's AH Price column shows who undercuts you right now."
    if not ns.ahOpen then return "Scan auctions", false, tip end
    if ns.IsScanning() then return "Scan auctions", false, "Another Auction Tides scan is running: it covers your auctions too." end
    return "Scan auctions", true, tip
end

---------------------------------------------------------------------------
-- Setup
---------------------------------------------------------------------------
local function Hook()
    local box = list.ScrollBox
    local events = ScrollBoxListMixin and ScrollBoxListMixin.Event
    if not (box.RegisterCallback and events and events.OnInitializedFrame) then
        if not warnedRegister then
            warnedRegister = true
            log.warn("Auctions tab: can't follow the rows as they refill; AH prices catch up every %.2f s", TICK)
        end
        return
    end
    -- Our callback may run before Blizzard fills the row: just look again next frame.
    box:RegisterCallback(events.OnInitializedFrame, function(_, row) Clear(row); dirty = true end, driver)
    if events.OnReleasedFrame then box:RegisterCallback(events.OnReleasedFrame, function(_, row) Clear(row) end, driver) end
end

local function Setup(retry)
    if driver then return end
    local frame = AuctionHouseFrame and AuctionHouseFrame.AuctionsFrame
    list = frame and frame.AllAuctionsList
    if not (list and list.ScrollBox) then
        if retry then log.warn("The AH's All Auctions list wasn't found: no AH prices on the Auctions tab")
        else ns.After(0.5, "AHPriceSetup", function() Setup(true) end) end
        return
    end
    driver = CreateFrame("Frame", nil, list)
    driver:SetSize(1, 1)
    driver:SetPoint("TOPLEFT")
    Hook()
    local elapsed = 0
    driver:SetScript("OnUpdate", function(_, dt)
        elapsed = elapsed + dt
        if elapsed < TICK and not dirty then return end
        elapsed = 0
        ns.SafeCall("AHPriceRows", Update)
    end)
    driver:RegisterEvent("OWNED_AUCTIONS_UPDATED")
    driver:SetScript("OnEvent", function()
        ns.SafeCall("AHPriceListed", RememberListed)
        dirty = true
    end)
    log.info("AH prices on the Auctions tab ready")
end

ns.On("AUCTION_HOUSE_SHOW", function() ns.SafeCall("AHPriceSetup", Setup, false) end)
ns.Listen("DATA", function() dirty = true end)
ns.Listen("SETTINGS", function() dirty = true end)

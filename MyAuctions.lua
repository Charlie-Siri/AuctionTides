-- MyAuctions: on the AH's Auctions tab, each row's total (the quantity times the unit price it shows) and, under the AH
-- window, what everything you have up adds up to.
--
-- Blizzard's lists (Blizzard_AuctionHouseUI) keep each row's auction in row.rowData. In All Auctions the total goes at
-- the right end of the item column; in a commodity's list (one item picked on the left), in the empty column after
-- Quantity.
--
-- The lists reuse their frames: every scroll step or refresh empties all rows and fills them again, and the table cells
-- come from pools shared by every list, so a row often gets back a different cell than before. So the total hangs on
-- the row itself (never on a cell, which may be in another row by now), at an offset measured from the row's current
-- item cell, and it's redone the moment Blizzard fills or empties a row (the ScrollBox's OnInitializedFrame and
-- OnReleasedFrame), plus a check every TICK.
local _, ns = ...
local log = ns.Logger("MyAuctions")

local TICK = 0.25
local COMMODITY_RIGHT = -160   -- commodity list: the owners (90) and time left (60 + 10) columns sit right of the total
local LISTS = { "AllAuctionsList", "CommoditiesList" }

local EMPTY_WARN = 3           -- seconds the list may stay empty while you have auctions before that's worth a warning

local driver, totalText, emptySince, unmeasuredSince
local dirty = false
local itemColumnRight = {}   -- [listName] = the item column's right edge, from the row's right (all rows share it)
local loggedRows, warnedNoRows, warnedNoCell, warnedRegister = false, false, false, false

local function Status(d) return d.status == (Enum and Enum.AuctionStatus and Enum.AuctionStatus.Sold or 1) and "sold" or "up" end

-- quantity x the unit price; nil when there's nothing to multiply (one item, or no buyout).
local function RowTotal(d)
    local quantity = type(d.quantity) == "number" and d.quantity or 1
    local unit = d.unitPrice or d.buyoutAmount
    if quantity <= 1 or type(unit) ~= "number" then return nil end
    return unit * quantity
end

-- The row's item cell right now: the shown child with the "Sold" Prefix and the name Text. Never kept: cells move.
local function ItemCell(row)
    for _, cell in ipairs(type(row.cells) == "table" and row.cells or {}) do
        if type(cell) == "table" and cell.Prefix and cell.Text and cell:GetParent() == row and cell:IsShown() then return cell end
    end
    for _, child in ipairs({ row:GetChildren() }) do
        if child.Prefix and child.Text and child:IsShown() then return child end
    end
end

-- Where the item column ends, measured on a row that has its cells.
local function Measure(row, listName)
    if listName ~= "AllAuctionsList" then return end
    local cell = ItemCell(row)
    local cellRight, rowRight = cell and cell:GetRight(), row:GetRight()
    if cellRight and rowRight then itemColumnRight[listName] = cellRight - rowRight end
end

-- Hang the total on the row; false when there's nowhere to put it yet.
local function Place(fs, row, listName)
    fs:ClearAllPoints()
    if listName == "CommoditiesList" then
        fs:SetPoint("RIGHT", row, "RIGHT", COMMODITY_RIGHT, 0)
    elseif itemColumnRight[listName] then
        fs:SetPoint("RIGHT", row, "RIGHT", itemColumnRight[listName] - 6, 0)
    else
        return false
    end
    return true
end

local function Label(row)
    local fs = row.tidesTotal
    if not fs then
        fs = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        fs:SetJustifyH("RIGHT")
        row.tidesTotal = fs
    end
    return fs
end

-- Show one row's total. d is its auction (row.rowData, or what Blizzard is about to put there).
local function ShowRow(row, listName, d)
    local total = type(d) == "table" and RowTotal(d)
    if not total then
        if row.tidesTotal then row.tidesTotal:Hide() end
        return
    end
    local fs = Label(row)
    if not Place(fs, row, listName) then
        fs:Hide()
        dirty = true
        return
    end
    fs:SetText("= " .. ns.Money(total))
    fs:Show()
end

local function EachRow(scrollBox, fn)
    if scrollBox.ForEachFrame then
        scrollBox:ForEachFrame(fn)
    elseif scrollBox.GetFrames then
        for _, row in ipairs(scrollBox:GetFrames()) do fn(row) end
    end
end

local function RowData(row) return row.rowData or (row.GetRowData and row:GetRowData()) end

local function UpdateRows()
    dirty = false
    local frame = AuctionHouseFrame and AuctionHouseFrame.AuctionsFrame
    if not frame then return end
    local rows = 0
    for _, listName in ipairs(LISTS) do
        local list = frame[listName]
        if list and list.ScrollBox and list:IsVisible() then
            local withData = 0
            EachRow(list.ScrollBox, function(row)
                if RowData(row) then withData = withData + 1; Measure(row, listName) end
            end)
            local unmeasured = listName == "AllAuctionsList" and withData > 0 and not itemColumnRight[listName]
            if not unmeasured then
                unmeasuredSince = nil
            elseif not unmeasuredSince then
                unmeasuredSince = GetTime()   -- maybe the cells aren't laid out yet: the totals wait a moment
            elseif GetTime() - unmeasuredSince > 1 then
                -- Still no item cell to measure: put the totals mid-row rather than nowhere.
                itemColumnRight[listName] = -(list.ScrollBox:GetWidth() or 0) / 2
                if not warnedNoCell then
                    warnedNoCell = true
                    log.warn("Auctions tab: no item cell found in the %s rows; the totals sit mid-row", listName)
                end
            end
            EachRow(list.ScrollBox, function(row)
                local d = RowData(row)
                ShowRow(row, listName, d)
                if type(d) == "table" then
                    rows = rows + 1
                    if not loggedRows then
                        log.debug("Auctions tab %s row: item %s, quantity %s, buyout %s, unit %s, bid %s, %s -> total %s", listName,
                            tostring(d.itemKey and d.itemKey.itemID), tostring(d.quantity), tostring(d.buyoutAmount),
                            tostring(d.unitPrice), tostring(d.bidAmount), Status(d), tostring(RowTotal(d)))
                    end
                end
            end)
        end
    end
    if rows > 0 then loggedRows = true end
    -- The list fills a moment after the tab opens (the game fetches your auctions first): only an empty list that stays
    -- empty means the rows can't be read.
    local empty = rows == 0 and frame.AllAuctionsList and frame.AllAuctionsList:IsVisible()
        and C_AuctionHouse.GetNumOwnedAuctions and C_AuctionHouse.GetNumOwnedAuctions() > 0
    if not empty then
        emptySince = nil
    elseif not emptySince then
        emptySince = GetTime()
    elseif not warnedNoRows and GetTime() - emptySince > EMPTY_WARN then
        warnedNoRows = true
        log.warn("Auctions tab: you have auctions but no list rows with auction data were found; row totals can't show")
    end
end

-- Blizzard just filled a row with another auction. Our callback may run before its table builder has: the row's
-- auction is then still the old one (or none), so ask the list for the one it's about to show (getEntry(index),
-- just as Blizzard does).
local function OnRowFilled(list, listName, row, elementData)
    local d
    if type(elementData) == "number" and type(list.getEntry) == "function" then d = list.getEntry(elementData) end
    if type(d) ~= "table" then d = type(elementData) == "table" and elementData.itemKey and elementData or RowData(row) end
    ShowRow(row, listName, d)
    dirty = true   -- and look again next frame, once its cells are in place
end

local function HookList(list, listName)
    local box = list and list.ScrollBox
    if not box then
        log.debug("No %s list on this client", listName)
        return
    end
    local events = ScrollBoxListMixin and ScrollBoxListMixin.Event
    if not (box and box.RegisterCallback and events and events.OnInitializedFrame) then
        if not warnedRegister then
            warnedRegister = true
            log.warn("Auctions tab: can't follow the %s rows as they refill; totals catch up every %.2f s", listName, TICK)
        end
        return
    end
    box:RegisterCallback(events.OnInitializedFrame, function(_, row, elementData)
        ns.SafeCall("AuctionRowFilled", OnRowFilled, list, listName, row, elementData)
    end, driver)
    if events.OnReleasedFrame then
        box:RegisterCallback(events.OnReleasedFrame, function(_, row)
            if row and row.tidesTotal then row.tidesTotal:Hide() end
        end, driver)
    end
    log.debug("Following the %s rows", listName)
end

-- Everything you have up (and what sold), from the owned auctions list.
local function UpdateTotal()
    if not (totalText and C_AuctionHouse.GetNumOwnedAuctions and C_AuctionHouse.GetOwnedAuctionInfo) then return end
    local up, upValue, sold, soldValue, noBuyout = 0, 0, 0, 0, 0
    for i = 1, C_AuctionHouse.GetNumOwnedAuctions() do
        local a = C_AuctionHouse.GetOwnedAuctionInfo(i)
        if a then
            local value = (a.buyoutAmount or a.bidAmount or 0) * (a.quantity or 1)
            if not a.buyoutAmount then noBuyout = noBuyout + 1 end
            if Status(a) == "sold" then sold, soldValue = sold + 1, soldValue + value else up, upValue = up + 1, upValue + value end
        end
    end
    if up + sold == 0 then
        totalText:SetText("")
        return
    end
    local text = ("Your auctions: %d up, %s  |cff888888(%s after the AH cut)|r"):format(up, ns.Money(upValue), ns.Money(ns.AfterCut(upValue)))
    if sold > 0 then text = text .. ("  ·  %d sold: %s"):format(sold, ns.Money(soldValue)) end
    if noBuyout > 0 then text = text .. ("  |cff888888(%d bid only, at the bid)|r"):format(noBuyout) end
    totalText:SetText(text)
    -- Next to the addon buttons under the window if it fits, else on a line of its own below them.
    local fits = totalText:GetStringWidth() + (AHButtonRow and AHButtonRow.Width() or 0) + 16 <= AuctionHouseFrame:GetWidth()
    totalText:ClearAllPoints()
    totalText:SetPoint("TOPLEFT", AuctionHouseFrame, "BOTTOMLEFT", 6, fits and -8 or -32)
    log.debug("Auctions total: %d up worth %d, %d sold worth %d, %d bid only", up, upValue, sold, soldValue, noBuyout)
end

local function Setup(retry)
    if driver then return end
    local frame = AuctionHouseFrame and AuctionHouseFrame.AuctionsFrame
    if not frame then
        -- Blizzard_AuctionHouseUI loads when the AH first opens, maybe after this handler ran.
        if retry then log.warn("AuctionHouseFrame.AuctionsFrame not found: no totals on the Auctions tab")
        else ns.After(0.5, "MyAuctionsSetup", function() Setup(true) end) end
        return
    end
    -- A child of the Auctions tab: it only runs (and its line only shows) while that tab is open.
    driver = CreateFrame("Frame", nil, frame)
    driver:SetSize(1, 1)
    driver:SetPoint("TOPLEFT")
    totalText = driver:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    totalText:SetPoint("TOPLEFT", AuctionHouseFrame, "BOTTOMLEFT", 6, -8)
    totalText:SetJustifyH("LEFT")
    for _, listName in ipairs(LISTS) do HookList(frame[listName], listName) end
    local elapsed = 0
    driver:SetScript("OnUpdate", function(_, dt)
        elapsed = elapsed + dt
        if elapsed < TICK and not dirty then return end
        elapsed = 0
        ns.SafeCall("AuctionRows", UpdateRows)
    end)
    driver:SetScript("OnShow", function()
        log.debug("Auctions tab shown")
        ns.SafeCall("AuctionsTotal", UpdateTotal)
        ns.SafeCall("AuctionRows", UpdateRows)
    end)
    driver:RegisterEvent("OWNED_AUCTIONS_UPDATED")
    driver:SetScript("OnEvent", function()
        ns.SafeCall("AuctionsTotal", UpdateTotal)
        ns.SafeCall("AuctionRows", UpdateRows)
    end)
    log.info("Auctions tab totals ready")
end

ns.On("AUCTION_HOUSE_SHOW", function()
    loggedRows = false
    ns.SafeCall("MyAuctionsSetup", Setup, false)
end)

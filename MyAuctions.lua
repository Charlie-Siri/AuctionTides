-- MyAuctions: on the AH's Auctions tab, each row's total (the quantity times the unit price it shows) and, under the AH
-- window, what everything you have up adds up to.
--
-- Blizzard's lists (Blizzard_AuctionHouseUI) keep each row's auction in row.rowData. In All Auctions the total goes at
-- the right end of the item column (the cell with a "Sold" Prefix); in a commodity's list (one item picked on the left),
-- in the empty column after Quantity. The rows are read while the tab is open, so scrolling and re-sorting just work.
local _, ns = ...
local log = ns.Logger("MyAuctions")

local TICK = 0.25
local COMMODITY_RIGHT = -160   -- commodity list: the owners (90) and time left (60 + 10) columns sit right of the total

local driver, totalText
local loggedRows, warnedNoRows, warnedNoCell = false, false, false

local function Status(d) return d.status == (Enum and Enum.AuctionStatus and Enum.AuctionStatus.Sold or 1) and "sold" or "up" end

-- quantity x the unit price; nil when there's nothing to multiply (one item, or no buyout).
local function RowTotal(d)
    local quantity = type(d.quantity) == "number" and d.quantity or 1
    local unit = d.unitPrice or d.buyoutAmount
    if quantity <= 1 or type(unit) ~= "number" then return nil end
    return unit * quantity
end

local function ItemCell(row)
    if row.tidesItemCell == nil then
        row.tidesItemCell = false
        for _, child in ipairs({ row:GetChildren() }) do
            if child.Prefix and child.Text then row.tidesItemCell = child; break end
        end
    end
    return row.tidesItemCell or nil
end

local function Label(row, listName)
    local fs = row.tidesTotal
    if not fs then
        fs = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        fs:SetJustifyH("RIGHT")
        row.tidesTotal = fs
    end
    if row.tidesAnchored ~= listName then
        fs:ClearAllPoints()
        local cell = listName == "AllAuctionsList" and ItemCell(row)
        if cell then
            fs:SetPoint("RIGHT", cell, "RIGHT", -6, 0)
        elseif listName == "CommoditiesList" then
            fs:SetPoint("RIGHT", row, "RIGHT", COMMODITY_RIGHT, 0)
        else
            fs:SetPoint("RIGHT", row, "CENTER", 0, 0)
            if not warnedNoCell then
                warnedNoCell = true
                log.warn("Auctions tab: no item cell found in a %s row; the total sits mid-row", listName)
            end
        end
        row.tidesAnchored = listName
    end
    return fs
end

local function EachRow(scrollBox, fn)
    if scrollBox.ForEachFrame then
        scrollBox:ForEachFrame(fn)
    elseif scrollBox.GetFrames then
        for _, row in ipairs(scrollBox:GetFrames()) do fn(row) end
    end
end

local function UpdateRows()
    local frame = AuctionHouseFrame and AuctionHouseFrame.AuctionsFrame
    if not frame then return end
    local rows = 0
    for _, listName in ipairs({ "AllAuctionsList", "CommoditiesList" }) do
        local list = frame[listName]
        if list and list.ScrollBox and list:IsVisible() then
            EachRow(list.ScrollBox, function(row)
                local d = row.rowData or (row.GetRowData and row:GetRowData())
                local total = type(d) == "table" and RowTotal(d)
                if total or row.tidesTotal then
                    local fs = Label(row, listName)
                    fs:SetText(total and ("= " .. ns.Money(total)) or "")
                    fs:SetShown(total and true or false)
                end
                if type(d) == "table" then
                    rows = rows + 1
                    if not loggedRows then
                        log.debug("Auctions tab %s row: item %s, quantity %s, buyout %s, unit %s, bid %s, %s -> total %s", listName,
                            tostring(d.itemKey and d.itemKey.itemID), tostring(d.quantity), tostring(d.buyoutAmount),
                            tostring(d.unitPrice), tostring(d.bidAmount), Status(d), tostring(total))
                    end
                end
            end)
        end
    end
    if rows > 0 then loggedRows = true end
    if rows == 0 and not warnedNoRows and frame.AllAuctionsList and frame.AllAuctionsList:IsVisible()
        and C_AuctionHouse.GetNumOwnedAuctions and C_AuctionHouse.GetNumOwnedAuctions() > 0 then
        warnedNoRows = true
        log.warn("Auctions tab: you have auctions but no list rows with auction data were found; row totals can't show")
    end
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
    local elapsed = 0
    driver:SetScript("OnUpdate", function(_, dt)
        elapsed = elapsed + dt
        if elapsed < TICK then return end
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

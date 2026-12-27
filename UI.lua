-- UI: one window. Left: a list (Now / Reagents / Crafts / Patterns). Right: the selected item's or group's
-- day x time heatmap with its best times to buy and sell, or (Chart) the item's price over two weeks with its
-- trend line, and the verdict: will it go up again after you buy?
local _, ns = ...
local log = ns.Logger("UI")
local L = ns.L

local W, H = 860, 540
local LIST_W = 470
local ROW_H = 18
local TOP = -96
local CELL_W, CELL_H, LABEL_W = 46, 22, 34
local CHART_BUCKET = 4        -- hours per chart point (median of the samples in it)
local CHART_LEFT = 50         -- room for the price labels

local TABS = {
    { key = "now", label = L["Now"], tip = L["What to buy, sell and craft this hour, and what's coming up in the next 24 hours."] },
    { key = "reagents", label = L["Reagents"], tip = L["Gathered and farmed materials, and every reagent your recipes use."] },
    { key = "crafts", label = L["Crafts"], tip = L["What your recipes make: margin now, and when they sell best."] },
    { key = "patterns", label = L["Patterns"], tip = L["Day x time patterns pooled over whole groups (all Herbs, all your Alchemy crafts...)."] },
}
local HEADERS = {
    now = { L["Item"], L["Price"], L["vs usual"], L["Why / when"] },
    reagents = { L["Reagent"], L["Typical"], L["Now"], L["Cheapest time"] },
    crafts = { L["Craft"], L["Margin now"], L["Now"], L["Best time to sell"] },
    patterns = { L["Group"], L["Items"], L["Swing"], L["Cheapest time"] },
}
-- Column anchors inside a list row (x from the row's left edge).
local C1_RIGHT, C1_W = 300, 92
local C2_RIGHT, C2_W = 360, 56
local C3_LEFT, C3_W = 368, 82

local frame, scroll, content, statusText, emptyText, quickButton, fullButton, allCheck
local headers, tabButtons, rows = {}, {}, {}
local detail = {}
local chart = {}
local CreateChart
local selected = nil     -- { kind = "item", id = } | { kind = "group", key = }
local rowData = {}

local function Tab() return ns.db.settings.tab or "now" end

local function SimpleTooltip(owner, title, body)
    owner:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:AddLine(title)
        if body then GameTooltip:AddLine(body, 1, 1, 1, true) end
        GameTooltip:Show()
    end)
    owner:SetScript("OnLeave", function() GameTooltip:Hide() end)
end

local function Gray(text) return "|cff888888" .. text .. "|r" end

local function GroupName(key)
    local cat, group = key:match("^(%a+):(.*)$")
    return group, cat
end

---------------------------------------------------------------------------
-- Rows
---------------------------------------------------------------------------
local function CreateRow(i)
    local row = CreateFrame("Button", nil, content)
    row:SetHeight(ROW_H)
    row:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -(i - 1) * ROW_H)
    row:SetPoint("RIGHT", content, "RIGHT", 0, 0)
    row:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    local hl = row:CreateTexture(nil, "HIGHLIGHT")
    hl:SetAllPoints()
    hl:SetColorTexture(1, 1, 1, 0.08)
    row.sel = row:CreateTexture(nil, "BACKGROUND")
    row.sel:SetAllPoints()
    row.sel:SetColorTexture(0.3, 0.6, 1, 0.18)
    row.icon = row:CreateTexture(nil, "ARTWORK")
    row.icon:SetSize(ROW_H - 2, ROW_H - 2)
    row.icon:SetPoint("LEFT", 2, 0)
    row.name = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    row.name:SetPoint("LEFT", 22, 0)
    row.name:SetWidth(C1_RIGHT - C1_W - 26)
    row.name:SetJustifyH("LEFT")
    row.name:SetWordWrap(false)
    row.c1 = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    row.c1:SetPoint("RIGHT", row, "LEFT", C1_RIGHT, 0)
    row.c1:SetWidth(C1_W)
    row.c1:SetJustifyH("RIGHT")
    row.c2 = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    row.c2:SetPoint("RIGHT", row, "LEFT", C2_RIGHT, 0)
    row.c2:SetWidth(C2_W)
    row.c2:SetJustifyH("RIGHT")
    row.c3 = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    row.c3:SetPoint("LEFT", row, "LEFT", C3_LEFT, 0)
    row.c3:SetWidth(C3_W)
    row.c3:SetJustifyH("LEFT")
    row.c3:SetWordWrap(false)
    row.header = row:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    row.header:SetPoint("LEFT", 4, 0)
    row.toggle = row:CreateTexture(nil, "ARTWORK")
    row.toggle:SetSize(14, 14)
    row.toggle:SetPoint("LEFT", 3, 0)

    row:SetScript("OnClick", function(self, button)
        local d = self.data
        if not d then return end
        if d.collapseKey then return ns.ToggleSection(d.collapseKey, button == "RightButton") end
        if d.action then return d.action() end
        if d.header or button ~= "LeftButton" then return end
        if d.itemID and IsModifiedClick and IsModifiedClick("CHATLINK") and ChatEdit_InsertLink then
            ChatEdit_InsertLink(ns.ItemLink(d.itemID))
            return
        end
        selected = d.itemID and { kind = "item", id = d.itemID } or { kind = "group", key = d.groupKey }
        log.debug("Selected %s", d.itemID and ns.ItemLabel(d.itemID) or tostring(d.groupKey))
        ns.Refresh()
    end)
    row:SetScript("OnEnter", function(self)
        local d = self.data
        if not d then return end
        if d.itemID then
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:SetItemByID(d.itemID)
            if d.tip then GameTooltip:AddLine(d.tip, 0.8, 0.8, 0.8, true) end
            GameTooltip:Show()
        elseif d.tip or d.collapseKey then
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:AddLine(d.header or d.name)
            if d.tip then GameTooltip:AddLine(d.tip, 1, 1, 1, true) end
            if d.collapseKey then
                GameTooltip:AddLine(d.folded and L["Click to open this section. Right-click: every section in this tab."]
                    or L["Click to fold this section. Right-click: every section in this tab."], 0.5, 0.8, 1, true)
            end
            GameTooltip:Show()
        end
    end)
    row:SetScript("OnLeave", function() GameTooltip:Hide() end)
    rows[i] = row
    return row
end

local function DrawRows()
    for i, d in ipairs(rowData) do
        local row = rows[i] or CreateRow(i)
        row.data = d
        row.name:SetWidth(d.wide and (LIST_W - 30) or (C1_RIGHT - C1_W - 26))
        row.header:ClearAllPoints()
        row.header:SetPoint("LEFT", d.collapseKey and 20 or 4, 0)
        if d.collapseKey then
            row.toggle:SetTexture(d.folded and "Interface\\Buttons\\UI-PlusButton-Up" or "Interface\\Buttons\\UI-MinusButton-Up")
            row.toggle:Show()
        else
            row.toggle:Hide()
        end
        if d.header then
            row.header:SetText(d.header)
            row.header:Show()
            row.icon:Hide()
            row.name:SetText(""); row.c1:SetText(""); row.c2:SetText(""); row.c3:SetText("")
            row.sel:Hide()
        else
            row.header:Hide()
            local icon = d.itemID and ns.ItemIcon(d.itemID)
            if icon then row.icon:SetTexture(icon); row.icon:Show() else row.icon:Hide() end
            row.name:SetText(d.name or (d.itemID and ns.ItemLink(d.itemID)) or "?")
            row.c1:SetText(d.c1 or ""); row.c2:SetText(d.c2 or ""); row.c3:SetText(d.c3 or "")
            local isSel = selected and ((d.itemID and selected.id == d.itemID) or (d.groupKey and selected.key == d.groupKey))
            if isSel then row.sel:Show() else row.sel:Hide() end
        end
        row:Show()
    end
    for i = #rowData + 1, #rows do rows[i]:Hide(); rows[i].data = nil end
    content:SetHeight(math.max(#rowData * ROW_H, 1))
    -- The row under the mouse may hold another line now (a section folded, a tab changed): redo its tooltip.
    local owner = GameTooltip:IsShown() and GameTooltip:GetOwner()
    for _, row in ipairs(rows) do
        if owner == row then
            GameTooltip:Hide()
            if row.data and row:IsShown() then row:GetScript("OnEnter")(row) end
        end
    end
end

---------------------------------------------------------------------------
-- Building each tab's rows
---------------------------------------------------------------------------
local function SortByName(list)
    table.sort(list, function(a, b)
        local na, nb = ns.ItemName(a) or "~", ns.ItemName(b) or "~"
        if na ~= nb then return na < nb end
        return a < b
    end)
end

-- Column sort: rows carry their sort values (s1..s3 for the three number columns); the name sorts by item name.
function ns.SortState(tab)
    local sorts = ns.db.settings.sorts
    sorts[tab] = sorts[tab] or {}
    return sorts[tab]
end
local function Plain(text)
    if type(text) ~= "string" then return nil end
    text = text:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""):gsub("|H.-|h%[?(.-)%]?|h", "%1"):gsub("^%s+", ""):lower()
    return text ~= "" and text or nil
end
local SORT_GETTERS = {
    col1 = function(d) return d.itemID and ns.ItemName(d.itemID) and ns.ItemName(d.itemID):lower() or Plain(d.name) end,
    col2 = function(d) return d.s1 end,
    col3 = function(d) return d.s2 end,
    col4 = function(d) if d.s3 ~= nil then return d.s3 end return Plain(d.c3) end,
}
-- Sorts one section's rows in place by the tab's column sort (no sort: the order they were built in).
local function SortSection(list)
    return ns.SortRows(list, ns.SortState(Tab()), SORT_GETTERS)
end

-- A section header that folds and unfolds on click (remembered per tab). Returns true when its rows should be shown.
local function SectionHeader(key, text, tip)
    local full = Tab() .. ":" .. key
    local folded = ns.db.settings.collapsed[full] == true
    rowData[#rowData + 1] = { header = text, tip = tip, collapseKey = full, folded = folded }
    return not folded
end

-- Fold or unfold one section, or (all) every section on this tab the same way.
function ns.ToggleSection(key, all)
    local c = ns.db.settings.collapsed
    local fold = not c[key]
    if all then
        for _, d in ipairs(rowData) do if d.collapseKey then c[d.collapseKey] = fold or nil end end
    else
        c[key] = fold or nil
    end
    log.info("%s %s", fold and "Folded" or "Opened", all and ("every section on " .. Tab()) or key)
    ns.Refresh()
end

local function AgeText(seconds)
    local h = seconds / 3600
    if h < 1 then return (L["%d min"]):format(math.max(1, math.floor(seconds / 60))) end
    if h < 48 then return ("%d h"):format(math.floor(h)) end
    return (L["%d days"]):format(math.floor(h / 24))
end

local function CellPct(cell, pct, goodWhenNegative)
    if not cell then return Gray(L["not enough data"]) end
    return ("%s %s"):format(ns.CellLabel(cell), ns.Pct(pct, goodWhenNegative))
end

local function BuildNow()
    local now = ns.NowActions()
    -- Buy now, Cheap but wait and Selling high only use prices from the last few hours: say so when there are none.
    local last = ns.LastPriceScan()
    local age = last and time() - last[1]
    local stale = not age or age > ns.FRESH_HOURS * 3600
    if stale then
        rowData[#rowData + 1] = { wide = true,
            name = "|cffffd040" .. (age and (L["Prices are %s old: click to scan for what to buy now."]):format(AgeText(age))
                or L["No scan yet: click to scan for what to buy now."]) .. "|r",
            tip = (L["Buy now, Cheap but wait and Selling high only use prices from the last %d hours. "]):format(ns.FRESH_HOURS)
                .. (last and (L["Your newest scan: %s. "]):format(ns.DayText(last[1], "%H:%M")) or "")
                .. L["Click for a quick scan (your tracked items, a few seconds) while the Auction House is open, or pick a scan when it asks as you open the AH."],
            action = function() ns.StartQuickScan(true) end }
    end
    local staleEmpty = stale and L["nothing yet: no fresh prices (scan at the AH)"] or nil
    local function section(key, title, entries, tip, fill, opts)
        opts = opts or {}
        if not SectionHeader(key, ("%s (%d)"):format(title, #entries), tip) then return end
        if #entries == 0 then
            rowData[#rowData + 1] = { name = Gray("  " .. (opts.empty or L["nothing right now"])), wide = true }
        end
        local list = {}
        for _, e in ipairs(entries) do
            local d = { itemID = e.itemID }
            fill(d, e)
            list[#list + 1] = d
        end
        for _, d in ipairs(SortSection(list)) do rowData[#rowData + 1] = d end
        for _, extra in ipairs(opts.after or {}) do rowData[#rowData + 1] = extra end
    end
    local SIGNAL = { rebound = "|cff40ff40", unproven = "|cffffd040", falling = "|cffff6060", dropping = "|cffff6060",
        rising = "|cffffd040", fallsback = "|cff40ff40" }
    local function Signal(a, fallback)
        if a.short then return (SIGNAL[a.signal] or "") .. a.short .. "|r" end
        return fallback
    end
    -- What you have (bags and bank): sell now, or when.
    local yours = ns.SellList()
    local function fillYours(d, e)
        local a = e.a
        d.name = ns.ItemLink(e.itemID) .. Gray(" x" .. e.have)
        d.c1 = a.unlisted and not a.price and Gray(L["none listed"]) or ns.Money(e.price)
        -- Bought or crafted: % vs what you paid (after the AH cut). Otherwise: % vs usual.
        if e.basis then d.c2 = ns.Pct(e.profitPct, false)
        else d.c2 = (a.dev or a.nowPct) and ns.Pct(a.dev or a.nowPct, false) or "" end
        d.s1 = not (a.unlisted and not a.price) and e.price or nil
        d.s2 = e.basis and e.profitPct or a.dev or a.nowPct
        d.c3 = (e.color or "") .. e.why .. (e.color and "|r" or "")
        local tip = { (L["You have %s."]):format(ns.HaveText(e)) }
        for _, line in ipairs(e.tip) do tip[#tip + 1] = line end
        tip[#tip + 1] = (L["Selling all %d now: about %s after the 5%% AH cut."]):format(e.have, ns.Money(e.total))
        if a.trend then tip[#tip + 1] = Gray(ns.TrendText(a.trend) .. ".") end
        d.tip = table.concat(tip, "\n")
    end
    local bankNote = ns.BankSeen() and (L[" Bank as of your last visit, %s."]):format(ns.DayText(ns.BankSeen(), L["%d %b"] .. " %H:%M"))
        or L[" Open your bank once so what's in it counts too."]
    local hidden = {}
    if yours.noData > 0 then hidden[#hidden + 1] = (L["%d without a recent price (a full scan records them)"]):format(yours.noData) end
    if yours.vendor > 0 then hidden[#hidden + 1] = (L["%d the vendor pays more for"]):format(yours.vendor) end
    if #yours.under > 0 then
        local names = {}
        for i = 1, math.min(3, #yours.under) do names[i] = ns.ItemName(yours.under[i].itemID) or (L["item %d"]):format(yours.under[i].itemID) end
        hidden[#hidden + 1] = (L["%d under what you paid (%s%s)"]):format(#yours.under, table.concat(names, ", "),
            #yours.under > 3 and ", ..." or "")
    end
    local after = #hidden > 0 and { { name = Gray((L["  Not listed: %s"]):format(table.concat(hidden, ", "))), wide = true } } or nil
    section("yours", L["|cff40ff40Time to sell: yours|r"], yours.now, L["Tradable items in your bags and bank worth selling now. Items you bought on the AH or crafted: when selling now beats what you paid, after the 5% AH cut (the % column is the profit). Looted or gathered items (nothing paid): above usual, nobody else selling, the market falling, or no better time this week. Price = now, each; Gray x20 = how many you have."] .. bankNote, fillYours, { after = after })
    if #yours.later > 0 then
        section("later", L["|cff80c0ffYours: sell later|r"], yours.later, L["Items you bought or crafted that sell for less than you paid right now, but should beat it later this week; and looted or gathered items that should sell for at least 3% more later this week (after the AH cut). Come back then."], fillYours)
    end
    section("buy", L["|cff40ff40Buy now|r"], now.buy, L["Fresh prices clearly below where the item's trend says they should be (or its usual cheapest hour). Green \"rebounds\": earlier dips like this went up again, or the trend is rising. Yellow \"unproven\": no record yet."],
        function(d, e)
            local a = e.a
            local price = a.price or a.expected
            d.c1 = ns.Money(price)
            d.c2 = ns.Pct(a.dev or a.nowPct, true)
            d.s1, d.s2 = price, a.dev or a.nowPct
            local tip = { (L["Buy: %s."]):format(a.reason) }
            if a.evidence then tip[#tip + 1] = a.evidence:gsub("^%l", string.upper) .. "." end
            -- When to come back and sell: the best slot within a week, after the dip has had time to recover.
            local plan, hold = ns.BuySellPlan(a)
            local gain = plan and price and ns.AfterCut(plan.price) - price
            if gain and gain > 0 then
                d.c3 = (SIGNAL[a.signal] or "") .. (L["sell %s"]):format(ns.CellLabel(plan.cell)) .. "|r"
                d.s3 = plan.hours   -- soonest sale first
                tip[#tip + 1] = (L["Come back to sell: %s, %s. Expected about %s (%s vs today), %s each after the AH cut."]):format(
                    ns.CellLabel(plan.cell, true), ns.InText(plan.hours), ns.Money(plan.price), ns.Pct(plan.price / price - 1, false),
                    ns.Money(gain))
                if a.r.dips.recoverHours then
                    tip[#tip + 1] = Gray((L["Earlier dips took about %s to recover."]):format(ns.HoursText(math.floor(a.r.dips.recoverHours + 0.5))))
                end
            elseif plan then
                d.c3 = Gray(L["to use, not resell"])
                tip[#tip + 1] = (L["No time in the next week is expected to beat today's price after the 5%% AH cut: buy it to use, not to resell (best: %s, ~%s)."]):format(
                    ns.CellLabel(plan.cell, true), ns.Money(plan.price))
            else
                d.c3 = Signal(a, a.seasonal and L["usual low time"] or L["below usual"])
                tip[#tip + 1] = Gray(L["No day/time pattern yet, so no sell time to suggest."])
            end
            d.tip = table.concat(tip, "\n")
        end, { empty = staleEmpty })
    section("wait", L["|cffff6060Cheap, but wait|r"], now.wait, L["Below usual, but the price is falling (or earlier dips like this kept going): it will likely be cheaper later. Not a buy yet."],
        function(d, e)
            local a = e.a
            d.c1 = ns.Money(a.price or a.expected)
            d.c2 = Gray(("%+.0f%%"):format((a.dev or a.nowPct or 0) * 100))   -- cheap, but not good news
            d.s1, d.s2 = a.price or a.expected, a.dev or a.nowPct
            d.c3 = Signal(a, L["falling"])
            d.tip = (L["Wait: %s, but %s."]):format(a.reason, a.evidence or "")
        end, { empty = staleEmpty })
    section("sell", L["|cffffd040Selling high|r"], now.sell, L["Tracked items with fresh prices clearly above usual, nobody selling, or the hour it usually sells highest, whether you have any or not (craft them, or farm them)."],
        function(d, e)
            local a = e.a
            d.c1 = a.unlisted and Gray(L["none listed"]) or ns.Money(a.price or a.expected)
            d.c2 = a.unlisted and "" or ns.Pct(a.dev or a.nowPct, false)
            d.s1 = not a.unlisted and (a.price or a.expected) or nil
            d.s2 = not a.unlisted and (a.dev or a.nowPct) or nil
            d.c3 = a.unlisted and L["no competition"] or Signal(a, a.seasonal and L["usual high time"] or L["above usual"])
            d.tip = (L["Sell: %s"]):format(a.reason) .. (a.evidence and (".\n" .. a.evidence:gsub("^%l", string.upper) .. ".") or "")
        end, { empty = staleEmpty })
    section("craft", L["|cff80c0ffCraft and sell now|r"], now.craft, L["Your recipes whose sale (after the 5% AH cut) beats the reagent cost right now."],
        function(d, e)
            d.c1 = ns.Money(e.m.marginNow)
            d.c2 = e.m.cost and e.m.cost > 0 and ns.Pct(e.m.marginNow / e.m.cost, false) or ""
            d.s1, d.s2 = e.m.marginNow, e.m.cost and e.m.cost > 0 and e.m.marginNow / e.m.cost or nil
            d.c3 = e.a and e.a.sellCell and (L["best %s"]):format(ns.CellLabel(e.a.sellCell)) or ""
            d.tip = (L["Margin per craft now; reagents %s, sale %s."]):format(ns.Money(e.m.cost), ns.Money(e.m.saleNow))
        end)
    section("soon", L["Coming up (24 h)"], now.soon, L["Items whose usual cheapest / most expensive time starts within a day."],
        function(d, e)
            d.c1 = ns.Money(e.a.r.typical * (1 + e.pct))
            d.c2 = ns.Pct(e.pct, e.kind == "buy")
            d.s1, d.s2, d.s3 = e.a.r.typical * (1 + e.pct), e.pct, e.hours
            d.c3 = (e.kind == "buy" and L["|cff40ff40buy|r in %dh"] or L["|cffffd040sell|r in %dh"]):format(e.hours)
            d.tip = (e.kind == "buy" and L["Usually cheapest: %s (%s)."] or L["Usually most expensive: %s (%s)."]):format(ns.CellLabel(e.cell, true),
                ns.Pct(e.pct, e.kind == "buy"))
        end)
end

local function BuildItems(category)
    local items = ns.ListItems(category)
    local groups, order = {}, {}
    for _, id in ipairs(items) do
        local _, group = ns.Category(id)
        if not groups[group] then groups[group] = {}; order[#order + 1] = group end
        table.insert(groups[group], id)
    end
    table.sort(order)
    for _, group in ipairs(order) do
        local list = groups[group]
        SortByName(list)
        local open = SectionHeader(group, ("%s (%d)"):format(L[group], #list))
        local section = {}
        for _, id in ipairs(open and list or {}) do
            local a = ns.Advice(id)
            local d = { itemID = id }
            if not a or not a.r.typical then
                d.c1 = Gray(a and L["never listed"] or L["no data yet"])
            elseif category == "reagent" then
                d.c1 = ns.Money(a.r.typical)
                d.c2 = a.price and ns.Pct(a.dev, true) or (a.unlisted and Gray(L["none"]) or Gray("-"))
                d.c3 = CellPct(a.buyCell, a.buyPct, true)
                d.s1, d.s2, d.s3 = a.r.typical, a.price and a.dev or nil, a.buyCell and a.buyPct or nil
            else
                local m = ns.CraftMargin(id)
                d.c1 = m and m.marginNow and ns.Money(m.marginNow) or Gray(m and L["missing prices"] or "-")
                d.c2 = a.price and ns.Pct(a.dev, false) or (a.unlisted and Gray(L["none"]) or Gray("-"))
                d.c3 = CellPct(a.sellCell, a.sellPct, false)
                d.s1, d.s2, d.s3 = m and m.marginNow, a.price and a.dev or nil, a.sellCell and a.sellPct or nil
            end
            section[#section + 1] = d
        end
        for _, d in ipairs(SortSection(section)) do rowData[#rowData + 1] = d end
    end
end

local function GroupSummary(cells)
    local minE, minC, maxE, n = nil, nil, nil, 0
    for c = 1, ns.CELLS do
        local cell = cells[c]
        if cell and cell.n >= 3 then
            n = n + cell.n
            if not minE or cell.m < minE then minE, minC = cell.m, c end
            if not maxE or cell.m > maxE then maxE = cell.m end
        end
    end
    return minC, minE and math.exp(minE) - 1, minE and (math.exp(maxE) - math.exp(minE)), n
end

local function BuildPatterns()
    local counts = {}
    for id in pairs(ns.Realm().series) do
        local cat, group = ns.Category(id)
        local key = cat .. ":" .. group
        counts[key] = (counts[key] or 0) + 1
        counts[cat] = (counts[cat] or 0) + 1
    end
    for _, cat in ipairs({ "reagent", "craft" }) do
        if SectionHeader(cat, cat == "reagent" and L["Reagents"] or L["Crafts"]) then
        local cells = ns.CategoryPattern(cat)
        local key = "all:" .. cat
        local minC, minPct, swing = GroupSummary(cells or {})
        rowData[#rowData + 1] = { groupKey = key, name = "|cffffffff" .. (cat == "reagent" and L["All reagents"] or L["All crafts"]) .. "|r",
            c1 = tostring(counts[cat] or 0), c2 = swing and ("%.0f%%"):format(swing * 100) or Gray("-"), c3 = CellPct(minC, minPct, true),
            tip = L["Every item of this kind pooled together: the most data, the broadest pattern."] }
        local section = {}
        for _, gkey in ipairs(ns.GroupKeys()) do
            local group, gcat = GroupName(gkey)
            if gcat == cat then
                local gcells = ns.GroupPatternByKey(gkey)
                local gminC, gminPct, gswing = GroupSummary(gcells or {})
                section[#section + 1] = { groupKey = gkey, name = "  " .. L[group], c1 = tostring(counts[gkey] or 0),
                    c2 = gswing and ("%.0f%%"):format(gswing * 100) or Gray("-"), c3 = CellPct(gminC, gminPct, true),
                    s1 = counts[gkey] or 0, s2 = gswing, s3 = gminC and gminPct or nil,
                    tip = L["Swing: how much prices move between the cheapest and most expensive time of the week."] }
            end
        end
        for _, d in ipairs(SortSection(section)) do rowData[#rowData + 1] = d end
        end
    end
end

---------------------------------------------------------------------------
-- Detail panel: heatmap + summary
---------------------------------------------------------------------------
local function PctColor(pct, faded)
    if pct == nil then return 0.25, 0.25, 0.25, 0.5 end
    local k = math.min(math.abs(pct) / 0.15, 1)
    local a = faded and 0.45 or 0.95
    if pct < 0 then return 0.15 + 0.05 * (1 - k), 0.25 + 0.5 * k, 0.15, a end   -- cheaper: green
    return 0.25 + 0.6 * k, 0.2, 0.15, a                                           -- pricier: red
end

local PATTERN_LEGEND = L["|cff40c040green|r cheaper than usual (buy)  ·  |cffd04040red|r pricier (sell)  ·  faded = from its group  ·  |cffffd933box|r = now"]
local TREND_COLOR = { falling = { 1, 0.35, 0.35 }, rising = { 0.3, 1, 0.3 }, flat = { 0.75, 0.75, 0.75 } }

local function View() return ns.db.settings.detailView or "chart" end

-- Short money for axis labels: 12.5g, 34s, 7c.
local function ShortMoney(c)
    if c >= 100000 then return ("%dg"):format(math.floor(c / 10000 + 0.5)) end
    if c >= 10000 then return ("%.1fg"):format(c / 10000) end
    if c >= 100 then return ("%ds"):format(math.floor(c / 100 + 0.5)) end
    return ("%dc"):format(math.floor(c + 0.5))
end

---------------------------------------------------------------------------
-- Chart: price over two weeks, trend line, typical price
---------------------------------------------------------------------------
CreateChart = function(p, top)
    local f = CreateFrame("Frame", nil, p)
    f:SetPoint("TOPLEFT", p, "TOPLEFT", 8, top)
    f:SetPoint("RIGHT", p, "RIGHT", -8, 0)
    f:SetHeight(7 * CELL_H + 12)
    chart.frame = f
    local plot = CreateFrame("Frame", nil, f)
    plot:SetPoint("TOPLEFT", f, "TOPLEFT", CHART_LEFT, -6)
    plot:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -4, 16)
    local bg = plot:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints()
    bg:SetColorTexture(0, 0, 0, 0.35)
    chart.plot = plot
    chart.canLine = plot.CreateLine ~= nil
    chart.grid, chart.yl, chart.xl = {}, {}, {}
    for i = 1, 3 do
        local g = plot:CreateTexture(nil, "BORDER")
        g:SetColorTexture(1, 1, 1, 0.07)
        g:SetHeight(1)
        g:SetPoint("LEFT"); g:SetPoint("RIGHT")
        chart.grid[i] = g
        local yl = f:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        yl:SetJustifyH("RIGHT")
        yl:SetWidth(CHART_LEFT - 4)
        chart.yl[i] = yl
        local xl = f:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        chart.xl[i] = xl
    end
    chart.xl[1]:SetPoint("TOPLEFT", plot, "BOTTOMLEFT", 0, -2)
    chart.xl[2]:SetPoint("TOP", plot, "BOTTOM", 0, -2)
    chart.xl[3]:SetPoint("TOPRIGHT", plot, "BOTTOMRIGHT", 0, -2)
    chart.empty = plot:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    chart.empty:SetPoint("CENTER")
    chart.empty:SetWidth(240)
    chart.nowDot = plot:CreateTexture(nil, "OVERLAY")
    chart.nowDot:SetSize(6, 6)
    chart.nowDot:SetColorTexture(1, 0.85, 0.2, 1)
    chart.lines, chart.dots = {}, {}
    chart.used, chart.dotsUsed = 0, 0

    -- Hover: the nearest point's time, price and supply.
    f:EnableMouse(true)
    f:SetScript("OnEnter", function(self) self.hover = true end)
    f:SetScript("OnLeave", function(self) self.hover = false; GameTooltip:Hide() end)
    f:SetScript("OnUpdate", function(self)
        if not self.hover or not chart.points or #chart.points == 0 then return end
        local x = GetCursorPosition() / self:GetEffectiveScale() - (plot:GetLeft() or 0)
        local best
        for _, pt in ipairs(chart.points) do
            if not best or math.abs(pt.x - x) < math.abs(best.x - x) then best = pt end
        end
        if best and best ~= self.shownPoint then
            self.shownPoint = best
            GameTooltip:SetOwner(self, "ANCHOR_CURSOR")
            GameTooltip:AddLine(ns.DayText(best.hour * 3600, L["%d %b"] .. ", %H:00"))
            GameTooltip:AddLine((L["Cheapest listing %s"]):format(ns.Money(best.price)), 1, 1, 1)
            if best.qty then GameTooltip:AddLine((L["%d listed"]):format(best.qty), 0.8, 0.8, 0.8) end
            if best.trend then GameTooltip:AddLine((L["Trend line %s"]):format(ns.Money(best.trend)), 0.8, 0.8, 0.8) end
            GameTooltip:Show()
        end
    end)
end

-- A straight segment between two plot points (x, y from the plot's bottom-left). Without Line objects on the
-- client, only the end point is marked with a dot.
local function Dot(x, y, r, g, b, size)
    chart.dotsUsed = chart.dotsUsed + 1
    local d = chart.dots[chart.dotsUsed]
    if not d then d = chart.plot:CreateTexture(nil, "ARTWORK"); chart.dots[chart.dotsUsed] = d end
    d:SetSize(size or 2, size or 2)
    d:SetColorTexture(r, g, b, 1)
    d:ClearAllPoints()
    d:SetPoint("CENTER", chart.plot, "BOTTOMLEFT", x, y)
    d:Show()
end

local function Segment(x1, y1, x2, y2, r, g, b, a, thick)
    if not chart.canLine then return Dot(x2, y2, r, g, b, 2) end
    chart.used = chart.used + 1
    local l = chart.lines[chart.used]
    if not l then l = chart.plot:CreateLine(nil, "ARTWORK"); chart.lines[chart.used] = l end
    l:SetColorTexture(r, g, b, a or 1)
    l:SetThickness(thick or 1.5)
    l:SetStartPoint("BOTTOMLEFT", chart.plot, x1, y1)
    l:SetEndPoint("BOTTOMLEFT", chart.plot, x2, y2)
    l:Show()
end

local function Dashed(x1, y1, x2, y2, r, g, b, a)
    local len = math.sqrt((x2 - x1) ^ 2 + (y2 - y1) ^ 2)
    local steps = math.max(1, math.floor(len / 8))
    for i = 0, steps - 1 do
        local t1, t2 = i / steps, (i + 0.5) / steps
        Segment(x1 + (x2 - x1) * t1, y1 + (y2 - y1) * t1, x1 + (x2 - x1) * t2, y1 + (y2 - y1) * t2, r, g, b, a, 1)
    end
end

local function ClearChart()
    for i = 1, chart.used do chart.lines[i]:Hide() end
    for i = 1, chart.dotsUsed do chart.dots[i]:Hide() end
    chart.used, chart.dotsUsed = 0, 0
    chart.points = nil
    chart.nowDot:Hide()
    chart.empty:SetText("")
    for i = 1, 3 do chart.yl[i]:SetText(""); chart.xl[i]:SetText("") end
end

-- Returns the legend text.
local function DrawChart(id, a)
    ClearChart()
    local s = ns.Series(id)
    local now = ns.HourNow()
    local from = now - ns.TREND_HOURS
    -- 4-hour points: the median of the cheapest-listing prices in each bucket.
    local buckets, order = {}, {}
    for i = 1, s and #s.h or 0 do
        if s.h[i] >= from and s.p[i] > 0 then
            local k = math.floor(s.h[i] / CHART_BUCKET)
            if not buckets[k] then buckets[k] = { prices = {}, qty = {} }; order[#order + 1] = k end
            table.insert(buckets[k].prices, s.p[i])
            table.insert(buckets[k].qty, s.q[i])
        end
    end
    table.sort(order)
    local pts = {}
    for _, k in ipairs(order) do
        local hour = k * CHART_BUCKET + CHART_BUCKET / 2
        pts[#pts + 1] = { hour = hour, price = ns.Median(buckets[k].prices), qty = math.floor(ns.Median(buckets[k].qty) + 0.5) }
    end
    if #pts < 2 then
        chart.empty:SetText(L["Not enough prices in the last two weeks for a chart yet. Each visit to the AH adds a point."])
        return L["Chart: the price over the last two weeks, with its trend line."]
    end
    local t, typical = a and a.trend, a and a.r.typical
    local x0 = math.max(from, pts[1].hour - CHART_BUCKET)
    local x1 = now + 1
    local lo, hi = math.huge, -math.huge
    local function Include(v) if v then lo = math.min(lo, v); hi = math.max(hi, v) end end
    for _, pt in ipairs(pts) do Include(pt.price) end
    Include(typical)
    local buys = {}
    for _, b in ipairs(ns.PurchasesOf(id) or {}) do
        local hour = b[1] / 3600
        if hour >= x0 and hour <= x1 then buys[#buys + 1] = { hour = hour, unit = b[2] }; Include(b[2]) end
    end
    if t then
        Include(ns.TrendPrice(t, math.max(x0, t.firstHour)))
        Include(ns.TrendPrice(t, x1))
    end
    if hi <= lo then lo, hi = lo * 0.95, hi * 1.05 end
    local pad = (hi - lo) * 0.08
    lo, hi = math.max(0, lo - pad), hi + pad
    local W, H = chart.plot:GetWidth(), chart.plot:GetHeight()
    local function X(hour) return (hour - x0) / (x1 - x0) * W end
    local function Y(price) return (price - lo) / (hi - lo) * H end

    for i, v in ipairs({ hi, (hi + lo) / 2, lo }) do
        local y = Y(v)
        chart.grid[i]:ClearAllPoints()
        chart.grid[i]:SetPoint("LEFT", chart.plot, "BOTTOMLEFT", 0, y)
        chart.grid[i]:SetPoint("RIGHT", chart.plot, "BOTTOMRIGHT", 0, y)
        chart.yl[i]:ClearAllPoints()
        chart.yl[i]:SetPoint("RIGHT", chart.plot, "BOTTOMLEFT", -4, y)
        chart.yl[i]:SetText(ShortMoney(v))
    end
    chart.xl[1]:SetText(ns.DayText(x0 * 3600, "%d"))
    chart.xl[2]:SetText(ns.DayText((x0 + x1) / 2 * 3600, "%d"))
    chart.xl[3]:SetText(L["now"])

    -- 2-week typical (dashed), trend line, then the price on top.
    if typical then Dashed(0, Y(typical), W, Y(typical), 0.6, 0.6, 0.6, 0.8) end
    local legend = { L["|cffe6e6e6white|r price"] }
    if t then
        local c = TREND_COLOR[t.state]
        local tFrom = math.max(x0, t.firstHour)
        Segment(X(tFrom), Y(ns.TrendPrice(t, tFrom)), X(x1), Y(ns.TrendPrice(t, x1)), c[1], c[2], c[3], 0.9, 2)
        legend[#legend + 1] = (L["%strend %+.0f%%/wk|r"]):format(t.state == "falling" and "|cffff6060" or t.state == "rising" and "|cff40ff40" or "|cffbfbfbf",
            t.perWeek * 100)
    else
        legend[#legend + 1] = Gray(L["no trend yet"])
    end
    if typical then legend[#legend + 1] = L["|cff999999dashes|r 2-week typical"] end
    for i, pt in ipairs(pts) do
        pt.x, pt.y = X(pt.hour), Y(pt.price)
        pt.trend = t and ns.TrendPrice(t, pt.hour) or nil
        if i > 1 then Segment(pts[i - 1].x, pts[i - 1].y, pt.x, pt.y, 0.9, 0.9, 0.9, 1, 1.5) end
    end
    for _, b in ipairs(buys) do Dot(X(b.hour), Y(b.unit), 0.25, 1, 0.25, 6) end
    if #buys > 0 then legend[#legend + 1] = L["|cff40ff40green|r your buys"] end
    local last = pts[#pts]
    chart.nowDot:ClearAllPoints()
    chart.nowDot:SetPoint("CENTER", chart.plot, "BOTTOMLEFT", last.x, last.y)
    chart.nowDot:Show()
    legend[#legend + 1] = L["|cffffd933dot|r latest"]
    chart.points = pts
    return table.concat(legend, "  ·  ")
end

local function CreateDetail(parent)
    local p = CreateFrame("Frame", nil, parent)
    p:SetPoint("TOPLEFT", parent, "TOPLEFT", LIST_W + 34, TOP + 20)
    p:SetPoint("BOTTOMRIGHT", parent, "BOTTOMRIGHT", -14, 34)
    detail.panel = p
    local bg = p:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints()
    bg:SetColorTexture(0, 0, 0, 0.25)

    detail.icon = p:CreateTexture(nil, "ARTWORK")
    detail.icon:SetSize(32, 32)
    detail.icon:SetPoint("TOPLEFT", 8, -8)
    detail.title = p:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    detail.title:SetPoint("TOPLEFT", 48, -8)
    detail.title:SetPoint("RIGHT", p, "RIGHT", -128, 0)

    -- Pattern (day x time heatmap) or Chart (price over two weeks with its trend), for items.
    detail.views = {}
    for i, v in ipairs({ { key = "pattern", label = L["Pattern"], tip = L["When it's usually cheap or expensive: day of the week x time of day."] },
        { key = "chart", label = L["Chart"], tip = L["Its price over the last two weeks, the trend line, and the 2-week typical price."] } }) do
        local b = CreateFrame("Button", nil, p, "UIPanelButtonTemplate")
        b:SetSize(58, 20)
        b:SetPoint("TOPRIGHT", p, "TOPRIGHT", -8 - (2 - i) * 60, -6)
        b:SetText(v.label)
        b.key = v.key
        b:SetScript("OnClick", function()
            ns.db.settings.detailView = v.key
            log.info("Detail view: %s", v.key)
            ns.Refresh()
        end)
        SimpleTooltip(b, v.label, v.tip)
        detail.views[i] = b
    end
    detail.title:SetJustifyH("LEFT")
    detail.title:SetWordWrap(false)
    detail.sub = p:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    detail.sub:SetPoint("TOPLEFT", 48, -28)
    detail.sub:SetPoint("RIGHT", p, "RIGHT", -8, 0)
    detail.sub:SetJustifyH("LEFT")
    detail.sub:SetWordWrap(false)
    detail.price = p:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    detail.price:SetPoint("TOPLEFT", 8, -48)
    detail.price:SetPoint("RIGHT", p, "RIGHT", -8, 0)
    detail.price:SetJustifyH("LEFT")

    local gridTop = -70
    detail.cols, detail.daysL, detail.cells = {}, {}, {}
    for b = 1, ns.BLOCKS do
        local t = p:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        t:SetPoint("BOTTOM", p, "TOPLEFT", 8 + LABEL_W + (b - 0.5) * CELL_W, gridTop - 12)
        t:SetText(ns.BlockLabel(b))
        detail.cols[b] = t
    end
    for d = 1, 7 do
        local t = p:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        t:SetPoint("LEFT", p, "TOPLEFT", 8, gridTop - 12 - (d - 0.5) * CELL_H)
        t:SetText(ns.DAYS[d])
        detail.daysL[d] = t
        for b = 1, ns.BLOCKS do
            local c = (d - 1) * ns.BLOCKS + b
            local cell = CreateFrame("Frame", nil, p)
            cell:SetSize(CELL_W - 2, CELL_H - 2)
            cell:SetPoint("TOPLEFT", p, "TOPLEFT", 8 + LABEL_W + (b - 1) * CELL_W + 1, gridTop - 12 - (d - 1) * CELL_H - 1)
            cell.tex = cell:CreateTexture(nil, "ARTWORK")
            cell.tex:SetAllPoints()
            cell.text = cell:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
            cell.text:SetPoint("CENTER")
            cell:EnableMouse(true)
            cell:SetScript("OnEnter", function(self)
                if not self.tip then return end
                GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
                for i, line in ipairs(self.tip) do
                    if i == 1 then GameTooltip:AddLine(line) else GameTooltip:AddLine(line, 1, 1, 1, true) end
                end
                GameTooltip:Show()
            end)
            cell:SetScript("OnLeave", function() GameTooltip:Hide() end)
            detail.cells[c] = cell
        end
    end
    -- Outline on the current time's cell.
    local outline = CreateFrame("Frame", nil, p)
    outline:SetSize(CELL_W, CELL_H)
    for _, edge in ipairs({ { "TOPLEFT", "TOPRIGHT", nil, 2 }, { "BOTTOMLEFT", "BOTTOMRIGHT", nil, 2 },
        { "TOPLEFT", "BOTTOMLEFT", 2, nil }, { "TOPRIGHT", "BOTTOMRIGHT", 2, nil } }) do
        local t = outline:CreateTexture(nil, "OVERLAY")
        t:SetColorTexture(1, 0.85, 0.2, 1)
        t:SetPoint(edge[1]); t:SetPoint(edge[2])
        if edge[3] then t:SetWidth(edge[3]) else t:SetHeight(edge[4]) end
    end
    detail.outline = outline

    CreateChart(p, gridTop)

    detail.legend = p:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    detail.legend:SetPoint("TOPLEFT", p, "TOPLEFT", 8, gridTop - 12 - 7 * CELL_H - 4)
    detail.legend:SetPoint("RIGHT", p, "RIGHT", -8, 0)
    detail.legend:SetJustifyH("LEFT")
    detail.legend:SetText(PATTERN_LEGEND)

    detail.body = p:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    detail.body:SetPoint("TOPLEFT", detail.legend, "BOTTOMLEFT", 0, -8)
    detail.body:SetPoint("RIGHT", p, "RIGHT", -8, 0)
    detail.body:SetJustifyH("LEFT")
    detail.body:SetJustifyV("TOP")
    detail.body:SetSpacing(2)
end

-- est[c] = log index or nil, n[c] = own samples, src[c] = "item"|"blend"|"group"|nil
local function DrawGrid(est, n, src, typical, qcell)
    local nowCell = ns.CellOf(ns.HourNow())
    for c = 1, ns.CELLS do
        local cell = detail.cells[c]
        local e = est[c]
        local pct = e and (math.exp(e) - 1) or nil
        cell.tex:SetColorTexture(PctColor(pct, src and src[c] == "group"))
        cell.text:SetText(pct and ("%+.0f"):format(pct * 100) or "")
        local tip = { ns.CellLabel(c, true) }
        if pct then
            tip[#tip + 1] = (L["Usually %s%.0f%% vs this item's usual price"]):format(pct >= 0 and "+" or "", pct * 100)
            if typical then tip[#tip + 1] = (L["Expected price: %s"]):format(ns.Money(typical * (1 + pct))) end
        else
            tip[#tip + 1] = L["No data for this time yet: scan the AH at this time of the week to fill it in."]
        end
        local own = n and n[c] or 0
        if src and src[c] == "group" then tip[#tip + 1] = L["No samples of its own here: the group's pattern."]
        elseif src and src[c] == "blend" then tip[#tip + 1] = (L["%d sample(s) of its own, blended with its group"]):format(own)
        elseif own > 0 then tip[#tip + 1] = (L["%d sample(s)"]):format(own) end
        if qcell and qcell[c] then
            tip[#tip + 1] = (L["Supply: %+.0f%% vs usual"]):format((math.exp(qcell[c].m) - 1) * 100)
        end
        cell.tip = tip
        if c == nowCell then
            detail.outline:ClearAllPoints()
            detail.outline:SetPoint("CENTER", cell, "CENTER")
            detail.outline:Show()
        end
    end
end

-- on: show the panel; view: "pattern" (heatmap) or "chart"; toggles: show the Pattern/Chart buttons (items only).
local function ShowDetail(on, view, toggles)
    for _, region in ipairs({ detail.icon, detail.title, detail.sub, detail.price, detail.legend, detail.body }) do
        if on then region:Show() else region:Hide() end
    end
    local grid = on and view ~= "chart"
    for _, t in ipairs(detail.cols) do if grid then t:Show() else t:Hide() end end
    for _, t in ipairs(detail.daysL) do if grid then t:Show() else t:Hide() end end
    for _, c in pairs(detail.cells) do if grid then c:Show() else c:Hide() end end
    if grid then detail.outline:Show() else detail.outline:Hide() end
    if on and view == "chart" then chart.frame:Show() else chart.frame:Hide() end
    for _, b in ipairs(detail.views) do
        if on and toggles then b:Show(); b:SetEnabled(b.key ~= view) else b:Hide() end
    end
end

local function DayBlockLine(a)
    local bestDay, worstDay, bestBlock, worstBlock
    for d = 1, 7 do
        local v = a.dayPct[d]
        if v and (not bestDay or v < a.dayPct[bestDay]) then bestDay = d end
        if v and (not worstDay or v > a.dayPct[worstDay]) then worstDay = d end
    end
    for b = 1, ns.BLOCKS do
        local v = a.blockPct[b]
        if v and (not bestBlock or v < a.blockPct[bestBlock]) then bestBlock = b end
        if v and (not worstBlock or v > a.blockPct[worstBlock]) then worstBlock = b end
    end
    if not bestDay then return nil end
    return (L["Cheapest day %s (%s), priciest %s (%s). Cheapest hours %s (%s), priciest %s (%s)."]):format(
        ns.DAY_NAMES[bestDay], ns.Pct(a.dayPct[bestDay], true), ns.DAY_NAMES[worstDay], ns.Pct(a.dayPct[worstDay], false),
        ns.BlockLabel(bestBlock), ns.Pct(a.blockPct[bestBlock], true), ns.BlockLabel(worstBlock), ns.Pct(a.blockPct[worstBlock], false))
end

local function DrawItem(id)
    local view = View()
    ShowDetail(true, view, true)
    local a = ns.Advice(id)
    local cat, group = ns.Category(id)
    detail.icon:SetTexture(ns.ItemIcon(id))
    detail.title:SetText(ns.ItemLink(id))
    if not a then
        detail.sub:SetText(("%s · %s"):format(L[group], cat == "reagent" and L["Reagent"] or L["Craft"]))
        detail.price:SetText(Gray(L["No price history yet."]))
        DrawGrid({}, nil, nil)
        detail.legend:SetText(view == "chart" and DrawChart(id, nil) or PATTERN_LEGEND)
        detail.body:SetText(L["Open the Auction House: Auction Tides records a sample every time you're there (and whenever another addon scans)."])
        return
    end
    local r = a.r
    local confColor = ({ high = "|cff40ff40", medium = "|cffffd040", low = "|cffff8040" })[a.confidence]
    detail.sub:SetText((L["%s · %d samples, %d wk · confidence %s%s|r"]):format(L[group], r.samples, r.weeks, confColor, L[a.confidence]))
    local priceLine = (L["Typical %s"]):format(ns.Money(r.typical))
    if a.price then
        priceLine = priceLine .. (L["   Now %s (%s)"]):format(ns.Money(a.price), ns.Pct(a.dev, cat == "reagent"))
        if a.trend then priceLine = priceLine .. (L["   Trend %s%+.0f%%/wk|r"]):format(a.trend.state == "falling" and "|cffff6060"
            or a.trend.state == "rising" and "|cff40ff40" or "", a.trend.perWeek * 100) end
    elseif a.unlisted then
        priceLine = priceLine .. L["   Now |cffffd040none listed|r"]
    elseif r.lastPrice then
        priceLine = priceLine .. Gray((L["   Last %s, %s"]):format(ns.Money(r.lastPrice.p), ns.DayText(r.lastPrice.h * 3600, "%H:%M")))
    end
    if r.typicalQty and not a.trend then priceLine = priceLine .. Gray((L["   ~%d listed"]):format(r.typicalQty)) end
    detail.price:SetText(priceLine)

    local own = {}
    for c = 1, ns.CELLS do own[c] = r.cell[c] and r.cell[c].n or 0 end
    DrawGrid(a.est, own, a.src, r.typical, r.qcell)
    if view == "chart" then detail.outline:Hide() end   -- the heatmap's "now" box
    detail.legend:SetText(view == "chart" and DrawChart(id, a) or PATTERN_LEGEND)

    local lines = {}
    local ACTION = { buy = L["|cff40ff40BUY NOW|r"], sell = L["|cffffd040SELL NOW|r"], wait = L["|cffff6060CHEAP, BUT WAIT|r"] }
    if a.action then
        lines[#lines + 1] = ("%s: %s."):format(ACTION[a.action], a.reason)
        if a.evidence then
            local mark = (a.signal == "rebound" or a.signal == "fallsback") and L["|cff40ff40Will it recover?|r "]
                or (a.signal == "unproven" and L["|cffffd040Not proven yet:|r "]) or (a.action == "wait" and L["|cffff6060Why wait:|r "]) or ""
            lines[#lines + 1] = mark .. a.evidence .. "."
        end
    end
    if a.action == "buy" then
        local plan = ns.BuySellPlan(a)
        local price = a.price or a.expected
        if plan and price and ns.AfterCut(plan.price) > price then
            lines[#lines + 1] = (L["|cff80c0ffCome back to sell:|r %s, %s, ~%s (%s each after the AH cut)."]):format(
                ns.CellLabel(plan.cell, true), ns.InText(plan.hours), ns.Money(plan.price), ns.Money(ns.AfterCut(plan.price) - price))
        end
    end
    local bought, paid = ns.PurchaseText(id)
    if bought then
        local extra = a.price and (L[" · selling now: %s each after the AH cut"]):format(ns.Money(ns.AfterCut(a.price) - paid)) or ""
        lines[#lines + 1] = "|cff80c0ff" .. bought .. "|r" .. extra .. "."
    end
    if a.trend then
        lines[#lines + 1] = ns.TrendText(a.trend) .. "."
    elseif view == "chart" then
        lines[#lines + 1] = Gray(L["No trend yet: it needs prices on 4+ days spread over 5+ days in the last two weeks."])
    end
    if ns.IgnoredSamples(id) > 0 then lines[#lines + 1] = Gray(ns.SHIFT_TEXT .. ".") end
    if a.buyCell and r.typical then
        lines[#lines + 1] = (L["Best to |cff40ff40buy|r: %s %s, ~%s · %s"]):format(ns.CellLabel(a.buyCell, true),
            ns.Pct(a.buyPct, true), ns.Money(r.typical * (1 + a.buyPct)), ns.NextText(a.buyCell))
        lines[#lines + 1] = (L["Best to |cffffd040sell|r: %s %s, ~%s · %s"]):format(ns.CellLabel(a.sellCell, true),
            ns.Pct(a.sellPct, false), ns.Money(r.typical * (1 + a.sellPct)), ns.NextText(a.sellCell))
        local db = DayBlockLine(a)
        if db then lines[#lines + 1] = db end
        if a.swing then
            lines[#lines + 1] = Gray((L["Timing is worth about %.0f%% of the price for this item."]):format(a.swing * 100)
                .. (a.confidence == "low" and L[" (few samples: mostly its group's pattern)"] or ""))
        end
    else
        lines[#lines + 1] = L["Not enough data for day/time patterns yet. Each cell needs samples from a few different weeks:"]
        lines[#lines + 1] = L["visit the AH at different times of day and on different days."]
    end
    local m = ns.CraftMargin(id)
    if m then
        lines[#lines + 1] = ""
        lines[#lines + 1] = (L["|cff80c0ffCrafting|r (%s, makes %s):"]):format(m.prof, m.yield == math.floor(m.yield) and tostring(m.yield) or ("%.1f"):format(m.yield))
        for _, part in ipairs(m.parts) do
            lines[#lines + 1] = ("   %dx %s %s"):format(part.qty, ns.ItemLink(part.itemID),
                part.now and (ns.Money(part.now) .. Gray(" " .. part.src)) or L["|cffff6060no price|r"])
        end
        if m.marginNow then
            lines[#lines + 1] = (L["   Now: reagents %s, sale %s after the AH cut, margin %s"]):format(ns.Money(m.cost),
                ns.Money(m.saleNow), ns.Money(m.marginNow))
            lines[#lines + 1] = (L["   Buying reagents and selling at their best times: margin %s"]):format(ns.Money(m.marginBest))
        elseif not m.complete then
            lines[#lines + 1] = Gray(L["   Some reagents have no AH or vendor price yet. Sold by a vendor? Open its shop once."])
        end
    end
    detail.body:SetText(table.concat(lines, "\n"))
end

local function DrawGroup(key)
    ShowDetail(true, "pattern", false)
    detail.legend:SetText(PATTERN_LEGEND)
    local cells, label
    local allCat = key:match("^all:(%a+)$")
    if allCat then
        cells = ns.CategoryPattern(allCat) or {}
        label = allCat == "reagent" and L["All reagents"] or L["All crafts"]
    else
        cells = ns.GroupPatternByKey(key) or {}
        label = L[GroupName(key)]
    end
    detail.icon:SetTexture("Interface\\Icons\\INV_Misc_Note_01")
    detail.title:SetText(label)
    local est, n, total = {}, {}, 0
    for c = 1, ns.CELLS do
        if cells[c] and cells[c].n >= 3 then est[c] = cells[c].m end
        n[c] = cells[c] and cells[c].n or 0
        total = total + n[c]
    end
    detail.sub:SetText((L["Pooled over every item in the group · %d samples"]):format(total))
    detail.price:SetText(Gray(L["The same day x time pattern, for the group as a whole."]))
    DrawGrid(est, n, nil, nil)
    local minC, minPct, swing = GroupSummary(cells)
    local maxC, maxE
    for c = 1, ns.CELLS do if est[c] and (not maxE or est[c] > maxE) then maxE, maxC = est[c], c end end
    local lines = {}
    if minC then
        lines[#lines + 1] = (L["Cheapest: %s (%s), next %s"]):format(ns.CellLabel(minC, true), ns.Pct(minPct, true), ns.WhenText(minC))
        lines[#lines + 1] = (L["Most expensive: %s (%s), next %s"]):format(ns.CellLabel(maxC, true), ns.Pct(math.exp(maxE) - 1, false), ns.WhenText(maxC))
        lines[#lines + 1] = Gray((L["Swing %.0f%%. Items with little data of their own follow this pattern."]):format(swing * 100))
    else
        lines[#lines + 1] = L["Not enough data yet (cells need 3+ samples)."]
    end
    detail.body:SetText(table.concat(lines, "\n"))
end

local function DrawDetail()
    if selected and selected.kind == "item" then return DrawItem(selected.id) end
    if selected and selected.kind == "group" then return DrawGroup(selected.key) end
    ShowDetail(false, "pattern", false)
    detail.title:Show()
    detail.body:Show()
    detail.title:SetText("Auction Tides")
    detail.body:ClearAllPoints()
    detail.body:SetPoint("TOPLEFT", detail.panel, "TOPLEFT", 8, -40)
    detail.body:SetPoint("RIGHT", detail.panel, "RIGHT", -8, 0)
    detail.body:SetText(table.concat({
        L["Click an item to see when it's usually cheapest and most expensive, by day of the week and time of day."],
        "",
        L["Every visit to the Auction House adds a price sample for your reagents, your crafts and every gathered material. Full scans by other addons count too."],
        "",
        L["Patterns firm up after about two weeks of visits at different times. Until then each item borrows its group's pattern (all Herbs, all your Alchemy crafts...), shown faded."],
    }, "\n"))
end

---------------------------------------------------------------------------
-- Window
---------------------------------------------------------------------------
local function UpdateStatus()
    if not frame or not frame:IsShown() then return end
    local parts = {}
    local scanning = ns.ScanStatus()
    if scanning then parts[#parts + 1] = "|cff4fc3f7" .. scanning .. "|r" end
    local last = ns.LastScan()
    parts[#parts + 1] = last and (L["Last scan %s (%s)"]):format(ns.DayText(last[1], "%H:%M"), L[last[2]]) or L["No scans yet"]
    parts[#parts + 1] = (L["%d items with history"]):format(ns.CountKeys(ns.Realm().series))
    parts[#parts + 1] = L["now: %s"]:format(ns.CellLabel(ns.CellOf(ns.HourNow())))
    statusText:SetText(table.concat(parts, "  ·  "))

    quickButton:SetEnabled(ns.ahOpen and not ns.IsFullScanning())
    quickButton:SetText(ns.IsQuickScanning() and not ns.IsFullScanning() and L["Stop scan"] or L["Quick scan"])
    local cd = ns.FullCooldown()
    if cd > 0 then
        fullButton:SetText((L["Full scan %d:%02d"]):format(math.floor(cd / 60), cd % 60))
        fullButton:SetEnabled(false)
    else
        fullButton:SetText(L["Full scan"])
        fullButton:SetEnabled(ns.ahOpen and not ns.IsScanning())
    end
end

local EMPTY = {
    now = L["Nothing to show yet.\n\nOpen the Auction House to record prices, and open your profession windows once so I know your recipes."],
    reagents = L["No reagents yet.\n\nOpen your profession windows (to learn your recipes' reagents) or let a full AH scan run: gathered materials (herbs, ore, leather, cloth...) are picked up automatically."],
    crafts = L["No crafts yet.\n\nOpen each profession window once so I can read your recipes."],
    patterns = L["No patterns yet: they need samples from several days."],
}

function ns.Refresh()
    if not frame or not frame:IsShown() then return end
    local tab = Tab()
    wipe(rowData)
    local started = debugprofilestop and debugprofilestop() or 0
    if tab == "now" then BuildNow()
    elseif tab == "reagents" then BuildItems("reagent")
    elseif tab == "crafts" then BuildItems("craft")
    else BuildPatterns() end
    for i, t in ipairs(HEADERS[tab]) do headers[i]:SetLabel(t); headers[i]:Refresh() end
    for _, b in ipairs(tabButtons) do b:SetEnabled(b.key ~= tab) end
    allCheck:SetChecked(ns.db.settings.allChars)
    local hasItems = false
    -- A folded section counts: its header must stay to open it again.
    for _, d in ipairs(rowData) do if d.itemID or d.groupKey or d.folded then hasItems = true break end end
    if not hasItems and (tab ~= "now" or not ns.LastScan()) then
        emptyText:SetText(EMPTY[tab])
        emptyText:Show()
        if tab ~= "now" then wipe(rowData) end
    else
        emptyText:Hide()
    end
    DrawRows()
    if detail.panel then
        -- The idle text moves the body; put it back under the legend for item/group views.
        detail.body:ClearAllPoints()
        detail.body:SetPoint("TOPLEFT", detail.legend, "BOTTOMLEFT", 0, -8)
        detail.body:SetPoint("RIGHT", detail.panel, "RIGHT", -8, 0)
        DrawDetail()
    end
    UpdateStatus()
    log.debug("Window refreshed: tab %s, %d rows, %.0f ms", tab, #rowData, (debugprofilestop and debugprofilestop() or 0) - started)
end

local function SavePosition()
    local point, _, relPoint, x, y = frame:GetPoint()
    ns.db.settings.window = { point = point, relPoint = relPoint, x = x, y = y }
end

local function CreateWindow()
    frame = CreateFrame("Frame", "AuctionTidesFrame", UIParent, "BasicFrameTemplateWithInset")
    frame:SetSize(W, H)
    local pos = ns.db.settings.window
    if pos and pos.point then
        frame:SetPoint(pos.point, UIParent, pos.relPoint, pos.x, pos.y)
    else
        frame:SetPoint("CENTER", UIParent, "CENTER", 120, 40)
    end
    frame:SetFrameStrata("HIGH")
    frame:SetMovable(true)
    frame:EnableMouse(true)
    frame:SetClampedToScreen(true)
    frame:RegisterForDrag("LeftButton")
    frame:SetScript("OnDragStart", frame.StartMoving)
    frame:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        SavePosition()
    end)
    tinsert(UISpecialFrames, "AuctionTidesFrame")   -- close with Escape
    local title = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    title:SetPoint("TOP", frame, "TOP", 0, -6)
    title:SetText("Auction Tides")

    for i, t in ipairs(TABS) do
        local b = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
        b:SetSize(84, 22)
        b:SetPoint("TOPLEFT", frame, "TOPLEFT", 12 + (i - 1) * 88, -30)
        b:SetText(t.label)
        b.key = t.key
        b:SetScript("OnClick", function() ns.ShowTab(t.key) end)
        b:HookScript("OnEnter", function(self)
            GameTooltip:SetOwner(self, "ANCHOR_TOP")
            GameTooltip:AddLine(t.label)
            GameTooltip:AddLine(t.tip, 1, 1, 1, true)
            GameTooltip:Show()
        end)
        b:HookScript("OnLeave", function() GameTooltip:Hide() end)
        tabButtons[i] = b
    end

    fullButton = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
    fullButton:SetSize(110, 22)
    fullButton:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -14, -30)
    fullButton:SetScript("OnClick", function() ns.StartFullScan(true) end)
    quickButton = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
    quickButton:SetSize(100, 22)
    quickButton:SetPoint("RIGHT", fullButton, "LEFT", -6, 0)
    quickButton:SetScript("OnClick", function() ns.StartQuickScan(true) end)
    SimpleTooltip(fullButton, L["Full scan"], L["Every listing on the AH (the server allows one every 15 minutes, shared with other addons)."])
    SimpleTooltip(quickButton, L["Quick scan"], L["Just your tracked items, a few seconds, no cooldown. Click again to stop."])

    statusText = frame:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    statusText:SetPoint("TOPLEFT", frame, "TOPLEFT", 14, -58)
    statusText:SetPoint("RIGHT", frame, "RIGHT", -14, 0)
    statusText:SetJustifyH("LEFT")

    local hy = TOP + 12
    -- Column headers sort the rows inside each section (click: ascending, descending, off), per tab.
    local function Header(i, point, x, width, justify)
        local h = ns.SortHeader({ parent = frame, key = "col" .. i, width = width, justify = justify,
            getState = function() return ns.SortState(Tab()) end,
            onChange = function()
                local state = ns.SortState(Tab())
                log.info("Sort %s: %s %s", Tab(), tostring(state.key), tostring(state.dir))
                ns.Refresh()
            end })
        h:SetPoint(point, frame, "TOPLEFT", 12 + x, hy)
        headers[i] = h
    end
    Header(1, "LEFT", 22, 150, "LEFT")
    Header(2, "RIGHT", C1_RIGHT, C1_W, "RIGHT")
    Header(3, "RIGHT", C2_RIGHT, C2_W, "RIGHT")
    Header(4, "LEFT", C3_LEFT, C3_W, "LEFT")

    scroll = CreateFrame("ScrollFrame", "AuctionTidesScroll", frame, "UIPanelScrollFrameTemplate")
    scroll:SetPoint("TOPLEFT", frame, "TOPLEFT", 12, TOP)
    scroll:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 12, 34)
    scroll:SetWidth(LIST_W)
    content = CreateFrame("Frame", nil, scroll)
    content:SetSize(LIST_W, 1)
    scroll:SetScrollChild(content)

    emptyText = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    emptyText:SetPoint("TOPLEFT", frame, "TOPLEFT", 24, TOP - 30)
    emptyText:SetWidth(LIST_W - 24)
    emptyText:SetJustifyH("LEFT")
    emptyText:Hide()

    allCheck = CreateFrame("CheckButton", nil, frame, "UICheckButtonTemplate")
    allCheck:SetSize(24, 24)
    allCheck:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 10, 6)
    allCheck.Text:SetText(L["All characters' items"])
    allCheck:SetScript("OnClick", function(self)
        ns.db.settings.allChars = self:GetChecked() and true or false
        log.info("All characters: %s", tostring(ns.db.settings.allChars))
        ns.InvalidateWatch()
        ns.Fire("DATA")
    end)
    SimpleTooltip(allCheck, L["All characters' items"], L["Also list crafts and reagents of your other characters' recipes (they're always recorded)."])

    local hint = frame:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    hint:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -14, 12)
    hint:SetText(L["Times are your local time · shift-click links an item · /tides help"])

    CreateDetail(frame)

    local elapsed = 0
    frame:SetScript("OnUpdate", function(_, dt)
        elapsed = elapsed + dt
        if elapsed < 1 then return end
        elapsed = 0
        UpdateStatus()
    end)
    frame:SetScript("OnShow", function() ns.Refresh() end)
    frame:Hide()
    log.info("Window created")
end

function ns.ShowWindow()
    if not frame then CreateWindow() end
    frame:Show()
    ns.Refresh()
end

function ns.ToggleWindow()
    if frame and frame:IsShown() then
        frame:Hide()
        ns.autoOpened = false
        log.info("Window closed")
    else
        ns.ShowWindow()
        log.info("Window opened on tab %s", Tab())
    end
end

function ns.ShowTab(key)
    ns.db.settings.tab = (key == "reagents" or key == "crafts" or key == "patterns") and key or "now"
    log.info("Tab: %s", ns.db.settings.tab)
    ns.ShowWindow()
end

ns.Listen("DATA", function() ns.Refresh() end)
ns.Listen("SETTINGS", function() ns.Refresh() end)
ns.Listen("ITEMS", function() ns.Refresh() end)
ns.Listen("STATE", UpdateStatus)

---------------------------------------------------------------------------
-- Auction House: a button under its window (and, with /tides autoopen on, open with it)
---------------------------------------------------------------------------
AHButtonRow.Add("AuctionTides", 1, "Auction Tides", "Auction Tides",
    L["What to buy and sell now, and the best day and hour for each item."], function() ns.ToggleWindow() end)
ns.On("AUCTION_HOUSE_SHOW", function()
    if ns.db.settings.autoOpen and not (frame and frame:IsShown()) then
        ns.db.settings.tab = "now"
        ns.ShowWindow()
        ns.autoOpened = true
        log.info("Window opened with the AH")
    end
end)

ns.On("AUCTION_HOUSE_CLOSED", function()
    if ns.autoOpened and frame and frame:IsShown() then
        frame:Hide()
        log.info("Window closed with the AH")
    end
    ns.autoOpened = false
end)

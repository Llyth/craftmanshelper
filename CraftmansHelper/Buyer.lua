-- Buys a writ and the items it asks for at the Auction House, from an alt-click on a writ or writ item row;
-- or an empty Waylaid Crate and its cheapest fill, from an alt-click on a crate or crate material row:
--   1. searches the writ and its item (the crate and every fill) again, for prices as of now;
--   2. shows what it will buy (what's already in your bags is left out) and the cost, next to the price
--      source's price it was planned with (as Naowh Forever's buyer does with its last scan): more than
--      10% over it is flagged in red, with the rep per gold it now comes to;
--   3. one click per purchase on the same button: each single auction, or a commodity's quote and then its
--      confirmation. Each purchase call is the first thing the click does, before any frame changes, as
--      Naowh Forever's Market does (its acceptFirst): the game blocks it otherwise. If the game blocks
--      PlaceBid anyway, the item is opened in the game's Buy screen instead.
local _, ns = ...
local CH = ns.CH

local Buyer = CH:NewModule("Buyer", "AceEvent-3.0", "AceTimer-3.0")
CH.Buyer = Buyer

Buyer.TIMEOUT = 15     -- seconds to wait for the Auction House to answer a purchase
Buyer.LOCK = 0.5        -- seconds the button ignores clicks after it changes, so a double click can't buy twice
Buyer.OVERPRICED = 1.10 -- a price this much over the planned one is flagged (Naowh Forever uses 1.25)

---------------------------------------------------------------------------
-- Planning (pure, also used by the tests)
---------------------------------------------------------------------------

-- How to buy n of an item from its last search: { itemID, n, cost, auctions = { {id, price, count} } }
-- for items sold as whole auctions, { itemID, n, cost, unit } for commodities; nil when too few are listed.
-- shortcut: auctions are taken cheapest first, which can overpay when stack sizes differ; fine for writs and
-- their items, which are sold one at a time or as commodities.
function Buyer.Step(itemID, n, summary, auctions)
    if not (summary and summary.p) then return nil end
    if summary.w then
        local picked, cost, got = {}, 0, 0
        for _, a in ipairs(auctions or {}) do
            if got >= n then break end
            if a.id then
                table.insert(picked, a)
                cost, got = cost + a.price, got + a.count
            end
        end
        if got < n then return nil end
        return { itemID = itemID, n = n, cost = cost, auctions = picked }
    end
    local cost, got = CH.AHScan.CostFor(summary, n)
    if got < n then return nil end
    return { itemID = itemID, n = n, cost = cost, unit = math.ceil(cost / n) }
end

-- What a plan's cost comes to: rep per gold for a writ, copper per Merchant's Favor for a crate (after the
-- silver paid at the hand-in, when the Settings count money back, as the Crates tab does).
function Buyer.Ratio(p, cost)
    if p.kind == "crate" then
        local K = ns.CrateCalc
        local silver = ns.Prices.CashbackOn() and K.Silver(p.id) or 0
        return (cost - silver) / p.favor
    end
    return ns.Prices.RepPerGold(p.rep, cost - ns.Prices.Cashback(p.id))
end

-- Adds buying n of an item to a plan (nothing when n <= 0); false when too few are listed.
local function Add(p, itemID, n, get)
    if n <= 0 then return true end
    local step = Buyer.Step(itemID, n, get(itemID))
    if not step then return false end
    table.insert(p.steps, step)
    p.cost = p.cost + step.cost
    return true
end

-- Every purchase a writ needs, with what you already carry left out: { kind = "writ", id, writID, steps, cost,
-- rep, ratio = repPerGold }, or nil when something isn't listed. get(itemID) -> summary, auctions;
-- have(itemID) -> count in your bags.
function Buyer.Plan(writID, get, have)
    local w = ns.Writs[writID]
    if not w then return nil end
    local p = { kind = "writ", id = writID, writID = writID, steps = {}, cost = 0, rep = ns.WritRep(writID) }
    if not Add(p, writID, have(writID) > 0 and 0 or 1, get) then return nil end
    if not Add(p, w.item, (w.count or 1) - have(w.item), get) then return nil end
    p.ratio = Buyer.Ratio(p, p.cost)
    p.repPerGold = p.ratio
    return p
end

-- An empty crate (unless you carry one) and its cheapest fill on these prices, counting what you carry:
-- { kind = "crate", id, bundle = the fill's itemID, steps, cost, favor, ratio = copper per Favor }, or nil.
function Buyer.PlanCrate(crateID, get, have)
    local c = ns.Crates[crateID]
    if not c then return nil end
    local best
    for _, b in ipairs(c.bundles) do
        local p = { kind = "crate", id = crateID, bundle = b[1], steps = {}, cost = 0, favor = ns.CrateCalc.Favor(crateID) }
        if Add(p, crateID, have(crateID) > 0 and 0 or 1, get) and Add(p, b[1], b[2] - have(b[1]), get)
            and (not best or p.cost < best.cost) then
            best = p
        end
    end
    if best then best.ratio = Buyer.Ratio(best, best.cost) end
    return best
end

-- How far a price is over the planned one, in whole percent, when it's over Buyer.OVERPRICED; else nil.
function Buyer.Above(price, plannedPrice)
    if not (price and plannedPrice and plannedPrice > 0) or price <= plannedPrice * Buyer.OVERPRICED then return nil end
    return math.floor((price / plannedPrice - 1) * 100 + 0.5)
end

-- Adds the planned prices to a plan: step.plannedEach (from planned[itemID], copper per item), and with
-- every step priced, plan.plannedCost, plan.plannedRatio (and plannedRepPerGold for a writ) and plan.above
-- (percent over, or nil).
function Buyer.Compare(p, planned)
    local total = 0
    for _, step in ipairs(p.steps) do
        step.plannedEach = planned[step.itemID]
        step.above = Buyer.Above(step.cost / step.n, step.plannedEach)
        total = step.plannedEach and total and total + step.plannedEach * step.n or nil
    end
    if total and #p.steps > 0 then
        p.plannedCost = total
        p.plannedRatio = Buyer.Ratio(p, total)
        if p.kind == "writ" then p.plannedRepPerGold = p.plannedRatio end
        p.above = Buyer.Above(p.cost, total)
    end
    return p
end

---------------------------------------------------------------------------
-- The window: a line of text and one button that does the next thing
---------------------------------------------------------------------------

local frame, text, button, skip, state
local plan, stepIndex, auctionIndex, scanStart, planned
local target, targetKind -- what's being bought: a writ or crate item ID, "writ" or "crate"

local function Money(c) return ns.FormatMoneyIcons(c) end

local function ItemName(itemID)
    local name = C_Item and C_Item.GetItemNameByID and C_Item.GetItemNameByID(itemID)
    return name or ("item " .. itemID)
end

local lockGen = 0
local function Show(msg, label, enabled)
    text:SetText(msg)
    skip:SetShown(state == "external")
    if button:GetText() ~= (label or "Close") then
        -- The button stays in place for every step; a new step waits a moment so a double click can't confirm it.
        lockGen = lockGen + 1
        local gen = lockGen
        button:SetEnabled(false)
        C_Timer.After(Buyer.LOCK, function()
            if gen == lockGen then button:SetEnabled(button.wanted) end
        end)
    else
        button:SetEnabled(enabled ~= false)
    end
    button.wanted = enabled ~= false
    button:SetText(label or "Close")
    frame:Show()
end

local function Finish(msg)
    state = "done"
    Buyer:CancelAllTimers()
    Show(msg, "Close")
end

local RED, GREY = "|cffff4040", "|cff999999"

local blocked -- the game blocked PlaceBid this session: single auctions go through its Buy screen

local function StepLabel(step)
    local anyway = step.above and "anyway " or ""
    if step.auctions then
        local a = step.auctions[auctionIndex]
        if blocked then
            return string.format("Show %s (%s) %sin the Buy screen", ItemName(step.itemID), Money(a.price), anyway)
        end
        return string.format("Buy %s%s for %s", anyway, ItemName(step.itemID), Money(a.price))
    end
    return string.format("Get a price %sfor %d x %s", anyway, step.n, ItemName(step.itemID))
end

-- "12.3 rep/g" for a writ, "1g 2s 3c per Favor" for a crate.
local function RatioText(r)
    if plan.kind == "crate" then return Money(math.max(0, r or 0)) .. " per Favor" end
    return ns.FormatRepPerGold(r or 0) .. " rep/g"
end

local function Summary()
    local worth = plan.kind == "crate" and string.format("%d Favor", plan.favor or 0) or string.format("%d rep", plan.rep or 0)
    local lines = { string.format("%s: %s now, for %s (%s).", ItemName(plan.id), Money(plan.cost), worth,
        RatioText(plan.ratio)) }
    if plan.plannedCost then
        table.insert(lines, string.format("%sPlanned with %s (%s).|r", GREY, Money(plan.plannedCost),
            RatioText(plan.plannedRatio)))
    end
    if plan.above then
        table.insert(lines, string.format("%sCareful: %d%% above the planned price. %s from %s to %s.|r", RED, plan.above,
            plan.kind == "crate" and "Cost per Favor rises" or "Rep per gold drops",
            RatioText(plan.plannedRatio), RatioText(plan.ratio)))
    end
    for i, step in ipairs(plan.steps) do
        local mark = i < stepIndex and "|cff20ff20bought|r " or ""
        local was = ""
        if step.above then
            was = string.format("  %s+%d%%, planned %s each|r", RED, step.above, Money(step.plannedEach))
        elseif step.plannedEach then
            was = string.format("  %splanned %s each|r", GREY, Money(step.plannedEach))
        end
        table.insert(lines, string.format("  %s%d x %s: %s%s", mark, step.n, ItemName(step.itemID), Money(step.cost), was))
    end
    return table.concat(lines, "\n")
end

local function NextStep()
    local step = plan.steps[stepIndex]
    if not step then
        CH:Print(string.format("Bought %s and its %s for %s.", ItemName(plan.id),
            plan.kind == "crate" and "fill" or "items", Money(plan.cost)))
        return Finish(Summary() .. "\n\nAll bought.")
    end
    if step.cost > (GetMoney and GetMoney() or math.huge) then
        return Finish(Summary() .. "\n\n|cffff4040Not enough gold.|r")
    end
    state = "ready"
    Show(Summary(), StepLabel(step))
end

local function Advance()
    local step = plan.steps[stepIndex]
    if step.auctions and auctionIndex < #step.auctions then
        auctionIndex = auctionIndex + 1
    else
        stepIndex, auctionIndex = stepIndex + 1, 1
    end
    NextStep()
end

local function Wait(next)
    state = next
    lockGen = lockGen + 1
    button.wanted = false
    button:SetEnabled(false)
    Buyer:CancelAllTimers()
    Buyer:ScheduleTimer(function()
        if state == "buying" or state == "quoting" then
            if state == "quoting" then C_AuctionHouse.CancelCommoditiesPurchase() end
            Finish(Summary() .. "\n\n|cffff4040No answer from the Auction House yet.|r It may still have gone " ..
                "through: check your bags and mailbox before alt-clicking the row again.")
        end
    end, Buyer.TIMEOUT)
end

local function Fail(why)
    Finish(Summary() .. "\n\n|cffff4040" .. why .. "|r Alt-click the row again to retry.")
end

local function External(step)
    state = "external"
    CH.AuctionTab:ShowInBuyScreen(step.itemID)
    Show(Summary() .. string.format("\n\nThe game blocked buying it from here: buy %s with its Buy button " ..
        "(cheapest: %s). This window moves on once the purchase goes through.",
        ItemName(step.itemID), Money(step.auctions[auctionIndex].price)),
        string.format("Show %s in the Buy screen again", ItemName(step.itemID)))
end

-- Every purchase call comes first, while the clicked button is untouched (see the top of the file).
local function OnClick()
    local step = plan and plan.steps[stepIndex]
    if state == "ready" and step then
        if step.auctions and blocked then
            External(step)
        elseif step.auctions then
            local a = step.auctions[auctionIndex]
            C_AuctionHouse.PlaceBid(a.id, a.price)
            if state == "ready" then Wait("buying") end -- ADDON_ACTION_BLOCKED may have moved on already
        else
            C_AuctionHouse.StartCommoditiesPurchase(step.itemID, step.n, step.unit)
            Wait("quoting")
        end
    elseif state == "external" and step then
        CH.AuctionTab:ShowInBuyScreen(step.itemID)
    elseif state == "quoted" and step then
        C_AuctionHouse.ConfirmCommoditiesPurchase(step.itemID, step.n)
        Wait("buying")
    else
        if state == "quoted" then C_AuctionHouse.CancelCommoditiesPurchase() end
        state = nil
        frame:Hide()
    end
end

local function Build()
    frame = CreateFrame("Frame", "CraftmansHelperBuyer", UIParent, "BasicFrameTemplateWithInset")
    frame:SetSize(360, 200)
    frame:SetFrameStrata("DIALOG")
    frame:SetMovable(true)
    frame:EnableMouse(true)
    frame:RegisterForDrag("LeftButton")
    frame:SetScript("OnDragStart", frame.StartMoving)
    frame:SetScript("OnDragStop", frame.StopMovingOrSizing)
    frame:SetScript("OnHide", function()
        if state == "quoted" then C_AuctionHouse.CancelCommoditiesPurchase() end
        if state ~= "buying" then state = nil end
    end)
    local title = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    title:SetPoint("TOP", 0, -5)
    title:SetText("Craftman's Helper: buy a writ")
    text = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    text:SetPoint("TOPLEFT", 14, -32)
    text:SetPoint("BOTTOMRIGHT", -14, 44)
    text:SetJustifyH("LEFT")
    text:SetJustifyV("TOP")
    button = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
    button:SetSize(300, 26)
    button:SetPoint("BOTTOM", 0, 12)
    button:SetScript("OnClick", OnClick)
    skip = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
    skip:SetSize(150, 20)
    skip:SetPoint("BOTTOMRIGHT", button, "TOPRIGHT", 0, 6)
    skip:SetText("Bought it: next step")
    skip:SetScript("OnClick", function() if state == "external" then Advance() end end)
    skip:Hide()
end

-- Next to the Auction House; the window then stays put, so every step is a click on the same button.
local function Place()
    frame:ClearAllPoints()
    frame:SetClampedToScreen(true)
    if AuctionHouseFrame and AuctionHouseFrame:IsShown() then
        frame:SetPoint("TOPLEFT", AuctionHouseFrame, "TOPRIGHT", 4, 0)
    else
        frame:SetPoint("CENTER")
    end
end

---------------------------------------------------------------------------
-- Searching
---------------------------------------------------------------------------

-- Only what this search found counts: an item whose search timed out has no fresh price.
local function Fresh(itemID)
    local r = CH.AHScan.Get(itemID)
    if r and (r.t or 0) >= scanStart then return r, CH.AHScan.auctions[itemID] end
end

local GetItemCount = (C_Item and C_Item.GetItemCount) or GetItemCount
local function Have(itemID) return GetItemCount(itemID) or 0 end

function Buyer:OnScanned(_, _, _, finished)
    if state ~= "scanning" or not finished then return end
    self:UnregisterMessage(CH.AHScan.MSG_PROGRESS)
    local crate = targetKind == "crate"
    plan = (crate and Buyer.PlanCrate or Buyer.Plan)(target, Fresh, Have)
    if plan then Buyer.Compare(plan, planned) end
    if not plan then
        return Finish(ItemName(target) .. (crate and ": the crate or its fills aren't listed (enough) right now."
            or ": the writ or its items aren't listed (enough) right now."))
    end
    stepIndex, auctionIndex = 1, 1
    if #plan.steps == 0 then
        return Finish("You already have " .. ItemName(plan.id) .. (crate and " and a fill." or " and its items."))
    end
    NextStep()
end

-- Searches the items again and offers to buy what you don't have. Called again for the same target while its
-- window is open, it does the next step instead, so the mouse can stay on the row.
local function Begin(self, kind, id, items, what)
    if not (AuctionHouseFrame and AuctionHouseFrame:IsShown()) then
        CH:Print("Open the Auction House first.")
        return
    end
    if state == "buying" or state == "quoting" then return end
    if id == target and kind == targetKind and frame and frame:IsShown() then
        if state == "scanning" then return end
        if state == "ready" or state == "quoted" or state == "external" then
            if button:IsEnabled() then OnClick() end
            return
        end
    end
    if state == "quoted" then C_AuctionHouse.CancelCommoditiesPurchase() end
    if not frame then Build() end
    target, targetKind = id, kind
    state, plan = "scanning", nil
    -- The prices the lists were showing, taken before this search replaces them with its own.
    planned = {}
    for _, itemID in ipairs(items) do planned[itemID] = (ns.Prices.GetItemPrice(itemID)) end
    scanStart = time()
    Place()
    Show("Searching the Auction House for " .. ItemName(id) .. " and " .. what .. "...", "Searching...", false)
    self:RegisterMessage(CH.AHScan.MSG_PROGRESS, "OnScanned")
    CH.AHScan:Start(items)
end

-- A writ and the items it asks for.
function Buyer:Start(writID)
    local w = ns.Writs[writID]
    if w then Begin(self, "writ", writID, { writID, w.item }, "its item") end
end

-- An empty crate and its cheapest fill: every fill is searched.
function Buyer:StartCrate(crateID)
    local c = ns.Crates[crateID]
    if not c then return end
    local items = { crateID }
    for _, b in ipairs(c.bundles) do table.insert(items, b[1]) end
    Begin(self, "crate", crateID, items, "its fills")
end

---------------------------------------------------------------------------
-- The Auction House's answers
---------------------------------------------------------------------------

function Buyer:COMMODITY_PRICE_UPDATED(_, _, total)
    if state ~= "quoting" then return end
    local step = plan.steps[stepIndex]
    state = "quoted"
    self:CancelAllTimers()
    if total > (GetMoney and GetMoney() or math.huge) then
        C_AuctionHouse.CancelCommoditiesPurchase()
        return Fail("Not enough gold for " .. Money(total) .. ".")
    end
    -- The final price against the planned one, or the search's when there was no planned price.
    local base = step.plannedEach or step.cost / step.n
    local above = Buyer.Above(total / step.n, base)
    local label = string.format("Confirm %s%d x %s for %s", above and "anyway " or "", step.n, ItemName(step.itemID),
        Money(total))
    local msg = Summary() .. string.format("\n\nFinal price: %s (%s each).", Money(total), Money(total / step.n))
    if above then
        msg = msg .. string.format("\n%sCareful: %d%% above the %s price (%s each).|r", RED, above,
            step.plannedEach and "planned" or "searched", Money(base))
    end
    Show(msg, label)
end

function Buyer:COMMODITY_PRICE_UNAVAILABLE()
    if state == "quoting" then Fail("The items aren't for sale at that price any more.") end
end

function Buyer:COMMODITY_PURCHASE_SUCCEEDED()
    if state == "buying" and not plan.steps[stepIndex].auctions then Advance() end
end

function Buyer:COMMODITY_PURCHASE_FAILED()
    if state == "buying" then Fail("The purchase failed.") end
end

-- A single auction bought: from this window (its auction ID), or in the game's Buy screen (any ID, as the Buy
-- screen searches again).
function Buyer:AUCTION_HOUSE_PURCHASE_COMPLETED(_, auctionID)
    local step = plan and plan.steps[stepIndex]
    if not (step and step.auctions) then return end
    if state == "external" or (state == "buying" and step.auctions[auctionIndex].id == auctionID) then Advance() end
end

function Buyer:AUCTION_HOUSE_SHOW_ERROR()
    if state == "buying" and plan.steps[stepIndex].auctions then
        Fail("The Auction House refused it: the auction may be gone.")
    end
end

-- The game refused PlaceBid from an addon: fall back to its Buy screen for this and later single auctions.
function Buyer:ADDON_ACTION_BLOCKED(_, addon, func)
    if addon ~= "CraftmansHelper" or not (func or ""):find("PlaceBid") then return end
    blocked = true
    local step = plan and plan.steps[stepIndex]
    if step and step.auctions and (state == "ready" or state == "buying") then
        self:CancelAllTimers()
        External(step)
    end
end

function Buyer:AUCTION_HOUSE_CLOSED()
    if frame and frame:IsShown() then frame:Hide() end
    state = nil
end

function Buyer:OnEnable()
    if not C_AuctionHouse then return end
    for _, e in ipairs({ "COMMODITY_PRICE_UPDATED", "COMMODITY_PRICE_UNAVAILABLE", "COMMODITY_PURCHASE_SUCCEEDED",
        "COMMODITY_PURCHASE_FAILED", "AUCTION_HOUSE_PURCHASE_COMPLETED", "AUCTION_HOUSE_SHOW_ERROR",
        "ADDON_ACTION_BLOCKED", "AUCTION_HOUSE_CLOSED" }) do
        self:RegisterEvent(e)
    end
end

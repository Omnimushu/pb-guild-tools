-- Gold: IRS-style money tracking.
--
-- Every money change is booked as income or expense under the source we can
-- tell from what the player was doing at the time (vendor open, repairing,
-- looting, quest reward, mail, auction house, trainer, flight, trade).
-- Daily totals live in PBGuildToolsDB.gold[charKey].days["YYYYMMDD"] and go to
-- Discord as one GD message per day (later updates replace queued ones).
local _, ns = ...

local KEEP_DAYS = 60
local SEND_DELAY = 15         -- seconds: bundle bursts of money changes into one message

local SOURCES = { "loot", "vendor", "repair", "quest", "mail", "auction", "trainer", "flight", "trade", "other" }

local window, windowUntil = nil, 0     -- an open vendor/mail/... window
local brief, briefUntil = nil, 0       -- a one-off action (repair, coin share, turn-in)
local lastMoney

local function Today() return date("%Y%m%d") end

-- An open window sets the source until shortly after it closes.
local function Open(src) window, windowUntil = src, math.huge end
local function Close(src)
    if window == src then windowUntil = GetTime() + 1.5 end
end
local function Briefly(src, seconds)
    brief, briefUntil = src, GetTime() + (seconds or 2)
end

local function CurrentSource()
    local now = GetTime()
    if brief and now <= briefUntil then return brief end
    if window and now <= windowUntil then return window end
    return "other"
end

local function Ledger()
    ns.db.gold = ns.db.gold or {}
    local key = ns.CharKey()
    local g = ns.db.gold[key] or { days = {} }
    ns.db.gold[key] = g
    return g
end

local function Day(g, day)
    local d = g.days[day]
    if not d then
        d = { i = {}, x = {} }
        g.days[day] = d
    end
    return d
end

local function Prune(g)
    local cutoff = date("%Y%m%d", time() - KEEP_DAYS * 86400)
    for day in pairs(g.days) do
        if day < cutoff then g.days[day] = nil end
    end
end

-- {loot=12, vendor=3} -> "loot:12,vendor:3"
local function EncodeSources(t)
    local parts = {}
    for _, src in ipairs(SOURCES) do
        if (t[src] or 0) > 0 then parts[#parts + 1] = src .. ":" .. t[src] end
    end
    return table.concat(parts, ",")
end

local sendPending = false
local function SendToday()
    sendPending = false
    local day = Today()
    local d = Day(Ledger(), day)
    ns.Emit("GD", { day = day, m = GetMoney(), i = EncodeSources(d.i), x = EncodeSources(d.x) }, "gd:" .. day)
end

local function ScheduleSend()
    if sendPending then return end
    sendPending = true
    C_Timer.After(SEND_DELAY, SendToday)
end

local function OnMoney()
    local money = GetMoney()
    if not lastMoney then lastMoney = money return end
    local delta = money - lastMoney
    lastMoney = money
    if delta == 0 then return end
    local src = CurrentSource()
    local d = Day(Ledger(), Today())
    if delta > 0 then
        d.i[src] = (d.i[src] or 0) + delta
    else
        d.x[src] = (d.x[src] or 0) - delta
    end
    ScheduleSend()
end

---------------------------------------------------------------------------
-- Where is the money coming from?
---------------------------------------------------------------------------
local OPEN_CLOSE = {
    MERCHANT_SHOW = { "vendor" }, MERCHANT_CLOSED = { "vendor", true },
    TRAINER_SHOW = { "trainer" }, TRAINER_CLOSED = { "trainer", true },
    TAXIMAP_OPENED = { "flight" }, TAXIMAP_CLOSED = { "flight", true },
    MAIL_SHOW = { "mail" }, MAIL_CLOSED = { "mail", true },
    AUCTION_HOUSE_SHOW = { "auction" }, AUCTION_HOUSE_CLOSED = { "auction", true },
    TRADE_SHOW = { "trade" }, TRADE_CLOSED = { "trade", true },
    LOOT_OPENED = { "loot" }, LOOT_CLOSED = { "loot", true },
    QUEST_COMPLETE = { "quest" }, QUEST_FINISHED = { "quest", true },
}
for event, rule in pairs(OPEN_CLOSE) do
    ns.On(event, function()
        if rule[2] then Close(rule[1]) else Open(rule[1]) end
    end)
end
-- Coins shared from a group member's loot arrive without a loot window.
ns.On("CHAT_MSG_MONEY", function() Briefly("loot", 2) end)
ns.On("QUEST_TURNED_IN", function() Briefly("quest", 2) end)

-- Repairs happen with the vendor open; mark them separately.
if hooksecurefunc and RepairAllItems then
    hooksecurefunc("RepairAllItems", function() Briefly("repair", 2) end)
end
if hooksecurefunc and C_MerchantFrame and C_MerchantFrame.RepairAllItems then
    hooksecurefunc(C_MerchantFrame, "RepairAllItems", function() Briefly("repair", 2) end)
end

ns.On("PLAYER_ENTERING_WORLD", function()
    -- 0 while loading on Forever: wait for a real reading, or the first change
    -- would be booked as earning the whole balance.
    local money = GetMoney()
    lastMoney = (money and money > 0) and money or nil
    C_Timer.After(5, function() if not lastMoney then lastMoney = GetMoney() end end)
    Prune(Ledger())
    C_Timer.After(8, SendToday)       -- today's totals (and current money) after login
end)
ns.On("PLAYER_MONEY", OnMoney)
ns.OnResendAll(SendToday)

---------------------------------------------------------------------------
-- /pbgt gold
---------------------------------------------------------------------------
function ns.FormatMoney(copper)
    copper = math.floor(copper or 0)
    local sign = copper < 0 and "-" or ""
    copper = math.abs(copper)
    local g, s, c = math.floor(copper / 10000), math.floor(copper / 100) % 100, copper % 100
    if g > 0 then return string.format("%s%dg %02ds %02dc", sign, g, s, c) end
    if s > 0 then return string.format("%s%ds %02dc", sign, s, c) end
    return sign .. c .. "c"
end

local function Sum(t)
    local n = 0
    for _, v in pairs(t or {}) do n = n + v end
    return n
end

-- For the Characters tab: this character's income/expense today and this week.
function ns.GoldSummary()
    local g = Ledger()
    local today = Day(g, Today())
    local weekIn, weekOut = 0, 0
    for n = 0, 6 do
        local d = g.days[date("%Y%m%d", time() - n * 86400)]
        if d then weekIn, weekOut = weekIn + Sum(d.i), weekOut + Sum(d.x) end
    end
    return { todayIn = Sum(today.i), todayOut = Sum(today.x), weekIn = weekIn, weekOut = weekOut }
end

ns.Command("gold", "your gold today, this week, and across your alts", function()
    local g = Ledger()
    local today = Day(g, Today())
    ns.Print("|cffffd100Gold|r for " .. ns.PlayerName() .. ": " .. ns.FormatMoney(GetMoney()))

    local function line(label, t)
        local parts = {}
        for _, src in ipairs(SOURCES) do
            if (t[src] or 0) > 0 then parts[#parts + 1] = src .. " " .. ns.FormatMoney(t[src]) end
        end
        print("  " .. label .. ": " .. (#parts > 0 and table.concat(parts, ", ") or "none"))
    end
    line("Today in", today.i)
    line("Today out", today.x)

    local weekIn, weekOut = 0, 0
    for n = 0, 6 do
        local d = g.days[date("%Y%m%d", time() - n * 86400)]
        if d then
            weekIn, weekOut = weekIn + Sum(d.i), weekOut + Sum(d.x)
        end
    end
    print(string.format("  Last 7 days: +%s  -%s  (net %s)", ns.FormatMoney(weekIn),
        ns.FormatMoney(weekOut), ns.FormatMoney(weekIn - weekOut)))

    local total, count, realm = 0, 0, "-" .. ns.RealmName():gsub("%s", "")
    for key, c in pairs(ns.db.chars) do
        if c.money and key:sub(-#realm) == realm then
            total, count = total + c.money, count + 1
        end
    end
    print(string.format("  All %d characters (%s): %s", count, ns.RealmName(), ns.FormatMoney(total)))
end)

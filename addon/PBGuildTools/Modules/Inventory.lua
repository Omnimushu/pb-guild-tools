-- Inventory: what's in your bags and bank, for Discord's /find.
--
-- IF  full list for one place: l=bags|bank, d = "id^count[^name]~..."
--     (first time, then once a day, or when it's shorter than the changes)
-- ID  changes since the last send: same format, count 0 = all gone
-- The item's name rides along the first time this account sends that item id,
-- so later messages stay short.
-- The bank can only be read while it's open, so it's sent from the bank window.
-- Saved under PBGuildToolsDB.chars[charKey].inventory[place] = { [itemID] = count }.
local _, ns = ...

local SEND_DELAY = 20              -- bag changes come in bursts; wait for them to settle
local FULL_EVERY = 24 * 3600
local BACKPACK, BANK = 0, -1

local function Char() return ns.db.chars[ns.CharKey()] end

local function NumBagSlots() return NUM_BAG_SLOTS or 4 end
local function NumBankBags() return NUM_BANKBAGSLOTS or 6 end

local function NumSlots(bag)
    if C_Container and C_Container.GetContainerNumSlots then
        return ns.Try(C_Container.GetContainerNumSlots, bag) or 0
    end
    return GetContainerNumSlots and ns.Try(GetContainerNumSlots, bag) or 0
end

-- Returns itemID, count, link for one slot (nil if empty).
local function SlotItem(bag, slot)
    if C_Container and C_Container.GetContainerItemInfo then
        local info = ns.Try(C_Container.GetContainerItemInfo, bag, slot)
        if info and info.itemID then return info.itemID, info.stackCount or 1, info.hyperlink end
        if info ~= nil then return end
    end
    if GetContainerItemInfo then
        local _, count, _, _, _, _, link, _, _, id = ns.Try(GetContainerItemInfo, bag, slot)
        if not id and link then id = tonumber(link:match("item:(%d+)")) end
        if not id and GetContainerItemID then id = ns.Try(GetContainerItemID, bag, slot) end
        if id then return id, count or 1, link end
    end
end

local function BagList(place)
    local bags = {}
    if place == "bags" then
        for b = BACKPACK, NumBagSlots() do bags[#bags + 1] = b end
    else
        bags[1] = BANK
        for b = NumBagSlots() + 1, NumBagSlots() + NumBankBags() do bags[#bags + 1] = b end
    end
    return bags
end

-- Returns { [id] = count }, { [id] = link }
local function Scan(place)
    local counts, links = {}, {}
    for _, bag in ipairs(BagList(place)) do
        for slot = 1, NumSlots(bag) do
            local id, count, link = SlotItem(bag, slot)
            if id then
                counts[id] = (counts[id] or 0) + count
                links[id] = links[id] or link
            end
        end
    end
    return counts, links
end

local function ItemName(id, link)
    local name = link and link:match("%[(.-)%]")
    if not name and GetItemInfo then name = ns.Try(GetItemInfo, id) end
    return name
end

local function Entry(id, count, link)
    ns.db.itemNames = ns.db.itemNames or {}
    if count > 0 and not ns.db.itemNames[id] then
        local name = ItemName(id, link)
        if name then
            ns.db.itemNames[id] = true
            return ns.Pack(id, count, name)
        end
    end
    return ns.Pack(id, count)
end

local function Send(place)
    local c = Char()
    if not c or not ns.db.settings.shareInventory then return end
    -- No slots in the backpack / bank means the game isn't ready (or the API is
    -- missing): don't send an empty list that would wipe Discord's copy.
    if NumSlots(place == "bags" and BACKPACK or BANK) == 0 then return end
    local counts, links = Scan(place)
    c.inventory = c.inventory or {}
    c.inventoryFullAt = c.inventoryFullAt or {}
    local old = c.inventory[place]

    local changes = {}
    if old then
        for id, n in pairs(counts) do
            if old[id] ~= n then changes[#changes + 1] = id end
        end
        for id in pairs(old) do
            if not counts[id] then changes[#changes + 1] = id end
        end
    end
    local total = 0
    for _ in pairs(counts) do total = total + 1 end

    local full = not old or (time() - (c.inventoryFullAt[place] or 0)) > FULL_EVERY or #changes > total
    local list = {}
    if full then
        for id, n in pairs(counts) do list[#list + 1] = id end
    else
        list = changes
    end
    if not full and #list == 0 then return end
    table.sort(list)
    local entries = {}
    for i, id in ipairs(list) do entries[i] = Entry(id, counts[id] or 0, links[id]) end

    ns.EmitChunks(full and "IF" or "ID", { l = place }, entries)
    c.inventory[place] = counts
    if full then c.inventoryFullAt[place] = time() end
end

local pending = {}
local function Schedule(place, delay)
    if pending[place] then return end
    pending[place] = true
    C_Timer.After(delay or SEND_DELAY, function()
        pending[place] = false
        Send(place)
    end)
end

local bankOpen = false
ns.On("BAG_UPDATE_DELAYED", function()
    Schedule("bags")
    if bankOpen then Schedule("bank", 3) end
end)
ns.On("BANKFRAME_OPENED", function()
    bankOpen = true
    Schedule("bank", 2)
end)
ns.On("PLAYERBANKSLOTS_CHANGED", function() if bankOpen then Schedule("bank", 3) end end)
ns.On("BANKFRAME_CLOSED", function()
    -- Read once more before the bank becomes unreadable.
    if bankOpen then Send("bank") end
    bankOpen = false
end)
ns.On("PLAYER_ENTERING_WORLD", function() Schedule("bags", 15) end)

-- The bot's data started empty: full lists again (the bank on the next visit).
ns.OnResendAll(function()
    local c = Char()
    if not c then return end
    c.inventoryFullAt = {}
    Schedule("bags", 5)
    if bankOpen then Schedule("bank", 5) end
end)

ns.Command("inventory", "send | on | off - share your bags and bank for Discord's /find", function(arg)
    arg = (arg or ""):lower()
    if arg == "on" or arg == "off" then
        ns.db.settings.shareInventory = (arg == "on")
    elseif arg == "send" then
        local c = Char()
        if c and c.inventoryFullAt then c.inventoryFullAt = {} end   -- next send is a full list
        Send("bags")
        if bankOpen then Send("bank") end
    end
    local c, n = Char(), {}
    for _, place in ipairs({ "bags", "bank" }) do
        local k = 0
        for _ in pairs(c and c.inventory and c.inventory[place] or {}) do k = k + 1 end
        n[place] = k
    end
    ns.Print(string.format("sharing bags/bank with Discord: %s. Last sent: %d kinds of item in bags, %d in the bank%s.",
        ns.db.settings.shareInventory and "on" or "off", n.bags, n.bank,
        n.bank == 0 and " (open your bank once to share it)" or ""))
end)

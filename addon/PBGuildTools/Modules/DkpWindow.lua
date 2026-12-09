-- DKP tab of the main window: officers add or remove DKP for guild members, one at a time or
-- the whole raid/party at once. Opened with /pbgt dkp, the minimap button, or
-- "PB Guild Tools: DKP" when right-clicking someone in the guild roster or a raid.
--
-- DKP  a=<amount, negative to remove>, r=<reason>, b=<batch id>,
--      d="Name~Name~..." (split into parts for big raids)
-- The bot only accepts it from guild ranks allowed to award loot (/setup).
-- Balances come back from Discord through the live feed (DiscordFeed.lua). Until they do,
-- changes made here are shown as "(+10)" (PBGuildToolsDB.dkpPending).
local _, ns = ...

local ROWS = 16
local ROW_HEIGHT = 18
local WIDTH = (ns.UI and ns.UI.CW) or 440

local Window = {}
ns.DkpWindow = Window

local frame                  -- created on first open
local members = {}           -- list shown: { name, class, rank, rankIndex, level, online, group }
local visible = {}           -- members after the filter
local selected = {}          -- [name] = true
local offset = 0
local filterText, onlineOnly = "", false
local batchCounter = 0

---------------------------------------------------------------------------
-- Data
---------------------------------------------------------------------------
-- [character name] = DKP, from Discord. A linked member's balance is shown
-- next to each of their characters.
local function Balances()
    local map = {}
    local list = ns.Incoming("dkp")
    if type(list) ~= "table" then return map end
    for _, r in ipairs(list) do
        if type(r) == "table" and r.name then
            map[r.name] = tonumber(r.dkp) or 0
            if type(r.chars) == "table" then
                for _, c in ipairs(r.chars) do map[c] = map[c] or tonumber(r.dkp) or 0 end
            end
        end
    end
    return map
end

-- Changes sent from here that Discord's numbers don't include yet.
local function Pending()
    local map = {}
    for _, p in ipairs(ns.db.dkpPending or {}) do
        for _, n in ipairs(p.names or {}) do map[n] = (map[n] or 0) + (p.amount or 0) end
    end
    return map
end

-- Raid or party members (and you), as "First Surname".
local function GroupMembers()
    local list = { [ns.PlayerName()] = "player" }
    local raid = IsInRaid and ns.Try(IsInRaid)
    local n = (GetNumGroupMembers and ns.Try(GetNumGroupMembers))
        or (raid and GetNumRaidMembers and ns.Try(GetNumRaidMembers))
        or (GetNumPartyMembers and ns.Try(GetNumPartyMembers)) or 0
    local prefix = raid and "raid" or "party"
    for i = 1, (raid and n or math.min(n, 4)) do
        local unit = prefix .. i
        local name = ns.Try(ns.UnitNameFull, unit)
        if name then list[name] = unit end
    end
    return list
end

local function ReadMembers()
    wipe(members)
    local seen = {}
    local group = GroupMembers()
    for i = 1, (ns.Try(GetNumGuildMembers) or 0) do
        local name, rank, rankIndex, level, _, _, _, _, online, _, class = ns.Try(GetGuildRosterInfo, i)
        name = ns.NormalizeName(name)
        if name and not seen[name] then
            seen[name] = true
            members[#members + 1] = { name = name, rank = rank, rankIndex = rankIndex, level = level,
                                      online = online and true or false, class = class, group = group[name] ~= nil }
        end
    end
    -- people in your group who aren't in the guild (pugs) can get DKP too
    for name, unit in pairs(group) do
        if not seen[name] then
            local _, class = ns.Try(UnitClass, unit)
            members[#members + 1] = { name = name, rank = "not in guild", online = true, class = class,
                                      level = ns.Try(UnitLevel, unit), group = true }
        end
    end
    table.sort(members, function(a, b)
        if a.group ~= b.group then return a.group end
        if a.online ~= b.online then return a.online end
        return a.name < b.name
    end)
end

local function ApplyFilter()
    wipe(visible)
    local f = filterText:lower()
    for _, m in ipairs(members) do
        if (not onlineOnly or m.online) and (f == "" or m.name:lower():find(f, 1, true)) then
            visible[#visible + 1] = m
        end
    end
    offset = math.max(0, math.min(offset, #visible - ROWS))
end

local function SelectedNames()
    local list = {}
    for name in pairs(selected) do list[#list + 1] = name end
    table.sort(list)
    return list
end

---------------------------------------------------------------------------
-- Sending
---------------------------------------------------------------------------
local function Clean(s)
    return (tostring(s or ""):gsub("[|;=%^~]", " "):gsub("^%s+", ""):gsub("%s+$", ""))
end

-- Sends a DKP change for names (a list). Returns true when sent.
function Window.Send(amount, reason, names)
    amount = tonumber(amount)
    if not amount or amount == 0 or amount ~= math.floor(amount) then
        ns.Print("enter a whole number of DKP.")
        return false
    end
    if #names == 0 then
        ns.Print("select at least one member.")
        return false
    end
    if not ns.CanChangeDkp() then
        ns.Print(ns.NotOfficerText("change DKP"), "(Officer ranks are set with /setup in Discord.)")
        return false
    end
    reason = Clean(reason):sub(1, 100)
    batchCounter = batchCounter + 1
    local batch = string.format("%d%d", time() % 100000, batchCounter)
    ns.EmitChunks("DKP", { a = amount, r = reason ~= "" and reason or nil, b = batch }, names)
    ns.db.dkpPending = ns.db.dkpPending or {}
    table.insert(ns.db.dkpPending, { at = time(), amount = amount, names = names })
    local who = #names == 1 and names[1] or (#names .. " members")
    ns.Print(string.format("%s%d DKP %s %s%s. Discord will show it once it's synced.",
        amount > 0 and "+" or "", amount, amount > 0 and "to" or "from", who,
        reason ~= "" and (" (" .. reason .. ")") or ""))
    Window.Refresh()
    return true
end

-- Discord's numbers include everything sent before the last logout, so on a
-- fresh login clear older changes once newer data has come from Discord.
ns.On("PLAYER_ENTERING_WORLD", function(_, isLogin)
    if not isLogin or not ns.db.dkpPending then return end
    local seen = ns.IncomingAt()
    for i = #ns.db.dkpPending, 1, -1 do
        if (ns.db.dkpPending[i].at or 0) < seen then table.remove(ns.db.dkpPending, i) end
    end
end)

---------------------------------------------------------------------------
-- UI
---------------------------------------------------------------------------
local function ClassColor(class)
    local c = class and RAID_CLASS_COLORS and RAID_CLASS_COLORS[class]
    if c then return c.r, c.g, c.b end
    return 1, 1, 1
end

local function MakeButton(parent, text, width)
    local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    b:SetSize(width, 22)
    b:SetText(text)
    return b
end

local function MakeEditBox(parent, width, numeric)
    local e = CreateFrame("EditBox", nil, parent, "InputBoxTemplate")
    e:SetSize(width, 20)
    e:SetAutoFocus(false)
    if numeric then
        e:SetMaxLetters(6)
        e:SetNumeric(true)          -- digits only
    else
        e:SetMaxLetters(100)
    end
    e:SetScript("OnEscapePressed", e.ClearFocus)
    e:SetScript("OnEnterPressed", e.ClearFocus)
    return e
end

local function Label(parent, text, template)
    local fs = parent:CreateFontString(nil, "OVERLAY", template or "GameFontNormalSmall")
    fs:SetText(text)
    return fs
end

local function UpdateRows()
    if not frame then return end
    local balances, pending = Balances(), Pending()
    for i = 1, ROWS do
        local row, m = frame.rows[i], visible[offset + i]
        row.member = m
        if m then
            row.check:SetShown(selected[m.name] and true or false)
            row.name:SetText(m.name)
            row.name:SetTextColor(ClassColor(m.class))
            if not m.online then row.name:SetTextColor(0.5, 0.5, 0.5) end
            row.rank:SetText((m.group and "|cff66ccff[group]|r " or "") .. (m.rank or ""))
            local p = pending[m.name]
            local dkp = balances[m.name]
            row.dkp:SetText((dkp and tostring(dkp) or "|cff808080-|r")
                .. (p and p ~= 0 and string.format(" |cffaaaaaa(%s%d)|r", p > 0 and "+" or "", p) or ""))
            row:Show()
        else
            row:Hide()
        end
    end
    local count = #SelectedNames()
    frame.status:SetText(string.format("%d selected  |  showing %d-%d of %d", count,
        #visible > 0 and offset + 1 or 0, math.min(offset + ROWS, #visible), #visible))
    if frame.scroll and FauxScrollFrame_Update then
        ns.Try(FauxScrollFrame_Update, frame.scroll, #visible, ROWS, ROW_HEIGHT)
    end
    local allowed = ns.CanChangeDkp()
    frame.add:SetEnabled(allowed)
    frame.remove:SetEnabled(allowed)
    frame.note:SetText(allowed and "" or ("|cffff8080" .. ns.NotOfficerText("change DKP") .. "|r"))
end

function Window.Refresh()
    if not frame or not ns.UI.IsShown("dkp") then return end
    ReadMembers()
    ApplyFilter()
    UpdateRows()
end

local function Scroll(delta)
    offset = math.max(0, math.min(offset - delta * 3, #visible - ROWS))
    if frame.scroll and frame.scroll.SetVerticalScroll then
        ns.Try(frame.scroll.SetVerticalScroll, frame.scroll, offset * ROW_HEIGHT)
    end
    UpdateRows()
end

local function Confirm(sign)
    local amount = tonumber(frame.amount:GetText())
    if not amount or amount <= 0 then
        ns.Print("enter how many DKP in the Amount box.")
        return
    end
    local names = SelectedNames()
    if #names == 0 then
        ns.Print("tick at least one member (or use Select group).")
        return
    end
    local reason = frame.reason:GetText()
    local who = #names == 1 and names[1] or (#names .. " members")
    local text = string.format("%s %d DKP %s %s?", sign > 0 and "Add" or "Remove", amount,
        sign > 0 and "to" or "from", who)
    local data = { amount = sign * amount, reason = reason, names = names }
    if StaticPopup_Show then
        StaticPopup_Show("PBGUILDTOOLS_DKP_CONFIRM", text, nil, data)
    else
        Window.Send(data.amount, data.reason, data.names)
    end
end

StaticPopupDialogs["PBGUILDTOOLS_DKP_CONFIRM"] = {
    text = "%s",
    button1 = YES or "Yes",
    button2 = NO or "No",
    OnAccept = function(_, data)
        if data and Window.Send(data.amount, data.reason, data.names) and frame then
            wipe(selected)
            UpdateRows()
        end
    end,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
    preferredIndex = 3,
}

-- Builds the DKP tab inside the main window (MainWindow.lua).
local function Create(f)
    frame = f

    -- top: search + online only
    local search = MakeEditBox(f, 150)
    search:SetPoint("TOPLEFT", 20, -34)
    local searchLabel = Label(f, "Search")
    searchLabel:SetPoint("BOTTOMLEFT", search, "TOPLEFT", -4, 1)
    search:SetScript("OnTextChanged", function(self)
        filterText = self:GetText() or ""
        offset = 0
        ApplyFilter()
        UpdateRows()
    end)

    local online = CreateFrame("CheckButton", nil, f, "UICheckButtonTemplate")
    online:SetSize(22, 22)
    online:SetPoint("LEFT", search, "RIGHT", 12, 0)
    local onlineLabel = Label(f, "Online only", "GameFontHighlightSmall")
    onlineLabel:SetPoint("LEFT", online, "RIGHT", 2, 0)
    online:SetScript("OnClick", function(self)
        onlineOnly = self:GetChecked() and true or false
        offset = 0
        ApplyFilter()
        UpdateRows()
    end)

    -- column headings
    local hName = Label(f, "Name")
    hName:SetPoint("TOPLEFT", 40, -64)
    local hRank = Label(f, "Rank")
    hRank:SetPoint("TOPLEFT", 190, -64)
    local hDkp = Label(f, "DKP")
    hDkp:SetPoint("TOPRIGHT", -40, -64)

    -- rows
    f.rows = {}
    for i = 1, ROWS do
        local row = CreateFrame("Button", nil, f)
        row:SetSize(WIDTH - 50, ROW_HEIGHT)
        row:SetPoint("TOPLEFT", 16, -78 - (i - 1) * ROW_HEIGHT)
        row:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")

        local box = row:CreateTexture(nil, "ARTWORK")
        box:SetTexture("Interface\\Buttons\\UI-CheckBox-Up")
        box:SetSize(18, 18)
        box:SetPoint("LEFT", 2, 0)
        row.check = row:CreateTexture(nil, "OVERLAY")
        row.check:SetTexture("Interface\\Buttons\\UI-CheckBox-Check")
        row.check:SetAllPoints(box)

        row.name = Label(row, "", "GameFontHighlightSmall")
        row.name:SetPoint("LEFT", 24, 0)
        row.name:SetWidth(145)
        row.name:SetJustifyH("LEFT")
        row.rank = Label(row, "", "GameFontDisableSmall")
        row.rank:SetPoint("LEFT", 174, 0)
        row.rank:SetWidth(120)
        row.rank:SetJustifyH("LEFT")
        row.dkp = Label(row, "", "GameFontHighlightSmall")
        row.dkp:SetPoint("RIGHT", -8, 0)
        row.dkp:SetJustifyH("RIGHT")

        row:SetScript("OnClick", function(self)
            local m = self.member
            if not m then return end
            if IsShiftKeyDown and IsShiftKeyDown() then          -- shift-click: only this one
                wipe(selected)
                selected[m.name] = true
            else
                selected[m.name] = not selected[m.name] or nil
            end
            UpdateRows()
        end)
        f.rows[i] = row
    end

    -- scroll bar (mouse wheel always works)
    local ok2, scroll = pcall(CreateFrame, "ScrollFrame", "PBGuildToolsDkpScroll", f, "FauxScrollFrameTemplate")
    if ok2 and scroll then
        scroll:SetPoint("TOPLEFT", f.rows[1], "TOPLEFT", 0, 0)
        scroll:SetPoint("BOTTOMRIGHT", f.rows[ROWS], "BOTTOMRIGHT", 0, 0)
        scroll:SetScript("OnVerticalScroll", function(self, value)
            if FauxScrollFrame_OnVerticalScroll then
                FauxScrollFrame_OnVerticalScroll(self, value, ROW_HEIGHT, function()
                    offset = (FauxScrollFrame_GetOffset and FauxScrollFrame_GetOffset(self)) or 0
                    UpdateRows()
                end)
            end
        end)
        f.scroll = scroll
    end
    f:EnableMouseWheel(true)
    f:SetScript("OnMouseWheel", function(_, delta) Scroll(delta) end)

    local listBottom = -78 - ROWS * ROW_HEIGHT

    f.status = Label(f, "", "GameFontDisableSmall")
    f.status:SetPoint("TOPLEFT", 20, listBottom - 4)

    -- selection buttons
    local selGroup = MakeButton(f, "Select group", 110)
    selGroup:SetPoint("TOPLEFT", 16, listBottom - 20)
    selGroup:SetScript("OnClick", function()
        ReadMembers()
        for name in pairs(GroupMembers()) do selected[name] = true end
        ApplyFilter()
        UpdateRows()
    end)
    local selOnline = MakeButton(f, "Select online", 110)
    selOnline:SetPoint("LEFT", selGroup, "RIGHT", 6, 0)
    selOnline:SetScript("OnClick", function()
        for _, m in ipairs(visible) do if m.online then selected[m.name] = true end end
        UpdateRows()
    end)
    local clear = MakeButton(f, "Clear", 70)
    clear:SetPoint("LEFT", selOnline, "RIGHT", 6, 0)
    clear:SetScript("OnClick", function()
        wipe(selected)
        UpdateRows()
    end)

    -- amount, reason, add/remove
    f.amount = MakeEditBox(f, 60, true)
    f.amount:SetPoint("TOPLEFT", 26, listBottom - 64)
    Label(f, "Amount"):SetPoint("BOTTOMLEFT", f.amount, "TOPLEFT", -4, 1)
    f.reason = MakeEditBox(f, 250, false)
    f.reason:SetPoint("LEFT", f.amount, "RIGHT", 16, 0)
    Label(f, "Reason (e.g. Onyxia, on time, late)"):SetPoint("BOTTOMLEFT", f.reason, "TOPLEFT", -4, 1)

    f.add = MakeButton(f, "Add DKP", 120)
    f.add:SetPoint("TOPLEFT", 16, listBottom - 92)
    f.add:SetScript("OnClick", function() Confirm(1) end)
    f.remove = MakeButton(f, "Remove DKP", 120)
    f.remove:SetPoint("LEFT", f.add, "RIGHT", 6, 0)
    f.remove:SetScript("OnClick", function() Confirm(-1) end)

    f.note = Label(f, "", "GameFontNormalSmall")
    f.note:SetPoint("TOPLEFT", f.add, "BOTTOMLEFT", 2, -6)
    f.note:SetPoint("RIGHT", f, "RIGHT", -20, 0)
    f.note:SetJustifyH("LEFT")

end

ns.UI.AddTab("dkp", "DKP", 35, Create, function()
    if C_GuildInfo and C_GuildInfo.GuildRoster then ns.Try(C_GuildInfo.GuildRoster)
    elseif GuildRoster then ns.Try(GuildRoster) end
    Window.Refresh()
end, "PBGuildToolsDkpFrame")

function Window.Open(name)
    if name then
        wipe(selected)
        selected[ns.NormalizeName(name)] = true
    end
    ns.UI.Show("dkp")
    Window.Refresh()
    if name and frame and frame.amount.SetFocus then frame.amount:SetFocus() end
end

function Window.Toggle() ns.UI.Toggle("dkp") end

function Window.Selected() return SelectedNames() end

ns.On("GUILD_ROSTER_UPDATE", function() Window.Refresh() end)
ns.On("GROUP_ROSTER_UPDATE", function() Window.Refresh() end)

---------------------------------------------------------------------------
-- Right-click menus: guild roster, raid/party frames, chat names
---------------------------------------------------------------------------
local function AddMenuEntries()
    if not (Menu and Menu.ModifyMenu) then return false end
    local function add(_, root, context)
        local name = context and (context.name and ns.NormalizeName(context.name)
            or context.unit and ns.Try(ns.UnitNameFull, context.unit))
        if not name or not ns.CanChangeDkp() then return end
        if context.server and context.server ~= "" and not ns.IsForever then name = name .. "-" .. context.server end
        root:CreateDivider()
        root:CreateTitle(ns.NAME)
        root:CreateButton("Add / remove DKP", function() Window.Open(name) end)
    end
    for _, tag in ipairs({ "MENU_UNIT_GUILD", "MENU_UNIT_GUILD_OFFLINE", "MENU_UNIT_GUILDS_GUILD",
                           "MENU_UNIT_RAID", "MENU_UNIT_RAID_PLAYER", "MENU_UNIT_PARTY", "MENU_UNIT_PLAYER",
                           "MENU_UNIT_FRIEND", "MENU_UNIT_COMMUNITIES_GUILD_MEMBER" }) do
        pcall(Menu.ModifyMenu, tag, add)
    end
    return true
end
ns.OnReady(function() ns.Try(AddMenuEntries) end)

---------------------------------------------------------------------------
-- /pbgt dkp
---------------------------------------------------------------------------
ns.Command("dkp", "- DKP window | list | <name> | group <amount> [reason]", function(arg)
    arg = arg or ""
    local sub, rest = arg:match("^(%S*)%s*(.-)$")
    sub = (sub or ""):lower()
    if sub == "" then
        Window.Toggle()
    elseif sub == "list" then
        ns.PrintDkp("")
    elseif sub == "group" or sub == "raid" then
        -- for macros: /pbgt dkp raid 10 Onyxia
        local amount, reason = rest:match("^(%-?%d+)%s*(.-)$")
        if not amount then
            ns.Print("usage: " .. ns.SLASH[1] .. " dkp raid <amount> [reason]  (negative to remove)")
            return
        end
        local names = {}
        for name in pairs(GroupMembers()) do names[#names + 1] = name end
        table.sort(names)
        Window.Send(tonumber(amount), reason, names)
    else
        ns.PrintDkp(arg)
    end
end)

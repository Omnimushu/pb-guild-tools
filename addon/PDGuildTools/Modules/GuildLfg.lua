-- LFG: guildmates looking for a group. Post what you're doing and which roles
-- you need; guildmates see it in the LFG section and click Join; you get a
-- message and an Invite button. Posts close on their own when they expire or
-- your group fills up. (In game only; Discord has its own /lfg.)
--
-- Guild addon channel, prefix GLLfg:
--   P    <id> <character> <level> <class> <what> <needs t,h,d> <expires at>   a post (or an update)
--   X    <id>                                                                closed
--   J    <id> <character> <level> <class> <role>                             wants to join
--   REQ                                                                      just logged in: resend open posts
local _, ns = ...

local PREFIX = "GLLfg"
local SendAddon = (C_ChatInfo and C_ChatInfo.SendAddonMessage) or SendAddonMessage
local RegisterPrefix = (C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix) or RegisterAddonMessagePrefix
ns.Try(RegisterPrefix, PREFIX)

local MAX_WHAT = 60
local DURATIONS = { { "30 min", 1800 }, { "1 hour", 3600 }, { "2 hours", 7200 } }
local ROLE_TEXT = { tank = "Tank", healer = "Healer", dps = "DPS" }
local ROLE_CODE = { t = "tank", h = "healer", d = "dps" }

local Lfg = {}
ns.Lfg = Lfg

local posts = {}                  -- [id] = { id, c, level, class, what, needs = {tank=true...}, expires, at, joins = {} }
local myId

---------------------------------------------------------------------------
-- Data
---------------------------------------------------------------------------
local function Send(...)
    if not IsInGuild() then return end
    ns.Try(SendAddon, PREFIX, table.concat({ ... }, "\t"), "GUILD")
end

local function NeedsText(needs)
    local out = {}
    for _, r in ipairs({ "tank", "healer", "dps" }) do if needs[r] then out[#out + 1] = ROLE_TEXT[r] end end
    return #out > 0 and table.concat(out, ", ") or "Anyone"
end
Lfg.NeedsText = NeedsText

local function NeedsCodes(needs)
    local out = {}
    for code, r in pairs(ROLE_CODE) do if needs[r] then out[#out + 1] = code end end
    table.sort(out)
    return table.concat(out, ",")
end

local function Prune()
    local now = time()
    for id, p in pairs(posts) do
        if p.expires <= now then
            posts[id] = nil
            if id == myId then myId = nil end
        end
    end
end

function Lfg.List()
    Prune()
    local list = {}
    for _, p in pairs(posts) do list[#list + 1] = p end
    table.sort(list, function(a, b)
        if (a.id == myId) ~= (b.id == myId) then return a.id == myId end
        return a.at > b.at
    end)
    return list
end

function Lfg.Mine() Prune() return myId and posts[myId] end

local function MyClass()
    local _, class = UnitClass("player")
    return class or ""
end

local function SendPost(p)
    Send("P", p.id, p.c, p.level or 0, p.class or "", (p.what:gsub("\t", " ")), NeedsCodes(p.needs), p.expires)
end

-- Returns ok, message.
function Lfg.Post(what, needs, seconds)
    what = strtrim(what or ""):sub(1, MAX_WHAT)
    if what == "" then return false, "Say what the group is for (a dungeon or quest)." end
    if not IsInGuild() then return false, "You need to be in a guild." end
    if myId then Lfg.Close(true) end
    local id = string.format("%06x", math.random(0, 0xffffff))
    local p = { id = id, c = ns.PlayerName(), level = UnitLevel("player") or 0, class = MyClass(), what = what,
                needs = needs or {}, expires = time() + (seconds or 3600), at = time(), joins = {}, mine = true }
    posts[id], myId = p, id
    SendPost(p)
    ns.Print(string.format("LFG posted to the guild: %s (need %s).", what, NeedsText(p.needs)))
    Lfg.Changed()
    return true
end

function Lfg.Close(quiet)
    if not myId then return end
    Send("X", myId)
    posts[myId], myId = nil, nil
    if not quiet then ns.Print("LFG post closed.") end
    Lfg.Changed()
end

function Lfg.Join(p, role)
    if not p or p.id == myId then return end
    role = role or (ns.Raids and ns.Raids.MyRole()) or "dps"
    Send("J", p.id, ns.PlayerName(), UnitLevel("player") or 0, MyClass(), role)
    p.joined = true
    ns.Print(string.format("told %s you'd like to join (%s). They'll invite you.", p.c, ROLE_TEXT[role] or role))
    Lfg.Changed()
end

function Lfg.Invite(name)
    if C_PartyInfo and C_PartyInfo.InviteUnit then return ns.Try(C_PartyInfo.InviteUnit, name) end
    if InviteUnit then return ns.Try(InviteUnit, name) end
end

function Lfg.Changed()
    if Lfg.queued then return end
    Lfg.queued = true
    C_Timer.After(0.5, function()
        Lfg.queued = false
        if ns.UI then ns.UI.Refresh("lfg") ns.UI.UpdateBadges() end
    end)
end

---------------------------------------------------------------------------
-- Guild channel
---------------------------------------------------------------------------
ns.On("CHAT_MSG_ADDON", function(_, prefix, text, channel, sender)
    if prefix ~= PREFIX or channel ~= "GUILD" or type(text) ~= "string" then return end
    local raw = Ambiguate and Ambiguate(sender, "none") or sender
    local from = ns.NormalizeName(raw)
    if from == ns.PlayerName() then return end
    local f = { strsplit("\t", text) }
    if f[1] == "P" and f[2] and f[6] and f[6] ~= "" then
        local needs = {}
        for code in (f[7] or ""):gmatch("[^,]+") do if ROLE_CODE[code] then needs[ROLE_CODE[code]] = true end end
        local expires = math.min(tonumber(f[8]) or 0, time() + 3 * 3600)
        if expires <= time() then return end
        local old = posts[f[2]]
        local isNew = not old
        posts[f[2]] = { id = f[2], c = f[3] ~= "" and f[3] or from, full = raw, level = tonumber(f[4]) or 0,
                        class = f[5], what = f[6], needs = needs, expires = expires, at = old and old.at or time(),
                        joins = {}, joined = old and old.joined }
        if isNew and ns.db.settings.lfgAlerts ~= false then
            ns.Print(string.format("%s is looking for a group: %s (need %s). %s lfg to join.",
                posts[f[2]].c, f[6], NeedsText(needs), ns.SLASH[1]))
        end
        Lfg.Changed()
    elseif f[1] == "X" and f[2] then
        if posts[f[2]] and f[2] ~= myId then posts[f[2]] = nil Lfg.Changed() end
    elseif f[1] == "J" and f[2] and f[2] == myId then
        local p = posts[myId]
        local who = f[3] ~= "" and f[3] or from
        for _, j in ipairs(p.joins) do if j.name == who then return end end
        p.joins[#p.joins + 1] = { name = who, full = raw, level = tonumber(f[4]) or 0, class = f[5],
                                  role = ROLE_TEXT[f[6]] and f[6] or "dps" }
        ns.Print(string.format("|cff33ff33%s|r (%d %s, %s) wants to join your group for %s. Invite them from %s lfg.",
            who, tonumber(f[4]) or 0, (f[5] or ""):lower(), ROLE_TEXT[f[6]] or "dps", p.what, ns.SLASH[1]))
        if PlaySound and SOUNDKIT and SOUNDKIT.READY_CHECK then ns.Try(PlaySound, SOUNDKIT.READY_CHECK) end
        Lfg.Changed()
    elseif f[1] == "REQ" then
        local p = Lfg.Mine()
        if p then C_Timer.After(1 + math.random() * 4, function() if posts[p.id] then SendPost(p) end end) end
    end
end)

-- A full group doesn't need anyone else.
ns.On("GROUP_ROSTER_UPDATE", function()
    if myId and (GetNumGroupMembers and GetNumGroupMembers() or 0) >= 5 and not (IsInRaid and IsInRaid()) then
        ns.Print("your group is full; LFG post closed.")
        Lfg.Close(true)
    end
end)

local asked = false
ns.On("PLAYER_ENTERING_WORLD", function()
    if asked then return end
    asked = true
    C_Timer.After(16, function() Send("REQ") end)
end)

---------------------------------------------------------------------------
-- The section
---------------------------------------------------------------------------
local compose = { needs = { tank = true, healer = true, dps = true }, seconds = 3600 }

ns.UI.AddTab("lfg", "LFG", 32, function(p)
    local UI = ns.UI
    UI.Label(p, "Looking for group", "GameFontNormal"):SetPoint("TOPLEFT", 18, -10)
    p.what = UI.EditBox(p, 220, false, MAX_WHAT)
    p.what:SetPoint("TOPLEFT", 22, -32)
    local hint = UI.Label(p.what, "Dungeon or quest, e.g. Deadmines", "GameFontDisableSmall")
    hint:SetPoint("LEFT", 4, 0)
    p.what:SetScript("OnTextChanged", function(self) hint:SetShown((self:GetText() or "") == "") end)
    p.duration = UI.Dropdown(p, 80, function()
        local o = {}
        for _, d in ipairs(DURATIONS) do o[#o + 1] = { text = d[1], value = d[2] } end
        return o
    end, function(v) compose.seconds = v end)
    p.duration:SetPoint("LEFT", p.what, "RIGHT", 10, 0)
    p.duration:SetValue(3600, "1 hour")
    p.post = UI.Button(p, "Post", 70, 22)
    p.post:SetPoint("LEFT", p.duration, "RIGHT", 6, 0)
    p.post:SetScript("OnClick", function()
        p.what:ClearFocus()
        local ok, msg = Lfg.Post(p.what:GetText(), compose.needs, compose.seconds)
        if not ok then ns.Print(msg) end
    end)
    p.what:SetScript("OnEnterPressed", function() p.post:Click() end)
    UI.Label(p, "Need:", "GameFontHighlightSmall"):SetPoint("TOPLEFT", 22, -60)
    p.needs = {}
    local x = 60
    for _, r in ipairs({ "tank", "healer", "dps" }) do
        local c = UI.Check(p, ROLE_TEXT[r], function(v) compose.needs[r] = v or nil end)
        c:SetPoint("TOPLEFT", x, -55)
        c.label:SetWidth(60)
        p.needs[r] = c
        x = x + 90
    end

    -- My post and who wants in
    p.mine = UI.Label(p, "", "GameFontHighlight")
    p.mine:SetPoint("TOPLEFT", 18, -88)
    p.mine:SetWidth(UI.CW - 130)
    p.close = UI.Button(p, "Close post", 90, 22)
    p.close:SetPoint("TOPRIGHT", -14, -84)
    p.close:SetScript("OnClick", function() Lfg.Close() end)
    p.joinRows = {}
    for i = 1, 4 do
        local row = CreateFrame("Frame", nil, p)
        row:SetSize(UI.CW - 40, 22)
        row:SetPoint("TOPLEFT", 18, -106 - (i - 1) * 22)
        row.text = UI.Label(row, "", "GameFontHighlightSmall")
        row.text:SetPoint("LEFT", 4, 0)
        row.invite = UI.Button(row, "Invite", 64, 20)
        row.invite:SetPoint("LEFT", 300, 0)
        row.invite:SetScript("OnClick", function() if row.join then Lfg.Invite(row.join.full or row.join.name) end end)
        p.joinRows[i] = row
    end

    -- Guild posts
    UI.Columns(p, { { "Who", 18 }, { "For", 200 }, { "Needs", 380 }, { "Ends", 480 } }, -200)
    p.list = UI.List(p, {
        rows = 12, rowHeight = 24, top = -216,
        build = function(row)
            row.who = UI.Label(row, "", "GameFontHighlightSmall"); row.who:SetPoint("LEFT", 4, 0)
            row.who:SetWidth(180)
            row.what = UI.Label(row, "", "GameFontHighlightSmall"); row.what:SetPoint("LEFT", 186, 0)
            row.what:SetWidth(175)
            row.needs = UI.Label(row, "", "GameFontDisableSmall"); row.needs:SetPoint("LEFT", 366, 0)
            row.ends = UI.Label(row, "", "GameFontDisableSmall"); row.ends:SetPoint("LEFT", 466, 0)
            row.join = UI.Button(row, "Join", 50, 20)
            row.join:SetPoint("RIGHT", -4, 0)
            row.join:SetScript("OnClick", function() if row.item then Lfg.Join(row.item) end end)
            row:RegisterForClicks("RightButtonUp")
            row:SetScript("OnClick", function(self)
                local r = self.item
                if not r or r.mine then return end
                local items = { { title = r.c } }
                for _, role in ipairs({ "tank", "healer", "dps" }) do
                    items[#items + 1] = { text = "Join as " .. ROLE_TEXT[role], fn = function() Lfg.Join(r, role) end }
                end
                items[#items + 1] = { text = "Whisper", fn = function()
                    if ChatFrame_SendTell then ChatFrame_SendTell(r.full or r.c)
                    elseif ChatFrameUtil and ChatFrameUtil.SendTell then ChatFrameUtil.SendTell(r.full or r.c) end
                end }
                UI.Menu(self, items)
            end)
        end,
        update = function(row, r)
            row.who:SetText(string.format("%s |cff808080%d|r%s", r.c, r.level or 0, r.mine and " |cff808080(you)|r" or ""))
            row.who:SetTextColor(UI.ClassColor(r.class))
            row.what:SetText(r.what)
            row.needs:SetText(NeedsText(r.needs))
            local left = math.max(0, r.expires - time())
            row.ends:SetText(left >= 3600 and string.format("%dh %02dm", math.floor(left / 3600), math.floor(left % 3600 / 60))
                or string.format("%dm", math.ceil(left / 60)))
            row.join:SetShown(not r.mine)
            row.join:SetText(r.joined and "Asked" or "Join")
            row.join:SetEnabled(not r.joined)
        end,
    })
    p.empty = UI.Label(p, "", "GameFontDisableSmall")
    p.empty:SetPoint("TOPLEFT", 18, -226)
    p.empty:SetWidth(UI.CW - 40)
end, function(p)
    for r, c in pairs(p.needs) do c:SetChecked(compose.needs[r] and true or false) end
    local mine = Lfg.Mine()
    p.close:SetShown(mine ~= nil)
    if mine then
        p.mine:SetText(string.format("Your post: |cffffffff%s|r (need %s)%s", mine.what, NeedsText(mine.needs),
            #mine.joins == 0 and "  |cff808080- nobody yet|r" or ""))
    else
        p.mine:SetText("|cff808080You have no LFG post. Type what you're doing above and press Post.|r")
    end
    for i, row in ipairs(p.joinRows) do
        local j = mine and mine.joins[i]
        row.join = j
        if j then
            row.text:SetText(string.format("%s |cff808080%d|r  %s", j.name, j.level or 0, ROLE_TEXT[j.role] or "DPS"))
            row.text:SetTextColor(ns.UI.ClassColor(j.class))
            row:Show()
        else
            row:Hide()
        end
    end
    local list = Lfg.List()
    p.list:SetItems(list)
    p.empty:SetText(#list == 0 and "No guildmates are looking for a group right now." or "")
end, nil, "Interface\\Icons\\INV_Misc_Spyglass_02")

-- Badge: open guild posts (not mine).
ns.UI.SetBadge("lfg", function()
    local n = 0
    for _, p in ipairs(Lfg.List()) do if not p.mine and not p.joined then n = n + 1 end end
    return n
end)

ns.Command("lfg", "[what you're doing | close] - look for a group in the guild", function(arg)
    arg = strtrim(arg or "")
    if arg == "close" then Lfg.Close() return end
    if arg ~= "" then
        local ok, msg = Lfg.Post(arg, { tank = true, healer = true, dps = true }, 3600)
        if not ok then ns.Print(msg) end
        return
    end
    ns.UI.Show("lfg")
end)

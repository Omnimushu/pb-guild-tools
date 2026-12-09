-- Guild Loot: a guild-wide log of rare-or-better items members get from
-- drops, crafting and quest rewards. Each member's addon reports their own
-- items; everyone keeps the log, and members who were offline catch up from
-- whoever answers first at login.
--
-- Guild addon channel, prefix GLLoot:
--   IT   <character> <at> <quality> <source loot|craft|quest> <zone> <item link>
--   REQ  <id> <since>     just logged in: send me items newer than <since>
--   ANS  <id>             I'm answering <id> (the others stand down)
-- Saved in PBGuildToolsDB.gloot[guild] = { {c, at, q, src, z, link}, ... } (newest last).
local _, ns = ...

local PREFIX = "GLLoot"
local SendAddon = (C_ChatInfo and C_ChatInfo.SendAddonMessage) or SendAddonMessage
local RegisterPrefix = (C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix) or RegisterAddonMessagePrefix
ns.Try(RegisterPrefix, PREFIX)

local MIN_QUALITY = 3            -- rare
local KEEP, KEEP_DAYS = 500, 60
local CATCHUP_MAX = 40           -- items sent to someone who just logged in
local QUEST_WINDOW = 3           -- items "pushed" this soon after a turn-in are quest rewards
local ALERT_QUALITY = 4          -- chat line when a guildmate gets an epic

local GL = {}
ns.GuildLoot = GL

local QUALITY_BY_COLOR = { ["ff1eff00"] = 2, ["ff0070dd"] = 3, ["ffa335ee"] = 4, ["ffff8000"] = 5, ["ffe6cc80"] = 6 }
local SOURCE_TEXT = { loot = "Loot", craft = "Crafted", quest = "Quest" }
GL.SOURCE_TEXT = SOURCE_TEXT

---------------------------------------------------------------------------
-- Data
---------------------------------------------------------------------------
local function Guild() return IsInGuild() and GetGuildInfo("player") or nil end

local function Store()
    local g = Guild()
    if not g then return nil end
    ns.db.gloot = ns.db.gloot or {}
    ns.db.gloot[g] = ns.db.gloot[g] or {}
    return ns.db.gloot[g]
end

local function Key(e)
    return e.c .. "\t" .. e.at .. "\t" .. (e.src or "") .. "\t" .. (e.link:match("item:(%d+)") or e.link)
end

-- Add one entry (kept in time order, no duplicates). Returns true if new.
function GL.Add(e)
    local list = Store()
    if not list or not e.c or not e.link or not e.at then return false end
    local key = Key(e)
    for i = #list, math.max(1, #list - KEEP), -1 do
        if Key(list[i]) == key then return false end
    end
    local pos = #list + 1
    while pos > 1 and list[pos - 1].at > e.at do pos = pos - 1 end
    table.insert(list, pos, e)
    local cutoff = time() - KEEP_DAYS * 86400
    while #list > KEEP or (list[1] and list[1].at < cutoff) do table.remove(list, 1) end
    return true
end

function GL.Quality(link)
    local q = link and select(3, ns.Try(GetItemInfo, link))
    if type(q) == "number" then return q end
    local color = link and link:match("|c(%x%x%x%x%x%x%x%x)|H")
    return color and QUALITY_BY_COLOR[color:lower()] or 1
end

---------------------------------------------------------------------------
-- Spotting my own items
---------------------------------------------------------------------------
-- "You receive loot: %s." -> "^You receive loot: (.+)%.$"
local function Pattern(fmt)
    if type(fmt) ~= "string" then return nil end
    local p = fmt:gsub("([%(%)%.%+%-%*%?%[%]%^%$])", "%%%1")
    p = p:gsub("%%s", "(.+)"):gsub("%%d", "(%%d+)")
    return "^" .. p .. "$"
end

local PATTERNS                    -- { pattern, source }; "pushed" = quest reward if just after a turn-in
local function Patterns()
    if PATTERNS then return PATTERNS end
    PATTERNS = {}
    local function add(fmt, fallback, src)
        local p = Pattern(fmt or fallback)
        if p then PATTERNS[#PATTERNS + 1] = { p, src } end
    end
    add(LOOT_ITEM_SELF_MULTIPLE, "You receive loot: %sx%d.", "loot")
    add(LOOT_ITEM_SELF, "You receive loot: %s.", "loot")
    add(LOOT_ITEM_CREATED_SELF_MULTIPLE, "You create: %sx%d.", "craft")
    add(LOOT_ITEM_CREATED_SELF, "You create: %s.", "craft")
    add(LOOT_ITEM_PUSHED_SELF_MULTIPLE, "You receive item: %sx%d.", "pushed")
    add(LOOT_ITEM_PUSHED_SELF, "You receive item: %s.", "pushed")
    return PATTERNS
end

local lastTurnIn = -100
ns.On("QUEST_TURNED_IN", function() lastTurnIn = GetTime() end)

local function Send(...)
    if not IsInGuild() then return end
    ns.Try(SendAddon, PREFIX, table.concat({ ... }, "\t"), "GUILD")
end

local function SendItem(e)
    Send("IT", e.c, e.at, e.q, e.src, (e.z or ""):gsub("\t", " "), e.link)
end

-- From the chat message; returns the entry it logged, if any.
function GL.OnLootMessage(msg)
    if type(msg) ~= "string" then return end
    for _, p in ipairs(Patterns()) do
        local link = msg:match(p[1])
        if link then
            local src = p[2]
            if src == "pushed" then
                if GetTime() - lastTurnIn > QUEST_WINDOW then return end      -- vendor, mail, etc.
                src = "quest"
            end
            link = link:match("(|c%x+|Hitem:.-|h%[.-%]|h|r)") or link:match("(|Hitem:.-|h%[.-%]|h)")
            if not link then return end
            local q = GL.Quality(link)
            if q < MIN_QUALITY then return end
            local e = { c = ns.PlayerName(), at = time(), q = q, src = src, z = GetRealZoneText() or "", link = link }
            if GL.Add(e) then
                if ns.db.settings.shareLoot then SendItem(e) end
                if ns.UI then ns.UI.Refresh("gloot") end
            end
            return e
        end
    end
end
ns.On("CHAT_MSG_LOOT", function(_, msg) GL.OnLootMessage(msg) end)

---------------------------------------------------------------------------
-- Guild channel
---------------------------------------------------------------------------
local answering = {}

local function Answer(id, since)
    local list = Store()
    if not list then return end
    local out = {}
    for i = #list, 1, -1 do
        if list[i].at <= since or #out >= CATCHUP_MAX then break end
        table.insert(out, 1, list[i])
    end
    if #out == 0 then return end
    Send("ANS", id)
    for i, e in ipairs(out) do
        C_Timer.After(i * 0.3, function() SendItem(e) end)    -- gently, the channel has a rate limit
    end
end

ns.On("CHAT_MSG_ADDON", function(_, prefix, text, channel, sender)
    if prefix ~= PREFIX or channel ~= "GUILD" or type(text) ~= "string" then return end
    local from = ns.NormalizeName(Ambiguate and Ambiguate(sender, "none") or sender)
    if from == ns.PlayerName() then return end
    local f = { strsplit("\t", text) }
    if f[1] == "IT" then
        local link = f[7]
        if not link or not link:find("|Hitem:", 1, true) then return end
        local e = { c = f[2], at = tonumber(f[3]) or 0, q = tonumber(f[4]) or GL.Quality(link), src = f[5],
                    z = f[6], link = link }
        if e.at > time() + 300 or e.q < MIN_QUALITY or not SOURCE_TEXT[e.src or ""] then return end
        if GL.Add(e) then
            if ns.db.settings.lootAlerts and e.q >= ALERT_QUALITY and e.at > time() - 120 then
                ns.Print(string.format("%s got %s (%s).", e.c, e.link, SOURCE_TEXT[e.src]:lower()))
            end
            GL.RefreshSoon()
        end
    elseif f[1] == "REQ" then
        local id, since = f[2], tonumber(f[3]) or 0
        if not id or answering[id] then return end
        answering[id] = { since = since }
        C_Timer.After(1 + math.random() * 6, function()
            local a = answering[id]
            if a and not a.done then a.done = true Answer(id, a.since) end
        end)
    elseif f[1] == "ANS" then
        local a = answering[f[2] or ""]
        if a then a.done = true else answering[f[2] or ""] = { done = true } end
    end
end)

function GL.RefreshSoon()
    if GL.queued then return end
    GL.queued = true
    C_Timer.After(1, function()
        GL.queued = false
        if ns.UI then ns.UI.Refresh("gloot") end
    end)
end

local asked = false
ns.On("PLAYER_ENTERING_WORLD", function()
    if asked then return end
    asked = true
    C_Timer.After(18, function()
        local list = Store()
        if not list then return end
        local since = list[#list] and list[#list].at or 0
        Send("REQ", string.format("%06x", math.random(0, 0xffffff)), math.max(since, time() - KEEP_DAYS * 86400))
    end)
end)

---------------------------------------------------------------------------
-- The section
---------------------------------------------------------------------------
local filter = { q = MIN_QUALITY, src = "", text = "" }

function GL.Rows()
    local roster = {}
    if ns.Members then for _, m in ipairs(ns.Members.ReadAll()) do roster[m.name] = m end end
    local rows, text = {}, filter.text:lower()
    local list = Store() or {}
    for i = #list, 1, -1 do
        local e = list[i]
        local name = e.link:match("%[(.-)%]") or ""
        if e.q >= filter.q and (filter.src == "" or e.src == filter.src)
            and (text == "" or name:lower():find(text, 1, true) or e.c:lower():find(text, 1, true)) then
            local m = roster[e.c]
            rows[#rows + 1] = { c = e.c, at = e.at, q = e.q, src = e.src, z = e.z, link = e.link, name = name,
                                class = m and m.class, full = m and m.full or e.c }
        end
    end
    return rows
end

local function Ago(at)
    local s = time() - at
    if s < 3600 then return math.max(1, math.floor(s / 60)) .. "m ago" end
    if s < 86400 then return math.floor(s / 3600) .. "h ago" end
    if s < 7 * 86400 then return math.floor(s / 86400) .. "d ago" end
    return date("%d %b", at)
end
GL.Ago = Ago

local function Whisper(target, text)
    if ChatFrame_SendTell then return ChatFrame_SendTell(target) end
    if ChatFrameUtil and ChatFrameUtil.SendTell then return ChatFrameUtil.SendTell(target) end
    if ChatFrame_OpenChat then ChatFrame_OpenChat("/w " .. target .. " " .. (text or "")) end
end

ns.UI.AddTab("gloot", "Guild Loot", 36, function(p)
    local UI = ns.UI
    p.quality = UI.Dropdown(p, 110, function()
        return { { text = "Rare and up", value = 3 }, { text = "Epic and up", value = 4 }, { text = "Legendary", value = 5 } }
    end, function(v) filter.q = v; UI.Refresh("gloot") end)
    p.quality:SetPoint("TOPLEFT", 18, -9)
    p.quality:SetValue(3, "Rare and up")
    p.source = UI.Dropdown(p, 100, function()
        return { { text = "All sources", value = "" }, { text = "Loot", value = "loot" },
                 { text = "Crafted", value = "craft" }, { text = "Quest", value = "quest" } }
    end, function(v) filter.src = v; UI.Refresh("gloot") end)
    p.source:SetPoint("LEFT", p.quality, "RIGHT", 6, 0)
    p.source:SetValue("", "All sources")
    p.search = UI.EditBox(p, 170, false, 40)
    p.search:SetPoint("LEFT", p.source, "RIGHT", 16, 0)
    local hint = UI.Label(p.search, "Item or player", "GameFontDisableSmall")
    hint:SetPoint("LEFT", 4, 0)
    p.search:SetScript("OnTextChanged", function(self)
        local t = self:GetText() or ""
        hint:SetShown(t == "")
        filter.text = t
        UI.Refresh("gloot")
    end)

    UI.Columns(p, { { "When", 18 }, { "Member", 90 }, { "Item", 240 }, { "From", 455 } }, -40)
    p.list = UI.List(p, {
        rows = 22, rowHeight = 19, top = -58,
        build = function(row)
            row.when = UI.Label(row, "", "GameFontDisableSmall"); row.when:SetPoint("LEFT", 4, 0)
            row.who = UI.Label(row, "", "GameFontHighlightSmall"); row.who:SetPoint("LEFT", 76, 0)
            row.who:SetWidth(145)
            row.itemText = UI.Label(row, "", "GameFontHighlightSmall"); row.itemText:SetPoint("LEFT", 226, 0)
            row.itemText:SetWidth(210)
            row.from = UI.Label(row, "", "GameFontDisableSmall"); row.from:SetPoint("LEFT", 441, 0)
            row.from:SetWidth(100)
            row:RegisterForClicks("LeftButtonUp", "RightButtonUp")
            row:SetScript("OnEnter", function(self)
                local r = self.item
                if not r or not GameTooltip then return end
                GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
                ns.Try(GameTooltip.SetHyperlink, GameTooltip, r.link:match("|H(item:.-)|h") or r.link)
                GameTooltip:Show()
            end)
            row:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)
            row:SetScript("OnClick", function(self, button)
                local r = self.item
                if not r then return end
                if button == "LeftButton" then
                    if IsModifiedClick and IsModifiedClick("CHATLINK") and ChatEdit_InsertLink then
                        ChatEdit_InsertLink(r.link)
                    end
                    return
                end
                UI.Menu(self, {
                    { title = r.c },
                    { text = "Whisper", fn = function() Whisper(r.full) end },
                    { text = "Link item in chat", fn = function()
                        if ChatEdit_InsertLink then ChatEdit_InsertLink(r.link) end
                    end },
                })
            end)
        end,
        update = function(row, r)
            row.when:SetText(Ago(r.at))
            row.who:SetText(r.c)
            row.who:SetTextColor(UI.ClassColor(r.class))
            row.itemText:SetText(r.link)
            row.from:SetText(SOURCE_TEXT[r.src] .. ((r.z and r.z ~= "") and (" - " .. r.z) or ""))
        end,
    })
    p.info = UI.Label(p, "", "GameFontDisableSmall")
    p.info:SetPoint("BOTTOMLEFT", 18, 10)
    p.info:SetWidth(UI.CW - 40)
end, function(p)
    local rows = GL.Rows()
    p.list:SetItems(rows)
    local total = #(Store() or {})
    p.info:SetText(total == 0 and ("Rare, epic and legendary items guildmates loot, craft or get from quests show here "
        .. "(from members running " .. ns.NAME .. ").") or
        string.format("%d of %d items. Hover for the tooltip, shift-click to link, right-click to whisper.", #rows, total))
end, nil, "Interface\\Icons\\INV_Misc_Bag_07")

ns.Command("gloot", "- the last rare-or-better items guildmates got", function()
    local list = Store() or {}
    if #list == 0 then ns.Print("no guild loot logged yet.") return end
    ns.Print("latest guild loot:")
    for i = #list, math.max(1, #list - 9), -1 do
        local e = list[i]
        print(string.format("   %s  %s - %s (%s)", Ago(e.at), e.c, e.link, SOURCE_TEXT[e.src] or "?"))
    end
end)

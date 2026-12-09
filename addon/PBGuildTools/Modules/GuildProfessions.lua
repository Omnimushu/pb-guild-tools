-- Guild professions: who has which profession at what skill, and "who can
-- make X?" searches. (Professions.lua reads your own; this shares them.)
--
-- Guild addon channel, prefix GLPro:
--   SK  <character> <skills "Name^Rank^Max~...">    one of my characters in this guild (alts too)
--   REQ                                           just logged in: send yours
--   Q   <id> <text>                               who knows a recipe matching text?
--   A   <id> <character> <profession> <recipes ~-joined>   answer (from the sender's account)
-- Skills are saved in PBGuildToolsDB.profs[guild][character] = { skills, at }.
local _, ns = ...

local PREFIX = "GLPro"
local SendAddon = (C_ChatInfo and C_ChatInfo.SendAddonMessage) or SendAddonMessage
local RegisterPrefix = (C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix) or RegisterAddonMessagePrefix
ns.Try(RegisterPrefix, PREFIX)

local MAX_ANSWERS = 8          -- recipe names per answer message
local ICON = "Interface\\Icons\\Trade_BlackSmithing"

local Profs = {}
ns.GuildProfs = Profs

---------------------------------------------------------------------------
-- Data
---------------------------------------------------------------------------
local function Guild() return IsInGuild() and GetGuildInfo("player") or nil end

local function Store()
    local g = Guild()
    if not g then return nil end
    ns.db.profs = ns.db.profs or {}
    ns.db.profs[g] = ns.db.profs[g] or {}
    return ns.db.profs[g]
end

-- Names in the guild roster right now.
local function RosterNames()
    local names = {}
    local total = GetNumGuildMembers and ns.Try(GetNumGuildMembers) or 0
    for i = 1, total do
        local full = ns.Try(GetGuildRosterInfo, i)
        if full then names[ns.NormalizeName(full)] = true end
    end
    return names
end

-- My characters (this WoW account) in this guild: { [name] = charData }. An alt
-- that joined since it last logged in still has no guild saved, so the roster counts too.
local function MyGuildChars()
    local g, out, roster = Guild(), {}, RosterNames()
    for _, c in pairs(ns.db.chars or {}) do
        if type(c) == "table" and c.name and (c.guild == g or c.name == ns.PlayerName() or roster[c.name]) then
            out[c.name] = c
        end
    end
    return out
end

local function ParseSkills(text)
    local list = {}
    for e in ((text or "") .. "~"):gmatch("([^~]*)~") do
        local name, rank, max = e:match("^([^%^]+)%^(%d*)%^?(%d*)")
        if name then list[#list + 1] = { name = name, rank = tonumber(rank) or 0, max = tonumber(max) or 0 } end
    end
    return list
end

-- A character's professions: { { name, rank, max }, ... } (empty if unknown).
-- My own characters are read from this account's data, so they show even
-- when I don't share them.
function Profs.SkillsOf(name)
    local mine = MyGuildChars()[name]
    if mine and mine.professions and mine.professions ~= "" then return ParseSkills(mine.professions) end
    local s = Store()
    local e = s and s[name]
    if e and e.skills then return ParseSkills(e.skills) end
    return {}
end

---------------------------------------------------------------------------
-- Sharing
---------------------------------------------------------------------------
local function Send(...)
    if not IsInGuild() then return end
    ns.Try(SendAddon, PREFIX, table.concat({ ... }, "\t"), "GUILD")
end

local function SendMine()
    if not ns.db.settings.shareProfessions then return end
    local s = Store()
    for name, c in pairs(MyGuildChars()) do
        if c.professions and c.professions ~= "" then
            if s then s[name] = { skills = c.professions, at = time() } end
            Send("SK", name, c.professions)
        end
    end
end

local function RefreshSoon()
    if Profs.queued then return end
    Profs.queued = true
    C_Timer.After(1, function()
        Profs.queued = false
        if ns.UI then
            ns.UI.Refresh("profs")
            ns.UI.Refresh("members")
        end
    end)
end

-- Search my own characters' recipes.
local function SearchMine(text)
    local found = {}                       -- { { char, prof, names = {} } }
    text = text:lower()
    for name, c in pairs(MyGuildChars()) do
        for prof, recipes in pairs(c.recipes or {}) do
            local hits = {}
            for _, rname in pairs(recipes) do
                if type(rname) == "string" and rname:lower():find(text, 1, true) then hits[#hits + 1] = rname end
            end
            if #hits > 0 then
                table.sort(hits)
                found[#found + 1] = { char = name, prof = prof, names = hits }
            end
        end
    end
    return found
end

local search = { id = nil, text = "", results = {} }   -- results: { char, via, prof, recipe }

local function AddResult(char, via, prof, recipe, viaFull)
    for _, r in ipairs(search.results) do
        if r.char == char and r.recipe == recipe then return end
    end
    search.results[#search.results + 1] = { char = char, via = via, viaFull = viaFull or via, prof = prof, recipe = recipe }
end

-- What people paste is often the recipe item, not the recipe:
-- "[Pattern: Runecloth Bag]" or "Formula: Enchant Chest - Minor Health".
-- The recipe is called what it makes, so drop the link and the prefix.
local RECIPE_PREFIXES = { "Pattern", "Plans", "Formula", "Recipe", "Schematic", "Manual", "Design" }

function Profs.CleanSearch(text)
    text = text or ""
    text = text:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")
    text = text:gsub("|H.-|h%[?(.-)%]?|h", "%1")
    text = strtrim((text:gsub("^%s*%[", ""):gsub("%]%s*$", "")))
    local colon = text:find(":", 1, true)
    if colon then
        local head = strtrim(text:sub(1, colon - 1)):lower()
        for _, p in ipairs(RECIPE_PREFIXES) do
            if head == p:lower() then return strtrim(text:sub(colon + 1)) end
        end
    end
    return text
end

function Profs.Search(text)
    text = Profs.CleanSearch(text)
    search = { id = tostring(math.random(100000, 999999)), text = text, results = {} }
    if #text < 3 then
        ns.Print("type at least 3 letters to search recipes.")
        return
    end
    for _, f in ipairs(SearchMine(text)) do
        for _, r in ipairs(f.names) do AddResult(f.char, ns.PlayerName(), f.prof, r) end
    end
    Send("Q", search.id, (text:gsub("\t", " ")))
    RefreshSoon()
end

function Profs.Results() return search end

local answering = {}
ns.On("CHAT_MSG_ADDON", function(_, prefix, text, channel, sender)
    if prefix ~= PREFIX or channel ~= "GUILD" or type(text) ~= "string" then return end
    local raw = Ambiguate and Ambiguate(sender, "none") or sender     -- what /whisper accepts
    local from = ns.NormalizeName(raw)
    if from == ns.PlayerName() then return end
    local f = { strsplit("\t", text) }
    local kind = f[1]
    if kind == "SK" then
        local s = Store()
        if s and f[2] and f[2] ~= "" then
            s[f[2]] = { skills = f[3] or "", at = time() }
            RefreshSoon()
        end
    elseif kind == "REQ" then
        if answering.req then return end
        answering.req = true
        C_Timer.After(1 + math.random() * 7, function() answering.req = nil SendMine() end)
    elseif kind == "Q" and ns.db.settings.shareProfessions then
        local id, q = f[2], f[3] or ""
        if #q < 3 or answering[id] then return end
        answering[id] = true
        for _, hit in ipairs(SearchMine(q)) do
            for i = 1, #hit.names, MAX_ANSWERS do
                local chunk = {}
                for k = i, math.min(i + MAX_ANSWERS - 1, #hit.names) do
                    chunk[#chunk + 1] = hit.names[k]:gsub("[\t~]", " ")
                end
                Send("A", id, hit.char, hit.prof, table.concat(chunk, "~"))
            end
        end
    elseif kind == "A" and f[2] == search.id then
        for r in ((f[5] or "") .. "~"):gmatch("([^~]*)~") do
            if r ~= "" then AddResult(f[3], from, f[4], r, raw) end
        end
        RefreshSoon()
    end
end)

local sent = false
ns.On("PLAYER_ENTERING_WORLD", function()
    if sent then return end
    sent = true
    C_Timer.After(15, function()          -- after Professions.lua has read the skills
        Send("REQ")
        SendMine()
    end)
end)
-- Joined a guild (or an alt was invited): share again once the roster has loaded.
local wasInGuild
ns.On("PLAYER_GUILD_UPDATE", function()
    local now = IsInGuild() and true or false
    if now and wasInGuild == false then C_Timer.After(10, SendMine) end
    wasInGuild = now
end)
ns.On("GUILD_ROSTER_UPDATE", function()
    -- an alt of mine showing up in the roster: put it in the list (and tell the guild)
    local s = Store()
    if not s or Profs.rosterQueued or not ns.db.settings.shareProfessions then return end
    for name, c in pairs(MyGuildChars()) do
        if c.professions and c.professions ~= "" and not s[name] then
            Profs.rosterQueued = true
            C_Timer.After(5, function() Profs.rosterQueued = false SendMine() RefreshSoon() end)
            return
        end
    end
end)

ns.On("SKILL_LINES_CHANGED", function()
    if Profs.skillQueued then return end
    Profs.skillQueued = true
    C_Timer.After(15, function() Profs.skillQueued = false SendMine() end)
end)

---------------------------------------------------------------------------
-- Rows for the section
---------------------------------------------------------------------------
local profFilter = ""

function Profs.Rows()
    local roster = {}
    if ns.Members then
        for _, m in ipairs(ns.Members.ReadAll()) do roster[m.name] = m end
    end
    local rows = {}
    local function person(name)
        local m = roster[name]
        return m and m.class, m and m.online or false, m and m.full or name
    end
    if search.text ~= "" and #search.text >= 3 then
        for _, r in ipairs(search.results) do
            local class, online, full = person(r.char)
            local via = r.via ~= r.char and r.via or nil
            rows[#rows + 1] = { name = r.char, via = via, viaFull = via and r.viaFull, prof = r.prof,
                                recipe = r.recipe, class = class, online = online, full = full }
        end
    else
        for name, entry in pairs(Store() or {}) do
            if roster[name] or not next(roster) then           -- left the guild: hide
                for _, p in ipairs(ParseSkills(entry.skills)) do
                    if profFilter == "" or p.name == profFilter then
                        local class, online, full = person(name)
                        rows[#rows + 1] = { name = name, prof = p.name, rank = p.rank, max = p.max,
                                            class = class, online = online, full = full }
                    end
                end
            end
        end
    end
    table.sort(rows, function(a, b)
        if a.online ~= b.online then return a.online end
        if (a.prof or "") ~= (b.prof or "") then return (a.prof or "") < (b.prof or "") end
        if (a.rank or 0) ~= (b.rank or 0) then return (a.rank or 0) > (b.rank or 0) end
        return a.name < b.name
    end)
    return rows
end

local function ProfessionOptions()
    local seen, opts = {}, { { text = "All professions", value = "" } }
    for _, entry in pairs(Store() or {}) do
        for _, p in ipairs(ParseSkills(entry.skills)) do
            if not seen[p.name] then
                seen[p.name] = true
                opts[#opts + 1] = { text = p.name, value = p.name }
            end
        end
    end
    table.sort(opts, function(a, b) if a.value == "" then return true elseif b.value == "" then return false end
        return a.text < b.text end)
    return opts
end

---------------------------------------------------------------------------
-- The section
---------------------------------------------------------------------------
local function Whisper(target, text)
    if ChatFrame_SendTell then return ChatFrame_SendTell(target) end
    if ChatFrameUtil and ChatFrameUtil.SendTell then return ChatFrameUtil.SendTell(target) end
    if ChatFrame_OpenChat then ChatFrame_OpenChat("/w " .. target .. " " .. (text or "")) end
end

ns.UI.AddTab("profs", "Professions", 38, function(p)
    local UI = ns.UI
    p.prof = UI.Dropdown(p, 140, ProfessionOptions, function(v) profFilter = v; UI.Refresh("profs") end)
    p.prof:SetPoint("TOPLEFT", 18, -9)
    p.prof:SetValue("", "All professions")
    p.search = UI.EditBox(p, 190, false, 60)
    p.search:SetPoint("LEFT", p.prof, "RIGHT", 18, 0)
    local hint = UI.Label(p.search, "Who can make...", "GameFontDisableSmall")
    hint:SetPoint("LEFT", 4, 0)
    p.search:SetScript("OnTextChanged", function(self) hint:SetShown((self:GetText() or "") == "") end)
    p.search:SetScript("OnEnterPressed", function(self)
        self:ClearFocus()
        Profs.Search(self:GetText())
    end)
    local go = UI.Button(p, "Search", 70)
    go:SetPoint("LEFT", p.search, "RIGHT", 6, 0)
    go:SetScript("OnClick", function() p.search:ClearFocus() Profs.Search(p.search:GetText()) end)
    local clear = UI.Button(p, "Clear", 60)
    clear:SetPoint("LEFT", go, "RIGHT", 4, 0)
    clear:SetScript("OnClick", function()
        p.search:SetText("")
        search = { id = nil, text = "", results = {} }
        UI.Refresh("profs")
    end)

    UI.Columns(p, {}, -40)
    p.h1 = UI.Label(p, "Member", "GameFontNormalSmall"); p.h1:SetPoint("TOPLEFT", 18, -40)
    p.h2 = UI.Label(p, "Profession", "GameFontNormalSmall"); p.h2:SetPoint("TOPLEFT", 200, -40)
    p.h3 = UI.Label(p, "Skill", "GameFontNormalSmall"); p.h3:SetPoint("TOPLEFT", 340, -40)

    p.list = UI.List(p, {
        rows = 22, rowHeight = 19, top = -58,
        build = function(row)
            row.name = UI.Label(row, "", "GameFontHighlightSmall")
            row.name:SetPoint("LEFT", 4, 0)
            row.name:SetWidth(178)
            row.prof = UI.Label(row, "", "GameFontHighlightSmall")
            row.prof:SetPoint("LEFT", 186, 0)
            row.prof:SetWidth(140)
            row.barBg = UI.Fill(row, 0, 0, 0, 0.5, "BORDER")
            row.barBg:SetPoint("LEFT", 326, 0)
            row.barBg:SetSize(150, 12)
            row.bar = UI.Fill(row, UI.ACCENT[1], UI.ACCENT[2], UI.ACCENT[3], 0.75, "ARTWORK")
            row.bar:SetPoint("LEFT", row.barBg, "LEFT")
            row.bar:SetHeight(12)
            row.skill = UI.Label(row, "", "GameFontHighlightSmall")
            row.skill:SetPoint("CENTER", row.barBg, "CENTER")
            row.recipe = UI.Label(row, "", "GameFontHighlightSmall")
            row.recipe:SetPoint("LEFT", 326, 0)
            row.recipe:SetWidth(215)
            row:RegisterForClicks("RightButtonUp")
            row:SetScript("OnClick", function(self)
                local r = self.item
                if not r then return end
                local items = { { title = r.name } }
                local target = r.viaFull or r.full          -- an alt's recipes: whisper whoever answered
                items[#items + 1] = { text = "Whisper " .. (r.via or r.name),
                                      fn = function() Whisper(target, r.recipe and ("can you make " .. r.recipe .. "?")) end }
                UI.Menu(self, items)
            end)
        end,
        update = function(row, r)
            local who = r.name .. (r.via and (" |cff808080(" .. r.via .. "'s alt)|r") or "")
            row.name:SetText(who)
            if r.online then row.name:SetTextColor(UI.ClassColor(r.class)) else row.name:SetTextColor(0.55, 0.55, 0.55) end
            row.prof:SetText(r.prof or "")
            local isSearch = r.recipe ~= nil
            row.recipe:SetShown(isSearch)
            row.barBg:SetShown(not isSearch)
            row.bar:SetShown(not isSearch and (r.rank or 0) > 0)
            row.skill:SetShown(not isSearch)
            if isSearch then
                row.recipe:SetText(r.recipe)
            else
                local max = (r.max or 0) > 0 and r.max or 300
                row.bar:SetWidth(math.max(1, 150 * math.min(1, (r.rank or 0) / max)))
                row.skill:SetText(string.format("%d / %d", r.rank or 0, r.max or 0))
            end
        end,
    })
    p.info = UI.Label(p, "", "GameFontDisableSmall")
    p.info:SetPoint("BOTTOMLEFT", 18, 10)
    p.info:SetWidth(UI.CW - 40)
end, function(p)
    local rows = Profs.Rows()
    p.list:SetItems(rows)
    local searching = search.text ~= "" and #search.text >= 3
    p.h3:SetText(searching and "Recipe" or "Skill")
    if searching then
        p.info:SetText(#rows > 0 and string.format("%d recipes matching \"%s\" (online members answer; right-click to whisper).",
            #rows, search.text) or string.format("Asking the guild who can make \"%s\"...", search.text))
    else
        p.info:SetText(#rows > 0 and "Right-click someone to whisper them. Members share this when they run "
            .. ns.NAME .. "." or "No professions shared yet. They appear as guildmates with " .. ns.NAME .. " log in.")
    end
end, nil, ICON)

ns.Command("whocan", "<recipe> - ask the guild who can make something", function(arg)
    Profs.Search(arg)
    C_Timer.After(4, function()
        local r = Profs.Results()
        if #r.results == 0 then ns.Print("nobody online knows a recipe matching \"" .. r.text .. "\".") return end
        ns.Print("can make \"" .. r.text .. "\":")
        for _, x in ipairs(r.results) do
            print(string.format("   %s (%s): %s", x.char, x.prof, x.recipe))
        end
    end)
end)

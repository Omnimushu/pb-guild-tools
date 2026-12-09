-- Members: the guild roster with spec and talents, filters, sorting, and a
-- right-click menu (whisper, invite, DKP).
--
-- Specs: every member with the addon shares their own talent split over the
-- hidden guild addon channel (prefix GLMem):
--   ME  <version> <spec> <talents "31/20/0"> <level>   my info (login, talent change, level up)
--   REQ                                               just logged in: please send yours
-- Saved in PBGuildToolsDB.members[guild][name] = { spec, talents, ver, at }, so
-- members show their last known spec while offline.
local _, ns = ...

local PREFIX = "GLMem"
local SendAddon = (C_ChatInfo and C_ChatInfo.SendAddonMessage) or SendAddonMessage
local RegisterPrefix = (C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix) or RegisterAddonMessagePrefix
ns.Try(RegisterPrefix, PREFIX)

local Members = {}
ns.Members = Members

---------------------------------------------------------------------------
-- My spec
---------------------------------------------------------------------------
-- GetTalentTabInfo has two shapes: classic (name, icon, points, ...) and
-- newer clients (id, name, description, icon, points, ...).
local function TabInfo(i)
    local r = { pcall(GetTalentTabInfo, i) }
    if not r[1] then return nil end
    if type(r[2]) == "number" and type(r[3]) == "string" then
        return r[3], tonumber(r[6]) or 0
    end
    if type(r[2]) == "string" then return r[2], tonumber(r[4]) or 0 end
end

-- From the talent trees: "Restoration", "0/11/40".
local function FromTalents()
    if not GetTalentTabInfo then return nil end
    local n = (GetNumTalentTabs and ns.Try(GetNumTalentTabs)) or 3
    local points, best, bestPts, total = {}, nil, -1, 0
    for i = 1, n do
        local name, pts = TabInfo(i)
        if not name then break end
        points[#points + 1] = pts
        total = total + pts
        if pts > bestPts then best, bestPts = name, pts end
    end
    if #points == 0 or total == 0 then return nil end
    return best, table.concat(points, "/")
end

-- From a newer client's chosen specialization (no point split).
local function FromSpecialization()
    local getSpec = GetSpecialization or (C_SpecializationInfo and C_SpecializationInfo.GetSpecialization)
    local getInfo = GetSpecializationInfo or (C_SpecializationInfo and C_SpecializationInfo.GetSpecializationInfo)
    local i = getSpec and ns.Try(getSpec)
    if type(i) ~= "number" or i < 1 or not getInfo then return nil end
    local _, name = ns.Try(getInfo, i)
    if type(name) == "string" and name ~= "" then return name end
end

-- The newer talent system (Forever): one tree per class holding all three
-- classic trees. Group its talents into the three trees, by sub-tree if the
-- game labels them, else by position (left / middle / right, the classic
-- tab order), and count the points in each.
-- Returns { {points=, minX=, maxX=, nodes=}, ... } left to right, or nil.
local function TraitGroups()
    if not (C_ClassTalents and C_ClassTalents.GetActiveConfigID and C_Traits and C_Traits.GetConfigInfo
            and C_Traits.GetTreeNodes and C_Traits.GetNodeInfo) then return nil end
    local cfg = C_ClassTalents.GetActiveConfigID()
    local info = cfg and C_Traits.GetConfigInfo(cfg)
    local tree = info and info.treeIDs and info.treeIDs[1]
    if not tree then return nil end
    local nodes, subs, nSubs = {}, {}, 0
    for _, nodeID in ipairs(C_Traits.GetTreeNodes(tree) or {}) do
        local n = C_Traits.GetNodeInfo(cfg, nodeID)
        if type(n) == "table" and n.ID and n.ID ~= 0 then
            local node = { x = tonumber(n.posX) or 0, sub = n.subTreeID,
                           rank = tonumber(n.activeRank) or tonumber(n.ranksPurchased) or 0 }
            nodes[#nodes + 1] = node
            if node.sub and node.sub ~= 0 and not subs[node.sub] then subs[node.sub] = true nSubs = nSubs + 1 end
        end
    end
    if #nodes == 0 then return nil end

    local groups = {}
    local function add(key, node)
        local g = groups[key]
        if not g then
            g = { points = 0, minX = node.x, maxX = node.x, nodes = 0 }
            groups[key] = g
        end
        g.points = g.points + node.rank
        g.nodes = g.nodes + 1
        g.minX, g.maxX = math.min(g.minX, node.x), math.max(g.maxX, node.x)
    end
    if nSubs == 3 then
        for _, node in ipairs(nodes) do if node.sub and node.sub ~= 0 then add(node.sub, node) end end
    else
        -- Three columns: split at the two widest gaps between talent positions.
        local xs, seen = {}, {}
        for _, node in ipairs(nodes) do
            if not seen[node.x] then seen[node.x] = true xs[#xs + 1] = node.x end
        end
        table.sort(xs)
        if #xs < 3 then return nil end
        local gaps = {}
        for i = 2, #xs do gaps[#gaps + 1] = { at = (xs[i - 1] + xs[i]) / 2, size = xs[i] - xs[i - 1] } end
        table.sort(gaps, function(a, b) return a.size > b.size end)
        local cut1, cut2 = math.min(gaps[1].at, gaps[2].at), math.max(gaps[1].at, gaps[2].at)
        for _, node in ipairs(nodes) do
            add(node.x < cut1 and 1 or node.x < cut2 and 2 or 3, node)
        end
    end
    local list = {}
    for _, g in pairs(groups) do list[#list + 1] = g end
    if #list ~= 3 then return nil end
    table.sort(list, function(a, b) return a.minX < b.minX end)
    return list
end

local function FromTraits()
    local groups = TraitGroups()
    if not groups then return nil end
    local _, classToken = UnitClass("player")
    local names = Members.CLASS_SPECS and Members.CLASS_SPECS[classToken]
    if not names then return nil end
    local best, total, points = 1, 0, {}
    for i, g in ipairs(groups) do
        points[i] = g.points
        total = total + g.points
        if g.points > groups[best].points then best = i end
    end
    if total == 0 then return nil end
    return names[best], table.concat(points, "/")
end

-- Some clients answer with the class ("Paladin") where a spec should be:
-- that's no spec at all.
local function RealSpec(name)
    if type(name) ~= "string" or name == "" then return false end
    local low = name:lower()
    local className, classToken = UnitClass("player")
    return low ~= (className or ""):lower() and low ~= (classToken or ""):lower()
end

-- Read from the game, or nil, nil.
function Members.AutoSpec()
    local ok, spec, talents = pcall(FromTalents)
    if ok and RealSpec(spec) then return spec, talents end
    ok, spec, talents = pcall(FromTraits)
    if ok and RealSpec(spec) then return spec, talents end
    ok, spec = pcall(FromSpecialization)
    if ok and RealSpec(spec) then return spec, nil end
    return nil, nil
end

-- "Restoration", "0/11/40". A spec the player picked by hand wins over the
-- talents (the point split is still shown when it can be read).
function Members.MySpec()
    local spec, talents = Members.AutoSpec()
    local manual = ns.cdb and ns.cdb.spec
    if manual and manual ~= "" then return manual, talents end
    return spec, talents
end

-- Spec names by class, for picking one by hand.
Members.CLASS_SPECS = {
    WARRIOR = { "Arms", "Fury", "Protection" },
    PALADIN = { "Holy", "Protection", "Retribution" },
    HUNTER = { "Beast Mastery", "Marksmanship", "Survival" },
    ROGUE = { "Assassination", "Combat", "Subtlety" },
    PRIEST = { "Discipline", "Holy", "Shadow" },
    SHAMAN = { "Elemental", "Enhancement", "Restoration" },
    MAGE = { "Arcane", "Fire", "Frost" },
    WARLOCK = { "Affliction", "Demonology", "Destruction" },
    DRUID = { "Balance", "Feral", "Restoration" },
}

---------------------------------------------------------------------------
-- Sharing
---------------------------------------------------------------------------
local function Store()
    local g = IsInGuild() and GetGuildInfo("player")
    if not g then return nil end
    ns.db.members = ns.db.members or {}
    ns.db.members[g] = ns.db.members[g] or {}
    return ns.db.members[g]
end
Members.Store = Store

local function Send(...)
    if not IsInGuild() then return end
    ns.Try(SendAddon, PREFIX, table.concat({ ... }, "\t"), "GUILD")
end

local function SendMine()
    local spec, talents = Members.MySpec()
    local s = Store()
    if s then s[ns.PlayerName()] = { spec = spec, talents = talents, ver = ns.VERSION, at = time() } end
    Send("ME", ns.VERSION, spec or "", talents or "", UnitLevel("player") or 0)
end

local refreshQueued = false
local function RefreshSoon()
    if refreshQueued then return end
    refreshQueued = true
    C_Timer.After(1, function()
        refreshQueued = false
        if ns.UI then ns.UI.Refresh("members") end
    end)
end

local replyQueued = false
ns.On("CHAT_MSG_ADDON", function(_, prefix, text, channel, sender)
    if prefix ~= PREFIX or channel ~= "GUILD" or type(text) ~= "string" then return end
    local from = ns.NormalizeName(Ambiguate and Ambiguate(sender, "none") or sender)
    if from == ns.PlayerName() then return end
    local f = { strsplit("\t", text) }
    if f[1] == "ME" then
        local s = Store()
        if s then
            s[from] = { spec = f[3] ~= "" and f[3] or nil, talents = f[4] ~= "" and f[4] or nil,
                        ver = f[2], at = time() }
            RefreshSoon()
        end
    elseif f[1] == "REQ" and not replyQueued then
        replyQueued = true                       -- one answer, a moment later (not all at once)
        C_Timer.After(1 + math.random() * 7, function()
            replyQueued = false
            SendMine()
        end)
    end
end)

local sentAtLogin = false
ns.On("PLAYER_ENTERING_WORLD", function()
    if sentAtLogin then return end
    sentAtLogin = true
    C_Timer.After(5, function()
        Send("REQ")
        SendMine()
    end)
end)

local changeQueued = false
local function TalentsChanged()
    if changeQueued then return end
    changeQueued = true
    C_Timer.After(3, function()
        changeQueued = false
        SendMine()
        RefreshSoon()
    end)
end
for _, ev in ipairs({ "CHARACTER_POINTS_CHANGED", "PLAYER_TALENT_UPDATE", "PLAYER_LEVEL_UP" }) do
    ns.On(ev, TalentsChanged)
end

-- spec: a name, or nil / "" to go back to reading it from talents.
function Members.SetMySpec(spec)
    spec = spec and strtrim(spec):sub(1, 24) or ""
    ns.cdb.spec = spec ~= "" and spec or nil
    SendMine()
    RefreshSoon()
    return ns.cdb.spec
end

function Members.ChooseSpec(owner)
    local _, class = UnitClass("player")
    local items = { { title = "My spec" } }
    local auto = Members.AutoSpec()
    items[#items + 1] = { text = "From my talents" .. (auto and (" (" .. auto .. ")") or " (can't read them)"),
                          fn = function() Members.SetMySpec(nil) end }
    for _, name in ipairs(Members.CLASS_SPECS[class] or {}) do
        items[#items + 1] = { text = name, fn = function() Members.SetMySpec(name) end }
    end
    ns.UI.Menu(owner, items)
end

---------------------------------------------------------------------------
-- Reading the roster
---------------------------------------------------------------------------
local filter = { text = "", class = "", rank = "", online = false }
local sortKey, sortDesc = "rank", false

local function LastOnlineDays(i, online)
    if online then return 0 end
    local y, m, d = ns.Try(GetGuildRosterLastOnline, i)
    return (y or 0) * 365 + (m or 0) * 30 + (d or 0)
end

function Members.ReadAll()
    local list, shared = {}, Store() or {}
    for i = 1, (ns.Try(GetNumGuildMembers) or 0) do
        local full, rank, rankIndex, level, className, zone, note, officerNote, online, _, class =
            ns.Try(GetGuildRosterInfo, i)
        local name = ns.NormalizeName(full)
        if name then
            local info = shared[name] or {}
            if name == ns.PlayerName() then           -- me: read live, not what was last sent
                local spec, talents = Members.MySpec()
                info = { spec = spec, talents = talents, ver = ns.VERSION }
            end
            local profs = ns.GuildProfs and ns.GuildProfs.SkillsOf(name) or {}
            list[#list + 1] = {
                name = name, full = full, rank = rank or "", rankIndex = rankIndex or 99, level = level or 0,
                className = className or "", class = class, zone = zone or "", note = note or "",
                officerNote = officerNote or "", online = online and true or false,
                days = LastOnlineDays(i, online), spec = info.spec, talents = info.talents, ver = info.ver,
                profs = profs,
            }
        end
    end
    return list
end

-- Profession icons; secondary ones (Cooking, Fishing, First Aid) are only
-- listed in the tooltip and details, so the row shows the two main ones.
local PROF_ICONS = {
    Alchemy = "Trade_Alchemy", Blacksmithing = "Trade_BlackSmithing", Enchanting = "Trade_Engraving",
    Engineering = "Trade_Engineering", Herbalism = "Trade_Herbalism", Leatherworking = "Trade_LeatherWorking",
    Mining = "Trade_Mining", Skinning = "INV_Misc_Pelt_Wolf_01", Tailoring = "Trade_Tailoring",
}
local SECONDARY = { Cooking = true, Fishing = true, ["First Aid"] = true }

function Members.ProfIcon(name)
    return PROF_ICONS[name] and ("Interface\\Icons\\" .. PROF_ICONS[name]) or nil
end

-- Main professions first, then secondary, each by skill (highest first).
local function SortedProfs(list)
    local out = {}
    for _, p in ipairs(list or {}) do out[#out + 1] = p end
    table.sort(out, function(a, b)
        local sa, sb = SECONDARY[a.name] and 1 or 0, SECONDARY[b.name] and 1 or 0
        if sa ~= sb then return sa < sb end
        if a.rank ~= b.rank then return a.rank > b.rank end
        return a.name < b.name
    end)
    return out
end

-- "Blacksmithing 153/225, Mining 175/225, Cooking 127/150"
function Members.ProfText(list)
    local parts = {}
    for _, p in ipairs(SortedProfs(list)) do
        parts[#parts + 1] = p.name .. (p.rank > 0 and (" " .. p.rank .. (p.max > 0 and ("/" .. p.max) or "")) or "")
    end
    return table.concat(parts, ", ")
end

local function Matches(m)
    if filter.online and not m.online then return false end
    if filter.class ~= "" and m.class ~= filter.class then return false end
    if filter.rank ~= "" and m.rank ~= filter.rank then return false end
    if filter.text ~= "" then
        local t = filter.text:lower()
        local profs = {}
        for _, pr in ipairs(m.profs or {}) do profs[#profs + 1] = pr.name end
        local hay = (m.name .. " " .. (m.spec or "") .. " " .. m.zone .. " " .. m.note .. " "
            .. table.concat(profs, " ")):lower()
        if not hay:find(t, 1, true) then return false end
    end
    return true
end

local SORTS = {
    name = function(m) return m.name:lower() end,
    level = function(m) return m.level end,
    spec = function(m) return (m.spec or "~"):lower() end,
    profs = function(m)
        local first = SortedProfs(m.profs)[1]
        return first and first.name:lower() or "~"
    end,
    rank = function(m) return m.rankIndex end,
    zone = function(m) return m.online and m.zone:lower() or string.format("~%05d", m.days or 0) end,
}

local function Sorted(list)
    local key = SORTS[sortKey] or SORTS.rank
    table.sort(list, function(a, b)
        if a.online ~= b.online then return a.online end         -- online first, always
        local ka, kb = key(a), key(b)
        if ka ~= kb then
            if sortDesc then return ka > kb end
            return ka < kb
        end
        return a.name < b.name
    end)
    return list
end

---------------------------------------------------------------------------
-- Actions
---------------------------------------------------------------------------
local function Whisper(target)
    if ChatFrame_SendTell then return ChatFrame_SendTell(target) end
    if ChatFrameUtil and ChatFrameUtil.SendTell then return ChatFrameUtil.SendTell(target) end
    if ChatFrame_OpenChat then ChatFrame_OpenChat("/w " .. target .. " ") end
end

local function Invite(target)
    local fn = (C_PartyInfo and C_PartyInfo.InviteUnit) or InviteUnit
    if fn then ns.Try(fn, target) end
end

local function RowMenu(row, m)
    local items = { { title = m.name } }
    items[#items + 1] = { text = "Whisper", fn = function() Whisper(m.full) end }
    if m.online and m.name ~= ns.PlayerName() then
        items[#items + 1] = { text = "Invite to group", fn = function() Invite(m.full) end }
    end
    if ns.CanChangeDkp and ns.CanChangeDkp() and ns.DkpWindow then
        items[#items + 1] = { text = "Add / remove DKP", fn = function() ns.DkpWindow.Open(m.name) end }
    end
    ns.UI.Menu(row, items)
end

---------------------------------------------------------------------------
-- The section
---------------------------------------------------------------------------
local selected

local function Detail(p, m)
    p.setSpec:SetShown(m ~= nil and m.name == ns.PlayerName())
    if not m then
        p.detail:SetText("|cff808080Click a member for details. Right-click: whisper, invite"
            .. ((ns.CanChangeDkp and ns.CanChangeDkp()) and ", DKP" or "") .. ".|r")
        return
    end
    local lines = {}
    local r, g, b = ns.UI.ClassColor(m.class)
    lines[1] = string.format("|cff%02x%02x%02x%s|r  level %d %s  -  %s",
        math.floor(r * 255), math.floor(g * 255), math.floor(b * 255), m.name,
        m.level, m.className, m.rank)
    lines[2] = (m.spec and ("Spec: |cffffffff" .. m.spec .. "|r (" .. (m.talents or "") .. ")") or "Spec: |cff808080unknown|r")
        .. "   " .. (m.online and ("|cff33ff33online|r in " .. m.zone)
            or ("last online " .. (m.days == 0 and "today" or (m.days .. " days ago"))))
    local profs = Members.ProfText(m.profs)
    lines[#lines + 1] = "Professions: " .. (profs ~= "" and ("|cffffffff" .. profs .. "|r")
        or "|cff808080unknown (shared by members with " .. ns.NAME .. ")|r")
    if m.note ~= "" then lines[#lines + 1] = "Note: |cffffffff" .. m.note .. "|r" end
    local canOfficer = C_GuildInfo and C_GuildInfo.CanViewOfficerNote and ns.Try(C_GuildInfo.CanViewOfficerNote)
    if canOfficer and m.officerNote ~= "" then lines[#lines + 1] = "Officer note: |cffffffff" .. m.officerNote .. "|r" end
    lines[#lines + 1] = m.ver and ("|cff808080" .. ns.NAME .. " v" .. m.ver .. "|r")
        or ("|cff808080No " .. ns.NAME .. " seen (spec unknown)|r")
    if m.name == ns.PlayerName() then
        lines[#lines] = lines[#lines] .. "   |cff808080Spec comes from your talents; wrong or unknown? Use Set my spec.|r"
    end
    p.detail:SetText(table.concat(lines, "\n"))
end

local function OptionsFrom(list, field, labelField, allText)
    local seen, opts = {}, { { text = allText, value = "" } }
    for _, m in ipairs(list) do
        local v = m[field]
        if v and v ~= "" and not seen[v] then
            seen[v] = true
            opts[#opts + 1] = { text = m[labelField] ~= "" and m[labelField] or v, value = v, order = m.rankIndex }
        end
    end
    table.sort(opts, function(a, b)
        if a.value == "" or b.value == "" then return a.value == "" end
        if field == "rank" then return (a.order or 0) < (b.order or 0) end
        return a.text < b.text
    end)
    return opts
end

local cache = {}

ns.UI.AddTab("members", "Members", 30, function(p)
    local UI = ns.UI
    -- filters
    local search = UI.EditBox(p, 130, false, 40)
    search:SetPoint("TOPLEFT", 22, -10)
    local hint = UI.Label(search, "Search...", "GameFontDisableSmall")
    hint:SetPoint("LEFT", 4, 0)
    search:SetScript("OnTextChanged", function(self)
        filter.text = self:GetText() or ""
        hint:SetShown(filter.text == "")
        UI.Refresh("members")
    end)
    p.class = UI.Dropdown(p, 110, function() return OptionsFrom(cache, "class", "className", "All classes") end,
        function(v) filter.class = v; UI.Refresh("members") end)
    p.class:SetPoint("LEFT", search, "RIGHT", 10, 0)
    p.class:SetValue("", "All classes")
    p.rank = UI.Dropdown(p, 110, function() return OptionsFrom(cache, "rank", "rank", "All ranks") end,
        function(v) filter.rank = v; UI.Refresh("members") end)
    p.rank:SetPoint("LEFT", p.class, "RIGHT", 6, 0)
    p.rank:SetValue("", "All ranks")
    p.online = UI.Check(p, "Online", function(v) filter.online = v; UI.Refresh("members") end)
    p.online:SetPoint("LEFT", p.rank, "RIGHT", 8, 0)
    p.online.label:SetWidth(60)

    -- sortable column headings
    local heads = { { "Name", 18, "name" }, { "Lvl", 182, "level" }, { "Spec", 215, "spec" },
                    { "Profs", 326, "profs" }, { "Rank", 380, "rank" }, { "Zone / last online", 466, "zone" } }
    UI.Columns(p, {}, -40)
    p.heads = {}
    for _, h in ipairs(heads) do
        local b = CreateFrame("Button", nil, p)
        b:SetSize(h[3] == "profs" and 46 or 100, 14)
        b:SetPoint("TOPLEFT", h[2], -40)
        b.text = UI.Label(b, h[1], "GameFontNormalSmall")
        b.text:SetPoint("LEFT")
        b:SetScript("OnClick", function()
            if sortKey == h[3] then sortDesc = not sortDesc else sortKey, sortDesc = h[3], false end
            UI.Refresh("members")
        end)
        b.key, b.label = h[3], h[1]
        p.heads[#p.heads + 1] = b
    end

    p.list = UI.List(p, {
        rows = 20, rowHeight = 18, top = -58,
        build = function(row)
            row.name = UI.Label(row, "", "GameFontHighlightSmall")
            row.name:SetPoint("LEFT", 4, 0)
            row.name:SetWidth(150)
            row.addon = row:CreateTexture(nil, "ARTWORK")
            row.addon:SetTexture("Interface\\AddOns\\PBGuildTools\\Media\\logo64")
            row.addon:SetSize(11, 11)
            row.addon:SetPoint("LEFT", 152, 0)
            row.level = UI.Label(row, "", "GameFontHighlightSmall")
            row.level:SetPoint("LEFT", 168, 0)
            row.spec = UI.Label(row, "", "GameFontHighlightSmall")
            row.spec:SetPoint("LEFT", 201, 0)
            row.spec:SetWidth(108)
            row.profIcons = {}
            for k = 1, 2 do
                local icon = row:CreateTexture(nil, "ARTWORK")
                icon:SetSize(14, 14)
                icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
                icon:SetPoint("LEFT", 312 + (k - 1) * 17, 0)
                row.profIcons[k] = icon
            end
            row.rank = UI.Label(row, "", "GameFontDisableSmall")
            row.rank:SetPoint("LEFT", 366, 0)
            row.rank:SetWidth(84)
            row.zone = UI.Label(row, "", "GameFontDisableSmall")
            row.zone:SetPoint("LEFT", 452, 0)
            row.zone:SetWidth(100)
            -- hover: professions with skill levels
            row:SetScript("OnEnter", function(self)
                local m = self.item
                if not (m and GameTooltip and #(m.profs or {}) > 0) then return end
                GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
                GameTooltip:AddLine(m.name)
                for _, pr in ipairs(SortedProfs(m.profs)) do
                    GameTooltip:AddDoubleLine(pr.name, pr.max > 0 and (pr.rank .. "/" .. pr.max) or tostring(pr.rank),
                        1, 1, 1, 1, 0.82, 0)
                end
                GameTooltip:Show()
            end)
            row:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)
            row.sel = UI.Fill(row, UI.ACCENT[1], UI.ACCENT[2], UI.ACCENT[3], 0.25, "BORDER")
            row.sel:SetAllPoints()
            row:RegisterForClicks("LeftButtonUp", "RightButtonUp")
            row:SetScript("OnClick", function(self, button)
                local m = self.item
                if not m then return end
                if button == "RightButton" then return RowMenu(self, m) end
                selected = m.name
                UI.Refresh("members")
            end)
        end,
        update = function(row, m)
            row.name:SetText(m.name)
            if m.online then row.name:SetTextColor(UI.ClassColor(m.class)) else row.name:SetTextColor(0.55, 0.55, 0.55) end
            row.addon:SetShown(m.ver ~= nil)
            row.level:SetText(m.level)
            row.spec:SetText(m.spec and (m.spec .. " |cff808080" .. (m.talents or "") .. "|r") or "|cff606060-|r")
            local k = 0
            for _, pr in ipairs(SortedProfs(m.profs)) do
                local tex = Members.ProfIcon(pr.name)
                if tex and k < 2 then
                    k = k + 1
                    row.profIcons[k]:SetTexture(tex)
                end
            end
            for j = 1, 2 do row.profIcons[j]:SetShown(j <= k) end
            row.rank:SetText(m.rank)
            row.zone:SetText(m.online and m.zone or (m.days == 0 and "today" or (m.days .. "d ago")))
            row.sel:SetShown(m.name == selected)
        end,
    })

    -- details of the clicked member
    local box = UI.Fill(p, 1, 1, 1, 0.04)
    box:SetPoint("TOPLEFT", 12, -436)
    box:SetPoint("BOTTOMRIGHT", -12, 6)
    p.detail = UI.Label(p, "", "GameFontHighlightSmall")
    p.detail:SetPoint("TOPLEFT", 20, -443)
    p.detail:SetWidth(UI.CW - 50)
    p.detail:SetJustifyV("TOP")
    p.setSpec = UI.Button(p, "Set my spec", 100, 20)
    p.setSpec:SetPoint("TOPRIGHT", -18, -441)
    p.setSpec:SetScript("OnClick", function(self) Members.ChooseSpec(self) end)
    p.setSpec:Hide()
    p.count = UI.Label(p, "", "GameFontDisableSmall")
    p.count:SetPoint("TOPRIGHT", -16, -422)
    p.count:SetJustifyH("RIGHT")
end, function(p)
    if not IsInGuild() then
        p.list:SetItems({})
        p.count:SetText("")
        p.detail:SetText("You're not in a guild.")
        return
    end
    if C_GuildInfo and C_GuildInfo.GuildRoster then ns.Try(C_GuildInfo.GuildRoster) elseif GuildRoster then ns.Try(GuildRoster) end
    cache = Members.ReadAll()
    local shown, sel = {}, nil
    for _, m in ipairs(cache) do
        if Matches(m) then shown[#shown + 1] = m end
        if m.name == selected then sel = m end
    end
    p.list:SetItems(Sorted(shown))
    p.count:SetText(string.format("%d of %d shown", #shown, #cache))
    for _, b in ipairs(p.heads) do
        b.text:SetText(b.label .. (b.key == sortKey and (sortDesc and " v" or " ^") or ""))
    end
    Detail(p, sel)
end)

ns.On("GUILD_ROSTER_UPDATE", function() RefreshSoon() end)

-- What the game gives back, for when the spec can't be read.
local function SpecDebug()
    local out = {}
    local function show(...)
        local parts = {}
        for i = 1, select("#", ...) do parts[#parts + 1] = tostring((select(i, ...))) end
        return table.concat(parts, ", ")
    end
    out[#out + 1] = "GetNumTalentTabs: " .. (GetNumTalentTabs and show(pcall(GetNumTalentTabs)) or "missing")
    for i = 1, 3 do
        out[#out + 1] = "GetTalentTabInfo(" .. i .. "): " .. (GetTalentTabInfo and show(pcall(GetTalentTabInfo, i)) or "missing")
    end
    local getSpec = GetSpecialization or (C_SpecializationInfo and C_SpecializationInfo.GetSpecialization)
    out[#out + 1] = "GetSpecialization: " .. (getSpec and show(pcall(getSpec)) or "missing")
    local getInfo = GetSpecializationInfo or (C_SpecializationInfo and C_SpecializationInfo.GetSpecializationInfo)
    local ok, i = pcall(getSpec or error)
    if getInfo and ok and type(i) == "number" then
        out[#out + 1] = "GetSpecializationInfo(" .. i .. "): " .. show(pcall(getInfo, i))
    end
    out[#out + 1] = "Talent trees read as: " .. show(pcall(FromTalents))
    -- Newer talent systems (Forever has no classic GetTalentTabInfo).
    local function has(t, name) return (t and t[name]) and "yes" or "no" end
    out[#out + 1] = "GetNumTalents " .. has(_G, "GetNumTalents") .. ", GetTalentInfo " .. has(_G, "GetTalentInfo")
        .. ", C_ClassTalents " .. has(_G, "C_ClassTalents") .. ", C_Traits " .. has(_G, "C_Traits")
        .. ", C_SpecializationInfo " .. has(_G, "C_SpecializationInfo") .. ", C_Talent " .. has(_G, "C_Talent")
    if GetTalentInfo then
        out[#out + 1] = "GetTalentInfo(1,1): " .. show(pcall(GetTalentInfo, 1, 1))
        out[#out + 1] = "GetTalentInfo(1): " .. show(pcall(GetTalentInfo, 1))
    end
    if C_ClassTalents and C_ClassTalents.GetActiveConfigID then
        local okc, cfg = pcall(C_ClassTalents.GetActiveConfigID)
        out[#out + 1] = "Active talent config: " .. show(okc, cfg)
        if okc and cfg and C_Traits and C_Traits.GetConfigInfo then
            local oki, info = pcall(C_Traits.GetConfigInfo, cfg)
            if oki and type(info) == "table" then
                out[#out + 1] = "  name " .. tostring(info.name) .. ", trees "
                    .. table.concat(info.treeIDs or {}, ",")
            end
        end
    end
    local okg, groups = pcall(TraitGroups)
    if not okg then
        out[#out + 1] = "Talent groups: error " .. tostring(groups)
    elseif not groups then
        out[#out + 1] = "Talent groups: couldn't split the tree into three"
    else
        for i, g in ipairs(groups) do
            out[#out + 1] = string.format("Talent group %d: %d points, %d talents, x %s-%s",
                i, g.points, g.nodes, tostring(g.minX), tostring(g.maxX))
        end
    end
    out[#out + 1] = "Talent tree read as: " .. show(pcall(FromTraits))
    return out
end

ns.Command("spec", "- your spec as the guild sees it; spec <name> to set it by hand, spec auto, spec debug",
    function(rest)
        rest = strtrim(rest or "")
        local low = rest:lower()
        if low == "debug" then
            for _, line in ipairs(SpecDebug()) do ns.Print(line) end
            return
        elseif low == "auto" then
            Members.SetMySpec(nil)
        elseif rest ~= "" then
            Members.SetMySpec(rest)
        end
        local spec, talents = Members.MySpec()
        local auto = Members.AutoSpec()
        ns.Print(spec and ("spec: " .. spec .. (talents and (" (" .. talents .. ")") or "")
                .. (ns.cdb.spec and " - set by hand (/pbgt spec auto to use your talents)" or " - from your talents"))
            or ("can't read your talents" .. (auto and "" or " on this client")
                .. ". Set it with /pbgt spec <name>, or Set my spec in Members."))
    end)

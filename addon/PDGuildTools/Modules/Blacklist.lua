-- Blacklist: players the guild doesn't want to group with or invite again
-- (guild hoppers, trouble in dungeon groups...). Shared with the whole guild.
--
-- Anyone can add a player with a reason (their name is recorded); the person who
-- added them or an officer can remove them. Warnings when a blacklisted player
-- joins your group, invites you, or is invited to / joins the guild, plus a
-- tooltip line. Officers' addons add guild hoppers by themselves: anyone who
-- leaves within HOPPER_DAYS of joining.
--
-- Guild addon channel, prefix GLBan:
--   ADD    n r by at [a=left]     added or changed (a=left: added automatically)
--   DEL    n by at                removed
--   REQ    h                      just logged in: digest of what I have
--   ENTRY  n r by at a [x=1]      answer to REQ (x=1: removed)
-- Saved in PDGuildToolsDB.blacklist[guild][key] = { name, reason, by, at, auto, deleted }.
-- Removed entries are kept (deleted = true) for KEEP_REMOVED so catch-up answers
-- from members who missed the removal don't bring them back.
local _, ns = ...

local PREFIX = "GLBan"
local SendAddon = (C_ChatInfo and C_ChatInfo.SendAddonMessage) or SendAddonMessage
local RegisterPrefix = (C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix) or RegisterAddonMessagePrefix
ns.Try(RegisterPrefix, PREFIX)

local HOPPER_DAYS = 7
local KEEP_REMOVED = 60 * 86400
local MAX_REASON = 80
local WARN_AGAIN = 30 * 60        -- seconds before warning about the same player again

local BL = {}
ns.Blacklist = BL

---------------------------------------------------------------------------
-- Data
---------------------------------------------------------------------------
local function Key(name) return (tostring(name or ""):gsub("[%s%-]", ""):lower()) end

local function Guild() return IsInGuild() and GetGuildInfo("player") or nil end

local function List()
    local g = Guild()
    if not g then return nil end
    ns.db.blacklist = ns.db.blacklist or {}
    ns.db.blacklist[g] = ns.db.blacklist[g] or {}
    return ns.db.blacklist[g]
end

function BL.Get(name)
    local e = (List() or {})[Key(name)]
    if e and not e.deleted then return e end
end

function BL.All()
    local out = {}
    for _, e in pairs(List() or {}) do if not e.deleted then out[#out + 1] = e end end
    table.sort(out, function(a, b) return (a.at or 0) > (b.at or 0) end)
    return out
end

-- "kali  hirashi" -> "Kali Hirashi"
local function Pretty(name)
    name = strtrim(ns.NormalizeName(name) or ""):gsub("%s+", " ")
    return (name:gsub("(%a)([%w']*)", function(a, b) return a:upper() .. b:lower() end))
end

local function MyNames()
    local mine = { [Key(ns.PlayerName())] = true }
    for key in pairs(ns.db.chars or {}) do mine[Key((key:gsub("%-[^%-]*$", "")))] = true end
    return mine
end

local function Clean(text)
    text = strtrim(tostring(text or ""):gsub("[|;=%^~\r\n]", " ")):sub(1, MAX_REASON)
    return text ~= "" and text or nil
end

local function IsOfficer(name)
    if name then return ns.Feed and ns.Feed.IsOfficer and ns.Feed.IsOfficer(name) or false end
    return ns.CanChangeDkp and ns.CanChangeDkp() or false
end

-- Newer "at" wins, removals included.
local function Merge(e)
    local list = List()
    if not list or not e.name or e.name == "" then return false end
    local k = Key(e.name)
    local cur = list[k]
    if cur and (cur.at or 0) >= (e.at or 0) then return false end
    list[k] = e
    return true
end

local function Prune()
    for k, e in pairs(List() or {}) do
        if e.deleted and (e.at or 0) < time() - KEEP_REMOVED then List()[k] = nil end
    end
end

local function Digest()
    Prune()
    local n, sum = 0, 0
    for _, e in pairs(List() or {}) do n, sum = n + 1, sum + (e.at or 0) end
    return string.format("%x.%x", n, sum % 2147483647)
end

---------------------------------------------------------------------------
-- Network (throttled: the game limits addon messages per prefix)
---------------------------------------------------------------------------
local queue, tokens, pumping = {}, 6, false

local function Pump()
    tokens = math.min(6, tokens + 0.5)
    while #queue > 0 and tokens >= 1 do
        if not IsInGuild() then wipe(queue) break end
        ns.Try(SendAddon, PREFIX, table.remove(queue, 1), "GUILD")
        tokens = tokens - 1
    end
    pumping = #queue > 0
    if pumping then C_Timer.After(0.5, Pump) end
end

local function Broadcast(kind, fields)
    if not IsInGuild() then return end
    queue[#queue + 1] = ns.Encode(kind, fields)
    if not pumping then Pump() end
end

local function Fields(e)
    return { n = e.name, r = e.reason, by = e.by, at = e.at, a = e.auto, x = e.deleted and 1 or nil }
end

local function FromFields(f)
    return { name = f.n, reason = f.r ~= "" and f.r or nil, by = f.by ~= "" and f.by or nil,
             at = tonumber(f.at) or 0, auto = f.a ~= "" and f.a or nil, deleted = f.x == "1" or nil }
end

---------------------------------------------------------------------------
-- Alerts
---------------------------------------------------------------------------
local warned = {}                 -- [key] = time of the last warning

local function Describe(e)
    local how = e.auto == "left" and "added automatically" or ("added by " .. (e.by or "?"))
    return string.format("%s%s (%s, %s)", e.name, e.reason and (": " .. e.reason) or "", how,
        date("%d %b", e.at or time()))
end

local function Warn(e, what, force)
    if not ns.db.settings.blacklistAlerts then return end
    local k = Key(e.name)
    if not force and warned[k] and time() - warned[k] < WARN_AGAIN then return end
    warned[k] = time()
    local text = "|cffff7f00Blacklisted:|r " .. what .. " " .. Describe(e)
    if RaidNotice_AddMessage and RaidWarningFrame then
        ns.Try(RaidNotice_AddMessage, RaidWarningFrame, "Blacklisted: " .. e.name .. " " .. what,
            ChatTypeInfo and ChatTypeInfo.RAID_WARNING or {})
    end
    ns.Print(text)
    if PlaySound and SOUNDKIT and SOUNDKIT.RAID_WARNING then ns.Try(PlaySound, SOUNDKIT.RAID_WARNING) end
end

local function Changed()
    if ns.UI then ns.UI.Refresh("blacklist") end
end

---------------------------------------------------------------------------
-- Adding and removing
---------------------------------------------------------------------------
-- auto: "left" for guild hoppers found by the addon. Returns ok, message.
function BL.Add(name, reason, auto)
    if not Guild() then return false, "You need to be in a guild to use the blacklist." end
    name = Pretty(name)
    if name == "" then return false, "Type a character name." end
    if MyNames()[Key(name)] then return false, "That's one of your own characters." end
    local old = BL.Get(name)
    if auto and old then return false end
    local e = { name = name, reason = Clean(reason) or (old and old.reason), by = ns.PlayerName(),
                at = math.max(time(), old and (old.at or 0) + 1 or 0), auto = auto }
    List()[Key(name)] = e
    Broadcast("ADD", Fields(e))
    Changed()
    return true, string.format("%s %s the guild's blacklist.", name, old and "updated on" or "added to")
end

function BL.CanRemove(e)
    return e and (MyNames()[Key(e.by or "")] or IsOfficer()) and true or false
end

function BL.Remove(name)
    local e = BL.Get(name)
    if not e then return false, (Pretty(name) .. " isn't on the blacklist.") end
    if not BL.CanRemove(e) then
        return false, "Only " .. (e.auto and "an officer" or ((e.by or "whoever added them") .. " or an officer"))
            .. " can remove " .. e.name .. "."
    end
    local gone = { name = e.name, by = ns.PlayerName(), at = math.max(time(), (e.at or 0) + 1), deleted = true }
    List()[Key(e.name)] = gone
    Broadcast("DEL", { n = gone.name, by = gone.by, at = gone.at })
    Changed()
    return true, e.name .. " removed from the blacklist."
end

---------------------------------------------------------------------------
-- Receiving
---------------------------------------------------------------------------
local answerGen = 0

local function Decode(text)
    local parts = { strsplit(";", text) }
    local f = {}
    for i = 2, #parts do
        local k, v = parts[i]:match("^([^=]+)=(.*)$")
        if k then f[k] = v end
    end
    return parts[1], f
end

ns.On("CHAT_MSG_ADDON", function(_, prefix, text, channel, sender)
    if prefix ~= PREFIX or channel ~= "GUILD" or type(text) ~= "string" then return end
    local from = ns.NormalizeName(sender)
    if from == ns.PlayerName() or not List() then return end
    local kind, f = Decode(text)
    if kind == "REQ" then
        if f.h == Digest() then return end
        answerGen = answerGen + 1
        local gen = answerGen
        C_Timer.After(1 + math.random() * 6, function()
            if gen ~= answerGen then return end
            answerGen = answerGen + 1
            for _, e in pairs(List() or {}) do
                local fields = Fields(e)
                Broadcast("ENTRY", fields)
            end
        end)
        return
    end
    local e = FromFields(f)
    if kind == "ADD" then
        if Key(e.by) ~= Key(from) then return end                 -- live: you can only sign as yourself
        if e.auto and not IsOfficer(from) then return end
        local isNew = not BL.Get(e.name)
        if Merge(e) then
            if isNew and ns.db.settings.blacklistAlerts then
                ns.Print(string.format("%s added %s to the blacklist%s.", e.auto and "The addon" or from, e.name,
                    e.reason and (": " .. e.reason) or ""))
            end
            Changed()
        end
    elseif kind == "DEL" then
        local cur = BL.Get(e.name)
        if Key(e.by) ~= Key(from) or not cur then return end
        if not (Key(cur.by or "") == Key(from) or IsOfficer(from)) then return end
        e.deleted = true
        if Merge(e) then Changed() end
    elseif kind == "ENTRY" then
        answerGen = answerGen + 1                                 -- someone else is answering
        local cur = (List() or {})[Key(e.name)]
        -- relayed removals only count from officers or the original author
        if e.deleted and cur and not cur.deleted and not (Key(cur.by or "") == Key(e.by) or IsOfficer(e.by)) then return end
        if e.auto and not e.deleted and not IsOfficer(e.by) then return end
        if Merge(e) then Changed() end
    end
end)

local asked = false
ns.On("PLAYER_ENTERING_WORLD", function()
    if asked then return end
    asked = true
    C_Timer.After(9, function() if List() then Broadcast("REQ", { h = Digest() }) end end)
end)

---------------------------------------------------------------------------
-- Warnings: groups, invites, the guild
---------------------------------------------------------------------------
local function GroupUnits()
    local units = {}
    if IsInRaid and ns.Try(IsInRaid) then
        for i = 1, 40 do units[#units + 1] = "raid" .. i end
    else
        for i = 1, 4 do units[#units + 1] = "party" .. i end
    end
    return units
end

local inGroup = {}                -- [key] = true: blacklisted players already in my group
ns.On("GROUP_ROSTER_UPDATE", function()
    local now = {}
    for _, unit in ipairs(GroupUnits()) do
        if ns.Try(UnitExists, unit) and ns.Try(UnitIsPlayer, unit) then
            local e = BL.Get(ns.Try(ns.UnitNameFull, unit) or "")
            if e then
                local k = Key(e.name)
                now[k] = true
                if not inGroup[k] then Warn(e, "is in your group:", true) end
            end
        end
    end
    inGroup = now
end)

ns.On("PARTY_INVITE_REQUEST", function(_, inviter)
    if issecretvalue and issecretvalue(inviter) then return end
    local e = inviter and BL.Get(ns.NormalizeName(inviter))
    if e then Warn(e, "invited you to a group:", true) end
end)

-- The game's own system lines, as patterns: "%s has joined the guild." -> "^(.+) has joined the guild%.$"
local function Pattern(global)
    local s = type(global) == "string" and global or nil
    if not s then return nil end
    s = s:gsub("%%%d?%$?s", "\1"):gsub("([%^%$%(%)%%%.%[%]%*%+%-%?])", "%%%1"):gsub("\1", "(.+)")
    return "^" .. s .. "$"
end
local INVITED = Pattern(_G.ERR_GUILD_INVITE_S)       -- "You have invited %s to join your guild."
local JOINED = Pattern(_G.ERR_GUILD_JOIN_S)          -- "%s has joined the guild."
local LEFT = Pattern(_G.ERR_GUILD_LEAVE_S)           -- "%s has left the guild."
local KICKED = Pattern(_G.ERR_GUILD_REMOVE_SS)       -- "%s has been kicked out of the guild by %s."

local OnJoined, OnLeft                               -- guild hoppers, below

ns.On("CHAT_MSG_SYSTEM", function(_, text)
    if type(text) ~= "string" or (issecretvalue and issecretvalue(text)) then return end
    local function match(p) if p then local ok, who = pcall(string.match, text, p) if ok then return who end end end
    local who = match(INVITED)
    if who then
        local e = BL.Get(ns.NormalizeName(who))
        if e then Warn(e, "was just invited to the guild:", true) end
        return
    end
    who = match(JOINED)
    if who then
        who = ns.NormalizeName(who)
        local e = BL.Get(who)
        if e then Warn(e, "just joined the guild:", true) end
        OnJoined(who)
        return
    end
    who = match(LEFT)
    if who then OnLeft(ns.NormalizeName(who), "Left the guild") return end
    who = match(KICKED)
    if who then OnLeft(ns.NormalizeName(who), nil) end              -- removed by an officer: not a hopper
end)

-- Tooltip line.
local function OnTooltip(tooltip)
    local _, unit = tooltip:GetUnit()
    if not unit or not ns.Try(UnitIsPlayer, unit) then return end
    local e = BL.Get(ns.Try(ns.UnitNameFull, unit) or "")
    if e then tooltip:AddLine("Blacklisted" .. (e.reason and (": " .. e.reason) or ""), 1, 0.5, 0) end
end
if TooltipDataProcessor and TooltipDataProcessor.AddTooltipPostCall and Enum and Enum.TooltipDataType then
    TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Unit, function(tt) pcall(OnTooltip, tt) end)
elseif GameTooltip and GameTooltip.HookScript then
    GameTooltip:HookScript("OnTooltipSetUnit", function(tt) pcall(OnTooltip, tt) end)
end

---------------------------------------------------------------------------
-- Guild hoppers (officers' addons): left within HOPPER_DAYS of joining
---------------------------------------------------------------------------
-- PDGuildToolsDB.blJoined[guild] = { [name] = time joined (0 = before we started watching) }
local function Joined()
    local g = Guild()
    if not g then return nil end
    ns.db.blJoined = ns.db.blJoined or {}
    ns.db.blJoined[g] = ns.db.blJoined[g] or {}
    return ns.db.blJoined[g]
end

local function Watching() return ns.db.settings.blacklistHoppers and IsOfficer() end

OnJoined = function(name)
    local j = Joined()
    if j and name then j[name] = time() end
end

-- how: "Left the guild" (we saw them leave) or "Left the guild (or was removed)"
-- (gone from the roster since we last looked); nil = kicked, just forget them.
OnLeft = function(name, how)
    local j = Joined()
    if not j or not name then return end
    local at = j[name]
    j[name] = nil
    if not how or not at or at == 0 or not Watching() then return end
    local days = (time() - at) / 86400
    if days > HOPPER_DAYS then return end
    local ok = BL.Add(name, string.format("%s %s after joining", how,
        days < 1 and "less than a day" or (math.floor(days) == 1 and "1 day" or (math.floor(days) .. " days"))), "left")
    if ok then ns.Print(name .. " left the guild soon after joining, so they're on the blacklist now. "
        .. "Remove them in " .. ns.SLASH[1] .. " -> Blacklist if that's wrong.") end
end

-- Roster scans catch joins and leaves we didn't see happen.
local scanQueued = false
local function ScanRoster()
    scanQueued = false
    local j = Joined()
    if not j then return end
    local total = ns.Try(GetNumGuildMembers) or 0
    if total == 0 then return end                      -- roster not loaded yet
    local now = {}
    for i = 1, total do
        local name = ns.NormalizeName((ns.Try(GetGuildRosterInfo, i)))
        if name then now[name] = true end
    end
    local first = next(j) == nil
    local missing = {}
    for name in pairs(j) do if not now[name] then missing[#missing + 1] = name end end
    if #missing > 5 then return end                    -- a half-loaded roster, not a mass exodus
    for _, name in ipairs(missing) do OnLeft(name, "Left the guild (or was removed)") end
    for name in pairs(now) do
        if j[name] == nil then j[name] = first and 0 or time() end
    end
end

ns.On("GUILD_ROSTER_UPDATE", function()
    if scanQueued then return end
    scanQueued = true
    C_Timer.After(10, ScanRoster)
end)

---------------------------------------------------------------------------
-- Add dialog and right-click menus
---------------------------------------------------------------------------
local dialog
function BL.ShowAdd(name)
    if not Guild() then ns.Print("you need to be in a guild to use the blacklist.") return end
    if not name and ns.Try(UnitIsPlayer, "target") then name = ns.Try(ns.UnitNameFull, "target") end
    if not dialog then
        local UI = ns.UI
        dialog = UI.Window("PDGuildToolsBlacklistAdd", 330, 170, "Add to the blacklist")
        dialog:SetFrameStrata("DIALOG")
        dialog.name = UI.EditBox(dialog, 280, false, 40)
        dialog.name:SetPoint("TOPLEFT", 24, -52)
        UI.Label(dialog, "Character name"):SetPoint("BOTTOMLEFT", dialog.name, "TOPLEFT", -4, 2)
        dialog.reason = UI.EditBox(dialog, 280, false, MAX_REASON)
        dialog.reason:SetPoint("TOPLEFT", 24, -98)
        UI.Label(dialog, "Reason (the whole guild sees it)"):SetPoint("BOTTOMLEFT", dialog.reason, "TOPLEFT", -4, 2)
        local ok = UI.Button(dialog, "Add", 100)
        ok:SetPoint("BOTTOMRIGHT", -114, 14)
        ok:SetScript("OnClick", function()
            local added, msg = BL.Add(dialog.name:GetText(), dialog.reason:GetText())
            if msg then ns.Print(msg) end
            if added then dialog:Hide() end
        end)
        local cancel = UI.Button(dialog, "Cancel", 90)
        cancel:SetPoint("LEFT", ok, "RIGHT", 6, 0)
        cancel:SetScript("OnClick", function() dialog:Hide() end)
    end
    dialog.name:SetText(name or "")
    local e = name and BL.Get(name)
    dialog.reason:SetText(e and e.reason or "")
    dialog:Show()
    dialog:Raise()
    local focus = (name and name ~= "") and dialog.reason or dialog.name
    if focus.SetFocus then focus:SetFocus() end
end

ns.OnReady(function()
    if not (Menu and Menu.ModifyMenu) then return end
    local function add(_, root, context)
        if not context or not Guild() then return end
        local unit = context.unit
        if unit and ns.Kos and ns.Kos.IsEnemyPlayer and ns.Kos.IsEnemyPlayer(unit) then return end   -- KoS covers those
        local name = context.name and ns.NormalizeName(context.name) or (unit and ns.Try(ns.UnitNameFull, unit))
        if unit and not ns.Try(UnitIsPlayer, unit) then return end
        if not name or MyNames()[Key(name)] then return end
        local e = BL.Get(name)
        root:CreateDivider()
        root:CreateTitle(ns.NAME)
        if e and BL.CanRemove(e) then
            root:CreateButton("Remove from blacklist", function()
                local _, msg = BL.Remove(name)
                ns.Print(msg)
            end)
        else
            root:CreateButton(e and "Blacklist: change reason" or "Add to blacklist", function() BL.ShowAdd(name) end)
        end
    end
    for _, tag in ipairs({ "MENU_UNIT_PLAYER", "MENU_UNIT_TARGET", "MENU_UNIT_FOCUS", "MENU_UNIT_PARTY",
                           "MENU_UNIT_RAID", "MENU_UNIT_RAID_PLAYER", "MENU_UNIT_FRIEND", "MENU_UNIT_GUILD",
                           "MENU_UNIT_GUILD_OFFLINE", "MENU_UNIT_COMMUNITIES_GUILD_MEMBER" }) do
        pcall(Menu.ModifyMenu, tag, add)
    end
end)

---------------------------------------------------------------------------
-- Blacklist section
---------------------------------------------------------------------------
local selectedKey

ns.UI.AddTab("blacklist", "Blacklist", 51, function(p)
    local UI = ns.UI
    p.info = UI.Label(p, "", "GameFontHighlightSmall")
    p.info:SetPoint("TOPLEFT", 18, -6)
    p.info:SetWidth(UI.CW - 40)
    UI.Columns(p, { { "Name", 18 }, { "Reason", 170 }, { "Added by", 390 }, { "When", 490 } }, -26)
    p.list = UI.List(p, {
        rows = 17, rowHeight = 20, top = -42,
        build = function(row)
            row.sel = row:CreateTexture(nil, "BACKGROUND")
            row.sel:SetAllPoints()
            row.sel:SetColorTexture(1, 0.5, 0, 0.18)
            row.name = UI.Label(row, "", "GameFontHighlightSmall")
            row.name:SetPoint("LEFT", 4, 0)
            row.name:SetWidth(145)
            row.reason = UI.Label(row, "", "GameFontHighlightSmall")
            row.reason:SetPoint("LEFT", 156, 0)
            row.reason:SetWidth(210)
            row.by = UI.Label(row, "", "GameFontDisableSmall")
            row.by:SetPoint("LEFT", 376, 0)
            row.by:SetWidth(95)
            row.when = UI.Label(row, "", "GameFontDisableSmall")
            row.when:SetPoint("LEFT", 476, 0)
            row:SetScript("OnClick", function(self)
                selectedKey = self.item and Key(self.item.name)
                UI.Refresh("blacklist")
            end)
        end,
        update = function(row, e)
            row.sel:SetShown(selectedKey == Key(e.name))
            row.name:SetText(e.name)
            row.reason:SetText(e.reason or "-")
            row.by:SetText(e.auto == "left" and "(automatic)" or (e.by or "?"))
            row.when:SetText(date("%d %b", e.at or 0))
        end,
    })
    local add = UI.Button(p, "Add player...", 120)
    add:SetPoint("BOTTOMLEFT", 14, 40)
    add:SetScript("OnClick", function() BL.ShowAdd() end)
    local edit = UI.Button(p, "Change reason", 120)
    edit:SetPoint("LEFT", add, "RIGHT", 6, 0)
    edit:SetScript("OnClick", function()
        local e = selectedKey and BL.Get(selectedKey)
        if e then BL.ShowAdd(e.name) else ns.Print("click someone in the list first.") end
    end)
    local remove = UI.Button(p, "Remove", 90)
    remove:SetPoint("LEFT", edit, "RIGHT", 6, 0)
    remove:SetScript("OnClick", function()
        local e = selectedKey and BL.Get(selectedKey)
        if not e then ns.Print("click someone in the list first.") return end
        local _, msg = BL.Remove(e.name)
        ns.Print(msg)
    end)
    p.alerts = UI.Check(p, "Warn me about blacklisted players", function(v) ns.db.settings.blacklistAlerts = v end)
    p.alerts:SetPoint("BOTTOMLEFT", 14, 10)
    p.alerts.label:SetWidth(220)
    p.hoppers = UI.Check(p, "Officers: add players who leave within " .. HOPPER_DAYS .. " days",
        function(v) ns.db.settings.blacklistHoppers = v end)
    p.hoppers:SetPoint("BOTTOMLEFT", 270, 10)
    p.hoppers.label:SetWidth(UI.CW - 320)
end, function(p)
    local all = BL.All()
    p.info:SetText(Guild() and string.format("%d on the guild's blacklist. Right-click a player to add them; "
        .. "you're warned when they join your group or the guild.", #all) or "Join a guild to use the blacklist.")
    p.list:SetItems(all)
    p.alerts:SetChecked(ns.db.settings.blacklistAlerts and true or false)
    p.hoppers:SetChecked(ns.db.settings.blacklistHoppers and true or false)
    p.hoppers:SetShown(IsOfficer())
    p.hoppers.label:SetShown(IsOfficer())
end, nil, "Interface\\Icons\\Spell_Shadow_Charm")

---------------------------------------------------------------------------
-- /pdgt blacklist
---------------------------------------------------------------------------
local function Command(arg)
    local sub, rest = (arg or ""):match("^(%S*)%s*(.-)%s*$")
    sub = (sub or ""):lower()
    if sub == "add" then
        if rest == "" then BL.ShowAdd() return end
        -- "/pdgt blacklist add Kali Hirashi - ninja looted": name, then " - " and the reason
        local name, reason = rest:match("^(.-)%s+%-%s+(.+)$")
        if not name then name, reason = rest, nil end
        if reason then
            local _, msg = BL.Add(name, reason)
            if msg then ns.Print(msg) end
        else
            BL.ShowAdd(name)
        end
    elseif sub == "remove" and rest ~= "" then
        local _, msg = BL.Remove(rest)
        ns.Print(msg)
    elseif sub == "list" then
        local all = BL.All()
        if #all == 0 then ns.Print("the blacklist is empty.") return end
        ns.Print("blacklist:")
        for _, e in ipairs(all) do print("  " .. Describe(e)) end
    elseif sub ~= "" then
        local e = BL.Get(arg)
        ns.Print(e and Describe(e) or (Pretty(arg) .. " isn't on the blacklist."))
    else
        ns.UI.Show("blacklist")
    end
end
ns.Command("blacklist", "[add <name> - <reason> | remove <name> | list | <name>] - players the guild doesn't want to group with", Command)
ns.Command("bl", "- short for blacklist", Command)

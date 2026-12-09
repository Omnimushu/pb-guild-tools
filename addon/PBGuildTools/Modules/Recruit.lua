-- Recruitment message: the Guild Master sets one text; members who turn the
-- reminder on get a small "Post" prompt every 30 minutes and one click posts
-- it in /1 General. (WoW only lets addons post in public channels on a click
-- or key press, so it can't be fully automatic.)
--
-- General is per zone (Stormwind and Elwynn Forest are different channels).
-- Whenever someone posts, their addon tells the guild "posted in <zone>", so
-- members in that zone wait the full 30 minutes; members elsewhere don't.
--
-- Guild addon channel, prefix GLRec:
--   MSG <at> <by> <part> <total> <chunk>   the message (split; addon messages are short)
--   POST <zone> <at> <by>                  someone posted in that zone's General
--   REQ                                    just logged in: please send the message and recent posts
-- Saved in PBGuildToolsDB.recruit[guild] = { text, by, at, posts = { [zone] = { at, by } }, mine }.
local _, ns = ...

local PREFIX = "GLRec"
local SendAddon = (C_ChatInfo and C_ChatInfo.SendAddonMessage) or SendAddonMessage
local RegisterPrefix = (C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix) or RegisterAddonMessagePrefix
local SendChat = (C_ChatInfo and C_ChatInfo.SendChatMessage) or SendChatMessage
ns.Try(RegisterPrefix, PREFIX)

local INTERVAL = 30 * 60   -- between posts, per zone and per player
local SNOOZE = 10 * 60     -- "Later"
local SETTLE = 30          -- seconds in a zone before asking (not while flying through)
local MAX_LEN = 255        -- the game's chat limit
local CHUNK = 180

local Recruit = {}
ns.Recruit = Recruit

---------------------------------------------------------------------------
-- Data
---------------------------------------------------------------------------
local function Guild()
    return IsInGuild() and GetGuildInfo("player") or nil
end

local function Data()
    local g = Guild()
    if not g then return nil end
    ns.db.recruit = ns.db.recruit or {}
    local d = ns.db.recruit[g] or { posts = {} }
    d.posts = d.posts or {}
    ns.db.recruit[g] = d
    return d
end

function Recruit.Text()
    local d = Data()
    return d and d.text ~= "" and d.text or nil, d
end

function Recruit.IsGuildMaster()
    if IsGuildLeader then
        local ok, gm = pcall(IsGuildLeader)
        if ok and gm ~= nil then return gm and true or false end
    end
    local _, _, rank = GetGuildInfo("player")
    return rank == 0
end

-- Is `name` the Guild Master? nil when the roster isn't loaded (then we trust it).
local function NameIsGuildMaster(name)
    local n = GetNumGuildMembers and GetNumGuildMembers() or 0
    if n == 0 then return nil end
    for i = 1, n do
        local who, _, rankIndex = ns.Try(GetGuildRosterInfo, i)
        if who and ns.NormalizeName(who) == name then return rankIndex == 0 end
    end
    return false
end

-- The General channel: its number and the zone it belongs to.
function Recruit.General()
    local list = GetChannelList and { GetChannelList() } or {}
    for i = 1, #list, 3 do
        local id, name, disabled = list[i], list[i + 1], list[i + 2]
        if type(name) == "string" and name:lower():find("^general") and not disabled then
            local zone = (GetZoneText and GetZoneText()) or (GetRealZoneText and GetRealZoneText()) or "?"
            return id, zone
        end
    end
    return nil
end

---------------------------------------------------------------------------
-- When may I post?
---------------------------------------------------------------------------
local zoneSince = 0         -- when we arrived in this zone
local snoozeUntil = 0

-- ready, seconds to wait, why (text), zone, channel id
function Recruit.Status()
    local text, d = Recruit.Text()
    if not d then return false, nil, "You're not in a guild." end
    if not text then return false, nil, "The Guild Master hasn't set a recruitment message yet." end
    local channel, zone = Recruit.General()
    if not channel then return false, nil, "You're not in a General chat channel here." end
    if IsInInstance and IsInInstance() then return false, nil, "Not inside instances." end
    local now = time()
    local p = d.posts[zone]
    local wait, why = 0, nil
    if p and now - p.at < INTERVAL then
        wait = INTERVAL - (now - p.at)
        why = string.format("%s posted in %s %d min ago.", p.by or "A guildmate", zone, math.floor((now - p.at) / 60))
    end
    if d.mine and now - d.mine < INTERVAL and INTERVAL - (now - d.mine) > wait then
        wait = INTERVAL - (now - d.mine)
        why = "You posted " .. math.floor((now - d.mine) / 60) .. " min ago."
    end
    if wait > 0 then return false, wait, why, zone, channel end
    return true, 0, nil, zone, channel
end

---------------------------------------------------------------------------
-- Talking to the guild
---------------------------------------------------------------------------
local function Send(...)
    if not IsInGuild() then return end
    ns.Try(SendAddon, PREFIX, table.concat({ ... }, "\t"), "GUILD")
end

local function SendMessage(d)
    local text = d.text or ""
    local parts = math.max(1, math.ceil(#text / CHUNK))
    for i = 1, parts do
        Send("MSG", d.at or 0, d.by or "?", i, parts, text:sub((i - 1) * CHUNK + 1, i * CHUNK))
    end
end

local function SendRecentPosts(d)
    local now = time()
    for zone, p in pairs(d.posts) do
        if now - p.at < INTERVAL then Send("POST", zone, p.at, p.by or "?") end
    end
end

---------------------------------------------------------------------------
-- Setting the message (Guild Master)
---------------------------------------------------------------------------
function Recruit.Set(text)
    local d = Data()
    if not d then ns.Print("you're not in a guild.") return false end
    if not Recruit.IsGuildMaster() then
        ns.Print("Only the Guild Master can set the recruitment message.")
        return false
    end
    text = strtrim((((text or ""):gsub("[\t\r\n]+", " "))))
    if #text > MAX_LEN then
        ns.Print(string.format("That's %d characters; chat messages can be at most %d.", #text, MAX_LEN))
        return false
    end
    d.text, d.by, d.at = text, ns.PlayerName(), time()
    SendMessage(d)
    ns.Print(text ~= "" and "recruitment message saved and shared with the guild." or "recruitment message cleared.")
    Recruit.Changed()
    return true
end

---------------------------------------------------------------------------
-- Posting
---------------------------------------------------------------------------
-- Must run from a click or key press (the game's rule for public channels).
function Recruit.Post(force)
    local ready, wait, why, zone, channel = Recruit.Status()
    if not ready and not (force and channel) then
        ns.Print(why and (why .. (wait and string.format(" You can post here in %d min.", math.ceil(wait / 60)) or ""))
            or "can't post right now.")
        return false
    end
    local text, d = Recruit.Text()
    SendChat(text, "CHANNEL", nil, channel)
    local now = time()
    d.mine = now
    d.posts[zone] = { at = now, by = ns.PlayerName() }
    Send("POST", zone, now, ns.PlayerName())
    snoozeUntil = 0
    Recruit.Changed()
    return true
end

---------------------------------------------------------------------------
-- The prompt
---------------------------------------------------------------------------
local prompt
local function Prompt()
    if prompt then return prompt end
    local UI = ns.UI
    prompt = UI.Window("PBGuildToolsRecruitPrompt", 360, 122, "Recruitment")
    prompt:ClearAllPoints()
    prompt:SetPoint("TOP", UIParent, "TOP", 0, -140)
    prompt.line = UI.Label(prompt, "", "GameFontHighlight")
    prompt.line:SetPoint("TOPLEFT", 16, -30)
    prompt.line:SetWidth(328)
    prompt.preview = UI.Label(prompt, "", "GameFontDisableSmall")
    prompt.preview:SetPoint("TOPLEFT", 16, -50)
    prompt.preview:SetWidth(328)
    if prompt.preview.SetMaxLines then prompt.preview:SetMaxLines(2) end
    local post = UI.Button(prompt, "Post", 100)
    post:SetPoint("BOTTOMLEFT", 14, 12)
    post:SetScript("OnClick", function()
        Recruit.Post()
        prompt:Hide()
    end)
    local later = UI.Button(prompt, "In 10 min", 100)
    later:SetPoint("LEFT", post, "RIGHT", 8, 0)
    later:SetScript("OnClick", function()
        snoozeUntil = time() + SNOOZE
        prompt:Hide()
    end)
    local off = UI.Button(prompt, "Turn off", 100)
    off:SetPoint("LEFT", later, "RIGHT", 8, 0)
    off:SetScript("OnClick", function()
        ns.db.settings.recruit = false
        prompt:Hide()
        ns.Print("recruitment reminders off. Turn them back on in Settings or with " .. ns.SLASH[1] .. " recruit on.")
        Recruit.Changed()
    end)
    return prompt
end

local function Check()
    local p = prompt
    local want = ns.db.settings.recruit and not (InCombatLockdown and InCombatLockdown())
        and time() >= snoozeUntil and time() - zoneSince >= SETTLE
    local ready, _, _, zone = false
    if want then ready, _, _, zone = Recruit.Status() end
    if ready then
        p = Prompt()
        local text = Recruit.Text()
        p.line:SetText("Post the guild's recruitment message in General - " .. zone .. "?")
        p.preview:SetText(text)
        if not p:IsShown() then p:Show() end
    elseif p and p:IsShown() then
        p:Hide()
    end
end
Recruit.Check = Check

---------------------------------------------------------------------------
-- Window (Settings -> Recruitment...)
---------------------------------------------------------------------------
local win
local function Refresh()
    if not win or not win:IsShown() then return end
    local text, d = Recruit.Text()
    local gm = Recruit.IsGuildMaster()
    if not win.edit:HasFocus() then win.edit:SetText(text or "") end
    if win.edit.SetEnabled then win.edit:SetEnabled(gm) end
    win.save:SetShown(gm)
    win.who:SetText(d and d.at and d.at > 0 and text and
        string.format("Set by %s on %s", d.by or "?", date("%d %b %H:%M", d.at))
        or (gm and "Write the message and press Save." or "Only the Guild Master can change it."))
    win.check:SetChecked(ns.db.settings.recruit and true or false)
    local ready, wait, why, zone = Recruit.Status()
    if ready then
        win.status:SetText("|cff55ff55Ready to post in General - " .. zone .. ".|r")
    elseif wait then
        win.status:SetText(string.format("%s Next post here in %d min.", why or "", math.ceil(wait / 60)))
    else
        win.status:SetText(why or "")
    end
    win.post:SetEnabled(ready and true or false)
end

function Recruit.ShowWindow()
    if not win then
        local UI = ns.UI
        win = UI.Window("PBGuildToolsRecruit", 420, 300, "Recruitment message")
        win:SetFrameStrata("DIALOG")
        win.who = UI.Label(win, "", "GameFontDisableSmall")
        win.who:SetPoint("TOPLEFT", 18, -30)
        local box = CreateFrame("Frame", nil, win, BackdropTemplateMixin and "BackdropTemplate" or nil)
        box:SetPoint("TOPLEFT", 14, -46)
        box:SetSize(392, 92)
        if box.SetBackdrop then
            box:SetBackdrop({ bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
                              edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
                              tile = true, tileSize = 16, edgeSize = 14,
                              insets = { left = 3, right = 3, top = 3, bottom = 3 } })
            box:SetBackdropColor(0, 0, 0, 0.6)
        end
        local edit = CreateFrame("EditBox", nil, box)
        edit:SetMultiLine(true)
        edit:SetAutoFocus(false)
        edit:SetMaxLetters(MAX_LEN)
        edit:SetFontObject(ChatFontNormal or "GameFontHighlight")
        edit:SetPoint("TOPLEFT", 8, -8)
        edit:SetSize(376, 76)
        edit:SetScript("OnEscapePressed", edit.ClearFocus)
        edit:SetScript("OnTextChanged", function(self)
            win.count:SetText(string.format("%d / %d", #(self:GetText() or ""), MAX_LEN))
        end)
        box:EnableMouse(true)
        box:SetScript("OnMouseDown", function() if edit:IsEnabled() then edit:SetFocus() end end)
        win.edit = edit
        win.count = UI.Label(win, "", "GameFontDisableSmall")
        win.count:SetPoint("TOPRIGHT", box, "BOTTOMRIGHT", -4, -2)
        win.save = UI.Button(win, "Save", 90)
        win.save:SetPoint("TOPLEFT", box, "BOTTOMLEFT", 0, -6)
        win.save:SetScript("OnClick", function()
            edit:ClearFocus()
            Recruit.Set(edit:GetText())
        end)
        win.check = UI.Check(win, "Remind me every 30 min to post it in /1 General", function(v)
            ns.db.settings.recruit = v
            Recruit.Changed()
        end)
        win.check:SetPoint("TOPLEFT", 14, -176)
        win.check.label:SetWidth(360)
        win.status = UI.Label(win, "", "GameFontHighlightSmall")
        win.status:SetPoint("TOPLEFT", 18, -208)
        win.status:SetWidth(384)
        win.post = UI.Button(win, "Post now", 110)
        win.post:SetPoint("BOTTOMLEFT", 14, 14)
        win.post:SetScript("OnClick", function() Recruit.Post() end)
        local hint = UI.Label(win, "Guildmates in the same zone share one 30 min timer.", "GameFontDisableSmall")
        hint:SetPoint("LEFT", win.post, "RIGHT", 10, 0)
        hint:SetWidth(270)
        win:SetScript("OnShow", Refresh)
    end
    win:Show()
    win:Raise()
    Refresh()
end

function Recruit.Changed()
    Refresh()
    Check()
    if ns.UI and ns.UI.Refresh then ns.UI.Refresh("settings") end
end

---------------------------------------------------------------------------
-- Receiving
---------------------------------------------------------------------------
local incoming = {}          -- [by .. at] = { parts }
local answering = nil

ns.On("CHAT_MSG_ADDON", function(_, prefix, text, channel, sender)
    if prefix ~= PREFIX or channel ~= "GUILD" or type(text) ~= "string" then return end
    local from = ns.NormalizeName(Ambiguate and Ambiguate(sender, "none") or sender)
    if from == ns.PlayerName() then return end
    local d = Data()
    if not d then return end
    local f = { strsplit("\t", text) }
    local kind = f[1]
    if kind == "MSG" then
        local at, by, part, total = tonumber(f[2]) or 0, f[3], tonumber(f[4]) or 1, tonumber(f[5]) or 1
        local chunk = table.concat(f, "\t", 6)
        if answering then answering = false end           -- someone else is answering
        if at <= (d.at or 0) or NameIsGuildMaster(by) == false then return end
        local key = by .. at
        incoming[key] = incoming[key] or {}
        incoming[key][part] = chunk
        for i = 1, total do if not incoming[key][i] then return end end
        d.text, d.by, d.at = table.concat(incoming[key], "", 1, total), by, at
        incoming[key] = nil
        Recruit.Changed()
    elseif kind == "POST" then
        local zone, at = f[2], tonumber(f[3]) or 0
        if zone and zone ~= "" and at > ((d.posts[zone] or {}).at or 0) and at <= time() + 300 then
            d.posts[zone] = { at = at, by = f[4] ~= "?" and f[4] or from }
            Recruit.Changed()
        end
    elseif kind == "REQ" then
        if answering ~= nil or not d.text then return end
        answering = true
        C_Timer.After(2 + math.random() * 8, function()
            if answering == true then
                SendMessage(d)
                SendRecentPosts(d)
            end
            answering = nil
        end)
    end
end)

local asked = false
ns.On("PLAYER_ENTERING_WORLD", function()
    zoneSince = time()
    if asked then return end
    asked = true
    C_Timer.After(8, function()
        Send("REQ")
        C_Timer.NewTicker(10, Check)
    end)
end)
ns.On("ZONE_CHANGED_NEW_AREA", function()
    zoneSince = time()
    if prompt and prompt:IsShown() then prompt:Hide() end
end)
ns.On("PLAYER_REGEN_DISABLED", function() if prompt and prompt:IsShown() then prompt:Hide() end end)

---------------------------------------------------------------------------
-- /pbgt recruit
---------------------------------------------------------------------------
ns.Command("recruit", "[on|off|post|set <text>|clear] - the guild's recruitment message for /1 General",
function(arg)
    local cmd, rest = (arg or ""):match("^(%S*)%s*(.-)$")
    cmd = (cmd or ""):lower()
    if cmd == "on" or cmd == "off" then
        ns.db.settings.recruit = (cmd == "on")
        ns.Print("recruitment reminders:", cmd, cmd == "on" and "(a Post button appears every 30 min)" or "")
        Recruit.Changed()
    elseif cmd == "set" then
        Recruit.Set(rest)
    elseif cmd == "clear" then
        Recruit.Set("")
    elseif cmd == "post" then
        Recruit.Post()
    elseif cmd == "" then
        Recruit.ShowWindow()
    else
        local text = Recruit.Text()
        ns.Print("recruitment message:", text or "(none)")
        local ready, wait, why = Recruit.Status()
        ns.Print("reminders:", ns.db.settings.recruit and "on" or "off", "|",
            ready and "ready to post" or ((why or "") .. (wait and string.format(" (%d min)", math.ceil(wait / 60)) or "")))
    end
end)

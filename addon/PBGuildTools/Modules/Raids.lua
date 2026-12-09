-- Raids section: countdown to the next raid, the schedule (by team), and the
-- selected raid's signups with roles. Members pick a role and sign up;
-- officers accept or bench people (right-click). Raids are events with
-- kind = "raid" (made in Discord with /event create raid:True, or here).
local _, ns = ...

local Raids = {}
ns.Raids = Raids

local ROLES = { "tank", "healer", "dps" }
local ROLE_TEXT = { tank = "Tank", healer = "Healer", dps = "DPS" }
local ROLE_COLOR = { tank = "|cff6fa8ff", healer = "|cff4fe07a", dps = "|cffff7a6b" }
local STATE = {
    accepted = { "Accepted", 0.3, 1, 0.3, 1 },
    pending = { "Signed up", 1, 0.82, 0, 2 },
    bench = { "Bench", 0.6, 0.6, 1, 3 },
    maybe = { "Tentative", 0.8, 0.8, 0.8, 4 },
    no = { "Declined", 0.55, 0.55, 0.55, 5 },
}
local ROLE_ORDER = { tank = 1, healer = 2, dps = 3 }

local teamFilter = ""
local selectedId

---------------------------------------------------------------------------
-- Data
---------------------------------------------------------------------------
function Raids.List()
    local out = {}
    for _, ev in ipairs(ns.UpcomingEvents and ns.UpcomingEvents() or {}) do
        if ev.kind == "raid" and (teamFilter == "" or (ev.team or "") == teamFilter) then out[#out + 1] = ev end
    end
    return out
end

function Raids.Next()
    local now = time()
    for _, ev in ipairs(Raids.List()) do
        if ev.at > now then return ev end
    end
end

local function Has(list, name)
    for _, n in ipairs(list or {}) do if n:lower() == name:lower() then return true end end
end

-- Everyone who answered, with role and state.
function Raids.Signups(ev)
    local roster = {}
    if ns.Members then for _, m in ipairs(ns.Members.ReadAll()) do roster[m.name:lower()] = m end end
    local rows = {}
    local function add(list, answer)
        for _, name in ipairs(list or {}) do
            local state = answer
            if answer == "yes" then
                state = Has(ev.accepted, name) and "accepted" or Has(ev.bench, name) and "bench" or "pending"
            end
            local m = roster[name:lower()]
            rows[#rows + 1] = { name = name, role = ev.roles and ev.roles[name], state = state,
                                class = m and m.class, level = m and m.level, online = m and m.online,
                                full = m and m.full or name }
        end
    end
    add(ev.yes, "yes")
    add(ev.maybe, "maybe")
    add(ev.noNames, "no")
    table.sort(rows, function(a, b)
        if STATE[a.state][5] ~= STATE[b.state][5] then return STATE[a.state][5] < STATE[b.state][5] end
        local ra, rb = ROLE_ORDER[a.role or ""] or 4, ROLE_ORDER[b.role or ""] or 4
        if ra ~= rb then return ra < rb end
        return a.name < b.name
    end)
    return rows
end

-- Counts of people going: { tank, healer, dps, accepted, going }
function Raids.Counts(ev)
    local c = { tank = 0, healer = 0, dps = 0, accepted = 0, going = 0, bench = 0 }
    for _, r in ipairs(Raids.Signups(ev)) do
        if r.state == "accepted" or r.state == "pending" then
            c.going = c.going + 1
            if r.role then c[r.role] = c[r.role] + 1 end
        end
        if r.state == "accepted" then c.accepted = c.accepted + 1 end
        if r.state == "bench" then c.bench = c.bench + 1 end
    end
    return c
end

-- My role: what I picked last time, else a guess from class and spec.
local HEAL_SPECS = { Holy = true, Discipline = true, Restoration = true }
function Raids.MyRole()
    if ns.cdb.raidRole then return ns.cdb.raidRole end
    local _, class = UnitClass("player")
    local spec = ns.Members and ns.Members.MySpec and ns.Members.MySpec()
    if spec and HEAL_SPECS[spec] then return "healer" end
    if spec == "Protection" and class == "WARRIOR" then return "tank" end
    if not spec and (class == "PRIEST") then return "healer" end
    return "dps"
end

function Raids.Countdown(at)
    local left = at - time()
    if left <= 0 then return "started" end
    local d, h = math.floor(left / 86400), math.floor(left % 86400 / 3600)
    local m, s = math.floor(left % 3600 / 60), left % 60
    if d > 0 then return string.format("in %dd %02dh %02dm", d, h, m) end
    return string.format("in %dh %02dm %02ds", h, m, s)
end

local function Teams()
    local seen, opts = {}, { { text = "All teams", value = "" } }
    for _, ev in ipairs(ns.UpcomingEvents and ns.UpcomingEvents() or {}) do
        if ev.kind == "raid" and ev.team and not seen[ev.team] then
            seen[ev.team] = true
            opts[#opts + 1] = { text = ev.team, value = ev.team }
        end
    end
    return opts
end

local function Selected()
    local list = Raids.List()
    for _, ev in ipairs(list) do if ev.id == selectedId then return ev end end
    local nextRaid = Raids.Next() or list[1]
    selectedId = nextRaid and nextRaid.id
    return nextRaid
end

---------------------------------------------------------------------------
-- The section
---------------------------------------------------------------------------
local function Whisper(target)
    if ChatFrame_SendTell then return ChatFrame_SendTell(target) end
    if ChatFrameUtil and ChatFrameUtil.SendTell then return ChatFrameUtil.SendTell(target) end
end

-- A box with its own scrolling list (two lists can't share one panel's mouse wheel).
local function Box(p, y, height)
    local b = CreateFrame("Frame", nil, p)
    b:SetPoint("TOPLEFT", 0, y)
    b:SetSize(ns.UI.CW, height)
    return b
end

ns.UI.AddTab("raids", "Raids", 15, function(p)
    local UI = ns.UI
    -- Countdown
    p.next = UI.Label(p, "", "GameFontNormalLarge")
    p.next:SetPoint("TOPLEFT", 18, -10)
    p.next:SetWidth(330)
    p.countdown = UI.Label(p, "", "GameFontHighlight")
    p.countdown:SetPoint("TOPLEFT", 18, -32)
    p.countdown:SetWidth(330)
    p.newRaid = UI.Button(p, "New raid", 86)
    p.newRaid:SetPoint("TOPRIGHT", -14, -8)
    p.newRaid:SetScript("OnClick", function() ns.EventForm.Open("raid") end)
    p.team = UI.Dropdown(p, 110, Teams, function(v) teamFilter = v; selectedId = nil; UI.Refresh("raids") end)
    p.team:SetPoint("RIGHT", p.newRaid, "LEFT", -6, 0)
    p.team:SetValue("", "All teams")
    local elapsed = 0
    p:SetScript("OnUpdate", function(_, dt)
        elapsed = elapsed + (dt or 0)
        if elapsed < 1 then return end
        elapsed = 0
        Raids.UpdateCountdown(p)
    end)

    -- Schedule
    UI.Columns(p, { { "When", 18 }, { "Raid", 150 }, { "Team", 330 }, { "Going", 420 }, { "You", 490 } }, -58)
    p.schedBox = Box(p, -74, 100)
    p.sched = UI.List(p.schedBox, {
        rows = 5, rowHeight = 20, top = 0,
        build = function(row)
            row.when = UI.Label(row, "", "GameFontHighlightSmall"); row.when:SetPoint("LEFT", 4, 0)
            row.title = UI.Label(row, "", "GameFontHighlightSmall"); row.title:SetPoint("LEFT", 136, 0)
            row.title:SetWidth(175)
            row.team = UI.Label(row, "", "GameFontDisableSmall"); row.team:SetPoint("LEFT", 316, 0)
            row.going = UI.Label(row, "", "GameFontHighlightSmall"); row.going:SetPoint("LEFT", 406, 0)
            row.me = UI.Label(row, "", "GameFontHighlightSmall"); row.me:SetPoint("LEFT", 476, 0)
            row.sel = UI.Fill(row, UI.ACCENT[1], UI.ACCENT[2], UI.ACCENT[3], 0.22, "BACKGROUND")
            row.sel:SetAllPoints()
            row:SetScript("OnClick", function(self)
                if self.item then selectedId = self.item.id; UI.Refresh("raids") end
            end)
        end,
        update = function(row, ev)
            row.when:SetText(date("%a %d %b %H:%M", ev.at))
            row.title:SetText(ev.title or "?")
            row.team:SetText(ev.team or "")
            local c = Raids.Counts(ev)
            row.going:SetText(ev.size and ev.size > 0 and (c.going .. "/" .. ev.size) or tostring(c.going))
            local st = ns.MySignup(ev)
            row.me:SetText(st == "yes" and "|cff33ff33Going|r" or st == "maybe" and "|cffffd100Maybe|r"
                or st == "no" and "|cffff5555No|r" or "|cff808080-|r")
            row.sel:SetShown(ev.id == selectedId)
        end,
    })

    -- Selected raid
    p.selTitle = UI.Label(p, "", "GameFontNormal")
    p.selTitle:SetPoint("TOPLEFT", 18, -184)
    p.selTitle:SetWidth(UI.CW - 40)
    p.selInfo = UI.Label(p, "", "GameFontHighlightSmall")
    p.selInfo:SetPoint("TOPLEFT", 18, -201)
    p.selInfo:SetWidth(UI.CW - 40)

    p.role = UI.Dropdown(p, 90, function()
        local o = {}
        for _, r in ipairs(ROLES) do o[#o + 1] = { text = ROLE_TEXT[r], value = r } end
        return o
    end, function(v) ns.cdb.raidRole = v end)
    p.role:SetPoint("TOPLEFT", 16, -220)
    local x = 112
    p.answer = {}
    for _, st in ipairs({ "yes", "maybe", "no" }) do
        local b = UI.Button(p, st == "yes" and "Sign up" or st == "maybe" and "Maybe" or "Can't", 66, 22)
        b:SetPoint("TOPLEFT", x, -220)
        b:SetScript("OnClick", function()
            local ev = Selected()
            if ev then
                ns.Signup(ev, st, p.role.value ~= "" and p.role.value or nil)
                UI.Refresh("raids")
            end
        end)
        p.answer[st] = b
        x = x + 70
    end
    p.calendar = UI.Button(p, "Calendar", 76, 22)
    p.calendar:SetPoint("TOPRIGHT", -96, -220)
    p.calendar:SetScript("OnClick", function()
        local ev = Selected()
        if ev then ns.AddEventToCalendar(ev) end
    end)
    p.cancel = UI.Button(p, "Cancel raid", 80, 22)
    p.cancel:SetPoint("TOPRIGHT", -12, -220)
    p.cancel:SetScript("OnClick", function()
        local ev = Selected()
        if ev then ns.CancelEvent(ev) end
    end)

    -- Signups
    UI.Columns(p, { { "Name", 18 }, { "Role", 210 }, { "Status", 290 }, { "Level", 400 } }, -250)
    p.suBox = Box(p, -266, 216)
    p.signups = UI.List(p.suBox, {
        rows = 12, rowHeight = 18, top = 0,
        build = function(row)
            row.name = UI.Label(row, "", "GameFontHighlightSmall"); row.name:SetPoint("LEFT", 4, 0)
            row.name:SetWidth(190)
            row.role = UI.Label(row, "", "GameFontHighlightSmall"); row.role:SetPoint("LEFT", 196, 0)
            row.state = UI.Label(row, "", "GameFontHighlightSmall"); row.state:SetPoint("LEFT", 276, 0)
            row.level = UI.Label(row, "", "GameFontDisableSmall"); row.level:SetPoint("LEFT", 386, 0)
            row:RegisterForClicks("RightButtonUp")
            row:SetScript("OnClick", function(self)
                local r, ev = self.item, Selected()
                if not r or not ev then return end
                local items = { { title = r.name } }
                if ns.CanChangeDkp() and r.state ~= "no" and r.state ~= "maybe" then
                    items[#items + 1] = { text = "Accept", fn = function() ns.SetRoster(ev, r.name, "in"); UI.Refresh("raids") end }
                    items[#items + 1] = { text = "Bench", fn = function() ns.SetRoster(ev, r.name, "out"); UI.Refresh("raids") end }
                    items[#items + 1] = { text = "Undecided", fn = function() ns.SetRoster(ev, r.name, ""); UI.Refresh("raids") end }
                end
                items[#items + 1] = { text = "Whisper", fn = function() Whisper(r.full) end }
                UI.Menu(self, items)
            end)
        end,
        update = function(row, r)
            row.name:SetText(r.name)
            if r.class and r.online ~= false then row.name:SetTextColor(UI.ClassColor(r.class))
            else row.name:SetTextColor(0.75, 0.75, 0.75) end
            row.role:SetText(r.role and (ROLE_COLOR[r.role] .. ROLE_TEXT[r.role] .. "|r") or "|cff808080?|r")
            local s = STATE[r.state]
            row.state:SetText(s[1])
            row.state:SetTextColor(s[2], s[3], s[4])
            row.level:SetText(r.level and r.level > 0 and tostring(r.level) or "")
        end,
    })
    p.empty = UI.Label(p, "", "GameFontDisableSmall")
    p.empty:SetPoint("TOPLEFT", 18, -280)
    p.empty:SetWidth(UI.CW - 40)
    p.hint = UI.Label(p, "", "GameFontDisableSmall")
    p.hint:SetPoint("BOTTOMLEFT", 18, 10)
    p.hint:SetWidth(UI.CW - 40)
end, function(p)
    local list = Raids.List()
    p.sched:SetItems(list)
    local officer = ns.CanChangeDkp()
    p.newRaid:SetShown(officer)
    Raids.UpdateCountdown(p)

    local ev = Selected()
    p.sched:Redraw()
    local show = ev ~= nil
    for _, w in ipairs({ p.role, p.answer.yes, p.answer.maybe, p.answer.no }) do w:SetShown(show) end
    if not ev then
        p.selTitle:SetText("")
        p.selInfo:SetText("")
        p.calendar:Hide()
        p.cancel:Hide()
        p.signups:SetItems({})
        p.empty:SetText(teamFilter ~= "" and ("No upcoming raids for " .. teamFilter .. ".") or
            ("No raids planned." .. (officer and " Make one with New raid." or " Officers plan them here or in Discord.")))
        p.hint:SetText("")
        return
    end
    p.empty:SetText("")
    p.selTitle:SetText(string.format("%s  |cff808080%s%s|r", ev.title or "?", date("%A %d %B, %H:%M", ev.at),
        ev.team and ("  -  " .. ev.team) or ""))
    local c = Raids.Counts(ev)
    p.selInfo:SetText(string.format("%s%d Tank  %s%d Healer  %s%d DPS|r   Accepted %d%s   Bench %d%s%s",
        ROLE_COLOR.tank, c.tank, ROLE_COLOR.healer, c.healer, ROLE_COLOR.dps, c.dps, c.accepted,
        ev.size and ev.size > 0 and ("/" .. ev.size) or "", c.bench,
        ev.by and ("   by " .. ev.by) or "", ev.desc and ev.desc ~= "" and ("\n" .. ev.desc) or ""))
    local mine = ns.db.signups and ns.db.signups[ev.id]
    local role = (mine and mine.role) or (ev.roles and ev.roles[ns.PlayerName()]) or Raids.MyRole()
    p.role:SetValue(role, ROLE_TEXT[role] or role)
    p.calendar:SetShown(ev.cal == false and ev.at > time() and ns.Calendar and ns.Calendar.CanAdd() or false)
    p.cancel:SetShown(ns.CanManageEvent(ev) and true or false)
    p.signups:SetItems(Raids.Signups(ev))
    p.hint:SetText(officer and "Right-click a signup to accept or bench them. Discord updates within seconds."
        or "Pick your role, then Sign up. Officers accept the raid team.")
end, nil, "Interface\\Icons\\INV_Misc_Head_Dragon_01")

function Raids.UpdateCountdown(p)
    local ev = Raids.Next()
    if ev then
        p.next:SetText("Next raid: " .. (ev.title or "?"))
        p.countdown:SetText(Raids.Countdown(ev.at) .. "  |cff808080" .. date("%a %d %b %H:%M", ev.at) .. "|r")
    else
        p.next:SetText("No raid planned")
        p.countdown:SetText("")
    end
end

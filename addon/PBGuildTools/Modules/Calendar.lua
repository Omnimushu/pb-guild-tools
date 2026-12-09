-- The in-game calendar: put guild events on it as guild announcements, so
-- everyone in the guild sees them in the game's own calendar too.
--
-- Only members whose guild rank may make guild events can do this (the game
-- decides). We only ever call it from a button click, never by ourselves, and
-- not while the Blizzard calendar window is open (it edits the same event).
-- The calendar works in server time; our events are unix times.
local _, ns = ...

local Cal = {}
ns.Calendar = Cal

local DESC_MAX = 250
local FOOTER = "Sign up in game with /pbgt or in Discord."

local function C(name) return C_Calendar and C_Calendar[name] end

function Cal.Available()
    return C("CreateGuildAnnouncementEvent") and C("AddEvent") and C("EventSetTitle")
        and C("EventSetDate") and C("EventSetTime") and true or false
end

-- May this character make guild calendar events?
function Cal.CanAdd()
    if not Cal.Available() or not IsInGuild() then return false end
    if CanEditGuildEvent then
        local ok = ns.Try(CanEditGuildEvent)
        if ok ~= nil then return ok and true or false end
    end
    return ns.CanChangeDkp and ns.CanChangeDkp() or false
end

---------------------------------------------------------------------------
-- Server time
---------------------------------------------------------------------------
-- Seconds since 1970 for a date read as UTC (no os.time in WoW).
local function UtcEpoch(y, m, d, hh, mm)
    y = m <= 2 and y - 1 or y
    local era = math.floor(y / 400)
    local yoe = y - era * 400
    local mp = (m + 9) % 12
    local doy = math.floor((153 * mp + 2) / 5) + d - 1
    local doe = yoe * 365 + math.floor(yoe / 4) - math.floor(yoe / 100) + doy
    local days = era * 146097 + doe - 719468
    return days * 86400 + hh * 3600 + mm * 60
end
Cal.UtcEpoch = UtcEpoch

-- Server clock minus UTC, in seconds (rounded to 15 min); nil if unknown.
function Cal.ServerOffset()
    local now = C_DateAndTime and C_DateAndTime.GetCurrentCalendarTime and ns.Try(C_DateAndTime.GetCurrentCalendarTime)
    if type(now) ~= "table" or not now.year or not GetServerTime then return nil end
    local off = UtcEpoch(now.year, now.month, now.monthDay, now.hour, now.minute) - GetServerTime()
    return math.floor(off / 900 + 0.5) * 900
end

-- A unix time as the calendar's { year, month, day, hour, min }.
function Cal.Parts(at)
    local off = Cal.ServerOffset()
    if off then return date("!*t", at + off) end
    return date("*t", at)                    -- no server clock: assume it matches this PC
end

---------------------------------------------------------------------------
-- Reading (is it on there already?)
---------------------------------------------------------------------------
function Cal.Find(title, at)
    if not (C("GetMonthInfo") and C("GetNumDayEvents") and C("GetDayEvent")) then return false end
    local p = Cal.Parts(at)
    local shown = ns.Try(C_Calendar.GetMonthInfo, 0)         -- the month the calendar is on
    if type(shown) ~= "table" or not shown.year then return false end
    local offset = (p.year - shown.year) * 12 + (p.month - shown.month)
    for i = 1, (ns.Try(C_Calendar.GetNumDayEvents, offset, p.day) or 0) do
        local e = ns.Try(C_Calendar.GetDayEvent, offset, p.day, i)
        if type(e) == "table" and e.title == title then return true end
    end
    return false
end

---------------------------------------------------------------------------
-- Adding. ev = { title, at, desc, kind }. Returns ok, message.
---------------------------------------------------------------------------
function Cal.Add(ev)
    if not Cal.Available() then return false, "this game client has no calendar" end
    if not Cal.CanAdd() then return false, "your guild rank can't make calendar events" end
    if InCombatLockdown and InCombatLockdown() then return false, "you're in combat" end
    if CalendarFrame and CalendarFrame:IsShown() then return false, "close the game's calendar first" end
    if (ev.at or 0) <= time() then return false, "it has already started" end
    if Cal.Find(ev.title, ev.at) then return true, "already on the in-game calendar" end

    local p = Cal.Parts(ev.at)
    local desc = strtrim(ev.desc or "")
    desc = (desc ~= "" and (desc .. "\n") or "") .. FOOTER
    local ok, err = pcall(function()
        C_Calendar.CreateGuildAnnouncementEvent()
        C_Calendar.EventSetTitle(ev.title)
        if C_Calendar.EventSetDescription then C_Calendar.EventSetDescription(desc:sub(1, DESC_MAX)) end
        local types = Enum and Enum.CalendarEventType
        if C_Calendar.EventSetType and types then
            C_Calendar.EventSetType(ev.kind == "raid" and types.Raid or types.Other)
        end
        C_Calendar.EventSetDate(p.month, p.day, p.year)
        C_Calendar.EventSetTime(p.hour, p.min)
        C_Calendar.AddEvent()
    end)
    if not ok then
        if C("CloseEvent") then ns.Try(C_Calendar.CloseEvent) end
        return false, "the game refused (" .. tostring(err):gsub("^.-:%d+: ", "") .. ")"
    end
    return true, "added to the in-game calendar"
end

-- Load this month's calendar data (so Find can see what's there).
ns.On("PLAYER_ENTERING_WORLD", function()
    if Cal.loaded then return end
    Cal.loaded = true
    C_Timer.After(20, function()
        if Cal.Available() and C("OpenCalendar") and not (CalendarFrame and CalendarFrame:IsShown()) then
            ns.Try(C_Calendar.OpenCalendar)
        end
    end)
end)

ns.Command("calendar", "- which guild events aren't on the in-game calendar yet", function()
    if not Cal.Available() then ns.Print("this game client has no calendar API.") return end
    local missing = {}
    for _, ev in ipairs(ns.UpcomingEvents and ns.UpcomingEvents() or {}) do
        if not ev.cal and ev.at > time() then missing[#missing + 1] = ev end
    end
    if #missing == 0 then ns.Print("every upcoming guild event is on the in-game calendar.") return end
    ns.Print(#missing .. " event(s) not on the in-game calendar" ..
        (Cal.CanAdd() and " - add them with the Calendar button in " .. ns.SLASH[1] .. " (Events)." or
            " (an officer whose rank can make guild events can add them)."))
    for _, ev in ipairs(missing) do print("   #" .. ev.id .. " " .. (ev.title or "?") .. " - " .. ns.EventWhen(ev.at)) end
end)

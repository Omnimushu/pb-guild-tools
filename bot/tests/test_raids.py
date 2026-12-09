"""Events and raids made in game, roles, accept/bench, calendar flag."""
import time

from app import events, gamefeed
from tests.test_features import ALT, DRAKEO, MEMBER, SERVER, Base

NOW = int(time.time())


class RaidTests(Base):
    def setUp(self):
        super().setUp()
        self.send("CH", DRAKEO, n="Drakeo Hirashi", gri=1)        # officer (loot_rank defaults to 1)
        self.send("CH", ALT, n="Kali Hirashi", gri=4)              # member

    def create(self, f=DRAKEO, **kw):
        fields = dict(n="abc123", t="Molten Core", at=NOW + 86400, k="raid", sz=40, tm="Team A", d="Bring fire res")
        fields.update(kw)
        return self.send("EVN", f, **fields)

    def test_officer_creates_raid_once(self):
        r = self.create()
        kinds = [e.kind for e in r.events]
        self.assertEqual(kinds, ["event_created", "event_changed"])
        self.create()                                       # same nonce again (second path)
        rows = self.db.q("SELECT * FROM events")
        self.assertEqual(len(rows), 1)
        ev = rows[0]
        self.assertEqual((ev["title"], ev["kind"], ev["size"], ev["team"], ev["created_char"], ev["on_calendar"]),
                         ("Molten Core", "raid", 40, "Team A", DRAKEO, 0))

    def test_only_officers_make_events_and_raids(self):
        self.assertIn("can't create events", self.create(f=ALT).to_json()["reason"])
        self.assertIn("can't create events", self.create(f=ALT, k="event", n="x0").to_json()["reason"])
        self.assertIsNone(self.db.one("SELECT id FROM events"))
        r = self.create(k="event", n="x1", t="Deadmines", cal=1)
        self.assertEqual(r.events[0].kind, "event_created")
        self.assertEqual(self.db.one("SELECT on_calendar FROM events")["on_calendar"], 1)

    def test_bad_times_rejected(self):
        self.assertIn("past", self.create(at=NOW - 3600).to_json()["reason"])
        self.assertIn("past", self.create(at=NOW + 400 * 86400).to_json()["reason"])
        self.assertIn("needs a title", self.create(t="").to_json()["reason"])

    def test_roles_roster_and_feed(self):
        self.create()
        eid = self.db.one("SELECT id FROM events")["id"]
        self.send("SU", ALT, e=eid, st="yes", r="healer")
        self.send("SU", DRAKEO, e=eid, st="yes", r="tank")
        self.send("SU", ALT, e=eid, st="yes")                  # no role: keeps healer
        r = self.send("RA", ALT, e=eid, n="Drakeo Hirashi", st="in")
        self.assertIn("can't manage raid signups", r.to_json()["reason"])
        self.send("RA", DRAKEO, e=eid, n="kali hirashi", st="out")
        self.send("RA", DRAKEO, e=eid, n="Drakeo Hirashi", st="in")
        self.assertIn("no such signup", self.send("RA", DRAKEO, e=eid, n="Nobody", st="in").to_json()["reason"])
        su = {s["name"]: s for s in events.signups(self.db, SERVER, eid)["yes"]}
        self.assertEqual((su["Kali Hirashi"]["role"], su["Kali Hirashi"]["roster"]), ("healer", "out"))
        self.assertEqual((su["Drakeo Hirashi"]["role"], su["Drakeo Hirashi"]["roster"]), ("tank", "in"))
        p = gamefeed.event_payload(self.db, SERVER, events.get(self.db, eid), 7)
        f = dict(x.split("=", 1) for x in p.split(";")[1:])
        self.assertEqual((f["k"], f["sz"], f["tm"], f["by"], f["n"]), ("raid", "40", "Team A", "Drakeo Hirashi", "abc123"))
        self.assertEqual(sorted(f["r"].split("~")), ["Drakeo Hirashi^t", "Kali Hirashi^h"])
        self.assertEqual((f["a"], f["b"]), ("Drakeo Hirashi", "Kali Hirashi"))
        self.assertNotIn("cal", f)
        self.send("CAL", ALT, e=eid)
        p = gamefeed.event_payload(self.db, SERVER, events.get(self.db, eid), 8)
        self.assertIn(";cal=1;", p)

    def test_cancel_from_game(self):
        self.create()
        eid = self.db.one("SELECT id FROM events")["id"]
        self.assertIn("can't cancel", self.send("EVX", ALT, e=eid).to_json()["reason"])
        r = self.send("EVX", DRAKEO, e=eid)
        self.assertEqual(r.events[0].kind, "event_changed")
        self.assertEqual(events.get(self.db, eid)["status"], "cancelled")

    def test_creator_can_cancel_own_event(self):
        # made while they were an officer (or in Discord); they can still cancel it after
        eid = events.create(self.db, SERVER, "Party", None, NOW + 3600, 0, created_char=ALT)
        self.send("EVX", ALT, e=eid)
        self.assertEqual(events.get(self.db, eid)["status"], "cancelled")

    def test_plain_events_have_no_raid_fields(self):
        eid = events.create(self.db, SERVER, "Party", None, NOW + 60, MEMBER)
        p = gamefeed.event_payload(self.db, SERVER, events.get(self.db, eid), 3)
        for key in (";k=", ";sz=", ";r=", ";a=", ";b=", ";cal="):
            self.assertNotIn(key, p)

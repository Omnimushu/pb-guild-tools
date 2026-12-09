"""Events and raids made in game, roles, accept/bench, calendar flag."""
import time

from app import events
from tests.test_features import ALT, DRAKEO, SERVER, Base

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

    def test_roles_and_roster_by_game_id(self):
        self.create()
        eid = self.db.one("SELECT id FROM events")["id"]
        gid = "abc123"                                         # the game's id for it (the nonce)
        self.send("SU", ALT, e=gid, st="yes", r="healer")
        self.send("SU", DRAKEO, e=gid, st="yes", r="tank")
        self.send("SU", ALT, e=gid, st="yes")                  # no role: keeps healer
        r = self.send("RA", ALT, e=gid, n="Drakeo Hirashi", st="in")
        self.assertIn("can't manage raid signups", r.to_json()["reason"])
        self.send("RA", DRAKEO, e=gid, n="kali hirashi", st="out")
        self.send("RA", DRAKEO, e=gid, n="Drakeo Hirashi", st="in")
        self.assertIn("no such signup", self.send("RA", DRAKEO, e=gid, n="Nobody", st="in").to_json()["reason"])
        su = {s["name"]: s for s in events.signups(self.db, SERVER, eid)["yes"]}
        self.assertEqual((su["Kali Hirashi"]["role"], su["Kali Hirashi"]["roster"]), ("healer", "out"))
        self.assertEqual((su["Drakeo Hirashi"]["role"], su["Drakeo Hirashi"]["roster"]), ("tank", "in"))
        self.send("CAL", ALT, e=gid)
        self.assertEqual(events.get(self.db, eid)["on_calendar"], 1)

    def test_older_addons_use_the_bot_id(self):
        self.create()
        eid = self.db.one("SELECT id FROM events")["id"]
        self.send("SU", ALT, e=eid, st="maybe")
        self.assertEqual(len(events.signups(self.db, SERVER, eid)["maybe"]), 1)

    def test_motd_from_game(self):
        r = self.send("MO", DRAKEO, t="Raid at 8, bring pots")
        self.assertEqual(r.events[0].kind, "motd")
        s = self.db.server(SERVER)
        self.assertEqual((s["motd"], s["motd_by"]), ("Raid at 8, bring pots", "Drakeo Hirashi"))
        self.assertIn("can't set the message", self.send("MO", ALT, t="hi").to_json()["reason"])
        self.send("MO", DRAKEO, t="")
        self.assertIsNone(self.db.server(SERVER)["motd"])

    def test_officer_rank_only_from_guild_master(self):
        self.assertIn("isn't the Guild Master", self.send("LR", DRAKEO, r=3).to_json()["reason"])
        self.send("CH", DRAKEO, n="Drakeo Hirashi", gri=0)
        r = self.send("LR", DRAKEO, r=3)
        self.assertEqual(r.events[0].kind, "officer_rank")
        self.assertEqual(self.db.server(SERVER)["loot_rank"], 3)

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

"""Discord roles from the guild roster, audit routing, the welcome DM."""
import asyncio
import types
import unittest

from app import commands_officer, roles, welcome
from app.db import Database
from app.ingest import Event, Ingestor

SERVER, OFFICER, MEMBER, OTHER = 1, 100, 200, 300
DRAKEO, ALT, MO = "Drakeo Hirashi-PvE", "Kali Hirashi-PvE", "Mo Tester-PvE"


def msg(kind, f, s, **fields):
    fields.update({"f": f, "s": s})
    return {"kind": kind, "fields": {k: str(v) for k, v in fields.items()}}


class RoleTests(unittest.TestCase):
    def setUp(self):
        self.db = Database(":memory:")
        self.ing = Ingestor(self.db)
        self.relay = self.db.check_token(self.db.new_token(SERVER, OFFICER, "relay"))
        self.n = 0

    def send(self, kind, f=DRAKEO, now=1000, **fields):
        self.n += 1
        return self.ing.ingest(self.relay, [msg(kind, f, f"t.{self.n}", **fields)], now=now)

    def link(self, charkey, user, account):
        self.send("LINK", charkey, code=self.db.new_link_code(SERVER, user), a=account)

    def test_nothing_known_changes_nobody(self):
        self.link(DRAKEO, MEMBER, "acc1")
        self.assertIsNone(roles.desired(self.db, SERVER))

    def test_from_roster(self):
        for ck, user, acc in ((DRAKEO, OFFICER, "a1"), (ALT, MEMBER, "a2"), (MO, OTHER, "a3")):
            self.link(ck, user, acc)
            self.send("CH", ck, n=ck.split("-")[0], g="Purple Dawn", gri=3)
        self.send("RF", now=2000, d="Drakeo Hirashi^Officer^1^60^DRUID^0~Kali Hirashi^Member^4^5^ROGUE^0",
                  part="1/1")
        want = roles.desired(self.db, SERVER)
        # Roster rank wins over the character's own (older) report; Mo isn't on the roster.
        self.assertEqual(want, {OFFICER: "officer", MEMBER: "member", OTHER: None})

    def test_alt_in_guild_keeps_roles(self):
        self.link(DRAKEO, MEMBER, "acc1")
        self.link(ALT, MEMBER, "acc1")
        self.send("RF", now=2000, d="Kali Hirashi^Member^4^5^ROGUE^0", part="1/1")
        self.assertEqual(roles.desired(self.db, SERVER), {MEMBER: "member"})
        self.send("RX", now=3000, d="Kali Hirashi", part="1/1")
        self.send("RM", now=3000, d="Someone Else^Member^4^5^ROGUE^0", part="1/1")
        self.assertEqual(roles.desired(self.db, SERVER), {MEMBER: None})

    def test_new_joiner_counts_before_next_roster(self):
        self.send("RF", now=2000, d="Drakeo Hirashi^Officer^1^60^DRUID^0", part="1/1")
        self.send("CH", DRAKEO, now=2000, n="Drakeo Hirashi", g="Purple Dawn", gri=1)
        self.link(MO, OTHER, "a3")
        self.send("CH", MO, now=2500, n="Mo Tester", g="Purple Dawn", gri=4)   # joined after the roster
        self.assertEqual(roles.desired(self.db, SERVER)[OTHER], "member")
        self.send("CH", MO, now=2600, n="Mo Tester", g="Other Guild", gri=0)   # wrong guild
        self.assertIsNone(roles.desired(self.db, SERVER)[OTHER])

    def test_without_roster_uses_character_guild(self):
        self.link(DRAKEO, MEMBER, "acc1")
        self.send("CH", DRAKEO, n="Drakeo Hirashi", g="Purple Dawn", gri=0)
        self.assertEqual(roles.desired(self.db, SERVER), {MEMBER: "officer"})

    def test_role_events(self):
        r = self.send("CH", DRAKEO, n="Drakeo Hirashi", g="Purple Dawn", gri=3)
        self.assertIn("roles", [e.kind for e in r.events])
        r = self.send("CH", DRAKEO, n="Drakeo Hirashi", g="Purple Dawn", gri=3)
        self.assertNotIn("roles", [e.kind for e in r.events])    # nothing changed
        r = self.send("CH", DRAKEO, n="Drakeo Hirashi", g="Purple Dawn", gri=1)
        self.assertIn("roles", [e.kind for e in r.events])       # promoted
        for kind in ("RM", "RX", "RF"):
            r = self.send(kind, d="X^M^3^1^MAGE^0", part="1/1")
            self.assertIn("roles", [e.kind for e in r.events], kind)


class RoutingTests(unittest.TestCase):
    def test_levelups_announce_rest_audit(self):
        db = Database(":memory:")
        db.server(SERVER)
        posted = []

        def fake(kind):
            async def f(bot, sid, text):
                posted.append((kind, text))
            return f
        orig = commands_officer.announce, commands_officer.audit
        try:
            commands_officer.announce = fake("announce")
            commands_officer.audit = fake("audit")
            bot = types.SimpleNamespace(db=db)
            for ev in (Event("levelup", SERVER, DRAKEO, reason="20"),
                       Event("dkp", SERVER, DRAKEO, reason="+5 DKP to **X** (raid) — by Y"),
                       Event("kos", SERVER, DRAKEO, reason="☠️ added")):
                asyncio.run(commands_officer.post_event(bot, ev))
        finally:
            commands_officer.announce, commands_officer.audit = orig
        self.assertEqual([k for k, _ in posted], ["announce", "audit", "audit"])


class WelcomeTests(unittest.TestCase):
    def test_text_mentions_channels(self):
        db = Database(":memory:")
        chans = [types.SimpleNamespace(id=11, name="guild-chat"), types.SimpleNamespace(id=12, name="lfg"),
                 types.SimpleNamespace(id=13, name="trade")]
        guild = types.SimpleNamespace(id=SERVER, name="Purple Dawn", text_channels=chans,
                                      get_channel=lambda cid: None)
        body = welcome.text(db, guild)
        self.assertIn("Welcome to Purple Dawn", body)
        self.assertIn("<#12>", body)
        self.assertIn("<#13>", body)
        self.assertIn("[Peacebloom]", body)
        self.assertLess(len(body), 2000)

    def test_fresh_database_has_all_server_columns(self):
        s = Database(":memory:").server(SERVER)
        for col in ("trade_channel_id", "audit_channel_id", "member_role_id", "officer_role_id", "welcome_dm"):
            self.assertIn(col, s.keys())


if __name__ == "__main__":
    unittest.main()

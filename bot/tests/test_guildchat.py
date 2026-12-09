"""Live updates through Blizzard's guild chat <-> Discord sync."""
import unittest

from app import guildchat, reports
from app.db import Database
from app.ingest import Ingestor

SERVER, ME, FRIEND = 1, 500, 600
BLIZZ = 1384671873593512078
MAIN = "Omnimushu Humchkins-PvP"
ALT = "Omni Alt-PvP"
NOW = 1796600000


class GuildChatTests(unittest.TestCase):
    def setUp(self):
        self.db = Database(":memory:")
        self.ing = Ingestor(self.db)
        self.n = 0

    def line(self, kind, f=MAIN, user=ME, app=BLIZZ, bot=False, **fields):
        self.n += 1
        parts = [kind] + [f"{k}={v}" for k, v in sorted({**fields, "f": f, "s": f"g.{self.n}"}.items())]
        return guildchat.process(self.ing, SERVER, user, app, bot, "[GL1]" + ";".join(parts), NOW)

    def owner(self, charkey):
        c = self.db.character(SERVER, charkey)
        return c["user_id"] if c else None

    def test_parse(self):
        self.assertEqual(guildchat.parse_line("[GL1]TEST;f=Omnimushu Humchkins-PvP;s=1;at=1"),
                         {"kind": "TEST", "fields": {"f": "Omnimushu Humchkins-PvP", "s": "1", "at": "1"}})
        self.assertIsNone(guildchat.parse_line("hello from the game"))
        self.assertIsNone(guildchat.parse_line("[GL1]"))

    def test_normal_chat_untouched(self):
        ours, events, result = guildchat.process(self.ing, SERVER, ME, BLIZZ, False, "hello from the game", NOW)
        self.assertFalse(ours)

    def test_first_line_links_character_and_account(self):
        ours, events, result = self.line("CH", n="Omnimushu Humchkins", l=12, a="acct1", gri=0)
        self.assertTrue(ours)
        self.assertEqual(result.accepted, 1)
        self.assertEqual(self.owner(MAIN), ME)
        self.assertEqual([e.kind for e in events][:1], ["linked"])
        self.assertEqual(events[0].reason, "guildchat")
        # an alt on the same WoW account links itself on its first update
        ours, events, result = self.line("CH", f=ALT, n="Omni Alt", a="acct1")
        self.assertEqual(self.owner(ALT), ME)
        self.assertEqual(result.accepted, 1)

    def test_quest_goes_live(self):
        self.line("CH", n="Omnimushu Humchkins", a="acct1")
        self.line("QA", q=933, t="The Enchanted Glade", lvl=11, z="Teldrassil")
        quests = self.db.user_quests(SERVER, ME)
        self.assertEqual([q["quest_id"] for q in quests], [933])

    def test_line_typed_in_discord_ignored(self):
        ours, events, result = self.line("CH", app=None, n="Omnimushu Humchkins")
        self.assertTrue(ours)
        self.assertIsNone(result)
        self.assertIsNone(self.owner(MAIN))

    def test_bots_ignored(self):
        ours, events, result = self.line("CH", bot=True)
        self.assertIsNone(result)

    def test_someone_elses_character_rejected(self):
        self.line("CH", n="Omnimushu Humchkins", a="acct1")
        ours, events, result = self.line("QA", user=FRIEND, q=1, t="x")
        self.assertEqual(result.rejected, 1)
        self.assertEqual(self.owner(MAIN), ME)
        # nor can they claim a new character on someone else's WoW account
        self.line("CH", f="Sneaky One-PvP", user=FRIEND, a="acct1")
        self.assertIsNone(self.owner("Sneaky One-PvP"))

    def test_duplicates_from_chat_log_dropped(self):
        self.line("CH", n="Omnimushu Humchkins", a="acct1")
        line = "[GL1]QA;f=" + MAIN + ";q=5;s=same.1;t=Quest"
        _, _, r1 = guildchat.process(self.ing, SERVER, ME, BLIZZ, False, line, NOW)
        _, _, r2 = guildchat.process(self.ing, SERVER, ME, BLIZZ, False, line, NOW)
        self.assertEqual((r1.accepted, r2.duplicates), (1, 1))

    def test_roster_only_from_officers(self):
        roster = "Kali Hirashi^Member^3^5^ROGUE^0"
        self.line("CH", n="Omnimushu Humchkins", a="acct1", gri=3)
        _, _, r = self.line("RF", d=roster, part="1/1")
        self.assertEqual(r.rejected, 1)
        self.line("CH", n="Omnimushu Humchkins", a="acct1", gri=0)
        _, _, r = self.line("RF", d=roster, part="1/1")
        self.assertEqual(r.accepted, 1)

    def test_dkp_from_officer(self):
        self.line("CH", n="Omnimushu Humchkins", a="acct1", gri=0)
        _, events, r = self.line("DKP", a=10, r="Onyxia", b="z", d="Kali Hirashi", part="1/1")
        self.assertEqual(r.accepted, 1)
        self.assertEqual(reports.dkp_balance(self.db, SERVER, "c:Kali Hirashi"), 10)
        self.assertIn("dkp", [e.kind for e in events])


if __name__ == "__main__":
    unittest.main()

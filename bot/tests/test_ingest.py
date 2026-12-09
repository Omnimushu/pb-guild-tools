import os
import unittest

from app import lfg
from app.db import Database
from app.ingest import Ingestor

SERVER, OFFICER, MEMBER, OTHER = 1, 100, 200, 300
DRAKEO = "Drakeo Hirashi-PvE"
ALT = "Kali Hirashi-PvE"


def msg(kind, f, s, **fields):
    fields.update({"f": f, "s": s})
    return {"kind": kind, "fields": {k: str(v) for k, v in fields.items()}, "relay": "Drakeo Hirashi"}


class Base(unittest.TestCase):
    def setUp(self):
        self.db = Database(":memory:")
        self.ing = Ingestor(self.db)
        relay_token = self.db.new_token(SERVER, OFFICER, "relay")
        self.relay = self.db.check_token(relay_token)
        personal = self.db.new_token(SERVER, MEMBER, "personal")
        self.personal = self.db.check_token(personal)

    def link(self, charkey, user, token=None, s="link"):
        code = self.db.new_link_code(SERVER, user)
        return self.ing.ingest(token or self.relay, [msg("LINK", charkey, s, code=code)])


class IngestTests(Base):
    def test_quest_lifecycle(self):
        r = self.ing.ingest(self.relay, [
            msg("QA", DRAKEO, "1.1", q=933, t="Crown of the Earth", lvl=9, z="Teldrassil", o="0/1"),
            msg("QP", DRAKEO, "1.2", q=933, o="1/1", c=1),
        ])
        self.assertEqual((r.accepted, r.rejected), (2, 0))
        row = self.db.one("SELECT * FROM quests WHERE quest_id = 933")
        self.assertEqual((row["progress"], row["complete"]), ("1/1", 1))
        self.assertEqual(self.db.quest_info(933)["title"], "Crown of the Earth")

        r = self.ing.ingest(self.relay, [msg("QD", DRAKEO, "1.3", q=933)])
        self.assertIsNone(self.db.one("SELECT * FROM quests WHERE quest_id = 933"))
        gone = [e for e in r.events if e.kind == "quest_gone"]
        self.assertEqual((gone[0].quest_id, gone[0].reason), (933, "turned in"))

    def test_duplicates_from_two_relays(self):
        m = msg("QA", DRAKEO, "5.1", q=1, t="A")
        self.assertEqual(self.ing.ingest(self.relay, [m]).accepted, 1)
        r = self.ing.ingest(self.relay, [m])
        self.assertEqual((r.accepted, r.duplicates), (0, 1))

    def test_quest_list_prunes_stale(self):
        self.ing.ingest(self.relay, [msg("QA", DRAKEO, "1", q=1, t="A"), msg("QA", DRAKEO, "2", q=2, t="B")])
        self.ing.ingest(self.relay, [msg("QL", DRAKEO, "3", ids="2,3", part="1/1")])
        ids = sorted(r["quest_id"] for r in self.db.q("SELECT quest_id FROM quests"))
        self.assertEqual(ids, [2, 3])

    def test_quest_list_in_parts(self):
        self.ing.ingest(self.relay, [msg("QA", DRAKEO, "1", q=9, t="Old")])
        self.ing.ingest(self.relay, [msg("QL", DRAKEO, "2", ids="1,2", part="1/2")])
        self.assertIsNotNone(self.db.one("SELECT * FROM quests WHERE quest_id = 9"))  # waits for part 2
        self.ing.ingest(self.relay, [msg("QL", DRAKEO, "3", ids="3", part="2/2")])
        ids = sorted(r["quest_id"] for r in self.db.q("SELECT quest_id FROM quests"))
        self.assertEqual(ids, [1, 2, 3])

    def test_link(self):
        r = self.link(DRAKEO, MEMBER)
        self.assertEqual(self.db.character(SERVER, DRAKEO)["user_id"], MEMBER)
        self.assertEqual(r.events[-1].kind, "linked")

    def test_bad_link_code(self):
        r = self.ing.ingest(self.relay, [msg("LINK", DRAKEO, "x", code="NOPE12")])
        self.assertIsNone(self.db.character(SERVER, DRAKEO)["user_id"])
        self.assertIn("unknown or expired", r.to_json()["reason"])


class PersonalTokenTests(Base):
    def test_personal_token_rejects_unlinked_characters(self):
        r = self.ing.ingest(self.personal, [msg("QA", DRAKEO, "1", q=1, t="A")])
        self.assertEqual(r.rejected, 1)

    def test_personal_token_links_then_sends(self):
        self.link(DRAKEO, MEMBER, token=self.personal)
        r = self.ing.ingest(self.personal, [msg("QA", DRAKEO, "2", q=1, t="A")])
        self.assertEqual(r.accepted, 1)

    def test_link_and_quests_in_one_batch(self):
        code = self.db.new_link_code(SERVER, MEMBER)
        r = self.ing.ingest(self.personal, [msg("LINK", DRAKEO, "1", code=code), msg("QA", DRAKEO, "2", q=1, t="A")])
        self.assertEqual((r.accepted, r.rejected), (2, 0))

    def test_personal_token_cant_use_someone_elses_code(self):
        code = self.db.new_link_code(SERVER, OTHER)
        self.ing.ingest(self.personal, [msg("LINK", DRAKEO, "1", code=code)])
        self.assertIsNone(self.db.character(SERVER, DRAKEO)["user_id"])

    def test_servers_are_separate(self):
        other_server = self.db.check_token(self.db.new_token(2, OFFICER, "relay"))
        self.ing.ingest(other_server, [msg("QA", DRAKEO, "1", q=1, t="A")])
        self.assertEqual(self.db.quest_holders(SERVER, 1), [])


class AccountLinkTests(Base):
    ACC = "acc123"

    def test_link_one_links_known_alts(self):
        self.ing.ingest(self.relay, [msg("CH", ALT, "c1", a=self.ACC, n="Kali Hirashi")])
        code = self.db.new_link_code(SERVER, MEMBER)
        r = self.ing.ingest(self.relay, [msg("LINK", DRAKEO, "l1", code=code, a=self.ACC)])
        self.assertEqual(self.db.character(SERVER, ALT)["user_id"], MEMBER)
        self.assertEqual(r.events[-1].alts, [ALT])

    def test_new_alt_links_itself_later(self):
        code = self.db.new_link_code(SERVER, MEMBER)
        self.ing.ingest(self.relay, [msg("LINK", DRAKEO, "l1", code=code, a=self.ACC)])
        r = self.ing.ingest(self.relay, [msg("CH", ALT, "c1", a=self.ACC, n="Kali Hirashi")])
        self.assertEqual(self.db.character(SERVER, ALT)["user_id"], MEMBER)
        self.assertEqual([e.reason for e in r.events if e.kind == "linked"], ["alt"])

    def test_new_alt_on_personal_token(self):
        code = self.db.new_link_code(SERVER, MEMBER)
        self.ing.ingest(self.personal, [msg("LINK", DRAKEO, "l1", code=code, a=self.ACC)])
        r = self.ing.ingest(self.personal, [msg("CH", ALT, "c1", a=self.ACC),
                                            msg("QA", ALT, "q1", q=5, t="E")])
        self.assertEqual((r.accepted, r.rejected), (2, 0))

    def test_other_account_not_linked(self):
        code = self.db.new_link_code(SERVER, MEMBER)
        self.ing.ingest(self.relay, [msg("LINK", DRAKEO, "l1", code=code, a=self.ACC)])
        self.ing.ingest(self.relay, [msg("CH", "Someone Else-PvE", "c1", a="different")])
        self.assertIsNone(self.db.character(SERVER, "Someone Else-PvE")["user_id"])

    def test_old_database_is_migrated(self):
        import sqlite3, tempfile
        with tempfile.TemporaryDirectory() as d:
            path = os.path.join(d, "old.db")
            con = sqlite3.connect(path)
            con.execute("CREATE TABLE characters (server_id INTEGER, charkey TEXT, name TEXT, user_id INTEGER, "
                        "class TEXT, race TEXT, level INTEGER, guild TEXT, guild_rank TEXT, zone TEXT, "
                        "last_seen INTEGER, PRIMARY KEY (server_id, charkey))")
            con.commit(); con.close()
            db = Database(path)
            cols = {r[1] for r in db.conn.execute("PRAGMA table_info(characters)")}
            self.assertIn("account", cols)
            db.conn.close()


class LfgTests(Base):
    def setUp(self):
        super().setUp()
        self.link(DRAKEO, MEMBER, s="l1")
        self.link(ALT, MEMBER, s="l2")
        self.ing.ingest(self.relay, [
            msg("QA", DRAKEO, "1", q=933, t="Crown of the Earth", lvl=9, z="Teldrassil"),
            msg("QA", DRAKEO, "2", q=2459, t="Ferocitas the Dream Eater", lvl=8, z="Teldrassil"),
            msg("QA", ALT, "3", q=155, t="The Defias Brotherhood", lvl=18, z="Westfall", g=5),
            msg("QA", ALT, "4", q=166, t="The Defias Brotherhood", lvl=22, z="Westfall", g=5),
        ])
        self.rows = self.db.user_quests(SERVER, MEMBER)

    def test_user_quests_cover_all_alts(self):
        self.assertEqual(len(self.rows), 4)

    def test_match_single(self):
        m = lfg.match_quests("crown", self.rows)
        self.assertEqual([r["quest_id"] for r in m], [933])

    def test_match_ambiguous(self):
        m = lfg.match_quests("defias", self.rows)
        self.assertEqual(sorted(r["quest_id"] for r in m), [155, 166])

    def test_match_typo(self):
        m = lfg.match_quests("ferocitas dream", self.rows)
        self.assertEqual(m[0]["quest_id"], 2459)

    def test_no_match(self):
        self.assertEqual(lfg.match_quests("onyxia", self.rows), [])

    def test_choice_round_trip(self):
        row = self.rows[0]
        self.assertEqual(lfg.parse_choice(lfg.choice_value(row)), (row["quest_id"], row["charkey"]))
        self.assertLessEqual(len(lfg.choice_label(row)), 100)

    def test_progress_text(self):
        self.assertEqual(lfg.progress_text("4/8,0/1", 0), "4/8 · 0/1")
        self.assertIn("turn in", lfg.progress_text("8/8", 1))


if __name__ == "__main__":
    unittest.main()

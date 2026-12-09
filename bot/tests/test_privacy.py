"""/forgetme and deleting the data of servers the bot was removed from."""
import unittest

from app import events, guildchat, privacy, reports
from app.db import Database
from app.ingest import Ingestor

SERVER, OTHER = 1, 2
ME, OFFICER = 500, 600
BLIZZ = 1384671873593512078
MAIN, ALT, BOSS = "Omni Hum-PvP", "Omni Alt-PvP", "Boss Man-PvP"
NOW = 1796600000
DAY = 86400


class PrivacyTests(unittest.TestCase):
    def setUp(self):
        self.db = Database(":memory:")
        self.ing = Ingestor(self.db)
        self.n = 0
        # I play MAIN and ALT (one WoW account); the officer plays BOSS.
        self.line("CH", MAIN, n="Omni Hum", gri=4, a="acc1")
        self.line("CH", ALT, n="Omni Alt", gri=4, a="acc1")
        self.line("CH", BOSS, user=OFFICER, n="Boss Man", gri=0, a="acc9")
        self.line("GD", MAIN, day="20261206", m=5000, i="loot:100", x="")
        self.line("GD", BOSS, user=OFFICER, day="20261206", m=9000, i="loot:100", x="")
        self.line("QA", ALT, q=933, t="Some Quest", lvl=10, z="Westfall")
        self.line("PS", MAIN, d="Mining^175^225")
        self.eid = events.create(self.db, SERVER, "Deadmines", None, NOW + 3600, OFFICER)
        self.line("SU", MAIN, e=self.eid, st="yes")
        self.line("SU", BOSS, user=OFFICER, e=self.eid, st="yes")
        self.line("DKP", BOSS, user=OFFICER, a=20, r="raid", b="b1", d="Omni Hum~Boss Man")
        self.line("LOOT", BOSS, user=OFFICER, w="Omni Hum", c=5, n="Sword")
        self.line("KOS", MAIN, n="Grim Shadow", r="ganker", cp=5000)
        self.line("KOS", BOSS, user=OFFICER, n="Other Enemy")
        self.db.run("INSERT INTO roster (server_id, name, rank, rank_index, level, class, last_days, updated_at) "
                    "VALUES (?,?,?,?,?,?,?,?)", (SERVER, "Omni Hum", "Member", 4, 20, "MAGE", 0, NOW))
        self.db.run("INSERT INTO lfg_posts (server_id, channel_id, user_id, charkey, quest_id, created_at, expires_at, "
                    "joiners) VALUES (?,?,?,?,?,?,?,?)", (SERVER, 9, OFFICER, BOSS, 933, NOW, NOW + 7200, f"{ME},777"))

    def line(self, kind, f=MAIN, user=ME, server=SERVER, **fields):
        self.n += 1
        parts = [kind] + [f"{k}={v}" for k, v in sorted({**fields, "f": f, "s": f"g.{self.n}"}.items())]
        return guildchat.process(self.ing, server, user, BLIZZ, False, "[GL1]" + ";".join(parts), NOW)

    def count(self, sql, args=()):
        return self.db.one(f"SELECT COUNT(*) AS n FROM {sql}", args)["n"]

    def test_setup_is_what_we_think(self):
        self.assertEqual({c["charkey"] for c in self.db.user_characters(SERVER, ME)}, {MAIN, ALT})
        self.assertEqual(reports.dkp_balance(self.db, SERVER, f"u:{ME}"), 15)    # 20 DKP minus 5 for the sword
        self.assertEqual(self.count("kos_bounties"), 1)

    def test_forget_deletes_mine_and_keeps_others(self):
        out = privacy.forget_user(self.db, SERVER, ME, NOW)
        self.assertEqual(out["characters"], 2)
        for table in ("quests", "gold_days", "professions", "characters"):
            self.assertEqual(self.count(f"{table} WHERE charkey IN (?,?)", (MAIN, ALT)), 0, table)
        self.assertEqual(self.count("accounts WHERE account = 'acc1'"), 0)
        self.assertEqual(self.count("signups WHERE charkey = ? OR user_id = ?", (MAIN, ME)), 0)
        self.assertEqual(self.count("dkp_ledger WHERE target = ?", (f"u:{ME}",)), 0)
        self.assertEqual(self.count("loot WHERE winner = 'Omni Hum'"), 0)
        self.assertEqual(self.count("roster WHERE name = 'Omni Hum'"), 0)
        self.assertEqual(self.count("kos_bounties"), 0)                          # my bounty
        grim = self.db.one("SELECT * FROM kos WHERE nkey = 'grimshadow'")
        self.assertIsNotNone(grim)                                               # the enemy stays listed...
        self.assertIsNone(grim["added_by"])                                      # ...without my name
        self.assertEqual(self.db.one("SELECT joiners FROM lfg_posts")["joiners"], "777")
        # the officer's things are untouched
        self.assertEqual(self.db.character(SERVER, BOSS)["user_id"], OFFICER)
        self.assertEqual(self.count("gold_days WHERE charkey = ?", (BOSS,)), 1)
        self.assertEqual(self.count("signups WHERE charkey = ?", (BOSS,)), 1)
        self.assertEqual(reports.dkp_balance(self.db, SERVER, f"u:{OFFICER}"), 20)
        self.assertEqual(self.count("kos WHERE nkey = 'otherenemy'"), 1)
        self.assertEqual(events.get(self.db, self.eid)["status"], "open")

    def test_no_automatic_relink_after_forget(self):
        privacy.forget_user(self.db, SERVER, ME, NOW)
        _, evs, res = self.line("CH", MAIN, n="Omni Hum", gri=4, a="acc1")
        self.assertFalse([e for e in evs if e.kind == "linked"])
        self.assertEqual(res.rejected, 1)
        self.assertIsNone(self.db.character(SERVER, MAIN))                      # nothing stored
        self.line("GD", MAIN, day="20261207", m=1)
        self.assertEqual(self.count("gold_days WHERE charkey = ?", (MAIN,)), 0)

    def test_own_link_undoes_the_opt_out(self):
        privacy.forget_user(self.db, SERVER, ME, NOW)
        code = self.db.new_link_code(SERVER, ME)
        _, evs, _ = self.line("LINK", MAIN, code=code, a="acc1")
        self.assertTrue([e for e in evs if e.kind == "linked"])
        self.assertFalse(privacy.is_forgotten(self.db, SERVER, ME))
        self.line("CH", ALT, n="Omni Alt", gri=4, a="acc1")                    # alts link by account again
        self.assertEqual(self.db.character(SERVER, ALT)["user_id"], ME)

    def test_only_this_server_unless_everywhere(self):
        self.line("CH", MAIN, server=OTHER, n="Omni Hum", gri=4, a="acc1")
        self.assertEqual(privacy.user_servers(self.db, ME), [SERVER, OTHER])
        privacy.forget_user(self.db, SERVER, ME, NOW)
        self.assertEqual(self.db.character(OTHER, MAIN)["user_id"], ME)
        self.assertEqual(privacy.user_servers(self.db, ME), [OTHER])

    def test_forgetting_someone_with_nothing_is_fine(self):
        out = privacy.forget_user(self.db, SERVER, 999, NOW)
        self.assertEqual(out["characters"], 0)


class ServerPurgeTests(unittest.TestCase):
    def setUp(self):
        self.db = Database(":memory:")
        for sid in (SERVER, OTHER):
            self.db.server(sid)
            self.db.run("INSERT INTO characters (server_id, charkey, name, last_seen) VALUES (?,?,?,?)",
                        (sid, MAIN, "Omni Hum", NOW))
            eid = events.create(self.db, sid, "Party", None, NOW + 60, ME)
            events.set_signup(self.db, eid, "yes", NOW, user_id=ME)

    def test_removed_server_deleted_after_30_days(self):
        privacy.sync_servers(self.db, {OTHER}, NOW)                              # removed from SERVER
        self.assertEqual(privacy.purge_due(self.db, NOW + 29 * DAY), [])
        self.assertEqual(privacy.purge_due(self.db, NOW + 31 * DAY), [SERVER])
        for table in privacy.server_tables(self.db):
            self.assertEqual(self.db.one(f"SELECT COUNT(*) AS n FROM {table} WHERE server_id = ?",
                                         (SERVER,))["n"], 0, table)
        self.assertEqual(self.db.one("SELECT COUNT(*) AS n FROM signups")["n"], 1)   # OTHER's signup only
        self.assertIsNotNone(self.db.character(OTHER, MAIN))

    def test_added_back_in_time_keeps_everything(self):
        privacy.mark_left(self.db, SERVER, NOW)
        privacy.mark_back(self.db, SERVER)
        self.assertEqual(privacy.purge_due(self.db, NOW + 60 * DAY), [])
        self.assertIsNotNone(self.db.character(SERVER, MAIN))

    def test_left_time_not_reset_by_later_checks(self):
        privacy.mark_left(self.db, SERVER, NOW)
        privacy.sync_servers(self.db, {OTHER}, NOW + 20 * DAY)
        privacy.mark_left(self.db, SERVER, NOW + 25 * DAY)
        self.assertEqual(privacy.purge_due(self.db, NOW + 31 * DAY), [SERVER])


if __name__ == "__main__":
    unittest.main()

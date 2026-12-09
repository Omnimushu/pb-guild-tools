"""Tests for gold, roster, professions, inventory, events, DKP and MOTD."""
import datetime as dt
import unittest

from app import fmt, reports
from app.db import Database
from app.ingest import Ingestor

SERVER, OFFICER, MEMBER = 1, 100, 200
DRAKEO = "Drakeo Hirashi-PvE"
ALT = "Kali Hirashi-PvE"
TODAY = dt.date(2026, 12, 6)


def msg(kind, f, s, **fields):
    fields.update({"f": f, "s": s})
    return {"kind": kind, "fields": {k: str(v) for k, v in fields.items()}, "relay": "Drakeo Hirashi"}


class Base(unittest.TestCase):
    def setUp(self):
        self.db = Database(":memory:")
        self.ing = Ingestor(self.db)
        self.relay = self.db.check_token(self.db.new_token(SERVER, OFFICER, "relay"))
        self.personal = self.db.check_token(self.db.new_token(SERVER, MEMBER, "personal"))
        self.n = 0

    def send(self, kind, f=DRAKEO, token=None, **fields):
        self.n += 1
        return self.ing.ingest(token or self.relay, [msg(kind, f, f"t.{self.n}", **fields)])

    def link(self, charkey, user=MEMBER, account="acc1"):
        code = self.db.new_link_code(SERVER, user)
        self.send("LINK", charkey, code=code, a=account)


class GoldTests(Base):
    def test_gold_day_and_summary(self):
        self.link(DRAKEO)
        self.link(ALT)
        self.send("GD", DRAKEO, day="20261206", m=150000, i="loot:2000,quest:5000", x="repair:300")
        self.send("GD", DRAKEO, day="20261205", m=140000, i="vendor:1000", x="")
        self.send("GD", ALT, day="20261206", m=50000, i="loot:100", x="")
        # Later update of the same day replaces it.
        self.send("GD", DRAKEO, day="20261206", m=151000, i="loot:3000,quest:5000", x="repair:300")
        s = reports.gold_summary(self.db, SERVER, MEMBER, TODAY)
        self.assertEqual(s["total"], 201000)
        self.assertEqual(s["today_in"], {"loot": 3100, "quest": 5000})
        self.assertEqual(s["today_out"], {"repair": 300})
        self.assertEqual(sum(s["week_in"].values()), 9100)
        g = reports.guild_gold(self.db, SERVER)
        self.assertEqual(g["total"], 201000)

    def test_bad_day_rejected(self):
        r = self.send("GD", day="nope", m=1)
        self.assertIn("bad gold day", r.to_json()["reason"])

    def test_personal_token_only_own_gold(self):
        r = self.send("GD", DRAKEO, token=self.personal, day="20261206", m=1)
        self.assertEqual(r.rejected, 1)

    def test_money_format(self):
        self.assertEqual(fmt.money(1234567), "123g 45s 67c")
        self.assertEqual(fmt.money(305), "3s 5c")
        self.assertEqual(fmt.money(-50), "-50c")
        self.assertEqual(fmt.parse_sources("loot:12,vendor:3,bad,x:y"), {"loot": 12, "vendor": 3})


class RosterTests(Base):
    def test_full_then_deltas(self):
        self.send("RF", d="Drakeo Hirashi^Officer^1^11^DRUID^0~Old Timer^Member^3^60^MAGE^40", part="1/2")
        self.assertEqual(reports.roster_by_rank(self.db, SERVER), [])     # waits for part 2
        self.send("RF", d="Kali Hirashi^Member^3^5^ROGUE^2", part="2/2")
        self.assertEqual([r["name"] for r in reports.roster_by_rank(self.db, SERVER)],
                         ["Drakeo Hirashi", "Old Timer", "Kali Hirashi"])   # rank, then level
        self.send("RM", d="Kali Hirashi^Member^3^6^ROGUE^0", part="1/1")
        self.send("RX", d="Old Timer", part="1/1")
        rows = {r["name"]: r for r in reports.roster_by_rank(self.db, SERVER)}
        self.assertEqual(set(rows), {"Drakeo Hirashi", "Kali Hirashi"})
        self.assertEqual(rows["Kali Hirashi"]["level"], 6)
        # A new full list drops members it doesn't contain.
        self.send("RF", d="Drakeo Hirashi^Officer^1^12^DRUID^0", part="1/1")
        self.assertEqual([r["name"] for r in reports.roster_by_rank(self.db, SERVER)], ["Drakeo Hirashi"])

    def test_inactive(self):
        self.send("RF", d="A^M^3^60^MAGE^40~B^M^3^60^MAGE^3", part="1/1")
        self.assertEqual([r["name"] for r in reports.inactive(self.db, SERVER, 14)], ["A"])

    def test_personal_token_cannot_send_roster(self):
        self.link(DRAKEO)
        r = self.send("RM", DRAKEO, token=self.personal, d="X^M^3^1^MAGE^0", part="1/1")
        self.assertIn("needs a relay token", r.to_json()["reason"])

    def test_rank_index_and_levelup_event(self):
        self.send("CH", DRAKEO, n="Drakeo Hirashi", l=11, gri=1, cl="DRUID")
        r = self.send("CH", DRAKEO, n="Drakeo Hirashi", l=12, gri=1, cl="DRUID")
        self.assertEqual(self.db.character(SERVER, DRAKEO)["rank_index"], 1)
        self.assertEqual([(e.kind, e.reason) for e in r.events if e.kind == "levelup"], [("levelup", "12")])

    def test_whois_lookup(self):
        self.link(DRAKEO)
        self.send("CH", DRAKEO, n="Drakeo Hirashi", l=11)
        self.assertEqual(reports.find_character(self.db, SERVER, "drakeo hirashi")["charkey"], DRAKEO)
        self.assertEqual(reports.find_character(self.db, SERVER, "Drak")["charkey"], DRAKEO)
        self.assertIn("Drakeo Hirashi", reports.character_choices(self.db, SERVER, "dra"))


class ProfessionTests(Base):
    def test_skills_and_recipes(self):
        self.link(DRAKEO)
        self.send("CH", DRAKEO, n="Drakeo Hirashi", l=20)
        self.send("PS", DRAKEO, d="First Aid^80^150~Tailoring^95^150", part="1/1")
        self.send("PR", DRAKEO, p="First Aid", d="3275^Linen Bandage~3276^Heavy Linen Bandage", part="1/1")
        self.send("PR", DRAKEO, p="Tailoring", d="10002570^Linen Cloak", part="1/1")
        found = reports.crafters(self.db, SERVER, "linen bandage")
        self.assertEqual({r["name"] for r in found["recipes"]}, {"Linen Bandage", "Heavy Linen Bandage"})
        found = reports.crafters(self.db, SERVER, "tailoring")
        self.assertEqual([(p["char_name"], p["rank"]) for p in found["profession"]], [("Drakeo Hirashi", 95)])
        self.assertIn("Tailoring", reports.recipe_choices(self.db, SERVER, "tail"))
        self.assertIn("Linen Cloak", reports.recipe_choices(self.db, SERVER, "cloak"))
        # A new full list replaces the old one (dropped First Aid).
        self.send("PS", DRAKEO, d="Tailoring^100^150", part="1/1")
        rows = self.db.q("SELECT profession FROM professions WHERE server_id = ?", (SERVER,))
        self.assertEqual([r["profession"] for r in rows], ["Tailoring"])

    def test_recipe_url(self):
        from app.commands_guild import recipe_url
        self.assertTrue(recipe_url(3275).endswith("/spell=3275"))
        self.assertTrue(recipe_url(10002570).endswith("/item=2570"))

    def test_personal_token_own_character_only(self):
        self.link(DRAKEO)
        self.assertEqual(self.send("PS", DRAKEO, token=self.personal, d="Mining^1^75", part="1/1").rejected, 0)
        self.assertEqual(self.send("PS", ALT, token=self.personal, d="Mining^1^75", part="1/1").rejected, 1)


class InventoryTests(Base):
    def test_full_delta_and_find(self):
        self.link(DRAKEO)
        self.send("CH", DRAKEO, n="Drakeo Hirashi", l=20)
        self.send("IF", DRAKEO, l="bags", d="2589^12^Linen Cloth~6948^1^Hearthstone", part="1/2")
        self.assertEqual(reports.item_holders(self.db, SERVER, "linen"), [])      # waits for part 2
        self.send("IF", DRAKEO, l="bags", d="118^3^Minor Healing Potion", part="2/2")
        self.send("IF", DRAKEO, l="bank", d="2589^20", part="1/1")
        rows = reports.item_holders(self.db, SERVER, "linen cloth")
        self.assertEqual(sorted((r["location"], r["count"]) for r in rows), [("bags", 12), ("bank", 20)])
        self.assertEqual(reports.item_holders(self.db, SERVER, "2589")[0]["item_name"], "Linen Cloth")
        # Changes: more cloth, potions gone.
        self.send("ID", DRAKEO, l="bags", d="118^0~2589^15", part="1/1")
        self.assertEqual(reports.item_holders(self.db, SERVER, "potion"), [])
        self.assertEqual([r["count"] for r in reports.item_holders(self.db, SERVER, "linen") if r["location"] == "bags"],
                         [15])
        self.assertIn("Linen Cloth", reports.item_choices(self.db, SERVER, "lin"))
        # A new full list replaces just that place.
        self.send("IF", DRAKEO, l="bags", d="6948^1", part="1/1")
        self.assertEqual([r["location"] for r in reports.item_holders(self.db, SERVER, "linen")], ["bank"])

    def test_bad_place(self):
        r = self.send("ID", l="mailbox", d="1^1", part="1/1")
        self.assertIn("bad inventory place", r.to_json()["reason"])

    def test_personal_token_own_only(self):
        self.link(DRAKEO)
        self.assertEqual(self.send("ID", ALT, token=self.personal, l="bags", d="1^1").rejected, 1)


NOW = 1796558400          # 2026-12-06 12:00 UTC (a Sunday)


class EventTests(Base):
    def test_parse_when(self):
        from app import events
        p = lambda t, tz=0: events.parse_when(t, tz, NOW)
        self.assertEqual(p("2026-12-24 20:00"), int(dt.datetime(2026, 12, 24, 20, tzinfo=dt.timezone.utc).timestamp()))
        self.assertEqual(p("24/12 8pm"), p("2026-12-24 20:00"))
        self.assertEqual(p("today 20:00"), NOW + 8 * 3600)
        self.assertEqual(p("20:00"), NOW + 8 * 3600)
        self.assertEqual(p("11:00"), NOW + 23 * 3600)          # already past today -> tomorrow
        self.assertEqual(p("tomorrow 12:00"), NOW + 24 * 3600)
        self.assertEqual(p("friday 19:30"), NOW + 5 * 86400 + 7.5 * 3600)
        self.assertEqual(p("2026-12-24 20:00", tz=1), p("2026-12-24 19:00"))   # UTC+1
        self.assertEqual(p("1/1 12:00"), p("2027-01-01 12:00"))  # day/month already past -> next year
        for bad in ("", "soon", "25:00", "2026-13-01 10:00", "blursday 10:00"):
            with self.assertRaises(ValueError):
                p(bad)

    def _event(self):
        from app import events
        return events.create(self.db, SERVER, "Deadmines", "Meet at Sentinel Hill", NOW + 3600, OFFICER)

    def test_signups_from_game_and_discord_merge(self):
        from app import events
        eid = self._event()
        self.link(DRAKEO)
        self.send("CH", ALT, n="Kali Hirashi")
        r = self.send("SU", DRAKEO, e=eid, st="maybe")
        self.assertEqual([(e.kind, e.ref) for e in r.events if e.kind == "event_changed"], [("event_changed", eid)])
        self.send("SU", ALT, e=eid, st="yes")                    # unlinked character signs up as itself
        events.set_signup(self.db, eid, "yes", NOW, user_id=MEMBER)  # same person clicks Sign up in Discord
        su = events.signups(self.db, SERVER, eid)
        self.assertEqual(sorted(s["name"] for s in su["yes"]), ["Drakeo Hirashi", "Kali Hirashi"])
        self.assertEqual(su["maybe"], [])
        self.assertEqual([e["id"] for e in events.upcoming(self.db, SERVER, NOW)], [eid])
        self.assertEqual(events.status_for(self.db, SERVER, eid, MEMBER), "yes")
        self.assertFalse(events.status_for(self.db, SERVER, eid, OFFICER))   # the officer hasn't answered
        self.assertEqual(su["no"], [])

    def test_bad_signups(self):
        eid = self._event()
        self.assertIn("bad signup status", self.send("SU", e=eid, st="perhaps").to_json()["reason"])
        self.assertIn("unknown or closed event", self.send("SU", e=999, st="yes").to_json()["reason"])
        self.db.run("UPDATE events SET status = 'cancelled' WHERE id = ?", (eid,))
        self.assertIn("unknown or closed event", self.send("SU", e=eid, st="yes").to_json()["reason"])
        other = self.db.check_token(self.db.new_token(2, OFFICER, "relay"))
        self.assertIn("unknown or closed event", self.send("SU", token=other, e=999, st="yes").to_json()["reason"])

    def test_old_events_drop_out(self):
        from app import events
        events.create(self.db, SERVER, "Old", None, NOW - 4 * 3600, OFFICER)
        events.create(self.db, SERVER, "Now", None, NOW - 3600, OFFICER)
        self.assertEqual([e["title"] for e in events.upcoming(self.db, SERVER, NOW)], ["Now"])


class LootTests(Base):
    def test_loot_needs_rank(self):
        self.send("CH", DRAKEO, n="Drakeo Hirashi", gri=3)
        r = self.send("LOOT", DRAKEO, w="Kali Hirashi", c=10, i=2244, n="Krol Blade")
        self.assertIn("isn't allowed to award loot", r.to_json()["reason"])
        self.db.run("UPDATE servers SET loot_rank = 3 WHERE server_id = ?", (SERVER,))
        r = self.send("LOOT", DRAKEO, w="Kali Hirashi", c=10, i=2244, n="Krol Blade")
        self.assertEqual(r.to_json()["reason"], "")

    def test_loot_dkp_and_announcements(self):
        from app import commands_officer
        self.send("CH", DRAKEO, n="Drakeo Hirashi", gri=1)
        self.link(ALT)                                           # Kali is linked to MEMBER
        self.send("CH", ALT, n="Kali Hirashi")
        self.db.run("INSERT INTO dkp_ledger (server_id, target, amount, at) VALUES (?,?,?,?)",
                    (SERVER, f"u:{MEMBER}", 50, NOW))
        r = self.send("LOOT", DRAKEO, w="Kali Hirashi", c=30, i=2244, n="Krol Blade")
        self.send("LOOT", DRAKEO, w="Some Pug", c=0, n="Linen Cloth")
        self.assertEqual(reports.dkp_balance(self.db, SERVER, f"u:{MEMBER}"), 20)
        self.assertEqual(reports.dkp_balance(self.db, SERVER, "c:Some Pug"), 0)
        ev = [e for e in r.events if e.kind == "loot"][0]
        text = commands_officer.announcement_for(self.db, ev)
        self.assertIn("**Kali Hirashi** received [Krol Blade](<https://www.wowhead.com/forever/item=2244>)", text)
        self.assertIn("30 DKP", text)
        self.assertEqual([(reports.target_name(self.db, SERVER, r["target"]), r["dkp"])
                          for r in reports.dkp_standings(self.db, SERVER, 10)], [("Kali Hirashi", 20)])
        # A character given DKP before linking still counts for its owner.
        self.db.run("INSERT INTO dkp_ledger (server_id, target, amount, at) VALUES (?,?,?,?)",
                    (SERVER, "c:Kali Hirashi", 5, NOW))
        targets = commands_officer.user_targets(self.db, SERVER, MEMBER)
        self.assertEqual(commands_officer.balance(self.db, SERVER, targets), 25)

    def test_group_dkp_in_parts(self):
        from app import commands_officer
        self.send("CH", DRAKEO, n="Drakeo Hirashi", gri=1)
        self.link(ALT)
        self.send("CH", ALT, n="Kali Hirashi")
        r = self.send("DKP", DRAKEO, a=10, r="Onyxia", b="x1", d="Kali Hirashi~Some Pug", part="1/2")
        self.assertEqual(reports.dkp_balance(self.db, SERVER, "c:Some Pug"), 0)     # waits for part 2
        r = self.send("DKP", DRAKEO, a=10, r="Onyxia", b="x1", d="Other Pug~Kali Hirashi", part="2/2")
        self.assertEqual(reports.dkp_balance(self.db, SERVER, f"u:{MEMBER}"), 10)   # counted once
        self.assertEqual(reports.dkp_balance(self.db, SERVER, "c:Some Pug"), 10)
        self.assertEqual(reports.dkp_balance(self.db, SERVER, "c:Other Pug"), 10)
        ev = [e for e in r.events if e.kind == "dkp"][0]
        self.assertEqual(commands_officer.announcement_for(self.db, ev),
                         "➕ +10 DKP to **3 members** (Onyxia) — by Drakeo Hirashi")

    def test_dkp_remove_single_and_rank_check(self):
        self.send("CH", DRAKEO, n="Drakeo Hirashi", gri=4)
        r = self.send("DKP", DRAKEO, a=-5, r="late", b="y", d="Some Pug")
        self.assertIn("isn't allowed to change DKP", r.to_json()["reason"])
        self.send("CH", DRAKEO, n="Drakeo Hirashi", gri=0)
        self.send("DKP", DRAKEO, a=-5, r="late", b="y2", d="Some Pug")
        self.assertEqual(reports.dkp_balance(self.db, SERVER, "c:Some Pug"), -5)

    def test_levelup_announcement(self):
        from app import commands_officer
        from app.ingest import Event
        self.send("CH", DRAKEO, n="Drakeo Hirashi", l=19)
        self.assertIsNone(commands_officer.announcement_for(self.db, Event("levelup", SERVER, DRAKEO, reason="19")))
        self.assertIn("level **20**",
                      commands_officer.announcement_for(self.db, Event("levelup", SERVER, DRAKEO, reason="20")))


if __name__ == "__main__":
    unittest.main()


class KosTests(Base):
    def setUp(self):
        super().setUp()
        self.link(DRAKEO)                                   # MEMBER plays Drakeo
        self.send("CH", DRAKEO, n="Drakeo Hirashi", gri=3)
        self.send("CH", "Bo Killer-PvE", n="Bo Killer", gri=4)

    def test_add_bounty_and_first_kill_claims(self):
        r = self.send("KOS", DRAKEO, n="Grim Shadow", r="ganked lowbies", cp=12345, l=60, c="ROGUE")
        self.assertIn("put **Grim Shadow** on the Kill on Sight list (ganked lowbies). Bounty: **1g 23s 45c**",
                      r.events[0].reason)
        r = self.send("KOS", ALT, n="Grim-Shadow", cp=10000)       # same player, another bounty
        self.assertIn("total 2g 23s 45c", r.events[0].reason)
        b = self.db.q("SELECT poster, copper FROM kos_bounties WHERE server_id = ? ORDER BY copper DESC", (SERVER,))
        self.assertEqual((b[0]["poster"], b[0]["copper"]), ("Drakeo Hirashi", 12345))
        r = self.send("KOSKILL", "Bo Killer-PvE", n="Grim Shadow", z="Stranglethorn Vale")
        kinds = [e.kind for e in r.events]
        self.assertEqual(kinds.count("kos_bounty"), 1)              # only Drakeo is linked to a Discord user
        dm = [e for e in r.events if e.kind == "kos_bounty"][0]
        self.assertEqual(dm.user_id, MEMBER)
        self.assertIn("please pay **Bo Killer** **1g 23s 45c**", dm.reason)
        self.assertIn("claims the **2g 23s 45c** bounty", r.events[0].reason)
        # the second kill only counts
        r = self.send("KOSKILL", DRAKEO, n="Grim Shadow")
        self.assertIn("(kill #2)", r.events[0].reason)
        self.assertFalse([e for e in r.events if e.kind == "kos_bounty"])
        k = self.db.one("SELECT * FROM kos WHERE server_id = ?", (SERVER,))
        self.assertEqual((k["kills"], k["claimed_by"]), (2, "Bo Killer"))
        self.assertFalse(self.db.q("SELECT 1 FROM kos_bounties WHERE server_id = ?", (SERVER,)))
        # a new bounty reopens it
        self.send("KOS", DRAKEO, n="Grim Shadow", cp=500)
        k = self.db.one("SELECT * FROM kos WHERE server_id = ?", (SERVER,))
        b = self.db.one("SELECT copper FROM kos_bounties WHERE server_id = ?", (SERVER,))
        self.assertEqual((k["claimed_by"] or "", b["copper"]), ("", 500))

    def test_remove_only_adder_or_officer(self):
        self.send("KOS", DRAKEO, n="Grim Shadow")
        r = self.send("KOSDEL", "Bo Killer-PvE", n="Grim Shadow")
        self.assertIn("can't remove", r.to_json()["reason"])
        self.send("KOSDEL", DRAKEO, n="grim shadow")
        self.assertIsNone(self.db.one("SELECT * FROM kos"))

    def test_kill_of_unknown_player_ignored(self):
        r = self.send("KOSKILL", DRAKEO, n="Nobody")
        self.assertFalse(r.events)

    def test_own_bounty_kill_no_payment_dm(self):
        self.send("KOS", DRAKEO, n="Grim Shadow", cp=500)
        r = self.send("KOSKILL", DRAKEO, n="Grim Shadow")
        self.assertIn("claims", r.events[0].reason)
        self.assertFalse([e for e in r.events if e.kind == "kos_bounty"])


class SplitLinesTests(unittest.TestCase):
    def test_never_breaks_inside_a_line(self):
        from app.bot import split_lines
        lines = [f"• [Quest number {i} (lvl 40, Stranglethorn Vale)](<https://www.wowhead.com/quest={i}>) — 0/1"
                 for i in range(60)]
        chunks = split_lines(lines, 1990)
        self.assertGreater(len(chunks), 1)
        self.assertTrue(all(len(c) <= 1990 for c in chunks))
        self.assertEqual("\n".join(chunks).split("\n"), lines)

"""Discord -> game data lines."""
import time
import unittest

from app import events, gamefeed
from app.db import Database
from app.ingest import Ingestor

SERVER, OFFICER = 1, 100


class EncodingTests(unittest.TestCase):
    def test_encode_cleans_separators(self):
        p = gamefeed.encode("BMOTD", {"t": "Raid; at 8=late | bring pots", "v": 5, "x": None})
        self.assertEqual(p, "BMOTD;t=Raid  at 8 late / bring pots;v=5")

    def test_short_payload_one_line(self):
        self.assertEqual(gamefeed.lines("BLR;r=1;v=2"), ["[GL1]BLR;r=1;v=2"])

    def test_long_payload_split_and_rejoined(self):
        payload = "BDKS;d=" + "~".join(gamefeed.pack(f"Player Number {i}", i * 3, "Alt One,Alt Two")
                                       for i in range(60)) + ";v=9"
        out = gamefeed.lines(payload)
        self.assertGreater(len(out), 1)
        pieces = []
        for n, line in enumerate(out, 1):
            self.assertLessEqual(len(line), gamefeed.MAX_LINE)
            head, piece = line[len("[GL1]>"):].split(">", 1)
            _id, i, total = head.split("/")
            self.assertEqual((int(i), int(total)), (n, len(out)))
            self.assertEqual(piece, piece.strip())          # Discord would trim the ends
            pieces.append(piece)
        self.assertEqual("".join(pieces), payload)


class SnapshotTests(unittest.TestCase):
    def setUp(self):
        self.db = Database(":memory:")
        self.ing = Ingestor(self.db)
        self.db.server(SERVER)

    def test_finds_latest_game_channel(self):
        class FakeBot:
            db = self.db
            def get_channel(self, cid): return f"channel {cid}"
        feed = gamefeed.Feed(FakeBot())
        self.assertIsNone(feed.channel(SERVER))
        self.db.run("INSERT INTO game_channels VALUES (?,?,?)", (11, SERVER, 100))
        self.db.run("INSERT INTO game_channels VALUES (?,?,?)", (22, SERVER, 200))
        self.assertEqual(feed.channel(SERVER), "channel 22")

    def test_data_id_stable_until_server_data_is_deleted(self):
        from app import privacy

        def data_id():
            snap = gamefeed.snapshot(self.db, SERVER)[-1]
            return dict(p.split("=", 1) for p in snap.split(";")[1:])["d"]
        first = data_id()
        self.assertTrue(first)
        self.assertEqual(data_id(), first)              # same data: addons don't resend
        privacy.purge_server(self.db, SERVER)
        self.assertNotEqual(data_id(), first)           # starts empty: addons send everything

    def test_snapshot_contents(self):
        now = int(time.time())
        eid = events.create(self.db, SERVER, "Deadmines run", "Meet at the inn", now + 3600, OFFICER)
        events.set_signup(self.db, eid, "yes", now, charkey="Drakeo Hirashi-PvE")
        self.db.conn.commit()
        self.db.run("INSERT INTO dkp_ledger (server_id, target, amount, reason, by_name, at) VALUES (?,?,?,?,?,?)",
                    (SERVER, "c:Kali Hirashi", 15, "raid", "x", now))
        self.db.run("UPDATE servers SET motd = 'Raid tonight', motd_at = 1, motd_by = 'GM' WHERE server_id = ?",
                    (SERVER,))
        snap = gamefeed.snapshot(self.db, SERVER)
        kinds = [p.split(";")[0] for p in snap]
        self.assertEqual(kinds, ["BEV", "BDKS", "BMOTD", "BSNAP"])
        self.assertIn("t=Deadmines run", snap[0])
        self.assertIn("y=Drakeo Hirashi", snap[0])
        self.assertIn("d=Kali Hirashi^15^", snap[1])
        self.assertIn(f"ev={eid}", snap[3])
        v = gamefeed.version(self.db, SERVER)
        self.assertTrue(all(p.endswith(f"v={v}") or f";v={v}" in p for p in snap))

    def test_versions_only_go_up(self):
        a = gamefeed.bump(self.db, SERVER, now=1000)
        b = gamefeed.bump(self.db, SERVER, now=1000)
        c = gamefeed.bump(self.db, SERVER, now=900)
        self.assertTrue(a < b < c)

    def test_cancelled_event_is_removed(self):
        eid = events.create(self.db, SERVER, "Old", None, int(time.time()) + 60, OFFICER)
        self.db.run("UPDATE events SET status = 'cancelled' WHERE id = ?", (eid,))
        p = gamefeed.event_payload(self.db, SERVER, events.get(self.db, eid), 7)
        self.assertEqual(p, f"BEVX;id={eid};v=7")

    def test_sync_request_event(self):
        relay = self.db.check_token(self.db.new_token(SERVER, OFFICER, "relay"))
        r = self.ing.ingest(relay, [{"kind": "SYNC", "fields": {"f": "Drakeo Hirashi-PvE", "s": "1", "v": "42"}}])
        self.assertEqual([(e.kind, e.ref) for e in r.events], [("sync", 42)])


if __name__ == "__main__":
    unittest.main()

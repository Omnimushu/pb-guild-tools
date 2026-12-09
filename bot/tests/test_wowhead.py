import asyncio
import sqlite3
import unittest

from app.commands_links import find_link_requests, parse_value
from app.wowhead import Wowhead, tooltip_to_text

# Trimmed real tooltip from nether.wowhead.com (dataEnv=16).
THUNDERFURY = (
    '<table><tr><td><!--nstart--><b class="q5">Thunderfury, Blessed Blade of the Windseeker</b><!--nend-->'
    '<br />Binds when picked up<br /><!--ebstats--><table width="100%"><tr><td>One-Hand</td>'
    '<th>Sword</th></tr></table><span>44 - 115 Damage</span><br />(56.8 damage per second)'
    '<br />+5 Agility<br />Sell Price: <span class="moneygold">25</span> <span class="moneysilver">5</span>'
    '</td></tr></table>'
)


class TooltipTextTests(unittest.TestCase):
    def test_tooltip_to_text(self):
        text = tooltip_to_text(THUNDERFURY)
        lines = text.split("\n")
        self.assertEqual(lines[0], "Thunderfury, Blessed Blade of the Windseeker")
        self.assertIn("Binds when picked up", lines)
        self.assertIn("One-Hand Sword", lines)
        self.assertIn("+5 Agility", lines)
        self.assertIn("Sell Price: 25g 5s", text)


class LinkParsingTests(unittest.TestCase):
    def test_brackets(self):
        reqs = find_link_requests("anyone have [Thunderfury, Blessed Blade of the Windseeker] or [spell:Fireball]?")
        self.assertEqual(reqs, [(("item", "spell"), "Thunderfury, Blessed Blade of the Windseeker"),
                                (("spell",), "Fireball")])

    def test_limits_and_code_blocks(self):
        self.assertEqual(find_link_requests("```[Linen Cloth]```"), [])
        self.assertEqual(len(find_link_requests("[aa] [bb] [cc] [dd] [ee]")), 3)
        self.assertEqual(find_link_requests("[x]"), [])   # too short

    def test_parse_value(self):
        self.assertEqual(parse_value("item:19019"), ("item", 19019))
        self.assertIsNone(parse_value("Thunderfury"))


class FakeWowhead(Wowhead):
    """Wowhead client with canned HTTP responses."""

    def __init__(self, responses):
        super().__init__(sqlite3.connect(":memory:"))
        self.responses = responses
        self.calls = []

    async def _get_json(self, url, params):
        self.calls.append((url, dict(params)))
        for key, value in self.responses.items():
            if key in url:
                return value
        return None


class ClientTests(unittest.TestCase):
    def setUp(self):
        self.wh = FakeWowhead({
            "suggestions-template": {"results": [
                {"type": 6, "id": 27648, "name": "Thunderfury", "icon": "spell_nature_cyclone"},
                {"type": 3, "id": 19019, "name": "Thunderfury, Blessed Blade of the Windseeker",
                 "icon": "inv_sword_39", "quality": 5},
                {"type": 5, "id": 7787, "name": "Rise, Thunderfury!"},
            ]},
            "tooltip/item/19019": {"name": "Thunderfury, Blessed Blade of the Windseeker", "quality": 5,
                                   "icon": "inv_sword_39", "tooltip": THUNDERFURY},
        })

    def run_async(self, coro):
        return asyncio.run(coro)

    def test_search_filters_kinds(self):
        hits = self.run_async(self.wh.search("thunderfury", ("item",)))
        self.assertEqual([(h.kind, h.id) for h in hits], [("item", 19019)])

    def test_get_uses_forever_env_and_caches(self):
        e = self.run_async(self.wh.get("item", 19019))
        self.assertEqual(e.url, "https://www.wowhead.com/forever/item=19019")
        self.assertEqual(e.icon_url, "https://wow.zamimg.com/images/wow/icons/large/inv_sword_39.jpg")
        self.assertEqual(e.color, 0xFF8000)
        self.assertEqual(self.wh.calls[0][1]["dataEnv"], 16)
        self.run_async(self.wh.get("item", 19019))
        self.assertEqual(len(self.wh.calls), 1)    # second lookup came from the cache

    def test_find_exact_prefers_items(self):
        e = self.run_async(self.wh.find("Thunderfury, Blessed Blade of the Windseeker", exact=True))
        self.assertEqual((e.kind, e.id), ("item", 19019))

    def test_find_exact_rejects_partial(self):
        self.assertIsNone(self.run_async(self.wh.find("thunder", ("item",), exact=True)))


if __name__ == "__main__":
    unittest.main()


class LinkedTextTests(unittest.TestCase):
    def test_names_become_links(self):
        from app.commands_links import linked_text, find_link_requests
        from app.wowhead import Entity
        pb = Entity("item", 2447, "Peacebloom", "inv_misc_flower_02", 1, "Peacebloom")
        fb = Entity("spell", 133, "Fireball", None, None, "Fireball")
        text = "WTS [Peacebloom] x20, also [spell:Fireball] and [not an item]"
        self.assertEqual(len(find_link_requests(text)), 3)
        out = linked_text(text, {("", "peacebloom"): pb, ("spell", "fireball"): fb})
        self.assertEqual(out, r"WTS [\[Peacebloom\]](<https://www.wowhead.com/forever/item=2447>) x20, also "
                              r"[\[Fireball\]](<https://www.wowhead.com/forever/spell=133>) and [not an item]")

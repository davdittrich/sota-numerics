"""Injected text must not name skills that only the author's machine has."""
import json
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
# Fixed set of author-side skills.
AUTHOR_SKILL = re.compile(r"ponytail|kaizen|good-code|caveman", re.IGNORECASE)


class FragmentsAreSelfContained(unittest.TestCase):
    def test_no_fragment_or_banner_names_an_author_side_skill(self):
        fragments = sorted((ROOT / "fragments").glob("*.md"))
        hook = ROOT / "hooks" / "session-start.sh"
        banners = [line for line in hook.read_text(encoding="utf-8").splitlines()
                   if "FRAMING=" in line]
        self.assertTrue(fragments and banners, "nothing to check")
        injected = [f.read_text(encoding="utf-8") for f in fragments] + banners
        self.assertEqual([m for text in injected for m in AUTHOR_SKILL.findall(text)], [])

    def test_verifier_contributions_sit_at_the_point_gsd_delivers(self):
        # gsd-core delivers into: verifier contributions only at execute:post.
        manifest = json.loads((ROOT / "capability.json").read_text(encoding="utf-8"))
        points = {c["point"] for c in manifest["contributions"] if c["into"] == "verifier"}
        self.assertEqual(points, {"execute:post"})

    def test_executor_verifier_and_ship_share_the_speed_claim_bar(self):
        # Separate agents: none sees another's fragment.
        for name in ("executor-numerics.md", "verifier-precision.md", "ship-precision-advisory.md"):
            text = (ROOT / "fragments" / name).read_text(encoding="utf-8")
            self.assertIn("3 or more runs per side", text, name)
            self.assertRegex(text, r"larger (of the two )?run-to-run range", name)


if __name__ == "__main__":
    unittest.main()

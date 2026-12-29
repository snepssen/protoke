"""The project page: it matches its sources, and everything it shows exists."""

from html.parser import HTMLParser
from pathlib import Path
import re
import subprocess
import sys
import unittest


ROOT = Path(__file__).resolve().parents[1]
DOCS = ROOT / "docs"
SITE = DOCS / "index.html"


class SiteParser(HTMLParser):
    def __init__(self):
        super().__init__()
        self.ids = []
        self.fragments = []
        self.sources = []
        self.images_without_alt = []
        self.buttons_without_type = []
        self.inline_handlers = []

    def handle_starttag(self, tag, attrs):
        values = dict(attrs)
        if "id" in values:
            self.ids.append(values["id"])
        if tag == "a" and values.get("href", "").startswith("#"):
            self.fragments.append(values["href"][1:])
        if tag in ("img", "source", "script", "video"):
            for key in ("src", "poster"):
                if values.get(key):
                    self.sources.append(values[key])
        if tag == "link" and values.get("href"):
            self.sources.append(values["href"])
        if tag == "img" and not values.get("alt"):
            self.images_without_alt.append(values.get("src", "unknown"))
        if tag == "button" and values.get("type") != "button":
            self.buttons_without_type.append(values.get("id", "unnamed"))
        self.inline_handlers.extend(name for name, _ in attrs if name.startswith("on"))


class SiteTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.html = SITE.read_text(encoding="utf-8")
        cls.parser = SiteParser()
        cls.parser.feed(cls.html)

    def test_the_page_is_what_its_sources_build(self):
        # An edit made in index.html alone disappears at the next build.
        built = subprocess.run([sys.executable, str(DOCS / "build.py"), "--check"], capture_output=True, text=True)
        self.assertEqual(built.returncode, 0, built.stdout + built.stderr)

    def test_ids_are_unique_and_fragments_resolve(self):
        self.assertEqual(len(self.parser.ids), len(set(self.parser.ids)))
        for fragment in self.parser.fragments:
            self.assertIn(fragment, self.parser.ids, f"#{fragment} goes nowhere")

    def test_images_and_buttons_are_labelled(self):
        self.assertEqual(self.parser.images_without_alt, [])
        self.assertEqual(self.parser.buttons_without_type, [])

    def test_no_inline_event_handlers(self):
        self.assertEqual(self.parser.inline_handlers, [])

    def test_every_local_asset_the_page_asks_for_exists(self):
        """A 404 on a page nobody rebuilds locally is silent for a long time."""
        for source in self.parser.sources:
            if source.startswith(("http://", "https://", "//", "data:")):
                continue
            self.assertTrue((DOCS / source).is_file(),
                            f"{source} is referenced but not published")

    def test_the_page_points_at_its_own_repository(self):
        self.assertIn("github.com/snepssen/protoke", self.html)


class PictureTests(unittest.TestCase):
    """The faces, windows and clips are the app's own output, not drawings of it."""

    @classmethod
    def setUpClass(cls):
        cls.html = SITE.read_text(encoding="utf-8")
        cls.script = (DOCS / "site.js").read_text(encoding="utf-8")

    def test_every_built_in_expression_is_shown(self):
        import sys

        sys.path.insert(0, str(ROOT))
        import face_presets

        shown = set(re.findall(r"img/face-([a-z]+)\.webp", self.html))
        self.assertEqual(shown, {item["name"] for item in face_presets.catalogue() if item["builtin"]})

    def test_the_page_makes_no_requests_of_its_own(self):
        self.assertNotIn("fetch(", self.script)

    def test_clips_start_silent_and_have_a_poster(self):
        clips = re.findall(r"<video [^>]*>", self.html)
        self.assertEqual(len(clips), 3)
        for clip in clips:
            self.assertIn(" muted ", clip)
            self.assertIn(" playsinline ", clip)
            self.assertIn("poster=", clip)
            self.assertIn("aria-label=", clip)
            self.assertNotIn("autoplay", clip, "site.js decides, so reduced motion is respected")
        self.assertIn("prefers-reduced-motion: reduce", self.script)

    def test_the_workspaces_show_without_scripting(self):
        """site.js hides all but one. In the page itself nothing may be hidden."""
        for name in ("media", "sync", "studio", "export"):
            self.assertRegex(self.html, rf'<figure class="window" id="tour-{name}">')


class PageStyleTests(unittest.TestCase):
    """Layout faults that only show up in a browser, caught in the source."""

    @classmethod
    def setUpClass(cls):
        cls.css = (DOCS / "style.css").read_text(encoding="utf-8")

    def test_pictures_scale_instead_of_overflowing(self):
        for selector in (r"\.clip", r"\.window img", r"\.faces img"):
            rule = re.search(selector + r"\s*\{([^}]*)\}", self.css)
            self.assertIsNotNone(rule, selector)
            body = rule.group(1).replace(" ", "")
            self.assertIn("width:100%", body)
            self.assertIn("height:auto", body)

    def test_the_face_colour_is_the_same_in_every_theme(self):
        """Buttons take the face's yellow with dark text on both grounds."""
        outside = re.split(r"@media|:root\[data-theme", self.css)[0]
        self.assertIn("--face:", outside)
        self.assertEqual(self.css.count("--face:"), 1)

    def test_wide_content_scrolls_inside_its_own_box(self):
        for selector in (r"\.tablewrap\s*\{([^}]*)\}", r"pre\s*\{([^}]*)\}"):
            body = re.search(selector, self.css).group(1).replace(" ", "")
            self.assertIn("overflow-x:auto", body)


class PublishedMediaTests(unittest.TestCase):
    """The clips are allowed on purpose, and only just."""

    CLIPS = ("demo.mp4", "demo-relay.mp4", "demo-artwork.mp4")

    def test_the_clips_are_published_and_small(self):
        for name in self.CLIPS:
            clip = DOCS / name
            self.assertTrue(clip.is_file(), name)
            self.assertLess(clip.stat().st_size, 5 * 1024 * 1024, name)

    def test_the_clip_is_not_quietly_gitignored(self):
        """Present locally but ignored by git means a 404 on the live site.

        .gitignore excludes *.mp4 wholesale; the allowance for this one has to
        come after that rule, because git takes the last matching pattern.
        """
        import shutil
        import subprocess

        if not shutil.which("git") or not (ROOT / ".git").exists():
            self.skipTest("not a git checkout")
        for name in self.CLIPS:
            result = subprocess.run(["git", "check-ignore", "-q", f"docs/{name}"], cwd=ROOT, capture_output=True)
            self.assertEqual(result.returncode, 1, f"{name} is gitignored and will not deploy")

    def test_the_release_check_still_rejects_stray_media(self):
        """The exception must not have become a blanket permission."""
        import sys

        sys.path.insert(0, str(ROOT / "scripts"))
        import check_release

        self.assertEqual(check_release.PUBLISHED_MEDIA_DIR, "docs")
        self.assertNotIn(".wav", check_release.PUBLISHED_MEDIA_SUFFIXES)
        self.assertNotIn(".onnx", check_release.PUBLISHED_MEDIA_SUFFIXES)
        self.assertFalse(check_release.published_media(ROOT / "stray.mp4"))
        self.assertTrue(check_release.published_media(DOCS / "demo.mp4"))


if __name__ == "__main__":
    unittest.main()

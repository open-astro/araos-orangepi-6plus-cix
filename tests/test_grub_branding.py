"""Check the real GRUB settings without root: AraOS name, no background."""

from pathlib import Path
import subprocess
import unittest

REPO = Path(__file__).resolve().parents[1]


class GrubBrandingTests(unittest.TestCase):
    def test_grub_fragment_names_araos_without_background(self):
        setup = (REPO / "openastro/openastro-setup.sh").read_text()
        fragment = setup.split(
            "cat > /etc/default/grub.d/99-openastro-branding.cfg <<'EOF'\n"
        )[1].split("\nEOF")[0]
        result = subprocess.check_output(
            ["bash", "-eu", "-c", fragment
             + '\nprintf "%s|%s|%s\\n" "$GRUB_DISTRIBUTOR" "${GRUB_BACKGROUND+set}" "$GRUB_BACKGROUND"'],
            text=True,
        )
        # GRUB_BACKGROUND must be set but empty: set stops Debian's
        # 05_debian_theme from falling back to the base image's wallpaper.
        self.assertEqual(result.strip(), "AraOS|set|")

    def test_no_logo_artwork_shipped(self):
        self.assertFalse((REPO / "openastro/assets").exists())
        for p in ["openastro/openastro-setup.sh", "build/build-openastro-image.sh"]:
            self.assertNotIn("grub-background.png", (REPO / p).read_text().split("rm -rf /usr/share/images/openastro")[0])

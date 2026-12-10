"""Check that freshly rendered screenshots match the committed ones, allowing for rendering noise.

Usage: ``python scripts/screenshots/compare.py <committed_dir> <rendered_dir> <name.png>...``

Fonts and anti-aliasing differ a little between macOS versions, so an exact comparison would fail on changes nobody can
see. Both images are converted to sRGB (a screenshot taken on a Mac may carry the display's color profile), shrunk to a
quarter of their size (which averages away edge noise), and compared pixel by pixel; the check fails when more than
``MAX_CHANGED`` of the pixels differ by more than ``THRESHOLD`` in some channel. A changed label, bar, or control still
fails it.
"""

import io
import sys
from pathlib import Path

from PIL import Image, ImageChops, ImageCms

SCALE = 4
THRESHOLD = 48
# A one-character change in a label changes about 0.014% of the downscaled pixels.
MAX_CHANGED = 0.0001


def to_srgb(image: Image.Image) -> Image.Image:
    """``image`` as RGB pixels in sRGB; an image without a profile is taken to be sRGB already."""
    rgb = image.convert("RGB")
    profile = image.info.get("icc_profile")
    if not profile:
        return rgb
    return ImageCms.profileToProfile(rgb, ImageCms.ImageCmsProfile(io.BytesIO(profile)), ImageCms.createProfile("sRGB"))


def changed_fraction(committed: Image.Image, rendered: Image.Image) -> float:
    size = (committed.width // SCALE, committed.height // SCALE)
    a = to_srgb(committed).resize(size, Image.Resampling.BOX)
    b = to_srgb(rendered).resize(size, Image.Resampling.BOX)
    # Per pixel, the largest difference in any channel.
    difference = ImageChops.difference(a, b)
    channels = difference.split()
    largest = ImageChops.lighter(ImageChops.lighter(channels[0], channels[1]), channels[2])
    changed = sum(largest.point(lambda v: 255 if v > THRESHOLD else 0).histogram()[255:])
    return changed / (size[0] * size[1])


def main(committed_dir: Path, rendered_dir: Path, names: list[str]) -> int:
    stale = []
    for name in names:
        with Image.open(committed_dir / name) as committed, Image.open(rendered_dir / name) as rendered:
            if committed.size != rendered.size:
                print(f"{name}: size changed from {committed.size} to {rendered.size}")
                stale.append(name)
                continue
            fraction = changed_fraction(committed, rendered)
        verdict = "stale" if fraction > MAX_CHANGED else "ok"
        print(f"{name}: {fraction:.3%} of pixels changed (limit {MAX_CHANGED:.2%}): {verdict}")
        if fraction > MAX_CHANGED:
            stale.append(name)
    if stale:
        print(
            f"\nOut of date: {', '.join(stale)}. Run scripts/screenshots/fetch.sh to copy this run's renders into "
            "docs/, then commit them."
        )
        return 1
    return 0


if __name__ == "__main__":
    if len(sys.argv) < 4:
        sys.exit("usage: compare.py <committed_dir> <rendered_dir> <name.png>...")
    sys.exit(main(Path(sys.argv[1]), Path(sys.argv[2]), sys.argv[3:]))

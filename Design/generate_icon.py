"""Regenerate AppIcon PNGs from the editable vector source.

Development-only dependencies: pip install cairosvg pillow
The app itself has no Python or third-party dependency.
"""
from io import BytesIO
from pathlib import Path

import cairosvg
from PIL import Image

root = Path(__file__).resolve().parents[1]
output = root / "GlucoDiary/Assets.xcassets/AppIcon.appiconset"
output.mkdir(parents=True, exist_ok=True)
rendered = cairosvg.svg2png(url=str(root / "Design/AppIcon.svg"),
                          output_width=2048, output_height=2048)
master = Image.open(BytesIO(rendered)).convert("RGB")
for size in (40, 58, 60, 80, 87, 120, 180, 1024):
    master.resize((size, size), Image.Resampling.LANCZOS).save(
        output / f"AppIcon-{size}.png", optimize=True
    )
print("Generated eight opaque RGB icon sizes.")

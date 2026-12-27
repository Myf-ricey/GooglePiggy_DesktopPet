"""Pillow reference compositor. Takes packaged assets only. No shell or live HWND.
Local files are decoded lazily for reproducibility. Production should render
the high-resolution preview on a worker with bounded prefetch and repeat-frame
suppression. All returned images use straight RGBA.
"""

from __future__ import annotations

from functools import lru_cache
from math import ceil, cos, floor, radians, sin
from pathlib import Path

from pig_wardrobe import Camera, Outfit, Piece, Wardrobe, read
from PIL import Image, ImageDraw


def rgba(path):
    with Image.open(path) as im:
        return im.convert("RGBA")


def blit_piece(dst, image, piece, cam, factor):
    """Affine sampling in premultiplied space, clamped to the visible bounding box."""
    points = [cam.point(x, y) for x, y in piece.corners()]
    xs = [p[0] * factor for p in points]
    ys = [p[1] * factor for p in points]
    left, t = max(0, floor(min(xs)) - 1), max(0, floor(min(ys)) - 1)
    r, b = min(dst.width, ceil(max(xs)) + 1), min(dst.height, ceil(max(ys)) + 1)
    if r <= left or b <= t:
        return
    center = cam.point(piece.x, piece.y)
    x, y = center[0] * factor - left, center[1] * factor - t
    w, h = piece.width * cam.scale * factor, piece.height * cam.scale * factor
    # Pre-filter oversized originals before the inverse rotation.
    if image.width > 2 * w or image.height > 2 * h:
        image = image.resize((max(1, round(2 * w)), max(1, round(2 * h))), Image.Resampling.LANCZOS)
    sx = image.width / w * (-1 if piece.reflected else 1)
    sy = image.height / h
    c, s = cos(radians(piece.angle)), sin(radians(piece.angle))
    affine = (
        sx * c,
        sx * s,
        image.width / 2 - sx * (c * x + s * y),
        -sy * s,
        sy * c,
        image.height / 2 - sy * (-s * x + c * y),
    )
    tile = (
        image.convert("RGBa")
        .transform(
            (r - left, b - t), Image.Transform.AFFINE, affine, resample=Image.Resampling.BICUBIC
        )
        .convert("RGBA")
    )
    dst.alpha_composite(tile, (left, t))


class Renderer:
    def __init__(self, kit: Wardrobe):
        self.kit = kit
        self.directory = kit.resources / "wardrobe"
        self.preview = read(self.directory / "preview/frames.json")
        crops = read(self.directory / "flat-source-crops.json")
        flat = kit.assets / "source-rgba/animations/flat"
        previews = self.directory / "preview"

        # Caches are per preview window. Closing one draft cannot evict another.
        @lru_cache(maxsize=5)
        def flat_frame(index):
            return rgba(flat / f"{index:03}.png").crop(crops[index])

        @lru_cache(maxsize=6)
        def item(key):
            return rgba(kit.assets / kit.items[key]["png"])

        @lru_cache(maxsize=12)
        def preview(name):
            return rgba(previews / name)

        self._flat, self._item, self._webp = flat_frame, item, preview

    def close(self):
        self._flat.cache_clear()
        self._item.cache_clear()
        self._webp.cache_clear()

    def layer(self, frame):
        if frame in self.preview:
            name, x, y, w, h = self.preview[frame]
            im = self._webp(name)
        else:
            _, key, name = frame.split("/")
            index = int(Path(name).stem)
            left, t, r, b = self.kit.times[key].frames[index]["visible_bounds"]
            x, y, w, h = left, t, r - left, b - t
            im = self._flat(index if key == "flat" else 0)
        return im, Piece(frame, x + w / 2, y + h / 2, w, h, 0, False)

    def _draw(self, dst, frame, outfit, overlays, cam, factor, mirror=False, desktop=None):
        pieces = self.kit.pieces(frame, outfit)

        def draw(dst, im, p):
            if mirror:
                p = Piece(p.key, 820 - p.x, p.y, p.width, p.height, -p.angle, not p.reflected)
            blit_piece(dst, im, p, cam, factor)

        if "back" in pieces:
            p = pieces["back"]
            draw(dst, self._item(p.key), p)
        if desktop is None:
            body = Image.new("RGBA", dst.size)
            draw(body, *self.layer(frame))
        else:
            # The caller owns the frame cache. Never draw into a cached animation.
            body = desktop
        dst.alpha_composite(body)
        for slot in ("head", "face"):
            if slot in pieces:
                p = pieces[slot]
                draw(dst, self._item(p.key), p)
        spans = self.kit.foreground.get(frame)
        if spans and ("head" in pieces or "face" in pieces):
            mask = Image.new("L", dst.size, 0)
            brush = ImageDraw.Draw(mask)
            for x, y, length in spans:
                if mirror:
                    x = 820 - x - length
                a, b = cam.point(x, y)
                c, d = cam.point(x + length, y + 1)
                x0, y0, x1, y1 = (
                    round(a * factor),
                    round(b * factor),
                    round(c * factor),
                    round(d * factor),
                )
                if x0 < x1 and y0 < y1:
                    brush.rectangle((x0, y0, x1 - 1, y1 - 1), fill=255)
            front = Image.new("RGBA", dst.size)
            front.paste(body, (0, 0), mask)
            dst.alpha_composite(front)
        for layer in overlays:
            draw(dst, *self.layer(layer))

    def desktop(self, frame, image, outfit):
        """Mirror and add sleep/effect layers in WindowsPet.compose AFTER this function.
        For extremely large edited outfits, expand the window using kit.bounds
        and draw with an offset before clipping to the 640x640 view.
        """
        if image.size != (640, 640) or image.mode != "RGBA":
            raise ValueError("Expected full straight RGBA desktop frame")
        if not outfit.worn:
            return image.copy()
        dst = Image.new("RGBA", image.size)
        self._draw(dst, frame, outfit, (), Camera(1, 410, 570), 1, desktop=image)
        return dst

    def stage(self, outfit, key=None, ms=0, mirror=False, factor=2, cam=None):
        """Return the isolated 526x636 studio, without the editable overlay.
        Supplied background art has foot=422. For special oversize edits where
        cam.foot changes, regenerate the lighting as in WardrobeControls.swift.
        """
        if factor not in (2, 3):
            raise ValueError("Use a packaged studio density")
        cam = cam or self.kit.camera(outfit, key, mirror)
        frame, overlays = self.kit.sample(key, ms)
        dst = rgba(self.kit.assets / f"night/studio@{factor}x.png")
        self._draw(dst, frame, outfit, overlays, cam, factor, mirror)
        return dst


if __name__ == "__main__":
    import argparse

    parser = argparse.ArgumentParser(description="Render a private wardrobe preview.")
    here = Path(__file__).resolve().parent
    assets = here / "assets"
    if here.parts[-2:] == ("reference", "windows"):
        assets = here.parent.parent / "assets"
    parser.add_argument("--assets", type=Path, default=assets)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--action", default=None)
    parser.add_argument("--ms", type=int, default=0)
    parser.add_argument("--mirror", action="store_true")
    args = parser.parse_args()
    renderer = Renderer(Wardrobe(args.assets))
    try:
        sample = Outfit({"head": "berry-beret", "face": "brass-round", "back": "daisy-bunch"})
        renderer.stage(sample, args.action, args.ms, args.mirror).save(args.out)
    finally:
        renderer.close()

"""Sample stable collision hulls from existing Mac animation frames."""

import json
import math
from pathlib import Path

from PIL import Image


RESOURCES = Path(__file__).resolve().parents[1] / "assets/macos-resources"
POSES = {
    "upright": ("idle", 0),
    "crouched": ("left", 12),
    "flat": ("flat", 36),
    "lyingDown": ("sleep_entry", 112),
    "asleep": ("sleep_body", 0),
}


def convex_hull(points):
    def half(points):
        result = []
        for x, y in points:
            while len(result) >= 2:
                ax, ay = result[-2]
                bx, by = result[-1]
                if (bx - ax) * (y - ay) > (by - ay) * (x - ax):
                    break
                result.pop()
            result.append((x, y))
        return result

    return half(points)[:-1] + half(reversed(points))[:-1]


def collision_shape(path):
    with Image.open(path) as image:
        alpha = image.getchannel("A")
        pixels = alpha.load()
        rows = []
        mass = first_x = first_y = second = 0.0
        for y in range(alpha.height):
            solid = []
            for x in range(alpha.width):
                a = pixels[x, y]
                if a >= 128:
                    solid.append(x)
                if a:
                    cx, cy = x + 0.5, y + 0.5
                    mass += a
                    first_x += a * cx
                    first_y += a * cy
                    second += a * (cx * cx + cy * cy)
            if solid:
                rows.extend([(solid[0], y), (solid[-1] + 1, y),
                             (solid[0], y + 1), (solid[-1] + 1, y + 1)])
    hull = convex_hull(sorted(set(rows)))
    samples = set()
    for degrees in range(0, 360, 15):
        dx, dy = math.cos(math.radians(degrees)), math.sin(math.radians(degrees))
        support = max(x * dx + y * dy for x, y in hull)
        samples.update((x, y) for x, y in hull if support - x * dx - y * dy < 1e-6)
    cx, cy = first_x / mass, first_y / mass
    return {
        "vertices": convex_hull(sorted(samples)),
        "center": [round(cx, 5), round(cy, 5)],
        "inertia": round(second / mass - cx * cx - cy * cy + 1 / 6, 5),
    }


if __name__ == "__main__":
    manifest = json.loads((RESOURCES / "animation-manifest.json").read_text())
    shapes = {}
    for pose, (animation, index) in POSES.items():
        resource = manifest["animations"][animation]["frames"][index]["file"]
        shapes[pose] = collision_shape(RESOURCES / resource)
    (RESOURCES / "physics-shapes.json").write_text(
        "{\n" + ",\n".join(f"  {json.dumps(key)}: {json.dumps(points)}" for key, points in shapes.items()) + "\n}\n"
    )

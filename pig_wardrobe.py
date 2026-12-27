"""Portable wardrobe geometry, clip selection and C studio state. Top-left, y down.

Use existing animation_clock.Clip for the live Windows desktop. This small
timeline only samples the isolated dressing room and its independent overlays.
All item paths come from the packaged, trusted catalogue. Imported assets go
through a separate validation and storage layer.
"""

from __future__ import annotations

import json
from bisect import bisect_right
from dataclasses import dataclass, field
from itertools import accumulate
from math import cos, fmod, isfinite, radians, sin
from pathlib import Path

SLOTS = ("head", "face", "back")
BOXES = {"head": (88, 64), "face": (92, 50), "back": (102, 204)}
PREFERRED = (
    "idle",
    "carrot",
    "left",
    "jump",
    "flat",
    "question",
    "reading",
    "sleep_entry",
    "sleep_body",
    "sleep_tail",
    "snack",
    "edge_reveal",
)


def read(path):
    return json.loads(path.read_bytes())


def clean(value, lo, hi, default=0.0):
    return min(hi, max(lo, value)) if isfinite(value) else default


def normalize_angle(value):
    angle = fmod(value, 360)
    return angle - 360 if angle > 180 else (angle + 360 if angle < -180 else angle)


def snap_rotation(raw, previous=None, alt=False):
    """Return visible angle and hysteresis state. Reset state on pointer up."""
    target = round(raw / 90) * 90
    if not alt and abs(raw - target) <= (8.0 if target == previous else 5.0):
        return target, target
    return raw, None


@dataclass(frozen=True)
class Edit:
    x: float = 0.0
    y: float = 0.0
    scale: float = 1.0
    angle: float = 0.0

    def bounded(self):
        return Edit(
            clean(self.x, -100, 100),
            clean(self.y, -100, 100),
            clean(self.scale, 0.35, 2.2, 1),
            clean(self.angle, -180, 180),
        )


@dataclass(frozen=True)
class Piece:
    key: str
    x: float
    y: float
    width: float
    height: float
    angle: float
    reflected: bool

    def local_to_world(self, x, y):
        c, s = cos(radians(self.angle)), sin(radians(self.angle))
        if self.reflected:
            x = -x
        return self.x + c * x - s * y, self.y + s * x + c * y

    def world_to_local(self, x, y):
        c, s = cos(radians(self.angle)), sin(radians(self.angle))
        x, y = x - self.x, y - self.y
        return (-1 if self.reflected else 1) * (c * x + s * y), -s * x + c * y

    def corners(self, pad=0):
        x, y = self.width / 2 + pad, self.height / 2 + pad
        return [self.local_to_world(u, v) for u, v in ((-x, -y), (x, -y), (x, y), (-x, y))]

    def hit(self, x, y):
        x, y = self.world_to_local(x, y)
        w, h = self.width / 2 + 4, self.height / 2 + 4
        if x * x + (y + h + 16) ** 2 <= 64:
            return "rotate"
        if (abs(x) - w) ** 2 + (abs(y) - h) ** 2 <= 64:
            return "scale"
        return "move" if abs(x) <= w and abs(y) <= h else None


@dataclass(frozen=True)
class Camera:
    scale: float
    center: float
    foot: float

    def point(self, x, y):
        return self.center + self.scale * (x - 410), self.foot + self.scale * (y - 570)

    def inverse(self, x, y):
        return (x - self.center) / self.scale + 410, (y - self.foot) / self.scale + 570


@dataclass
class Outfit:
    worn: dict[str, str] = field(default_factory=dict)
    placement: dict[str, Edit] = field(default_factory=dict)

    def copy(self):
        return Outfit(self.worn.copy(), self.placement.copy())


class Timeline:
    def __init__(self, clip):
        self.frames = clip["frames"]
        self.ends = list(accumulate(f["duration_ms"] for f in self.frames))
        start = clip.get("loop_start", 0)
        self.intro = self.ends[start - 1] if start else 0

    def sample(self, ms):
        ms = max(0, ms)
        if ms >= self.ends[-1]:
            ms = self.intro + (ms - self.intro) % (self.ends[-1] - self.intro)
        return self.frames[bisect_right(self.ends, ms)]["file"]


class Wardrobe:
    def __init__(self, assets):
        self.assets = Path(assets)
        self.resources = self.assets / "macos-resources"
        rig = read(self.resources / "wardrobe/anchors.json")
        self.anchors, self.foreground = rig["frames"], rig["foreground"]
        self.items = {r["id"]: r for r in read(self.assets / "wardrobe-png/items.json")}
        manifest = read(self.resources / "animation-manifest.json")["animations"]
        self.times = {k: Timeline(v) for k, v in manifest.items()}
        self.actions = []
        for key in [*PREFERRED, *sorted(set(manifest) - set(PREFERRED) - {"sleep_z"})]:
            if key not in manifest:
                continue
            if key == "left":
                self.actions.extend([("left", False, "向左拱动"), ("left", True, "向右拱动")])
            else:
                title = {"sleep_entry": "入睡", "sleep_body": "睡觉"}.get(key, manifest[key]["label"])
                self.actions.append((key, False, title))

    def sample(self, key=None, ms=0):
        if key is None:
            key, ms = "idle", 0
        body = "sleep_body" if key == "sleep_tail" else key
        overlays = []
        if body == "sleep_body":
            overlays = [
                self.times["sleep_tail"].sample(ms if key == "sleep_tail" else 0),
                self.times["sleep_z"].sample(ms),
            ]
        return self.times[body].sample(ms), overlays

    def piece(self, frame, item_id, edit=Edit()):
        item = self.items[item_id]
        anchor = self.anchors[frame]
        i = 2 * SLOTS.index(item["slot"])
        k, angle, flip = anchor[6:]
        sign = -1 if flip else 1
        fit, edit = item["fit"], edit.bounded()
        x = (fit["x"] + edit.x) * k * sign
        y = (fit["y"] + edit.y) * k
        c, s = cos(radians(angle)), sin(radians(angle))
        w, h = item["size"]
        size = fit["width"] / w * k * edit.scale
        return Piece(
            item_id,
            anchor[i] + x * c - y * s,
            anchor[i + 1] + x * s + y * c,
            w * size,
            h * size,
            angle + sign * (fit["angle"] + edit.angle),
            bool(flip),
        )

    def pieces(self, frame, outfit):
        return {
            slot: self.piece(frame, key, outfit.placement.get(key, Edit()))
            for slot, key in outfit.worn.items()
            if key in self.items and self.items[key]["slot"] == slot
        }

    def bounds(self, outfit, clip=None, include_reflection=True):
        lo = top = float("inf")
        hi = bottom = float("-inf")
        if not outfit.worn:
            return None
        prefix = f"animations/{clip}/" if clip else ""
        for frame in self.anchors:
            if not frame.startswith(prefix):
                continue
            for piece in self.pieces(frame, outfit).values():
                for x, y in piece.corners():
                    lo, top, hi, bottom = min(lo, x), min(top, y), max(hi, x + 1), max(bottom, y + 1)
        if not isfinite(lo):
            return None
        if include_reflection:
            lo, hi = min(lo, 820 - hi), max(hi, 820 - lo)
        return lo - 4, top - 4, hi + 4, bottom + 4

    def camera(self, outfit, key=None, mirror=False):
        """Call once per action or outfit change. No per-frame zoom."""
        clip = "sleep_body" if key == "sleep_tail" else key or "idle"
        box = self.bounds(outfit, clip, False)
        left, t, r, b = 302, 377, 518, 593
        if box:
            x1, y1, x2, y2 = box
            if mirror:
                x1, x2 = 820 - x2, 820 - x1
            left, t, r, b = min(left, x1), min(t, y1), max(r, x2), max(b, y2)
        inset, low = (17, 90) if key is None else (13, 13)
        k = min(1.85, (526 - 2 * inset) / (r - left), (636 - inset - low) / (b - t))
        center = min(526 - inset - (r - 410) * k, max(inset - (left - 410) * k, 263))
        foot = min(636 - low - (b - 570) * k, max(422, inset + (570 - t) * k))
        return Camera(k, center, foot)


class Session:
    """Static editing and motion preview share a disposable draft."""

    def __init__(self, kit, saved):
        self.kit = kit
        self.draft = saved.copy()
        self.slot = next((k for k in SLOTS if k in saved.worn), "head")
        self.playing = None
        self.expanded = self.original = False

    @property
    def editable(self):
        return (
            self.playing is None
            and not self.original
            and self.expanded
            and self.slot in self.draft.worn
        )

    def select(self, item_id):
        if self.playing is not None:
            return False
        if item_id is None:
            self.draft.worn.pop(self.slot, None)
        else:
            self.slot = self.kit.items[item_id]["slot"]
            self.draft.worn[self.slot] = item_id
        self.original = False
        self.expanded = item_id is not None
        return True

    def play(self, action):
        if action is not None and action not in self.kit.actions:
            raise ValueError("Unknown action")
        self.playing, self.original = action, False

    def edit(self, edit):
        if not self.editable:
            return False
        self.draft.placement[self.draft.worn[self.slot]] = edit.bounded()
        return True

    def apply(self):
        if self.playing is not None or self.original:
            raise ValueError("Stop playback and exit comparison before saving")
        return self.draft.copy()

#!/usr/bin/env python3
"""Calibrate accessory anchors against the original Mac sprite frames."""
import argparse
import json
import math
from shutil import copyfile
from pathlib import Path

import cv2
import numpy as np
from PIL import Image, ImageSequence


CENTER = np.array([349.7, 467.3]), np.array([414.1, 485.4])
SNOUT = np.array([364.2, 515.7])
REST = np.array([[379.25, 442.38], [383.25, 495.03], [468.48, 476.96]])
REST_SCALE, REST_ANGLE = .9843, .74

# The baked sprite switches silhouette and handedness in these frames. The
# coarse key poses identify which ears to track during foreshortening and flips.
JUMP = [
    (0, 14, False, [(0, 0), (7, 0), (13, 25), (14, 38)]),
    (15, 30, False, [(15, 180), (19, 166), (25, 165), (30, 173)]),
    (31, 32, True, [(31, 186), (32, 183)]),
    (33, 45, False, [(33, 34), (35, 16), (40, 5), (45, 2)]),
    (46, 60, True, [(46, 4), (52, 0), (60, 6)]),
]
FLAT = [
    (0, 16, False, [(0, 0), (8, 0), (12, 14), (15, 24), (16, 39)]),
    (17, 72, True, [(17, 178), (23, 195), (34, 203), (49, 196), (72, 189)]),
    (73, 95, False, [(73, 61), (74, 36), (75, 19), (81, 7), (95, 0)]),
]
TRANSLATE_ONLY = {"reading", "question", "sleep_body", "snack"}


def rotate(angle, mirror=False):
    theta = math.radians(angle)
    c, s = math.cos(theta), math.sin(theta)
    direction = -1 if mirror else 1
    return np.array([[c * direction, -s], [s * direction, c]])


def heading(vector):
    return math.degrees(math.atan2(vector[1], vector[0]))


def wrapped(angle):
    return (angle + 180) % 360 - 180


def features(path):
    bounds = (240, 360, 541, 624)
    pixels = np.asarray(Image.open(path).convert("RGBA").crop(bounds), dtype=np.int16)
    r, g, b, a = pixels.transpose(2, 0, 1)
    snout = (a > 145) & (r >= 238) & (g >= 80) & (g <= 152) & (b > 95) & (b < 160) & (b >= g - 5)
    count, _, stats, centroids = cv2.connectedComponentsWithStats(snout.astype(np.uint8))
    largest = 1 + np.argmax(stats[1:, 4]) if count > 1 else 0
    nose = centroids[largest] + bounds[:2] if stats[largest, 4] > 260 and largest else None

    # Magenta ear marks are independent of the blinking/animated eyes and props.
    pink = (a > 115) & (r > 167) & (g < 175) & (r - g > 55) & (b - g > 20) & (b > 106)
    yy, xx = np.nonzero(pink)
    points = np.column_stack((xx + bounds[0], yy + bounds[1]))
    weight = np.sqrt((b[pink] - g[pink] - 14).clip(1, 90)) * (a[pink] / 255)
    return nose, points, weight


def nearest_ear(points, weights, expected, radius):
    distance = np.linalg.norm(points - expected, axis=1)
    close = distance < radius
    if close.sum() < 20:
        return None
    cloud = points[close]
    weight = weights[close] * np.exp(-.5 * (distance[close] / (radius * .69)) ** 2)
    return np.average(cloud, axis=0, weights=weight)


def track_pose(path, angle, reflected, use_nose, stable):
    nose, points, weights = features(path)
    matrix = rotate(angle, reflected)
    guessed = [nose + matrix @ (point - SNOUT) for point in CENTER] if use_nose and nose is not None else CENTER
    ears = [nearest_ear(points, weights, expected, radius) for expected, radius in zip(guessed, [29, 32])]
    if all(ear is not None for ear in ears):
        first, second = ears
        original = CENTER[1] - CENTER[0]
        observed = second - first
        rotation = angle if stable else angle + np.clip(wrapped(heading(observed) - heading(matrix @ original)), -21, 21)
        origin = .5 * (first + second)
    else:
        # A prop may cover an ear. Recover its position from the visible ear
        # and the keyed orientation, preserving the same rigid reference span.
        origin = None
        rotation = angle
        for position, detected, expected in zip(CENTER, ears, guessed):
            if detected is not None:
                origin = detected + matrix @ (.5 * (CENTER[0] + CENTER[1]) - position)
                break
        if origin is None:
            origin = np.mean(guessed, axis=0)
    return np.array([origin[0], origin[1], rotation])


def smooth(values, radius):
    if radius == 0:
        return values
    weights = np.array([1, 4, 6, 4, 1] if radius == 2 else [1, 2, 1])
    # Keep real pose cuts outside the filter. Each discrete pose section is
    # processed on its own, so a hat never slides through the pig on a flip.
    padded = np.pad(values, ((radius, radius), (0, 0)), mode="edge")
    return np.array([np.average(padded[i:i + len(weights)], weights=weights, axis=0) for i in range(len(values))])


def keyframed_anchors(root, name, records):
    if name in {"idle", "edge_reveal"}:
        # Both clips are affine squash/stretch of idle frame zero in their
        # original generators. Keep the accessories rigid and move their roots.
        reference = [334, 436, 486, 570]
        for record in records:
            x, y, _, base = record["visible_bounds"]
            positions = REST.copy()
            positions[:, 0] += x - reference[0]
            positions[:, 1] = base + (REST[:, 1] - reference[3]) * (base - y) / (reference[3] - reference[1])
            yield [*positions.ravel().round(3), REST_SCALE, REST_ANGLE, 0]
        return

    stable = name in TRANSLATE_ONLY or name.startswith("packing_")
    segments = JUMP if name == "jump" else FLAT if name == "flat" else [(0, len(records) - 1, False, [(0, 0)])]
    reference_origin = track_pose(root / "animations/idle/000.png", 0, False, False, True)[:2]
    for start, end, reflected, keys in segments:
        times, angles = zip(*keys)
        points = np.arange(start, end + 1)
        authored = np.interp(points, times, angles)
        poses = np.array([track_pose(root / records[index]["file"], angle, reflected, name in {"jump", "flat"}, stable)
                          for index, angle in zip(points, authored)])
        if name == "question":
            # The question mark changes independently above a fixed pig.
            poses[:, :2] = np.median(poses[:, :2], axis=0)
        if name in {"jump", "flat"}:
            # Retain the actual snout/ear motion through short source frames,
            # while smoothing single-pixel errors in the rotation measurement.
            poses[:, 2:] = smooth(poses[:, 2:], 1)
        else:
            poses = smooth(poses, 2)
        for x, y, angle in poses:
            matrix = rotate(angle, reflected)
            positions = (REST - reference_origin) @ matrix.T + [x, y]
            yield [*positions.ravel().round(3), REST_SCALE, round(wrapped(angle + REST_ANGLE), 3), int(reflected)]


def rod_mask(frame):
    pixels = np.asarray(Image.open(frame).convert("RGBA").crop((295, 290, 430, 520)), dtype=np.int16)
    r, g, b, a = pixels.transpose(2, 0, 1)
    original = (a > 85) & (r < 176) & (g < 155) & (b < 149)
    # The eyes are well below the overlapping portion of the rod.
    original[198:] = False
    spans = []
    for row, line in enumerate(original):
        changes = np.flatnonzero(np.diff(np.pad(line, (1, 1))))
        for start, end in zip(changes[::2], changes[1::2]):
            spans.append([int(start) + 295, row + 290, int(end - start)])
    return spans


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("resources", type=Path)
    parser.add_argument("--flat-gif", type=Path, help="Copy the original flat GIF and export its uncropped frame bounds.")
    args = parser.parse_args()
    root = args.resources
    manifest = json.loads((root / "animation-manifest.json").read_text())
    anchors, foreground = {}, {}
    for name, animation in manifest["animations"].items():
        if name in {"sleep_tail", "sleep_z"}:
            continue
        files = [frame["file"] for frame in animation["frames"]]
        values = keyframed_anchors(root, name, animation["frames"])
        for file, attachment in zip(files, values, strict=True):
            anchors[file] = attachment
            if name == "carrot":
                foreground[file] = rod_mask(root / file)
    (root / "wardrobe" / "anchors.json").write_text(
        json.dumps({"frames": anchors, "foreground": foreground}, separators=(",", ":")) + "\n"
    )
    print(f"{len(anchors)} attachment poses and {len(foreground)} working foreground masks")

    if args.flat_gif:
        with Image.open(args.flat_gif) as original:
            crops = [frame.convert("RGBA").getchannel("A").getbbox() for frame in ImageSequence.Iterator(original)]
        if len(crops) != len(manifest["animations"]["flat"]["frames"]) or not all(crops):
            raise ValueError("The flat GIF must match the runtime flat clip frame for frame")
        copyfile(args.flat_gif, root / "wardrobe" / "flat-source.gif")
        (root / "wardrobe" / "flat-source-crops.json").write_text(
            json.dumps(crops, separators=(",", ":")) + "\n"
        )


if __name__ == "__main__":
    main()

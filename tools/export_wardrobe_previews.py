#!/usr/bin/env python3
"""Build wardrobe artwork from the pre-normalization sources at original detail."""
import argparse
import hashlib
import json
from pathlib import Path

import cv2
import numpy as np
from PIL import Image, ImageSequence

from clean_celebration_edges import clean_celebration_edges
from export_macos_assets import import_asset_pipeline

def original_frames(path):
    with Image.open(path) as source:
        for frame in ImageSequence.Iterator(source):
            yield frame.convert("RGBA")


def covered_bounds(image):
    return image.getchannel("A").point(lambda a: 255 if a > 80 else 0).getbbox()


def fit(source, logical):
    left, top, right, bottom = covered_bounds(source)
    x, y, x2, y2 = logical
    sx, sy = (x2 - x) / (right - left), (y2 - y) / (bottom - top)
    return sx, sy, x - sx * left, y - sy * top


def match_frame(reference, image):
    # Use the desktop frame only to recover its placement. Rendering always uses
    # pixels from the original source art.
    bounds = covered_bounds(reference)
    return fit(image, bounds)


def nudge_landmarks(pipeline, originals, legacy, records, resource):
    # Reconstruct the approved push/return timing at source resolution. These
    # key poses are the clean push layers and the original left_fixed return.
    reference_frames, _ = pipeline.normalize_animation_frames("left", legacy)
    push_ids = (0, 1, 2, 3, 5)
    old_ids = (0, 1, 2, 3, 6)
    box = (305, 427, 520, 590)
    pixels_per_point = 2
    width, height = ((box[2] - box[0]) * pixels_per_point, (box[3] - box[1]) * pixels_per_point)
    grids = np.indices((height, width), dtype=np.float32)[::-1]

    def normalize(image, placement):
        sx, sy, x, y = placement
        return np.asarray(image.convert("RGBa").transform(
            (width, height), Image.Transform.AFFINE,
            (1 / (sx * pixels_per_point), 0, (box[0] - x) / sx,
             0, 1 / (sy * pixels_per_point), (box[1] - y) / sy),
            Image.Resampling.BICUBIC), dtype=np.float32) / 255

    push = []
    for index, old in zip(push_ids, old_ids):
        frame = originals[index]
        array = np.array(frame)
        rgb = array[:, :, :3].astype(float)
        skin = (rgb[:, :, 0] > 210) & (rgb[:, :, 1] > 195)
        pink = (rgb[:, :, 0] > 170) & ~skin
        dark = (rgb[:, :, 0] < 170) & (array[:, :, 3] > 0)
        tint = np.clip((rgb[:, :, 1] - 72) / 108, 0, 1)
        rgb[skin] = [254, 210, 180]
        rgb[pink] = np.stack([230 + 19 * tint, 78 + 86 * tint, 140 + 23 * tint], axis=2)[pink]
        rgb[dark] = [43, 43, 35]
        array[:, :, :3] = rgb
        frame = Image.fromarray(array)
        push.append(normalize(frame, match_frame(reference_frames[old], frame)))

    returned = [normalize(legacy[i], fit(legacy[i], covered_bounds(reference_frames[i]))) for i in range(8, 15)]
    poses = push + returned + [push[0]]
    spans = [3] * 4 + [8] + [3] * 6 + [9]
    timeline = []
    for first, second, count in zip(poses, poses[1:], spans):
        def gray(image):
            opaque = image[:, :, :3] + .25 * (1 - image[:, :, 3:])
            return cv2.cvtColor(np.uint8(opaque * 255), cv2.COLOR_RGB2GRAY)

        a, b = gray(first), gray(second)
        forward = cv2.calcOpticalFlowFarneback(a, b, None, .5, 4, 35, 5, 7, 1.5, 0)
        backward = cv2.calcOpticalFlowFarneback(b, a, None, .5, 4, 35, 5, 7, 1.5, 0)
        for step in range(count):
            t = step / count
            f = cv2.remap(first, grids[0] - forward[:, :, 0] * t, grids[1] - forward[:, :, 1] * t, cv2.INTER_LINEAR)
            g = cv2.remap(second, grids[0] - backward[:, :, 0] * (1 - t), grids[1] - backward[:, :, 1] * (1 - t), cv2.INTER_LINEAR)
            result = Image.fromarray(np.uint8(np.clip((1 - t) * f + t * g, 0, 1) * 255), "RGBa").convert("RGBA")
            timeline.append(result)
    for index, record in enumerate(records):
        source = timeline[min(len(timeline) - 1, round(index * len(timeline) / len(records)))]
        pixels = np.array(source)
        lower = pixels[(535 - box[1]) * pixels_per_point:]
        shadow = lower[:, :, 0] < 190
        lower[shadow] = 0
        source = Image.fromarray(pixels)
        with Image.open(resource / record["file"]) as reference:
            yield source, match_frame(reference, source)


def export(resources, project):
    pipeline = import_asset_pipeline()
    manifest = json.loads((resources / "animation-manifest.json").read_text())["animations"]
    raw = project / "assets/source-gifs"
    originals = project / "output"
    destination = resources / "wardrobe/preview"
    destination.mkdir(parents=True, exist_ok=True)
    index = {}
    stored = set()

    def write(record, image, placement):
        bounds = image.getchannel("A").getbbox() or (0, 0, 1, 1)
        sx, sy, x, y = placement
        cropped = image.crop(bounds)
        name = hashlib.sha256(str(cropped.size).encode() + cropped.tobytes()).hexdigest()[:24] + ".webp"
        if name not in stored:
            if not (destination / name).exists():
                cropped.save(destination / name, lossless=True, method=2)
            stored.add(name)
        target = (x + sx * bounds[0], y + sy * bounds[1], sx * cropped.width, sy * cropped.height)
        index[record["file"]] = [name, *[round(n, 4) for n in target]]

    def aligned_gif(key, path, indices=None, prepare=None):
        images = list(original_frames(path))
        frames = manifest[key]["frames"]
        selected = images if indices is None else [images[i] for i in indices]
        for image, record in zip(selected, frames, strict=True):
            if prepare is not None:
                image = prepare(image)
            with Image.open(resources / record["file"]) as reference:
                write(record, image, match_frame(reference, image))
        print(f"{key}: {len(frames)} frames from {path.name}", flush=True)

    def carrot(frame):
        return pipeline.keep_largest_alpha_component(pipeline.unify_carrot_pig_skin(pipeline.remove_light_background(frame)))

    aligned_gif("carrot", raw / "carrot.gif", prepare=carrot)
    aligned_gif("question", raw / "question.gif",
                prepare=lambda frame: pipeline.remove_dark_background(frame, preserve_detached_components=True))
    aligned_gif("jump", raw / "jump.gif", indices=pipeline.JUMP_KEEP_INDICES, prepare=clean_celebration_edges)

    nudge = list(original_frames(originals / "left-nudge-clean/left-nudge-full-alpha.png"))
    legacy = list(original_frames(raw / "left_fixed.gif"))
    frames = manifest["left"]["frames"]
    for record, (image, placement) in zip(frames, nudge_landmarks(pipeline, nudge, legacy, frames, resources), strict=True):
        write(record, image, placement)
    print(f"left: {len(frames)} frames reconstructed from the original full-alpha push and return GIF", flush=True)

    idle = manifest["idle"]["frames"][0]["visible_bounds"]
    reading = originals / "book-reading-layer-copy" / manifest["reading"]["source"]
    with Image.open(reading) as first:
        box = first.convert("RGBA").getbbox()
        scale = (idle[2] - idle[0]) / (box[2] - box[0])
        x = round((idle[0] + idle[2]) / 2 - (box[0] + box[2]) / 2 * scale)
        y = round(idle[3] - box[3] * scale)
        reading_placement = (round(first.width * scale) / first.width, round(first.height * scale) / first.height, x, y)

    def write_clip(key, images, placement):
        frames = manifest[key]["frames"]
        for record, image in zip(frames, images, strict=True):
            write(record, image, placement)
        print(f"{key}: {len(frames)} source frames", flush=True)

    write_clip("reading", original_frames(reading), reading_placement)
    for key in sorted(k for k in manifest if k.startswith("packing_")):
        gif = Path(manifest[key]["source"])
        alpha = originals / "context-packing-v4" / (gif.stem + "-full-alpha.png")
        write_clip(key, original_frames(alpha), reading_placement)

    sleep_entry = originals / "sleep-final/pig-sleep-entry.gif"
    with Image.open(sleep_entry) as first:
        box = first.convert("RGBA").getbbox()
        scale = (idle[2] - idle[0]) / (box[2] - box[0])
    leisure_placement = (scale, scale, idle[0] - box[0] * scale, idle[3] - box[3] * scale)
    write_clip("sleep_entry", original_frames(sleep_entry), leisure_placement)
    write_clip("snack", original_frames(originals / "snack-custom-carrot-v10/pig-secret-carrot.gif"), leisure_placement)

    layers = originals / "sleep-tail-v2/frames"
    rim = Image.open(layers / "tail-000.png").convert("RGBA")
    rim.paste((0, 0, 0, 0), (3, 3, 152, 147))

    def sleep_layer(prefix, count):
        for i in range(count):
            with Image.open(layers / f"{prefix}-{i:03d}.png") as source:
                image = source.convert("RGBA")
            if prefix == "body":
                image.alpha_composite(rim, (430, 105))
            elif prefix == "tail":
                layer = Image.new("RGBA", (620, 550))
                layer.alpha_composite(image, (430, 105))
                image = layer
            yield image

    for name, prefix in [("sleep_body", "body"), ("sleep_tail", "tail"), ("sleep_z", "z")]:
        write_clip(name, sleep_layer(prefix, len(manifest[name]["frames"])), leisure_placement)

    (destination / "frames.json").write_text(json.dumps(index, separators=(",", ":")) + "\n")
    print(f"{len(index)} source frames, {len(stored)} unique lossless images", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("resources", type=Path)
    parser.add_argument("--project", type=Path, required=True, help="Project directory with the original animation exports.")
    args = parser.parse_args()
    export(args.resources, args.project)

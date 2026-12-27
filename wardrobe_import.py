"""Validate one user selection for a Windows wardrobe importer. Pure input checks.

The adapter must render static SVG in an offline, script-free renderer and
check its decoded dimensions before persisting it. Built-ins need only Pillow.
Use a generated UUID as filename and store the library outside the app folder.
"""

from __future__ import annotations

import re
from io import BytesIO
from math import isfinite
from pathlib import Path
from xml.parsers import expat

from PIL import Image

TAGS = frozenset(
    (
        "svg g defs path rect circle ellipse line polyline polygon linearGradient "
        "radialGradient stop clipPath title desc"
    ).split()
)
ATTRS = frozenset(
    (
        "xmlns version id viewBox width height preserveAspectRatio x y x1 y1 x2 y2 "
        "cx cy r rx ry dx dy d points fill fill-opacity fill-rule stroke stroke-width "
        "stroke-opacity stroke-linecap stroke-linejoin stroke-miterlimit stroke-dasharray "
        "stroke-dashoffset opacity transform gradientTransform gradientUnits spreadMethod "
        "fx fy fr offset stop-color stop-opacity clip-path clip-rule clipPathUnits role "
        "aria-labelledby"
    ).split()
)
LIMITS = {".png": 5_000_000, ".svg": 1_000_000}


def _dimension(value):
    if value is None or value.endswith("%"):
        return None
    value = value.removesuffix("px")
    n = float(value)
    if not isfinite(n) or not 1 <= n <= 2048:
        raise ValueError("Invalid SVG dimensions")
    return n


def check_static_svg(data):
    data.decode("utf-8", errors="strict")
    parser = expat.ParserCreate("utf-8")
    count = depth = 0
    root = {}

    def reject(*args):
        raise ValueError("Only offline static SVG geometry is supported")

    def start(name, attrs):
        nonlocal count, depth
        count += 1
        depth += 1
        if name not in TAGS or count > 2400 or depth > 48:
            reject()
        if count == 1:
            if name != "svg":
                reject()
            root.update(attrs)
        for key, value in attrs.items():
            if key not in ATTRS:
                reject()
            if key == "xmlns":
                if value != "http://www.w3.org/2000/svg":
                    reject()
                continue
            lower = value.lower()
            if any(t in lower for t in ("javascript:", "data:", "var(", "://", "\\", "/*")):
                reject()
            if re.search(r"url\s*\(", lower) and not re.fullmatch(
                r"url\(#[a-zA-Z_][a-zA-Z0-9_.:-]*\)", value
            ):
                reject()

    def end(_):
        nonlocal depth
        depth -= 1

    parser.StartElementHandler, parser.EndElementHandler = start, end
    parser.StartDoctypeDeclHandler = parser.EntityDeclHandler = (
        parser.ProcessingInstructionHandler
    ) = reject
    parser.ExternalEntityRefHandler = reject
    parser.SetParamEntityParsing(expat.XML_PARAM_ENTITY_PARSING_NEVER)
    try:
        parser.Parse(data, True)
    except expat.ExpatError as exc:
        raise ValueError("Malformed SVG") from exc
    if not count or depth:
        reject()
    w, h = _dimension(root.get("width")), _dimension(root.get("height"))
    if "viewBox" in root:
        box = [float(s) for s in root["viewBox"].replace(",", " ").split()]
        if len(box) != 4 or not all(isfinite(v) for v in box) or min(box[2:]) <= 0:
            reject()
        if w is None and h is None:
            w, h = box[2:]
        elif h is None:
            h = w * box[3] / box[2]
        elif w is None:
            w = h * box[2] / box[3]
    if w is None or h is None or not (1 <= w <= 2048 and 1 <= h <= 2048):
        raise ValueError("Expected SVG width/height or viewBox within the size limit")
    return w, h


def read_input(path):
    path = Path(path)
    ext = path.suffix.lower()
    if ext not in LIMITS or not path.is_file():
        raise ValueError("Select a single-frame PNG or static SVG file")
    limit = LIMITS[ext]
    with path.open("rb") as f:
        data = f.read(limit + 1)
    if not 0 < len(data) <= limit:
        raise ValueError("Empty or oversized asset")
    if ext == ".svg":
        size = check_static_svg(data)
    else:
        with Image.open(BytesIO(data), formats=["PNG"]) as image:
            if (
                image.format != "PNG"
                or image.n_frames != 1
                or not (min(image.size) >= 1 and max(image.size) <= 2048)
            ):
                raise ValueError("Only a single PNG frame up to 2048 pixels is allowed")
            size = image.size
            image.verify()
        with Image.open(BytesIO(data), formats=["PNG"]) as image:
            image.load()
    return data, ext, size, path.stem[:42]

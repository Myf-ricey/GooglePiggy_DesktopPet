"""Straight-alpha animation crops. Paint clothes first, then reflect and transform the entire actor."""
from __future__ import annotations

from collections import OrderedDict
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass
from functools import cached_property, lru_cache
from math import ceil, cos, floor, sin

from PIL import Image, ImageDraw

from pig_wardrobe import Camera
from wardrobe_render import blit_piece, rgba


@dataclass(frozen=True)
class Sprite:
    image: Image.Image
    x: int
    y: int

    @property
    def bounds(self):
        return self.x, self.y, self.x + self.image.width, self.y + self.image.height

    def flip(self):
        return Sprite(self.image.transpose(Image.Transpose.FLIP_LEFT_RIGHT),
                      820 - self.x - self.image.width, self.y)

    def over(self, overlays):
        layers = [self]
        for layer in overlays:
            rect = layer.getbbox()
            if rect:
                layers.append(Sprite(layer.crop(rect), *rect[:2]))
        if len(layers) == 1:
            return self
        l, t, r, b = union([item.bounds for item in layers])
        image = Image.new('RGBA', (r-l, b-t))
        for item in layers:
            image.alpha_composite(item.image, (item.x-l, item.y-t))
        return Sprite(image, l, t)


def union(rects):
    return (min(r[0] for r in rects), min(r[1] for r in rects),
            max(r[2] for r in rects), max(r[3] for r in rects))


class SpriteCache:
    def __init__(self, limit=128, budget=24*1024*1024):
        self.items = OrderedDict()
        self.limit = limit
        self.budget = budget
        self.used = 0

    def fetch(self, key, create):
        if key in self.items:
            self.items.move_to_end(key)
            return self.items[key][0]
        sprite = create()
        n = sprite.image.width * sprite.image.height * 4
        if n <= self.budget:
            while self.items and (self.used+n > self.budget or len(self.items) >= self.limit):
                self.used -= self.items.popitem(last=False)[1][1]
            self.items[key] = sprite, n
            self.used += n
        return sprite


class DesktopArt:
    def __init__(self, library=None):
        self.frames = SpriteCache()
        self.transformed = SpriteCache(limit=64, budget=16*1024*1024)
        self.library = library
        self.dressed = bool(library and library.saved.worn)
        self.worker = None
        self.pending = {}
        if self.dressed:
            kit = library.kit

            @lru_cache(maxsize=3)
            def source(key):
                return rgba(kit.assets / kit.items[key]['png'])

            @lru_cache(maxsize=12)
            def filtered(key, w, h):
                image = source(key)
                if image.width > w or image.height > h:
                    return image.resize((w, h), Image.Resampling.LANCZOS)
                return image

            self.filtered = filtered

    @cached_property
    def bounds(self):
        # Native windows use the exact transformed frame bounds. Calculate
        # the expensive all-clips envelope only for callers that request it.
        return self.library.kit.bounds(self.library.saved) if self.dressed else None

    def close(self):
        if self.worker:
            self.worker.shutdown(wait=False, cancel_futures=True)
            self.pending.clear()
            self.worker = None

    def prepare_next(self, clip, index, mirror):
        """Read ahead from immutable PNG files. The worker never touches Frames,
        the task observer, the UI cache, the clock or a window. Never wait on I/O.
        """
        if not self.dressed or clip.key in ('sleep_tail', 'sleep_z'):
            return
        if self.worker is None:
            self.worker = ThreadPoolExecutor(max_workers=1, thread_name_prefix='pet-outfit')
        def prepare(name):
            sprite = self.dress(rgba(clip.frames.root/name), name)
            return sprite.flip() if mirror else sprite
        wanted = []
        for _ in range(4):
            index = index+1 if index+1 < len(clip.frames) else clip.loop_start
            token = clip.key, index, mirror, False
            if token not in self.frames.items:
                wanted.append(token)
        for token in list(self.pending):
            if token not in wanted:
                self.pending.pop(token).cancel()
        for token in wanted:
            if token not in self.pending:
                name = clip.frames.specs[token[1]]['file']
                if name in self.library.kit.anchors:
                    self.pending[token] = self.worker.submit(prepare, name)

    def sprite(self, clips, key, index, mirror=False, child=False):
        token = key, index, mirror, child

        def create():
            future = self.pending.pop(token, None)
            if future:
                if future.done() and not future.cancelled() and not future.exception():
                    return future.result()
                future.cancel()
            clip = clips[key]
            spec = clip.frames.specs[index]
            body = clip.frames[index]
            frame = spec['file']
            if self.dressed and not child and frame in self.library.kit.anchors:
                result = self.dress(body, frame)
            else:
                box = body.getbbox() or (0, 0, 1, 1)
                result = Sprite(body.crop(box), *box[:2])
            return result.flip() if mirror else result
        return self.frames.fetch(token, create)

    def dress(self, body, frame):
        kit = self.library.kit
        pieces = kit.pieces(frame, self.library.saved)
        box = body.getbbox() or (0, 0, 1, 1)
        points = [xy for piece in pieces.values() for xy in piece.corners()]
        l = min(box[0], floor(min(x for x, y in points))-2)
        t = min(box[1], floor(min(y for x, y in points))-2)
        r = max(box[2], ceil(max(x for x, y in points))+2)
        b = max(box[3], ceil(max(y for x, y in points))+2)
        dest = Image.new('RGBA', (r-l, b-t))
        camera = Camera(1, 410-l, 570-t)

        def accessory(slot):
            p = pieces.get(slot)
            if p:
                image = self.filtered(p.key, max(1, round(2*p.width)), max(1, round(2*p.height)))
                blit_piece(dest, image, p, camera, 1)

        accessory('back')
        dest.alpha_composite(body.crop(box), (box[0]-l, box[1]-t))
        accessory('head')
        accessory('face')
        spans = kit.foreground.get(frame)
        if spans and ('head' in pieces or 'face' in pieces):
            mask = Image.new('L', dest.size)
            pen = ImageDraw.Draw(mask)
            for x, y, length in spans:
                pen.line((x-l, y-t, x-l+length-1, y-t), fill=255)
            front = Image.new('RGBA', dest.size)
            front.paste(body.crop((l, t, r, b)), (0, 0), mask)
            dest.alpha_composite(front)
        crop = dest.getbbox() or (0, 0, 1, 1)
        return Sprite(dest.crop(crop), l+crop[0], t+crop[1])

    def rendered(self, sprite, member, now, factor, cache_key=None):
        """Produce a sprite with physical-pixel offsets relative to the pivot."""
        if member:
            b = member.body
            pivot, angle = b.collider.shape.pivot, b.angle
            amount = member.compression(now)
        else:
            pivot, angle, amount = complex(410, 570), 0., 0.
        def draw():
            if angle == 0 and not amount:
                x, y = round((sprite.x-pivot.real)*factor), round((sprite.y-pivot.imag)*factor)
                w, h = (max(1, round(n*factor)) for n in sprite.image.size)
                image = sprite.image
                if (w, h) != image.size:
                    image = image.convert('RGBa').resize((w, h), Image.Resampling.BILINEAR).convert('RGBA')
                return Sprite(image, x, y)
            return deform(sprite, pivot, angle, factor, member, amount)
        if cache_key is None or amount:
            return draw()
        return self.transformed.fetch((cache_key, pivot, angle, factor), draw)


def affine_box(sprite, pivot, angle, factor, member, amount):
    """Rotate around COM, then squash along the world normal about the contact point.

    Factor includes display DPI. Sampling just the transformed crop avoids an
    intermediate 640-square rescale and preserves the original premultiplication.
    """
    c, s = cos(angle), sin(angle)
    xx, yy, xy, tx, ty = 1., 1., 0., 0., 0.
    if amount:
        hit = member.impact
        n = hit.normal.conjugate()
        stretch = 1 + .52*amount
        diff = 1 - amount - stretch
        xx, yy, xy = stretch+diff*n.real**2, stretch+diff*n.imag**2, diff*n.real*n.imag
        anchor = hit.arm.conjugate() / member.body.collider.scale
        tx = (1-xx)*anchor.real - xy*anchor.imag
        ty = (1-yy)*anchor.imag - xy*anchor.real
    a, b = (xx*c-xy*s)*factor, (xx*s+xy*c)*factor
    d, e = (xy*c-yy*s)*factor, (xy*s+yy*c)*factor
    qx, qy = sprite.x-pivot.real, sprite.y-pivot.imag
    ox, oy = a*qx+b*qy+tx*factor, d*qx+e*qy+ty*factor
    w, h = sprite.image.size
    xs = [ox, ox+a*w, ox+b*h, ox+a*w+b*h]
    ys = [oy, oy+d*w, oy+e*h, oy+d*w+e*h]
    l, t = floor(min(xs))-1, floor(min(ys))-1
    size = ceil(max(xs))+1-l, ceil(max(ys))+1-t
    return (a, b, d, e, ox-l, oy-t), (l, t), size


def deform(sprite, pivot, angle, factor, member, amount):
    (a, b, d, e, ox, oy), (l, t), size = affine_box(sprite, pivot, angle, factor, member, amount)
    det = a*e-b*d
    inverse = (e/det, -b/det, (b*oy-e*ox)/det,
               -d/det, a/det, (d*ox-a*oy)/det)
    warped = sprite.image.convert('RGBa').transform(
        size, Image.Transform.AFFINE, inverse, Image.Resampling.BILINEAR).convert('RGBA')
    return Sprite(warped, l, t)

"""CPU rasterizer for the new Windows layers. No Qt event loop or GUI windows.

The source crops remain straight RGBA. Convert once per crop to Win32's
premultiplied BGRA, then transform and composite entirely in that format.
"""
from __future__ import annotations

from collections import OrderedDict
from dataclasses import dataclass

from PySide6.QtCore import QRectF, Qt
from PySide6.QtGui import QImage, QPainter, QTransform

from desktop_art import affine_box
from pig_pet import premultiplied_bgra

FORMAT = QImage.Format.Format_ARGB32_Premultiplied


def native_image(image):
    # Reuse Windows' exact round-to-nearest routine. The copy owns its storage
    # after the temporary Python bytes have gone out of scope.
    pixels = premultiplied_bgra(image)
    return QImage(pixels, image.width, image.height, FORMAT).copy()


@dataclass(frozen=True)
class Tile:
    image: QImage
    x: int
    y: int

    @property
    def size(self):
        return self.image.width(), self.image.height()

    @property
    def bounds(self):
        return self.x, self.y, self.x+self.image.width(), self.y+self.image.height()

    def place(self, x, y):
        return Tile(self.image, self.x+x, self.y+y)

    @property
    def pixels(self):
        return bytes(self.image.constBits())


def blank(size):
    image = QImage(*size, FORMAT)
    image.fill(0)
    return image


def scaled_layer(layer, size):
    source = native_image(layer)
    if layer.size == size:
        return source
    if size[0] < source.width():
        return source.scaled(*size, Qt.AspectRatioMode.IgnoreAspectRatio,
                             Qt.TransformationMode.SmoothTransformation)
    image = blank(size)
    painter = QPainter(image)
    painter.setRenderHint(QPainter.RenderHint.SmoothPixmapTransform)
    painter.drawImage(QRectF(0, 0, *size), source)
    painter.end()
    return image


def combine(sprites, l, t, r, b):
    if len(sprites) == 1:
        return sprites[0]
    image = blank((r-l, b-t))
    painter = QPainter(image)
    for tile in sprites:
        painter.drawImage(tile.x-l, tile.y-t, tile.image)
    painter.end()
    return Tile(image, l, t)


class Rasterizer:
    """Retain only recent source crops. Do not cache arbitrary rotation angles."""
    def __init__(self):
        self.crops = OrderedDict()
        self.bytes = 0

    def prepared(self, sprite):
        key = id(sprite.image)
        if key in self.crops:
            self.crops.move_to_end(key)
            return self.crops[key][1]
        image = native_image(sprite.image)
        if image.sizeInBytes() <= 1024*1024:
            self.crops[key] = sprite.image, image
            self.bytes += image.sizeInBytes()
            while len(self.crops) > 32 or self.bytes > 8*1024*1024:
                self.bytes -= self.crops.popitem(last=False)[1][1].sizeInBytes()
        return image

    def render(self, sprite, member, now, factor, alpha=1.):
        if member:
            pivot, angle = member.body.collider.shape.pivot, member.body.angle
            amount = member.compression(now)
        else:
            pivot, angle, amount = complex(410, 570), 0., 0.
        src = self.prepared(sprite)
        if not angle and not amount:
            x = round((sprite.x-pivot.real)*factor)
            y = round((sprite.y-pivot.imag)*factor)
            if factor == 1. and alpha == 1.:
                return Tile(src, x, y)
            width, height = (max(1, round(n*factor)) for n in sprite.image.size)
            if factor < 1 and alpha == 1.:
                image = src.scaled(width, height, Qt.AspectRatioMode.IgnoreAspectRatio,
                                   Qt.TransformationMode.SmoothTransformation)
                return Tile(image, x, y)
            image = blank((width, height))
            p = QPainter(image)
            p.setRenderHint(QPainter.RenderHint.SmoothPixmapTransform)
            p.setOpacity(alpha)
            p.drawImage(QRectF(0, 0, width, height), src)
        else:
            matrix, (x, y), size = affine_box(sprite, pivot, angle, factor, member, amount)
            a, b, d, e, ox, oy = matrix
            image = blank(size)
            p = QPainter(image)
            p.setRenderHint(QPainter.RenderHint.SmoothPixmapTransform)
            p.setOpacity(alpha)
            p.setTransform(QTransform(a, d, b, e, ox, oy))
            p.drawImage(0, 0, src)
        p.end()
        return Tile(image, x, y)

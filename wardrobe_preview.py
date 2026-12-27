"""Night studio: clip-wide framing, per-frame attachments and reversible handle drags."""
from __future__ import annotations

from collections import OrderedDict
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass, replace
from math import atan2, cos, degrees, radians, sin
from pathlib import Path
import threading
import time

from PySide6.QtCore import QPointF, QRectF, Qt, QTimer, Signal
from PySide6.QtGui import (QColor, QImage, QLinearGradient, QPainter, QPainterPath,
                           QPen, QPolygonF, QRadialGradient, QRegion)
from PySide6.QtWidgets import QWidget

from pig_wardrobe import Edit, normalize_angle, read, snap_rotation

AA = QPainter.RenderHint.Antialiasing
SMOOTH = QPainter.RenderHint.SmoothPixmapTransform
NO_PEN = Qt.PenStyle.NoPen
NO_BRUSH = Qt.BrushStyle.NoBrush


def pen(color, width=1):
    result = QPen(QColor(color), width)
    result.setCapStyle(Qt.PenCapStyle.RoundCap)
    result.setJoinStyle(Qt.PenJoinStyle.RoundJoin)
    return result


def color(rgb, alpha):
    c = QColor(rgb)
    c.setAlphaF(alpha)
    return c


def studio_light(assets, foot, density):
    # Exact exported plate at its original baseline. For exceptional edits
    # redraw the gradients, moving only the light that follows the floor.
    if abs(foot-422) < .01:
        return QImage(str(assets / f'night/studio@{density}x.png'))
    # The 36 overlapping beams each use less than 1% opacity. Accumulating
    # them in 8-bit channels creates hard horizontal bands at large offsets.
    image = QImage(526*density, 636*density, QImage.Format.Format_RGBA64_Premultiplied)
    p = QPainter(image)
    p.scale(density, density)
    p.setRenderHint(AA)
    p.setPen(NO_PEN)
    wash = QLinearGradient(0, 0, 0, 636)
    wash.setColorAt(0, QColor('#161e32'))
    wash.setColorAt(1, QColor('#11131e'))
    p.fillRect(0, 0, 526, 636, wash)

    def spot(y, rx, ry, rgb, strength):
        p.save()
        p.translate(263, y)
        p.scale(rx, ry)
        gradient = QRadialGradient(0, 0, 1)
        for at, a in ((0, 1.), (.35, .64), (.72, .19), (1., 0.)):
            gradient.setColorAt(at, color(rgb, a*strength))
        p.fillRect(QRectF(-1, -1, 2, 2), gradient)
        p.restore()

    spot(foot*.58, 526*.83, 636*.62, '#455c86', .73)
    beam = QLinearGradient(0, 0, 0, foot+44)
    beam.setColorAt(0, color('#a4c9ff', .32/36))
    beam.setColorAt(1, color('#a4c9ff', 0))
    p.setBrush(beam)
    for i in range(36):
        width, spread = 526*(.08+i/35*.16), 526*(.22+i/35*.32)
        p.drawPolygon(QPolygonF([QPointF(263-width, 0), QPointF(263+width, 0),
                                 QPointF(263+spread, foot+44), QPointF(263-spread, foot+44)]))
    spot(-32, 526*.58, 188, '#9ec9ff', .57)
    spot(foot+6, 526*.63, 115, '#6486cc', .35)
    for i in range(3):
        radius = 202-19*i
        p.setBrush(color('#91b8f5', .03))
        p.setPen(QPen(color('#accdfd', .28 if i == 1 else .12), .8))
        p.drawEllipse(QPointF(263, foot+12), radius, radius*.208)
    spot(foot+4, 182, 43, '#98bffd', .30)
    spot(foot+5, 155, 25, '#151627', .85)
    spot(foot+6, 108, 11, '#070c18', .73)
    p.end()
    return image.convertToFormat(QImage.Format.Format_ARGB32_Premultiplied)


class PreviewFrames:
    """Window-local decoded LRU. One worker prefetches only a short time horizon."""
    MAX_IMAGES = 70
    MAX_BYTES = 34 * 1024 * 1024

    def __init__(self, kit):
        directory = kit.resources/'wardrobe'
        self.entries = {}
        index = read(directory/'preview/frames.json')
        crops = read(directory/'flat-source-crops.json')
        for key, timeline in kit.times.items():
            for i, spec in enumerate(timeline.frames):
                frame = spec['file']
                if frame in index:
                    name, *rect = index[frame]
                    self.entries[frame] = (directory/'preview'/name, None), rect
                else:
                    which = i if key == 'flat' else 0
                    path = kit.assets / 'source-rgba/animations/flat' / f'{which:03d}.png'
                    x, y, r, b = spec['visible_bounds']
                    self.entries[frame] = (path, tuple(crops[which])), (x, y, r-x, b-y)
        self.frames = OrderedDict()
        self.worker = ThreadPoolExecutor(max_workers=1, thread_name_prefix='studio-preview')
        self.pending = set()
        self.lock = threading.RLock()
        self.used = 0
        self.closed = False
        self.suspended = False

    def _image(self, key):
        with self.lock:
            if key in self.frames:
                self.frames.move_to_end(key)
                return self.frames[key]
        path, crop = key
        image = QImage(str(path))
        if image.isNull():
            # Pillow is also shipped for the desktop path. Support Qt deployments
            # without a WebP plugin without losing the original timing.
            from PIL import Image
            with Image.open(path) as source:
                body = source.convert('RGBA')
                image = QImage(body.tobytes(), *body.size, QImage.Format.Format_RGBA8888).copy()
        if crop:
            x, y, r, b = crop
            image = image.copy(x, y, r-x, b-y)
        image = image.convertToFormat(QImage.Format.Format_ARGB32_Premultiplied)
        size = image.sizeInBytes()
        with self.lock:
            if (not self.closed and not self.suspended and key not in self.frames
                    and size <= self.MAX_BYTES):
                # Evict first. A queued decode may finish after minimize.
                while len(self.frames) >= self.MAX_IMAGES or self.used + size > self.MAX_BYTES:
                    self.used -= self.frames.popitem(last=False)[1].sizeInBytes()
                self.frames[key] = image
                self.used += size
        return image

    def layer(self, frame):
        key, rect = self.entries[frame]
        return self._image(key), QRectF(*rect)

    def prefetch(self, names):
        def load(key):
            try:
                with self.lock:
                    if self.closed or self.suspended:
                        return
                self._image(key)
            finally:
                with self.lock:
                    self.pending.discard(key)
        with self.lock:
            for name in names:
                key, _ = self.entries[name]
                if self.closed or self.suspended or len(self.pending) >= 9:
                    break
                if key not in self.frames and key not in self.pending:
                    self.pending.add(key)
                    self.worker.submit(load, key)

    def suspend(self):
        with self.lock:
            self.suspended = True
            self.frames.clear()
            self.used = 0

    def resume(self):
        with self.lock:
            if not self.closed:
                self.suspended = False

    def close(self):
        with self.lock:
            self.closed = True
            self.suspend()
        self.worker.shutdown(wait=True, cancel_futures=True)
        self.pending.clear()


@dataclass
class Drag:
    handle: str
    start: complex
    piece: object
    edit: Edit
    anchor: tuple

    def result(self, point, snap=None, alt=False):
        piece = self.piece
        e = self.edit
        k, angle, flip = self.anchor[6:]
        sign = -1 if flip else 1
        if self.handle == 'move':
            delta = (point-self.start)*complex(cos(radians(angle)), -sin(radians(angle)))/k
            return replace(e, x=e.x+sign*delta.real, y=e.y+delta.imag).bounded(), None
        origin = complex(piece.x, piece.y)
        start, end = self.start-origin, point-origin
        if self.handle == 'scale':
            factor = (end*start.conjugate()).real / max(1, abs(start)**2)
            return replace(e, scale=e.scale*factor).bounded(), None
        if abs(end) <= 4:
            return None, snap
        delta = degrees(atan2(end.imag, end.real) - atan2(start.imag, start.real))
        visible, guide = snap_rotation(piece.angle + delta, snap, alt)
        return replace(e, angle=normalize_angle(e.angle + sign*(visible-piece.angle))).bounded(), guide


class Studio(QWidget):
    transformed = Signal(object)

    def __init__(self, parent, session):
        super().__init__(parent)
        self.setFixedSize(526, 636)
        self.setAccessibleName('静态试穿与动作预览')
        # Commit a typed placement before computing the drag's starting pose.
        self.setFocusPolicy(Qt.FocusPolicy.ClickFocus)
        self.setMouseTracking(True)
        self.session = session
        self.kit = session.kit
        self.frames = PreviewFrames(self.kit)
        self.images = OrderedDict()
        self.masks = {}
        self.drag = self.snapped = None
        self.frame = self.camera = self.plate_key = None
        self.clock = QTimer(self)
        self.clock.setTimerType(Qt.TimerType.PreciseTimer)
        self.clock.timeout.connect(self.tick)
        self.epoch = time.monotonic()
        self.fit()
        self.sample(0)

    def item_image(self, key):
        if key not in self.images:
            path = self.kit.assets / self.kit.items[key]['png']
            image = QImage(str(path))
            if image.isNull():
                raise ValueError('无法读取装扮图片')
            self.images[key] = image.convertToFormat(QImage.Format.Format_ARGB32_Premultiplied)
            while len(self.images) > 6:
                self.images.popitem(last=False)
        self.images.move_to_end(key)
        return self.images[key]

    def fit(self):
        action = self.session.playing or (None, False, '')
        self.camera = self.kit.camera(self.session.draft, *action[:2])
        self.update()

    def set_action(self, action):
        self.clock.stop()
        self.end_drag()
        self.session.play(action)
        self.fit()
        self.epoch = time.monotonic()
        self.sample(0)
        if action and self.isVisible():
            self.clock.start(16)

    def tick(self):
        self.sample((time.monotonic()-self.epoch)*1000)

    def sample(self, ms):
        key, mirror, _ = self.session.playing or (None, False, '')
        body, layers = self.kit.sample(key, ms)
        sample = body, mirror, tuple(layers)
        if sample == self.frame:
            return
        self.frame = sample
        if key:
            names = []
            for ahead in (22, 44, 70, 100, 140):
                future, extra = self.kit.sample(key, ms+ahead)
                names.extend((future, *extra))
            self.frames.prefetch(names)
        self.update()

    def hideEvent(self, event):
        self.end_drag()
        self.clock.stop()
        if not self.frames.closed:
            self.frames.suspend()
            self.images.clear()
            self.masks.clear()
            self.plate = self.plate_key = None
        super().hideEvent(event)

    def showEvent(self, event):
        self.frames.resume()
        if self.session.playing and not self.frames.closed:
            self.clock.start(16)
        super().showEvent(event)

    def dispose(self):
        self.clock.stop()
        self.frames.close()
        self.images.clear()
        self.masks.clear()
        self.plate = None
        self.plate_key = None

    def piece(self):
        if not self.session.editable:
            return None
        return self.kit.pieces(self.frame[0], self.session.draft).get(self.session.slot)

    def mousePressEvent(self, event):
        if event.button() != Qt.MouseButton.LeftButton:
            return
        item = self.piece()
        if item is None:
            return
        pt = self.camera.inverse(event.position().x(), event.position().y())
        handle = item.hit(*pt)
        if handle:
            self.drag = Drag(handle, complex(*pt), item,
                             self.session.draft.placement.get(item.key, Edit()), self.kit.anchors[self.frame[0]])
            self.snapped = None
            self.setCursor(Qt.CursorShape.ClosedHandCursor if handle == 'move' else Qt.CursorShape.CrossCursor)

    def mouseMoveEvent(self, event):
        pt = self.camera.inverse(event.position().x(), event.position().y())
        if self.drag and self.session.editable:
            value, self.snapped = self.drag.result(complex(*pt), self.snapped,
                                                   bool(event.modifiers() & Qt.KeyboardModifier.AltModifier))
            if value is not None:
                self.transformed.emit(value)
        else:
            piece = self.piece()
            handle = piece.hit(*pt) if piece else None
            self.setCursor(Qt.CursorShape.OpenHandCursor if handle == 'move' else
                           Qt.CursorShape.CrossCursor if handle else Qt.CursorShape.ArrowCursor)

    def end_drag(self):
        self.drag = self.snapped = None
        self.unsetCursor()
        self.update()

    def mouseReleaseEvent(self, event):
        if self.drag:
            self.mouseMoveEvent(event)
            self.end_drag()
            self.fit()

    def paintEvent(self, event):
        p = QPainter(self)
        try:
            self.paint(p)
        finally:
            p.end()

    def paint(self, p):
        p.setRenderHints(AA | SMOOTH)
        cam = self.camera
        plate_key = (round(cam.foot, 2), 3 if self.devicePixelRatioF() > 2 else 2)
        if plate_key != self.plate_key:
            self.plate = studio_light(self.kit.assets, *plate_key)
            self.plate_key = plate_key
        p.drawImage(QRectF(0, 0, 526, 636), self.plate)
        p.save()
        p.translate(cam.center, cam.foot)
        p.scale(cam.scale, cam.scale)
        p.translate(-410, -570)
        frame, mirror, overlays = self.frame
        if mirror:
            p.translate(820, 0)
            p.scale(-1, 1)
        pieces = {} if self.session.original else self.kit.pieces(frame, self.session.draft)

        def wear(slot):
            item = pieces.get(slot)
            if item:
                p.save()
                p.translate(item.x, item.y)
                p.rotate(item.angle)
                if item.reflected:
                    p.scale(-1, 1)
                p.drawImage(QRectF(-item.width/2, -item.height/2, item.width, item.height),
                            self.item_image(item.key))
                p.restore()

        wear('back')
        body, rect = self.frames.layer(frame)
        p.drawImage(rect, body)
        wear('head')
        wear('face')
        if frame in self.kit.foreground and ('face' in pieces or 'head' in pieces):
            if frame not in self.masks:
                region = QRegion()
                for x, y, length in self.kit.foreground[frame]:
                    region |= QRegion(x, y, length, 1)
                self.masks[frame] = region
            p.save()
            p.setClipRegion(self.masks[frame], Qt.ClipOperation.IntersectClip)
            p.drawImage(rect, body)
            p.restore()
        for layer in overlays:
            image, target = self.frames.layer(layer)
            p.drawImage(target, image)
        if self.session.editable and self.session.slot in pieces:
            self.draw_handles(p, pieces[self.session.slot])
        p.restore()
        if not self.session.playing:
            p.setPen(pen('#424757', .8))
            p.setBrush(QColor(25, 34, 53, 218))
            p.drawRoundedRect(QRectF(167, 548.5, 192, 61), 16, 16)

    def draw_handles(self, painter, item):
        p = painter
        p.save()
        p.translate(item.x, item.y)
        if self.snapped is not None:
            line = pen('#e0cb92', .65)
            line.setDashPattern([3, 4])
            p.setPen(line)
            p.drawLine(-230, 0, 230, 0) if self.snapped % 180 == 0 else p.drawLine(0, -190, 0, 190)
        p.rotate(item.angle)
        w, h = item.width/2+4, item.height/2+4
        white, blue = '#fffefb', '#273f61'
        p.setBrush(NO_BRUSH)
        for sx in (-1, 1):
            for sy in (-1, 1):
                bracket = QPainterPath(QPointF(sx*(w-6.8), sy*h))
                bracket.lineTo(sx*w, sy*h)
                bracket.lineTo(sx*w, sy*(h-6.8))
                for ink, stroke in ((blue, 2.4), (white, 1.15)):
                    p.setPen(pen(ink, stroke))
                    p.drawPath(bracket)
        for ink, stroke in ((blue, 2.2), (white, .85)):
            p.setPen(pen(ink, stroke))
            p.drawLine(QPointF(0, -h), QPointF(0, -h-16))
        p.translate(0, -h-16)
        p.setBrush(QColor(blue))
        p.setPen(pen(white, 1.1))
        p.drawEllipse(QPointF(), 5, 5)
        p.setPen(pen(white, .55))
        p.drawArc(QRectF(-2.3, -2.3, 4.6, 4.6), 55*16, 282*16)
        p.drawPolyline(QPolygonF([QPointF(1.2, -3), QPointF(1.8, -1.6), QPointF(.35, -1.3)]))
        p.restore()

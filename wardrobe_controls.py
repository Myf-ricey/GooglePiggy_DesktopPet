"""Keyboard-focusable Qt controls for the C wardrobe. All drawing units are logical pixels."""
from __future__ import annotations

import math
import unicodedata

from PySide6.QtCore import QPointF, QRectF, Qt, Signal
from PySide6.QtGui import QColor, QFont, QPainter, QPainterPath, QPolygonF
from PySide6.QtWidgets import QAbstractButton, QLineEdit, QScrollArea

from wardrobe_preview import AA, SMOOTH, NO_PEN, NO_BRUSH, pen

TEXT, MUTED, BLUE = '#f5f6fc', '#b1b5c4', '#9fc2ff'
CARD, ACTIVE, BG, RAIL = '#2c2f3b', '#303e56', '#20222b', '#161820'
CENTER = Qt.AlignmentFlag.AlignCenter
LEFT = Qt.AlignmentFlag.AlignLeft | Qt.AlignmentFlag.AlignVCenter
RIGHT = Qt.AlignmentFlag.AlignRight | Qt.AlignmentFlag.AlignVCenter


def box(p, rect, radius, fill=None, stroke=None, width=1):
    p.setBrush(QColor(fill) if fill else NO_BRUSH)
    p.setPen(pen(stroke, width) if stroke else NO_PEN)
    p.drawRoundedRect(QRectF(*rect), radius, radius)


def text(p, rect, label, size=13, ink=TEXT, align=LEFT, bold=True):
    font = QFont('Microsoft YaHei UI')
    font.setPixelSize(size)
    font.setWeight(QFont.Weight.DemiBold if bold else QFont.Weight.Normal)
    p.setFont(font)
    p.setPen(QColor(ink))
    line = p.fontMetrics().elidedText(label, Qt.TextElideMode.ElideRight, int(rect[2]))
    p.drawText(QRectF(*rect), align, line)


def icon(p, name, x, y, size, ink):
    """Small independent line icons. No platform symbol fonts required."""
    p.save()
    p.translate(x, y)
    p.scale(size/24, size/24)
    p.setBrush(NO_BRUSH)
    p.setPen(pen(ink, 1.65))

    def line(*coords):
        p.drawPolyline(QPolygonF([QPointF(*xy) for xy in coords]))

    if name == 'head':
        p.drawEllipse(QRectF(-11, 1, 22, 6.5))
        path = QPainterPath(QPointF(-7.7, 1.8))
        path.lineTo(-6.2, -4.5)
        path.quadTo(-5.7, -6.7, -3.3, -6.7)
        path.lineTo(3.3, -6.7)
        path.quadTo(5.7, -6.7, 6.2, -4.5)
        path.lineTo(7.7, 1.8)
        path.quadTo(0, 5, -7.7, 1.8)
        p.drawPath(path)
        p.drawArc(QRectF(-7, -4, 14, 5), 198*16, 144*16)
    elif name == 'face':
        p.drawEllipse(QPointF(-5.8, .5), 4.3, 4.3)
        p.drawEllipse(QPointF(5.8, .5), 4.3, 4.3)
        line((-1.5, .1), (0, -.4), (1.5, .1))
        line((-11.7, -.3), (-10, -.3))
        line((10, -.3), (11.7, -.3))
    elif name == 'back':
        p.drawRoundedRect(QRectF(-7.3, -9, 14.6, 20), 4.2, 4.2)
        p.drawArc(QRectF(-2.6, -11.5, 5.2, 5.5), 0, 180*16)
        p.drawRoundedRect(QRectF(-4.2, 1, 8.4, 6), 1.2, 1.2)
        line((-3.7, 3.2), (3.7, 3.2))
    elif name in ('eye', 'original'):
        path = QPainterPath(QPointF(-11, 0))
        path.cubicTo(-5, -9, 5, -9, 11, 0)
        path.cubicTo(5, 9, -5, 9, -11, 0)
        p.drawPath(path)
        p.setPen(pen(ink, 2.2))
        p.drawEllipse(QPointF(), 3.2, 3.2)
        if name == 'original':
            line((-9, -8.5), (9, 8.5))
    elif name in ('play', 'off'):
        p.drawEllipse(QPointF(), 9.7, 9.7)
        if name == 'play':
            p.setBrush(QColor(ink))
            p.setPen(NO_PEN)
            p.drawPolygon(QPolygonF([QPointF(-2.7, -4.6), QPointF(5, 0), QPointF(-2.7, 4.6)]))
        else:
            line((-4.5, 0), (4.5, 0))
    elif name == 'lock':
        p.drawRoundedRect(QRectF(-6.6, -1.5, 13.2, 11), 1.4, 1.4)
        p.drawArc(QRectF(-4.3, -10.2, 8.6, 8.6), 0, 180*16)
        line((-4.3, -6), (-4.3, -1.5))
        line((4.3, -6), (4.3, -1.5))
    elif name == 'reset':
        p.drawArc(QRectF(-8, -7, 16, 16), -188*16, 275*16)
        line((1, -11), (-3, -7), (1, -3))
    elif name == 'add':
        line((0, -8), (0, 8))
        line((-8, 0), (8, 0))
    elif name == 'down':
        line((-7, -3), (0, 4), (7, -3))
    elif name == 'next':
        line((-3, -7), (4, 0), (-3, 7))
    elif name == 'check':
        line((-6, 0), (-1, 6), (7, -6))
    p.restore()


class Button(QAbstractButton):
    def __init__(self, parent, name, rect, paint, callback):
        super().__init__(parent)
        self.setGeometry(*rect)
        self.setAccessibleName(name)
        self.setText(name)
        self.setCursor(Qt.CursorShape.PointingHandCursor)
        self.setFocusPolicy(Qt.FocusPolicy.StrongFocus)
        self.paint = paint
        self.clicked.connect(lambda checked=False: callback())

    def enterEvent(self, event):
        super().enterEvent(event)
        self.update()

    def leaveEvent(self, event):
        super().leaveEvent(event)
        self.update()

    def paintEvent(self, event):
        p = QPainter(self)
        try:
            p.setRenderHints(AA | SMOOTH)
            if not self.isEnabled():
                p.setOpacity(.48)
            self.paint(p, self)
            bounds = (1, 1, self.width()-2, self.height()-2)
            if self.isEnabled() and (self.isDown() or self.underMouse()):
                box(p, bounds, 10, QColor(255, 255, 255, 23 if self.isDown() else 11))
            if self.hasFocus() and getattr(self.window(), 'keyboard_focus', False):
                box(p, bounds, 10, None, BLUE, 1)
        finally:
            p.end()


class ValueField(QLineEdit):
    change = Signal(int)

    def __init__(self, parent, label, lo, hi, suffix):
        super().__init__(parent)
        self.lo, self.hi, self.suffix = lo, hi, suffix
        self.value = 0
        self.setAccessibleName(label)
        self.setAlignment(CENTER)
        self.setMaxLength(24)
        self.setStyleSheet('QLineEdit{background:#2c2f3b;border:1px solid #424653;border-radius:6px;'
                           'font:600 13px "Microsoft YaHei UI";color:#f5f6fc;padding:0px;}'
                           'QLineEdit:disabled{background:#262932;color:#858a99;}'
                           'QLineEdit:focus{border:1px solid #9fc2ff;selection-background-color:#3d5982;}')
        self.editingFinished.connect(self.commit)

    def reflect(self, value):
        self.value = round(value)
        self.setText(str(self.value)+self.suffix)

    def commit(self, delta=0):
        raw = unicodedata.normalize('NFKC', self.text()).replace('−', '-').strip()
        raw = raw.removesuffix('%').removesuffix('°').strip()
        try:
            n = round(float(raw))
        except (ValueError, OverflowError):
            n = self.value
        n = max(self.lo, min(self.hi, n+delta))
        old = self.value
        self.reflect(n)
        if old != n and self.isEnabled():
            self.change.emit(n)

    def keyPressEvent(self, event):
        if event.key() in (Qt.Key.Key_Up, Qt.Key.Key_Down):
            step = 10 if event.modifiers() & Qt.KeyboardModifier.ShiftModifier else 1
            self.commit(step if event.key() == Qt.Key.Key_Up else -step)
        elif event.key() == Qt.Key.Key_Escape:
            self.reflect(self.value)
            self.clearFocus()
        else:
            super().keyPressEvent(event)

    def focusInEvent(self, event):
        super().focusInEvent(event)
        self.selectAll()


class Shelf(QScrollArea):
    def __init__(self, parent):
        super().__init__(parent)
        self.setGeometry(552, 130, 422, 232)
        self.setFrameShape(self.Shape.NoFrame)
        self.setStyleSheet('QScrollArea, QWidget {background:transparent;border:none;}')
        self.setVerticalScrollBarPolicy(Qt.ScrollBarPolicy.ScrollBarAlwaysOff)
        self.setHorizontalScrollBarPolicy(Qt.ScrollBarPolicy.ScrollBarAlwaysOff)
        self.setFocusPolicy(Qt.FocusPolicy.NoFocus)
        self.verticalScrollBar().setSingleStep(60)

    def wheelEvent(self, event):
        dy = event.pixelDelta().y() or event.angleDelta().y() / 2
        bar = self.verticalScrollBar()
        bar.setValue(round(bar.value()-dy))
        event.accept()

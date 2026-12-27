"""The settings window owns only its versioned physics preferences."""
from dataclasses import replace

from PySide6.QtCore import QPoint, QPointF, QRectF, Qt, QTimer, Signal, QSignalBlocker
from PySide6.QtGui import QColor, QPainter, QPen, QPolygonF
from PySide6.QtWidgets import (QCheckBox, QFrame, QLabel, QLineEdit, QMessageBox,
                               QPushButton, QSlider, QToolButton, QWidget)

from pet_preferences import PhysicsSettings, SLIDERS, seconds


STYLE = """
QWidget { background-color:#1d2129; color:#e4e5eb; font: 13px "Microsoft YaHei UI"; }
QLabel { background:transparent; }
QCheckBox { spacing:7px; padding:0px; font-weight:600; }
QCheckBox::indicator { width:16px; height:16px; }
QPushButton, QToolButton { background:#30343e; border:1px solid transparent; border-radius:7px; padding:0px; }
QPushButton:hover, QToolButton:hover { background:#414656; }
QPushButton:pressed, QToolButton:pressed { background:#353e54; }
QLineEdit { background:#20242c; border:1px solid #353a47; border-radius:6px; padding:0px 6px; }
QPushButton:focus, QLineEdit:focus, QToolButton:focus { border:1px solid #9fc2ff; }
QWidget:disabled { color:#818797; }
QSlider { background:transparent; }
QSlider::groove:horizontal { height:5px; background:#353942; border-radius:2px; }
QSlider::sub-page:horizontal { background:#595f6b; border-radius:2px; }
QSlider::handle:horizontal { background:#e2e3e7; border:1px solid #e2e3e7;
                            width:17px; border-radius:8px; margin:-5px 0; }
QSlider::handle:horizontal:disabled { background:#545866; border-color:#545866; }
QSlider::handle:horizontal:focus { border-color:#9fc2ff; }
QToolTip { background:#313440; color:#ffffff; border:1px solid #4b5365; padding:8px; }
"""


class Slider(QSlider):
    """A click anywhere on the track selects that value, not one page."""
    def __init__(self, parent):
        super().__init__(Qt.Orientation.Horizontal, parent)
        self.accent = False
        self.setFocusPolicy(Qt.FocusPolicy.StrongFocus)
        self.setCursor(Qt.CursorShape.PointingHandCursor)

    def paintEvent(self, event):
        p = QPainter(self)
        p.setRenderHint(QPainter.RenderHint.Antialiasing)
        if not self.isEnabled():
            p.setOpacity(.46)
        fraction = (self.value()-self.minimum())/max(1, self.maximum()-self.minimum())
        w, h = (7, 7) if self.accent else (10, 8)
        x, y = w + (self.width()-2*w)*fraction, self.height()/2
        p.setPen(Qt.PenStyle.NoPen)
        p.setBrush(QColor('#43454f' if self.accent else '#353942'))
        track = 3 if self.accent else 6
        p.drawRoundedRect(QRectF(w, y-track/2, self.width()-2*w, track), track/2, track/2)
        if not self.accent:
            p.setBrush(QColor('#565b64'))
            p.drawRoundedRect(QRectF(w, y-track/2, x-w, track), track/2, track/2)
        p.setBrush(QColor('#a4c6ff' if self.accent else '#dedfe3'))
        if self.accent:
            p.setPen(QPen(QColor('#82abed'), 1.4))
        p.drawEllipse(QPointF(x, y), w-.4, h-.4)
        if self.hasFocus():
            p.setBrush(Qt.BrushStyle.NoBrush)
            p.setPen(QPen(QColor('#87adf1'), 1))
            p.drawEllipse(QPointF(x, y), w+1, h+1)
        p.end()

    def mousePressEvent(self, event):
        if event.button() == Qt.MouseButton.LeftButton:
            self.setSliderDown(True)
            self.setFocus()
            self._track(event)
        else:
            super().mousePressEvent(event)

    def _track(self, event):
        from PySide6.QtWidgets import QStyle
        w = 7 if self.accent else 10
        self.setValue(QStyle.sliderValueFromPosition(
            self.minimum(), self.maximum(), round(event.position().x()-w),
            max(1, self.width()-2*w), False))

    def mouseMoveEvent(self, event):
        if self.isSliderDown():
            self._track(event)

    def mouseReleaseEvent(self, event):
        if self.isSliderDown():
            self._track(event)
            self.setSliderDown(False)

    def wheelEvent(self, event):
        if self.hasFocus():
            super().wheelEvent(event)
        else:
            event.ignore()


class Check(QCheckBox):
    def hitButton(self, point):
        return self.rect().contains(point)

    def paintEvent(self, event):
        p = QPainter(self)
        p.setRenderHint(QPainter.RenderHint.Antialiasing)
        if not self.isEnabled():
            p.setOpacity(.43)
        y = self.height()/2
        p.setBrush(QColor('#424751' if self.isChecked() else '#31353f'))
        p.setPen(QPen(QColor('#9fc2ff' if self.hasFocus() else '#565e6c'), .8))
        p.drawRoundedRect(QRectF(.5, y-7.6, 15.2, 15.2), 4, 4)
        p.setPen(QPen(QColor('#e4e5eb'), 2.1, Qt.PenStyle.SolidLine,
                      Qt.PenCapStyle.RoundCap, Qt.PenJoinStyle.RoundJoin))
        if self.isChecked():
            p.drawPolyline(QPolygonF([QPointF(4, y), QPointF(7, y+3.4), QPointF(12.1, y-4.2)]))
        p.drawText(QRectF(22, 0, self.width()-22, self.height()),
                   Qt.AlignmentFlag.AlignVCenter | Qt.AlignmentFlag.AlignLeft, self.text())
        p.end()


class SecondsField(QLineEdit):
    committed = Signal(int)

    def __init__(self, parent, label):
        super().__init__(parent)
        self.value = 0
        self.setAccessibleName(label+'（秒）')
        self.setAlignment(Qt.AlignmentFlag.AlignRight | Qt.AlignmentFlag.AlignVCenter)
        self.setMaxLength(32)
        self.editingFinished.connect(self.commit)

    def reflect(self, value):
        self.value = value
        self.setText(str(value))

    def commit(self, delta=0):
        value = max(0, min(999, seconds(self.text(), self.value)+delta))
        previous = self.value
        self.reflect(value)
        if value != previous:
            self.committed.emit(value)

    def keyPressEvent(self, event):
        if event.key() in (Qt.Key.Key_Up, Qt.Key.Key_Down):
            self.commit(1 if event.key() == Qt.Key.Key_Up else -1)
        elif event.key() == Qt.Key.Key_Escape:
            self.reflect(self.value)
            self.clearFocus()
        else:
            super().keyPressEvent(event)


class PhysicsPanel(QWidget):
    def __init__(self, state, changed):
        super().__init__()
        self.state, self.changed = state, changed
        self.saved = self.cfg = PhysicsSettings.load(state)
        self.advanced = False
        self.setWindowTitle('物理属性')
        self.setWindowFlags((self.windowFlags() & ~Qt.WindowType.WindowMaximizeButtonHint)
                            | Qt.WindowType.WindowCloseButtonHint)
        self.setStyleSheet(STYLE)
        self.master = Check('开启物理属性', self)
        self.master.setGeometry(20, 13, 260, 28)
        self.master.setChecked(self.cfg.enabled)
        self.master.clicked.connect(lambda v: self.modify(enabled=v))
        self.flex = Check('碰撞柔度', self)
        self.flex.clicked.connect(lambda v: self.change_material('compliant', v))
        self.advanced_controls = []
        self.rows = {}
        self.debounce = QTimer(self)
        self.debounce.setSingleShot(True)
        self.debounce.timeout.connect(self.save)
        for i, (key, label, bound, unit) in enumerate(SLIDERS):
            y = (60, 92, 124, 158, 221, 253)[i]
            caption = self.flex if key == 'softness' else QLabel(label, self)
            caption.setGeometry(22, y-13, 114, 26)
            slider = Slider(self)
            slider.setGeometry(137, y-13, 184, 26)
            slider.setAccessibleName(label)
            slider.setRange(0, round(bound*unit))
            slider.valueChanged.connect(lambda n, k=key, u=unit: self.change_material(k, n/u))
            slider.sliderReleased.connect(self.save)
            output = QLabel(self)
            output.setGeometry(324, y-13, 101, 26)
            output.setAlignment(Qt.AlignmentFlag.AlignVCenter | Qt.AlignmentFlag.AlignRight)
            self.rows[key] = caption, slider, output, unit
            if i >= 4:
                self.advanced_controls.extend((caption, slider, output))
        self.disclose = QPushButton(self)
        self.disclose.setGeometry(20, 178, 114, 26)
        self.disclose.clicked.connect(self.toggle_advanced)
        self.help = QPushButton('?', self)
        self.help.setAccessibleName('查看物理参数说明')
        self.help.setStyleSheet('QPushButton{border-radius:12px;font-size:16px;font-weight:600}')
        self.help.setGeometry(404, 178, 24, 24)
        self.help.clicked.connect(self.show_help)
        rule = QFrame(self)
        rule.setStyleSheet('background:#363c48')
        rule.setGeometry(22, 282, 404, 1)
        self.auto = Check('停稳后自动翻正', self)
        self.auto.setGeometry(20, 289, 250, 28)
        self.auto.clicked.connect(lambda v: self.modify(auto_right=v))
        self.advanced_controls.extend((self.help, rule, self.auto))
        self.durations = {}
        for key, label, x in (('wait', '等待时间', 24), ('variation', '随机波动 ±', 226)):
            title = QLabel(label, self)
            title.setGeometry(x, 321, 78, 26)
            entry = SecondsField(self, label)
            entry.setGeometry(x+77, 321, 46, 26)
            entry.committed.connect(lambda v, k=key: self.modify(**{k:v}))
            unit = QLabel('秒', self)
            unit.setGeometry(x+146, 321, 22, 26)
            row = [entry, title, unit]
            for i, sign in enumerate((1, -1)):
                button = QToolButton(self)
                button.setGeometry(x+122, 321+13*i, 20, 13)
                button.setArrowType(Qt.ArrowType.UpArrow if i == 0 else Qt.ArrowType.DownArrow)
                # Finish the editor the user left before a different stepper
                # can save and reflect its value over the pending input.
                button.setFocusPolicy(Qt.FocusPolicy.ClickFocus)
                button.setAutoRepeat(True)
                button.setAccessibleName(label+('增加一秒' if sign==1 else '减少一秒'))
                button.clicked.connect(lambda checked=False, field=entry, d=sign: field.commit(d))
                row.append(button)
            self.durations[key] = row
            self.advanced_controls.extend(row)
        self.restore = QPushButton('恢复默认参数', self)
        self.restore.clicked.connect(self.reset)
        self.note = QLabel('PS：停稳后双击，让猪猪支棱起来～', self)
        self.note.setStyleSheet('color:#a4a9b5; font-size:11px')
        self._layout()
        self.reflect()

    def _layout(self):
        height = 438 if self.advanced else 278
        self.setFixedSize(448, height)
        self.disclose.setText('隐藏高级参数' if self.advanced else '显示高级参数')
        for widget in self.advanced_controls:
            widget.setVisible(self.advanced)
        self.restore.setGeometry(310, height-60, 120, 26)
        self.note.setGeometry(24, height-32, 390, 22)

    def toggle_advanced(self):
        self.advanced = not self.advanced
        self._layout()
        available = self.screen().availableGeometry()
        rect = self.frameGeometry()
        if rect.bottom() > available.bottom():
            self.move(self.x(), max(available.top(), available.bottom()-rect.height()+1))

    def show_help(self):
        if getattr(self, 'popover', None) and self.popover.isVisible():
            self.popover.close()
            return
        if getattr(self, 'popover', None):
            self.popover.deleteLater()
        label = QLabel(self, Qt.WindowType.Popup)
        label.setText('重力决定下落快慢，弹性决定回弹强弱。\n\n'
                      '碰撞摩擦越高，接触越抓地，更容易把旋转变成横移。\n\n'
                      '碰撞柔度越高，撞上时压得越深、手感越软糯。\n\n'
                      '滚动阻力让滚动更快停下，抓点阻尼减少拖住时的摇晃。\n\n'
                      '自动翻正等猪猪停稳后计时，实际等待为 0–999 秒。')
        label.setStyleSheet('background:#303442;color:#f2f4fb;padding:14px;border:1px solid #505972')
        label.setFixedWidth(326)
        label.setWordWrap(True)
        label.adjustSize()
        point = self.help.mapToGlobal(QPoint(30, -24))
        rect = self.screen().availableGeometry()
        if point.x()+326 > rect.right():
            point.setX(self.help.mapToGlobal(QPoint(-332, 0)).x())
        label.move(max(rect.left(), point.x()), max(rect.top(), min(point.y(), rect.bottom()-label.height())))
        label.show()
        self.popover = label

    def change_material(self, key, value):
        material = replace(self.cfg.material, **{key:value})
        if key == 'compliant':
            self.modify(material=material)
            return
        # A slider already displays the new position. Only refresh its output.
        self.cfg = replace(self.cfg, material=material)
        self._show_value(key, value)
        if not self.debounce.isActive():
            self.debounce.start(40)

    def _show_value(self, key, v):
        if key == 'gravity':
            text = f'{v:.0f} 点/秒²'
        elif key == 'softness':
            text = f'{v:.0%}'
        elif key == 'grip_damping':
            # Superscript markup keeps the same unit without triggering the
            # first-paint Windows font fallback search for U+207B.
            text = f'{v:.2f} 秒<sup>-1</sup>'
        else:
            text = f'{v:.2f}'
        self.rows[key][2].setText(text)

    def modify(self, **values):
        self.cfg = replace(self.cfg, **values)
        self.reflect()
        self.save()

    def reset(self):
        self.cfg = self.cfg.reset()
        self.reflect()
        self.save()

    def reflect(self):
        cfg = self.cfg
        self.master.setChecked(cfg.enabled)
        self.auto.setChecked(cfg.auto_right)
        self.auto.setEnabled(cfg.enabled)
        self.flex.setChecked(cfg.material.compliant)
        for key, (caption, slider, output, unit) in self.rows.items():
            v = getattr(cfg.material, key)
            with QSignalBlocker(slider):
                slider.setValue(round(v*unit))
            caption.setEnabled(cfg.enabled)
            slider.setEnabled(cfg.enabled and (key != 'softness' or cfg.material.compliant))
            output.setEnabled(slider.isEnabled())
            self._show_value(key, v)
        for k, row in self.durations.items():
            row[0].reflect(getattr(cfg, k))
            for widget in row:
                widget.setEnabled(cfg.enabled and cfg.auto_right)

    def save(self):
        self.debounce.stop()
        if self.cfg == self.saved:
            return
        try:
            self.cfg.save(self.state)
        except OSError as error:
            self.cfg = self.saved
            self.reflect()
            QMessageBox.warning(self, '物理属性', '未能保存设置，已保留上次的参数。\n'+str(error))
            return
        self.saved = self.cfg
        self.changed()

    def keyPressEvent(self, event):
        if event.key() == Qt.Key.Key_Escape:
            self.close()
        else:
            super().keyPressEvent(event)

    def closeEvent(self, event):
        for row in self.durations.values():
            if row[0].hasFocus():
                row[0].commit()
        self.save()
        super().closeEvent(event)

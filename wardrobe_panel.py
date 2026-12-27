"""C / 夜幕. Imports enter the library immediately. Wear and placement stay in a draft."""
from __future__ import annotations

from dataclasses import replace
from pathlib import Path

from PySide6.QtCore import QEvent, QPoint, QPointF, QRectF, QSignalBlocker, Qt, QTimer
from PySide6.QtGui import QColor, QIcon, QImage, QKeySequence, QPainter, QPen
from PySide6.QtWidgets import (QApplication, QDialog, QFileDialog, QMenu, QMessageBox,
                               QPushButton, QScrollArea, QWidget)

from pet_preferences import Library
from physics_panel import Slider
from pig_wardrobe import Edit, Session, SLOTS
from wardrobe_controls import (ACTIVE, BG, BLUE, CARD, CENTER, LEFT, MUTED, RAIL, TEXT,
                               Button, Shelf, ValueField, box, icon, text)
from wardrobe_preview import AA, SMOOTH, Studio, pen


LABELS = {'head': '头部', 'face': '脸部', 'back': '背部'}
FIELDS = (('x', '水平', -100, 100, ''), ('y', '垂直', -100, 100, ''),
          ('scale', '大小', 35, 220, '%'), ('angle', '旋转', -180, 180, '°'))


def draw_image(p, source, bounds):
    x, y, w, h = bounds
    if source.isNull():
        return
    k = min(w/source.width(), h/source.height())
    sw, sh = source.width()*k, source.height()*k
    p.drawImage(QRectF(x+(w-sw)/2, y+(h-sh)/2, sw, sh), source)


class ImportPanel(QDialog):
    def __init__(self, owner):
        super().__init__(owner)
        self.owner = owner
        self.slot = owner.session.slot
        self.active = False
        self.setWindowTitle('导入装扮')
        self.setFixedSize(506, 315)
        self.setAcceptDrops(True)
        self.setWindowModality(Qt.WindowModality.WindowModal)
        self.zone = Button(self, '选择一个 PNG 或静态 SVG 文件', (24, 66, 458, 148),
                           self.draw_zone, self.pick)
        self.cancel = Button(self, '取消', (403, 274, 79, 25), self.draw_cancel, self.reject)

    def paintEvent(self, event):
        p = QPainter(self)
        p.fillRect(self.rect(), QColor('#1d2129'))
        text(p, (18, 24, 470, 30), '拖入文件以导入装扮', 15, TEXT, CENTER)
        text(p, (8, 226, 490, 18), '单帧 PNG ≤ 5 MB · 静态 SVG ≤ 1 MB · 长边 ≤ 2048',
             11, MUTED, CENTER)
        text(p, (8, 241, 490, 18), 'SVG 限路径和形状，无外链、脚本或样式表',
             11, MUTED, CENTER)
        p.end()

    def draw_zone(self, p, button):
        dash = pen(BLUE if self.active else '#44515d', 1)
        dash.setDashPattern([5, 5])
        p.setPen(dash)
        p.setBrush(QColor('#273449' if self.active else '#20252c'))
        p.drawRoundedRect(QRectF(1, 1, 456, 146), 12, 12)
        box(p, (204, 49, 50, 50), 25, '#30353e')
        icon(p, 'add', 229, 74, 24, TEXT)

    def draw_cancel(self, p, button):
        box(p, (0, 0, 79, 25), 6, '#30343d')
        text(p, (0, 0, 79, 25), '取消', 12, TEXT, CENTER)

    def pick(self):
        path, _ = QFileDialog.getOpenFileName(self, '选择装扮', '', '装扮图片 (*.png *.svg)')
        if path:
            self.take(path)

    def take(self, path):
        if self.owner.session.playing:
            return
        try:
            key = self.owner.library.import_file(Path(path), self.slot)
        except (OSError, ValueError, TypeError, SyntaxError, RuntimeError, OverflowError) as error:
            QMessageBox.warning(self, '无法导入装扮',
                                '请选择符合下方格式和尺寸要求的单张图片。\n'+str(error)[:240])
            return
        self.owner.select(key, reload=True)
        self.accept()

    def drop_path(self, event):
        urls = event.mimeData().urls()
        if (len(urls) == 1 and urls[0].isLocalFile() and not urls[0].host()
                and event.possibleActions() & Qt.DropAction.CopyAction
                and self.zone.geometry().contains(event.position().toPoint())):
            return urls[0].toLocalFile()
        return None

    def dragEnterEvent(self, event):
        # Accept a local file entering the window. Only the zone accepts a drop.
        urls = event.mimeData().urls()
        if (len(urls) == 1 and urls[0].isLocalFile() and not urls[0].host()
                and event.possibleActions() & Qt.DropAction.CopyAction):
            event.setDropAction(Qt.DropAction.CopyAction)
            event.accept()
        else:
            event.ignore()

    def dragMoveEvent(self, event):
        self.active = bool(self.drop_path(event))
        self.zone.update()
        if self.active:
            event.setDropAction(Qt.DropAction.CopyAction)
            event.accept()
        else:
            event.ignore()

    def dragLeaveEvent(self, event):
        self.active = False
        self.zone.update()

    def dropEvent(self, event):
        self.active = False
        self.zone.update()
        path = self.drop_path(event)
        if path:
            event.setDropAction(Qt.DropAction.CopyAction)
            event.accept()
            self.take(path)
        else:
            event.ignore()


class Content(QWidget):
    def __init__(self, owner):
        super().__init__()
        self.owner = owner
        self.setFixedSize(1000, 636)

    def paintEvent(self, event):
        p = QPainter(self)
        p.setRenderHint(AA)
        p.fillRect(self.rect(), QColor(BG))
        box(p, (552, 75, 422, 38), 11, RAIL)
        text(p, (552, 22, 254, 40), '换衣间', 21)
        p.setPen(pen('#42444e', .9))
        p.drawLine(552, 373, 974, 373)
        p.drawLine(552, 565, 974, 565)
        session = self.owner.session
        if not session.playing and session.expanded and self.owner.selected:
            for i, (_, label, _, _, _) in enumerate(FIELDS):
                text(p, (552, 425+33*i, 52, 26), label, 12, MUTED if session.editable else '#717786')
        else:
            if session.playing:
                title, detail, mark = '动作预览中', '退出预览后可以继续调整', 'lock'
            elif not self.owner.selected:
                title, detail, mark = LABELS[session.slot]+'未佩戴装扮', '选一件试穿', session.slot
            else:
                title, detail, mark = '已收起调整', '点按名称即可继续调整', session.slot
            icon(p, mark, 567, 459, 25, BLUE)
            text(p, (593, 436, 350, 22), title, 14)
            text(p, (593, 462, 350, 21), detail, 12, MUTED)
        p.end()


class WardrobePanel(QScrollArea):
    def __init__(self, assets, state, changed):
        super().__init__()
        self.changed = changed
        self.library = Library(assets, state)
        self.session = Session(self.library.kit, self.library.saved)
        self.keyboard_focus = False
        self.offsets = {}
        self.tiles = {}
        self.thumbnails = {}
        self.importer = None
        self.setWindowTitle('换衣间')
        self.setWindowFlags((self.windowFlags() & ~Qt.WindowType.WindowMaximizeButtonHint)
                            | Qt.WindowType.WindowCloseButtonHint)
        self.setFrameShape(self.Shape.NoFrame)
        self.setFocusPolicy(Qt.FocusPolicy.NoFocus)
        self.root = Content(self)
        self.setWidget(self.root)
        self.stage = Studio(self.root, self.session)
        self.stage.transformed.connect(self.edit)
        self.compare = Button(self.stage, '对比原样', (19, 18, 38, 34), self.draw_compare, self.toggle_compare)
        self.dock = {}
        self.tabs = {}
        for i, slot in enumerate(SLOTS):
            self.dock[slot] = Button(self.stage, LABELS[slot], (172+61*i, 553, 59, 52),
                lambda p, b, s=slot: self.draw_dock(p, b, s), lambda s=slot: self.category(s, True))
            self.tabs[slot] = Button(self.root, LABELS[slot], (555+139*i, 78, 138, 32),
                lambda p, b, s=slot: self.draw_tab(p, b, s), lambda s=slot: self.category(s))
        self.actions = Button(self.root, '动作', (866, 26, 108, 34), self.draw_action, self.show_actions)
        self.menu = QMenu(self)
        self.menu.setStyleSheet("""
          QMenu {background:#252936;color:#f5f6fc;border:1px solid #484d60;
                 padding:5px;font:13px 'Microsoft YaHei UI';}
          QMenu::item {padding:5px 32px 5px 25px;border-radius:5px;}
          QMenu::item:selected {background:#384a68;}
          QMenu::separator {height:1px;background:#464b5b;margin:4px 8px;}
        """)
        self.choices = {}
        self._add_action(self.menu, None, '返回静态试穿')
        self.menu.addSeparator()
        folder = None
        for action in self.library.kit.actions:
            if action[0].startswith('packing_') and not folder:
                folder = self.menu.addMenu('整理文件')
            self._add_action(folder or self.menu, action, action[2])
        self.shelf = Shelf(self.root)
        self.disclose = Button(self.root, '调整装扮', (552, 383, 274, 37), self.draw_disclose, self.toggle_expanded)
        self.reset = Button(self.root, '复位', (837, 386, 63, 30), self.draw_reset, lambda: self.edit(Edit()))
        self.remove = Button(self.root, '卸下', (909, 386, 65, 30), self.draw_remove, lambda: self.select(None))
        self.controls = {}
        for i, (field, label, lo, hi, suffix) in enumerate(FIELDS):
            slider = Slider(self.root)
            slider.accent = True
            slider.setGeometry(599, 426+33*i, 306, 26)
            slider.setRange(lo, hi)
            slider.setAccessibleName(label)
            slider.valueChanged.connect(lambda n, f=field: self.adjust(f, n))
            entry = ValueField(self.root, label, lo, hi, suffix)
            entry.setGeometry(916, 427+33*i, 58, 24)
            entry.change.connect(lambda n, f=field: self.adjust(f, n))
            self.controls[field] = slider, entry
        self.add = Button(self.root, '导入装扮', (552, 581, 115, 37), self.draw_add, self.show_import)
        self.cancel = Button(self.root, '取消', (775, 581, 101, 37), self.draw_cancel, self.discard)
        self.apply_button = Button(self.root, '应用', (876, 581, 98, 37), self.draw_apply, self.apply)
        self.load_tiles(True)
        self.reflect()
        self.fit_window()
        self._disposed = False

    def fit_window(self, screen=None):
        area = (screen or self.screen()).availableGeometry()
        w, h = min(1000, area.width()-20), min(636, area.height()-48)
        # On a smaller work area retain reachable controls and native text size.
        self.setFixedSize(w if h == 636 else min(area.width()-20, w+18),
                          h if w == 1000 else min(area.height()-48, h+18))

    def showEvent(self, event):
        super().showEvent(event)
        if not getattr(self, '_connected', False):
            self.windowHandle().screenChanged.connect(self.fit_window)
            self._connected = True

    @property
    def selected(self):
        return self.session.draft.worn.get(self.session.slot)

    def _add_action(self, menu, action, name):
        item = menu.addAction(name)
        item.setCheckable(True)
        item.triggered.connect(lambda checked=False, a=action: self.play(a))
        self.choices[action] = item

    def show_actions(self):
        for action, item in self.choices.items():
            item.setChecked(self.session.playing == action)
        self.menu.popup(self.actions.mapToGlobal(QPoint(0, 36)))

    def play(self, action):
        self.finish_input()
        self.stage.set_action(action)
        self.reflect()

    def finish_input(self):
        focused = QApplication.focusWidget()
        if isinstance(focused, ValueField):
            focused.clearFocus()
        self.stage.end_drag()

    def category(self, slot, worn=False):
        if self.session.playing:
            return
        self.finish_input()
        self.offsets[self.session.slot] = self.shelf.verticalScrollBar().value()
        self.session.slot = slot
        self.session.original = False
        self.session.expanded = bool(self.selected and (worn or self.session.expanded))
        self.load_tiles(worn)
        self.reflect()

    def thumbnail(self, key):
        if key not in self.thumbnails:
            im = self.stage.item_image(key)
            self.thumbnails[key] = im.scaled(166, 114, Qt.AspectRatioMode.KeepAspectRatio,
                                              Qt.TransformationMode.SmoothTransformation)
        return self.thumbnails[key]

    def load_tiles(self, scroll=False):
        slot = self.session.slot
        items = [i for i in self.library.kit.items.values() if i['slot'] == slot]
        content = QWidget()
        content.setFixedSize(422, max(232, (len(items)+1)//2*60-8))
        self.tiles.clear()
        for i, item in enumerate(items):
            key = item['id']
            btn = Button(content, item['name'], (i%2*215, i//2*60, 207, 52),
                         lambda p, b, k=key: self.draw_tile(p, b, k), lambda k=key: self.select(k))
            btn.setToolTip(item['name'])
            self.tiles[key] = btn
        self.shelf.setWidget(content)
        bar = self.shelf.verticalScrollBar()
        bar.setValue(self.offsets.get(slot, 0))
        if scroll and self.selected in self.tiles:
            self.shelf.ensureWidgetVisible(self.tiles[self.selected], 0, 0)

    def select(self, key, reload=False):
        if self.session.playing:
            return
        self.finish_input()
        if not self.session.select(key):
            return
        if reload:
            self.load_tiles(True)
        self.stage.fit()
        self.reflect()

    def toggle_compare(self):
        if not self.session.draft.worn:
            return
        self.finish_input()
        self.session.original = not self.session.original
        self.reflect()

    def toggle_expanded(self):
        if self.session.playing or not self.selected:
            return
        self.finish_input()
        self.session.expanded = not self.session.expanded
        self.reflect()

    def adjust(self, field, value):
        if not self.session.editable:
            return
        e = self.session.draft.placement.get(self.selected, Edit())
        self.edit(replace(e, **{field: value/100 if field == 'scale' else value}))

    def edit(self, value):
        if self.session.edit(value):
            if not self.stage.drag:
                self.stage.fit()
            self.reflect_values()
            self.stage.update()

    def reflect_values(self):
        placement = self.session.draft.placement.get(self.selected, Edit())
        for field, (slider, entry) in self.controls.items():
            value = getattr(placement, field) * (100 if field == 'scale' else 1)
            with QSignalBlocker(slider):
                slider.setValue(round(value))
            entry.reflect(value)

    def reflect(self):
        s = self.session
        static = s.playing is None
        adjust = bool(static and self.selected)
        edit = s.editable
        self.actions.setGeometry(866 if static else 788, 26, 108 if static else 186, 34)
        self.actions.setAccessibleName('动作' if static else '切换动作，当前'+s.playing[2])
        for slot in SLOTS:
            dock = self.dock[slot]
            worn = s.draft.worn.get(slot)
            name = self.library.kit.items[worn]['name'] if worn else '未佩戴'
            dock.setToolTip(LABELS[slot]+' · '+name)
            dock.setAccessibleName(dock.toolTip())
            dock.setVisible(static)
            dock.update()
            self.tabs[slot].setEnabled(static)
            self.tabs[slot].setAccessibleDescription('已选择' if slot == s.slot else '')
            self.tabs[slot].update()
        for key, tile in self.tiles.items():
            tile.setEnabled(static)
            tile.setAccessibleDescription('已穿戴' if key == self.selected else '')
            tile.update()
        if not edit:
            self.stage.end_drag()
        self.compare.setEnabled(bool(s.draft.worn))
        self.compare.setAccessibleName('结束对比' if s.original else '对比原样')
        self.add.setEnabled(static)
        self.apply_button.setEnabled(static and not s.original)
        self.remove.setVisible(adjust)
        self.remove.setEnabled(not s.original)
        self.disclose.setVisible(adjust)
        if adjust:
            self.disclose.setAccessibleName('调整'+self.library.kit.items[self.selected]['name'])
        self.reset.setVisible(adjust and s.expanded)
        self.reset.setEnabled(edit)
        self.cancel.setAccessibleName('取消' if static else '退出预览')
        for slider, entry in self.controls.values():
            for w in (slider, entry):
                w.setVisible(adjust and s.expanded)
                w.setEnabled(edit)
        self.reflect_values()
        for widget in (self.stage, self.actions, self.compare, self.disclose, self.cancel, self.root):
            widget.update()

    def show_import(self):
        if self.session.playing or self.importer:
            return
        self.finish_input()
        self.importer = ImportPanel(self)
        self.importer.finished.connect(self._import_finished)
        self.importer.open()

    def _import_finished(self, code):
        self.importer.deleteLater()
        self.importer = None

    def apply(self):
        if self.session.playing or self.session.original:
            return
        self.finish_input()
        try:
            self.library.apply(self.session.apply())
        except (OSError, ValueError) as error:
            QMessageBox.warning(self, '换衣间', '未能应用搭配，原设置已保留。\n'+str(error))
            return
        self.changed()
        self.close()

    def discard(self):
        if self.session.playing:
            self.play(None)
        else:
            self.close()

    def closeEvent(self, event):
        if not self._disposed:
            self.stage.dispose()
            self.thumbnails.clear()
            self._disposed = True
        super().closeEvent(event)

    def changeEvent(self, event):
        super().changeEvent(event)
        if event.type() == QEvent.Type.ActivationChange and not self.isActiveWindow() and hasattr(self, 'stage'):
            self.stage.end_drag()
        if event.type() == QEvent.Type.WindowStateChange and hasattr(self, 'stage'):
            if self.isMinimized():
                self.stage.clock.stop()
            elif self.session.playing:
                self.stage.tick()
                self.stage.clock.start(16)

    def focusNextPrevChild(self, forward):
        self.keyboard_focus = True
        return super().focusNextPrevChild(forward)

    def keyPressEvent(self, event):
        if event.key() == Qt.Key.Key_Escape:
            self.discard()
        elif event.matches(QKeySequence.StandardKey.Save):
            self.apply()
        else:
            super().keyPressEvent(event)

    def draw_compare(self, p, b):
        box(p, (1, 1, 36, 32), 11, '#445b7d' if self.session.original else '#39445a', '#505b72', .7)
        icon(p, 'original' if self.session.original else 'eye', 19, 17, 17, TEXT)

    def draw_dock(self, p, b, slot):
        if self.session.slot == slot:
            box(p, (2, 1, 56, 50), 12, '#39404f', '#9094a1', .8)
        key = self.session.draft.worn.get(slot)
        if key:
            draw_image(p, self.thumbnail(key), (7, 7, 46, 38))
        else:
            icon(p, slot, 30, 26, 19, '#adb2be' if slot == self.session.slot else '#696e7a')

    def draw_action(self, p, b):
        w = b.width()
        box(p, (1, 1, w-2, 32), 10, CARD, '#474b57', .7)
        icon(p, 'play', 23, 17, 18, BLUE)
        label = self.session.playing[2] if self.session.playing else '动作'
        text(p, (36, 0, w-61, 34), label, 13, TEXT, CENTER)
        icon(p, 'down', w-19, 17, 13, MUTED)

    def draw_tab(self, p, b, slot):
        active = self.session.slot == slot
        ink = BLUE if active else MUTED
        if active:
            box(p, (0, 0, 138, 32), 9, ACTIVE)
        icon(p, slot, 47, 16, 18, ink)
        text(p, (67, 0, 64, 32), LABELS[slot], 14, ink)

    def draw_tile(self, p, b, key):
        chosen = key == self.selected
        box(p, (1, 1, 205, 50), 10, ACTIVE if chosen else CARD, BLUE if chosen else None, 1.6)
        box(p, (6, 5, 61, 42), 6, QColor(255, 255, 255, 20))
        draw_image(p, self.thumbnail(key), (12, 8, 49, 36))
        text(p, (74, 0, 101 if chosen else 127, 52), self.library.kit.items[key]['name'],
             13, BLUE if chosen else TEXT)
        if chosen:
            box(p, (184.5, 18.5, 15, 15), 7.5, BLUE)
            icon(p, 'check', 192, 26, 13, '#243550')

    def draw_disclose(self, p, b):
        icon(p, 'down' if self.session.expanded else 'next', 7, 18, 13, MUTED)
        if self.selected:
            text(p, (22, 0, 246, 37), self.library.kit.items[self.selected]['name'], 16)

    def draw_reset(self, p, b):
        icon(p, 'reset', 14, 15, 13, MUTED)
        text(p, (27, 0, 36, 30), '复位', 12, MUTED)

    def draw_remove(self, p, b):
        box(p, (0, 0, 65, 30), 8, CARD)
        icon(p, 'off', 16, 15, 14, BLUE)
        text(p, (29, 0, 34, 30), '卸下', 12, BLUE)

    def draw_add(self, p, b):
        dash = pen('#7996c5', 1)
        dash.setDashPattern([3, 2])
        p.setPen(dash)
        p.setBrush(Qt.BrushStyle.NoBrush)
        p.drawRoundedRect(QRectF(1, 4, 29, 29), 9, 9)
        icon(p, 'add', 15.5, 18.5, 13, BLUE)
        text(p, (39, 0, 76, 37), '导入装扮', 13, BLUE)

    def draw_cancel(self, p, b):
        text(p, (0, 0, 101, 37), '退出预览' if self.session.playing else '取消', 13, MUTED, CENTER)

    def draw_apply(self, p, b):
        box(p, (0, 0, 98, 37), 11, BLUE)
        text(p, (0, 0, 98, 37), '应用', 14, '#142b4d', CENTER)

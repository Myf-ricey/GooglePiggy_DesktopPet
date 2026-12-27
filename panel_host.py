"""Launch one isolated settings UI per panel. Keep Qt out of the desktop animation process."""
from __future__ import annotations

import ctypes
import os
import subprocess
import sys
from ctypes import wintypes
from pathlib import Path

PANEL_SAVED = 0x8000 + 74
PANEL_READY = 0x8000 + 75
PANELS = ('physics', 'wardrobe')


def post(hwnd, message, w=0, l=0):
    send = ctypes.windll.user32.PostMessageW
    send.argtypes = (wintypes.HWND, wintypes.UINT, wintypes.WPARAM, wintypes.LPARAM)
    return send(hwnd, message, w, l)


def belongs(hwnd, pid):
    get = ctypes.windll.user32.GetWindowThreadProcessId
    get.argtypes = (wintypes.HWND, ctypes.POINTER(wintypes.DWORD))
    result = wintypes.DWORD()
    return bool(hwnd and get(hwnd, ctypes.byref(result)) and result.value == pid)


class Panels:
    def __init__(self):
        self.processes = {}
        self.handles = {}

    def show(self, kind, pet):
        process = self.processes.get(kind)
        if process and process.poll() is None:
            hwnd = self.handles.get(kind)
            if not hwnd:
                return  # Initializing. Do not launch a second instance.
            if belongs(hwnd, process.pid):
                user = ctypes.windll.user32
                user.ShowWindow(hwnd, 9)  # SW_RESTORE
                user.SetForegroundWindow(hwnd)
                return
            # A closed panel can finish shutting down after its HWND is gone.
        self.handles.pop(kind, None)
        env = dict(os.environ)
        env.pop('GOOGLEPIGGY_UPDATE_START', None)
        cmd = [sys.executable]
        if not getattr(sys, 'frozen', False):
            # Match multiprocessing's Windows venv launcher. Otherwise Popen
            # owns the redirector PID, not the process that owns the Qt HWND.
            base = getattr(sys, '_base_executable', None)
            if base and not os.path.samefile(base, sys.executable):
                cmd[0] = base
                env['__PYVENV_LAUNCHER__'] = sys.executable
            cmd.append(str(pet.app_dir / 'pig_pet.py'))
        cmd += ['--local-panel', kind, '--status-file', str(pet.status_path),
                '--pet-window', str(pet.hwnd), '--pet-process', str(os.getpid())]
        self.processes[kind] = subprocess.Popen(
            cmd, cwd=pet.app_dir, env=env, creationflags=subprocess.CREATE_NO_WINDOW)

    def receive(self, kind, hwnd):
        process = self.processes.get(kind)
        if process and process.poll() is None and belongs(hwnd, process.pid):
            self.handles[kind] = hwnd

    def close(self):
        for kind, process in self.processes.items():
            hwnd = self.handles.get(kind)
            if process.poll() is None and belongs(hwnd, process.pid):
                post(hwnd, 0x0010)  # WM_CLOSE. The child also watches its parent.


def run_panel(kind, state, assets, parent, pid):
    from PySide6.QtCore import QTimer, Qt
    from PySide6.QtGui import QIcon
    from PySide6.QtWidgets import QApplication, QMessageBox
    from physics_panel import PhysicsPanel
    from wardrobe_panel import WardrobePanel

    app = QApplication([sys.argv[0]])
    app.setApplicationName('猪猪桌宠')
    app.setWindowIcon(QIcon(str(Path(assets) / 'icons' / 'piggy-idle-v2.ico')))
    app.setStyle('Fusion')
    index = PANELS.index(kind)

    def changed():
        if belongs(parent, pid):
            post(parent, PANEL_SAVED, index, os.getpid())

    try:
        panel = (PhysicsPanel(state, changed) if kind == 'physics'
                 else WardrobePanel(assets, state, changed))
    except (OSError, TypeError, ValueError, KeyError) as err:
        QMessageBox.warning(None, '猪猪桌宠', '打开设置失败，原文件已保留。\n' + str(err))
        return
    if parent and not belongs(parent, pid):
        return
    panel.setAttribute(Qt.WidgetAttribute.WA_DeleteOnClose)
    # The pet is a topmost layered window. Only the active settings window
    # should stay above it. Drop that priority when switching applications.
    user = ctypes.windll.user32
    user.SetWindowPos.argtypes = (wintypes.HWND, wintypes.HWND, ctypes.c_int, ctypes.c_int,
                                  ctypes.c_int, ctypes.c_int, wintypes.UINT)
    panel_id = int(panel.winId())

    def follow_focus(state):
        if belongs(panel_id, os.getpid()):
            active = state == Qt.ApplicationState.ApplicationActive
            # HWND_TOPMOST / HWND_NOTOPMOST, without moving or taking focus.
            user.SetWindowPos(panel_id, -1 if active else -2, 0, 0, 0, 0, 0x0013)

    app.applicationStateChanged.connect(follow_focus)
    panel.show()
    panel.raise_()
    panel.activateWindow()
    follow_focus(app.applicationState())
    if parent:
        post(parent, PANEL_READY, index, panel_id)
        watcher = QTimer(app)
        watcher.timeout.connect(lambda: None if belongs(parent, pid) else app.quit())
        watcher.start(500)
    app.exec()

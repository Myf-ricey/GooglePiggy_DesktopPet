"""Win32 input routing and lifecycle for the independent physics windows."""
from __future__ import annotations

import ctypes
import os
import time
from ctypes import wintypes

import pig_pet as win
from desktop_art import DesktopArt
from panel_host import PANELS, PANEL_READY, PANEL_SAVED, Panels
from pet_motion import FamilyMotion, Screen
from pet_preferences import Library, PhysicsSettings


WM_NCHITTEST = 0x0084
WM_CANCELMODE = 0x001F
WM_CAPTURECHANGED = 0x0215
WM_KILLFOCUS = 0x0008
WM_DISPLAYCHANGE = 0x007E
WM_DPICHANGED = 0x02E0
WM_SETTINGCHANGE = 0x001A
WM_POWERBROADCAST = 0x0218
POINTERS = (win.WM_LBUTTONDOWN, win.WM_LBUTTONDBLCLK, win.WM_LBUTTONUP, win.WM_MOUSEMOVE)


def displays():
    monitors = win.enumerate_monitor_infos()

    def scale(frame):
        try:
            get_dpi = ctypes.windll.shcore.GetDpiForMonitor
            get_dpi.argtypes = (wintypes.HANDLE, ctypes.c_int,
                                ctypes.POINTER(ctypes.c_uint), ctypes.POINTER(ctypes.c_uint))
            monitor = win.user32.MonitorFromPoint(win.POINT(*frame[:2]), 2)
            x, y = ctypes.c_uint(), ctypes.c_uint()
            if not get_dpi(monitor, 0, ctypes.byref(x), ctypes.byref(y)) and x.value:
                return x.value / 96
        except (OSError, AttributeError):
            pass
        return 1.

    primary = scale((0, 0))
    return [Screen(m.frame, m.work, scale(m.frame), primary) for m in monitors]


def screen_xy(lparam):
    return ctypes.c_short(lparam & 65535).value, ctypes.c_short((lparam >> 16) & 65535).value


def cursor():
    pos = win.POINT()
    win.user32.GetCursorPos(ctypes.byref(pos))
    return pos.x, pos.y


def pointer_time():
    # Recover the age of a queued input message without mixing wall-clock and
    # uptime. Synchronous test messages may have no corresponding queue time.
    age = (win.kernel32.GetTickCount() - win.user32.GetMessageTime()) & 0xffffffff
    return time.monotonic() - (age / 1000 if age < 200 else 0)


class MotionWindows:
    motion = None
    scene_bounds = None
    pending_click = None
    _input_pixel = None
    _double_down = False
    _screen_dirty = False
    _closing = False

    def _start_features(self):
        self.panels = Panels()
        self.child_windows = {}
        self.child_drawn = {}
        self.child_opacity = {}
        self.is_preview = os.environ.get('GOOGLEPIGGY_ACCEPTANCE') == '1' and not self.observer.enabled
        self.demo_active = False
        self.art = DesktopArt()
        self.physics_settings = PhysicsSettings()
        self._reload_feature('physics')
        self._reload_feature('wardrobe')

    def _reload_feature(self, kind):
        state = self.status_path.parent
        try:
            if kind == 'wardrobe':
                library = Library(self.app_dir / 'assets', state) if (state/'wardrobe/library.json').is_file() else None
                if library:
                    # Keep the previous live scene on a failed disk read.
                    for key in library.saved.worn.values():
                        if not (library.kit.assets / library.kit.items[key]['png']).is_file():
                            raise ValueError('找不到装扮图片')
                art = DesktopArt(library)
                self.art.close()
                self.art = art
                self._raster = None
                self.scene_bounds = None
                return
            settings = PhysicsSettings.load(state)
        except (OSError, KeyError, ValueError, TypeError) as error:
            if self.hwnd:
                win.user32.MessageBoxW(self.hwnd, '设置读取失败，原有搭配和参数已保留。\n'+str(error), '猪猪桌宠', 0x30)
            return
        changed = self.physics_settings.enabled != settings.enabled
        self.physics_settings = settings
        if changed:
            self.pending_click = None
            self._cancel_all_grabs()
            self._close_children()
            self.motion = None
            self.scene_bounds = None
            if not settings.enabled and not self.art.dressed:
                self._raster = None
            if settings.enabled and self.edge_placement:
                self._begin_edge_reveal(True)
        elif self.motion:
            self.motion.configure(settings, time.monotonic())

    def _feature_message(self, message, wparam, lparam):
        if message not in (PANEL_READY, PANEL_SAVED) or not 0 <= wparam < len(PANELS):
            return False
        kind = PANELS[wparam]
        if message == PANEL_READY:
            self.panels.receive(kind, lparam)
        else:
            process = self.panels.processes.get(kind)
            if process and process.pid == lparam:
                self._reload_feature(kind)
                self._resolve_visual()
                self._advance_physics(time.monotonic())
                self._render_current()
                self._write_heartbeat(force=True)
        return True

    def _visible_children(self):
        children = self.store.children(self.store.selected, time.time())
        held = self.store.nodes.get(self.physics_grab_id)
        if held and held.parent == self.store.selected and held not in children[:3]:
            children = [c for c in children if c.id != held.id]
            children.insert(min(len(children), 2), held)
        return children

    def _screen_foot(self):
        rect = self._window_rect(self.hwnd)
        if not rect:
            return 410., 570.
        return tuple(rect[i] + self.pending_origin_delta[i] + round((a+self.canvas_offset[i])*self.scale)
                     for i, a in enumerate((410, 570)))

    def _advance_physics(self, now):
        if not self.physics_settings.enabled or self.edge_transition or self.edge_placement or not self.hwnd:
            return
        if self.motion is None:
            if not self.scaled_once:
                return  # First commit establishes the original Windows startup anchor.
            self.motion = FamilyMotion(self.app_dir/'assets/macos-resources/physics-shapes.json',
                                       self.physics_settings, displays(), self._screen_foot(),
                                       self.appearance.petScale, now)
            if self._menu_open:
                self.motion.set_menu_open(True, now)
        scene = self.motion
        if self._screen_dirty:
            scene.set_screens(displays(), now)
            self._screen_dirty = False
        scene.resize(self.appearance.petScale)
        key, index = self.position
        spec = self.animations[key].frames.specs[index]
        bounds = spec['visible_bounds']
        dialog = bool(self.permission_request or self.update_notice)
        scene.change_pose(key, bounds[3]-bounds[1], self._mirrored(key), dialog)
        scene.family([n.id for n in self._visible_children()])
        self._sync_child_windows()
        scene.advance(now, key, dialog=dialog, pending_click=self.pending_click is not None)
        if self.pending_click and now >= self.pending_click[0]:
            _, family, flat = self.pending_click
            self.pending_click = None
            if self.store.selected == family and not scene.grab and not scene.menu and not dialog:
                self._perform_single(flat)

    def _mirrored(self, key):
        return key == 'left' and ((self.dragging and not self.motion and self.drag_direction > 0)
                                  or getattr(self, 'preview_mirror', False) and self.transient_key == 'left')

    def _perform_single(self, can_flat):
        now = time.monotonic()
        if self.leisure.click(now):
            self._resolve_visual()
        elif can_flat and not self.store.work_tokens() and not self.permission_request:
            self.leisure.cancel()
            self._switch_visual('flat', once=True)

    def _start_grab(self, actor, hwnd, px, double):
        if not self.motion or self.motion.grab or self.mouse_down:
            return
        if actor:
            if self.permission_request or self.update_notice or actor not in self.store.nodes:
                return
            if self.store.nodes[actor].status == 'permission':
                self.focused_child = actor
                self._sync_family_permission()
                return
        over_body = not actor and self._body_hit(px)
        if not self.motion.begin(actor, px, pointer_time(), double, over_body):
            return
        self.pending_click = None
        self.physics_grab_id = actor or None
        self.mouse_down = not actor
        self.dragging = False
        self.drag_can_play_flat = not self.store.work_tokens() and not self.permission_request
        self._sync_selection_grab()
        win.user32.SetCapture(hwnd)

    def _move_grab(self, px, at):
        scene = self.motion
        if not scene or not scene.grab:
            return
        scene.move(px, at)
        if not scene.grab.actor and scene.grab.dragged and not self.dragging:
            self.dragging = True
            self.success_effect_started = None
            if self.leisure.phase == 'sleeping':
                self.leisure.reset(at)
            else:
                self.leisure.cancel()
            scene.main.body.wake()

    def _end_grab(self, px=None, cancel=False):
        scene = self.motion
        if not scene or not scene.grab:
            return
        at = pointer_time() if not cancel else time.monotonic()
        old_family = self.store.selected
        if not cancel:
            self._move_grab(px, at)  # The down/up-only short fling.
        grab = scene.finish(px, at, cancel)
        can_flat = self.drag_can_play_flat
        self.mouse_down = self.dragging = self.drag_can_play_flat = False
        self.physics_grab_id = None
        self._sync_selection_grab()
        # ReleaseCapture synchronously sends WM_CAPTURECHANGED. Clear ownership first.
        self._release_own_capture()
        if self._closing:
            return
        if not cancel:
            self._poll_bridge(force=True)
        if not cancel and not grab.dragged and old_family == self.store.selected:
            if not self.permission_request and not self.update_notice:
                if grab.double and grab.can_hop:
                    scene.members[grab.actor].hop(self.physics_settings)
                elif not grab.actor and not grab.double:
                    if grab.can_hop:
                        delay = win.user32.GetDoubleClickTime() / 1000
                        self.pending_click = (at+delay, old_family, can_flat)
                    else:
                        self._perform_single(can_flat)
        self._resolve_visual()
        scene.family([n.id for n in self._visible_children()])
        self._sync_child_windows()

    def _release_own_capture(self):
        get = win.user32.GetCapture
        get.restype = wintypes.HWND
        handle = get()
        if handle and (handle == self.hwnd or handle in self.child_windows):
            win.user32.ReleaseCapture()

    def _cancel_all_grabs(self):
        self.pending_click = None
        if self.motion and self.motion.grab:
            self._end_grab(cancel=True)
        if self.mouse_down:
            self._cancel_mouse_drag()
        self.physics_grab_id = None
        self.update_down = self.selector_down = self.permission_button_down = None
        self.permission_bubble_down = False
        self._cancel_selector_dismiss()
        self._sync_selection_grab()
        self._release_own_capture()

    def _sync_child_windows(self):
        members = self.motion.members if self.motion else {}
        for hwnd, actor in list(self.child_windows.items()):
            if actor not in members:
                win.user32.DestroyWindow(hwnd)
        current = set(self.child_windows.values())
        for actor in members:
            if not actor or actor in current:
                continue
            handle = win.user32.CreateWindowExW(
                win.WS_EX_LAYERED | win.WS_EX_TOPMOST | win.WS_EX_TOOLWINDOW | win.WS_EX_NOACTIVATE,
                win.CLASS_NAME, 'GooglePiggy · 小猪', win.WS_POPUP, 0, 0, 1, 1, None, None,
                win.kernel32.GetModuleHandleW(None), None)
            if handle:
                self.child_windows[handle] = actor

    def _close_children(self):
        for hwnd in list(self.child_windows):
            win.user32.DestroyWindow(hwnd)
        self.child_drawn.clear()
        self.child_opacity.clear()

    def _child_message(self, hwnd, message, wparam, lparam):
        actor = self.child_windows[hwnd]
        scene = self.motion
        held = self.physics_grab_id == actor
        if message == win.WM_DESTROY:
            if held:
                self._end_grab(cancel=True)
            self.child_windows.pop(hwnd, None)
            self.child_drawn.pop(hwnd, None)
            self.child_opacity.pop(hwnd, None)
            return 0
        if message in (WM_CANCELMODE, WM_CAPTURECHANGED, WM_KILLFOCUS):
            if held:
                self._end_grab(cancel=True)
            if message == WM_CANCELMODE:
                # DefWindowProc also cancels a popup owned by this child.
                return win.user32.DefWindowProcW(hwnd, message, wparam, lparam)
            return 0
        if not scene or actor not in scene.members:
            return win.user32.DefWindowProcW(hwnd, message, wparam, lparam)
        if message == WM_NCHITTEST:
            if held:
                return 1
            px = screen_xy(lparam)
            if (self.permission_request or self.update_notice or self.mouse_down or scene.grab
                    or self.child_opacity.get(hwnd, 1.) <= .1 or not scene.members[actor].contains(px)):
                return -1  # HTTRANSPARENT
            return 1
        if message in POINTERS:
            px = self._event_point(hwnd, lparam)
            if message in (win.WM_LBUTTONDOWN, win.WM_LBUTTONDBLCLK):
                self._start_grab(actor, hwnd, px, message == win.WM_LBUTTONDBLCLK)
            elif held and message == win.WM_LBUTTONUP:
                self._end_grab(px)
            elif held and message == win.WM_MOUSEMOVE and wparam & win.MK_LBUTTON:
                self._move_grab(px, pointer_time())
            return 0
        if message == win.WM_RBUTTONUP:
            self._show_menu(hwnd)
            return 0
        return win.user32.DefWindowProcW(hwnd, message, wparam, lparam)

    def _event_point(self, hwnd, lparam):
        rect = self._window_rect(hwnd)
        if not rect:
            return cursor()
        return tuple(a+b for a, b in zip(rect[:2], screen_xy(lparam)))

    def _physics_message(self, hwnd, message, wparam, lparam):
        if message in (WM_DISPLAYCHANGE, WM_DPICHANGED, WM_SETTINGCHANGE, WM_POWERBROADCAST):
            self._screen_dirty = True
            if self.motion:
                self.motion.reset_time(time.monotonic())
            if message == WM_POWERBROADCAST and wparam in (4, 7, 18):
                self._cancel_all_grabs()
        if not self.motion:
            return False
        if message in POINTERS:
            self._input_pixel = self._event_point(hwnd, lparam)
            self._double_down = message == win.WM_LBUTTONDBLCLK
            try:
                if message in (win.WM_LBUTTONDOWN, win.WM_LBUTTONDBLCLK):
                    self._handle_left_button_down()
                elif message == win.WM_LBUTTONUP:
                    self._handle_left_button_up()
                elif message == win.WM_MOUSEMOVE and wparam & win.MK_LBUTTON and self.mouse_down:
                    self._move_grab(self._input_pixel, pointer_time())
                elif message == win.WM_MOUSEMOVE and self.selector_right_gesture:
                    if self._selector_dismiss_hit(self._cursor_window_position()) != self.selector_right_down:
                        self._cancel_selector_dismiss()
            finally:
                self._input_pixel = None
                self._double_down = False
            return True
        return False

    def _feature_heartbeat(self, data):
        data['physics_enabled'] = self.physics_settings.enabled
        data['wardrobe'] = dict(self.art.library.saved.worn) if self.art.dressed else {}
        if os.environ.get('GOOGLEPIGGY_QA_WINDOW') != '1' or self.observer.enabled:
            return
        data['panel_handles'] = {k: int(v) for k, v in self.panels.handles.items()
                                 if self.panels.processes[k].poll() is None}
        data['physics_grab_id'] = self.physics_grab_id
        data['mouse_down'] = self.mouse_down
        data['dragging'] = self.dragging
        data['permission_page'] = self.permission_page
        data['permission_viewed'] = self.permission_request_id in self.permission_viewed
        data['click_waiting'] = self.pending_click is not None
        data['physics_steps'] = self.motion.step_count if self.motion else 0
        if self.hwnd:
            buttons = self.permission_buttons if self.permission_request else self.update_buttons
            data['buttons_screen'] = {name:self._screen_bounds_for_local(self._physical_bounds(box))
                                      for name, box in buttons.items()}
        data['physics_bodies'] = {}
        if self.motion:
            handles = {actor: int(hwnd) for hwnd, actor in self.child_windows.items()}
            for actor, member in self.motion.members.items():
                b = member.body
                data['physics_bodies'][actor] = {
                    'center': member.pixels, 'velocity': [b.velocity.real, b.velocity.imag],
                    'angle': b.angle, 'spin': b.spin, 'asleep': b.asleep, 'hop': bool(b.hop),
                    'scale': b.collider.scale, 'work': member.screen.work, 'dpi': member.screen.dpi,
                    'hwnd': handles.get(actor, self.hwnd), 'deadline': member.clock.deadline,
                    'compression': member.compression(time.monotonic())}

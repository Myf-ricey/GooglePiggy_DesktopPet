"""Cropped, DPI-aware layered-window path for a dressed or physical pet.

The normal undressed Windows path is unchanged. A scene submission keeps its
virtual 640-unit origin even when the actual bitmap extends outside that canvas.
"""
from __future__ import annotations

import ctypes
import time
from dataclasses import replace

from PIL import Image, ImageDraw

import pig_pet as win
from appearance import transforms
from desktop_art import Sprite, union


def _fit(transform, box, work, origin, dpi):
    left, top, right, bottom = [(v-origin[i % 2])/dpi for i, v in enumerate(work)]
    scale = min(transform.scale, max(.01, (right-left-10)/(box[2]-box[0])),
                max(.01, (bottom-top-10)/(box[3]-box[1])))
    if scale != transform.scale:
        # A 200% dialog can exceed the work area. Fit only the visible copy.
        delta = transform.scale - scale
        transform = replace(transform, scale=scale, dx=transform.dx+delta*(box[0]+box[2])*.5,
                            dy=transform.dy+delta*box[3])
    l, t, r, b = transform.rect(box)
    # Leave a small inset but prioritize the actual controls on very small screens.
    dx = max(left+4-l, min(0, right-4-r))
    dy = max(top+4-t, min(0, bottom-4-b))
    return replace(transform, dx=transform.dx+dx, dy=transform.dy+dy)


def _scaled(layer, size):
    return layer.convert('RGBa').resize(size, Image.Resampling.BILINEAR).convert('RGBA')


class SceneWindows:
    _last_scene = None
    _last_scene_key = None
    _raster = None

    def _rasterizer(self):
        if self._raster is None:
            from window_raster import Rasterizer
            self._raster = Rasterizer()
        return self._raster

    def _actor_overlays(self, key, now):
        if key == 'sleep_body':
            elapsed = now-self.leisure.tail_epoch if self.leisure.tail_epoch is not None else 2
            tail = self.animations['sleep_tail']
            z = self.animations['sleep_z']
            idx = tail.frame(elapsed, True) if elapsed < 1.44 else 0
            return [tail.frames[idx], z.frames[z.frame(now-self.leisure.sleep_epoch)]]
        if key == 'jump':
            effects = Image.new('RGBA', (640, 640))
            node = self.store.nodes.get(self.store.selected)
            self.success_effect_started = (self.celebration_started if self.celebration_family == self.store.selected
                else now-max(0, time.time()-node.completion) if node and node.completion else self.visual_epoch)
            self._composite_success_effects(effects)
            return [effects]
        return []

    def _draw_children(self, now):
        if not self.motion:
            return
        wall = time.time()
        for handle, actor in list(self.child_windows.items()):
            m = self.motion.members.get(actor)
            node = self.store.nodes.get(actor)
            if not m or not node:
                continue
            held = self.physics_grab_id == actor
            completion = None if held else node.completion
            position = self.clock.position(actor, now)
            if self.store.paused(node):
                key = 'idle'
            elif completion is not None:
                key = 'jump'
            elif actor in self.permission_actors or node.status in ('permission', 'error'):
                key = 'question'
            else:
                key = 'carrot'
            age = max(0, wall-(completion if completion is not None else node.changed))
            clip = self.animations[key]
            if position and key == position[0] and key not in ('carrot', 'jump'):
                idx = position[1]
            else:
                idx = clip.frame(age * (1.25 if key == 'carrot' else 1), key in ('jump', 'question'))
            alpha = 1. if completion is None else min(1., max(0., (clip.total_duration/1000+.4-age)/.4))
            self.child_opacity[handle] = alpha
            px = tuple(round(v) for v in m.pixels)
            factor = m.body.collider.scale*m.screen.dpi
            sample = key, idx, px, factor, m.body.angle, m.compression(now), alpha
            if self.child_drawn.get(handle) == sample:
                continue
            self.child_drawn[handle] = sample
            sprite = self.art.sprite(self.animations, key, idx, child=True)
            frame = self._rasterizer().render(sprite, m, now, factor, alpha)
            origin = px[0] + frame.x, px[1] + frame.y
            win.PigPet._render_layered_window(self, handle, frame.pixels, *frame.size, origin)
            if not win.user32.IsWindowVisible(handle):
                win.user32.ShowWindow(handle, 4)  # SW_SHOWNOACTIVATE

    def _ui_sprite(self, layer, transform, dpi, native, cache=True):
        bounds = layer.getbbox()
        if not bounds:
            return None
        box = [round(v*dpi) for v in transform.rect(bounds)]
        size = max(1, box[2]-box[0]), max(1, box[3]-box[1])
        key = (id(layer), size, native)
        cached = self.physical_ui_cache.get(key) if cache else None
        if cached and cached[0] is layer:
            sprite = cached[1]
        else:
            sprite = layer.crop(bounds)
            if native:
                from window_raster import scaled_layer
                sprite = scaled_layer(sprite, size)
            elif sprite.size != size:
                sprite = _scaled(sprite, size)
            if cache:
                if len(self.physical_ui_cache) >= 4:
                    self.physical_ui_cache.clear()
                self.physical_ui_cache[key] = layer, sprite
        if native:
            from window_raster import Tile
            return Tile(sprite, *box[:2])
        return Sprite(sprite, *box[:2])

    def _scene_origin(self, dpi):
        if self.motion:
            main = self.motion.main
            pivot = main.body.collider.shape.pivot
            offset = (pivot-complex(410, 570))*main.body.collider.scale*dpi
            px, py = main.pixels
            return round(px-410*dpi-offset.real), round(py-570*dpi-offset.imag)
        if not self.hwnd:
            return 0, 0
        if not self.scaled_once:
            return tuple(v+640-round(640*dpi) for v in self._window_rect(self.hwnd)[:2])
        foot = self._screen_foot()
        return tuple(round(f-p*dpi) for f, p in zip(foot, (410, 570)))

    def _scene_compose(self, key, index, now, native):
        member = self.motion.main if self.motion else None
        dpi = 1.
        if native and self.hwnd:
            if member:
                dpi = member.screen.dpi
            else:
                try:
                    get_dpi = win.user32.GetDpiForWindow
                    get_dpi.argtypes = [win.wintypes.HWND]
                    dpi = (get_dpi(self.hwnd) or 96) / 96
                except AttributeError:
                    dpi = self.scale
        origin = self._scene_origin(dpi)
        if native and self.scale != dpi:
            self._cancel_selector_dismiss()
            self.scale = dpi
        mirror = self._mirrored(key)
        pet, dialog, task = transforms(self.appearance)
        children = self._visible_children()
        self.child_rects = {}
        base = self.art.sprite(self.animations, key, index, mirror)
        if native and self.art.dressed:
            self.art.prepare_next(self.animations[key], index, mirror)
        overlays = self._actor_overlays(key, now)
        base = base.over(overlays)
        factor = pet.scale * dpi
        if native:
            sprite = self._rasterizer().render(base, member, now, factor)
        else:
            sprite = self.art.rendered(base, member, now, factor,
                                       None if overlays else ('main', key, index, mirror))
        if member:
            pivot = member.body.collider.shape.pivot
            cx = (410 + (pivot.real-410)*pet.scale)*dpi
            cy = (570 + (pivot.imag-570)*pet.scale)*dpi
        else:
            cx, cy = 410*dpi, 570*dpi
        role = replace(sprite, x=round(cx)+sprite.x, y=round(cy)+sprite.y)
        sprites = [role]
        self.pet_rect = tuple(round(n/dpi) for n in role.bounds)
        # Interaction follows the unadorned body. Long hats and swords do not
        # become contact surfaces or obscure a neighboring app's pointer input.
        bounds = self.animations[key].frames.specs[index]['visible_bounds']
        if mirror:
            bounds = 820-bounds[2], bounds[1], 820-bounds[0], bounds[3]
        self.scene_bounds = pet.rect(bounds)
        if (children and (not member or len(children) > 3)) or (self.update_notice and not self.permission_request):
            extras = Image.new('RGBA', (640, 640))
            if not member:
                self._composite_slot_children(extras, children, now)
                self.child_rects = {a: pet.rect(r) for a, r in self.child_rects.items()}
            elif len(children) > 3:
                ImageDraw.Draw(extras).text((506, 532), '+'+str(len(children)-3),
                    font=win.load_ui_font(16, True), fill=(96, 84, 88, 255))
            if self.update_notice and not self.permission_request:
                self.update_notice.draw_decoration(extras, self.reduced_motion)
            extra = self._ui_sprite(extras, pet, dpi, native, cache=False)
            if extra:
                sprites.append(extra)
        if member or (self.hwnd and native and (self.permission_request or self.preview_dialog or
                                                self.update_notice or self.selector_visible or self.preview_task)):
            if member:
                work = member.screen.work
            else:
                monitors = win.enumerate_monitor_infos()
                point = (round(origin[0]+410*dpi), round(origin[1]+500*dpi))
                work = next((m.work for m in monitors if win.rect_contains_point(m.frame, point)), monitors[0].work)
            # Dialog and task UI stay screen-upright and reachable at all four
            # edges. Move the overlay and all its input rectangles together.
            if self.permission_request or self.preview_dialog:
                dialog = _fit(dialog, (240, 14, 580, 368), work, origin, dpi)
            elif self.update_notice:
                dialog = _fit(dialog, self.update_notice.rect, work, origin, dpi)
            if self.selector_visible or self.preview_task:
                n = 3 if self.preview_task else min(6, max(1, len(self.store.roots(time.time()))))
                task = _fit(task, (270, 413-n*34, 550, 425), work, origin, dpi)
        for layer, transform in self._overlay_layers(dialog, task, now):
            extra = self._ui_sprite(layer, transform, dpi, native)
            if extra:
                sprites.append(extra)
        l, t, r, b = union([s.bounds for s in sprites])
        # A stable foot anchor in physical pixels keeps subpixel rounding local
        # to the bitmap, including while dragging and during a DPI transition.
        if not native:
            image = Image.new('RGBA', (r-l, b-t))
            for s in sprites:
                image.alpha_composite(s.image, (s.x-l, s.y-t))
            return image
        from window_raster import combine
        image = combine(sprites, l, t, r, b)
        self.canvas_size = image.size
        self.canvas_offset = -l/dpi, -t/dpi
        self.scaled_once = True
        self._last_scene = image, (origin[0]+l, origin[1]+t)
        return image

    def _scene_render(self):
        now = self.animation_sample_time if self.animation_sample_time is not None else time.monotonic()
        self._draw_children(now)
        # Sleeping bodies still breathe. A held image that has not changed
        # needs neither a new allocation nor another UpdateLayeredWindow call.
        key = None
        if (self.motion and self.motion.main.body.asleep and not self.motion.grab
                and self.current_key not in ('jump', 'sleep_body')
                and not self.selector_visible and not self.preview_task and not self.preview_dialog
                and not self.update_notice and not self.permission_request and not any(self.pending_origin_delta)):
            m = self.motion.main
            key = (self.position, self.art, m.pixels, m.screen, m.body.angle, m.compression(now),
                   tuple(self.appearance.values.items()), len(self.motion.members), len(self._visible_children()))
            if self._last_scene_key == key:
                return
        self._last_scene_key = key
        rect = self._window_rect(self.hwnd)
        previous_offset = self.canvas_offset
        old_dpi = self.scale
        self.compose(self.current_key, self.frame_index, native=True)
        image, origin = self._last_scene
        if rect:
            delta = tuple(a-b for a, b in zip(origin, rect))
            if self.drag_start_window:
                self.drag_start_window = tuple(a+b for a, b in zip(self.drag_start_window, delta))
            if self.edge_motion and not self.motion:
                motion = self.edge_motion
                shift = tuple(round(a*old_dpi - b*self.scale)
                              for a, b in zip(previous_offset, self.canvas_offset))
                self.edge_motion = replace(motion,
                    start=tuple(a+b for a, b in zip(motion.start, shift)),
                    target=tuple(a+b for a, b in zip(motion.target, shift)))
        win.PigPet._render_layered_window(self, self.hwnd, image.pixels, *image.size, origin)
        self.pending_origin_delta = (0, 0)

    def _scene_hit(self, px):
        rect = self._window_rect(self.hwnd)
        if not rect:
            return False
        local = tuple((v-r)/self.scale-off for v, r, off in zip(px, rect, self.canvas_offset))
        for box in (self.selector_rect, self.update_bounds, self.permission_bubble_rect
                    if self.permission_request or self.preview_dialog else None, *self.child_rects.values()):
            if self._point_in_rect(local, box):
                return True
        return self._body_hit(px, local)

    def _body_hit(self, px, local=None):
        if self.motion:
            member = self.motion.main
            c = member.body.collider
            p = c.shape.pivot + (member.local(px) / c.scale).conjugate()
            bounds = self.animations[self.current_key].frames.specs[self.frame_index]['visible_bounds']
            return member.contains(px) or self._point_in_rect((p.real, p.imag), bounds)
        return local is not None and self._point_in_rect(local, self.scene_bounds)

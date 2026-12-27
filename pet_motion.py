"""Windows coordinates, grabs and lifecycle around the shared 180 Hz simulation.

Pixels use the Windows desktop axes. Physics vectors use logical points, y up.
The UI owns this object. No disk access, window operations or timers in a substep.
"""
from __future__ import annotations

import json
from dataclasses import dataclass, field
from pathlib import Path

from pig_physics import (Arena, AutoRight, Body, CHILD_MASS, CHILD_SCALE, Collider,
                         FixedSteps, Impact, PointerMotion, Shape, step_family, turn)


@dataclass(frozen=True)
class Screen:
    frame: tuple
    work: tuple
    dpi: float
    primary_dpi: float = 1.

    @property
    def anchor(self):
        # Share the seam nearest the primary desktop origin. In particular a
        # lower-DPI left monitor must not overlap the primary in logical space.
        l, t, r, b = self.frame
        return complex(min(r, max(l, 0)), -min(b, max(t, 0)))

    def world(self, px):
        # Anchor a mixed-DPI monitor at its virtual desktop corner. Bodies on
        # different monitors can attract one another but never share contacts.
        anchor = self.anchor
        return anchor / self.primary_dpi + (complex(px[0], -px[1])-anchor)/self.dpi

    def pixel(self, point):
        anchor = self.anchor
        pos = anchor + (point - anchor / self.primary_dpi) * self.dpi
        return pos.real, -pos.imag

    @property
    def arena(self):
        # The exposed taskbar occupies work-area edges on Windows. Keep the
        # physical body above it, independently of hats, bubbles and shadows.
        l, t, r, b = self.work
        a, z = self.world((l, b)), self.world((r, t))
        return Arena(a.real, a.imag, z.real, z.imag)

    @property
    def height(self):
        return (self.frame[3] - self.frame[1]) / self.dpi

    def distance(self, px):
        l, t, r, b = self.frame
        x, y = px
        return max(l-x, 0, x-r+1)**2 + max(t-y, 0, y-b+1)**2


@dataclass
class Member:
    body: Body
    screen: Screen
    clock: AutoRight = field(default_factory=AutoRight)
    impact: Impact | None = None
    impact_at: float = 0.

    @property
    def visible(self):
        return self.body.displayed_center(self.screen.arena)

    @property
    def pixels(self):
        return self.screen.pixel(self.visible)

    def change_screen(self, new):
        old, body = self.screen, self.body
        if old == new:
            return
        center = new.world(self.pixels)
        ratio = old.dpi / new.dpi
        body.cancel_edge_compression()
        body.pairs.clear()
        body.touching.clear()
        body.hop = None
        body.center = center
        body.velocity *= ratio
        if body.grab is not None:
            # Keep the same point on the artwork under the cursor after its
            # on-screen scale changes, including off-centre, rotated grabs.
            body.center += body.grab * turn(body.angle) * (ratio - 1)
        self.screen = new
        self.impact = None
        self.clock.deadline = None
        body.wake()
        body.confine(new.arena)

    def hop(self, settings):
        self.impact = None
        self.clock.deadline = None
        self.body.start_hop(self.screen.arena, settings.material.gravity)

    def compression(self, now):
        return self.impact.compression(now - self.impact_at) if self.impact else 0.

    def local(self, px):
        return (self.screen.world(px) - self.visible) * turn(-self.body.angle)

    def contains(self, px):
        c = self.body.collider
        return c.shape.contains(self.local(px), c.scale)


@dataclass
class Grab:
    actor: str
    start_px: tuple
    start_dpi: float
    double: bool
    can_hop: bool
    target: complex
    motion: PointerMotion = field(default_factory=PointerMotion)
    dragged: bool = False


def pose_key(key, height, previous, mirrored):
    if key == 'left':
        return 'crouchedRight' if mirrored else 'crouched'
    if key == 'flat' and height < (130 if previous == 'flat' else 126):
        return 'flat'
    if key == 'sleep_entry' and height < 122:
        return 'lyingDown'
    if key == 'sleep_body':
        return 'asleep'
    return 'upright'


class FamilyMotion:
    """The main actor is keyed by ''. All other keys are stable agent IDs."""
    def __init__(self, shape_path, settings, screens, foot_px, scale, now):
        raw = json.loads(Path(shape_path).read_bytes())
        self.shapes = {k: Shape(spec) for k, spec in raw.items()}
        self.shapes['crouchedRight'] = Shape(raw['crouched'], mirrored=True)
        self.screens = screens
        self.settings = settings
        self.pose = 'upright'
        self.scale = scale
        shape = self.shapes[self.pose]
        screen = self.screen_for(foot_px)
        center = screen.world(foot_px) + (shape.pivot - complex(410, 570)).conjugate() * scale
        self.main = Member(Body(center, Collider(shape, scale)), screen)
        self.main.body.confine(screen.arena)
        self.members = {'': self.main}
        self.grab = None
        self.steps = FixedSteps()
        self.previous = now
        self.suspended = False
        self.menu = False
        self.step_count = 0

    def screen_for(self, pt):
        return min(self.screens, key=lambda s: s.distance(pt))

    def reset_time(self, now):
        self.previous = now
        self.steps.remainder = 0

    def set_screens(self, screens, now):
        self.screens = screens
        for member in self.members.values():
            screen = next((s for s in screens if s.frame == member.screen.frame), None)
            self._transfer(member, screen or self.screen_for(member.pixels))
        self.reset_time(now)

    def _transfer(self, member, screen):
        old = member.screen
        if old == screen:
            return
        held = self.grab
        if held and self.members[held.actor] is member:
            def convert(p):
                return screen.world(old.pixel(p))
            held.motion.samples = [(convert(p), at) for p, at in held.motion.samples]
            held.target = convert(held.target)
        for m in self.members.values():
            m.body.pairs.pop(member.body.identity, None)
        member.change_screen(screen)

    def configure(self, settings, now):
        before = self.settings
        self.settings = settings
        for m in self.members.values():
            if (before.auto_right, before.wait, before.variation) != (
                    settings.auto_right, settings.wait, settings.variation):
                m.clock.deadline = None
            if before.material != settings.material:
                m.impact = None
                m.body.cancel_edge_compression(m.visible)
                m.body.pairs.clear()
                m.body.wake()
        self.reset_time(now)

    def resize(self, scale):
        if scale == self.scale:
            return
        for actor, m in self.members.items():
            body = m.body
            old = body.collider
            new_scale = scale * (CHILD_SCALE if actor else 1)
            body.cancel_edge_compression(m.visible)
            body.hop = None
            body.pairs.clear()
            if body.grab is not None:
                new_grab = body.grab * (new_scale / old.scale)
                body.center += (body.grab - new_grab) * turn(body.angle)
                body.grab = new_grab
            else:
                body.center += ((old.shape.pivot - complex(410, 570)).conjugate()
                                * turn(body.angle) * (new_scale - old.scale))
            body.collider = Collider(old.shape, new_scale, old.mass)
            body.wake()
            body.confine(m.screen.arena)
            m.impact = None
            m.clock.deadline = None
        self.scale = scale

    def change_pose(self, key, height, mirrored, dialog):
        pose = pose_key(key, height, self.pose, mirrored)
        if pose == self.pose:
            return
        body, shape = self.main.body, self.shapes[pose]
        delta = (shape.pivot - body.collider.shape.pivot).conjugate() * self.scale
        body.move_pivot(delta * turn(body.angle))
        if body.grab is not None:
            body.grab -= delta
        body.collider = Collider(shape, self.scale)
        if body.standing and not dialog:
            body.stand(self.main.screen.arena)
        elif not body.hop:
            body.wake()
        self.pose = pose

    def family(self, actors):
        ids = list(dict.fromkeys(actors))[:3]
        if self.grab and self.grab.actor and self.grab.actor not in ids:
            ids[2:] = [self.grab.actor]
        for actor in list(self.members):
            if actor and actor not in ids:
                old = self.members.pop(actor)
                for m in self.members.values():
                    m.body.pairs.pop(old.body.identity, None)
        if len(self.members) == len(ids) + 1:
            return
        screen, parent = self.main.screen, self.main.body
        collider = Collider(self.shapes['upright'], self.scale * CHILD_SCALE, CHILD_MASS)
        radius = collider.radius
        first = parent.collider.radius + radius + 12
        bounds = screen.arena
        side = -1 if parent.center.real > (bounds.left + bounds.right) / 2 else 1
        distances = (first, -first, first+2.15*radius, -first-2.15*radius, first+4.3*radius)
        candidates = [parent.center + side*d - .45j*max(0, parent.collider.radius-radius)
                      for d in distances]
        for actor in ids:
            if actor in self.members:
                continue
            pos = next((p for p in candidates
                        if bounds.left+radius <= p.real <= bounds.right-radius
                        and all(abs(m.body.center.real-p.real) > 1.6*radius
                                for key, m in self.members.items() if key)), candidates[0])
            child = Body(pos, collider)
            child.confine(bounds)
            self.members[actor] = Member(child, screen)

    def begin(self, actor, px, now, double=False, allow_sprite=False):
        if self.grab or actor not in self.members or self.menu:
            return False
        m = self.members[actor]
        if not m.contains(px) and not (not actor and allow_sprite):
            return False
        b = m.body
        can_hop = b.can_hop or (not actor and self.suspended and b.hop is None)
        local = m.local(px)
        b.cancel_edge_compression(m.visible)
        if b.hop:
            b.hop = None
            b.velocity, b.spin = 0j, 0.
        b.grab = local
        m.clock.deadline = None
        target = m.screen.world(px)
        self.grab = Grab(actor, px, m.screen.dpi, double, can_hop, target)
        self.grab.motion.record(target, now)
        return True

    def move(self, px, now):
        g = self.grab
        if not g:
            return
        m = self.members[g.actor]
        self._transfer(m, self.screen_for(px))
        g.target = m.screen.world(px)
        g.motion.record(g.target, now)
        g.dragged |= max(abs(a - b) for a, b in zip(px, g.start_px)) >= 4*g.start_dpi

    def finish(self, px, now, cancel=False):
        g = self.grab
        if not g:
            return None
        if not cancel:
            self.move(px, now)
        m = self.members[g.actor]
        if cancel:
            m.body.grab = None
            m.body.velocity, m.body.spin = 0j, 0.
            m.body.wake()
        elif g.dragged:
            m.body.release(g.motion.velocity(now))
        elif g.actor or m.body.asleep:
            m.body.grab = None
        else:
            m.body.release(0j)
        self.grab = None
        return g

    def set_menu_open(self, opened, now):
        # The native popup dispatches animation messages. Keep motion and any
        # hop already in flight, but defer fresh gestures and auto-righting.
        self.menu = opened
        if now - self.previous > .05:
            self.reset_time(now)

    def advance(self, now, key, *, dialog=False, pending_click=False):
        cfg = self.settings
        members = list(self.members.values())
        bodies = [m.body for m in members]
        for i, m in enumerate(members):
            if m.impact and not m.compression(now):
                m.impact = None
            settled = (m.body.can_auto_right and not m.impact
                       and (i != 0 or self.pose == 'upright' and key != 'sleep_entry'))
            free = not (dialog or self.grab or pending_click or self.suspended or self.menu)
            if m.clock.update(now, cfg.auto_right, settled, free, cfg.wait, cfg.variation):
                m.hop(cfg)
        if dialog and not self.grab and not self.main.body.hop:
            self.main.body.cancel_edge_compression(self.main.visible)
            self.suspended = True
            self.reset_time(now)
            return
        if self.suspended:
            self.suspended = False
            self.reset_time(now)
        elapsed = now - self.previous
        self.previous = now
        if len(members) == 1 and bodies[0].asleep and not self.grab:
            self.steps.remainder = 0
            return
        count = self.steps.consume(elapsed)
        if not count:
            return
        targets, velocity = None, 0j
        if self.grab:
            g = self.grab
            targets = {self.members[g.actor].body.identity: g.target}
            velocity = g.motion.velocity(now)
        arenas = [m.screen.arena for m in members]
        monitors = [m.screen.frame for m in members]
        self.step_count += count
        for _ in range(count):
            step_family(bodies[0], bodies[1:], arenas, monitors, self.main.screen.height, cfg.material,
                        targets=targets, velocity=velocity)
            for m in members:
                hit = m.body.impact
                if hit and (m.impact_at != now or not m.impact or m.impact.speed < hit.speed):
                    m.impact, m.impact_at = hit, now

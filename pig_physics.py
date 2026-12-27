"""Portable reference for GooglePiggy macOS 0.6.0 (14.8) PetPhysics.swift.

The simulation lives in logical points, y upwards, angles in radians. A complex
number denotes x + y*j. Convert the Windows screen coordinate system once at
the adapter boundary. Nothing here starts a timer or allocates windows.
"""

from __future__ import annotations

import json
import random
import numpy as np
from dataclasses import dataclass
from itertools import count
from math import cos, exp, fmod, hypot, isfinite, log, pi, remainder, sin, sqrt
from pathlib import Path

DT = 1.0 / 180.0
CHILD_SCALE = 0.48
CHILD_MASS = 0.45 * CHILD_SCALE * CHILD_SCALE
MIN_IMPACT = 65.0
_ids = count()


def clamp(v, lo, hi):
    return max(lo, min(hi, v))


def dot(a: complex, b: complex) -> float:
    return a.real * b.real + a.imag * b.imag


def cross(a: complex, b: complex) -> float:
    return a.real * b.imag - a.imag * b.real


def turn(angle: float) -> complex:
    return complex(cos(angle), sin(angle))


def attraction(offset: complex, screen_height: float, gravity: float) -> complex:
    distance = abs(offset)
    if distance <= 0.001 or screen_height <= 0:
        return 0j
    reach = screen_height / 3
    soft = reach * 0.28
    strength = min(2.1, 1.16 * (reach * reach + soft * soft) / (distance * distance + soft * soft))
    return offset * (strength * gravity / distance)


@dataclass(frozen=True)
class Arena:
    left: float
    floor: float
    right: float
    ceiling: float

    @property
    def walls(self):
        return ((1 + 0j, self.left), (-1 + 0j, -self.right), (1j, self.floor), (-1j, -self.ceiling))


@dataclass(frozen=True)
class Support:
    angle: float
    height: float
    a: int
    b: int


class Shape:
    def __init__(self, data, mirrored=False):
        def xy(p):
            if len(p) != 2 or not all(isfinite(v) and 0 <= v <= 640 for v in p):
                raise ValueError("Invalid collision coordinate")
            return complex(820 - p[0] if mirrored else p[0], p[1])

        self.pivot = xy(data["center"])  # top-down sprite space
        self.inertia = float(data["inertia"])
        v = self.vertices = tuple((xy(p) - self.pivot).conjugate() for p in data["vertices"])
        winding = sum(cross(a, b) for a, b in zip(v, v[1:] + v[:1], strict=True))
        if len(v) < 3 or abs(winding) <= 1 or not isfinite(self.inertia) or self.inertia <= 1:
            raise ValueError("Degenerate collision hull")
        self.radius = sqrt(max(dot(p, p) for p in v))
        self.supports = []
        from math import atan2

        for i, a in enumerate(v):
            j = (i + 1) % len(v)
            b = v[j]
            edge = b - a if winding > 0 else a - b
            angle = -atan2(edge.imag, edge.real)
            first, last = a * turn(angle), b * turn(angle)
            if min(first.real, last.real) < -0.02 and max(first.real, last.real) > 0.02:
                self.supports.append(Support(angle, -(first.imag + last.imag) / 2, i, j))

    def support(self, angle):
        return next(
            (face for face in self.supports if abs(remainder(face.angle - angle, 2 * pi)) < 0.008),
            None,
        )

    def contains(self, offset, scale=1.0):
        p = offset / scale
        pos = neg = False
        for i, a in enumerate(self.vertices):
            edge = self.vertices[(i + 1) % len(self.vertices)] - a
            side, eps = cross(edge, p - a), 6 * abs(edge)
            pos |= side > eps
            neg |= side < -eps
        return not (pos and neg)


def load_shapes(path: str | Path):
    raw = json.loads(Path(path).read_bytes())
    return {key: Shape(value) for key, value in raw.items()}


@dataclass(frozen=True)
class Collider:
    shape: Shape
    scale: float = 1.0
    mass: float = 1.0

    def __post_init__(self):
        if not (isfinite(self.scale) and isfinite(self.mass) and self.scale > 0 and self.mass > 0):
            raise ValueError("Invalid scale or mass")

    @property
    def inertia(self):
        return self.shape.inertia * self.scale * self.scale

    @property
    def radius(self):
        return self.shape.radius * self.scale


@dataclass(frozen=True)
class Material:
    gravity: float = 850.0
    restitution: float = 0.55
    friction: float = 0.50
    rolling_resistance: float = 0.08
    grip_damping: float = 12.0
    compliant: bool = True
    softness: float = 0.50

    def __post_init__(self):
        for v, upper in (
            (self.gravity, 2400),
            (self.restitution, 1),
            (self.friction, 1),
            (self.rolling_resistance, 0.3),
            (self.grip_damping, 26),
            (self.softness, 1),
        ):
            if not isfinite(v) or not 0 <= v <= upper:
                raise ValueError(f"Material parameter {v} outside [0, {upper}]")


class PointerMotion:
    def __init__(self):
        self.samples = []

    def record(self, point, now):
        if not all(map(isfinite, (point.real, point.imag, now))):
            return
        v = self.samples
        if v and now <= v[-1][1]:
            return
        v.append((point, now))
        while len(v) > 2 and v[1][1] < now - 0.12:
            v.pop(0)

    def velocity(self, now):
        if not self.samples or self.samples[0][1] > now:
            return 0j
        last, at = self.samples[0]
        segments = []
        for p, t in self.samples[1:]:
            if t > now:
                break
            delta = p - last
            if dot(delta, delta) >= 0.25:
                segments.append((delta, at, t))
                last, at = p, t
        if not segments or now - at >= 0.065:
            return 0j
        cutoff = at - 0.032
        total, duration = 0j, 0
        for delta, t0, t1 in reversed(segments):
            if t1 <= cutoff:
                break
            span = clamp(t1 - t0, 0.004, 0.032)
            overlap = min(span, t1 - cutoff)
            total += delta * (overlap / span)
            duration += overlap
        speed = total / max(0.004, duration)
        return speed * min(1, 3800 / max(1, abs(speed)))


class AutoRight:
    """One clock per body. Reset on setting changes and cancelled sessions."""

    def __init__(self):
        self.deadline = None

    def update(self, now, enabled, settled, can_start, wait=600, variation=0, choose=random.uniform):
        if not enabled or not settled:
            self.deadline = None
            return False
        if self.deadline is None:
            wait = clamp(int(wait), 0, 999)
            variation = clamp(int(variation), 0, 999)
            self.deadline = now + choose(max(0, wait - variation), min(999, wait + variation))
        if not can_start or now < self.deadline:
            return False
        self.deadline = None
        return True


@dataclass
class Impact:
    arm: complex
    normal: complex
    speed: float
    restitution: float
    softness: float

    def compression(self, age):
        if not 0 <= age < 0.14:
            return 0
        peak = (0.20 + 0.16 * (self.restitution - 0.55)) * (0.68 + 0.64 * self.softness)
        strength = peak * min(1, self.speed * 0.000215 / 0.15)
        if age < 0.018:
            return strength * (0.78 + 0.22 * age / 0.018)
        return strength * min(1, (0.14 - age) / 0.122) ** 2


class CompliantContact:
    """One contact spans several substeps, with identical material response for all contacts."""

    def __init__(self, speed, mobility, radius, material):
        flex = 2 ** ((material.softness - 0.5) * 1.5)
        self.travel = max(1, radius * 0.25 * flex)
        self.limit = 0.16 * flex
        freq = min(112, max(44 / flex, speed / self.travel * 1.18))
        self.restitution = material.restitution
        bounce = -log(max(0.025, self.restitution))
        ratio = bounce / hypot(pi, bounce)
        self.stiffness = freq * freq / mobility
        self.damping = 2 * ratio * freq / mobility
        self.elapsed = 0.0
        self.compressed = False

    def impulse(self, depth, normal_speed, slip, mn, mt, coupling, friction):
        self.elapsed += DT
        if depth <= 0 or self.elapsed >= self.limit or depth > self.travel * 1.7:
            return None
        if normal_speed >= 0:
            self.compressed = True
        if self.compressed and self.restitution == 0:
            return None
        n = max(0, self.stiffness * depth - self.damping * normal_speed) * DT
        bound = friction * n
        t = clamp(-(slip + n * coupling / 2) / mt, -bound, bound)
        if self.restitution == 0:
            response = n * mn + t * coupling
            if response > -normal_speed:
                k = max(0, -normal_speed) / response
                return n * k, t * k
        return n, t


def section(points, normal, tangent, plane):
    coords = []
    a = points[-1]
    u = dot(a, normal) - plane
    for b in points:
        v = dot(b, normal) - plane
        if (u < 0 <= v) or (v < 0 <= u):
            coords.append(dot(a + (b - a) * (u / (u - v)), tangent))
        a, u = b, v
    return (min(coords), max(coords)) if coords else None


@dataclass
class Hop:
    launch: complex
    angle: float
    rise: float
    gravity: float
    ascent: float
    floor: float
    ceiling: float
    elapsed: float = 0.0


@dataclass
class Contact:
    arm: complex
    normal: complex
    bounce: float
    is_floor: bool
    n: float = 0.0
    t: float = 0.0


def separating_axis(a, b):
    """Project both convex hulls at once. Preserve the reference edge order.

    Axis normalization uses Python complex arithmetic, as in the handoff.
    Explicit multiply/add avoids fused BLAS operations changing near-ties.
    argmin retains the first edge in an exact tie.
    """
    axes = []
    for points in (a, b):
        for start, end in zip(points, points[1:] + points[:1], strict=True):
            edge = end - start
            length = abs(edge)
            if length > .001:
                axes.append(1j * edge / length)
    if not axes:
        return 0., None
    directions = np.asarray(axes, dtype=np.complex128)[:, None]
    vertices = np.asarray(a + b, dtype=np.complex128)
    projected = directions.real * vertices.real + directions.imag * vertices.imag
    pa, pb = projected[:, :len(a)], projected[:, len(a):]
    forward = pa.max(axis=1) - pb.min(axis=1)
    backward = pb.max(axis=1) - pa.min(axis=1)
    overlap = np.minimum(forward, backward)
    i = int(overlap.argmin())
    depth = float(overlap[i])
    if depth <= 0:
        return depth, None
    return depth, axes[i] if forward[i] < backward[i] else -axes[i]


class Body:
    def __init__(self, center: complex, collider: Collider, *, velocity=0j, angle=0.0, spin=0.0):
        self.center, self.velocity = center, velocity
        self.angle, self.spin = angle, spin
        self.collider = collider
        self.grab = self.hop = self.impact = None
        self.rest = 0.0
        self.standing = False
        self.touching = set()
        self.walls = {}
        self.pairs = {}
        self.identity = next(_ids)
        self.steps = 0

    @property
    def asleep(self):
        return self.rest >= 0.35

    @property
    def can_hop(self):
        return (
            self.hop is None
            and not self.walls
            and not self.pairs
            and dot(self.velocity, self.velocity) <= 144
            and abs(self.spin) <= 0.16
        )

    @property
    def can_auto_right(self):
        return (
            self.asleep
            and self.grab is None
            and self.can_hop
            and abs(remainder(self.angle, 2 * pi)) > pi / 180
        )

    def wake(self):
        self.rest = 0.0
        self.standing = False

    def _settle(self):
        self.rest += DT
        if self.asleep:
            self.velocity, self.spin = 0j, 0.0

    def move_pivot(self, offset):
        self.center += offset
        if self.hop is not None:
            self.hop.launch += offset
            self.hop.floor += offset.imag
            self.hop.ceiling += offset.imag

    def stand(self, arena):
        v = self.collider.shape.vertices
        k = self.collider.scale
        x = clamp(
            self.center.real,
            arena.left - min(p.real for p in v) * k,
            arena.right - max(p.real for p in v) * k,
        )
        self.center = complex(x, arena.floor - min(p.imag for p in v) * k)

    def start_hop(self, arena, gravity, protected=(-float("inf"), float("inf"))):
        self.walls.clear()
        self.pairs.clear()
        angle = remainder(self.angle, 2 * pi)
        k = self.collider.scale
        reach = max(
            -(p * turn(angle * (1 - step / 16))).imag * k
            for step in range(17)
            for p in self.collider.shape.vertices
        )
        rise = max(clamp(15 * k, 12, 24), arena.floor + reach + 5 - self.center.imag)
        gravity = gravity if gravity > 0 else 850
        self.hop = Hop(self.center, angle, rise, gravity, sqrt(2 * rise / gravity), *protected)
        self.velocity, self.spin = 0j, 0.0
        self.impact = None
        self.wake()

    def _advance_hop(self, arena):
        h = self.hop
        h.elapsed += DT
        t = h.elapsed - h.ascent
        duration = h.ascent * 0.92
        x = min(1, h.elapsed / duration)
        self.angle = h.angle * (1 - x * x * (3 - 2 * x))
        self.spin = -h.angle * 6 * x * (1 - x) / duration
        left, floor, right, ceiling = self._limits(arena)
        floor = max(floor, h.floor)
        ceiling = min(ceiling, h.ceiling)
        y = h.launch.imag + h.rise - h.gravity * t * t / 2
        self.center = complex(clamp(h.launch.real, left, right), clamp(y, floor, ceiling))
        self.velocity = -1j * h.gravity * t
        if t >= 0 and y <= floor:
            self.velocity, self.spin, self.rest = 0j, 0.0, 0.35
            self.standing = True
            self.hop = None

    def _limits(self, arena):
        d = turn(self.angle)
        points = [p * self.collider.scale * d for p in self.collider.shape.vertices]
        xs, ys = [p.real for p in points], [p.imag for p in points]
        return (
            arena.left - min(xs),
            arena.floor - min(ys),
            arena.right - max(xs),
            arena.ceiling - max(ys),
        )

    def confined_center(self, arena):
        left, b, r, t = self._limits(arena)
        return complex(clamp(self.center.real, left, r), clamp(self.center.imag, b, t))

    def displayed_center(self, arena):
        return self.confined_center(arena) if self.walls else self.center

    def confine(self, arena):
        c = self.confined_center(arena)
        self.center = complex(
            self.center.real if 0 in self.walls or 1 in self.walls else c.real,
            self.center.imag if 2 in self.walls or 3 in self.walls else c.imag,
        )

    def cancel_edge_compression(self, visible_center=None):
        if self.walls:
            if visible_center is not None:
                self.center = visible_center
            self.walls.clear()
            self.touching.clear()

    def point_velocity(self, arm):
        return self.velocity + 1j * arm * self.spin

    def _drive(self, arm, speed, softness):
        inv = 1 / self.collider.inertia
        x, y = -arm.imag, arm.real
        xx, yy, xy = 1 + softness + x * x * inv, 1 + softness + y * y * inv, x * y * inv
        rhs = speed - self.point_velocity(arm)
        j = complex(yy * rhs.real - xy * rhs.imag, xx * rhs.imag - xy * rhs.real) / (
            xx * yy - xy * xy
        )
        self.velocity += j
        self.spin += cross(arm, j) * inv

    def release(self, point_velocity):
        if self.grab is not None:
            self._drive(self.grab * turn(self.angle), point_velocity, 0)
            self.grab = None
            self.wake()

    def _record(self, arm, n, speed, restitution, material):
        if (
            material.compliant
            and speed > MIN_IMPACT
            and (self.impact is None or speed > self.impact.speed)
        ):
            self.impact = Impact(arm, n, speed, restitution, material.softness)

    def step(self, arena, material, *, target=None, target_velocity=0j, acceleration=0j):
        self.impact = None
        self.steps += 1
        if self.pairs:
            self.pairs = {k: v for k, v in self.pairs.items() if v[0] == self.steps - 1}
        if self.hop is not None and target is None:
            self._advance_hop(arena)
            return
        self.hop = None
        a = acceleration - 1j * material.gravity
        if self.asleep and target is None:
            if a.imag <= 0.01 and abs(a.real) <= max(0.01, max(0, -a.imag) * material.friction):
                return
            self.wake()
        inv = 1 / self.collider.inertia
        self.velocity += a * DT
        if self.grab is not None and target is not None:
            arm = self.grab * turn(self.angle)
            self.spin *= exp(-material.grip_damping * DT)
            den = 85.0 + 2600.0 * DT
            bias = (target - self.center - arm) * (2600.0 / den)
            self._drive(arm, target_velocity + bias, 1 / (DT * den))
        self.center += self.velocity * DT
        self.angle = fmod(self.angle + self.spin * DT, 2 * pi)
        scale, shape = self.collider.scale, self.collider.shape
        rotation = turn(self.angle) * scale
        vertices = [p * rotation for p in shape.vertices]
        previous, self.touching = self.touching, set()
        contacts = []
        for index, (n, wall) in enumerate(arena.walls):
            extreme = min(vertices, key=lambda p: dot(p, n))
            support = dot(extreme, n)
            plane = wall - dot(self.center, n)
            depth = plane - support
            if depth <= 0:
                self.walls.pop(index, None)
            if depth < -0.15:
                continue
            touching = index in previous
            if depth >= 0 or touching:
                self.touching.add(index)
            t = 1j * n
            speed = -dot(self.point_velocity(extreme), n)
            if depth > 0 and target is None and material.compliant:
                if not touching and speed > MIN_IMPACT:
                    lever = cross(extreme, n)
                    self.walls[index] = CompliantContact(
                        speed, 1 + lever * lever * inv, self.collider.radius, material
                    )
                    self._record(extreme, n, speed, material.restitution, material)
                contact = self.walls.get(index)
                if contact is not None:
                    span = section(vertices, n, t, plane)
                    arm = n * plane + t * (sum(span) / 2 if span else dot(extreme, t))
                    v = self.point_velocity(arm)
                    x, y = cross(arm, n), cross(arm, t)
                    j = contact.impulse(
                        depth,
                        dot(v, n),
                        dot(v, t),
                        1 + x * x * inv,
                        1 + y * y * inv,
                        x * y * inv,
                        material.friction,
                    )
                    if j is not None:
                        impulse = n * j[0] + t * j[1]
                        self.velocity += impulse
                        self.spin += cross(arm, impulse) * inv
                        continue
            self.walls.pop(index, None)
            if depth > 0:
                self.center += n * depth
            floor = index == 2
            face = (
                shape.support(self.angle)
                if floor and dot(self.velocity, self.velocity) < 400 and abs(self.spin) < 1.2
                else None
            )
            if face:
                arms = [vertices[face.a], vertices[face.b]]
            else:
                adjacent = [p for p in vertices if dot(p, n) - support < 1e-7 * scale]
                first = min(adjacent, key=lambda p: dot(p, t))
                last = max(adjacent, key=lambda p: dot(p, t))
                arms = [first, last] if abs(dot(last - first, t)) > 0.1 * scale else [extreme]
            for arm in arms:
                speed = -dot(self.point_velocity(arm), n)
                bounce = speed * material.restitution if not touching and speed > 45 else 0
                if not touching and depth >= 0:
                    self._record(arm, n, speed, material.restitution, material)
                contacts.append(Contact(arm, n, bounce, floor))

        for _ in range(8):
            for c in contacts:
                axis = c.normal
                lever = cross(c.arm, axis)
                delta = (c.bounce - dot(self.point_velocity(c.arm), axis)) / (1 + lever * lever * inv)
                normal = max(0, c.n + delta)
                impulse = axis * (normal - c.n)
                self.velocity += impulse
                self.spin += cross(c.arm, impulse) * inv
                c.n = normal
                limit = material.friction * normal
                axis *= 1j
                lever = cross(c.arm, axis)
                slip = dot(self.point_velocity(c.arm), axis)
                tangent = clamp(c.t - slip / (1 + lever * lever * inv), -limit, limit)
                impulse = axis * (tangent - c.t)
                self.velocity += impulse
                self.spin += cross(c.arm, impulse) * inv
                c.t = tangent
        load = sum(c.n for c in contacts if c.is_floor)
        self.spin *= exp(-material.rolling_resistance * load / self.collider.radius)
        if (
            target is None
            and not self.walls
            and dot(self.velocity, self.velocity) < 9
            and abs(self.spin) < 0.09
        ):
            if dot(a, a) < 0.0001 or (
                load > 0 and any(c.normal.real and c.n > 0.02 * load for c in contacts)
            ):
                self._settle()
                return
            face = shape.support(self.angle) if load > 0 else None
            if face:
                xs = [(p * scale * turn(face.angle)).real for p in shape.vertices]
                offset = face.height * scale * a.real / max(0.01, -a.imag)
                lo, hi = sorted((xs[face.a], xs[face.b]))
                if (
                    a.imag < 0
                    and lo <= offset <= hi
                    and self.center.real + min(xs) >= arena.left
                    and self.center.real + max(xs) <= arena.right
                ):
                    self.angle = face.angle
                    self.center = complex(self.center.real, arena.floor + face.height * scale)
                    self._settle()
                    return
        self.wake()

    def collide(self, other, material):
        """Resolve once per substep, with a stable order of bodies."""
        key = other.identity
        ca, cb = self.collider, other.collider
        delta = other.center - self.center
        radius = ca.radius + cb.radius
        if dot(delta, delta) >= radius * radius:
            self.pairs.pop(key, None)
            return False
        da, db = turn(self.angle), turn(other.angle)
        a = [self.center + p * ca.scale * da for p in ca.shape.vertices]
        b = [other.center + p * cb.scale * db for p in cb.shape.vertices]

        def span(v, axis):
            x, y = axis.real, axis.imag
            p = [z.real * x + z.imag * y for z in v]
            return min(p), max(p)

        depth, normal = separating_axis(a, b)
        if normal is None:
            self.pairs.pop(key, None)
            return False
        tangent = 1j * normal
        face_a, face_b = span(a, normal)[1], span(b, normal)[0]
        pa = span([v for v in a if face_a - dot(v, normal) < 0.7], tangent)
        pb = span([v for v in b if dot(v, normal) - face_b < 0.7], tangent)
        plane = (face_a + face_b) / 2

        def contact(sa, sb):
            lateral = (max(sa[0], sb[0]) + min(sa[1], sb[1])) / 2
            point = normal * plane + tangent * lateral
            arm_a, arm_b = point - self.center, point - other.center
            v = other.point_velocity(arm_b) - self.point_velocity(arm_a)
            return arm_a, arm_b, v

        ma = 0 if self.hop is not None else 1 / ca.mass
        mb = 0 if other.hop is not None else 1 / cb.mass
        total = ma + mb
        if total <= 0:
            return True
        ia, ib = ma / ca.inertia, mb / cb.inertia
        arm_a, arm_b, v = contact(pa, pb)

        def coefficients():
            x, y = cross(arm_a, normal), cross(arm_b, normal)
            u, w = cross(arm_a, tangent), cross(arm_b, tangent)
            return (
                total + x * x * ia + y * y * ib,
                total + u * u * ia + w * w * ib,
                x * u * ia + y * w * ib,
            )

        def apply(jn, jt):
            impulse = normal * jn + tangent * jt
            self.velocity -= impulse * ma
            other.velocity += impulse * mb
            self.spin -= cross(arm_a, impulse) * ia
            other.spin += cross(arm_b, impulse) * ib
            for body, mass in ((self, ma), (other, mb)):
                if mass > 0 and (dot(body.velocity, body.velocity) > 9 or abs(body.spin) > 0.09):
                    body.wake()

        speed = -dot(v, normal)
        was_soft = key in self.pairs
        soft = (
            material.compliant
            and self.hop is None
            and other.hop is None
            and self.grab is None
            and other.grab is None
        )
        if not was_soft and speed > MIN_IMPACT and soft:
            response = CompliantContact(speed, coefficients()[0], min(ca.radius, cb.radius), material)
            self.pairs[key] = self.steps, response
            self._record(arm_a, -normal, speed, material.restitution, material)
            other._record(arm_b, normal, speed, material.restitution, material)
        if key in self.pairs and soft:
            response = self.pairs[key][1]
            first, second = section(a, normal, tangent, plane), section(b, normal, tangent, plane)
            if first and second:
                arm_a, arm_b, v = contact(first, second)
            j = response.impulse(
                depth, dot(v, normal), dot(v, tangent), *coefficients(), material.friction
            )
            if j is not None:
                self.pairs[key] = self.steps, response
                apply(*j)
                return True
        self.pairs.pop(key, None)
        correction = normal * (0.7 * max(0, depth - 0.15) / total)
        self.center -= correction * ma
        other.center += correction * mb
        mn, mt, coupling = coefficients()
        restitution = material.restitution if not was_soft and speed > 45 else 0
        if not was_soft:
            self._record(arm_a, -normal, speed, restitution, material)
            other._record(arm_b, normal, speed, restitution, material)
        n = max(0, -(1 + restitution) * dot(v, normal) / mn)
        limit = material.friction * n
        apply(n, clamp(-(dot(v, tangent) + n * coupling) / mt, -limit, limit))
        return True


def step_family(
    parent, children, arenas, screen_ids, screen_height, material, *, targets=None, velocity=0j
):
    """Simulate once. The first arena belongs to the parent. Targets use body.identity."""
    bodies = [parent, *children]
    if not (len(arenas) == len(bodies) == len(screen_ids)):
        raise ValueError("Each body needs an arena and screen identity")
    pulls = [attraction(parent.center - b.center, screen_height, material.gravity) for b in children]
    reaction = (
        -sum((p * b.collider.mass for p, b in zip(pulls, children, strict=True)), 0j)
        / parent.collider.mass
    )
    forces = [reaction, *pulls]
    for b, box, force in zip(bodies, arenas, forces, strict=True):
        target = targets.get(b.identity) if targets else None
        b.step(box, material, target=target, target_velocity=velocity, acceleration=force)
    touched = set()
    for i in range(1, len(bodies)):
        if screen_ids[i] == screen_ids[0] and parent.collide(bodies[i], material):
            touched.update((0, i))
        for j in range(i + 1, len(bodies)):
            if screen_ids[i] == screen_ids[j] and bodies[i].collide(bodies[j], material):
                touched.update((i, j))
    for i in touched:
        bodies[i].confine(arenas[i])
    return touched


class FixedSteps:
    """Consume a monotonic interval once per UI update. Never post a message for each substep."""

    def __init__(self):
        self.remainder = 0.0

    def consume(self, elapsed):
        self.remainder += clamp(elapsed, 0, 0.05)
        result = 0
        # Protect exact 20 ms deadlines from a one-substep floating-point delay.
        while self.remainder + 1e-12 >= DT:
            self.remainder = max(0.0, self.remainder - DT)
            result += 1
        return result

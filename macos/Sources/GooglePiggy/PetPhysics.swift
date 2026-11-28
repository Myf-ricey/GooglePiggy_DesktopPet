import CoreGraphics
import Foundation

typealias PhysicsVector = SIMD2<Double>

func physicsDot(_ a: PhysicsVector, _ b: PhysicsVector) -> Double {
    a.x * b.x + a.y * b.y
}

private func cross(_ a: PhysicsVector, _ b: PhysicsVector) -> Double {
    a.x * b.y - a.y * b.x
}

func physicsRotated(_ v: PhysicsVector, by angle: Double) -> PhysicsVector {
    let c = cos(angle), s = sin(angle)
    return .init(c * v.x - s * v.y, s * v.x + c * v.y)
}

struct PetCollisionOutline: Decodable {
    let vertices: [[Double]]
    let center: [Double]
    let inertia: Double
}

struct PetCollisionShape {
    struct FloorSupport {
        let angle: Double
        let height: Double
        let firstVertex: Int
        let lastVertex: Int
    }

    let pivot: PhysicsVector
    let vertices: [PhysicsVector]
    let inertia: Double
    let radius: Double
    let stableSupports: [FloorSupport]

    // Collision uses the outer hull. The centroid and inertia come from the opaque sprite area.
    init?(outline: PetCollisionOutline, mirrored: Bool = false) {
        let validPoint: ([Double]) -> Bool = {
            $0.count == 2 && $0.allSatisfy { $0.isFinite && (0...640).contains($0) }
        }
        guard outline.vertices.count >= 3, outline.vertices.allSatisfy(validPoint),
              validPoint(outline.center), outline.inertia.isFinite, outline.inertia > 1 else { return nil }
        let center = PhysicsVector(mirrored ? 820 - outline.center[0] : outline.center[0], -outline.center[1])
        let points = outline.vertices.map { PhysicsVector(mirrored ? 820 - $0[0] : $0[0], -$0[1]) - center }
        let winding = points.indices.reduce(0.0) { $0 + cross(points[$1], points[($1 + 1) % points.count]) }
        guard abs(winding) > 1 else { return nil }
        pivot = .init(center.x, -center.y)
        vertices = points
        inertia = outline.inertia
        radius = sqrt(points.map { physicsDot($0, $0) }.max() ?? 0)

        // A static floor face must have the vertical projection of the centroid between its endpoints.
        stableSupports = points.indices.compactMap { i in
            let a = points[i], b = points[(i + 1) % points.count]
            let edge = winding > 0 ? b - a : a - b
            let angle = -atan2(edge.y, edge.x)
            let first = physicsRotated(a, by: angle), last = physicsRotated(b, by: angle)
            guard min(first.x, last.x) < -0.02, max(first.x, last.x) > 0.02 else { return nil }
            return FloorSupport(angle: angle, height: -(first.y + last.y) / 2,
                                firstVertex: i, lastVertex: (i + 1) % points.count)
        }
    }

    func floorSupport(near angle: Double) -> FloorSupport? {
        stableSupports.first { abs(Self.angleDifference($0.angle, angle)) < 0.008 }
    }

    static func angleDifference(_ a: Double, _ b: Double) -> Double {
        (a - b).remainder(dividingBy: 2 * .pi)
    }

    func contains(_ offset: PhysicsVector, scale: Double) -> Bool {
        let point = offset / scale
        var positive = false, negative = false
        for i in vertices.indices {
            let a = vertices[i], edge = vertices[(i + 1) % vertices.count] - a
            let side = cross(edge, point - a)
            let tolerance = 6 * sqrt(physicsDot(edge, edge))
            positive = positive || side > tolerance
            negative = negative || side < -tolerance
        }
        return !(positive && negative)
    }
}

struct PetPhysicsParameters {
    var gravity = 850.0
    var restitution = 0.55
    var friction = 0.50
    var rollingResistance = 0.08
    var gripDamping = 12.0
}

struct PetPointerMotion {
    private struct Sample {
        let point: PhysicsVector
        let time: Double
    }

    private var samples: [Sample] = []

    mutating func record(_ point: PhysicsVector, at time: Double) {
        guard time.isFinite, point.x.isFinite, point.y.isFinite else { return }
        if let last = samples.last, time <= last.time { return }
        samples.append(Sample(point: point, time: time))
        // Retain one sample before the window for the first move after a hold.
        while samples.count > 2 && samples[1].time < time - 0.12 { samples.removeFirst() }
    }

    func velocity(at time: Double) -> PhysicsVector {
        guard let first = samples.first, first.time <= time else { return .zero }
        var previous = first
        var segments: [(from: Sample, to: Sample)] = []
        for sample in samples.dropFirst() {
            if sample.time > time { break }
            let displacement = sample.point - previous.point
            if physicsDot(displacement, displacement) >= 0.5 * 0.5 {
                segments.append((previous, sample))
                previous = sample
            }
        }
        guard let latest = segments.last, time - latest.to.time < 0.065 else { return .zero }
        let cutoff = latest.to.time - 0.032
        var delta = PhysicsVector.zero
        var duration = 0.0
        for segment in segments.reversed() where segment.to.time > cutoff {
            // A long gap is a hold. Use at most the recent tracking interval for its eventual move.
            let span = max(0.004, min(0.032, segment.to.time - segment.from.time))
            let overlap = min(span, segment.to.time - cutoff)
            delta += (segment.to.point - segment.from.point) * (overlap / span)
            duration += overlap
        }
        let speed = delta / max(0.004, duration)
        return speed * min(1, 3800 / max(1, hypot(speed.x, speed.y)))
    }
}

struct PetPhysicsImpact {
    let arm: PhysicsVector
    let normal: PhysicsVector
    let speed: Double
    let restitution: Double

    // Brief normal compression; the drawing transform adds a smaller transverse stretch.
    func compression(at age: Double) -> Double {
        guard (0..<0.14).contains(age) else { return 0 }
        // Calibrate to 20% at e = 0.55. A softer collision can still visibly compress.
        let peak = 0.20 + 0.16 * (restitution - 0.55)
        let strength = peak * min(1, speed * 0.000215 / 0.15)
        if age < 0.018 { return strength * (0.78 + 0.22 * age / 0.018) }
        let remaining = min(1, (0.14 - age) / 0.122)
        return strength * remaining * remaining
    }
}

struct PetRigidBody {
    static let timeStep = 1.0 / 180
    var center: PhysicsVector
    var velocity = PhysicsVector.zero
    var angle = 0.0
    var angularVelocity = 0.0
    var grab: PhysicsVector?
    private(set) var impact: PetPhysicsImpact?
    private var restingTime = 0.0
    private var touchingWalls: UInt8 = 0
    private var uprightHop: UprightHop?
    private(set) var isStandingUpright = false
    var isHoppingUpright: Bool { uprightHop != nil }
    var canHopUpright: Bool {
        !isHoppingUpright && physicsDot(velocity, velocity) <= 12 * 12 && abs(angularVelocity) <= 0.16
    }
    var asleep: Bool { restingTime >= 0.35 }

    init(center: PhysicsVector) { self.center = center }

    mutating func wake() {
        restingTime = 0
        isStandingUpright = false
    }

    mutating func movePivot(by offset: PhysicsVector) {
        center += offset
        guard var hop = uprightHop else { return }
        hop.launch += offset
        hop.protectedFloor = hop.protectedFloor.map { $0 + offset.y }
        hop.protectedCeiling = hop.protectedCeiling.map { $0 + offset.y }
        uprightHop = hop
    }

    mutating func standOnFloor(shape: PetCollisionShape, scale: Double, arena: CGRect) {
        let minX = shape.vertices.map(\.x).min()! * scale
        let maxX = shape.vertices.map(\.x).max()! * scale
        center.x = max(arena.minX - minX, min(arena.maxX - maxX, center.x))
        center.y = arena.minY - shape.vertices.map(\.y).min()! * scale
    }

    private struct UprightHop {
        var launch: PhysicsVector
        var protectedFloor: Double?
        var protectedCeiling: Double?
        let initialAngle: Double
        let rise: Double
        let gravity: Double
        let ascentTime: Double
        var elapsed = 0.0
    }

    mutating func startUprightHop(shape: PetCollisionShape, scale: Double, arena: CGRect, gravity: Double,
                                  protectedHeight: ClosedRange<Double>? = nil) {
        let shortestAngle = angle.remainder(dividingBy: 2 * .pi)
        // Allow the turning silhouette to clear the floor, including when starting upside down.
        let turningReach = (0...16).map { step in
            let sample = shortestAngle * (1 - Double(step) / 16)
            return -shape.vertices.map { physicsRotated($0, by: sample).y }.min()! * scale
        }.max()!
        let rise = max(min(24, max(12, 15 * scale)), arena.minY + turningReach + 5 - center.y)
        let hopGravity = gravity > 0 ? gravity : PetPhysicsParameters().gravity
        uprightHop = UprightHop(launch: center, protectedFloor: protectedHeight?.lowerBound,
                                protectedCeiling: protectedHeight?.upperBound, initialAngle: shortestAngle, rise: rise,
                                gravity: hopGravity, ascentTime: sqrt(2 * rise / hopGravity))
        velocity = .zero
        angularVelocity = 0
        impact = nil
        wake()
    }

    mutating func cancelUprightHop() {
        uprightHop = nil
    }

    private mutating func advanceUprightHop(_ hop: UprightHop, shape: PetCollisionShape,
                                            scale: Double, arena: CGRect) {
        var hop = hop
        hop.elapsed += Self.timeStep
        let timeFromApex = hop.elapsed - hop.ascentTime
        let turnTime = hop.ascentTime * 0.92
        let progress = min(1, hop.elapsed / turnTime)
        let ease = progress * progress * (3 - 2 * progress)
        angle = hop.initialAngle * (1 - ease)
        angularVelocity = -hop.initialAngle * 6 * progress * (1 - progress) / turnTime
        let vertices = shape.vertices.map { physicsRotated($0 * scale, by: angle) }
        let xs = vertices.map(\.x), ys = vertices.map(\.y)
        let left = arena.minX - xs.min()!, right = arena.maxX - xs.max()!
        let floor = max(arena.minY - ys.min()!, hop.protectedFloor ?? -.infinity)
        let ceiling = min(arena.maxY - ys.max()!, hop.protectedCeiling ?? .infinity)
        let y = hop.launch.y + hop.rise - hop.gravity * timeFromApex * timeFromApex / 2
        let x = max(left, min(right, hop.launch.x))
        center = .init(x, max(floor, min(ceiling, y)))
        velocity = .init(0, -hop.gravity * timeFromApex)
        if timeFromApex >= 0, y <= floor {
            velocity = .zero
            angularVelocity = 0
            restingTime = 0.35
            isStandingUpright = true
            uprightHop = nil
        } else {
            uprightHop = hop
        }
    }

    private struct Contact {
        let arm: PhysicsVector
        let normal: PhysicsVector
        let bounce: Double
        let isFloor: Bool
        var normalImpulse = 0.0
        var frictionImpulse = 0.0
    }

    mutating func step(shape: PetCollisionShape, scale: Double, arena: CGRect,
                       parameters: PetPhysicsParameters, target: PhysicsVector?,
                       targetVelocity: PhysicsVector = .zero) {
        impact = nil
        if let uprightHop, target == nil {
            advanceUprightHop(uprightHop, shape: shape, scale: scale, arena: arena)
            return
        }
        cancelUprightHop()
        guard !asleep || target != nil else { return }
        let dt = Self.timeStep
        let inverseInertia = 1 / (shape.inertia * scale * scale)
        velocity.y -= parameters.gravity * dt
        if let grab, let target {
            let arm = physicsRotated(grab, by: angle)
            // Viscous torque at the mouse joint. The body can still swing under gravity.
            angularVelocity *= exp(-parameters.gripDamping * dt)
            let error = target - center - arm
            let stiffness = 2600.0, damping = 85.0
            let softness = 1 / (dt * (damping + stiffness * dt))
            let bias = error * (stiffness / (damping + stiffness * dt))
            drivePoint(arm, toward: targetVelocity + bias, inverseInertia: inverseInertia, softness: softness)
        }

        center += velocity * dt
        angle = (angle + angularVelocity * dt).truncatingRemainder(dividingBy: 2 * .pi)

        let c = cos(angle) * scale, s = sin(angle) * scale
        let vertices = shape.vertices.map { PhysicsVector(c * $0.x - s * $0.y, s * $0.x + c * $0.y) }
        let walls: [(normal: PhysicsVector, offset: Double, floor: Bool)] = [
            (.init(1, 0), arena.minX, false), (.init(-1, 0), -arena.maxX, false),
            (.init(0, 1), arena.minY, true), (.init(0, -1), -arena.maxY, false),
        ]
        let previousWalls = touchingWalls
        touchingWalls = 0
        var contacts: [Contact] = []
        for (index, wall) in walls.enumerated() {
            let normal = wall.normal
            guard let extreme = vertices.min(by: { physicsDot($0, normal) < physicsDot($1, normal) }) else { continue }
            let support = physicsDot(extreme, normal)
            let penetration = wall.offset - physicsDot(center, normal) - support
            guard penetration >= -0.15 else { continue }
            let wallBit = UInt8(1) << index
            let alreadyTouching = previousWalls & wallBit != 0
            if penetration >= 0 || alreadyTouching { touchingWalls |= wallBit }
            if penetration > 0 { center += normal * penetration }
            let tangent = PhysicsVector(-normal.y, normal.x)
            // Only near-coplanar points can share a supporting load.
            let adjacent = vertices.filter { physicsDot($0, normal) - support < 1e-7 * scale }
            let first = adjacent.min { physicsDot($0, tangent) < physicsDot($1, tangent) } ?? extreme
            let last = adjacent.max { physicsDot($0, tangent) < physicsDot($1, tangent) } ?? extreme
            let arms: [PhysicsVector]
            if wall.floor, physicsDot(velocity, velocity) < 20 * 20, abs(angularVelocity) < 1.2,
               let face = shape.floorSupport(near: angle) {
                // Use both ends only for a proven supporting face within the alignment tolerance.
                arms = [vertices[face.firstVertex], vertices[face.lastVertex]]
            } else {
                arms = abs(physicsDot(last - first, tangent)) > 0.1 * scale ? [first, last] : [extreme]
            }
            for arm in arms {
                let normalSpeed = physicsDot(velocityAt(arm), normal)
                let closingSpeed = -normalSpeed
                let bounce = !alreadyTouching && closingSpeed > 45 ? closingSpeed * parameters.restitution : 0
                if !alreadyTouching, penetration >= 0, closingSpeed > 65, closingSpeed > (impact?.speed ?? 0) {
                    impact = PetPhysicsImpact(arm: arm, normal: normal, speed: closingSpeed,
                                              restitution: parameters.restitution)
                }
                contacts.append(Contact(arm: arm, normal: normal, bounce: bounce, isFloor: wall.floor))
            }
        }

        // Resolve both ends of a supporting edge and both walls of a corner together.
        for _ in 0..<8 {
            for i in contacts.indices {
                var contact = contacts[i]
                let tangent = PhysicsVector(-contact.normal.y, contact.normal.x)
                let normalMass = cross(contact.arm, contact.normal)
                let normalSpeed = physicsDot(velocityAt(contact.arm), contact.normal)
                let correction = (contact.bounce - normalSpeed) / (1 + normalMass * normalMass * inverseInertia)
                let normalImpulse = max(0, contact.normalImpulse + correction)
                apply(contact.normal * (normalImpulse - contact.normalImpulse), at: contact.arm, inverseInertia: inverseInertia)
                contact.normalImpulse = normalImpulse

                let friction = contact.isFloor ? parameters.friction : 0.15
                let limit = friction * normalImpulse
                let tangentMass = cross(contact.arm, tangent)
                let slip = physicsDot(velocityAt(contact.arm), tangent)
                let frictionImpulse = min(limit, max(-limit, contact.frictionImpulse - slip / (1 + tangentMass * tangentMass * inverseInertia)))
                apply(tangent * (frictionImpulse - contact.frictionImpulse), at: contact.arm, inverseInertia: inverseInertia)
                contact.frictionImpulse = frictionImpulse
                contacts[i] = contact
            }
        }
        let floorImpulse = contacts.filter(\.isFloor).reduce(0) { $0 + $1.normalImpulse }
        // Viscous rolling resistance loses energy while rotating without propping up a tilted body.
        angularVelocity *= exp(-parameters.rollingResistance * floorImpulse / (shape.radius * scale))

        let nearlyStill = physicsDot(velocity, velocity) < 3 * 3 && abs(angularVelocity) < 0.09
        if target == nil && nearlyStill {
            if parameters.gravity == 0 {
                settle()
                return
            }
            // A real corner can share the load with a wall. Count it only when the wall carries force.
            if floorImpulse > 0 && contacts.contains(where: {
                $0.normal.x != 0 && $0.normalImpulse > 0.02 * floorImpulse
            }) {
                settle()
                return
            }
            if floorImpulse > 0, let support = shape.floorSupport(near: angle) {
                let span = shape.vertices.map { physicsRotated($0 * scale, by: support.angle).x }
                if center.x + span.min()! >= arena.minX, center.x + span.max()! <= arena.maxX {
                    // Correct only the sub-degree contact jitter of a genuinely supporting face.
                    angle = support.angle
                    center.y = arena.minY + support.height * scale
                    settle()
                    return
                }
            }
        }
        wake()
    }

    mutating func release(at pointVelocity: PhysicsVector, shape: PetCollisionShape, scale: Double) {
        guard let grab else { return }
        let arm = physicsRotated(grab, by: angle)
        drivePoint(arm, toward: pointVelocity, inverseInertia: 1 / (shape.inertia * scale * scale), softness: 0)
        self.grab = nil
        wake()
    }

    private mutating func settle() {
        restingTime += Self.timeStep
        if asleep {
            velocity = .zero
            angularVelocity = 0
        }
    }

    private mutating func drivePoint(_ arm: PhysicsVector, toward speed: PhysicsVector,
                                     inverseInertia: Double, softness: Double) {
        let axial = PhysicsVector(-arm.y, arm.x)
        let xx = 1 + softness + axial.x * axial.x * inverseInertia
        let yy = 1 + softness + axial.y * axial.y * inverseInertia
        let xy = axial.x * axial.y * inverseInertia
        let rhs = speed - velocityAt(arm)
        let impulse = PhysicsVector(yy * rhs.x - xy * rhs.y, xx * rhs.y - xy * rhs.x) / (xx * yy - xy * xy)
        apply(impulse, at: arm, inverseInertia: inverseInertia)
    }

    private func velocityAt(_ arm: PhysicsVector) -> PhysicsVector {
        velocity + PhysicsVector(-arm.y, arm.x) * angularVelocity
    }

    private mutating func apply(_ impulse: PhysicsVector, at arm: PhysicsVector, inverseInertia: Double) {
        velocity += impulse
        angularVelocity += cross(arm, impulse) * inverseInertia
    }
}

struct PetTrackpadDrag {
    enum ReleaseSource: String {
        case touchEnded = "touchesEnded"
        case trackpadContacts
        case mouseUp
    }

    struct Trace {
        let started: Double
        var touchGeneratedMouseEvent: Bool
        var maxFingers: Int
        var cancelled = false
        var lastMouseDrag: Double?
        var touchEnded: Double?
        var hardwareLift: Double?
        var mouseUp: Double?
        var releaseSource: ReleaseSource?
    }

    private var fingers = 0
    private var trace: Trace?
    private(set) var latestRelease: Trace?

    mutating func begin(at time: Double, fromTouch: Bool) {
        trace = Trace(started: time, touchGeneratedMouseEvent: fromTouch, maxFingers: fingers)
    }

    mutating func moved(at time: Double, fromTouch: Bool) {
        guard var trace, trace.releaseSource == nil, time >= trace.started else { return }
        trace.touchGeneratedMouseEvent = trace.touchGeneratedMouseEvent || fromTouch
        trace.lastMouseDrag = time
        self.trace = trace
    }

    mutating func contacts(_ count: Int, ended: Bool, at time: Double) -> Bool {
        let previousCount = fingers
        fingers = count
        guard var trace, time >= trace.started, !trace.cancelled else { return false }
        if trace.releaseSource == nil {
            trace.maxFingers = max(trace.maxFingers, count)
        } else if previousCount == 0, count > 0, trace.touchEnded == nil {
            // After mouse-up, a new contact sequence cannot account for the previous release.
            trace.cancelled = true
        }
        let lifted = ended && previousCount > 0 && count == 0 && trace.maxFingers >= 3
            && !trace.cancelled && trace.touchEnded == nil && time - (trace.mouseUp ?? time) < 1
        if lifted { trace.touchEnded = time }
        self.trace = trace
        if trace.releaseSource != nil { latestRelease = trace }
        return lifted && trace.touchGeneratedMouseEvent && trace.releaseSource == nil
    }

    mutating func hardwareLift(at time: Double) -> Bool {
        guard var trace, trace.touchGeneratedMouseEvent, time >= trace.started,
              trace.releaseSource == nil, trace.hardwareLift == nil else { return false }
        trace.hardwareLift = time
        self.trace = trace
        return true
    }

    mutating func cancelContacts(at time: Double) {
        fingers = 0
        if let trace, trace.touchEnded == nil, time >= trace.started { self.trace?.cancelled = true }
    }

    mutating func released(_ source: ReleaseSource) {
        guard var trace, trace.releaseSource == nil else { return }
        trace.releaseSource = source
        self.trace = trace
        latestRelease = trace
    }

    // A synthetic mouse-up can follow a touch release. It measures the gap without throwing again.
    mutating func receivedMouseUp(at time: Double) -> Bool {
        guard var trace, time >= trace.started, trace.mouseUp == nil else { return false }
        trace.mouseUp = time
        self.trace = trace
        if trace.releaseSource != nil { latestRelease = trace }
        return trace.releaseSource == .touchEnded || trace.releaseSource == .trackpadContacts
    }
}

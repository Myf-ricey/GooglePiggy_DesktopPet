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
    var compliantContacts = true
    var contactSoftness = 0.5
}

struct PetBodyCollider {
    let shape: PetCollisionShape
    let scale: Double
    let mass: Double
}

enum PetFamilyGravity {
    static let pigletScale = 0.48
    static let pigletMass = 0.45 * pigletScale * pigletScale

    // Normalize the attraction by display height and the configured screen gravity.
    static func acceleration(toward offset: PhysicsVector, screenHeight: Double, gravity: Double) -> PhysicsVector {
        let distance = hypot(offset.x, offset.y)
        guard distance > 0.001, screenHeight > 0 else { return .zero }
        let reach = screenHeight / 3
        let softening = reach * 0.28
        let strength = min(2.1, 1.16 * (reach * reach + softening * softening)
            / (distance * distance + softening * softening))
        return offset * (strength * gravity / distance)
    }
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
    var softness = 0.5

    // Brief normal compression; the drawing transform adds a smaller transverse stretch.
    func compression(at age: Double) -> Double {
        guard (0..<0.14).contains(age) else { return 0 }
        // Calibrate to 20% at e = 0.55. A softer collision can still visibly compress.
        let peak = (0.20 + 0.16 * (restitution - 0.55)) * (0.68 + 0.64 * softness)
        let strength = peak * min(1, speed * 0.000215 / 0.15)
        if age < 0.018 { return strength * (0.78 + 0.22 * age / 0.018) }
        let remaining = min(1, (0.14 - age) / 0.122)
        return strength * remaining * remaining
    }
}

struct PetAutoRightingSettings {
    static let secondRange = 0...999
    var enabled = false
    var waitSeconds = 600
    var variationSeconds = 0

    var delayRange: ClosedRange<Double> {
        let lower = max(0, waitSeconds - variationSeconds)
        let upper = min(Self.secondRange.upperBound, waitSeconds + variationSeconds)
        return Double(lower)...Double(upper)
    }
}

struct PetAutoRightingClock {
    private var deadline: Double?

    mutating func update(at now: Double, settings: PetAutoRightingSettings, settled: Bool,
                         canStart: Bool, chooseDelay: (ClosedRange<Double>) -> Double = { Double.random(in: $0) }) -> Bool {
        guard settings.enabled, settled else {
            deadline = nil
            return false
        }
        let due = deadline ?? (now + chooseDelay(settings.delayRange))
        deadline = due
        guard canStart, now >= due else { return false }
        deadline = nil
        return true
    }
}

// The same spring and friction law is used for a screen edge or two moving bodies.
private struct PetCompliantContact {
    static let minimumImpactSpeed = 65.0
    let stiffness: Double
    let damping: Double
    let travel: Double
    let durationLimit: Double
    let restitution: Double
    private var elapsed = 0.0
    private var compressed = false

    init(speed: Double, normalMobility: Double, radius: Double, restitution: Double, softness: Double) {
        let flexibility = pow(2, (softness - 0.5) * 1.5)
        travel = max(1, radius * 0.25 * flexibility)
        durationLimit = 0.16 * flexibility
        let frequency = min(112, max(44 / flexibility, speed / travel * 1.18))
        let logBounce = -log(max(0.025, restitution))
        let dampingRatio = logBounce / hypot(.pi, logBounce)
        stiffness = frequency * frequency / normalMobility
        damping = 2 * dampingRatio * frequency / normalMobility
        self.restitution = restitution
    }

    mutating func impulse(depth: Double, normalSpeed: Double, slip: Double,
                          normalMobility: Double, tangentMobility: Double, crossMobility: Double,
                          friction: Double) -> (normal: Double, tangent: Double)? {
        elapsed += PetRigidBody.timeStep
        guard depth > 0, elapsed < durationLimit, depth <= travel * 1.7 else { return nil }
        if normalSpeed >= 0 { compressed = true }
        if compressed, restitution == 0 { return nil }

        let load = max(0, stiffness * depth - damping * normalSpeed)
        let normal = load * PetRigidBody.timeStep
        let limit = friction * normal
        // The normal load builds during compression. Use the slip halfway through
        // this impulse so tangential work is dissipative even when rotation changes.
        let meanSlip = slip + normal * crossMobility / 2
        let tangent = max(-limit, min(limit, -meanSlip / tangentMobility))
        if restitution == 0 {
            let response = normal * normalMobility + tangent * crossMobility
            if response > -normalSpeed {
                let fraction = max(0, -normalSpeed) / response
                return (normal * fraction, tangent * fraction)
            }
        }
        return (normal, tangent)
    }
}

private func contactSection(_ points: [PhysicsVector], normal: PhysicsVector,
                            tangent: PhysicsVector, plane: Double) -> ClosedRange<Double>? {
    var lower = Double.infinity, upper = -Double.infinity
    for i in points.indices {
        let a = points[i], b = points[(i + 1) % points.count]
        let u = physicsDot(a, normal) - plane, v = physicsDot(b, normal) - plane
        guard (u < 0 && v >= 0) || (v < 0 && u >= 0) else { continue }
        let crossing = a + (b - a) * (u / (u - v))
        let x = physicsDot(crossing, tangent)
        lower = min(lower, x)
        upper = max(upper, x)
    }
    return lower <= upper ? lower...upper : nil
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
    private var compliantWalls: [Int: PetCompliantContact] = [:]
    private let contactIdentity = UUID()
    private var contactStep = 0
    private var compliantPairs: [UUID: (step: Int, contact: PetCompliantContact)] = [:]
    private var uprightHop: UprightHop?
    private(set) var isStandingUpright = false
    var isHoppingUpright: Bool { uprightHop != nil }
    var canHopUpright: Bool {
        !isHoppingUpright && compliantWalls.isEmpty && compliantPairs.isEmpty
            && physicsDot(velocity, velocity) <= 12 * 12 && abs(angularVelocity) <= 0.16
    }
    var asleep: Bool { restingTime >= 0.35 }
    var canAutoRight: Bool {
        asleep && grab == nil && canHopUpright && abs(angle.remainder(dividingBy: 2 * .pi)) > .pi / 180
    }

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
        compliantWalls.removeAll()
        compliantPairs.removeAll()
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
                       targetVelocity: PhysicsVector = .zero, attraction: PhysicsVector = .zero) {
        impact = nil
        contactStep &+= 1
        if !compliantPairs.isEmpty {
            compliantPairs = compliantPairs.filter { $0.value.step == contactStep - 1 }
        }
        if let uprightHop, target == nil {
            advanceUprightHop(uprightHop, shape: shape, scale: scale, arena: arena)
            return
        }
        cancelUprightHop()
        let acceleration = attraction - PhysicsVector(0, parameters.gravity)
        if asleep, target == nil {
            let floorLoad = max(0, -acceleration.y)
            guard acceleration.y > 0.01 || abs(acceleration.x) > max(0.01, floorLoad * parameters.friction) else { return }
            wake()
        }
        let dt = Self.timeStep
        let inverseInertia = 1 / (shape.inertia * scale * scale)
        velocity += acceleration * dt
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
            if penetration <= 0 { compliantWalls.removeValue(forKey: index) }
            guard penetration >= -0.15 else { continue }
            let wallBit = UInt8(1) << index
            let alreadyTouching = previousWalls & wallBit != 0
            if penetration >= 0 || alreadyTouching { touchingWalls |= wallBit }
            let tangent = PhysicsVector(-normal.y, normal.x)
            let friction = parameters.friction
            let closingSpeed = -physicsDot(velocityAt(extreme), normal)
            if penetration > 0, target == nil, parameters.compliantContacts {
                if !alreadyTouching, closingSpeed > PetCompliantContact.minimumImpactSpeed {
                    let lever = cross(extreme, normal)
                    compliantWalls[index] = PetCompliantContact(speed: closingSpeed,
                        normalMobility: 1 + lever * lever * inverseInertia, radius: shape.radius * scale,
                        restitution: parameters.restitution, softness: parameters.contactSoftness)
                    recordImpact(arm: extreme, normal: normal, speed: closingSpeed,
                                 restitution: parameters.restitution, parameters: parameters)
                }
                if var material = compliantWalls[index] {
                    let plane = wall.offset - physicsDot(center, normal)
                    let patch = contactSection(vertices, normal: normal, tangent: tangent, plane: plane)
                    let lateral = patch.map { ($0.lowerBound + $0.upperBound) / 2 } ?? physicsDot(extreme, tangent)
                    let arm = normal * plane + tangent * lateral
                    let v = velocityAt(arm)
                    let n = cross(arm, normal), t = cross(arm, tangent)
                    if let impulse = material.impulse(depth: penetration, normalSpeed: physicsDot(v, normal),
                        slip: physicsDot(v, tangent), normalMobility: 1 + n * n * inverseInertia,
                        tangentMobility: 1 + t * t * inverseInertia, crossMobility: n * t * inverseInertia,
                        friction: friction) {
                        apply(normal * impulse.normal + tangent * impulse.tangent, at: arm, inverseInertia: inverseInertia)
                        compliantWalls[index] = material
                        continue
                    }
                    compliantWalls.removeValue(forKey: index)
                }
            } else {
                compliantWalls.removeValue(forKey: index)
            }
            if penetration > 0 { center += normal * penetration }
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
                if !alreadyTouching, penetration >= 0 {
                    recordImpact(arm: arm, normal: normal, speed: closingSpeed, restitution: parameters.restitution, parameters: parameters)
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

                let limit = parameters.friction * normalImpulse
                let tangentMass = cross(contact.arm, tangent)
                let slip = physicsDot(velocityAt(contact.arm), tangent)
                let frictionImpulse = min(limit, max(-limit, contact.frictionImpulse - slip / (1 + tangentMass * tangentMass * inverseInertia)))
                apply(tangent * (frictionImpulse - contact.frictionImpulse), at: contact.arm, inverseInertia: inverseInertia)
                contact.frictionImpulse = frictionImpulse
                contacts[i] = contact
            }
        }
        let floorImpulse = contacts.filter(\.isFloor).reduce(0) { $0 + $1.normalImpulse }
        // Rolling resistance acts on sustained floor contact. A compliant impact
        // already loses energy through its spring damping and tangential slip.
        angularVelocity *= exp(-parameters.rollingResistance * floorImpulse / (shape.radius * scale))

        let nearlyStill = physicsDot(velocity, velocity) < 3 * 3 && abs(angularVelocity) < 0.09
        if target == nil && nearlyStill && compliantWalls.isEmpty {
            if physicsDot(acceleration, acceleration) < 0.0001 {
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
                let loadOffset = support.height * scale * acceleration.x / max(0.01, -acceleration.y)
                let first = physicsRotated(shape.vertices[support.firstVertex] * scale, by: support.angle).x
                let last = physicsRotated(shape.vertices[support.lastVertex] * scale, by: support.angle).x
                if acceleration.y < 0, (min(first, last)...max(first, last)).contains(loadOffset),
                   center.x + span.min()! >= arena.minX, center.x + span.max()! <= arena.maxX {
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

    private mutating func recordImpact(arm: PhysicsVector, normal: PhysicsVector, speed: Double,
                                       restitution: Double, parameters: PetPhysicsParameters) {
        guard parameters.compliantContacts, speed > PetCompliantContact.minimumImpactSpeed,
              speed > (impact?.speed ?? 0) else { return }
        impact = PetPhysicsImpact(arm: arm, normal: normal, speed: speed, restitution: restitution,
                                  softness: parameters.contactSoftness)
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

    /// One convex contact per pair after the per-body wall pass.
    @discardableResult
    mutating func collide(with other: inout PetRigidBody, collider: PetBodyCollider,
                          otherCollider: PetBodyCollider, parameters: PetPhysicsParameters) -> Bool {
        let contactID = other.contactIdentity
        let separation = other.center - center
        let radius = collider.shape.radius * collider.scale + otherCollider.shape.radius * otherCollider.scale
        guard physicsDot(separation, separation) < radius * radius else {
            compliantPairs.removeValue(forKey: contactID)
            return false
        }
        let a = collider.shape.vertices.map { center + physicsRotated($0 * collider.scale, by: angle) }
        let b = otherCollider.shape.vertices.map { other.center + physicsRotated($0 * otherCollider.scale, by: other.angle) }

        func span(_ points: [PhysicsVector], along axis: PhysicsVector) -> ClosedRange<Double> {
            var low = physicsDot(points[0], axis), high = low
            for point in points.dropFirst() {
                let projection = physicsDot(point, axis)
                low = min(low, projection)
                high = max(high, projection)
            }
            return low...high
        }

        var normal = PhysicsVector.zero
        var depth = Double.infinity
        for points in [a, b] {
            for i in points.indices {
                let edge = points[(i + 1) % points.count] - points[i]
                let length = hypot(edge.x, edge.y)
                guard length > 0.001 else { continue }
                let axis = PhysicsVector(-edge.y, edge.x) / length
                let first = span(a, along: axis), second = span(b, along: axis)
                let forward = first.upperBound - second.lowerBound
                let backward = second.upperBound - first.lowerBound
                let overlap = min(forward, backward)
                guard overlap > 0 else {
                    compliantPairs.removeValue(forKey: contactID)
                    return false
                }
                if overlap < depth {
                    depth = overlap
                    normal = forward < backward ? axis : -axis
                }
            }
        }
        guard depth.isFinite else { return false }

        let tangent = PhysicsVector(-normal.y, normal.x)
        let faceA = span(a, along: normal).upperBound
        let faceB = span(b, along: normal).lowerBound
        let supportingA = a.filter { faceA - physicsDot($0, normal) < 0.7 }
        let supportingB = b.filter { physicsDot($0, normal) - faceB < 0.7 }
        let pa = span(supportingA, along: tangent), pb = span(supportingB, along: tangent)
        let lateral = (max(pa.lowerBound, pb.lowerBound) + min(pa.upperBound, pb.upperBound)) / 2
        let point = normal * ((faceA + faceB) / 2) + tangent * lateral
        let invMass = isHoppingUpright ? 0 : 1 / collider.mass
        let otherInvMass = other.isHoppingUpright ? 0 : 1 / otherCollider.mass
        let totalInvMass = invMass + otherInvMass
        guard totalInvMass > 0 else { return true }
        let inertia = invMass / (collider.shape.inertia * collider.scale * collider.scale)
        let otherInertia = otherInvMass / (otherCollider.shape.inertia * otherCollider.scale * otherCollider.scale)

        var arm = point - center, otherArm = point - other.center
        var relative = other.velocityAt(otherArm) - velocityAt(arm)
        let speed = -physicsDot(relative, normal)
        let wasCompliant = compliantPairs[contactID] != nil
        let canCompress = parameters.compliantContacts && !isHoppingUpright && !other.isHoppingUpright && grab == nil && other.grab == nil
        if !wasCompliant, speed > PetCompliantContact.minimumImpactSpeed, canCompress {
            let n = cross(arm, normal), otherN = cross(otherArm, normal)
            let normalMobility = totalInvMass + n * n * inertia + otherN * otherN * otherInertia
            let radius = min(collider.shape.radius * collider.scale, otherCollider.shape.radius * otherCollider.scale)
            compliantPairs[contactID] = (contactStep, PetCompliantContact(speed: speed, normalMobility: normalMobility,
                radius: radius, restitution: parameters.restitution, softness: parameters.contactSoftness))
            recordImpact(arm: arm, normal: -normal, speed: speed, restitution: parameters.restitution, parameters: parameters)
            other.recordImpact(arm: otherArm, normal: normal, speed: speed, restitution: parameters.restitution, parameters: parameters)
        }

        if var material = compliantPairs[contactID]?.contact, canCompress {
            let plane = (faceA + faceB) / 2
            if let first = contactSection(a, normal: normal, tangent: tangent, plane: plane),
               let second = contactSection(b, normal: normal, tangent: tangent, plane: plane) {
                let patch = (max(first.lowerBound, second.lowerBound) + min(first.upperBound, second.upperBound)) / 2
                let pressure = normal * plane + tangent * patch
                arm = pressure - center
                otherArm = pressure - other.center
                relative = other.velocityAt(otherArm) - velocityAt(arm)
            }
            let n = cross(arm, normal), otherN = cross(otherArm, normal)
            let t = cross(arm, tangent), otherT = cross(otherArm, tangent)
            if let impulse = material.impulse(depth: depth, normalSpeed: physicsDot(relative, normal),
                slip: physicsDot(relative, tangent), normalMobility: totalInvMass + n * n * inertia + otherN * otherN * otherInertia,
                tangentMobility: totalInvMass + t * t * inertia + otherT * otherT * otherInertia,
                crossMobility: n * t * inertia + otherN * otherT * otherInertia, friction: parameters.friction) {
                compliantPairs[contactID] = (contactStep, material)
                applyPairImpulse(normal * impulse.normal + tangent * impulse.tangent, arm: arm, otherArm: otherArm,
                                 mass: invMass, otherMass: otherInvMass, inertia: inertia, otherInertia: otherInertia,
                                 other: &other)
                return true
            }
            compliantPairs.removeValue(forKey: contactID)
        } else {
            compliantPairs.removeValue(forKey: contactID)
        }

        let correction = normal * (0.7 * max(0, depth - 0.15) / totalInvMass)
        center -= correction * invMass
        other.center += correction * otherInvMass

        let n = cross(arm, normal), otherN = cross(otherArm, normal)
        let t = cross(arm, tangent), otherT = cross(otherArm, tangent)
        let normalMobility = totalInvMass + n * n * inertia + otherN * otherN * otherInertia
        let tangentMobility = totalInvMass + t * t * inertia + otherT * otherT * otherInertia
        let crossMobility = n * t * inertia + otherN * otherT * otherInertia
        let restitution = !wasCompliant && speed > 45 ? parameters.restitution : 0
        if !wasCompliant {
            recordImpact(arm: arm, normal: -normal, speed: speed, restitution: restitution, parameters: parameters)
            other.recordImpact(arm: otherArm, normal: normal, speed: speed, restitution: restitution, parameters: parameters)
        }
        let normalImpulse = max(0, -(1 + restitution) * physicsDot(relative, normal) / normalMobility)
        let limit = parameters.friction * normalImpulse
        let tangentImpulse = max(-limit, min(limit, -(physicsDot(relative, tangent) + normalImpulse * crossMobility) / tangentMobility))
        applyPairImpulse(normal * normalImpulse + tangent * tangentImpulse, arm: arm, otherArm: otherArm,
                         mass: invMass, otherMass: otherInvMass, inertia: inertia, otherInertia: otherInertia, other: &other)
        return true
    }

    private mutating func applyPairImpulse(_ impulse: PhysicsVector, arm: PhysicsVector, otherArm: PhysicsVector,
                                           mass: Double, otherMass: Double, inertia: Double, otherInertia: Double,
                                           other: inout PetRigidBody) {
        velocity -= impulse * mass
        other.velocity += impulse * otherMass
        angularVelocity -= cross(arm, impulse) * inertia
        other.angularVelocity += cross(otherArm, impulse) * otherInertia
        if mass > 0, physicsDot(velocity, velocity) > 9 || abs(angularVelocity) > 0.09 { wake() }
        if otherMass > 0, physicsDot(other.velocity, other.velocity) > 9 || abs(other.angularVelocity) > 0.09 { other.wake() }
    }

    mutating func cancelEdgeCompression(at visibleCenter: PhysicsVector? = nil) {
        guard !compliantWalls.isEmpty else { return }
        if let visibleCenter { center = visibleCenter }
        compliantWalls.removeAll()
        touchingWalls = 0
    }

    func displayedCenter(collider: PetBodyCollider, in arena: CGRect) -> PhysicsVector {
        guard !compliantWalls.isEmpty else { return center }
        return confinedCenter(collider: collider, in: arena)
    }

    private func confinedCenter(collider: PetBodyCollider, in arena: CGRect) -> PhysicsVector {
        let points = collider.shape.vertices.map { physicsRotated($0 * collider.scale, by: angle) }
        let x = max(arena.minX - points.map(\.x).min()!, min(arena.maxX - points.map(\.x).max()!, center.x))
        let y = max(arena.minY - points.map(\.y).min()!, min(arena.maxY - points.map(\.y).max()!, center.y))
        return .init(x, y)
    }

    mutating func confine(collider: PetBodyCollider, to arena: CGRect) {
        let position = confinedCenter(collider: collider, in: arena)
        if compliantWalls[0] == nil && compliantWalls[1] == nil { center.x = position.x }
        if compliantWalls[2] == nil && compliantWalls[3] == nil { center.y = position.y }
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

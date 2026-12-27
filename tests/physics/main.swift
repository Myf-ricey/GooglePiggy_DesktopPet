import CoreGraphics
import Foundation

func require(_ condition: @autoclosure () -> Bool, _ message: String) {
    guard condition() else { fatalError(message) }
}

let url = URL(fileURLWithPath: CommandLine.arguments[1])
let outlines = try JSONDecoder().decode([String: PetCollisionOutline].self, from: Data(contentsOf: url))
let shape = PetCollisionShape(outline: outlines["upright"]!)!
let mirror = PetCollisionShape(outline: outlines["crouched"]!, mirrored: true)!
let crouched = PetCollisionShape(outline: outlines["crouched"]!)!
require(abs(mirror.pivot.x + crouched.pivot.x - 820) < 0.0001, "Mirroring changes the pivot with the artwork")
require(abs(mirror.inertia - crouched.inertia) < 0.0001, "Mirroring preserves inertia")
require(shape.contains(.zero, scale: 1) && !shape.contains(.init(200, 0), scale: 1), "Grab follows the collision contour")

let arena = CGRect(x: 0, y: 0, width: 1400, height: 900)
let parameters = PetPhysicsParameters()
var noGravity = parameters
noGravity.gravity = 0

func heldDrag(grab: PhysicsVector) -> PetRigidBody {
    var body = PetRigidBody(center: .init(500, 500))
    body.grab = grab
    for i in 1...30 {
        let cursor = PhysicsVector(500 + Double(i) * 4, 500) + grab
        body.step(shape: shape, scale: 1, arena: arena, parameters: noGravity, target: cursor)
    }
    body.grab = nil
    return body
}

let centerDrag = heldDrag(grab: .zero)
var offsetDrag = heldDrag(grab: .init(0, 48))
require(abs(centerDrag.angularVelocity) < 0.0001, "Central force should produce no torque")
require(offsetDrag.angularVelocity < -0.5, "Off-center horizontal force should produce clockwise torque")
let releasedAngle = offsetDrag.angle, releasedSpin = offsetDrag.angularVelocity
offsetDrag.step(shape: shape, scale: 1, arena: arena, parameters: noGravity, target: nil)
require(offsetDrag.angle < releasedAngle && offsetDrag.angularVelocity == releasedSpin, "Release preserves angular momentum")
var stoppedMouse = heldDrag(grab: .init(0, 48))
stoppedMouse.center = .init(500, 500)
stoppedMouse.grab = .init(0, 48)
for _ in 0..<360 {
    stoppedMouse.step(shape: shape, scale: 1, arena: arena, parameters: noGravity, target: .init(550, 548))
}
let stoppedAnchor = stoppedMouse.center + physicsRotated(stoppedMouse.grab!, by: stoppedMouse.angle)
require(hypot(stoppedAnchor.x - 550, stoppedAnchor.y - 548) < 3, "The actual grab point remains near a stationary cursor")

var wall = PetRigidBody(center: .init(1300, 450))
wall.angle = 0.4
wall.velocity = .init(1100, 0)
for _ in 0..<26 { wall.step(shape: shape, scale: 1, arena: arena, parameters: noGravity, target: nil) }
require(wall.velocity.x < -100, "A wall contact must rebound")
require(abs(wall.angularVelocity) > 0.2, "Offset wall contact should impart spin")

// Re-create the three supplied screenshots using their measured clockwise inclinations.
let normalStance = -16.5 * Double.pi / 180
for tilt in [-16.5, -24.5, -45.5] {
    var body = PetRigidBody(center: .init(700, 0))
    body.angle = tilt * .pi / 180
    body.center.y = -shape.vertices.map { physicsRotated($0, by: body.angle).y }.min()!
    for _ in 0..<1080 {
        body.step(shape: shape, scale: 1, arena: arena, parameters: parameters, target: nil)
    }
    require(body.asleep && abs(PetCollisionShape.angleDifference(body.angle, normalStance)) < 0.018,
            "Tilt of \(tilt)° should settle on the same feet, got \(body.angle * 180 / .pi)°")
}

var motion = PetPointerMotion()
motion.record(.init(100, 200), at: 20.000)
motion.record(.init(116, 200), at: 20.008)
motion.record(.init(132, 200), at: 20.016)
motion.record(.init(132, 200), at: 20.025)
let throwSpeed = motion.velocity(at: 20.025)
require(throwSpeed.x > 1700, "A release queued just after the last move retains flick speed")
require(motion.velocity(at: 20.003) == .zero, "A lift never incorporates later mouse events")
require(motion.velocity(at: 20.105) == .zero, "A deliberate stop before release has no throw speed")
var flick = PetRigidBody(center: .init(500, 500))
flick.grab = .init(0, 45)
flick.release(at: throwSpeed, shape: shape, scale: 1)
require(flick.velocity.x > 800 && flick.angularVelocity < -5, "A fast release retains momentum even with no timer tick")

var suspended = PetRigidBody(center: .init(750, 420))
suspended.grab = .init(-40, 40)
let anchor = suspended.center + suspended.grab!
for _ in 0..<720 {
    suspended.step(shape: shape, scale: 1, arena: arena, parameters: parameters, target: anchor)
}
require(abs(suspended.angularVelocity) < 0.15, "Grip damping should settle a hanging swing")
var lifted = PetRigidBody(center: .init(750, 380))
lifted.grab = .init(-47, 4)
let fixedX = lifted.center.x + lifted.grab!.x
var maxLiftAngle = 0.0
for frame in 0..<720 {
    let moving = frame < 40
    let height = 384 + 180 * Double(min(40, frame)) / 40
    lifted.step(shape: shape, scale: 1, arena: arena, parameters: parameters,
                target: .init(fixedX, height), targetVelocity: .init(0, moving ? 810 : 0))
    maxLiftAngle = max(maxLiftAngle, abs(lifted.angle))
}
require(maxLiftAngle < .pi && abs(lifted.angularVelocity) < 0.12,
        "A quick vertical lift with an off-center grip should swing and settle without a full turn")
for (position, velocity, normal) in [
    (PhysicsVector(100, 450), PhysicsVector(-1100, 0), PhysicsVector(1, 0)),
    (PhysicsVector(1300, 450), PhysicsVector(1100, 0), PhysicsVector(-1, 0)),
    (PhysicsVector(700, 110), PhysicsVector(0, -1100), PhysicsVector(0, 1)),
    (PhysicsVector(700, 790), PhysicsVector(0, 1100), PhysicsVector(0, -1)),
] {
    for (restitution, peak) in [(0.0, 0.112), (0.55, 0.20), (1.0, 0.272)] {
        var settings = noGravity
        settings.restitution = restitution
        var body = PetRigidBody(center: position)
        body.velocity = velocity
        var impact: PetPhysicsImpact?
        for _ in 0..<35 {
            body.step(shape: shape, scale: 1, arena: arena, parameters: settings, target: nil)
            if let hit = body.impact { impact = hit; break }
        }
        require(impact?.normal == normal, "Squash follows the contact normal")
        require(abs(impact!.compression(at: 0.018) - peak) < 1e-8,
                "Every screen edge scales its compression with the restitution at impact")
        require(impact!.compression(at: 0) > 0 && impact!.compression(at: 0.15) == 0,
                "Squash starts at impact and recovers quickly")
    }
}
let lightImpact = PetPhysicsImpact(arm: .zero, normal: .init(0, 1), speed: 200, restitution: 0.55)
require(lightImpact.compression(at: 0.018) < 0.10, "Light impact stays below the maximum compression")

var touchDrag = PetTrackpadDrag()
_ = touchDrag.contacts(3, ended: false, at: 10.00)
touchDrag.begin(at: 10.01, fromTouch: false)
touchDrag.moved(at: 10.02, fromTouch: true)
require(!touchDrag.contacts(2, ended: true, at: 10.03), "Lifting one finger keeps the drag")
require(touchDrag.contacts(0, ended: true, at: 10.04), "The final contact releases a three-finger drag")
touchDrag.released(.touchEnded)
require(touchDrag.receivedMouseUp(at: 10.22), "A duplicate mouse-up is consumed")
require(touchDrag.latestRelease?.mouseUp == 10.22 && touchDrag.latestRelease?.touchEnded == 10.04,
        "Both event times remain available after a touch release")

var lateTouch = PetTrackpadDrag()
lateTouch.begin(at: 20.0, fromTouch: true)
_ = lateTouch.contacts(3, ended: false, at: 20.01)
require(!lateTouch.receivedMouseUp(at: 20.10), "Mouse-up remains the fallback if it arrives first")
lateTouch.released(.mouseUp)
require(!lateTouch.contacts(0, ended: true, at: 20.12), "Late touch data does not release again")
require(lateTouch.latestRelease?.releaseSource == .mouseUp && lateTouch.latestRelease?.touchEnded == 20.12,
        "A late touch still measures the event gap")

for (fromTouch, fingerCount, cancelled) in [(false, 3, false), (true, 2, false), (true, 3, true)] {
    var drag = PetTrackpadDrag()
    drag.begin(at: 30, fromTouch: fromTouch)
    _ = drag.contacts(fingerCount, ended: false, at: 30.02)
    if cancelled { drag.cancelContacts(at: 30.03) }
    require(!drag.contacts(0, ended: true, at: 30.04),
            "Physical mouse, two-finger and cancelled sequences keep mouse-up handling")
    require(!drag.receivedMouseUp(at: 30.05), "The mouse-up must reach the normal handler")
}

var hardwareDrag = PetTrackpadDrag()
hardwareDrag.begin(at: 40.00, fromTouch: true)
hardwareDrag.moved(at: 40.02, fromTouch: true)
hardwareDrag.cancelContacts(at: 40.025)
require(hardwareDrag.hardwareLift(at: 40.03), "Device release still works after AppKit cancels its contacts")
hardwareDrag.released(.trackpadContacts)
require(hardwareDrag.receivedMouseUp(at: 40.72), "The delayed system event cannot apply a second throw")
require(hardwareDrag.latestRelease?.hardwareLift == 40.03
        && hardwareDrag.latestRelease?.releaseSource == .trackpadContacts, "Keep device and system timings")
require(!hardwareDrag.hardwareLift(at: 40.74), "One device release per drag")
var opticalMouse = PetTrackpadDrag()
opticalMouse.begin(at: 50, fromTouch: false)
require(!opticalMouse.hardwareLift(at: 50.01), "Unrelated trackpad touches cannot release a mouse drag")

for start in [-2.85, -0.55, 0.60, 2.90, 2 * Double.pi - 0.4] {
    let shortest = start.remainder(dividingBy: 2 * .pi)
    let floor = -shape.vertices.map { physicsRotated($0, by: start).y }.min()!
    var body = PetRigidBody(center: .init(700, floor))
    body.angle = start
    require(body.canHopUpright, "A still pet can hop upright")
    body.startUprightHop(shape: shape, scale: 1, arena: arena, gravity: parameters.gravity)
    var peak = floor
    var previousAngle = abs(shortest)
    var previousY = floor
    var fellUpright = false
    for _ in 0..<180 where body.isHoppingUpright {
        body.step(shape: shape, scale: 1, arena: arena, parameters: parameters, target: nil)
        require(abs(body.angle) <= previousAngle + 1e-8 && body.angle * shortest >= 0,
                "The sprite must turn toward zero along the shorter arc")
        if body.isHoppingUpright && body.center.y < previousY && body.velocity.y < 0 {
            require(body.center.x == 700 && body.velocity.x == 0 && body.angle == 0 && body.angularVelocity == 0,
                    "Descent is vertical with zero angular momentum")
            fellUpright = true
        }
        peak = max(peak, body.center.y)
        previousY = body.center.y
        previousAngle = abs(body.angle)
    }
    require(fellUpright && peak > floor + 10 && peak < floor + 48, "The hop is low and followed by a fall")
    require(body.asleep && !body.isHoppingUpright && body.angle == 0 && body.velocity == .zero,
            "The pet lands and stays upright")
}

var interruptedHop = PetRigidBody(center: .init(700, 68))
interruptedHop.angle = 0.6
interruptedHop.startUprightHop(shape: shape, scale: 1, arena: arena, gravity: 0)
for _ in 0..<10 {
    interruptedHop.step(shape: shape, scale: 1, arena: arena, parameters: parameters, target: nil)
}
interruptedHop.grab = .zero
interruptedHop.step(shape: shape, scale: 1, arena: arena, parameters: parameters,
                    target: interruptedHop.center + .init(15, 15))
require(!interruptedHop.isHoppingUpright && interruptedHop.angle > 0, "Dragging cancels without snapping upright")
require(!interruptedHop.canHopUpright, "A moving pet cannot start a new hop")

let bigCollider = PetBodyCollider(shape: shape, scale: 1, mass: 1)
let smallCollider = PetBodyCollider(shape: shape, scale: PetFamilyGravity.pigletScale, mass: PetFamilyGravity.pigletMass)
let third = arena.height / 3
func upwardAttraction(_ separation: Double) -> PhysicsVector {
    PetFamilyGravity.acceleration(toward: .init(0, separation), screenHeight: arena.height, gravity: parameters.gravity)
}
require(upwardAttraction(third).y > parameters.gravity, "At one third of a screen the parent lifts a piglet")
require(upwardAttraction(third * 1.25).y < parameters.gravity, "Farther away the piglet stays on the ground")
require(upwardAttraction(third * 0.2).y * smallCollider.mass * 3 < parameters.gravity,
        "Three piglets' combined attraction cannot lift the parent against screen gravity")
require(PetFamilyGravity.acceleration(toward: .init(0, 40), screenHeight: arena.height, gravity: 0) == .zero,
        "Zero screen gravity also disables the attraction")

var small = PetRigidBody(center: .init(650, 20))
small.standOnFloor(shape: shape, scale: smallCollider.scale, arena: arena)
for _ in 0..<500 { small.step(shape: shape, scale: smallCollider.scale, arena: arena, parameters: parameters, target: nil) }
require(small.asleep, "A small hull can fall asleep on the same floor")
let floorY = small.center.y
for _ in 0..<36 {
    small.step(shape: shape, scale: smallCollider.scale, arena: arena, parameters: parameters, target: nil,
               attraction: upwardAttraction(third))
}
require(!small.asleep && small.center.y > floorY + 1, "The parent can lift a sleeping piglet without a mouse event")

var big = PetRigidBody(center: .init(700, 460))
var striker = PetRigidBody(center: .init(570, 480))
striker.velocity = .init(680, 0)
let startMomentum = striker.velocity * smallCollider.mass
var struck = false
var pairDeformed = false
for _ in 0..<65 {
    big.step(shape: shape, scale: 1, arena: arena, parameters: noGravity, target: nil)
    striker.step(shape: shape, scale: smallCollider.scale, arena: arena, parameters: noGravity, target: nil)
    if big.collide(with: &striker, collider: bigCollider, otherCollider: smallCollider, parameters: parameters) {
        struck = true
        pairDeformed = pairDeformed || (big.impact != nil && striker.impact != nil)
        require(hypot((big.velocity + striker.velocity * smallCollider.mass - startMomentum).x,
                      (big.velocity + striker.velocity * smallCollider.mass - startMomentum).y) < 1e-8,
                "Each compression step transfers equal and opposite impulses")
    } else if struck {
        break
    }
}
require(struck && pairDeformed, "A fast piglet impact starts compression in both sprites")
require(big.velocity.x > 0 && striker.velocity.x < 400, "A completed contact transfers momentum to the parent")
require(abs(big.angularVelocity) > 0.1 && abs(striker.angularVelocity) > 0.1,
        "An off-center pair collision spins both scaled hulls")

var leftPiglet = PetRigidBody(center: .init(620, 450))
var rightPiglet = PetRigidBody(center: .init(700, 450))
leftPiglet.velocity.x = 500
var pigletsTouched = false
for _ in 0..<90 {
    leftPiglet.step(shape: shape, scale: smallCollider.scale, arena: arena, parameters: noGravity, target: nil)
    rightPiglet.step(shape: shape, scale: smallCollider.scale, arena: arena, parameters: noGravity, target: nil)
    if leftPiglet.collide(with: &rightPiglet, collider: smallCollider, otherCollider: smallCollider, parameters: parameters) {
        pigletsTouched = true
    } else if pigletsTouched {
        break
    }
}
require(pigletsTouched && rightPiglet.velocity.x > leftPiglet.velocity.x,
        "Two piglets of equal mass exchange horizontal momentum through compression and rebound")

var smallWall = PetRigidBody(center: .init(arena.maxX - 52, 450))
smallWall.velocity.x = 800
var wallImpact = false
for _ in 0..<20 {
    smallWall.step(shape: shape, scale: smallCollider.scale, arena: arena, parameters: noGravity, target: nil)
    wallImpact = wallImpact || smallWall.impact != nil
}
require(smallWall.velocity.x < 0 && wallImpact, "The small hull rebounds and deforms at the screen boundary")

// The pig previously lost its spin almost completely in the first rigid solve at this landing angle.
func spinningDrop(friction: Double) -> (first: PetRigidBody, last: PetRigidBody) {
    var surface = parameters
    surface.friction = friction
    surface.rollingResistance = 0.18
    let atContact = 160 * Double.pi / 180
    let spin = -12.0, fall = 450.0, dt = PetRigidBody.timeStep
    let bottom = shape.vertices.map { physicsRotated($0, by: atContact).y }.min()!
    var body = PetRigidBody(center: .init(700, -bottom + (fall + surface.gravity * dt) * dt - 0.05))
    body.angle = atContact - spin * dt
    body.velocity.y = -fall
    body.angularVelocity = spin
    body.step(shape: shape, scale: 1, arena: arena, parameters: surface, target: nil)
    let first = body
    for _ in 0..<90 { body.step(shape: shape, scale: 1, arena: arena, parameters: surface, target: nil) }
    return (first, body)
}
let grippyDrop = spinningDrop(friction: 1)
let smoothDrop = spinningDrop(friction: 0)
require(grippyDrop.first.velocity.x > 25 && grippyDrop.first.angularVelocity < -5,
        "Friction transfers spin while the floor contact is still compressing")
require(grippyDrop.last.center.x - 700 > 20 && smoothDrop.last.center.x == 700,
        "The former near-vertical bounce now moves sideways only with friction")

let roundPoints = (0..<64).map { i -> [Double] in
    let a = Double(i) * (2 * .pi / 64)
    return [410 + 40 * cos(a), 500 + 40 * sin(a)]
}
let roundShape = PetCollisionShape(outline: .init(vertices: roundPoints, center: [410, 500], inertia: 800))!
func roundWallImpact(friction: Double, restitution: Double = 0.55, spin: Double = -12) -> PetRigidBody {
    var surface = noGravity
    surface.friction = friction
    surface.restitution = restitution
    var body = PetRigidBody(center: .init(arena.maxX - 70, arena.midY))
    body.velocity.x = 450
    body.angularVelocity = spin
    for _ in 0..<55 { body.step(shape: roundShape, scale: 1, arena: arena, parameters: surface, target: nil) }
    return body
}
let grippyWall = roundWallImpact(friction: 1)
let smoothWall = roundWallImpact(friction: 0)
let deadWall = roundWallImpact(friction: 0, restitution: 0, spin: 0)
let elasticWall = roundWallImpact(friction: 0, restitution: 1, spin: 0)
let mediumWall = roundWallImpact(friction: 0, spin: 0)
require(grippyWall.velocity.y > 80 && smoothWall.velocity.y == 0,
        "The same law turns spin into upward motion at a right-hand boundary")
require(roundWallImpact(friction: 1, spin: 12).velocity.y < -80,
        "Reversing spin reverses the direction of the wall's tangential transfer")
require(deadWall.velocity.x >= -1 && mediumWall.velocity.x < -50 && elasticWall.velocity.x < mediumWall.velocity.x,
        "Higher restitution produces a stronger rebound and zero restitution stays inelastic")

func measureSoftness(_ softness: Double, enabled: Bool = true) -> (depth: Double, squish: Double, rebound: Double) {
    var surface = noGravity
    surface.friction = 0
    surface.compliantContacts = enabled
    surface.contactSoftness = softness
    var body = PetRigidBody(center: .init(arena.maxX - 70, arena.midY))
    body.velocity.x = 620
    var deepest = 0.0, squish = 0.0
    for _ in 0..<55 {
        body.step(shape: roundShape, scale: 1, arena: arena, parameters: surface, target: nil)
        deepest = max(deepest, body.center.x + 40 - arena.maxX)
        squish = max(squish, body.impact?.compression(at: 0.018) ?? 0)
    }
    return (deepest, squish, body.velocity.x)
}
let firm = measureSoftness(0)
let regular = measureSoftness(0.5)
let soft = measureSoftness(1)
let rigid = measureSoftness(1, enabled: false)
require(firm.depth < regular.depth && regular.depth < soft.depth,
        "Increasing softness increases contact compression")
require(firm.squish < regular.squish && regular.squish < soft.squish,
        "The visible compression follows the material setting")
require(rigid.depth < 0.001 && rigid.squish == 0 && rigid.rebound < 0,
        "Switching softness off restores the rigid collision and leaves restitution active")

func spinningPair(friction: Double) -> (PetRigidBody, PetRigidBody) {
    var surface = noGravity
    surface.friction = friction
    let collider = PetBodyCollider(shape: roundShape, scale: 1, mass: 1)
    var first = PetRigidBody(center: .init(500, 400))
    var second = PetRigidBody(center: .init(620, 400))
    first.velocity.x = 450
    first.angularVelocity = -12
    var wasInContact = false
    for _ in 0..<80 {
        first.step(shape: roundShape, scale: 1, arena: arena, parameters: surface, target: nil)
        second.step(shape: roundShape, scale: 1, arena: arena, parameters: surface, target: nil)
        if first.collide(with: &second, collider: collider, otherCollider: collider, parameters: surface) {
            wasInContact = true
            require(hypot(first.velocity.x + second.velocity.x - 450, first.velocity.y + second.velocity.y) < 1e-8,
                    "Pair impulses conserve both components of momentum")
        } else if wasInContact {
            return (first, second)
        }
    }
    fatalError("The bodies did not complete their compressed contact")
}
let grippyPair = spinningPair(friction: 1)
let smoothPair = spinningPair(friction: 0)
require(grippyPair.0.velocity.y - smoothPair.0.velocity.y > 60
        && grippyPair.1.velocity.y - smoothPair.1.velocity.y < -60,
        "Spinning bodies exchange opposite tangential speeds through friction")
print(String(format: "Compliant contacts passed: spinning drop moves %.1f pt in 0.5 s, wall converts spin to %.1f pt/s, pair transfers %.1f pt/s tangentially.",
    grippyDrop.last.center.x - 700, grippyWall.velocity.y, grippyPair.0.velocity.y - smoothPair.0.velocity.y))

let started = ProcessInfo.processInfo.systemUptime
for (name, outline) in outlines.sorted(by: { $0.key < $1.key }) {
    let pose = PetCollisionShape(outline: outline)!
    for scale in [0.1, 1.0, 2.0] {
        for rotation in [0.0, 0.4, 1.2, 2.9] {
            var body = PetRigidBody(center: .init(400, 490))
            body.angle = rotation
            body.velocity = .init(800, -300)
            body.angularVelocity = 4
            for _ in 0..<4320 {
                body.step(shape: pose, scale: scale, arena: arena, parameters: parameters, target: nil)
                let collider = PetBodyCollider(shape: pose, scale: scale, mass: 1)
                let displayedCenter = body.displayedCenter(collider: collider, in: arena)
                let points = pose.vertices.map { displayedCenter + physicsRotated($0 * scale, by: body.angle) }
                require(points.allSatisfy { point in
                    point.x >= arena.minX - 0.001 && point.x <= arena.maxX + 0.001
                    && point.y >= arena.minY - 0.001 && point.y <= arena.maxY + 0.001
                }, "Rotated \(name) hull escaped the desktop")
            }
            require(body.asleep && body.velocity == .zero && body.angularVelocity == 0,
                    "Thrown \(name) at scale \(scale), angle \(rotation), should settle")
        }
    }
}
let elapsed = ProcessInfo.processInfo.systemUptime - started
print(String(format: "Physics checks passed. 60 throw-and-settle scenarios in %.3f s.", elapsed))

var autoSettings = PetAutoRightingSettings()
var autoClock = PetAutoRightingClock()
require(!autoClock.update(at: 0, settings: autoSettings, settled: true, canStart: true),
        "Automatic righting is off by default")
autoSettings.enabled = true
autoSettings.waitSeconds = 600
autoSettings.variationSeconds = 180
var draws = 0
let choose: (ClosedRange<Double>) -> Double = { range in
    draws += 1
    require(range == 420...780, "Variation is symmetric around the configured wait")
    return 600
}
require(!autoClock.update(at: 0, settings: autoSettings, settled: true, canStart: true, chooseDelay: choose),
        "A settled pet first starts the automatic timer")
require(!autoClock.update(at: 599, settings: autoSettings, settled: true, canStart: true, chooseDelay: choose),
        "An automatic hop does not start before the sampled deadline")
require(!autoClock.update(at: 600, settings: autoSettings, settled: true, canStart: false, chooseDelay: choose),
        "The countdown does not interrupt a grab or a dialog")
require(autoClock.update(at: 601, settings: autoSettings, settled: true, canStart: true, chooseDelay: choose),
        "A due hop can run when the interaction has finished")
require(draws == 1, "The wait is sampled once for a continuous settled period")
require(!autoClock.update(at: 602, settings: autoSettings, settled: false, canStart: true, chooseDelay: choose),
        "A pet in motion cannot start an automatic hop")
require(!autoClock.update(at: 603, settings: autoSettings, settled: true, canStart: true, chooseDelay: choose),
        "The next time the pet comes to rest starts a fresh interval")
require(draws == 2, "A new rest period samples a fresh wait")
require(!autoClock.update(at: 900, settings: autoSettings, settled: false, canStart: true, chooseDelay: choose),
        "Moving again cancels the original deadline")
require(!autoClock.update(at: 1000, settings: autoSettings, settled: true, canStart: true, chooseDelay: choose),
        "A later rest begins a new interval")
require(!autoClock.update(at: 1203, settings: autoSettings, settled: true, canStart: true, chooseDelay: choose),
        "The canceled deadline cannot cause an early hop")
require(autoClock.update(at: 1600, settings: autoSettings, settled: true, canStart: true, chooseDelay: choose),
        "The replacement deadline triggers using the new rest time")

autoSettings.waitSeconds = 120
autoSettings.variationSeconds = 480
require(autoSettings.delayRange == 0...600, "Variation cannot make the wait negative")
autoSettings.waitSeconds = 980
require(autoSettings.delayRange == 500...999, "Variation cannot exceed the allowed maximum")
autoSettings.waitSeconds = 0
autoSettings.variationSeconds = 0
autoClock = PetAutoRightingClock()
require(autoClock.update(at: 15, settings: autoSettings, settled: true, canStart: true),
        "Zero wait and zero variation hop on the first settled tick")

var tiltedBody = PetRigidBody(center: .init(700, 0))
tiltedBody.angle = normalStance
tiltedBody.center.y = -shape.vertices.map { physicsRotated($0, by: normalStance).y }.min()!
for _ in 0..<180 {
    tiltedBody.step(shape: shape, scale: 1, arena: arena, parameters: parameters, target: nil)
}
require(tiltedBody.canAutoRight, "A pet resting at a tilt can right itself")
tiltedBody.grab = .zero
require(!tiltedBody.canAutoRight, "Even a stationary held pet cannot right itself")
tiltedBody.grab = nil
tiltedBody.startUprightHop(shape: shape, scale: 1, arena: arena, gravity: parameters.gravity)
for _ in 0..<280 {
    tiltedBody.step(shape: shape, scale: 1, arena: arena, parameters: parameters, target: nil)
}
require(tiltedBody.isStandingUpright && !tiltedBody.canAutoRight, "An upright pet does not hop again")
print("Automatic righting checks passed.")

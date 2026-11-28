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
                let points = pose.vertices.map { body.center + physicsRotated($0 * scale, by: body.angle) }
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

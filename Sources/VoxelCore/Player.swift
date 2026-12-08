// Player.swift — the first-person player character (spec §3).
//
// v1.0 shipped only a floating orbit camera; the user's verdict was that
// he expected to play AS a player. Player mode is now the default: an
// AABB character with gravity, ground detection, walking, sprinting and
// jumping, colliding against the same static voxel world the bodies use.
// (Docked bodies ARE static world, so the player stands on them too.
// Still-moving bodies are not collision for the player — documented
// simplification in PROGRESS.md.)

import Foundation

public struct PlayerInput {
    public var moveX: Float = 0    // strafe: +1 = right
    public var moveZ: Float = 0    // +1 = forward, the way the player looks
    public var jump = false
    public var sprint = false
    /// Precision-placement mode slows movement for fine work.
    public var speedScale: Float = 1
    public init() {}
}

public struct Player {
    /// Bottom-centre of the player's AABB, in metres.
    public var feet: V3
    public var velocity: V3 = .zero
    /// Look angles (radians). yaw 0 looks toward −Z; pitch + looks up.
    public var yaw: Float = 0
    public var pitch: Float = 0
    public var grounded = false

    public static let radius: Float = 0.3
    public static let height: Float = 1.8
    public static let eyeHeight: Float = 1.7
    public static let walkSpeed: Float = 4.3
    public static let sprintSpeed: Float = 7.0
    public static let jumpSpeed: Float = 5.4
    public static let gravity: Float = 9.8
    /// How far the player's tools reach (metres).
    public static let reach: Float = 6

    public init(feet: V3) { self.feet = feet }

    public var eyePosition: V3 { feet + V3(0, Self.eyeHeight, 0) }
    public var forward: V3 {
        let cp = cos(pitch)
        return V3(-sin(yaw) * cp, sin(pitch), -cos(yaw) * cp)
    }
    public var forwardXZ: V3 { V3(-sin(yaw), 0, -cos(yaw)) }
    public var rightXZ: V3 { V3(cos(yaw), 0, -sin(yaw)) }

    // MARK: - Collision helpers

    private var aabbMin: V3 { feet + V3(-Self.radius, 0, -Self.radius) }
    private var aabbMax: V3 { feet + V3(Self.radius, Self.height, Self.radius) }

    /// All solid cells intersecting the AABB, with their world bounds.
    private func overlaps(world: World) -> [(cell: IV3, min: V3, max: V3)] {
        let s = World.voxelSize
        let lo = aabbMin, hi = aabbMax
        let x0 = Int(floor(lo.x / s)), x1 = Int(floor((hi.x - 1e-4) / s))
        let y0 = Int(floor(lo.y / s)), y1 = Int(floor((hi.y - 1e-4) / s))
        let z0 = Int(floor(lo.z / s)), z1 = Int(floor((hi.z - 1e-4) / s))
        var out: [(IV3, V3, V3)] = []
        for x in x0...x1 { for y in y0...y1 { for z in z0...z1 {
            let cell = IV3(x, y, z)
            if world.isSolid(at: cell) {
                let mn = V3(Float(x) * s, Float(y) * s, Float(z) * s)
                out.append((cell, mn, mn + V3(s, s, s)))
            }
        }}}
        return out
    }

    /// Move along one axis (0 = x, 1 = y, 2 = z) and clamp against solids.
    private mutating func moveAxis(world: World, axis: Int, amount: Float) {
        if amount == 0 { return }
        switch axis {
        case 0: feet.x += amount
        case 1: feet.y += amount
        default: feet.z += amount
        }
        let hits = overlaps(world: world)
        if hits.isEmpty { return }
        let eps: Float = 1e-4
        switch axis {
        case 0:
            if amount > 0 { feet.x = hits.map { $0.min.x }.min()! - Self.radius - eps }
            else { feet.x = hits.map { $0.max.x }.max()! + Self.radius + eps }
            velocity.x = 0
        case 1:
            if amount < 0 {
                feet.y = hits.map { $0.max.y }.max()!
                grounded = true
            } else {
                feet.y = hits.map { $0.min.y }.min()! - Self.height - eps
            }
            velocity.y = 0
        default:
            if amount > 0 { feet.z = hits.map { $0.min.z }.min()! - Self.radius - eps }
            else { feet.z = hits.map { $0.max.z }.max()! + Self.radius + eps }
            velocity.z = 0
        }
    }

    /// If an edit left the player embedded in a voxel, step up out of it
    /// when the overlap is shallow and there is headroom.
    private mutating func resolveOverlap(world: World) {
        let hits = overlaps(world: world)
        guard let top = hits.map({ $0.max.y }).max() else { return }
        if top - feet.y <= World.voxelSize {
            let saved = feet
            feet.y = top
            if overlaps(world: world).isEmpty { grounded = true; return }
            feet = saved
        }
    }

    // MARK: - Step

    public mutating func step(world: World, input: PlayerInput, dt: Float) {
        var wish = rightXZ * input.moveX + forwardXZ * input.moveZ
        if wish.length > 1 { wish = wish.normalized }
        let speed = (input.sprint ? Self.sprintSpeed : Self.walkSpeed) * input.speedScale
        wish = wish * speed
        if grounded {
            velocity.x = wish.x
            velocity.z = wish.z
        } else {
            // Weaker air control.
            let blend = min(1, 8 * dt)
            velocity.x += (wish.x - velocity.x) * blend
            velocity.z += (wish.z - velocity.z) * blend
        }
        if input.jump && grounded {
            velocity.y = Self.jumpSpeed
            grounded = false
        }
        velocity.y = max(velocity.y - Self.gravity * dt, -50)
        grounded = false
        // Substep so a fast fall cannot tunnel through a voxel layer.
        let n = max(1, Int(ceil(dt / (1.0 / 240.0))))
        let sdt = dt / Float(n)
        for _ in 0..<n {
            moveAxis(world: world, axis: 1, amount: velocity.y * sdt)
            moveAxis(world: world, axis: 0, amount: velocity.x * sdt)
            moveAxis(world: world, axis: 2, amount: velocity.z * sdt)
        }
        resolveOverlap(world: world)
    }
}

// Particles.swift — pooled transient particles (spec §8 layer 3).
// Debris chunks, smoke, fire, sparks and steam. Debris that settles on the
// ground can convert back into a voxel of its material, which is how blast
// craters gain rims and broken material leaves deposits (spec §12).

import Foundation

public enum ParticleKind: UInt8, Codable {
    case debris, smoke, fire, spark, steam, splash
}

public struct Particle: Codable {
    public var kind: ParticleKind = .debris
    public var position: V3 = .zero
    public var velocity: V3 = .zero
    public var life: Float = 1          // seconds remaining
    public var maxLife: Float = 1
    public var size: Float = 0.12       // metres
    public var material: UInt16 = 0     // debris: source material id
    public var r: Float = 1, g: Float = 1, b: Float = 1, a: Float = 1
    public var settled: Float = 0       // time spent resting (debris -> voxel)
    public init() {}
}

public final class ParticleSystem {
    public var particles: [Particle] = []
    public var cap: Int = 4000
    public init() {}

    public func spawn(_ p: Particle) {
        if particles.count >= cap {
            // Recycle the oldest non-debris slot if possible.
            if let idx = particles.firstIndex(where: { $0.kind != .debris }) {
                particles[idx] = p
                return
            }
            particles.removeFirst()
        }
        particles.append(p)
    }

    public func spawnDebris(material: UInt16, at pos: V3, baseVelocity: V3,
                            count: Int, spread: Float, rng: inout SeededRNG) {
        let def = MaterialDB.def(material)
        for _ in 0..<count {
            var p = Particle()
            p.kind = .debris
            p.material = material
            // Debris chunk sizes scale with the voxel size (0.25 m grid).
            p.position = pos + V3(rng.nextFloat(in: -0.1...0.1), rng.nextFloat(in: -0.1...0.1), rng.nextFloat(in: -0.1...0.1))
            p.velocity = baseVelocity + V3(rng.nextFloat(in: -spread...spread),
                                           rng.nextFloat(in: 0...(spread * 1.4)),
                                           rng.nextFloat(in: -spread...spread))
            p.maxLife = rng.nextFloat(in: 2.5...5)
            p.life = p.maxLife
            p.size = rng.nextFloat(in: 0.03...0.1)
            p.r = def.colorR; p.g = def.colorG; p.b = def.colorB
            spawn(p)
        }
    }

    public func spawnEffect(kind: ParticleKind, at pos: V3, count: Int,
                            color: (Float, Float, Float), rng: inout SeededRNG,
                            speed: Float = 1, life: Float = 1, size: Float = 0.25) {
        for _ in 0..<count {
            var p = Particle()
            p.kind = kind
            p.position = pos + V3(rng.nextFloat(in: -0.25...0.25), rng.nextFloat(in: -0.1...0.25), rng.nextFloat(in: -0.25...0.25))
            p.velocity = V3(rng.nextFloat(in: -speed...speed),
                            rng.nextFloat(in: 0.2...(speed + 0.6)),
                            rng.nextFloat(in: -speed...speed))
            p.maxLife = life * rng.nextFloat(in: 0.6...1.3)
            p.life = p.maxLife
            p.size = size * rng.nextFloat(in: 0.7...1.4)
            p.r = color.0; p.g = color.1; p.b = color.2
            spawn(p)
        }
    }

    /// Advance particles. Debris that comes to rest on a solid cell reports
    /// itself through `onDebrisRest` so the simulation can deposit it.
    public func step(dt: Float, world: World, onDebrisRest: (Particle) -> Void) {
        let g: Float = -9.8
        var i = particles.count - 1
        while i >= 0 {
            var p = particles[i]
            p.life -= dt
            if p.life <= 0 { particles.remove(at: i); i -= 1; continue }
            switch p.kind {
            case .debris:
                p.velocity.y += g * dt
                p.position += p.velocity * dt
                let cell = World.cell(at: p.position)
                if world.get(cell) != 0 || p.position.y < World.voxelSize * 0.5 {
                    // Resting on something: friction, then maybe deposit.
                    // A particle that entered a solid cell rests ON TOP of
                    // it — without this snap it kept sinking a little each
                    // step and its deposit cell stayed inside the ground,
                    // so settled debris never re-formed voxels (found by
                    // the blast acceptance test).
                    if world.get(cell) != 0 {
                        p.position.y = max(p.position.y, Float(cell.y + 1) * World.voxelSize)
                    }
                    p.position.y = max(p.position.y, World.voxelSize * 0.5)
                    p.velocity = p.velocity * 0.6
                    if p.velocity.length < 0.4 {
                        p.settled += dt
                        if p.settled > 0.7 {
                            onDebrisRest(p)
                            particles.remove(at: i); i -= 1; continue
                        }
                    } else { p.settled = 0 }
                }
            case .smoke, .steam:
                p.velocity.y += 1.2 * dt            // buoyant
                p.velocity = p.velocity * (1 - 0.6 * dt)
                p.position += p.velocity * dt
                p.size += dt * 0.35
            case .fire:
                p.velocity.y += 2.2 * dt
                p.position += p.velocity * dt
            case .spark:
                p.velocity.y += g * 0.6 * dt
                p.position += p.velocity * dt
            case .splash:
                p.velocity.y += g * dt
                p.position += p.velocity * dt
            }
            particles[i] = p
            i -= 1
        }
    }

    public func clear() { particles.removeAll() }

    /// Cleanup setting (§12): drop every particle farther than `radius`
    /// from a focus point (usually the camera or the player).
    public func removeDistant(from centre: V3, radius: Float) {
        particles.removeAll { $0.position.distance(to: centre) > radius }
    }

    public var count: Int { particles.count }
}

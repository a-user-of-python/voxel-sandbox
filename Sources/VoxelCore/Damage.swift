// Damage.swift — localized impact damage and fracture (spec §10).
//
// Model: every voxel has health (1 = intact). An impact delivers energy
// (kJ) to a voxel; the fraction absorbed is energy / (toughness * ductility
// factor). When health reaches zero the voxel fractures: it is removed and
// replaced by debris particles, and a share of the excess energy propagates
// to neighbours — that propagation is what makes cracks run through glass
// and progressive collapse happen.
//
// Deformation (§10): ductile materials convert a share of sub-fracture
// impact energy into permanent deformation (VoxelState.deformation)
// instead of health loss — steel dents and buckles, soil compresses.
// Deformation is stored per voxel, rendered as an inset, darkened voxel,
// and it weakens the voxel against later impacts. Brittle materials
// (glass, ceramic) do not deform; they crack and shatter.

import Foundation

public struct SoundEvent {
    public enum Kind { case impact, fracture, blast, ignition, splash }
    public var kind: Kind
    public var intensity: Float   // 0...1+
    public var position: V3
    public var materialKey: String
    public init(kind: Kind, intensity: Float, position: V3, materialKey: String) {
        self.kind = kind; self.intensity = intensity; self.position = position; self.materialKey = materialKey
    }
}

public enum DamageSystem {
    /// Catalog toughness values are calibrated per 0.5 m reference voxel.
    /// The energy a voxel absorbs scales with its volume relative to that
    /// reference, so at 0.25 m voxels a block absorbs 1/8 the energy.
    public static let toughnessVolumeScale: Float = World.voxelVolume / 0.125

    /// Ductile materials absorb repeated sub-fracture impacts better.
    public static func effectiveToughness(_ def: MaterialDef) -> Float {
        def.toughness * toughnessVolumeScale * (1 + (1 - def.brittleness) * 1.5)
    }

    /// Energy (kJ) needed to fracture a voxel in its current state — the
    /// price a penetrating shell pays per voxel.
    public static func fractureEnergyKJ(_ def: MaterialDef, health: Float, deformation: Float) -> Float {
        effectiveToughness(def) * (1 - 0.5 * deformation) * max(health, 0)
    }

    /// Split incoming impact damage between permanent deformation and
    /// health loss. Returns the health damage to apply; mutates the
    /// state's deformation. Brittle materials deform ~never.
    private static func splitDamage(_ def: MaterialDef, state st: inout VoxelState,
                                    energyKJ: Float, effT: Float) -> Float {
        let rawDamage = energyKJ / effT
        if st.deformation >= 1 { return rawDamage }
        let deformShare = (1 - def.brittleness) * 0.55
        st.deformation = min(1, st.deformation + rawDamage * deformShare * 0.8)
        return rawDamage * (1 - deformShare)
    }

    /// Apply impact energy to a static-world voxel. Returns true if it fractured.
    @discardableResult
    public static func impactWorld(_ sim: Simulation, cell: IV3, energyKJ: Float, soundAt point: V3) -> Bool {
        let world = sim.world
        let id = world.get(cell)
        if id == 0 || energyKJ < 0.02 { return false }
        let def = MaterialDB.def(id)
        if def.toughness >= 1e6 { return false } // bedrock & fluids don't fracture
        var st = world.state(at: cell)
        // Deformed voxels are already buckled: they absorb less.
        let effT = effectiveToughness(def) * (1 - 0.5 * st.deformation)
        // Energy the voxel can still absorb before fracturing. The excess
        // after fracture is what's left over — it must NOT scale with the
        // overshoot, or crack propagation grows quadratically and never ends.
        let absorbed = effT * max(st.health, 0)
        st.health -= splitDamage(def, state: &st, energyKJ: energyKJ, effT: effT)
        if st.health > 0 {
            world.setState(at: cell, st)
            if energyKJ > 0.4 {
                sim.pendingSounds.append(SoundEvent(kind: .impact, intensity: min(1, energyKJ / 20),
                                                    position: point, materialKey: def.key))
            }
            return false
        }
        fractureWorld(sim, cell: cell, def: def, excessKJ: max(0, energyKJ - absorbed))
        return true
    }

    /// Apply impact energy to a body voxel. Returns true if it fractured.
    @discardableResult
    public static func impactBody(_ sim: Simulation, body: Body, local: IV3, energyKJ: Float, soundAt point: V3) -> Bool {
        guard let id = body.voxels[local] else { return false }
        if energyKJ < 0.02 { return false }
        let def = MaterialDB.def(id)
        if def.toughness >= 1e6 { return false }
        var st = body.state(atLocal: local)
        let effT = effectiveToughness(def) * (1 - 0.5 * st.deformation)
        let absorbed = effT * max(st.health, 0)
        st.health -= splitDamage(def, state: &st, energyKJ: energyKJ, effT: effT)
        if st.health > 0 {
            body.setState(atLocal: local, st)
            if energyKJ > 0.4 {
                sim.pendingSounds.append(SoundEvent(kind: .impact, intensity: min(1, energyKJ / 20),
                                                    position: point, materialKey: def.key))
            }
            return false
        }
        fractureBody(sim, body: body, local: local, def: def, excessKJ: max(0, energyKJ - absorbed))
        return true
    }

    private static func fractureWorld(_ sim: Simulation, cell: IV3, def: MaterialDef, excessKJ: Float) {
        let world = sim.world
        let centre = World.centre(of: cell)
        let debrisCount = 2 + Int(def.brittleness * 6)
        sim.particles.spawnDebris(material: world.get(cell), at: centre, baseVelocity: .zero,
                                  count: debrisCount, spread: 1.6, rng: &sim.rng)
        sim.pendingSounds.append(SoundEvent(kind: .fracture, intensity: min(1, 0.3 + excessKJ / 25),
                                            position: centre, materialKey: def.key))
        sim.events.log(time: sim.time, kind: .fracture,
                       message: "\(def.name) fractured at \(cell.x),\(cell.y),\(cell.z)")
        world.set(cell, 0)
        sim.worldComponents.removeValue(forKey: cell)
        sim.markSupportDirty(around: cell)
        // Crack / load-shed propagation to neighbours.
        let propagate = excessKJ * (0.12 + 0.38 * def.brittleness)
        if propagate > 0.05 {
            for d in 0..<6 {
                let n = cell + IV3.dirs6[d]
                if world.get(n) != 0 {
                    impactWorld(sim, cell: n, energyKJ: propagate, soundAt: centre)
                }
            }
        }
        sim.supportDirty = true
    }

    private static func fractureBody(_ sim: Simulation, body: Body, local: IV3, def: MaterialDef, excessKJ: Float) {
        let centre = body.worldCentre(of: local)
        let matId = body.voxels[local] ?? 0
        let debrisCount = 2 + Int(def.brittleness * 6)
        sim.particles.spawnDebris(material: matId, at: centre, baseVelocity: body.velocity,
                                  count: debrisCount, spread: 1.6, rng: &sim.rng)
        sim.pendingSounds.append(SoundEvent(kind: .fracture, intensity: min(1, 0.3 + excessKJ / 25),
                                            position: centre, materialKey: def.key))
        sim.events.log(time: sim.time, kind: .fracture,
                       message: "\(def.name) broke off a body (\(body.voxels.count) voxels)")
        let alive = body.removeVoxel(local)
        if !alive {
            sim.removeBody(body)
            return
        }
        // The body may now be in two pieces.
        sim.splitBodyIfNeeded(body)
        let propagate = excessKJ * (0.12 + 0.38 * def.brittleness)
        if propagate > 0.05 {
            for d in 0..<6 {
                let n = local + IV3.dirs6[d]
                if body.voxels[n] != nil {
                    impactBody(sim, body: body, local: n, energyKJ: propagate, soundAt: centre)
                }
            }
        }
    }

    /// Radial game blast (spec §7: abstract demolition). Damages voxels with
    /// distance falloff, impulses bodies, craters soft ground via the normal
    /// fracture path, and leaves debris that can re-deposit.
    public static func blast(_ sim: Simulation, centre: V3, radius: Float, powerKJ: Float) {
        let world = sim.world
        let rCells = Int(ceil(radius / World.voxelSize))
        let centreCell = World.cell(at: centre)
        // Static world voxels.
        for dx in -rCells...rCells {
            for dy in -rCells...rCells {
                for dz in -rCells...rCells {
                    let cell = centreCell + IV3(dx, dy, dz)
                    let c = World.centre(of: cell)
                    let dist = c.distance(to: centre)
                    if dist > radius { continue }
                    let id = world.get(cell)
                    if id == 0 { continue }
                    let falloff = max(0, 1 - dist / radius)
                    impactWorld(sim, cell: cell, energyKJ: powerKJ * falloff * falloff,
                                soundAt: centre)
                }
            }
        }
        // Heat: flammable voxels that survived the blast inside the heat
        // radius are pushed past their ignition point — whether they
        // actually catch is then the thermal system's business (§9/§10
        // secondary effects, not a canned animation).
        let heatRadius = radius * 0.9
        let hrCells = Int(ceil(heatRadius / World.voxelSize))
        for dx in -hrCells...hrCells {
            for dy in -hrCells...hrCells {
                for dz in -hrCells...hrCells {
                    let cell = centreCell + IV3(dx, dy, dz)
                    let id = world.get(cell)
                    if id == 0 { continue }
                    let def = MaterialDB.def(id)
                    guard let ig = def.ignitionPoint, def.flammability > 0.25 else { continue }
                    if World.centre(of: cell).distance(to: centre) > heatRadius { continue }
                    var st = world.state(at: cell)
                    if st.temperature < ig + 60 {
                        st.temperature = ig + 60
                        world.setState(at: cell, st)
                    }
                }
            }
        }
        // Bodies: impulse + local damage.
        for body in sim.bodies {
            let d = body.position.distance(to: centre)
            if d > radius + 3 { continue }
            let falloff = max(0, 1 - d / (radius + 3))
            let dir = (body.position - centre).normalized
            body.applyImpulse(dir * (powerKJ * 90 * falloff) + V3(0, powerKJ * 30 * falloff, 0),
                              at: body.position)
            body.wake()
            // Damage the voxels nearest the blast centre.
            var locals: [(IV3, Float)] = body.voxels.keys.map {
                ($0, body.worldCentre(of: $0).distance(to: centre))
            }
            locals.sort { $0.1 < $1.1 }
            for (local, dist) in locals.prefix(48) {
                if dist > radius { break }
                let f = max(0, 1 - dist / radius)
                impactBody(sim, body: body, local: local, energyKJ: powerKJ * f * f, soundAt: centre)
            }
        }
        sim.particles.spawnEffect(kind: .fire, at: centre, count: 14,
                                  color: (1, 0.55, 0.15), rng: &sim.rng, speed: 3, life: 0.5, size: 0.5)
        sim.particles.spawnEffect(kind: .smoke, at: centre + V3(0, 0.4, 0), count: 10,
                                  color: (0.25, 0.25, 0.25), rng: &sim.rng, speed: 1.2, life: 2.2, size: 0.6)
        sim.pendingSounds.append(SoundEvent(kind: .blast, intensity: 1, position: centre, materialKey: "blast"))
        sim.events.log(time: sim.time, kind: .blast,
                       message: "Blast (power \(Int(powerKJ)) kJ, radius \(String(format: "%.1f", radius)) m)")
        sim.supportDirty = true
    }
}

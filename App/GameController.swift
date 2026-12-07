import Foundation
import SwiftUI

enum Tool: String, CaseIterable, Identifiable {
    case place, remove, paint, inspect, repair, interact, possess, stamp
    var id: String { rawValue }
    var label: String {
        switch self {
        case .place: return "Place"
        case .remove: return "Remove"
        case .paint: return "Paint"
        case .inspect: return "Inspect"
        case .repair: return "Repair"
        case .interact: return "Use"
        case .possess: return "Drive"
        case .stamp: return "Stamp"
        }
    }
    var symbol: String {
        switch self {
        case .place: return "plus.square"
        case .remove: return "minus.square"
        case .paint: return "paintbrush"
        case .inspect: return "info.circle"
        case .repair: return "wrench"
        case .interact: return "hand.tap"
        case .possess: return "car"
        case .stamp: return "square.grid.3x3"
        }
    }
}

struct Settings {
    var particlesEnabled = true
    var timeScale: Float = 1
    var paused = false
    var showDiagnostics = true
}

struct InspectInfo: Identifiable {
    var id = UUID()
    var title: String
    var lines: [String]
    var materialId: UInt16?
}

struct Stats {
    var fps: Double = 0
    var frameMs: Double = 0
    var physicsMs: Double = 0
    var chunks = 0
    var voxels = 0
    var bodies = 0
    var particles = 0
}

@MainActor
final class GameController: ObservableObject {
    @Published var sim: Simulation
    @Published var tool: Tool = .place
    @Published var selectedMaterial: UInt16 = MaterialDB.id(forKey: "wood")!
    @Published var componentKind: ComponentKind? = nil
    @Published var componentFacing: Direction = .posZ
    @Published var componentPower: Float = 2000
    @Published var settings = Settings()
    @Published var inspected: InspectInfo? = nil
    @Published var possessedBodyId: Int? = nil
    @Published var stats = Stats()
    @Published var selectedBlueprint: Blueprint = Prebuilts.car
    @Published var stampYaw = 0
    @Published var notice: String? = nil
    @Published var userBlueprints: [Blueprint] = []

    var highlightCell: IV3? = nil
    var renderer: Renderer?
    let audio = AudioEngine()
    var worldGeneration = 0

    // Vehicle input state (driven by the on-screen controls).
    var throttle: Float = 0
    var steer: Float = 0
    var pitchIn: Float = 0
    var yawIn: Float = 0
    var rollIn: Float = 0

    private var accumulator: Float = 0
    private var lastTick = CACurrentMediaTime()
    private var stepPending = false

    init() {
        sim = Simulation(world: World.makeFlat())
        loadUserBlueprints()
    }

    var possessedBody: Body? {
        guard let id = possessedBodyId else { return nil }
        return sim.bodies.first { $0.id == id }
    }

    // MARK: - Frame loop

    func tickFrame() {
        let now = CACurrentMediaTime()
        let rawDt = Float(min(now - lastTick, 0.1))
        lastTick = now
        if settings.paused && !stepPending { drainAudio(); return }
        stepPending = false
        accumulator += rawDt * settings.timeScale
        let step: Float = 1.0 / 60.0
        var steps = 0
        let physStart = CACurrentMediaTime()
        while accumulator >= step && steps < 5 {
            applyControl()
            sim.step(dt: step)
            accumulator -= step
            steps += 1
        }
        if steps == 5 { accumulator = 0 }
        let physMs = (CACurrentMediaTime() - physStart) * 1000
        if steps > 0 { stats.physicsMs = physMs / Double(steps) }
        drainAudio()
        followPossessed()
    }

    func singleStep() { stepPending = true }

    private var fireRequested = false

    func fireOnce() { fireRequested = true }

    private func applyControl() {
        guard let body = possessedBody else { return }
        var input = ControlInput()
        input.throttle = throttle
        input.steer = steer
        input.pitch = pitchIn
        input.yaw = yawIn
        input.roll = rollIn
        body.control = input
        if fireRequested {
            fireRequested = false
            for (local, comp) in body.components where comp.kind == .blaster || comp.kind == .cannon {
                sim.fireWeapon(from: body, at: local, comp: comp)
            }
        }
    }

    private func followPossessed() {
        guard let body = possessedBody, let renderer else { return }
        renderer.camera.target = SIMD3<Float>(body.position.x, body.position.y, body.position.z)
    }

    private func drainAudio() {
        if !sim.pendingSounds.isEmpty {
            for s in sim.pendingSounds { audio.play(s) }
            sim.pendingSounds.removeAll()
        }
    }

    func statsUpdated(fps: Double, frameMs: Double, renderer: Renderer) {
        stats.fps = fps
        stats.frameMs = frameMs
        stats.chunks = sim.world.chunks.count
        stats.voxels = sim.world.totalVoxels + sim.bodies.reduce(0) { $0 + $1.voxels.count }
        stats.bodies = sim.bodies.count
        stats.particles = sim.particles.count
    }

    // MARK: - Tools

    /// Apply the current tool at a screen point. Returns true if it hit.
    @discardableResult
    func useTool(ndc: SIMD2<Float>, aspect: Float, inspectOnly: Bool = false) -> Bool {
        guard let renderer else { return false }
        let (origin, dir) = renderer.camera.ray(ndc: ndc, aspect: aspect)
        let hit = sim.raycastAll(origin: V3(origin.x, origin.y, origin.z),
                                 direction: V3(dir.x, dir.y, dir.z), maxDistance: 120)
        guard let hit else { highlightCell = nil; return false }
        let worldCell = hit.worldCell ?? World.cell(at: hit.point)
        highlightCell = worldCell
        if inspectOnly || tool == .inspect {
            inspect(hit)
            return true
        }
        switch tool {
        case .place:
            if let placeCell = hit.placeWorldCell {
                if let kind = componentKind {
                    var comp = Component(kind: kind, facing: componentFacing)
                    comp.power = componentPower
                    if kind == .battery { comp.charge = 100 }
                    if kind == .blastCharge { comp.charge = 150 }
                    sim.placeComponent(cell: placeCell, material: selectedMaterial, component: comp)
                } else {
                    sim.place(cell: placeCell, material: selectedMaterial)
                }
            }
        case .remove:
            if let body = hit.body, let local = hit.bodyLocal {
                body.removeVoxel(local)
                if body.voxels.isEmpty { sim.removeBody(body) } else { sim.splitBodyIfNeeded(body) }
            } else if let cell = hit.worldCell {
                sim.remove(cell: cell)
            }
        case .paint:
            if let body = hit.body, let local = hit.bodyLocal {
                body.voxels[local] = selectedMaterial
                body.recomputeMassProperties()
                body.meshDirty = true
            } else if let cell = hit.worldCell {
                sim.applyEdit([(cell, selectedMaterial, sim.worldComponents[cell])])
            }
        case .repair:
            sim.repair(cell: worldCell)
        case .interact:
            if let body = hit.body, let local = hit.bodyLocal {
                sim.interact(body: body, at: local)
            } else {
                sim.interact(body: nil, at: worldCell)
            }
        case .possess:
            if let body = hit.body {
                if body.hasSeat {
                    possessedBodyId = body.id
                    notice = "Driving body #\(body.id). Throttle with the panel sliders."
                } else {
                    notice = "That assembly has no seat — add a Seat component to drive it."
                }
            }
        case .stamp:
            let origin = hit.placeWorldCell ?? worldCell
            let alu = MaterialDB.id(forKey: "el_al")!
            let steel = MaterialDB.id(forKey: "steel")!
            let rubber = MaterialDB.id(forKey: "rubber")!
            let primary = selectedMaterial != 0 ? selectedMaterial : alu
            sim.stamp(selectedBlueprint, at: origin, yaw: stampYaw,
                      primary: primary, secondary: steel, accent: rubber)
        case .inspect:
            inspect(hit)
        }
        return true
    }

    private func inspect(_ hit: SimHit) {
        let local = hit.bodyLocal ?? IV3.zero
        let mat = hit.body?.voxels[local] ?? (hit.worldCell.map { sim.world.get($0) } ?? 0)
        let def = MaterialDB.def(mat)
        var lines: [String] = []
        lines.append("Material: \(def.name) (\(def.formula))")
        lines.append(String(format: "Density %.0f kg/m³ · Toughness %.1f kJ", def.density, def.toughness))
        lines.append(String(format: "Strength %.0f MPa · Hardness %.2f · Brittleness %.2f",
                            def.compressiveStrength, def.hardness, def.brittleness))
        if let mp = def.meltingPoint { lines.append(String(format: "Melts %.0f K", mp)) }
        if let bp = def.boilingPoint { lines.append(String(format: "Boils %.0f K", bp)) }
        let temp = hit.body?.temperature(atLocal: local)
            ?? (hit.worldCell.map { sim.world.temperature(at: $0) } ?? World.ambientTemperature)
        lines.append(String(format: "Temperature %.0f K", temp))
        if let comp = hit.body?.components[local] ?? (hit.worldCell.flatMap { sim.worldComponents[$0] }) {
            lines.append("Component: \(comp.kind.displayName) · \(comp.on ? "on" : "off") · power \(Int(comp.power)) W")
        }
        if let body = hit.body {
            lines.append(String(format: "Body #\(body.id): %.0f kg, %d voxels, %.1f m/s",
                                body.mass, body.voxels.count, body.velocity.length))
        }
        inspected = InspectInfo(title: def.name, lines: lines, materialId: mat)
    }

    func inspectMaterial(_ id: UInt16) {
        let def = MaterialDB.def(id)
        var lines = [
            "\(def.name) — \(def.formula)",
            "Category: \(def.category.rawValue)",
            String(format: "Density %.0f kg/m³", def.density),
            String(format: "Compressive %.0f MPa · Tensile %.0f MPa", def.compressiveStrength, def.tensileStrength),
            String(format: "Hardness %.2f · Brittleness %.2f · Toughness %.1f kJ", def.hardness, def.brittleness, def.toughness),
            String(format: "Thermal conductivity %.2f W/(m·K) · Specific heat %.0f J/(kg·K)", def.thermalConductivity, def.specificHeat),
            String(format: "Electrical conductivity %.3g S/m", def.electricalConductivity),
        ]
        if let mp = def.meltingPoint { lines.append(String(format: "Melting point %.0f K", mp)) }
        if let bp = def.boilingPoint { lines.append(String(format: "Boiling point %.0f K", bp)) }
        if let ig = def.ignitionPoint { lines.append(String(format: "Ignition point %.0f K (game abstraction)", ig)) }
        if def.radioactive { lines.append("Radioactive — self-heating in game") }
        inspected = InspectInfo(title: def.name, lines: lines, materialId: id)
    }

    // MARK: - World management

    func resetWorld() {
        sim = Simulation(world: World.makeFlat())
        possessedBodyId = nil
        worldGeneration += 1
        notice = "World reset to the flat test ground."
    }

    func clearDebris() {
        sim.particles.clear()
        notice = "Debris cleared."
    }

    private var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    func saveWorld() {
        do {
            let data = try sim.makeSave().jsonData()
            try data.write(to: documents.appendingPathComponent("world.json"), options: .atomic)
            notice = "World saved."
        } catch {
            notice = "Save failed: \(error.localizedDescription)"
        }
    }

    func loadWorld() {
        do {
            let data = try Data(contentsOf: documents.appendingPathComponent("world.json"))
            let save = try SaveGame.from(data: data)
            sim.loadSave(save)
            possessedBodyId = nil
            worldGeneration += 1
            notice = "World loaded."
        } catch {
            notice = "No saved world found."
        }
    }

    func saveWorldOnBackground() {
        if FileManager.default.fileExists(atPath: documents.appendingPathComponent("world.json").path) {
            saveWorld()
        }
    }

    // MARK: - User blueprints

    private var blueprintDir: URL {
        let dir = documents.appendingPathComponent("blueprints", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func loadUserBlueprints() {
        let enc = JSONDecoder()
        userBlueprints = (try? FileManager.default.contentsOfDirectory(at: blueprintDir, includingPropertiesForKeys: nil))?
            .filter { $0.pathExtension == "json" }
            .compactMap { url in (try? Data(contentsOf: url)).flatMap { try? enc.decode(Blueprint.self, from: $0) } } ?? []
    }

    func captureBlueprintAroundHighlight(name: String) {
        guard let c = highlightCell else { notice = "Tap a voxel first, then capture."; return }
        let bp = sim.captureBlueprint(name: name.isEmpty ? "My Design" : name,
                                      min: c + IV3(-3, -1, -3), max: c + IV3(3, 2, 3))
        if bp.entries.isEmpty { notice = "Nothing to capture there."; return }
        do {
            let data = try JSONEncoder().encode(bp)
            let safeName = bp.name.replacingOccurrences(of: "/", with: "-")
            try data.write(to: blueprintDir.appendingPathComponent("\(safeName).json"), options: .atomic)
            loadUserBlueprints()
            notice = "Blueprint '\(bp.name)' saved (\(bp.entries.count) voxels)."
        } catch {
            notice = "Blueprint save failed."
        }
    }

    func undoAction() { sim.undo() }
    func redoAction() { sim.redo() }

    func releasePossession() {
        if let body = possessedBody { body.control = ControlInput() }
        possessedBodyId = nil
        throttle = 0; steer = 0; pitchIn = 0; yawIn = 0; rollIn = 0
    }
}

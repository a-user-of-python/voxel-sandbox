import Darwin
import Foundation
import SwiftUI

enum Tool: String, CaseIterable, Identifiable {
    case place, remove, paint, replace, inspect, repair, interact, possess, copy, paste
    var id: String { rawValue }
    var label: String {
        switch self {
        case .place: return "Place"
        case .remove: return "Remove"
        case .paint: return "Paint"
        case .replace: return "Replace"
        case .inspect: return "Inspect"
        case .repair: return "Repair"
        case .interact: return "Use"
        case .possess: return "Drive"
        case .copy: return "Copy"
        case .paste: return "Paste"
        }
    }
    var symbol: String {
        switch self {
        case .place: return "plus.square"
        case .remove: return "minus.square"
        case .paint: return "paintbrush"
        case .replace: return "arrow.2.squarepath"
        case .inspect: return "info.circle"
        case .repair: return "wrench"
        case .interact: return "hand.tap"
        case .possess: return "car"
        case .copy: return "doc.on.doc"
        case .paste: return "doc.on.clipboard"
        }
    }
}

enum CameraMode: String, CaseIterable {
    case player, fly
}

enum Scenario: String, CaseIterable, Identifiable {
    case crashTest, flightTest, burnTest, demolitionTest
    var id: String { rawValue }
    var title: String {
        switch self {
        case .crashTest: return "Crash Test"
        case .flightTest: return "Flight Test"
        case .burnTest: return "Burn Test"
        case .demolitionTest: return "Demolition Test"
        }
    }
    var detail: String {
        switch self {
        case .crashTest: return "A brick wall and the prebuilt car. Drive the car into the wall and watch the damage model."
        case .flightTest: return "The prebuilt plane, possessed and ready. Throttle up, then pitch up to take off."
        case .burnTest: return "A wooden house frame with lava beside it. Heat spreads, wood ignites, the frame burns to charcoal."
        case .demolitionTest: return "A concrete tower with two blast charges at its base. Use a charge to set it off."
        }
    }
}

struct Settings {
    var particlesEnabled = true
    var timeScale: Float = 1
    var paused = false
    var showDiagnostics = true
    // v1.1 additions (§12/§13).
    var lookSensitivity: Float = 1
    var precisionMode = false
    var debrisCap: Int = 4000
    var autoCleanup = false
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
    var memoryMB: Double = 0
    var slowMs: Double = 0
    var chemMs: Double = 0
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
    @Published var showHelp = false
    @Published var possessedBodyId: Int? = nil
    @Published var stats = Stats()
    @Published var notice: String? = nil
    @Published var userBlueprints: [Blueprint] = []
    /// Player mode is the DEFAULT (the v1.0 verdict: he expected to
    /// play as a player, not a floating camera). Fly is the old orbit.
    @Published var cameraMode: CameraMode = .player

    // Player state (core type, stepped with the sim).
    var player = Player(feet: V3(0.125, 4.5, 0.125))
    var moveVec = SIMD2<Float>(0, 0)   // joystick: x = strafe, y = forward
    var jumpHeld = false
    var sprintOn = false

    // Copy/Paste state (the redesigned Stamp flow).
    @Published var copyCornerA: IV3? = nil
    @Published var copyReadyToName = false
    var pendingCopyMin: IV3? = nil
    var pendingCopyMax: IV3? = nil
    @Published var ghostBlueprint: Blueprint? = nil
    @Published var ghostOrigin: IV3? = nil
    @Published var ghostYaw = 0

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
    private var cleanupAcc: Float = 0

    init() {
        sim = Simulation(world: World.makeFlat())
        loadUserBlueprints()
        // First launch (v1.2, the $5 bar): the player should land
        // facing something to DO, with the help card up — not an
        // empty field and a wall of unlabeled buttons.
        if !UserDefaults.standard.bool(forKey: "voxel.helpSeen.v1") {
            placeStarter()
            showHelp = true
        }
    }

    // MARK: - First-launch help + starter content

    /// A drivable car ahead of spawn (the player faces −Z) and a brick
    /// wall further on to blast — the first minute teaches Drive and
    /// Explode by doing.
    private func placeStarter() {
        let alu = MaterialDB.id(forKey: "el_al")!
        let steel = MaterialDB.id(forKey: "steel")!
        let rubber = MaterialDB.id(forKey: "rubber")!
        let brick = MaterialDB.id(forKey: "brick")!
        let wood = MaterialDB.id(forKey: "wood")!
        sim.stamp(Prebuilts.car, at: IV3(-1, 8, -18), yaw: 0,
                  primary: alu, secondary: steel, accent: rubber)
        sim.stamp(Prebuilts.wallSection, at: IV3(-3, 8, -34), yaw: 0,
                  primary: brick, secondary: brick, accent: wood)
        notice = "Starter set placed ahead of you: a car to drive and a wall to blast. The help card has the controls."
    }

    func dismissHelp() {
        showHelp = false
        UserDefaults.standard.set(true, forKey: "voxel.helpSeen.v1")
    }

    func openHelp() { showHelp = true }

    var possessedBody: Body? {
        guard let id = possessedBodyId else { return nil }
        return sim.bodies.first { $0.id == id }
    }

    /// First-person view is active in player mode while not driving.
    var usesPlayerView: Bool { cameraMode == .player && possessedBodyId == nil }

    // MARK: - Frame loop

    func tickFrame() {
        let now = CACurrentMediaTime()
        let rawDt = Float(min(now - lastTick, 0.1))
        lastTick = now
        if settings.paused && !stepPending { drainAudio(); return }
        stepPending = false
        sim.particles.cap = settings.debrisCap
        accumulator += rawDt * settings.timeScale
        let step: Float = 1.0 / 60.0
        var steps = 0
        let physStart = CACurrentMediaTime()
        while accumulator >= step && steps < 5 {
            applyControl()
            sim.step(dt: step)
            if usesPlayerView {
                player.step(world: sim.world, input: currentPlayerInput, dt: step)
            }
            accumulator -= step
            steps += 1
        }
        if steps == 5 { accumulator = 0 }
        let physMs = (CACurrentMediaTime() - physStart) * 1000
        if steps > 0 { stats.physicsMs = physMs / Double(steps) }
        // Keep the crosshair highlight live in player mode.
        if usesPlayerView, let renderer {
            let (o, d) = renderer.playerRay(player: player, ndc: SIMD2<Float>(0, 0), aspect: 1)
            if let hit = sim.raycastAll(origin: V3(o.x, o.y, o.z),
                                        direction: V3(d.x, d.y, d.z), maxDistance: Player.reach) {
                highlightCell = hit.worldCell ?? World.cell(at: hit.point)
            } else {
                highlightCell = nil
            }
        }
        // Possession can end inside the sim (body removed); stay in sync.
        if possessedBodyId != nil && possessedBody == nil {
            possessedBodyId = nil
        }
        // Cleanup setting: periodically drop distant particles.
        cleanupAcc += rawDt
        if settings.autoCleanup && cleanupAcc > 1 {
            cleanupAcc = 0
            let focus = usesPlayerView ? player.feet
                : (renderer.map { V3($0.camera.target.x, $0.camera.target.y, $0.camera.target.z) } ?? player.feet)
            sim.particles.removeDistant(from: focus, radius: 60)
        }
        drainAudio()
        followPossessed()
    }

    func singleStep() { stepPending = true }

    private var currentPlayerInput: PlayerInput {
        var i = PlayerInput()
        i.moveX = moveVec.x
        i.moveZ = moveVec.y
        i.jump = jumpHeld
        i.sprint = sprintOn
        i.speedScale = settings.precisionMode ? 0.5 : 1
        return i
    }

    /// Drag-to-look in player mode (called from the gesture layer).
    func applyLook(dx: Float, dy: Float) {
        let sens = 0.0042 * settings.lookSensitivity * (settings.precisionMode ? 0.35 : 1)
        player.yaw -= dx * sens
        player.pitch = max(-1.45, min(1.45, player.pitch - dy * sens))
    }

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
        input.fire = fireRequested
        fireRequested = false
        body.control = input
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
        stats.slowMs = sim.lastSlowTickMs
        stats.chemMs = sim.lastChemistryMs
        stats.memoryMB = Self.memoryFootprintMB()
    }

    /// Resident memory of the process (diagnostics overlay, §2).
    private static func memoryFootprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }

    // MARK: - Tools

    /// Apply the current tool at a screen point. Returns true if it hit.
    @discardableResult
    func useTool(ndc: SIMD2<Float>, aspect: Float, inspectOnly: Bool = false) -> Bool {
        guard let renderer else { return false }
        let origin: V3, dir: V3, maxDist: Float
        if usesPlayerView {
            let (o, d) = renderer.playerRay(player: player, ndc: ndc, aspect: aspect)
            origin = V3(o.x, o.y, o.z); dir = V3(d.x, d.y, d.z); maxDist = Player.reach
        } else {
            let (o, d) = renderer.camera.ray(ndc: ndc, aspect: aspect)
            origin = V3(o.x, o.y, o.z); dir = V3(d.x, d.y, d.z); maxDist = 120
        }
        guard let hit = sim.raycastAll(origin: origin, direction: dir, maxDistance: maxDist) else {
            highlightCell = nil
            return false
        }
        let worldCell = hit.worldCell ?? World.cell(at: hit.point)
        highlightCell = worldCell
        if inspectOnly || tool == .inspect {
            inspect(hit)
            return true
        }
        switch tool {
        case .copy:
            handleCopyTap(cell: worldCell)
            return true
        case .paste:
            ghostOrigin = hit.placeWorldCell ?? worldCell
            notice = "Previewing '\(ghostBlueprint?.name ?? "design")' — tap Place to build it, or tap elsewhere to move the preview."
            return true
        default:
            break
        }
        let action: ToolAction
        switch tool {
        case .place: action = .place
        case .remove: action = .remove
        case .paint: action = .paint
        case .replace: action = .replace
        case .repair: action = .repair
        case .interact: action = .interact
        case .possess: action = .possess
        case .inspect, .copy, .paste: return true // handled above
        }
        var comp: Component? = nil
        if tool == .place, let kind = componentKind {
            var c = Component(kind: kind, facing: componentFacing)
            c.power = componentPower
            if kind == .battery { c.charge = 100 }
            if kind == .blastCharge { c.charge = WeaponSpec.blastPowerKJ(powerSetting: componentPower) }
            comp = c
        }
        let outcome = sim.performTool(action, hit: hit, material: selectedMaterial, component: comp)
        switch outcome {
        case .possessed(let id):
            possessedBodyId = id
            notice = "Driving! Throttle and steer with the panel. Release when done."
        case .possessNoSeat:
            notice = "That assembly has no seat — add a Seat component to drive it."
        case .possessNothing:
            notice = "Nothing to drive there. Drive works on an assembly with a Seat component."
        case .interacted(let message):
            notice = message
        case .replaced(let n):
            notice = "Replaced \(n) voxel\(n == 1 ? "" : "s")."
        case .nothing:
            notice = "Nothing in reach there."
        case .placed, .removed, .painted, .repaired, .inspected:
            break // the change is visible; no notice needed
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
        if let body = hit.body, body.states[local]?.deformation ?? 0 > 0.01 {
            lines.append(String(format: "Deformation %.0f%% (dented/buckled)", (body.states[local]?.deformation ?? 0) * 100))
        }
        if let cell = hit.worldCell, sim.world.states[cell]?.deformation ?? 0 > 0.01 {
            lines.append(String(format: "Deformation %.0f%% (dented/buckled)", (sim.world.states[cell]?.deformation ?? 0) * 100))
        }
        if let comp = hit.body?.components[local] ?? (hit.worldCell.flatMap { sim.worldComponents[$0] }) {
            lines.append("Component: \(comp.kind.displayName) · \(comp.on ? "on" : "off") · power \(Int(comp.power)) W")
            lines.append(comp.kind.info)
            switch comp.kind {
            case .blaster:
                lines.append(String(format: "Bolt energy ≈ %.1f kJ per hit (game units)", WeaponSpec.boltEnergyKJ(power: comp.power)))
            case .cannon:
                lines.append(String(format: "Shell energy ≈ %.0f kJ — punches through weak material, detonates on strong (game units)", WeaponSpec.shellEnergyKJ(power: comp.power)))
            case .blastCharge:
                lines.append(String(format: "Blast ≈ %.0f kJ, radius %.1f m (game units)", comp.charge, WeaponSpec.blastRadius))
            default:
                break
            }
            if let cell = hit.worldCell {
                lines.append(String(format: "Network power here: %.0f%%", ElectricSystem.networkFactor(sim: sim, at: cell) * 100))
            }
            if comp.kind == .sensor, let body = hit.body {
                lines.append(String(format: "Sensor: speed %.1f m/s · altitude %.1f m", body.velocity.length, body.position.y))
            }
        }
        if let body = hit.body {
            lines.append(String(format: "Body #\(body.id): %.0f kg, %d voxels, %.1f m/s",
                                body.mass, body.voxels.count, body.velocity.length))
            let composition = sim.compositionSummary(of: body)
            if !composition.materials.isEmpty {
                lines.append("Materials: " + composition.materials.prefix(4)
                    .map { "\($0.name) ×\($0.count)" }.joined(separator: ", "))
            }
            if !composition.components.isEmpty {
                lines.append("Components: " + composition.components
                    .map { "\($0.name) ×\($0.count)" }.joined(separator: ", "))
            }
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

    // MARK: - Copy / Paste (the redesigned Stamp flow)

    private func handleCopyTap(cell: IV3) {
        if let a = copyCornerA {
            pendingCopyMin = IV3(min(a.x, cell.x), min(a.y, cell.y), min(a.z, cell.z))
            pendingCopyMax = IV3(max(a.x, cell.x), max(a.y, cell.y), max(a.z, cell.z))
            copyCornerA = nil
            copyReadyToName = true
            notice = "Area selected — give your copy a name."
        } else {
            copyCornerA = cell
            notice = "Copy: first corner set at \(cell.x),\(cell.y),\(cell.z). Now tap the opposite corner."
        }
    }

    func finishCopy(name: String) {
        guard let mn = pendingCopyMin, let mx = pendingCopyMax else { return }
        let bp = sim.captureBlueprint(name: name.isEmpty ? "My Copy" : name, min: mn, max: mx)
        pendingCopyMin = nil; pendingCopyMax = nil; copyReadyToName = false
        if bp.entries.isEmpty { notice = "Nothing in that area to copy."; return }
        saveUserBlueprint(bp)
        notice = "Copied '\(bp.name)' (\(bp.entries.count) voxels). It is in Designs — pick it to paste."
    }

    func cancelCopy() {
        copyCornerA = nil
        pendingCopyMin = nil; pendingCopyMax = nil
        copyReadyToName = false
    }

    func selectBlueprintForPaste(_ bp: Blueprint) {
        ghostBlueprint = bp
        ghostOrigin = nil
        tool = .paste
        notice = "Paste: tap a surface to preview '\(bp.name)', then tap Place."
    }

    var stampPrimary: UInt16 { selectedMaterial }
    var stampSecondary: UInt16 { MaterialDB.id(forKey: "steel")! }
    var stampAccent: UInt16 { MaterialDB.id(forKey: "rubber")! }

    func confirmPaste() {
        guard let bp = ghostBlueprint, let origin = ghostOrigin else { return }
        sim.stamp(bp, at: origin, yaw: ghostYaw,
                  primary: stampPrimary, secondary: stampSecondary, accent: stampAccent)
        notice = "Placed '\(bp.name)'. Tap elsewhere to place another copy, or Cancel to finish."
    }

    func cancelPaste() {
        ghostBlueprint = nil
        ghostOrigin = nil
    }

    /// Resolved ghost voxels (world cells) for the renderer preview.
    func ghostVoxels() -> [IV3: UInt16]? {
        guard let bp = ghostBlueprint, let origin = ghostOrigin else { return nil }
        func rot(_ c: IV3) -> IV3 {
            switch ((ghostYaw % 4) + 4) % 4 {
            case 1: return IV3(c.z, c.y, -c.x)
            case 2: return IV3(-c.x, c.y, -c.z)
            case 3: return IV3(-c.z, c.y, c.x)
            default: return c
            }
        }
        var byCell: [IV3: BlueprintEntry] = [:]
        for e in bp.entries { byCell[e.cell] = e }
        var out: [IV3: UInt16] = [:]
        for e in byCell.values {
            let mat: UInt16
            switch e.materialKey {
            case "primary": mat = stampPrimary
            case "secondary": mat = stampSecondary
            case "accent": mat = stampAccent
            default: mat = MaterialDB.id(forKey: e.materialKey) ?? 0
            }
            if mat != 0 { out[origin + rot(e.cell)] = mat }
        }
        return out
    }

    var ghostKey: String {
        guard let bp = ghostBlueprint, let o = ghostOrigin else { return "" }
        return "\(bp.name)|\(o.x),\(o.y),\(o.z)|\(ghostYaw)|\(stampPrimary)|\(bp.entries.count)"
    }

    // MARK: - Scenarios (testing mode, §13)

    func loadScenario(_ scenario: Scenario) {
        let alu = MaterialDB.id(forKey: "el_al")!
        let steel = MaterialDB.id(forKey: "steel")!
        let rubber = MaterialDB.id(forKey: "rubber")!
        resetWorld()
        switch scenario {
        case .crashTest:
            let brick = MaterialDB.id(forKey: "brick")!
            sim.stamp(Prebuilts.wallSection, at: IV3(-3, 8, 14), yaw: 0,
                      primary: brick, secondary: brick, accent: brick)
            sim.stamp(Prebuilts.car, at: IV3(-1, 8, -6), yaw: 0,
                      primary: alu, secondary: steel, accent: rubber)
            notice = "Crash Test loaded. Use Drive on the car, throttle up, and hit the wall."
        case .flightTest:
            sim.stamp(Prebuilts.plane, at: IV3(0, 8, -14), yaw: 0,
                      primary: alu, secondary: alu, accent: rubber)
            for _ in 0..<120 { sim.step(dt: 1.0 / 60.0) } // settle
            if let hit = sim.raycastAll(origin: V3(0.625, 8, -2.375), direction: V3(0, -1, 0), maxDistance: 30),
               case .possessed(let id) = sim.performTool(.possess, hit: hit, material: alu, component: nil) {
                possessedBodyId = id
                notice = "Flight Test loaded — you are in the plane. Throttle up, then pitch ▲ to climb."
            } else {
                notice = "Flight Test loaded. Use Drive on the plane, throttle up, then pitch ▲."
            }
        case .burnTest:
            let wood = MaterialDB.id(forKey: "wood")!
            let lava = MaterialDB.id(forKey: "lava")!
            sim.stamp(Prebuilts.houseFrame, at: IV3(-3, 8, -2), yaw: 0,
                      primary: wood, secondary: wood, accent: wood)
            sim.place(cell: IV3(4, 8, 0), material: lava)
            notice = "Burn Test loaded. The lava heats the wooden frame — watch it ignite and burn."
        case .demolitionTest:
            let concrete = MaterialDB.id(forKey: "concrete")!
            sim.stamp(Prebuilts.tower, at: IV3(-1, 8, -1), yaw: 0,
                      primary: concrete, secondary: concrete, accent: concrete)
            var charge = Component(kind: .blastCharge)
            charge.charge = WeaponSpec.blastPowerKJ(powerSetting: 2000)
            sim.placeComponent(cell: IV3(2, 8, 0), material: steel, component: charge)
            sim.placeComponent(cell: IV3(-2, 8, 0), material: steel, component: charge)
            notice = "Demolition Test loaded. Use a blast charge at the tower's base to set it off."
        }
    }

    // MARK: - World management

    func resetWorld() {
        sim = Simulation(world: World.makeFlat())
        possessedBodyId = nil
        player = Player(feet: V3(0.125, 4.5, 0.125))
        cancelCopy()
        cancelPaste()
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

    /// Save, rotating the previous save to world.backup.json first so a
    /// corrupted save always has a fallback (§15 recovery).
    func saveWorld() {
        do {
            let data = try sim.makeSave().jsonData()
            let fm = FileManager.default
            let main = documents.appendingPathComponent("world.json")
            let backup = documents.appendingPathComponent("world.backup.json")
            if fm.fileExists(atPath: main.path) {
                try? fm.removeItem(at: backup)
                try fm.copyItem(at: main, to: backup)
            }
            try data.write(to: main, options: .atomic)
            notice = "World saved."
        } catch {
            notice = "Save failed: \(error.localizedDescription)"
        }
    }

    func loadWorld() {
        let main = documents.appendingPathComponent("world.json")
        let backup = documents.appendingPathComponent("world.backup.json")
        guard let data = try? Data(contentsOf: main) else {
            notice = "No saved world found."
            return
        }
        let backupData = try? Data(contentsOf: backup)
        if let (save, usedBackup) = SaveGame.decodeWithFallback(primary: data, backup: backupData) {
            sim.loadSave(save)
            possessedBodyId = nil
            player = Player(feet: V3(0.125, 4.5, 0.125))
            worldGeneration += 1
            notice = usedBackup
                ? "The save was corrupted — recovered from the backup copy."
                : "World loaded."
        } else {
            notice = "The save file is corrupted and no backup could be read. Your current world is unchanged."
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

    func saveUserBlueprint(_ bp: Blueprint) {
        do {
            let data = try JSONEncoder().encode(bp)
            let safeName = bp.name.replacingOccurrences(of: "/", with: "-")
            try data.write(to: blueprintDir.appendingPathComponent("\(safeName).json"), options: .atomic)
            loadUserBlueprints()
        } catch {
            notice = "Blueprint save failed."
        }
    }

    func undoAction() { sim.undo() }
    func redoAction() { sim.redo() }

    func releasePossession() {
        if let body = possessedBody { body.control = ControlInput() }
        sim.possessedBodyId = nil
        possessedBodyId = nil
        throttle = 0; steer = 0; pitchIn = 0; yawIn = 0; rollIn = 0
    }
}

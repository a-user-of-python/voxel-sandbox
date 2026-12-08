import SwiftUI

/// All sheets flow through ONE `.sheet(item:)` — v1.0 stacked five
/// `.sheet(isPresented:)` modifiers on the same view, which made
/// presentation unreliable (only one could ever present). That is a
/// large part of why components, blueprints and settings "didn't work".
enum AppSheet: Identifiable {
    case materials, blueprints, events, settings, components, scenarios, copyName
    var id: Int { hashValue }
}

struct GameView: View {
    @StateObject var controller = GameController()
    @State private var activeSheet: AppSheet? = nil
    @Environment(\.scenePhase) private var scenePhase

    private let quickKeys = ["wood", "stone", "steel", "el_al", "glass", "concrete",
                             "rubber", "sand", "water", "ice", "carbon_fiber", "el_cu",
                             "dirt", "brick", "lava", "snow"]

    var body: some View {
        ZStack {
            MetalView(controller: controller)
                .ignoresSafeArea()
            VStack(spacing: 6) {
                topBar
                if controller.settings.showDiagnostics { diagnostics }
                Spacer()
                if let notice = controller.notice { noticeBar(notice) }
                if controller.possessedBodyId != nil { vehiclePanel }
                if controller.tool == .paste && controller.ghostOrigin != nil { pasteBar }
                if controller.tool == .copy && controller.copyCornerA != nil { copyHintBar }
                quickMaterials
                toolBar
            }
            .padding(8)
            if controller.usesPlayerView { playerOverlay }
            if let info = controller.inspected { inspectorCard(info) }
            if controller.showHelp { helpOverlay }
        }
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .materials: MaterialBrowser(controller: controller)
            case .blueprints: designsSheet
            case .events: eventsSheet
            case .settings: settingsSheet
            case .components: componentSheet
            case .scenarios: scenariosSheet
            case .copyName: CopyNameSheet(controller: controller)
            }
        }
        .onChange(of: controller.copyReadyToName) { _, ready in
            if ready { activeSheet = .copyName }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { controller.saveWorldOnBackground() }
        }
    }

    // MARK: - Player overlay (joystick, jump, crosshair)

    private var playerOverlay: some View {
        ZStack {
            // Crosshair.
            Image(systemName: "plus")
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(.white)
                .shadow(color: .black, radius: 2)
            // Joystick bottom-left, jump/sprint bottom-right — both sit
            // above the toolbars.
            VStack {
                Spacer()
                HStack(alignment: .bottom) {
                    joystick
                    Spacer()
                    VStack(spacing: 10) {
                        Button {
                            controller.sprintOn.toggle()
                        } label: {
                            Text(controller.sprintOn ? "SPRINTING" : "Sprint")
                                .font(.footnote.bold())
                                .frame(minWidth: 76, minHeight: 44)
                        }
                        .buttonStyle(.bordered)
                        .tint(controller.sprintOn ? .accentColor : .secondary)
                        Text("JUMP")
                            .font(.headline)
                            .frame(width: 76, height: 76)
                            .background(.ultraThinMaterial, in: Circle())
                            .overlay(Circle().stroke(.white.opacity(0.5)))
                            .onLongPressGesture(minimumDuration: 0.05, pressing: { pressing in
                                controller.jumpHeld = pressing
                            }, perform: {})
                    }
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 168)
            }
        }
    }

    private var joystick: some View {
        let knob = controller.moveVec
        return ZStack {
            Circle()
                .fill(.ultraThinMaterial)
                .frame(width: 124, height: 124)
                .overlay(Circle().stroke(.white.opacity(0.5)))
            Circle()
                .fill(Color.white.opacity(0.75))
                .frame(width: 52, height: 52)
                .offset(x: CGFloat(knob.x) * 34, y: CGFloat(-knob.y) * 34)
        }
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { v in
                    var m = SIMD2<Float>(Float(v.translation.width) / 46,
                                         Float(-v.translation.height) / 46)
                    let len = (m.x * m.x + m.y * m.y).squareRoot()
                    if len > 1 { m = m / len }
                    controller.moveVec = m
                }
                .onEnded { _ in controller.moveVec = .zero }
        )
    }

    // MARK: - Help overlay (v1.2: first launch + Help button)

    private var helpOverlay: some View {
        ZStack {
            Color.black.opacity(0.55).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 9) {
                Text("Welcome to Voxel Sandbox")
                    .font(.title3).bold()
                Text("You are the player, standing on the ground. A starter car and a brick test wall are placed ahead of you.")
                Group {
                    Text("**Move:** left stick. **Look:** drag anywhere. **Jump / Sprint:** buttons on the right.")
                    Text("**Build:** pick a block in the quick row (or Materials for all 164), keep the Place tool, tap the world. Remove digs, Paint recolours.")
                    Text("**Drive:** tap any part of the car to select it, then tap **Drive**. Throttle and steering appear. **Use** toggles a selected switch.")
                    Text("**Fly:** open **Designs**, stamp the Plane, select it, Drive — it pitches with the right stick once it is moving.")
                    Text("**Break things:** Explode and the weapons are under **Tools**. Fire spreads between flammable blocks; damaged blocks crack, dent and shed debris.")
                    Text("**Menus:** Materials (blocks), Components (wheels, motors, wings, switches), Designs (cars, plane, buildings), Scenarios (ready-made crash, flight and fire tests).")
                }
                .font(.callout)
                Button {
                    controller.dismissHelp()
                } label: {
                    Text("Start playing").frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                Text("Reopen this any time with the Help button at the top right.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .padding(18)
            .background(.ultraThickMaterial, in: RoundedRectangle(cornerRadius: 16))
            .padding(24)
        }
    }

    // MARK: - Bars

    private var topBar: some View {
        HStack(spacing: 8) {
            Button {
                controller.settings.paused.toggle()
            } label: {
                Label(controller.settings.paused ? "Play" : "Pause",
                      systemImage: controller.settings.paused ? "play.fill" : "pause.fill")
            }
            Button { controller.singleStep() } label: { Label("Step", systemImage: "forward.frame") }
            Button { controller.saveWorld() } label: { Label("Save", systemImage: "square.and.arrow.down") }
            Button { controller.loadWorld() } label: { Label("Load", systemImage: "square.and.arrow.up") }
            Button(role: .destructive) { controller.resetWorld() } label: { Label("Reset", systemImage: "arrow.counterclockwise") }
            Spacer()
            Picker("View", selection: $controller.cameraMode) {
                Text("Player").tag(CameraMode.player)
                Text("Fly").tag(CameraMode.fly)
            }
            .pickerStyle(.segmented)
            .frame(width: 150)
            Button { activeSheet = .events } label: { Label("Events", systemImage: "list.bullet") }
            Button { controller.openHelp() } label: { Label("Help", systemImage: "questionmark.circle") }
            Button { activeSheet = .settings } label: { Label("Settings", systemImage: "gearshape") }
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
    }

    private var diagnostics: some View {
        let s = controller.stats
        return HStack {
            Text(String(format: "FPS %.0f · frame %.1f ms · physics %.1f ms · slow %.1f ms (chem %.1f) · mem %.0f MB · chunks %d · voxels %d · bodies %d · particles %d · t=%.0fs",
                        s.fps, s.frameMs, s.physicsMs, s.slowMs, s.chemMs, s.memoryMB,
                        s.chunks, s.voxels, s.bodies, s.particles, controller.sim.time))
                .font(.footnote.monospaced())
                .padding(6)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 8))
            Spacer()
        }
    }

    private func noticeBar(_ text: String) -> some View {
        HStack {
            Text(text)
            Spacer()
            Button("OK") { controller.notice = nil }
        }
        .padding(10)
        .background(Color.yellow.opacity(0.92), in: RoundedRectangle(cornerRadius: 10))
        .foregroundStyle(.black)
    }

    private var pasteBar: some View {
        HStack(spacing: 10) {
            Text("Pasting '\(controller.ghostBlueprint?.name ?? "")'")
                .font(.headline)
            Spacer()
            Button("Rotate") { controller.ghostYaw = (controller.ghostYaw + 1) % 4 }
                .buttonStyle(.bordered)
            Button("Cancel") { controller.cancelPaste() }
                .buttonStyle(.bordered)
            Button("Place it") { controller.confirmPaste() }
                .buttonStyle(.borderedProminent)
        }
        .padding(10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
    }

    private var copyHintBar: some View {
        HStack {
            Text("Copy: first corner set — tap the opposite corner of the area.")
            Spacer()
            Button("Cancel") { controller.cancelCopy() }
        }
        .padding(10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
    }

    private var quickMaterials: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Button { activeSheet = .materials } label: {
                    Label("All materials", systemImage: "magnifyingglass")
                        .frame(minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                Button { activeSheet = .components } label: {
                    Label(controller.componentKind?.displayName ?? "Component: none",
                          systemImage: "cpu")
                        .frame(minHeight: 44)
                }
                .buttonStyle(.bordered)
                Button { activeSheet = .blueprints } label: {
                    Label("Designs", systemImage: "square.grid.3x3")
                        .frame(minHeight: 44)
                }
                .buttonStyle(.bordered)
                Button { activeSheet = .scenarios } label: {
                    Label("Scenarios", systemImage: "flask")
                        .frame(minHeight: 44)
                }
                .buttonStyle(.bordered)
                ForEach(quickKeys, id: \.self) { key in
                    let id = MaterialDB.id(forKey: key)!
                    let def = MaterialDB.def(id)
                    Button {
                        controller.selectedMaterial = id
                        if controller.tool == .paste || controller.tool == .copy { controller.tool = .place }
                    } label: {
                        HStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: 4)
                                .fill(Color(red: Double(def.colorR), green: Double(def.colorG), blue: Double(def.colorB)))
                                .frame(width: 22, height: 22)
                                .overlay(RoundedRectangle(cornerRadius: 4).stroke(.primary.opacity(0.4)))
                            Text(def.name)
                        }
                        .frame(minHeight: 44)
                        .padding(.horizontal, 6)
                    }
                    .buttonStyle(.bordered)
                    .tint(controller.selectedMaterial == id ? .accentColor : .secondary)
                    .onLongPressGesture { controller.inspectMaterial(id) }
                }
            }
        }
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
    }

    private var toolBar: some View {
        HStack(spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(Tool.allCases) { t in
                        Button {
                            controller.tool = t
                            if t == .paste && controller.ghostBlueprint == nil {
                                activeSheet = .blueprints
                                controller.notice = "Paste: pick a design first, then tap a surface to preview it."
                            }
                            if t == .copy {
                                controller.notice = "Copy: tap one corner of an area, then the opposite corner."
                            }
                        } label: {
                            VStack(spacing: 2) {
                                Image(systemName: t.symbol)
                                Text(t.label).font(.caption)
                            }
                            .frame(minWidth: 52, minHeight: 48)
                        }
                        .buttonStyle(.bordered)
                        .tint(controller.tool == t ? .accentColor : .secondary)
                    }
                }
            }
            Button { controller.undoAction() } label: {
                VStack(spacing: 2) { Image(systemName: "arrow.uturn.backward"); Text("Undo").font(.caption) }
                    .frame(minWidth: 52, minHeight: 48)
            }
            .buttonStyle(.bordered)
            Button { controller.redoAction() } label: {
                VStack(spacing: 2) { Image(systemName: "arrow.uturn.forward"); Text("Redo").font(.caption) }
                    .frame(minWidth: 52, minHeight: 48)
            }
            .buttonStyle(.bordered)
            Button { controller.clearDebris() } label: {
                VStack(spacing: 2) { Image(systemName: "trash"); Text("Debris").font(.caption) }
                    .frame(minWidth: 52, minHeight: 48)
            }
            .buttonStyle(.bordered)
        }
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
    }

    // MARK: - Vehicle panel

    private var vehiclePanel: some View {
        VStack(spacing: 6) {
            HStack {
                Text("Driving").font(.headline)
                if let b = controller.possessedBody {
                    Text(String(format: "%.0f kg · %.1f m/s · power %.0f%%",
                                b.mass, b.velocity.length, b.powerFactor * 100))
                        .font(.footnote)
                }
                Spacer()
                Button("Fire") { controller.fireOnce() }
                    .buttonStyle(.borderedProminent)
                Button("Release") { controller.releasePossession() }
                    .buttonStyle(.bordered)
            }
            HStack(spacing: 14) {
                VStack {
                    Text("Throttle").font(.caption)
                    Slider(value: Binding(get: { Double(controller.throttle) },
                                          set: { controller.throttle = Float($0) }), in: -1...1)
                    Button("Stop") { controller.throttle = 0; controller.steer = 0 }
                }
                VStack {
                    Text("Steer").font(.caption)
                    Slider(value: Binding(get: { Double(controller.steer) },
                                          set: { controller.steer = Float($0) }), in: -1...1)
                }
                VStack {
                    Text("Pitch").font(.caption)
                    HStack {
                        holdButton("▲", value: 1) { controller.pitchIn = $0 }
                        holdButton("▼", value: -1) { controller.pitchIn = $0 }
                    }
                }
                VStack {
                    Text("Roll").font(.caption)
                    HStack {
                        holdButton("◀", value: -1) { controller.rollIn = $0 }
                        holdButton("▶", value: 1) { controller.rollIn = $0 }
                    }
                }
                VStack {
                    Text("Yaw").font(.caption)
                    HStack {
                        holdButton("⟲", value: -1) { controller.yawIn = $0 }
                        holdButton("⟳", value: 1) { controller.yawIn = $0 }
                    }
                }
            }
        }
        .padding(10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    private func holdButton(_ label: String, value: Float, set: @escaping (Float) -> Void) -> some View {
        Button(label) {}
            .buttonStyle(.bordered)
            .frame(minWidth: 44, minHeight: 44)
            .onLongPressGesture(minimumDuration: 0.05, pressing: { pressing in
                set(pressing ? value : 0)
            }, perform: {})
    }

    // MARK: - Inspector card

    private func inspectorCard(_ info: InspectInfo) -> some View {
        VStack {
            Spacer()
            HStack {
                Spacer()
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(info.title).font(.headline)
                        Spacer()
                        Button { controller.inspected = nil } label: { Image(systemName: "xmark.circle") }
                    }
                    ForEach(info.lines, id: \.self) { line in Text(line).font(.footnote) }
                    if let mid = info.materialId {
                        Button("Build with this material") {
                            controller.selectedMaterial = mid
                            controller.inspected = nil
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                .padding(12)
                .frame(maxWidth: 340)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            }
        }
        .padding(10)
    }

    // MARK: - Sheets

    private var designsSheet: some View {
        NavigationStack {
            List {
                Section {
                    Text("Two steps: (1) pick a design below — the Paste tool activates; (2) tap a surface in the world to see a ghost preview, then tap Place. To copy something you built, use the Copy tool: tap two opposite corners.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("Prebuilt designs") {
                    ForEach(Prebuilts.all, id: \.name) { bp in
                        Button {
                            controller.selectBlueprintForPaste(bp)
                            activeSheet = nil
                        } label: {
                            HStack {
                                Text(bp.name)
                                Spacer()
                                Text("\(bp.entries.count) voxels").foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                if !controller.userBlueprints.isEmpty {
                    Section("My copied designs") {
                        ForEach(controller.userBlueprints, id: \.name) { bp in
                            Button {
                                controller.selectBlueprintForPaste(bp)
                                activeSheet = nil
                            } label: {
                                HStack {
                                    Text(bp.name)
                                    Spacer()
                                    Text("\(bp.entries.count) voxels").foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                Section("Copy your own") {
                    Button {
                        controller.tool = .copy
                        activeSheet = nil
                        controller.notice = "Copy: tap one corner of an area, then the opposite corner."
                    } label: {
                        Label("Start copying an area", systemImage: "doc.on.doc")
                    }
                    Text("Designs are built at 0.25 m per voxel — copies of things built before v1.1 come out at half the physical size they had at 0.5 m.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Designs (Copy & Paste)")
        }
    }

    private var scenariosSheet: some View {
        NavigationStack {
            List {
                Section {
                    Text("Testing-mode presets (§13). Loading one resets the world.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                ForEach(Scenario.allCases) { scenario in
                    Button {
                        controller.loadScenario(scenario)
                        activeSheet = nil
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(scenario.title).font(.headline)
                            Text(scenario.detail).font(.footnote).foregroundStyle(.secondary)
                        }
                        .frame(minHeight: 52)
                    }
                }
            }
            .navigationTitle("Scenarios")
        }
    }

    private var eventsSheet: some View {
        NavigationStack {
            List(controller.sim.events.events.reversed(), id: \.id) { e in
                HStack(alignment: .top, spacing: 8) {
                    Text(String(format: "%.0fs", e.time))
                        .font(.footnote.monospaced()).foregroundStyle(.secondary)
                    Text(e.message)
                }
            }
            .navigationTitle("Event history")
        }
    }

    private var settingsSheet: some View {
        NavigationStack {
            Form {
                Section("Simulation") {
                    HStack {
                        Text("Speed")
                        Slider(value: Binding(get: { Double(controller.settings.timeScale) },
                                              set: { controller.settings.timeScale = Float($0) }),
                               in: 0.1...2, step: 0.1)
                        Text(String(format: "%.1f×", controller.settings.timeScale))
                    }
                    Toggle("Paused", isOn: $controller.settings.paused)
                }
                Section("Controls") {
                    HStack {
                        Text("Look sensitivity")
                        Slider(value: Binding(get: { Double(controller.settings.lookSensitivity) },
                                              set: { controller.settings.lookSensitivity = Float($0) }),
                               in: 0.4...2, step: 0.1)
                        Text(String(format: "%.1f×", controller.settings.lookSensitivity))
                    }
                    Toggle("Precision placement (slower, finer control)", isOn: $controller.settings.precisionMode)
                }
                Section("Debris cleanup (§12)") {
                    HStack {
                        Text("Debris limit")
                        Slider(value: Binding(get: { Double(controller.settings.debrisCap) },
                                              set: { controller.settings.debrisCap = Int($0) }),
                               in: 500...8000, step: 500)
                        Text("\(controller.settings.debrisCap)")
                    }
                    Toggle("Auto-remove debris far from view", isOn: $controller.settings.autoCleanup)
                }
                Section("Effects") {
                    Toggle("Particles", isOn: $controller.settings.particlesEnabled)
                    Toggle("Diagnostics overlay", isOn: $controller.settings.showDiagnostics)
                }
                Section("About") {
                    Text("Voxel Sandbox — a physically reactive voxel construction sandbox. Every material in the catalog is simulated with its documented properties (some values are class-based approximations; see PROGRESS.md in the project repo).")
                        .font(.footnote)
                }
            }
            .navigationTitle("Settings")
        }
    }

    private var componentSheet: some View {
        NavigationStack {
            List {
                Button {
                    controller.componentKind = nil
                    activeSheet = nil
                } label: {
                    HStack {
                        Text("None — plain voxel")
                        Spacer()
                        if controller.componentKind == nil { Image(systemName: "checkmark") }
                    }
                }
                Section("Parts (placed with the Place tool)") {
                    ForEach(ComponentKind.allCases, id: \.self) { kind in
                        Button {
                            controller.componentKind = kind
                            controller.tool = .place
                            activeSheet = nil
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack {
                                    Text(kind.displayName)
                                    Spacer()
                                    if controller.componentKind == kind { Image(systemName: "checkmark") }
                                }
                                Text(componentSubtitle(kind))
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                            .frame(minHeight: 52)
                        }
                    }
                }
                if controller.componentKind != nil {
                    Section("Placement settings (apply to the next parts you place)") {
                        Picker("Facing", selection: $controller.componentFacing) {
                            Text("Forward (+Z)").tag(Direction.posZ)
                            Text("Back (−Z)").tag(Direction.negZ)
                            Text("Right (+X)").tag(Direction.posX)
                            Text("Left (−X)").tag(Direction.negX)
                            Text("Up (+Y)").tag(Direction.posY)
                            Text("Down (−Y)").tag(Direction.negY)
                        }
                        HStack {
                            Text("Power")
                            Slider(value: $controller.componentPower, in: 100...12000, step: 100)
                            Text("\(Int(controller.componentPower)) W")
                        }
                        Text("The part is built from your currently selected material — steel or aluminium for machines (both conduct power), rubber for wheels. Facing is the direction a thruster/propeller pushes, or the way a weapon fires.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("Components")
        }
    }

    private func componentSubtitle(_ kind: ComponentKind) -> String {
        switch kind {
        case .blaster:
            return "Game tool. Bolt ≈ \(String(format: "%.1f", WeaponSpec.boltEnergyKJ(power: controller.componentPower))) kJ per hit. " + kind.info
        case .cannon:
            return "Game tool. Shell ≈ \(Int(WeaponSpec.shellEnergyKJ(power: controller.componentPower))) kJ. " + kind.info
        case .blastCharge:
            return "Game tool. Blast ≈ \(Int(WeaponSpec.blastPowerKJ(powerSetting: controller.componentPower))) kJ, radius \(String(format: "%.1f", WeaponSpec.blastRadius)) m. " + kind.info
        default:
            return kind.info
        }
    }
}

/// Naming sheet for the Copy flow: appears when both corners are picked.
struct CopyNameSheet: View {
    @ObservedObject var controller: GameController
    @State private var name = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Name your copy") {
                    TextField("Design name", text: $name)
                    Text("It will appear under Designs → My copied designs, ready to paste.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Button("Save copy") {
                    controller.finishCopy(name: name)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                Button("Discard", role: .destructive) {
                    controller.cancelCopy()
                    dismiss()
                }
            }
            .navigationTitle("Copy area")
            .onDisappear {
                // Swiped away without saving: drop the pending selection.
                if controller.copyReadyToName { controller.cancelCopy() }
            }
        }
    }
}

/// Full material catalog browser: ALL 118 elements + ALL compounds,
/// elements grouped by periodic group, compounds by class, with
/// full-text search and the property inspector for every entry (§13).
struct MaterialBrowser: View {
    @ObservedObject var controller: GameController
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss

    private var results: [MaterialDef] { MaterialDB.search(query) }

    var body: some View {
        NavigationStack {
            List {
                if !query.isEmpty {
                    Section("Results (\(results.count))") {
                        ForEach(results, id: \.id) { def in row(def) }
                    }
                } else {
                    Section {
                        Text("The complete catalog: 118 elements + 46 compounds. Tap to build with a material; swipe a row for its full property sheet.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    ForEach(PeriodicGroup.allCases, id: \.self) { group in
                        let items = MaterialDB.all.filter {
                            $0.atomicNumber > 0 && MaterialDB.periodicGroup(of: $0) == group
                        }
                        if !items.isEmpty {
                            Section("\(group.rawValue) (\(items.count))") {
                                ForEach(items, id: \.id) { def in row(def) }
                            }
                        }
                    }
                    ForEach(MaterialCategory.allCases, id: \.self) { cat in
                        let items = MaterialDB.all.filter { $0.atomicNumber == 0 && $0.category == cat }
                        if !items.isEmpty {
                            Section("\(cat.rawValue) (\(items.count))") {
                                ForEach(items, id: \.id) { def in row(def) }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Materials (\(MaterialDB.all.count))")
            .searchable(text: $query, prompt: "Search name, formula, key")
        }
    }

    private func row(_ def: MaterialDef) -> some View {
        Button {
            controller.selectedMaterial = def.id
            if controller.tool == .paste || controller.tool == .copy { controller.tool = .place }
            dismiss()
        } label: {
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 5)
                    .fill(Color(red: Double(def.colorR), green: Double(def.colorG), blue: Double(def.colorB)))
                    .frame(width: 30, height: 30)
                    .overlay(RoundedRectangle(cornerRadius: 5).stroke(.primary.opacity(0.4)))
                VStack(alignment: .leading) {
                    Text(def.atomicNumber > 0 ? "\(def.name) (\(def.atomicNumber))" : def.name)
                    Text("\(def.formula) · \(Int(def.density)) kg/m³ · toughness \(String(format: "%.1f", def.toughness)) kJ · \(def.phase.rawValue)")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Spacer()
                if controller.selectedMaterial == def.id {
                    Image(systemName: "checkmark.circle.fill")
                }
            }
            .frame(minHeight: 48)
        }
        .swipeActions(edge: .trailing) {
            Button { controller.inspectMaterial(def.id) } label: {
                Label("Info", systemImage: "info.circle")
            }
        }
    }
}

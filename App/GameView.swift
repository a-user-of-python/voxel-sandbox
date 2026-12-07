import SwiftUI

struct GameView: View {
    @StateObject var controller = GameController()
    @State private var showMaterials = false
    @State private var showBlueprints = false
    @State private var showEvents = false
    @State private var showSettings = false
    @State private var showComponents = false
    @State private var blueprintName = ""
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
                quickMaterials
                toolBar
            }
            .padding(8)
            if let info = controller.inspected { inspectorCard(info) }
        }
        .sheet(isPresented: $showMaterials) { MaterialBrowser(controller: controller) }
        .sheet(isPresented: $showBlueprints) { blueprintSheet }
        .sheet(isPresented: $showEvents) { eventsSheet }
        .sheet(isPresented: $showSettings) { settingsSheet }
        .sheet(isPresented: $showComponents) { componentSheet }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { controller.saveWorldOnBackground() }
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
            Button { showEvents = true } label: { Label("Events", systemImage: "list.bullet") }
            Button { showSettings = true } label: { Label("Settings", systemImage: "gearshape") }
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
    }

    private var diagnostics: some View {
        let s = controller.stats
        return HStack {
            Text(String(format: "FPS %.0f · frame %.1f ms · physics %.1f ms · chunks %d · voxels %d · bodies %d · particles %d · t=%.0fs",
                        s.fps, s.frameMs, s.physicsMs, s.chunks, s.voxels, s.bodies, s.particles, controller.sim.time))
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

    private var quickMaterials: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Button { showMaterials = true } label: {
                    Label("All materials", systemImage: "magnifyingglass")
                        .frame(minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                Button { showComponents = true } label: {
                    Label(controller.componentKind?.displayName ?? "Component: none",
                          systemImage: "cpu")
                        .frame(minHeight: 44)
                }
                .buttonStyle(.bordered)
                Button { showBlueprints = true } label: {
                    Label("Blueprints", systemImage: "square.grid.3x3")
                        .frame(minHeight: 44)
                }
                .buttonStyle(.bordered)
                ForEach(quickKeys, id: \.self) { key in
                    let id = MaterialDB.id(forKey: key)!
                    let def = MaterialDB.def(id)
                    Button {
                        controller.selectedMaterial = id
                        if controller.tool == .stamp { controller.tool = .place }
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
            ForEach(Tool.allCases) { t in
                Button {
                    controller.tool = t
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
            Spacer()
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

    private var blueprintSheet: some View {
        NavigationStack {
            List {
                Section("Prebuilt") {
                    ForEach(Prebuilts.all, id: \.name) { bp in
                        Button {
                            controller.selectedBlueprint = bp
                            controller.tool = .stamp
                            showBlueprints = false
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
                    Section("My blueprints") {
                        ForEach(controller.userBlueprints, id: \.name) { bp in
                            Button {
                                controller.selectedBlueprint = bp
                                controller.tool = .stamp
                                showBlueprints = false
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
                Section("Stamp options") {
                    Stepper("Rotation: \(controller.stampYaw * 90)°", value: $controller.stampYaw, in: 0...3)
                    Text("Tap a surface with the Stamp tool to place '\(controller.selectedBlueprint.name)'. The selected material becomes the primary material.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("Capture a design") {
                    TextField("Blueprint name", text: $blueprintName)
                    Button("Capture 7×4×7 around the highlighted voxel") {
                        controller.captureBlueprintAroundHighlight(name: blueprintName)
                        showBlueprints = false
                    }
                }
            }
            .navigationTitle("Blueprints")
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
                    showComponents = false
                } label: {
                    HStack {
                        Text("None — plain voxel")
                        Spacer()
                        if controller.componentKind == nil { Image(systemName: "checkmark") }
                    }
                }
                ForEach(ComponentKind.allCases, id: \.self) { kind in
                    Button {
                        controller.componentKind = kind
                        controller.tool = .place
                        showComponents = false
                    } label: {
                        HStack {
                            Text(kind.displayName)
                            Spacer()
                            if controller.componentKind == kind { Image(systemName: "checkmark") }
                        }
                    }
                }
                if controller.componentKind != nil {
                    Section("Placement") {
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
                        Text("With a component selected, the Place tool attaches it to the placed voxel. Thruster/propeller facing is the direction it pushes the vehicle.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("Components")
        }
    }
}

/// Full material catalog browser with search and categories (spec §13).
struct MaterialBrowser: View {
    @ObservedObject var controller: GameController
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss

    private var filtered: [MaterialDef] {
        MaterialDB.all.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query)
            || $0.key.localizedCaseInsensitiveContains(query)
            || $0.formula.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(MaterialCategory.allCases, id: \.self) { cat in
                    let items = filtered.filter { $0.category == cat }
                    if !items.isEmpty {
                        Section(cat.rawValue) {
                            ForEach(items, id: \.id) { def in
                                Button {
                                    controller.selectedMaterial = def.id
                                    if controller.tool == .stamp { controller.tool = .place }
                                    dismiss()
                                } label: {
                                    HStack(spacing: 10) {
                                        RoundedRectangle(cornerRadius: 5)
                                            .fill(Color(red: Double(def.colorR), green: Double(def.colorG), blue: Double(def.colorB)))
                                            .frame(width: 30, height: 30)
                                            .overlay(RoundedRectangle(cornerRadius: 5).stroke(.primary.opacity(0.4)))
                                        VStack(alignment: .leading) {
                                            Text(def.name)
                                            Text("\(def.formula) · \(Int(def.density)) kg/m³ · toughness \(String(format: "%.1f", def.toughness)) kJ")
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
                    }
                }
            }
            .navigationTitle("Materials (\(MaterialDB.all.count))")
            .searchable(text: $query, prompt: "Search name, formula, key")
        }
    }
}

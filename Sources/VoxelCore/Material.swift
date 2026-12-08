// Material.swift — data-driven material definitions (spec §4).
//
// Every material in the game is a row in a table: the 118 chemical elements
// (ElementData.swift) plus common compounds and engineering materials
// (CompoundData.swift). Simulation systems read properties from these rows;
// adding a material never requires engine changes.
//
// Values are grounded in published data where that is practical (density,
// melting/boiling points, thermal conductivity). Mechanical strengths for
// pure elements are class-based approximations (documented in
// ElementData.swift) — the game is a sandbox, not an engineering predictor.

import Foundation

public enum Phase: String, Codable, CaseIterable {
    case solid, liquid, gas
}

public enum MaterialCategory: String, Codable, CaseIterable {
    case elementMetal = "Metals (elements)"
    case elementNonmetal = "Non-metals (elements)"
    case elementMetalloid = "Metalloids"
    case alloy = "Alloys"
    case compound = "Compounds"
    case mineral = "Minerals & stone"
    case organic = "Organic & wood"
    case engineering = "Engineering materials"
    case fluid = "Fluids"
    case gas = "Gases"
}

public struct MaterialDef: Codable, Equatable, Identifiable {
    public var id: UInt16 = 0            // assigned by MaterialDB; 0 = air (no def)
    public var key: String               // stable identifier used in saves
    public var name: String
    public var formula: String           // chemical formula or composition note
    public var category: MaterialCategory
    public var atomicNumber: Int         // 0 for non-elements
    public var phase: Phase              // reference phase at 293 K
    public var colorR: Float, colorG: Float, colorB: Float
    public var density: Float            // kg/m^3
    public var hardness: Float           // 0...1 normalised (Mohs/10 for solids)
    public var compressiveStrength: Float // MPa
    public var tensileStrength: Float     // MPa
    public var youngsModulus: Float       // GPa
    public var brittleness: Float         // 0 = ductile, 1 = shatters
    /// Impact energy (kJ) a single voxel absorbs before fracturing.
    /// Gameplay-scaled from strength data; see PROGRESS.md.
    public var toughness: Float
    public var friction: Float            // 0...1
    public var restitution: Float         // 0...1 bounciness
    public var thermalConductivity: Float // W/(m·K)
    public var specificHeat: Float        // J/(kg·K)
    public var meltingPoint: Float?       // K
    public var boilingPoint: Float?       // K
    public var ignitionPoint: Float?      // K (auto-ignition, abstracted)
    public var flammability: Float        // 0...1
    public var electricalConductivity: Float // S/m, approximate
    public var granular: Bool             // sand-like cellular behaviour
    public var transparent: Bool          // rendered in the transparent pass
    public var radioactive: Bool
    /// Temperature (K) assigned when the player places this material
    /// (e.g. lava is placed hot). nil = ambient.
    public var placementTemperature: Float?
    /// Phase-change product overrides: when this material melts/freezes/boils/
    /// condenses it may become a *different* material (ice -> water). When nil,
    /// the thermal system uses a per-voxel phase override of the same material.
    public var meltProductKey: String?
    public var freezeProductKey: String?
    public var boilProductKey: String?
    public var condenseProductKey: String?

    public var color: (r: Float, g: Float, b: Float) { (colorR, colorG, colorB) }
    /// Mass of one voxel (voxel edge = World.voxelSize metres).
    public var voxelMass: Float { density * World.voxelVolume }

    public init(key: String, name: String, formula: String, category: MaterialCategory,
                atomicNumber: Int = 0, phase: Phase = .solid,
                colorR: Float, colorG: Float, colorB: Float,
                density: Float, hardness: Float, compressiveStrength: Float,
                tensileStrength: Float, youngsModulus: Float, brittleness: Float,
                toughness: Float, friction: Float, restitution: Float,
                thermalConductivity: Float, specificHeat: Float,
                meltingPoint: Float? = nil, boilingPoint: Float? = nil,
                ignitionPoint: Float? = nil, flammability: Float = 0,
                electricalConductivity: Float = 0, granular: Bool = false,
                transparent: Bool = false, radioactive: Bool = false,
                placementTemperature: Float? = nil,
                meltProductKey: String? = nil, freezeProductKey: String? = nil,
                boilProductKey: String? = nil, condenseProductKey: String? = nil) {
        self.key = key; self.name = name; self.formula = formula
        self.category = category; self.atomicNumber = atomicNumber; self.phase = phase
        self.colorR = colorR; self.colorG = colorG; self.colorB = colorB
        self.density = density; self.hardness = hardness
        self.compressiveStrength = compressiveStrength; self.tensileStrength = tensileStrength
        self.youngsModulus = youngsModulus; self.brittleness = brittleness
        self.toughness = toughness; self.friction = friction; self.restitution = restitution
        self.thermalConductivity = thermalConductivity; self.specificHeat = specificHeat
        self.meltingPoint = meltingPoint; self.boilingPoint = boilingPoint
        self.ignitionPoint = ignitionPoint; self.flammability = flammability
        self.electricalConductivity = electricalConductivity; self.granular = granular
        self.transparent = transparent; self.radioactive = radioactive
        self.placementTemperature = placementTemperature
        self.meltProductKey = meltProductKey; self.freezeProductKey = freezeProductKey
        self.boilProductKey = boilProductKey; self.condenseProductKey = condenseProductKey
    }
}

/// The material database. Index 0 is reserved for air/empty (no definition).
public enum MaterialDB {
    public static let air: UInt16 = 0

    public static let all: [MaterialDef] = {
        var defs: [MaterialDef] = []
        defs += ElementData.definitions()
        defs += CompoundData.definitions()
        for i in defs.indices { defs[i].id = UInt16(i + 1) }
        return defs
    }()

    private static let byKey: [String: MaterialDef] = {
        Dictionary(uniqueKeysWithValues: all.map { ($0.key, $0) })
    }()

    public static func def(_ id: UInt16) -> MaterialDef {
        precondition(id >= 1 && Int(id) <= all.count, "invalid material id \(id)")
        return all[Int(id) - 1]
    }
    public static func id(forKey key: String) -> UInt16? { byKey[key]?.id }
    public static func def(forKey key: String) -> MaterialDef? { byKey[key] }
    public static var count: Int { all.count }
    public static func isSolid(_ id: UInt16) -> Bool { id != air && def(id).phase == .solid }

    /// Full-text search over name, formula and key ("aluminum" accepted
    /// as a spelling of aluminium).
    public static func search(_ query: String) -> [MaterialDef] {
        let q = query.lowercased()
        if q.isEmpty { return all }
        let needle = q == "aluminum" ? "aluminium" : q
        return all.filter {
            $0.name.lowercased().contains(needle) || $0.formula.lowercased().contains(needle)
                || $0.key.contains(needle)
        }
    }

    // MARK: - Periodic grouping (material browser sections, v1.1)

    /// Periodic-table group of an element, from its atomic number. The
    /// browser groups the 118 elements by these; compounds keep their
    /// MaterialCategory class sections.
    public static func periodicGroup(atomicNumber z: Int) -> PeriodicGroup? {
        switch z {
        case 3, 11, 19, 37, 55, 87: return .alkaliMetal
        case 4, 12, 20, 38, 56, 88: return .alkalineEarthMetal
        case 21...30, 39...48, 72...80, 104...112: return .transitionMetal
        case 13, 31, 49, 50, 81, 82, 83, 84, 113, 114, 115, 116: return .postTransitionMetal
        case 5, 14, 32, 33, 51, 52: return .metalloid
        case 1, 6, 7, 8, 15, 16, 34: return .reactiveNonmetal
        case 9, 17, 35, 53, 85, 117: return .halogen
        case 2, 10, 18, 36, 54, 86, 118: return .nobleGas
        case 57...71: return .lanthanide
        case 89...103: return .actinide
        default: return nil
        }
    }
    public static func periodicGroup(of def: MaterialDef) -> PeriodicGroup? {
        def.atomicNumber > 0 ? periodicGroup(atomicNumber: def.atomicNumber) : nil
    }
}

/// Browser sections for the element half of the catalog.
public enum PeriodicGroup: String, CaseIterable {
    case alkaliMetal = "Alkali metals"
    case alkalineEarthMetal = "Alkaline earth metals"
    case transitionMetal = "Transition metals"
    case postTransitionMetal = "Post-transition metals"
    case metalloid = "Metalloids"
    case reactiveNonmetal = "Reactive non-metals"
    case halogen = "Halogens"
    case nobleGas = "Noble gases"
    case lanthanide = "Lanthanides"
    case actinide = "Actinides"
}

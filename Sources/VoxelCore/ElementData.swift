// ElementData.swift — the periodic table as material definitions (spec §4).
//
// Density, melting and boiling points are published values (rounded).
// For the heaviest synthetic elements several values are literature
// estimates or unknown (0 below -> nil); those rows are approximations and
// are flagged in PROGRESS.md. Mechanical strengths of pure elements are
// class-based approximations derived from Mohs hardness and density —
// pure elements are rarely structural in reality, and the game needs
// *plausible, distinct* behaviour, not engineering data. Compounds in
// CompoundData.swift carry hand-tuned values instead.

import Foundation

public enum ElementData {
    enum Cls { case metal, nonmetal, metalloid, nobleGas, halogen }

    struct Row {
        var z: Int; var sym: String; var name: String
        var density: Float; var melt: Float; var boil: Float // K, 0 = unknown
        var mohs: Float; var color: UInt32; var phase: Phase; var cls: Cls
    }

    static let rows: [Row] = [
        r(1,"H","Hydrogen",0.09,14,20,0,0xD9EFFF,.gas,.nonmetal),
        r(2,"He","Helium",0.18,1,4,0,0xE8E8F0,.gas,.nobleGas),
        r(3,"Li","Lithium",534,454,1603,0.6,0xC0C4CC,.solid,.metal),
        r(4,"Be","Beryllium",1850,1560,2742,5.5,0x9BA39B,.solid,.metal),
        r(5,"B","Boron",2080,2349,4200,9.3,0x3A3A3A,.solid,.metalloid),
        r(6,"C","Carbon (graphite)",2267,3823,4098,1.5,0x2B2B2B,.solid,.nonmetal),
        r(7,"N","Nitrogen",1.25,63,77,0,0xDCE9F7,.gas,.nonmetal),
        r(8,"O","Oxygen",1.43,55,90,0,0xD4ECF7,.gas,.nonmetal),
        r(9,"F","Fluorine",1.7,54,85,0,0xE4F0B0,.gas,.halogen),
        r(10,"Ne","Neon",0.9,25,27,0,0xF0E6F5,.gas,.nobleGas),
        r(11,"Na","Sodium",968,371,1156,0.5,0xD8DCE2,.solid,.metal),
        r(12,"Mg","Magnesium",1738,923,1363,2.5,0xC9CDD2,.solid,.metal),
        r(13,"Al","Aluminium",2700,933,2792,2.75,0xD7DBDE,.solid,.metal),
        r(14,"Si","Silicon",2330,1687,3538,6.5,0x6E7276,.solid,.metalloid),
        r(15,"P","Phosphorus",1823,317,554,0.5,0xF2E8C9,.solid,.nonmetal),
        r(16,"S","Sulfur",2070,388,718,2.0,0xF7D038,.solid,.nonmetal),
        r(17,"Cl","Chlorine",3.2,172,239,0,0xC9E265,.gas,.halogen),
        r(18,"Ar","Argon",1.78,84,87,0,0xE4E4EE,.gas,.nobleGas),
        r(19,"K","Potassium",862,337,1032,0.4,0xDCD4E6,.solid,.metal),
        r(20,"Ca","Calcium",1550,1115,1757,1.75,0xD5D0C2,.solid,.metal),
        r(21,"Sc","Scandium",2985,1814,3109,3.0,0xCFCFC8,.solid,.metal),
        r(22,"Ti","Titanium",4506,1941,3560,6.0,0xB9BDC2,.solid,.metal),
        r(23,"V","Vanadium",6110,2183,3680,6.0,0xA8ADB3,.solid,.metal),
        r(24,"Cr","Chromium",7190,2180,2944,8.5,0xC4C9CE,.solid,.metal),
        r(25,"Mn","Manganese",7210,1519,2334,6.0,0xB0A8A0,.solid,.metal),
        r(26,"Fe","Iron",7874,1811,3134,4.0,0x8A8D8F,.solid,.metal),
        r(27,"Co","Cobalt",8900,1768,3200,5.0,0x9AA3B0,.solid,.metal),
        r(28,"Ni","Nickel",8908,1728,3186,4.0,0xB9BBA6,.solid,.metal),
        r(29,"Cu","Copper",8960,1358,2835,3.0,0xB87333,.solid,.metal),
        r(30,"Zn","Zinc",7140,693,1180,2.5,0xBFC5CC,.solid,.metal),
        r(31,"Ga","Gallium",5910,303,2673,1.5,0xC9CED4,.solid,.metal),
        r(32,"Ge","Germanium",5323,1211,3106,6.0,0x8E9399,.solid,.metalloid),
        r(33,"As","Arsenic",5727,1090,1090,3.5,0x7E8288,.solid,.metalloid),
        r(34,"Se","Selenium",4819,494,958,2.0,0x9C4A38,.solid,.nonmetal),
        r(35,"Br","Bromine",3120,266,332,0,0x8C3B12,.liquid,.halogen),
        r(36,"Kr","Krypton",3.75,116,120,0,0xE6E6F0,.gas,.nobleGas),
        r(37,"Rb","Rubidium",1532,313,961,0.3,0xDCD2E0,.solid,.metal),
        r(38,"Sr","Strontium",2630,1050,1655,1.5,0xD8CFC0,.solid,.metal),
        r(39,"Y","Yttrium",4472,1799,3609,3.0,0xC9C9C2,.solid,.metal),
        r(40,"Zr","Zirconium",6511,2128,4682,5.0,0xBFC4C9,.solid,.metal),
        r(41,"Nb","Niobium",8570,2750,5017,6.0,0xACB0B5,.solid,.metal),
        r(42,"Mo","Molybdenum",10280,2896,4912,5.5,0xB4B8BC,.solid,.metal),
        r(43,"Tc","Technetium",11000,2430,4538,5.0,0xB9BDC0,.solid,.metal),
        r(44,"Ru","Ruthenium",12370,2607,4423,6.5,0xC2C6CA,.solid,.metal),
        r(45,"Rh","Rhodium",12410,2237,3968,6.0,0xCCD0D4,.solid,.metal),
        r(46,"Pd","Palladium",12023,1828,3236,4.75,0xC6C2B8,.solid,.metal),
        r(47,"Ag","Silver",10490,1235,2435,2.5,0xE8E8EC,.solid,.metal),
        r(48,"Cd","Cadmium",8650,594,1040,2.0,0xBFC0B8,.solid,.metal),
        r(49,"In","Indium",7310,430,2345,1.2,0xCBD0D6,.solid,.metal),
        r(50,"Sn","Tin",7310,505,2875,1.5,0xD2D5D8,.solid,.metal),
        r(51,"Sb","Antimony",6697,904,1860,3.0,0xB9BCC0,.solid,.metalloid),
        r(52,"Te","Tellurium",6240,723,1261,2.25,0xC0B49C,.solid,.metalloid),
        r(53,"I","Iodine",4930,387,457,1.0,0x4A3A52,.solid,.nonmetal),
        r(54,"Xe","Xenon",5.9,161,165,0,0xE2E2F2,.gas,.nobleGas),
        r(55,"Cs","Caesium",1879,302,944,0.2,0xE6D9B8,.solid,.metal),
        r(56,"Ba","Barium",3510,1000,2170,1.25,0xCFC8B8,.solid,.metal),
        r(57,"La","Lanthanum",6162,1193,3737,2.5,0xC4C6C9,.solid,.metal),
        r(58,"Ce","Cerium",6770,1068,3716,2.5,0xC2C4C6,.solid,.metal),
        r(59,"Pr","Praseodymium",6770,1208,3793,2.0,0xC6C8BA,.solid,.metal),
        r(60,"Nd","Neodymium",7010,1297,3347,2.0,0xC4C2BC,.solid,.metal),
        r(61,"Pm","Promethium",7264,1315,3273,2.0,0xC0C4C2,.solid,.metal),
        r(62,"Sm","Samarium",7520,1345,2067,2.0,0xC8C6BC,.solid,.metal),
        r(63,"Eu","Europium",5244,1099,1802,2.0,0xCCC8BC,.solid,.metal),
        r(64,"Gd","Gadolinium",7901,1585,3546,2.0,0xC6C8CA,.solid,.metal),
        r(65,"Tb","Terbium",8219,1629,3503,2.0,0xC4C6C8,.solid,.metal),
        r(66,"Dy","Dysprosium",8551,1680,2840,2.0,0xC8CAC6,.solid,.metal),
        r(67,"Ho","Holmium",8797,1734,2993,2.0,0xCAC8C0,.solid,.metal),
        r(68,"Er","Erbium",9066,1770,3141,2.0,0xC6C4C0,.solid,.metal),
        r(69,"Tm","Thulium",9321,1818,2223,2.0,0xC2C4C2,.solid,.metal),
        r(70,"Yb","Ytterbium",6965,1097,1469,2.0,0xC8C8C2,.solid,.metal),
        r(71,"Lu","Lutetium",9841,1925,3675,2.6,0xC4C6CC,.solid,.metal),
        r(72,"Hf","Hafnium",13310,2506,4876,5.5,0xB8BCC0,.solid,.metal),
        r(73,"Ta","Tantalum",16650,3290,5731,6.5,0xB4B8BC,.solid,.metal),
        r(74,"W","Tungsten",19300,3695,5828,7.5,0xB0B4B8,.solid,.metal),
        r(75,"Re","Rhenium",21020,3459,5869,7.0,0xACB0B2,.solid,.metal),
        r(76,"Os","Osmium",22590,3306,5285,7.0,0xB8BCC4,.solid,.metal),
        r(77,"Ir","Iridium",22560,2719,4701,6.5,0xD8D4C4,.solid,.metal),
        r(78,"Pt","Platinum",21450,2041,4098,3.5,0xD9D9D2,.solid,.metal),
        r(79,"Au","Gold",19300,1337,3129,2.5,0xFFD24A,.solid,.metal),
        r(80,"Hg","Mercury",13534,234,630,0,0xC9CDD4,.liquid,.metal),
        r(81,"Tl","Thallium",11850,577,1746,1.2,0xBFC2C4,.solid,.metal),
        r(82,"Pb","Lead",11340,601,2022,1.5,0x777D84,.solid,.metal),
        r(83,"Bi","Bismuth",9780,545,1837,2.25,0xD8B8B0,.solid,.metal),
        r(84,"Po","Polonium",9196,527,1235,5.0,0xB4B8BA,.solid,.metal),
        r(85,"At","Astatine",7000,575,610,1.0,0x5A4A52,.solid,.halogen),
        r(86,"Rn","Radon",9.73,202,211,0,0xE0E0EE,.gas,.nobleGas),
        r(87,"Fr","Francium",1900,300,890,0.2,0xD8D2CE,.solid,.metal),
        r(88,"Ra","Radium",5500,973,2010,1.0,0xE4E2D2,.solid,.metal),
        r(89,"Ac","Actinium",10070,1323,3471,3.0,0xC2C6C8,.solid,.metal),
        r(90,"Th","Thorium",11724,2023,5061,3.0,0xAEB2B4,.solid,.metal),
        r(91,"Pa","Protactinium",15370,1841,4300,4.0,0xB2B6B8,.solid,.metal),
        r(92,"U","Uranium",19050,1405,4404,6.0,0xA8AEA6,.solid,.metal),
        r(93,"Np","Neptunium",20450,917,4273,5.0,0xACB0AE,.solid,.metal),
        r(94,"Pu","Plutonium",19816,912,3501,4.0,0xB0ACA4,.solid,.metal),
        r(95,"Am","Americium",13670,1449,2880,3.0,0xB8BCBA,.solid,.metal),
        r(96,"Cm","Curium",13510,1613,3383,3.0,0xBABCBC,.solid,.metal),
        r(97,"Bk","Berkelium",14790,1259,2900,3.0,0xB4B8B6,.solid,.metal),
        r(98,"Cf","Californium",15100,1173,1743,3.0,0xB6BAB8,.solid,.metal),
        r(99,"Es","Einsteinium",8840,1133,1269,3.0,0xC0C2C0,.solid,.metal),
        r(100,"Fm","Fermium",9700,1800,0,3.0,0xB8BAB6,.solid,.metal),
        r(101,"Md","Mendelevium",10300,1100,0,3.0,0xBABCB8,.solid,.metal),
        r(102,"No","Nobelium",9900,1100,0,3.0,0xB6B8BA,.solid,.metal),
        r(103,"Lr","Lawrencium",15600,1900,0,3.0,0xB2B4B6,.solid,.metal),
        r(104,"Rf","Rutherfordium",18100,2400,0,4.0,0xAEB0B2,.solid,.metal),
        r(105,"Db","Dubnium",29000,0,0,4.0,0xAAAEB0,.solid,.metal),
        r(106,"Sg","Seaborgium",35000,0,0,4.0,0xA8AAAE,.solid,.metal),
        r(107,"Bh","Bohrium",37000,0,0,4.0,0xA6A8AC,.solid,.metal),
        r(108,"Hs","Hassium",41000,0,0,4.0,0xA4A6AA,.solid,.metal),
        r(109,"Mt","Meitnerium",35000,0,0,4.0,0xA2A4A8,.solid,.metal),
        r(110,"Ds","Darmstadtium",34800,0,0,4.0,0xA0A2A6,.solid,.metal),
        r(111,"Rg","Roentgenium",28700,0,0,4.0,0x9EA0A4,.solid,.metal),
        r(112,"Cn","Copernicium",23100,0,0,3.0,0xC4C6C8,.solid,.metal),
        r(113,"Nh","Nihonium",16000,700,1400,2.0,0xC0C2C4,.solid,.metal),
        r(114,"Fl","Flerovium",14000,200,420,1.0,0xC6C8CA,.solid,.metal),
        r(115,"Mc","Moscovium",13500,670,1400,2.0,0xBEC0C2,.solid,.metal),
        r(116,"Lv","Livermorium",12900,700,1100,2.0,0xBCBEC0,.solid,.metal),
        r(117,"Ts","Tennessine",7200,700,883,1.0,0x6A5A62,.solid,.halogen),
        r(118,"Og","Oganesson",7000,325,450,0,0xE8E4EE,.solid,.nobleGas),
    ]

    private static func r(_ z: Int, _ sym: String, _ name: String, _ density: Float,
                          _ melt: Float, _ boil: Float, _ mohs: Float, _ color: UInt32,
                          _ phase: Phase, _ cls: Cls) -> Row {
        Row(z: z, sym: sym, name: name, density: density, melt: melt, boil: boil,
            mohs: mohs, color: color, phase: phase, cls: cls)
    }

    /// Published thermal conductivities (W/m·K) for the elements where they
    /// matter most; others fall back to a class estimate.
    private static let conductivity: [String: Float] = [
        "Ag": 429, "Cu": 401, "Au": 318, "Al": 237, "W": 173, "Mg": 156, "Si": 149,
        "Na": 142, "Mo": 139, "Zn": 116, "K": 102, "Co": 100, "Cr": 94, "Ni": 91,
        "Fe": 80, "Pt": 72, "Pd": 72, "Sn": 67, "Pb": 35, "U": 27, "B": 27,
        "Ti": 22, "Hg": 8.3, "Mn": 7.8, "C": 119, "H": 0.18, "He": 0.15,
    ]
    /// Published electrical conductivities (S/m) for common conductors.
    private static let eConductivity: [String: Float] = [
        "Ag": 6.3e7, "Cu": 6.0e7, "Au": 4.1e7, "Al": 3.5e7, "Ca": 2.9e7, "Mg": 2.3e7,
        "Na": 2.1e7, "Mo": 1.9e7, "W": 1.8e7, "Zn": 1.7e7, "Co": 1.6e7, "K": 1.4e7,
        "Ni": 1.4e7, "Fe": 1.0e7, "Pt": 9.4e6, "Sn": 9.1e6, "Cr": 7.9e6, "Pb": 4.8e6,
        "U": 3.6e6, "Ti": 2.4e6, "Hg": 1.0e6, "Mn": 6.2e5, "C": 2.0e5, "Ge": 2.0,
        "Si": 1.6e-3,
    ]

    public static func definitions() -> [MaterialDef] {
        rows.map { row in
            let cat: MaterialCategory
            switch row.cls {
            case .metal: cat = .elementMetal
            case .metalloid: cat = .elementMetalloid
            default: cat = .elementNonmetal
            }
            let isGas = row.phase == .gas
            let isLiquid = row.phase == .liquid
            // --- derived mechanical approximations (documented in PROGRESS.md)
            let hardness01 = max(0, min(1, row.mohs / 10))
            var compressive: Float = 0, tensile: Float = 0, youngs: Float = 0
            var brittleness: Float = 0.5, toughness: Float = 1, restitution: Float = 0.1
            if row.phase == .solid {
                switch row.cls {
                case .metal:
                    compressive = 25 + row.mohs * 48
                    tensile = compressive * 0.85
                    youngs = 12 + row.mohs * 38
                    brittleness = row.mohs >= 6 ? 0.45 : 0.2
                    toughness = 3 + hardness01 * 55
                    restitution = row.mohs >= 4 ? 0.3 : 0.12
                case .metalloid:
                    compressive = 60 + row.mohs * 60
                    tensile = compressive * 0.25
                    youngs = 20 + row.mohs * 22
                    brittleness = 0.9
                    toughness = 1.5 + hardness01 * 8
                    restitution = 0.15
                default:
                    compressive = 15 + row.mohs * 40
                    tensile = compressive * 0.3
                    youngs = 5 + row.mohs * 18
                    brittleness = 0.75
                    toughness = 1 + hardness01 * 6
                    restitution = 0.1
                }
            }
            let k = conductivity[row.sym] ?? (row.cls == .metal ? 40 : (isGas ? 0.03 : 0.4))
            let ec = eConductivity[row.sym] ?? (row.cls == .metal ? 5.0e6 : 0)
            let specificHeat: Float = isGas ? 1000 : (isLiquid ? 1800 : (row.cls == .metal ? 450 : 700))
            // Flammability/ignition for the few elements where it is iconic.
            var ignition: Float? = nil
            var flammability: Float = 0
            switch row.sym {
            case "H": ignition = 773; flammability = 1
            case "P": ignition = 305; flammability = 0.9
            case "S": ignition = 505; flammability = 0.5
            case "C": ignition = 975; flammability = 0.35
            case "Mg": ignition = 746; flammability = 0.5
            default: break
            }
            let radioactive = row.z == 43 || row.z == 61 || row.z >= 84
            return MaterialDef(
                key: "el_" + row.sym.lowercased(),
                name: row.name, formula: row.sym, category: cat,
                atomicNumber: row.z, phase: row.phase,
                colorR: Float((row.color >> 16) & 0xFF) / 255,
                colorG: Float((row.color >> 8) & 0xFF) / 255,
                colorB: Float(row.color & 0xFF) / 255,
                density: row.density, hardness: hardness01,
                compressiveStrength: compressive, tensileStrength: tensile,
                youngsModulus: youngs, brittleness: brittleness, toughness: toughness,
                friction: 0.45, restitution: restitution,
                thermalConductivity: k, specificHeat: specificHeat,
                meltingPoint: row.melt > 0 ? row.melt : nil,
                boilingPoint: row.boil > 0 ? row.boil : nil,
                ignitionPoint: ignition, flammability: flammability,
                electricalConductivity: ec,
                transparent: isGas, radioactive: radioactive
            )
        }
    }
}

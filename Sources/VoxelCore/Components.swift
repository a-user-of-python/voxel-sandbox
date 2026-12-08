// Components.swift — functional components attached to voxels (spec §5/§6).
//
// A component turns an ordinary voxel into a machine part: thrusters push,
// motors drive wheels and propellers, wings generate lift, batteries and
// wires form power networks, and so on. Components live on static-world
// voxels and on body voxels alike; the simulation systems (Vehicles,
// Electric, Projectiles) read them each tick.
//
// Game weapons (§7) exist only as abstract game components (blaster,
// cannon, blast charge) with invented game numbers. They carry no
// real-world design information of any kind.

import Foundation

public enum ComponentKind: String, Codable, CaseIterable {
    case thruster       // rocket/jet abstraction: force along -facing when powered
    case motor          // rotary drive: powers wheels & propellers on its network/axle
    case wheel          // ground wheel; driven if a motor shares the body network
    case propeller      // produces thrust from a motor's rotation
    case wing           // lift surface; `facing` = chord direction (forward)
    case controlSurface // applies control torque proportional to airspeed
    case battery        // stores charge, supplies its wire network
    case wire           // conductor linking a power network
    case toggleSwitch   // gates its wire network when off
    case lamp           // light emitter when powered (rendered emissive)
    case sensor         // reports speed/altitude of its body (UI readout)
    case seat           // control seat: possessing it drives the body
    case hinge          // revolute joint across this voxel's `facing` face
    case slider         // prismatic joint across this voxel's `facing` face
    case blastCharge    // abstract demolition charge: radial game blast when triggered
    case cannon         // abstract game cannon: fires a heavy shell when triggered
    case blaster        // abstract game blaster: fires a fast energy bolt when triggered

    public var displayName: String {
        switch self {
        case .thruster: return "Thruster"
        case .motor: return "Motor"
        case .wheel: return "Wheel"
        case .propeller: return "Propeller"
        case .wing: return "Wing"
        case .controlSurface: return "Control Surface"
        case .battery: return "Battery"
        case .wire: return "Wire"
        case .toggleSwitch: return "Switch"
        case .lamp: return "Lamp"
        case .sensor: return "Sensor Pod"
        case .seat: return "Control Seat"
        case .hinge: return "Hinge"
        case .slider: return "Slider Joint"
        case .blastCharge: return "Blast Charge (game)"
        case .cannon: return "Cannon (game)"
        case .blaster: return "Blaster (game)"
        }
    }
    /// Draw in watts used (or supplied, for batteries) at rating 1.
    public var basePowerWatts: Float {
        switch self {
        case .thruster: return 4000
        case .motor: return 1500
        case .propeller: return 0        // consumes via its motor
        case .lamp: return 60
        case .sensor: return 5
        case .cannon, .blaster: return 800
        case .blastCharge: return 0
        default: return 0
        }
    }
    /// One-line explanation shown in the component picker and the
    /// inspector, so every part says what it does before it is placed.
    public var info: String {
        switch self {
        case .thruster: return "Pushes its vehicle along its facing when powered and throttled. Overheats under sustained full load."
        case .motor: return "Drives wheels on its vehicle when powered. Throttle with the Drive panel."
        case .wheel: return "Ground wheel. A vehicle moves when its wheels touch ground and a powered motor shares the body."
        case .propeller: return "Produces thrust along its facing when powered and throttled."
        case .wing: return "Generates lift perpendicular to the airflow once the vehicle is moving fast enough."
        case .controlSurface: return "Applies pitch/roll/yaw torque from the pilot controls, scaled by airspeed."
        case .battery: return "Supplies power to everything connected through conductive material or wires."
        case .wire: return "Conducts power between components that are not otherwise connected."
        case .toggleSwitch: return "Gates its whole power network. Use the Use tool on it to flip it on or off."
        case .lamp: return "Lights up (glows) while its network is powered and the lamp is on. Toggle with Use."
        case .sensor: return "Reports its vehicle's speed in the inspector."
        case .seat: return "Control seat. Use the Drive tool on any voxel of an assembly with a seat to possess and drive it."
        case .hinge: return "Revolute joint across its facing face; the two sides can rotate relative to each other."
        case .slider: return "Prismatic joint across its facing face; the two sides can slide along the joint axis."
        case .blastCharge: return "Game demolition charge. Use it to arm; it detonates shortly after with a radial blast."
        case .cannon: return "Game cannon. Fires a heavy shell that punches through weak material and detonates on strong material."
        case .blaster: return "Game blaster. Fires a fast energy bolt doing small, concentrated damage."
        }
    }
}

/// Abstract game-weapon numbers (spec §7). Invented game units only —
/// shared by the simulation and the UI so the inspector/picker always
/// quote the same figures the sim actually uses.
public enum WeaponSpec {
    /// Blaster bolt impact energy (kJ) for a weapon with this power setting.
    public static func boltEnergyKJ(power: Float) -> Float { power * 0.0006 }
    /// Cannon shell kinetic energy (kJ): what it can spend punching
    /// through voxels before it detonates with what's left.
    public static func shellEnergyKJ(power: Float) -> Float { power * 0.02 }
    /// Blast radius (m) of a detonating shell.
    public static let shellBlastRadius: Float = 1.0
    /// Blast radius (m) of a blast charge.
    public static let blastRadius: Float = 1.5
    /// Blast power (kJ) a charge gets from the placement power setting.
    public static func blastPowerKJ(powerSetting: Float) -> Float { powerSetting * 0.075 }
}

public struct Component: Codable, Equatable {
    public var kind: ComponentKind
    /// Direction the component acts along (thrust axis, wing chord, joint face...).
    public var facing: Direction
    /// Size/rating multiplier (thrust, capacity, blast power...). 1 = standard.
    public var power: Float
    /// Switch state (toggleSwitch), armed state (blastCharge), lamp on/off cache.
    public var on: Bool
    /// Remaining battery charge 0...1 (batteries only; 1 = full).
    public var charge: Float
    /// Runtime health 0...1; failed components (engines) stop working at 0.
    public var health: Float

    public init(kind: ComponentKind, facing: Direction = .posY, power: Float = 1,
                on: Bool = true, charge: Float = 1, health: Float = 1) {
        self.kind = kind; self.facing = facing; self.power = power
        self.on = on; self.charge = charge; self.health = health
    }
    public var isJoint: Bool { kind == .hinge || kind == .slider }
    public var isPowered: Bool { health > 0 }
}

/// Player control input applied to a possessed body.
public struct ControlInput: Codable, Equatable {
    public var throttle: Float = 0     // 0...1 main engines/wheels
    public var pitch: Float = 0        // -1...1
    public var roll: Float = 0         // -1...1
    public var yaw: Float = 0          // -1...1
    public var steer: Float = 0        // -1...1 ground steering
    public var brake: Bool = false
    public var fire: Bool = false      // trigger cannon/blaster components
    public init() {}
}

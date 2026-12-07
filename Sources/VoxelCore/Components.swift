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

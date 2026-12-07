// Math3D.swift — small vector / quaternion math used across the core.
// Deliberately self-contained (no simd dependency) so the core builds and
// tests identically on macOS hosts and iOS devices.

import Foundation

/// 3D vector of Float, in metres / seconds as context requires.
public struct V3: Equatable, Codable, Hashable {
    public var x: Float
    public var y: Float
    public var z: Float
    public init(_ x: Float, _ y: Float, _ z: Float) { self.x = x; self.y = y; self.z = z }
    public static let zero = V3(0, 0, 0)
    public static let up = V3(0, 1, 0)

    public static func + (a: V3, b: V3) -> V3 { V3(a.x + b.x, a.y + b.y, a.z + b.z) }
    public static func - (a: V3, b: V3) -> V3 { V3(a.x - b.x, a.y - b.y, a.z - b.z) }
    public static prefix func - (a: V3) -> V3 { V3(-a.x, -a.y, -a.z) }
    public static func * (a: V3, s: Float) -> V3 { V3(a.x * s, a.y * s, a.z * s) }
    public static func * (s: Float, a: V3) -> V3 { a * s }
    public static func / (a: V3, s: Float) -> V3 { V3(a.x / s, a.y / s, a.z / s) }
    public static func += (a: inout V3, b: V3) { a = a + b }
    public static func -= (a: inout V3, b: V3) { a = a - b }

    public func dot(_ b: V3) -> Float { x * b.x + y * b.y + z * b.z }
    public func cross(_ b: V3) -> V3 {
        V3(y * b.z - z * b.y, z * b.x - x * b.z, x * b.y - y * b.x)
    }
    public var lengthSquared: Float { x * x + y * y + z * z }
    public var length: Float { lengthSquared.squareRoot() }
    public var normalized: V3 {
        let l = length
        return l > 1e-9 ? self / l : .zero
    }
    public func distance(to b: V3) -> Float { (self - b).length }
    public var isFinite: Bool { x.isFinite && y.isFinite && z.isFinite }
    public func clampedLength(max m: Float) -> V3 {
        let l = length
        return l > m && l > 0 ? self * (m / l) : self
    }
}

/// Integer voxel coordinate.
public struct IV3: Equatable, Codable, Hashable {
    public var x: Int
    public var y: Int
    public var z: Int
    public init(_ x: Int, _ y: Int, _ z: Int) { self.x = x; self.y = y; self.z = z }
    public static let zero = IV3(0, 0, 0)
    public static func + (a: IV3, b: IV3) -> IV3 { IV3(a.x + b.x, a.y + b.y, a.z + b.z) }
    public static func - (a: IV3, b: IV3) -> IV3 { IV3(a.x - b.x, a.y - b.y, a.z - b.z) }
    public static func * (a: IV3, s: Int) -> IV3 { IV3(a.x * s, a.y * s, a.z * s) }
    public func toV3() -> V3 { V3(Float(x), Float(y), Float(z)) }
    /// The six face-neighbour offsets, indexed by Direction.rawValue.
    public static let dirs6: [IV3] = [
        IV3(1, 0, 0), IV3(-1, 0, 0), IV3(0, 1, 0), IV3(0, -1, 0), IV3(0, 0, 1), IV3(0, 0, -1),
    ]
    public func neighbour(_ dir: Int) -> IV3 { self + IV3.dirs6[dir] }
    public var neighbours6: [IV3] { IV3.dirs6.map { self + $0 } }
}

/// Face directions. rawValue indexes IV3.dirs6 / Direction.vectors.
public enum Direction: Int, Codable, CaseIterable {
    case posX = 0, negX = 1, posY = 2, negY = 3, posZ = 4, negZ = 5
    public var vector: V3 {
        switch self {
        case .posX: return V3(1, 0, 0)
        case .negX: return V3(-1, 0, 0)
        case .posY: return V3(0, 1, 0)
        case .negY: return V3(0, -1, 0)
        case .posZ: return V3(0, 0, 1)
        case .negZ: return V3(0, 0, -1)
        }
    }
    public var offset: IV3 { IV3.dirs6[rawValue] }
    public var opposite: Direction { Direction(rawValue: rawValue ^ 1)! }
    /// Direction whose vector is closest to the given (non-zero) vector.
    public static func closest(to v: V3) -> Direction {
        let ax = abs(v.x), ay = abs(v.y), az = abs(v.z)
        if ax >= ay && ax >= az { return v.x >= 0 ? .posX : .negX }
        if ay >= ax && ay >= az { return v.y >= 0 ? .posY : .negY }
        return v.z >= 0 ? .posZ : .negZ
    }
}

/// Quaternion (x, y, z, w), unit length for rotations.
public struct Quat: Equatable, Codable {
    public var x: Float
    public var y: Float
    public var z: Float
    public var w: Float
    public init(_ x: Float, _ y: Float, _ z: Float, _ w: Float) {
        self.x = x; self.y = y; self.z = z; self.w = w
    }
    public static let identity = Quat(0, 0, 0, 1)

    public static func axisAngle(axis: V3, angle: Float) -> Quat {
        let a = axis.normalized
        let s = sin(angle * 0.5)
        return Quat(a.x * s, a.y * s, a.z * s, cos(angle * 0.5))
    }
    public static func * (a: Quat, b: Quat) -> Quat {
        Quat(
            a.w * b.x + a.x * b.w + a.y * b.z - a.z * b.y,
            a.w * b.y - a.x * b.z + a.y * b.w + a.z * b.x,
            a.w * b.z + a.x * b.y - a.y * b.x + a.z * b.w,
            a.w * b.w - a.x * b.x - a.y * b.y - a.z * b.z
        )
    }
    public var normalized: Quat {
        let l = (x * x + y * y + z * z + w * w).squareRoot()
        return l > 1e-9 ? Quat(x / l, y / l, z / l, w / l) : .identity
    }
    public var conjugate: Quat { Quat(-x, -y, -z, w) }
    /// Rotate a vector by this quaternion.
    public func rotate(_ v: V3) -> V3 {
        let q = V3(x, y, z)
        let t = 2.0 * q.cross(v)
        return v + w * t + q.cross(t)
    }
    /// Advance the orientation by angular velocity (rad/s, world frame) over dt.
    public func integrated(omega: V3, dt: Float) -> Quat {
        let half = 0.5 * dt
        let dq = Quat(omega.x * half, omega.y * half, omega.z * half, 0) * self
        return Quat(x + dq.x, y + dq.y, z + dq.z, w + dq.w).normalized
    }
    /// Smallest angle (radians) between this orientation and identity-ish axis alignment:
    /// used by body docking — returns the angle to the nearest multiple of 90° on all axes
    /// approximated via the rotation angle of q * nearestAxisAligned^-1 is overkill; we use
    /// the angle of the quaternion itself mapped into [0, pi/2].
    public var angleToNearestAxisAlignment: Float {
        // For a unit quaternion the rotation angle is 2*acos(|w|) in [0, pi].
        // Distance to nearest axis-aligned orientation is approximated by folding
        // each rotated basis vector's deviation — cheap and adequate for docking.
        let bx = rotate(V3(1, 0, 0)), by = rotate(V3(0, 1, 0)), bz = rotate(V3(0, 0, 1))
        func dev(_ v: V3) -> Float {
            let m = max(abs(v.x), abs(v.y), abs(v.z))
            return acos(min(1, m))
        }
        return max(dev(bx), max(dev(by), dev(bz)))
    }
}

/// Deterministic seeded RNG (SplitMix64) so simulation randomness is reproducible.
public struct SeededRNG: RandomNumberGenerator {
    public var state: UInt64
    public init(seed: UInt64) { state = seed &+ 0x9E3779B97F4A7C15 }
    public mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
    public mutating func nextFloat() -> Float { Float(next() >> 40) / Float(1 << 24) }
    public mutating func nextFloat(in range: ClosedRange<Float>) -> Float {
        range.lowerBound + nextFloat() * (range.upperBound - range.lowerBound)
    }
    public mutating func nextInt(in range: ClosedRange<Int>) -> Int {
        let span = UInt64(range.upperBound - range.lowerBound + 1)
        return range.lowerBound + Int(next() % span)
    }
    public mutating func chance(_ p: Float) -> Bool { nextFloat() < p }
}

/// Floor division for possibly-negative ints (chunk addressing).
public func floorDiv(_ a: Int, _ b: Int) -> Int {
    var q = a / b
    if (a % b != 0) && ((a < 0) != (b < 0)) { q -= 1 }
    return q
}

// Events.swift — simulation event history (spec §15: "test replay or event
// history"). A full deterministic replay is out of scope for v1.0; instead
// the simulation records notable events (fractures, ignitions, engine
// failures, crashes, reactions) with timestamps so the player can review
// how a failure happened. The log is saved with the world.

import Foundation

public enum SimEventKind: String, Codable {
    case fracture, ignition, blast, engineFailure, crash, phaseChange
    case reaction, detach, dock, info
}

public struct SimEvent: Codable, Identifiable {
    public var id: Int
    public var time: Float          // simulation seconds
    public var kind: SimEventKind
    public var message: String
    public init(id: Int, time: Float, kind: SimEventKind, message: String) {
        self.id = id; self.time = time; self.kind = kind; self.message = message
    }
}

public final class EventLog {
    public private(set) var events: [SimEvent] = []
    private var nextId = 0
    public var cap = 500
    public init() {}

    public func log(time: Float, kind: SimEventKind, message: String) {
        events.append(SimEvent(id: nextId, time: time, kind: kind, message: message))
        nextId += 1
        if events.count > cap { events.removeFirst(events.count - cap) }
    }
    public func restore(_ saved: [SimEvent]) {
        events = saved
        nextId = (saved.map { $0.id }.max() ?? -1) + 1
    }
    public func clear() { events.removeAll(); nextId = 0 }
}

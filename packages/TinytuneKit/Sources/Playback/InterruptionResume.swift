import Foundation

/// A system interruption can authorize a single resumption of the same item and route.
struct InterruptionResume {
    private var token: (generation: UUID, route: [String])?

    mutating func begin(playing: Bool, generation: UUID, route: [String]) {
        token = playing && !route.isEmpty ? (generation, route) : nil
    }

    mutating func cancel() { token = nil }

    mutating func finish(allowed: Bool, generation: UUID, route: [String]) -> Bool {
        defer { cancel() }
        return allowed && token?.generation == generation && token?.route == route
    }
}

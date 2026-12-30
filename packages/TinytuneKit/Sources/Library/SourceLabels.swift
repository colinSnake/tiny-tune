import Domain
import Foundation

/// Decorations are for display only. Never feed them into directory identity or metadata resolution.
public struct SourceLabels: Sendable {
    private let names: [UUID: String]

    public init(names: [UUID: String], parents: [UUID: String]) {
        var result = names
        let groups = Dictionary(grouping: names.keys) { MusicOrdering.key(names[$0] ?? "") }
        for ids in groups.values where ids.count > 1 {
            var hints = [UUID: String]()
            for id in ids {
                guard let parent = parents[id]?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !parent.isEmpty, !parent.hasPrefix("."), !parent.contains("/") else { continue }
                hints[id] = parent
            }
            let byHint = Dictionary(grouping: ids) { MusicOrdering.key(hints[$0] ?? "") }
            for (key, members) in byHint {
                for id in members {
                    var text = names[id] ?? ""
                    if let hint = hints[id] { text += " · " + hint }
                    if key.isEmpty || members.count > 1 {
                        let code = id.uuidString
                        var width = 6
                        while members.contains(where: { $0 != id && $0.uuidString.hasPrefix(code.prefix(width)) }) {
                            width += 1
                        }
                        text += " #" + code.prefix(width)
                    }
                    result[id] = text
                }
            }
        }
        self.names = result
    }

    public subscript(_ id: UUID) -> String? { names[id] }

    public static func parent(of directory: URL) -> String? {
        let parent = directory.deletingLastPathComponent().lastPathComponent
        return parent.isEmpty || parent == "/" ? nil : parent
    }
}

extension FolderLease {
    public var parentLabel: String? { SourceLabels.parent(of: directory) }
}

/// Canonical mapping between cull command IDs and pure cull actions.
public enum CullCommand: Sendable {
    public enum Label: String, Sendable, Hashable, CaseIterable {
        case red
        case yellow
        case green
        case blue
        case purple
    }

    public enum Action: Sendable, Hashable {
        case setRating(Int)
        case stepRating(Int)
        case toggleReject
        case toggleLabel(Label)
    }

    public struct Entry: Sendable, Hashable {
        public let id: CommandID
        public let action: Action

        public init(id: CommandID, action: Action) {
            self.id = id
            self.action = action
        }
    }

    public static let all: [Entry] = [
        Entry(id: "cull.rate.0", action: .setRating(0)),
        Entry(id: "cull.rate.1", action: .setRating(1)),
        Entry(id: "cull.rate.2", action: .setRating(2)),
        Entry(id: "cull.rate.3", action: .setRating(3)),
        Entry(id: "cull.rate.4", action: .setRating(4)),
        Entry(id: "cull.rate.5", action: .setRating(5)),
        Entry(id: "cull.rate.down", action: .stepRating(-1)),
        Entry(id: "cull.rate.up", action: .stepRating(1)),
        Entry(id: "cull.reject", action: .toggleReject),
        Entry(id: "cull.label.red", action: .toggleLabel(.red)),
        Entry(id: "cull.label.yellow", action: .toggleLabel(.yellow)),
        Entry(id: "cull.label.green", action: .toggleLabel(.green)),
        Entry(id: "cull.label.blue", action: .toggleLabel(.blue)),
        Entry(id: "cull.label.purple", action: .toggleLabel(.purple)),
    ]

    public static let starRatingIDs: [CommandID] = [
        "cull.rate.1",
        "cull.rate.2",
        "cull.rate.3",
        "cull.rate.4",
        "cull.rate.5",
    ]

    public static let clearRatingID: CommandID = "cull.rate.0"

    public static let labelIDs: [CommandID] = [
        "cull.label.red",
        "cull.label.yellow",
        "cull.label.green",
        "cull.label.blue",
        "cull.label.purple",
    ]
}

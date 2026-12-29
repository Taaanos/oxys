import Foundation

/// Atomic JSON read/write helper shared by Application Support stores.
enum AtomicJSONFile {
    static func read<T: Decodable>(_ type: T.Type, from url: URL, iso8601Dates: Bool = true) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        if iso8601Dates {
            decoder.dateDecodingStrategy = .iso8601
        }
        return try? decoder.decode(type, from: data)
    }

    @discardableResult
    static func write<T: Encodable>(
        _ value: T,
        to url: URL,
        iso8601Dates: Bool = true,
        prettyPrinted: Bool = false
    ) -> Bool {
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let encoder = JSONEncoder()
            if iso8601Dates {
                encoder.dateEncodingStrategy = .iso8601
            }
            if prettyPrinted {
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            }
            let data = try encoder.encode(value)
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }
}

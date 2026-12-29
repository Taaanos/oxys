import Foundation

/// Normalizes filesystem URLs so symlinks, relative components, and case differences map consistently.
public enum CanonicalURL {
    public static func resolve(_ url: URL) -> URL {
        if let real = realpath(url.path, nil) {
            defer { free(real) }
            return URL(fileURLWithPath: String(cString: real)).standardizedFileURL
        }
        return url.resolvingSymlinksInPath().standardizedFileURL
    }

    public static func path(for url: URL) -> String {
        resolve(url).path
    }

    public static func lowercaseKey(for url: URL) -> String {
        resolve(url).path.lowercased()
    }
}

import Foundation

/// The model files most recently added to the bed, newest first, kept in
/// UserDefaults as paths.
public struct RecentFiles {
    public static let defaultsKey = "RecentModelFiles"
    public let limit: Int
    private let defaults: UserDefaults
    private let key: String

    public init(defaults: UserDefaults = .standard, key: String = RecentFiles.defaultsKey, limit: Int = 10) {
        self.defaults = defaults
        self.key = key
        self.limit = limit
    }

    public var urls: [URL] {
        (defaults.stringArray(forKey: key) ?? []).map { URL(fileURLWithPath: $0) }
    }

    /// Puts `url` first, dropping any older entry for the same file and the oldest past the limit.
    public func add(_ url: URL) {
        let path = url.standardizedFileURL.path
        let paths = [path] + urls.map(\.path).filter { $0 != path }
        defaults.set(Array(paths.prefix(limit)), forKey: key)
    }

    public func remove(_ url: URL) {
        let path = url.standardizedFileURL.path
        defaults.set(urls.map(\.path).filter { $0 != path }, forKey: key)
    }

    public func clear() { defaults.removeObject(forKey: key) }

    /// Menu titles: the file name, with its folder added where two names match.
    public static func titles(for urls: [URL]) -> [String] {
        let names = urls.map(\.lastPathComponent)
        return urls.enumerated().map { i, url in
            names.filter { $0 == names[i] }.count > 1
                ? "\(names[i]) — \(url.deletingLastPathComponent().lastPathComponent)"
                : names[i]
        }
    }
}

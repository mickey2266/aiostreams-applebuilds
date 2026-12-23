import Foundation

/**
 * The page's localStorage as an earlier version of the app kept it, sign-in included, handed to the renderer once.
 *
 * Those versions kept a copy of it in the user defaults. The renderer keeps one of its own there now
 * (`renderer.storage`, from v0.7.0), and tvOS ends an app whose defaults pass 1 MB, so the two must not be there
 * together: the old copy leaves the defaults for a file before the page starts. The bridge puts its values into the
 * page (RendererBridge), and once the renderer has saved them the file goes (`done`). A launch that ends before then
 * hands them over again.
 */
enum StorageHandover {
    private static let key = "aiostreams.webStorageByOrigin"
    /// The UIWebView build's copy, which nothing reads any more.
    private static let unread = ["aiostreams.webStorage", "aiostreams.clearWebStorage"]
    private static let file = AppFolders.caches.appendingPathComponent("storage-handover.json")

    struct Copy: Codable {
        var values: [String: String]
        /// The values go over the page's own, as they're a WebKit build's, newer than what an older renderer page
        /// wrote. Else only where the page has none.
        var replaces: Bool

        /// For the bridge's `__HANDOVER__`.
        var json: String { JSON.string(values) ?? "null" }
    }

    /// The copy to hand over at this launch, if one is left. `origin` is the renderer page's.
    static func take(for origin: String) -> Copy? {
        let defaults = UserDefaults.standard
        for old in unread { defaults.removeObject(forKey: old) }
        if let saved = defaults.dictionary(forKey: key) {
            guard let copy = merged(saved, for: origin) else {
                defaults.removeObject(forKey: key)
                return waiting
            }
            // Out of the defaults only once it's in the file. With no file it's handed over from the defaults.
            if let data = try? JSONEncoder().encode(copy), (try? data.write(to: file, options: .atomic)) != nil {
                defaults.removeObject(forKey: key)
            }
            return copy
        }
        return waiting
    }

    /// One a launch before this took out of the defaults and didn't get to hand over.
    private static var waiting: Copy? {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Copy.self, from: $0) }
    }

    /**
     * The old copy went by origin, and WebKit's differs from the renderer page's: the largest other origin's values
     * go over those of a renderer page.
     */
    private static func merged(_ saved: [String: Any], for origin: String) -> Copy? {
        let origins = saved.compactMapValues { ($0 as? [String: Any])?.compactMapValues { $0 as? String } }
            .filter { !$0.value.isEmpty }
        let own = origins[origin] ?? [:]
        if let webKit = origins.filter({ $0.key != origin }).values.max(by: { $0.count < $1.count }) {
            return Copy(values: own.merging(webKit) { _, theirs in theirs }, replaces: true)
        }
        return own.isEmpty ? nil : Copy(values: own, replaces: false)
    }

    /// The renderer has saved the values, or the app's data is reset.
    static func done() {
        UserDefaults.standard.removeObject(forKey: key)
        try? FileManager.default.removeItem(at: file)
    }
}

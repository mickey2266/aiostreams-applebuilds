import AetherEngineFeatures
import Foundation
import UIKit

/// Reading the page's JSON messages, which arrive through `JSONSerialization`.
enum JSON {
    static func number(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let double = number.doubleValue
        return double.isFinite ? double : nil
    }

    static func flag(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }

    static func strings(_ value: Any?) -> [String] {
        (value as? [Any])?.compactMap { $0 as? String } ?? []
    }

    /// A track id as the page names tracks, or null for none.
    static func id(_ index: Int?) -> Any {
        index.map { String($0) as Any } ?? NSNull()
    }

    static func orNull(_ text: String?) -> Any {
        text.map { $0 as Any } ?? NSNull()
    }

    /// A number the page can read: JSON has no NaN or infinity.
    static func finite(_ value: Double) -> Any {
        value.isFinite ? value : NSNull()
    }

    /// `#RRGGBB` or `#AARRGGBB`, as mpv takes colours.
    static func color(_ value: Any?) -> UIColor? {
        guard let text = value as? String, text.hasPrefix("#"), let raw = UInt32(text.dropFirst(), radix: 16) else { return nil }
        let channel = { (shift: UInt32) in CGFloat((raw >> shift) & 0xFF) / 255 }
        switch text.count {
        case 7: return UIColor(red: channel(16), green: channel(8), blue: channel(0), alpha: 1)
        case 9: return UIColor(red: channel(16), green: channel(8), blue: channel(0), alpha: channel(24))
        default: return nil
        }
    }

    static func encode(_ message: [String: Any]) -> String? {
        guard JSONSerialization.isValidJSONObject(message),
              let data = try? JSONSerialization.data(withJSONObject: message) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

/// The app's log: Console, and the recent lines for a problem report.
enum AppLog {
    private static let lock = NSLock()
    private static var lines: [String] = []
    private static let limit = 500
    private static let formatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    static func info(_ tag: String, _ message: String) { write("I", tag, message) }
    static func warn(_ tag: String, _ message: String) { write("W", tag, message) }

    private static func write(_ level: String, _ tag: String, _ message: String) {
        let line = "\(formatter.string(from: Date())) \(level) \(tag): \(message)"
        NSLog("%@", line)
        lock.lock()
        lines.append(line)
        if lines.count > limit { lines.removeFirst(lines.count - limit) }
        lock.unlock()
    }

    static var recent: String {
        lock.lock()
        defer { lock.unlock() }
        return lines.joined(separator: "\n")
    }
}

/// A newer release of the app, from the GitHub releases its IPAs are published to; sideloaded
/// copies don't update themselves, so the app says when there's one.
enum UpdateCheck {
    static let page = URL(string: "https://github.com/wizaarddlabs/aiostreams-applebuilds/releases/latest")!
    private static let api = URL(string: "https://api.github.com/repos/wizaarddlabs/aiostreams-applebuilds/releases/latest")!

    /// The latest release's version, where it's newer than this copy.
    static func newer() async -> String? {
        var request = URLRequest(url: api)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 15
        guard let (data, _) = try? await URLSession.shared.data(for: request),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let tag = json["tag_name"] as? String else { return nil }
        let latest = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        let current = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
        return latest.compare(current, options: .numeric) == .orderedDescending ? latest : nil
    }
}

/// What the page reads about the app as it starts.
enum AppInfo {
    static var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "0"
        let build = info?["CFBundleVersion"] as? String ?? "0"
        return "\(short) (\(build))"
    }

    static var deviceModel: String {
        var system = utsname()
        uname(&system)
        return withUnsafeBytes(of: &system.machine) { buffer in
            String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
        }
    }

    @MainActor static var deviceName: String { UIDevice.current.name }

    /// Kept until the app is removed, so the server can tell this device's sessions apart.
    @MainActor static var deviceId: String {
        let key = "aiostreams.deviceId"
        if let id = UserDefaults.standard.string(forKey: key) { return id }
        let id = UIDevice.current.identifierForVendor?.uuidString ?? UUID().uuidString
        UserDefaults.standard.set(id, forKey: key)
        return id
    }

    static var player: String { "AetherEngine \(AetherEngine.version)" }

    /// Built with TrueHD Atmos and DTS:X height channels (`HEIGHT_CHANNELS`, Packages/AetherEngineHeights), which
    /// links LibTrueHD: the same module either way, so read from the engine.
    static var heightChannels: Bool { enabledOptionalComponents.contains(.trueHDObjectAudio) }

    /// What the app ships besides the page, for the page's Licences list, as the Apple TV app's list
    /// (`AppAnswers.licenses` there). FFmpegBuild bundles dav1d, zimg and libzvbi (its README's licence
    /// table; libzvbi's GPL files are left out of that build), a build with height channels links LibTrueHD
    /// with truehdd's crates (Apache-2.0) through the engine's `TrueHDObjectAudio`, swift-libass bundles
    /// libass with FreeType, FriBidi, HarfBuzz, fontconfig and libpng (its README's prebuilt versions), and
    /// the engine compiles Anime4K's kernels into its line-art scaler whether or not it runs.
    /// The MIT and Old MIT libraries carry their own licence files (`LicenceText`), as those licences ask.
    static var licenses: [String: Any] {
        let engine: [String: Any] = ["name": "AIOStreams engine", "licence": "AGPL-3.0-only",
                                     "url": "https://github.com/AIOStreams/engine", "texts": [11, 2]]
        var libraries: [[String: Any]] = [
            // The fork the app is built with, at its pin.
            ["name": "AetherEngine", "version": AetherEngine.version, "licence": "LGPL-3.0",
             "url": "https://github.com/mickey2266/AetherEngine", "texts": [0]],
            // Its yenc and gf16 crates are MIT; the crates.io crates it builds in follow, each its own (`engineCrates`).
            engine.merging(EngineHost.version.map { ["version": $0] } ?? [:]) { $1 },
            ["name": "FFmpeg (FFmpegBuild)", "licence": "LGPL-2.1-or-later", "url": "https://github.com/superuser404notfound/FFmpegBuild", "texts": [1]],
            ["name": "dav1d (FFmpegBuild)", "licence": "BSD-2-Clause", "url": "https://code.videolan.org/videolan/dav1d", "texts": [3]],
            ["name": "zimg (FFmpegBuild)", "licence": "WTFPL", "url": "https://github.com/sekrit-twc/zimg", "texts": [4]],
            ["name": "libzvbi (FFmpegBuild)", "licence": "LGPL-2.0-or-later", "url": "https://github.com/zapping-vbi/zvbi", "texts": [5, 2]],
            ["name": "libdovi (LibDovi)", "licence": "MIT", "url": "https://github.com/quietvoid/dovi_tool", "texts": [20]],
        ]
        if heightChannels {
            libraries += [
                ["name": "LibTrueHD", "licence": "MIT", "url": "https://github.com/superuser404notfound/LibTrueHD", "texts": [21]],
                ["name": "truehd and oamd (truehdd, in LibTrueHD)", "licence": "Apache-2.0", "url": "https://github.com/truehdd/truehdd", "texts": [10]],
            ]
        }
        libraries += [
            ["name": "swift-libass", "licence": "MIT", "url": "https://github.com/mihai8804858/swift-libass", "texts": [22]],
            ["name": "libass", "version": "0.17.3", "licence": "ISC", "url": "https://github.com/libass/libass", "texts": [6]],
            ["name": "FreeType", "version": "2.13.2", "licence": "FTL OR GPL-2.0-or-later", "url": "https://freetype.org", "texts": [7]],
            ["name": "FriBidi", "version": "1.0.14", "licence": "LGPL-2.1-or-later", "url": "https://github.com/fribidi/fribidi", "texts": [1]],
            ["name": "HarfBuzz", "version": "8.5.0", "licence": "MIT-Modern-Variant", "url": "https://github.com/harfbuzz/harfbuzz", "texts": [23, 18]],
            ["name": "fontconfig", "version": "2.15.0", "url": "https://www.freedesktop.org/wiki/Software/fontconfig/", "texts": [9]],
            ["name": "libpng", "version": "1.6.43", "licence": "libpng-2.0", "url": "http://www.libpng.org/pub/png/libpng.html", "texts": [8]],
            ["name": "Anime4K", "licence": "MIT", "url": "https://github.com/bloc97/Anime4K", "texts": [24]],
        ]
        libraries += engineCrates.map { crate -> [String: Any] in
            ["name": crate.name, "version": crate.version, "licence": crate.licence, "url": crate.url,
             "texts": texts(of: crate.licence)]
        }
        return [
            "type": "licenses",
            "texts": [
                "GNU Lesser General Public License, version 3, with AetherEngine's Apple Store exception: https://github.com/mickey2266/AetherEngine/blob/89cda4a4600edb7651880106ff609b643931f63e/LICENSE",
                "GNU Lesser General Public License, version 2.1: https://www.gnu.org/licenses/old-licenses/lgpl-2.1.html",
                "MIT License: https://opensource.org/license/mit",
                "BSD 2-Clause License: https://opensource.org/license/bsd-2-clause",
                "WTFPL: https://www.wtfpl.net/about/",
                "GNU Library General Public License, version 2: https://www.gnu.org/licenses/old-licenses/lgpl-2.0.html",
                "ISC License: https://opensource.org/license/isc-license-txt",
                "FreeType License (or GPL-2.0): https://gitlab.freedesktop.org/freetype/freetype/-/blob/master/docs/FTL.TXT",
                "PNG Reference Library License, version 2: https://github.com/pnggroup/libpng/blob/libpng16/LICENSE",
                "Fontconfig licence (MIT style): https://gitlab.freedesktop.org/fontconfig/fontconfig/-/blob/main/COPYING",
                "Apache License, version 2.0: https://www.apache.org/licenses/LICENSE-2.0 (LibTrueHD's NOTICE: https://github.com/superuser404notfound/LibTrueHD/blob/main/NOTICE)",
                "GNU Affero General Public License, version 3: https://www.gnu.org/licenses/agpl-3.0.html",
                // The engine's crates.io crates also use these (`licenceTexts`).
                "Apache License, version 2.0: https://www.apache.org/licenses/LICENSE-2.0",
                "Zero-Clause BSD License: https://opensource.org/license/0bsd",
                "The Unlicense: https://unlicense.org",
                "BSD 3-Clause License: https://opensource.org/license/bsd-3-clause",
                "BSD 1-Clause License: https://opensource.org/license/bsd-1-clause",
                "zlib License: https://opensource.org/license/zlib",
                "Unicode License v3: https://www.unicode.org/license.txt",
                "Community Data License Agreement, Permissive, version 2.0: https://cdla.dev/permissive-2-0/",
                // Each a library's own licence file, copyright notice included (`LicenceText`).
                LicenceText.doviTool,
                LicenceText.libTrueHD,
                LicenceText.swiftLibass,
                LicenceText.harfBuzz,
                LicenceText.anime4K,
            ],
            "libraries": libraries,
        ]
    }

    /// Each SPDX licence the engine's crates name, by its text's place in `licenses`' texts.
    private static let licenceTexts: [String: Int] = [
        "LGPL-2.1": 1, "LGPL-2.1-or-later": 1, "MIT": 2, "BSD-2-Clause": 3, "WTFPL": 4, "ISC": 6,
        "AGPL-3.0-only": 11, "AGPL-3.0": 11, "Apache-2.0": 12, "0BSD": 13, "Unlicense": 14,
        "BSD-3-Clause": 15, "BSD-1-Clause": 16, "Zlib": 17, "Unicode-3.0": 18, "CDLA-Permissive-2.0": 19,
    ]

    /// The texts of each licence an SPDX expression names, as "MIT OR Apache-2.0", in its order and once each.
    private static func texts(of expression: String) -> [Int] {
        var found: [Int] = []
        for id in expression.components(separatedBy: CharacterSet(charactersIn: " ()/")) {
            if let text = licenceTexts[id], !found.contains(text) { found.append(text) }
        }
        return found
    }
}

/// JPEGs of keyframes the page shows over the seek bar, served at `/thumbnail/...`.
final class ThumbnailStore: @unchecked Sendable {
    private let lock = NSLock()
    private var images: [String: Data] = [:]
    private var order: [String] = []
    private let limit = 128

    func put(_ path: String, _ data: Data) {
        lock.lock()
        defer { lock.unlock() }
        images[path] = data
        order.append(path)
        while order.count > limit { images[order.removeFirst()] = nil }
    }

    func get(_ path: String) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return images[path]
    }

    func clear() {
        lock.lock()
        defer { lock.unlock() }
        images.removeAll()
        order.removeAll()
    }
}

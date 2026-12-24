import AIOEngine
import os
import UIKit

/// Who the app is to the page and to Jellyfin servers.
enum Identity {
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"

    /// Kept by the app, since the page's storage may be cleared with the caches.
    static let deviceId: String = {
        let key = "aiostreams.deviceId"
        if let saved = UserDefaults.standard.string(forKey: key) { return saved }
        let id = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        UserDefaults.standard.set(id, forKey: key)
        return id
    }()

    static let device = UIDevice.current.name.isEmpty ? "Apple TV" : UIDevice.current.name

    /// The system's clock is 24-hour: the hour the region (and a 24-hour choice over it) writes has no
    /// AM/PM marker. Read as each page loads, for the page's Time format on Automatic (`hours24`).
    static var hours24: Bool {
        let format = DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: .current) ?? ""
        return !format.contains("a")
    }

}

/// The app's folders. tvOS keeps only caches on disk, which it may clear when space runs low.
enum AppFolders {
    static let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
    static let subtitles = caches.appendingPathComponent("subtitles", isDirectory: true)

    static func create() {
        try? FileManager.default.createDirectory(at: subtitles, withIntermediateDirectories: true)
        // mpv's folders, from before the app played with AetherEngine.
        for old in ["mpv", "shaders"] {
            try? FileManager.default.removeItem(at: caches.appendingPathComponent(old, isDirectory: true))
        }
    }
}

/**
 * What the page's mpv.conf editor shows. The page offers it while its engine
 * setting says mpv, but this app plays with AetherEngine, which has no
 * config file, so saving changes nothing.
 */
enum MPVConfig {
    static let text = """
    # This app plays with AetherEngine, not mpv, so options here do nothing.
    # Sound and subtitle settings are under Settings → Playback.

    """
}

/**
 * The app's memory, which holds the page too, as the renderer runs in the app's own process: sampled
 * every few seconds for its largest, once a minute for the history (to see whether it keeps growing,
 * and while doing what), and noted at a memory warning.
 */
@MainActor
enum MemoryLog {
    private(set) static var lines: [String] = []
    private static var peakMB: Int?
    private static var sampler: Timer?
    private static var started = Date()
    /// The app's size each minute since launch, newest last, with where the page was.
    private static var minutes: [String] = []
    private static let keptMinutes = 30
    private static var ticks = 0
    /// Where the page is (`tvos-page-moved`, if it sends one) and whether a video is loaded, for the history.
    static var doing: () -> String = { "" }

    static func startSampling() {
        guard sampler == nil else { return }
        started = Date()
        sample()
        sampler = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in
            MainActor.assumeIsolated { sample() }
        }
    }

    private static func sample() {
        guard let mb = appMB else { return }
        peakMB = max(peakMB ?? 0, mb)
        defer { ticks += 1 }
        guard ticks % 12 == 0 else { return }
        let minute = Int(Date().timeIntervalSince(started) / 60)
        let what = doing()
        minutes.append("\(minute) min: \(mb) MB\(what.isEmpty ? "" : ", \(what)")")
        if minutes.count > keptMinutes { minutes.removeFirst(minutes.count - keptMinutes) }
    }

    /// This app's own memory, as tvOS counts it against the app's limit.
    static var appMB: Int? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return status == KERN_SUCCESS ? Int(info.phys_footprint >> 20) : nil
    }

    /// What the app may still take before tvOS ends it.
    static var leftMB: Int { Int(os_proc_available_memory() >> 20) }

    static var now: String {
        "app \(appMB.map { "\($0) MB" } ?? "?"), \(leftMB) MB left"
    }

    static func warning(playing: Bool) {
        note("memory warning \(playing ? "with a video loaded" : "while browsing")")
    }

    private static func note(_ what: String) {
        let time = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
        let line = "\(time): \(what); \(now)"
        NSLog("[memory] %@", line)
        lines.append(line)
        if lines.count > 6 { lines.removeFirst(lines.count - 6) }
    }

    /// For the app menu and the diagnostics.
    static var report: [String] {
        let peak = peakMB.map { ", at most \($0) MB since launch" } ?? ""
        var head = ["Memory: \(now)\(peak)"]
        if !minutes.isEmpty { head += ["Memory each minute, newest last:"] + minutes.map { "  " + $0 } }
        return head + lines
    }
}

/// Answers to the page's requests about the app itself.
@MainActor
enum AppAnswers {
    static func appInfo() -> Message {
        [
            "type": "app-info",
            // About shows it as the "tvOS app" (patches/web/0010).
            "app": Identity.version,
            "platform": "android",
            "mpv": NSNull(),
            "ffmpeg": "FFmpeg in AetherEngine \(AetherPlayer.version)",
            "player": "AetherEngine \(AetherPlayer.version)",
            // The torrent and usenet engine's release (Engine/), as the other apps send it.
            "engine": EngineHost.version,
            "ac3Encoder": false,
        ]
    }

    /// How the video and its sound play, what the TV does with them, and the engine's latest audio lines.
    static func videoLines(player: AetherPlayer?, window: UIWindow?) -> [String] {
        let matching = window.map { $0.avDisplayManager.isDisplayCriteriaMatchingEnabled ? "on" : "off" } ?? "unknown"
        var lines = player?.report ?? ["Player: not started"]
        lines.append("Match Content: \(matching)")
        let stalls = EngineLogBook.recentStalls
        if !stalls.isEmpty {
            lines.append("")
            lines.append("Last \(stalls.count) stalls across videos, newest last:")
            lines += stalls
        }
        let streams = EngineLogBook.recentStreams
        if !streams.isEmpty {
            lines.append("")
            lines.append("Torrent and usenet engine log, newest last:")
            lines += streams
        }
        let player = EngineLogBook.recentPlayer
        if !player.isEmpty {
            lines.append("")
            lines.append("Player log, newest last:")
            lines += player
        }
        let audio = EngineLogBook.recentAudio
        if !audio.isEmpty {
            lines.append("")
            lines.append("Engine's audio and loading log, newest last:")
            lines += audio
        }
        let upscaling = EngineLogBook.recentUpscaling
        if !upscaling.isEmpty {
            lines.append("")
            lines.append("Upscaling log, newest last:")
            lines += upscaling
        }
        let subtitles = EngineLogBook.recentSubtitles
        if !subtitles.isEmpty {
            lines.append("")
            lines.append("Subtitle log, newest last:")
            lines += subtitles
        }
        // Trailers that start by themselves: the page's reasons (patches/web/0162), YouTube's lookups, the player's loads.
        let trailers = EngineLogBook.recentTrailers
        lines.append("")
        if trailers.isEmpty {
            lines.append("Trailer log: nothing yet since the app started")
        } else {
            lines.append("Trailer log, newest last:")
            lines += trailers
        }
        let cards = EngineLogBook.recentCardTrailers
        if !cards.isEmpty {
            lines.append("")
            lines.append("Card trailer log, newest last:")
            lines += cards
        }
        return lines
    }

    /// What the app ships besides the page, for the page's Licences list. FFmpegBuild bundles dav1d, zimg
    /// and libzvbi (its README's licence table; libzvbi's GPL files are left out of that build), the
    /// engine's `TrueHDObjectAudio` trait links LibTrueHD with truehdd's crates (Apache-2.0), and
    /// swift-libass bundles libass with FreeType, FriBidi, HarfBuzz, fontconfig and libpng (its README's
    /// prebuilt versions), and the engine compiles Anime4K's kernels into its line-art scaler. The MIT and Old MIT
    /// libraries carry their own licence files (`LicenceText`), as those licences ask.
    /// The app's own list, then the renderer's (`renderer-licenses.json`, from scripts/fetch-renderer.sh): the
    /// renderer, AGPL-3.0, and what it's built with, in the same shape, its texts numbered on from the app's.
    static let licenses: Message = {
        var list = ownLicenses
        guard let file = Bundle.main.url(forResource: "renderer-licenses", withExtension: "json"),
              let data = try? Data(contentsOf: file),
              let renderer = (try? JSONSerialization.jsonObject(with: data)) as? Message,
              let texts = renderer["texts"] as? [String], let libraries = renderer["libraries"] as? [Message],
              var ownTexts = list["texts"] as? [String], var ownLibraries = list["libraries"] as? [Message]
        else {
            NSLog("[app] the renderer's licences are missing from this build")
            return list
        }
        let offset = ownTexts.count
        ownTexts += texts
        ownLibraries += libraries.map { library in
            var library = library
            library["texts"] = ((library["texts"] as? [Int]) ?? []).map { $0 + offset }
            return library
        }
        list["texts"] = ownTexts
        list["libraries"] = ownLibraries
        return list
    }()

    private static let ownLicenses: Message = [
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
            // The engine's crates.io crates also use these (`licenceTexts`). (AIOStreamsTVOS)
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
        "libraries": ([
            // The fork the app is built with (Packages/AetherHost), its licence at that pin.
            ["name": "AetherEngine", "licence": "LGPL-3.0", "url": "https://github.com/mickey2266/AetherEngine", "texts": [0]],
            // Its yenc and gf16 crates are MIT; the crates.io crates it builds in follow, each its own (`engineCrates`).
            ["name": "AIOStreams engine", "version": EngineHost.version, "licence": "AGPL-3.0-only", "url": "https://github.com/AIOStreams/engine", "texts": [11, 2]],
            ["name": "FFmpeg (FFmpegBuild)", "licence": "LGPL-2.1-or-later", "url": "https://github.com/superuser404notfound/FFmpegBuild", "texts": [1]],
            ["name": "dav1d (FFmpegBuild)", "licence": "BSD-2-Clause", "url": "https://code.videolan.org/videolan/dav1d", "texts": [3]],
            ["name": "zimg (FFmpegBuild)", "licence": "WTFPL", "url": "https://github.com/sekrit-twc/zimg", "texts": [4]],
            ["name": "libzvbi (FFmpegBuild)", "licence": "LGPL-2.0-or-later", "url": "https://github.com/zapping-vbi/zvbi", "texts": [5, 2]],
            ["name": "libdovi (LibDovi)", "licence": "MIT", "url": "https://github.com/quietvoid/dovi_tool", "texts": [20]],
            ["name": "LibTrueHD", "licence": "MIT", "url": "https://github.com/superuser404notfound/LibTrueHD", "texts": [21]],
            ["name": "truehd and oamd (truehdd, in LibTrueHD)", "licence": "Apache-2.0", "url": "https://github.com/truehdd/truehdd", "texts": [10]],
            ["name": "swift-libass", "licence": "MIT", "url": "https://github.com/mihai8804858/swift-libass", "texts": [22]],
            ["name": "libass", "version": "0.17.3", "licence": "ISC", "url": "https://github.com/libass/libass", "texts": [6]],
            ["name": "FreeType", "version": "2.13.2", "licence": "FTL OR GPL-2.0-or-later", "url": "https://freetype.org", "texts": [7]],
            ["name": "FriBidi", "version": "1.0.14", "licence": "LGPL-2.1-or-later", "url": "https://github.com/fribidi/fribidi", "texts": [1]],
            ["name": "HarfBuzz", "version": "8.5.0", "licence": "MIT-Modern-Variant", "url": "https://github.com/harfbuzz/harfbuzz", "texts": [23, 18]],
            ["name": "fontconfig", "version": "2.15.0", "url": "https://www.freedesktop.org/wiki/Software/fontconfig/", "texts": [9]],
            ["name": "libpng", "version": "1.6.43", "licence": "libpng-2.0", "url": "http://www.libpng.org/pub/png/libpng.html", "texts": [8]],
            // The line-art scaler's kernels, compiled into the engine whether or not it runs.
            ["name": "Anime4K", "licence": "MIT", "url": "https://github.com/bloc97/Anime4K", "texts": [24]],
        ] as [Message]) + engineCrates.map { crate -> Message in
            ["name": crate.name, "version": crate.version, "licence": crate.licence, "url": crate.url,
             "texts": AppAnswers.texts(of: crate.licence)]
        },
    ]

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

    /// This app doesn't update itself; it's built and installed from Xcode.
    static let updateState: Message = [
        "type": "update-state", "state": "off", "channel": NSNull(), "version": NSNull(), "error": NSNull(),
    ]
}

/// Back to the TV's home screen, as the Menu button does. tvOS has no public call for it.
func suspendApp() {
    UIControl().sendAction(#selector(URLSessionTask.suspend), to: UIApplication.shared, for: nil)
}

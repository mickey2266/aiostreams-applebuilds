import AetherHost
import CoreGraphics
import Foundation
import SwiftLibass
import UIKit

/**
 * libass drawing an ASS/SSA track, as mpv and the Android app's ExoPlayer path draw them: the file's
 * styles, positioning, animation, karaoke, drawings and fonts. Text tracks stay the overlay's own drawing.
 *
 * The engine hands over the track's header (`[Script Info]` and
 * `[V4+ Styles]`) and its events as Matroska event lines
 * (`ReadOrder,Layer,Style,Name,MarginL,MarginR,MarginV,Effect,Text`), which is
 * what libass's `ass_process_chunk` reads, so events go in as they arrive.
 *
 * Every libass call runs on one serial queue. It draws ahead of the video, as the Android app does (its `AssSurface`),
 * so a picture that takes long is ready as its moment comes, and heavy typesetting keeps up with the text it covers:
 * up to `ahead` milliseconds of the moments the picture can change at (`AssTimeline`). The main thread takes the one
 * for the time showing (`show`), and only one that isn't there, as after a seek, is drawn as it's due.
 */
final class AssRenderer: @unchecked Sendable {
    /// Where libass draws, in pixels: the screen, with the picture inside it.
    struct Layout: Equatable {
        var frameWidth: Int32
        var frameHeight: Int32
        /// The picture's edges from the frame's: negative when the picture runs off it (crop).
        var top: Int32
        var bottom: Int32
        var left: Int32
        var right: Int32
        /// Cues not placed by the script may use the whole frame, so they stay on screen when cropped.
        var useMargins: Bool
        /// The page's subtitle scale, as mpv's `sub-scale` applies it to ASS, on dialogue only.
        var fontScale: Double
        /// The page's subtitle height, as mpv gives libass its `sub-pos` (`100 - sub-pos`): percent of the
        /// picture that dialogue without a position of its own moves up from the bottom, 0 leaving it.
        var linePosition: Double

        /// The video's own size, as it's stored (anamorphic too), as mpv and the Android app give libass its
        /// storage size: `\blur`, and borders and shadows with `ScaledBorderAndShadow: no`, scale from it.
        /// 0 when not known yet: the picture's size on screen stands in.
        var videoWidth: Int32
        var videoHeight: Int32

        /// The page's look, when it forces its style on the file's (mpv's `sub-ass-override=force`); nil keeps the file's.
        var forced: ForcedStyle?

        var pictureWidth: Int32 { frameWidth - left - right }
        var pictureHeight: Int32 { frameHeight - top - bottom }
    }

    /**
     * The page's look as libass's override style, as the Android app's ExoPlayer path and mpv force it:
     * font, sizes, colours and border, on dialogue only. libass leaves an event placed by the script
     * (`\pos`, `\move` and the like) its own style, so signs keep theirs where the script put them.
     */
    struct ForcedStyle: Equatable {
        /// A family libass finds: the device's through CoreText, or one of the app's (`SubtitleFonts.files`).
        var fontName: String
        var bold: Bool
        /// ASS's colours: `RRGGBBAA`, the alpha byte as transparency.
        var color: UInt32
        var outlineColor: UInt32
        /// The box's colour with a box; the shadow's otherwise, as ASS draws the shadow in it.
        var backColor: UInt32
        var boxed: Bool
        /// In units of a 720-line screen, the page's and the text drawing's own.
        var fontSize: Double
        var outline: Double
        var shadow: Double
        var margin: Double
    }

    enum Output {
        /// What's drawn still stands.
        case unchanged
        /// Nothing to draw now.
        case empty
        /// Everything showing, as pictures that don't overlap.
        case frame([Piece])
    }

    /// One area of what's showing, and where it goes in the frame, in pixels.
    struct Piece {
        let image: CGImage
        let rect: CGRect
    }

    private let queue = DispatchQueue(label: "io.github.aiostreams.ass", qos: .userInteractive)

    // Queue only, after `init`.
    private var library: OpaquePointer?
    private var renderer: OpaquePointer?
    private var track: UnsafeMutablePointer<ASS_Track>?
    private var applied: Layout?
    /// The file's attached fonts, and the names each answers to (nil where it can't be read, given always).
    private var attached: [(name: String, data: Data, names: Set<String>?)] = []
    /// Which of `attached` libass has.
    private var given = Set<Int>()
    /// The font names the track's styles and its lines' `\fn` ask for.
    private var wanted = Set<String>()
    /// libass's bitmap cache in MB, 0 for its own limit.
    private var cacheMB: Int32 = 0
    /// What the last picture's colours were multiplied by.
    private var drawnDimming: Double?
    /// What was drawn last, which a moment libass calls unchanged shares. Nil where libass starts over: it compares
    /// with what it drew last, also for a track before this one, and would call the same line unchanged.
    private var last: Moments.Drawn?
    private var drawings = 0
    /// When the track's picture can change.
    private var timeline = AssTimeline()
    /// Which `generation` the track is of.
    private var loaded = 0
    private var pace = AssPace()

    // Main thread only.
    /// The file's fonts, by name and size, so the next episode's same set isn't read again.
    private var fontKeys: [String] = []
    /// Events given to the track, so a re-published cue list adds only what's new.
    private var seen = Set<String>()
    /// The drawing `show` handed over last, which the overlay has up.
    private var shownID: Int?
    /// A picture that was missing as it was due is drawn: ask for it again.
    var ready: @MainActor () -> Void = {}
    private var memoryWatch: NSObjectProtocol?

    typealias Moments = AssMoments<[Piece]>

    /// What the two threads share, under `lock`.
    private struct Shared {
        var moments = Moments()
        /// The time showing, and when the picture for it wasn't drawn, the time it's asked for at.
        var now: Int64 = 0
        var asked: Int64?
        var layout: Layout?
        var dimming = 1.0
        /// The video's frame in milliseconds.
        var frame = 1000.0 / 60
        /// Counts tracks and sets of fonts, and what they're drawn with, so a drawing for the ones before is dropped.
        var generation = 0
        var epoch = 0
        var hasTrack = false
        /// When the layout or dimming last changed.
        var changedAt: UInt64 = 0
        /// Frames came too late at the size asked for.
        var reduced = false
        var bytes = 0
        /// The queue is drawing, and looks for more itself.
        var working = false
    }

    private let lock = NSLock()
    private var shared = Shared()

    private func locked<Result>(_ body: (inout Shared) -> Result) -> Result {
        lock.lock()
        defer { lock.unlock() }
        return body(&shared)
    }

    private struct Job {
        let start: Int64
        let asked: Bool
        let layout: Layout
        let dimming: Double
        let frame: Double
        let generation: Int
        let epoch: Int
    }

    /// How far ahead of the time showing moments are drawn, in milliseconds, as the Android app's.
    private static let ahead: Int64 = 2500
    /// Lifted above the page's controls, the position changes every frame: nothing is drawn ahead until it settles.
    private static let settleNanos: UInt64 = 120_000_000
    /// The most the pictures drawn ahead may take. One of a whole 4K screen is 33 MB; most are a small part of it.
    private static let aheadBytes = 96 << 20
    private static let smallAheadBytes = 48 << 20
    private static let shortAheadBytes = 16 << 20

    init() {
        // As the Android app: libass's cache kept small on a device with less than 4 GB of memory, and
        // smaller still once the system says memory is short.
        let small = ProcessInfo.processInfo.physicalMemory < Self.smallDeviceBytes
        cacheMB = small ? Self.smallCacheMB : 0
        shared.bytes = small ? Self.smallAheadBytes : Self.aheadBytes
        start()
        memoryWatch = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: nil
        ) { [weak self] _ in
            self?.queue.async { [weak self] in
                guard let self, self.cacheMB != Self.shortCacheMB else { return }
                self.cacheMB = Self.shortCacheMB
                self.locked { $0.bytes = Self.shortAheadBytes }
                if let renderer = self.renderer { ass_set_cache_limits(renderer, 0, self.cacheMB) }
                EngineLogBook.note("[subtitles] memory short: libass keeps \(Self.shortCacheMB) MB of drawn subtitles")
            }
        }
    }

    deinit {
        if let memoryWatch { NotificationCenter.default.removeObserver(memoryWatch) }
        stop()
    }

    /// The Android app's CacheBudget: "under this, a 3 GB device; 4 GB ones report more".
    private static let smallDeviceBytes: UInt64 = 3_400_000_000
    private static let smallCacheMB: Int32 = 32
    private static let shortCacheMB: Int32 = 8

    /// A new library and renderer, with the app's own faces. Queue only, or `init`.
    private func start() {
        library = ass_library_init()
        applied = nil
        given.removeAll()
        guard let library else {
            EngineLogBook.note("[subtitles] libass did not start")
            return
        }
        // libass's errors in the log, as the Android app keeps them (levels 0 and 1); its notes, as each
        // font it picks, would fill it.
        ass_set_message_cb(library, { level, format, arguments, _ in
            guard level <= 1, let format, let arguments else { return }
            var text = [CChar](repeating: 0, count: 512)
            let message = text.withUnsafeMutableBufferPointer { buffer -> String in
                _ = vsnprintf(buffer.baseAddress, buffer.count, format, arguments)
                return String(cString: buffer.baseAddress!)
            }
            EngineLogBook.note("[subtitles] libass: \(message)")
        }, nil)
        // Fonts a script carries in its own [Fonts] section.
        ass_set_extract_fonts(library, 1)
        // The app's own faces, which the page's style can force (Casual, Cursive), as tvOS has none of its own.
        for font in SubtitleFonts.fileData { addFont(font.name, font.data) }
        startRenderer()
    }

    /// The renderer, again after fonts are added: libass keeps the font it picked for each name. Queue only.
    private func startRenderer() {
        if let renderer { ass_renderer_done(renderer) }
        renderer = library.flatMap { ass_renderer_init($0) }
        applied = nil
        last = nil
        guard let renderer else { return }
        if cacheMB > 0 { ass_set_cache_limits(renderer, 0, cacheMB) }
        // tvOS's own fonts through CoreText, with Helvetica Neue in place of a family none has,
        // and CoreText's fallback for characters the chosen font lacks.
        ass_set_fonts(renderer, nil, "Helvetica Neue", Int32(ASS_FONTPROVIDER_CORETEXT.rawValue), nil, 0)
        // The font scale only sizes what looks like dialogue, so signs and other typesetting keep
        // the size and place the script gave them.
        ass_set_selective_style_override_enabled(renderer, Int32(ASS_OVERRIDE_BIT_SELECTIVE_FONT_SCALE.rawValue))
    }

    /// libass copies the bytes. Queue only.
    private func addFont(_ name: String, _ data: Data) {
        guard let library else { return }
        var bytes = [CChar](repeating: 0, count: data.count)
        bytes.withUnsafeMutableBytes { target in _ = data.copyBytes(to: target) }
        name.withCString { name in
            let name = strdup(name)
            defer { free(name) }
            bytes.withUnsafeMutableBufferPointer { buffer in
                ass_add_font(library, name, buffer.baseAddress, Int32(buffer.count))
            }
        }
    }

    /// Frees the track, renderer and library, in that order: libass lets go of fonts only with all three gone.
    private func stop() {
        if let track { ass_free_track(track) }
        if let renderer { ass_renderer_done(renderer) }
        if let library { ass_library_done(library) }
        track = nil
        renderer = nil
        library = nil
    }

    // MARK: The fonts

    /**
     * The playing file's attached fonts. A different set from the last file's starts libass over, dropping
     * the track: returns true then, and the caller loads the track again. The same set keeps all.
     *
     * As the Android app's AssFonts, libass is given only the fonts the shown track asks for, by its styles'
     * names and its lines' `\fn`, as it asks: an anime release can carry dozens, and most tracks use a few.
     */
    @discardableResult
    func setFonts(_ fonts: [FontAttachment]) -> Bool {
        let keys = fonts.map { "\($0.filename)|\($0.data.count)" }
        guard keys != fontKeys else { return false }
        fontKeys = keys
        startOver(hasTrack: false)
        let files = fonts.map { (name: $0.filename, data: $0.data) }
        queue.async { [self] in
            stop()
            start()
            attached = files.map { (name: $0.name, data: $0.data, names: Self.fontNames($0.data)) }
            wanted.removeAll()
            let total = files.reduce(0) { $0 + $1.data.count }
            EngineLogBook.note("[subtitles] \(files.count) attached fonts (\(total / 1024) KB), given to libass as tracks ask for them")
        }
        return true
    }

    /// Hands libass the attached fonts the track asks for that it hasn't had. Queue only.
    private func giveFonts() {
        let giving = attached.indices.filter { index in
            !given.contains(index) && (attached[index].names.map { !$0.isDisjoint(with: wanted) } ?? true)
        }
        guard !giving.isEmpty else { return }
        for index in giving {
            addFont(attached[index].name, attached[index].data)
            given.insert(index)
        }
        startRenderer()
        let bytes = giving.reduce(0) { $0 + attached[$1].data.count }
        EngineLogBook.note("[subtitles] gave libass \(giving.count) more of \(attached.count) attached fonts (\(bytes / 1024) KB)")
    }

    // MARK: The track

    /// Another track, or none: what was drawn, and what's being drawn, is for the one before.
    @discardableResult
    private func startOver(hasTrack: Bool) -> Int {
        seen.removeAll()
        shownID = nil
        return locked { shared in
            shared.moments.removeAll()
            shared.asked = nil
            shared.generation += 1
            shared.hasTrack = hasTrack
            return shared.generation
        }
    }

    /// Starts a new track from its header, dropping the old one's events.
    func load(header: String) {
        let generation = startOver(hasTrack: true)
        // MKV CodecPrivate is often NUL-terminated, and libass reads it as a C string.
        let cleaned = header.replacingOccurrences(of: "\0", with: "")
        let bytes = Array(cleaned.utf8)
        let named = Self.styleFonts(cleaned)
        queue.async { [self] in
            if let track { ass_free_track(track) }
            last = nil
            timeline = AssTimeline()
            loaded = generation
            track = library.flatMap { ass_new_track($0) }
            guard let track else { return }
            bytes.withUnsafeBufferPointer { buffer in
                buffer.baseAddress?.withMemoryRebound(to: CChar.self, capacity: buffer.count) {
                    ass_process_codec_private(track, $0, Int32(buffer.count))
                }
            }
            // Many files number every event 0, so ReadOrder can't tell repeats apart; `seen` does.
            ass_set_check_readorder(track, 0)
            wanted = named
            giveFonts()
        }
    }

    func unload() {
        startOver(hasTrack: false)
        queue.async { [self] in
            if let track { ass_free_track(track) }
            track = nil
            timeline = AssTimeline()
        }
    }

    /// Gives the track the cues' events it hasn't had. A cue may hold several, one per line.
    func add(_ cues: [SubtitleCueEvent]) {
        var fresh: [(bytes: [UInt8], start: Int64, duration: Int64)] = []
        for cue in cues {
            for line in cue.text.split(separator: "\n", omittingEmptySubsequences: true) {
                let key = "\(cue.start)|\(cue.end)|\(line)"
                guard seen.insert(key).inserted else { continue }
                let start = Int64((cue.start * 1000).rounded())
                let duration = max(0, Int64((cue.end * 1000).rounded()) - start)
                fresh.append((Array(line.utf8), start, duration))
            }
        }
        guard !fresh.isEmpty else { return }
        queue.async { [self] in
            guard let track else { return }
            var asked = false
            for event in fresh {
                event.bytes.withUnsafeBufferPointer { buffer in
                    buffer.baseAddress?.withMemoryRebound(to: CChar.self, capacity: buffer.count) {
                        ass_process_chunk(track, $0, Int32(buffer.count), event.start, event.duration)
                    }
                }
                for name in Self.overrideFonts(event.bytes) where wanted.insert(name).inserted { asked = true }
            }
            if asked { giveFonts() }
            let events = fresh.map {
                AssTimeline.Event(start: $0.start, end: $0.start + $0.duration, moves: AssTimeline.moves($0.bytes))
            }
            timeline.add(events)
            let missing = locked { shared -> Bool in
                // Those that ended before what's drawn change none of it.
                let from = shared.moments.moments.first?.start ?? shared.now
                guard let start = events.filter({ $0.end > from }).map(\.start).min() else { return false }
                shared.moments.cut(from: start)
                return !shared.moments.covers(shared.now)
            }
            // A line for the time showing: asked for now, as nothing else would while the video is paused.
            if missing { DispatchQueue.main.async { MainActor.assumeIsolated { self.ready() } } }
        }
    }

    // MARK: Font names

    /// A name as libass compares it: a vertical font's `@` dropped, case ignored (the Android app's fontKey).
    static func fontKey(_ name: Substring) -> String {
        var key = name.trimmingCharacters(in: .whitespaces)
        if key.hasPrefix("@") { key.removeFirst() }
        return key.lowercased()
    }

    /// The families a header's styles name (`[V4+ Styles]`, by its `Format:` line's Fontname column).
    static func styleFonts(_ header: String) -> Set<String> {
        var names = Set<String>()
        var styles = false
        var column = 1
        for raw in header.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                styles = line.range(of: "styles", options: .caseInsensitive) != nil
            } else if !styles {
                continue
            } else if line.hasPrefix("Format:") {
                let fields = line.dropFirst("Format:".count).split(separator: ",", omittingEmptySubsequences: false)
                column = fields.firstIndex { $0.trimmingCharacters(in: .whitespaces).lowercased() == "fontname" } ?? 0
            } else if line.hasPrefix("Style:") {
                let fields = line.dropFirst("Style:".count).split(separator: ",", omittingEmptySubsequences: false)
                if column < fields.count {
                    let key = fontKey(fields[column])
                    if !key.isEmpty { names.insert(key) }
                }
            }
        }
        return names
    }

    /// The families a line's `\fn` tags name.
    static func overrideFonts(_ line: [UInt8]) -> [String] {
        var names: [String] = []
        let backslash = UInt8(ascii: "\\"), f = UInt8(ascii: "f"), n = UInt8(ascii: "n"), close = UInt8(ascii: "}")
        var i = 0
        while i + 3 <= line.count {
            guard line[i] == backslash, line[i + 1] == f, line[i + 2] == n else {
                i += 1
                continue
            }
            var end = i + 3
            while end < line.count, line[end] != backslash, line[end] != close { end += 1 }
            if let text = String(bytes: line[(i + 3)..<end], encoding: .utf8) {
                let key = fontKey(Substring(text))
                if !key.isEmpty { names.append(key) }
            }
            i = end
        }
        return names
    }

    /**
     * The names libass matches a script's font against: each face's family, full, PostScript and
     * typographic family names, lowercased; nil where the font can't be read (the Android app's FontNames).
     */
    static func fontNames(_ data: Data) -> Set<String>? {
        let bytes = [UInt8](data)
        func u16(_ at: Int) -> Int? { at >= 0 && at + 2 <= bytes.count ? Int(bytes[at]) << 8 | Int(bytes[at + 1]) : nil }
        func u32(_ at: Int) -> Int? {
            guard let high = u16(at), let low = u16(at + 2) else { return nil }
            return high << 16 | low
        }
        let ttc = 0x7474_6366, nameTag = 0x6E61_6D65
        var faces = [0]
        if u32(0) == ttc, let count = u32(8) { faces = (0..<min(count, 64)).compactMap { u32(12 + $0 * 4) } }
        var names = Set<String>()
        for face in faces {
            guard let tables = u16(face + 4) else { continue }
            guard let record = (0..<tables).map({ face + 12 + $0 * 16 }).first(where: { u32($0) == nameTag }),
                  let table = u32(record + 8), let count = u16(table + 2), let offset = u16(table + 4)
            else { continue }
            let strings = table + offset
            for i in 0..<count {
                let at = table + 6 + i * 12
                guard let platform = u16(at), let id = u16(at + 6), [1, 4, 6, 16].contains(id),
                      let length = u16(at + 8), let start = u16(at + 10) else { continue }
                let from = strings + start
                guard from >= 0, from + length <= bytes.count else { continue }
                let slice = Data(bytes[from..<(from + length)])
                let text: String?
                switch platform {
                case 0, 3: text = String(data: slice, encoding: .utf16BigEndian)
                case 1: text = String(data: slice, encoding: .isoLatin1)
                default: text = nil
                }
                if let text {
                    let key = fontKey(Substring(text))
                    if !key.isEmpty { names.insert(key) }
                }
            }
        }
        return names.isEmpty ? nil : names
    }

    // MARK: Drawing

    /// A 1080p picture's pixels, the Android app's most: what's asked for while `reduced`.
    static let reducedPixels = 1920.0 * 1080.0

    /// Whether to ask for no more than `reducedPixels`: frames came too late at the size asked for (`AssPace`).
    var reduced: Bool { locked { $0.reduced } }

    /**
     * What to put up for the track at `milliseconds`, its colours multiplied by `dimming`; `.unchanged` where what's
     * up stands, or its picture isn't drawn yet, and then `ready` comes once it is. `frame` is how long the video's
     * frames last, in milliseconds. Main thread only.
     */
    func show(at milliseconds: Int64, layout: Layout, dimming: Double, frame: Double) -> Output {
        let time = DispatchTime.now().uptimeNanoseconds
        let (drawn, starts) = locked { shared -> (Moments.Drawn?, Bool) in
            shared.now = milliseconds
            shared.frame = frame
            if shared.layout != layout || shared.dimming != dimming {
                // Not the first: a track opens with nothing to settle.
                if shared.layout != nil { shared.changedAt = time }
                shared.layout = layout
                shared.dimming = dimming
                shared.epoch += 1
                shared.moments.removeAll()
            }
            let (drawn, missing) = shared.moments.take(at: milliseconds)
            shared.asked = missing ? milliseconds : nil
            let starts = !shared.working && Self.hasWork(shared, at: time)
            if starts { shared.working = true }
            return (drawn, starts)
        }
        if starts { queue.async { [self] in step() } }
        guard let drawn, drawn.id != shownID else { return .unchanged }
        shownID = drawn.id
        return drawn.picture.isEmpty ? .empty : .frame(drawn.picture)
    }

    private static func hasWork(_ shared: Shared, at time: UInt64) -> Bool {
        guard shared.hasTrack, shared.layout != nil else { return false }
        if shared.asked != nil { return true }
        return time - shared.changedAt >= settleNanos
            && shared.moments.next(now: shared.now, window: ahead) != nil
            && shared.moments.hasRoom(now: shared.now, bytes: shared.bytes)
    }

    /// Queue only: draws what's asked for, else the next moment ahead, then lets a new track or lines waiting go
    /// first and looks again. With nothing to draw it stops, until `show` finds something.
    private func step() {
        let time = DispatchTime.now().uptimeNanoseconds
        let job = locked { shared -> Job? in
            // A track on its way is loaded by a block behind this one.
            guard Self.hasWork(shared, at: time), loaded == shared.generation, let layout = shared.layout,
                  let start = shared.asked ?? shared.moments.next(now: shared.now, window: Self.ahead) else {
                shared.working = false
                return nil
            }
            let asked = shared.asked != nil
            shared.asked = nil
            return Job(start: start, asked: asked, layout: layout, dimming: shared.dimming, frame: shared.frame,
                       generation: shared.generation, epoch: shared.epoch)
        }
        guard let job else { return }
        let end = timeline.next(after: job.start, frame: job.frame)
        let started = DispatchTime.now().uptimeNanoseconds
        let (drawn, settled) = draw(at: job.start, layout: job.layout, dimming: job.dimming)
        let took = DispatchTime.now().uptimeNanoseconds - started
        let late = locked { shared -> Bool? in
            guard job.generation == shared.generation, job.epoch == shared.epoch else { return nil }
            let moment = Moments.Moment(start: job.start, end: end, drawn: drawn)
            if job.asked { shared.moments.fill(moment) } else { shared.moments.append(moment) }
            if let asked = shared.asked, asked >= job.start, asked < end { shared.asked = nil }
            return job.asked || job.start < shared.now
        }
        if let late {
            note(took: took, late: late, settled: settled, layout: job.layout)
            // One missing as it was due goes up at once, also while the video is paused.
            if late { DispatchQueue.main.async { MainActor.assumeIsolated { self.ready() } } }
        }
        queue.async { [self] in step() }
    }

    /// Queue only. `settled` is false for the first drawing of a layout.
    private func draw(at milliseconds: Int64, layout: Layout, dimming: Double) -> (drawn: Moments.Drawn, settled: Bool) {
        func new(_ pieces: [Piece]) -> Moments.Drawn {
            drawings += 1
            let bytes = pieces.reduce(0) { $0 + $1.image.bytesPerRow * $1.image.height }
            return Moments.Drawn(id: drawings, bytes: bytes, picture: pieces)
        }
        guard let renderer, let track, layout.frameWidth > 0, layout.frameHeight > 0,
              layout.pictureWidth > 0, layout.pictureHeight > 0 else {
            last = nil
            return (new([]), false)
        }
        let settled = applied == layout
        if !settled {
            applied = layout
            ass_set_frame_size(renderer, layout.frameWidth, layout.frameHeight)
            // The video's own size; libass works the pixel aspect out from it and the picture's place.
            let stored = layout.videoWidth > 0 && layout.videoHeight > 0
            ass_set_storage_size(renderer, stored ? layout.videoWidth : layout.pictureWidth,
                                 stored ? layout.videoHeight : layout.pictureHeight)
            ass_set_margins(renderer, layout.top, layout.bottom, layout.left, layout.right)
            ass_set_use_margins(renderer, layout.useMargins ? 1 : 0)
            ass_set_font_scale(renderer, layout.fontScale)
            ass_set_line_position(renderer, layout.linePosition)
            override(layout.forced, renderer: renderer)
        }
        var changed: Int32 = 0
        let started = DispatchTime.now().uptimeNanoseconds
        let images = ass_render_frame(renderer, track, milliseconds, &changed)
        if changed == 0, dimming == drawnDimming, let last { return (last, settled) }
        drawnDimming = dimming
        let rendered = DispatchTime.now().uptimeNanoseconds
        let drawn = new(Self.compose(images, dimming: dimming))
        last = drawn
        timing = (rendered - started, DispatchTime.now().uptimeNanoseconds - rendered)
        return (drawn, settled)
    }

    /// Queue only: how long it took, for the pace and the log.
    private func note(took: UInt64, late: Bool, settled: Bool, layout: Layout) {
        let now = DispatchTime.now().uptimeNanoseconds
        noteTiming(took: took, late: late, at: now, layout: layout)
        // The first frame of a layout draws every glyph anew, so it says nothing of the pace.
        let large = Double(layout.frameWidth) * Double(layout.frameHeight) > Self.reducedPixels * 1.01
        guard settled, pace.note(took: took, late: late, at: now, large: large) else { return }
        let reduced = pace.reduced
        locked { $0.reduced = reduced }
        EngineLogBook.note(reduced
            ? "[subtitles] frames too late at \(layout.frameWidth)x\(layout.frameHeight): drawn at 1080p for now"
            : "[subtitles] frames quick again: drawn at the screen's own size")
    }

    /// Queue only. The font scale always sizes dialogue alone; forced, the page's look goes on it too.
    private func override(_ forced: ForcedStyle?, renderer: OpaquePointer) {
        var bits = ASS_OVERRIDE_BIT_SELECTIVE_FONT_SCALE.rawValue
        if let forced {
            bits |= ASS_OVERRIDE_BIT_FONT_NAME.rawValue | ASS_OVERRIDE_BIT_FONT_SIZE_FIELDS.rawValue
                | ASS_OVERRIDE_BIT_COLORS.rawValue | ASS_OVERRIDE_BIT_BORDER.rawValue
            // The Android app also forces the blur: ASS_OVERRIDE_BIT_BLUR, 1 << 11, from libass 0.17.4. The
            // swift-libass package's 0.17.3 doesn't name it and ignores the bit; a newer one takes it.
            bits |= 1 << 11
            // libass reads the override style as set for a 288-line script, the page's sizes being 720 lines'.
            let units = 288.0 / 720.0
            var style = ASS_Style()
            style.FontSize = forced.fontSize * units
            style.PrimaryColour = forced.color
            style.SecondaryColour = forced.color
            style.OutlineColour = forced.outlineColor
            style.BackColour = forced.backColor
            style.Bold = forced.bold ? 1 : 0
            style.ScaleX = 1
            style.ScaleY = 1
            // mpv's outline-and-shadow and background box.
            style.BorderStyle = forced.boxed ? 4 : 1
            style.Outline = forced.outline * units
            style.Shadow = forced.shadow * units
            style.Alignment = 2
            let margin = Int32((forced.margin * units).rounded())
            style.MarginL = margin
            style.MarginR = margin
            style.MarginV = margin
            // libass keeps its own copy of the name.
            forced.fontName.withCString { name in
                style.FontName = UnsafeMutablePointer(mutating: name)
                ass_set_selective_style_override(renderer, &style)
            }
        }
        ass_set_selective_style_override_enabled(renderer, Int32(bits))
    }

    // MARK: Timings

    /// Queue only: what the last picture took libass and the blend.
    private var timing: (render: UInt64, compose: UInt64) = (0, 0)
    /// Queue only: the slowest frame since the last report, how many went over a frame's time, and how many of
    /// those weren't ready as they were due.
    private var slowest: (took: UInt64, render: UInt64, compose: UInt64, size: String) = (0, 0, 0, "")
    private var slowFrames = 0
    private var lateFrames = 0
    private var reportedAt: UInt64 = 0

    /**
     * Logs the frames libass and the blend took longer than a 24 Hz frame over (`[subtitles] slow`), and how many
     * of them showed late for it, at most every 10 s, in the app menu's subtitle log, so heavy typesetting shows
     * which part costs, as the Android app counts its renders and blends.
     */
    private func noteTiming(took: UInt64, late: Bool, at now: UInt64, layout: Layout) {
        guard took > Self.slowNanos else { return }
        slowFrames += 1
        if late { lateFrames += 1 }
        if took > slowest.took {
            slowest = (took, timing.render, timing.compose, "\(layout.frameWidth)x\(layout.frameHeight)")
        }
        guard now - reportedAt > 10_000_000_000 else { return }
        reportedAt = now
        EngineLogBook.note("[subtitles] slow: \(slowFrames) frames over \(Self.slowNanos / 1_000_000) ms, \(lateFrames) of them late; slowest libass \(slowest.render / 1_000_000) ms, blend \(slowest.compose / 1_000_000) ms, drawn at \(slowest.size)")
        slowFrames = 0
        lateFrames = 0
        slowest = (0, 0, 0, "")
    }

    private static let slowNanos: UInt64 = 42_000_000

    /**
     * Lays libass's bitmaps (shadows, outlines, then fills, each an alpha mask in one colour) over each other
     * with the Android app's blend (AssBlend.c), into one premultiplied picture for each area of the screen
     * that has any (`areas`): with a title at the top and dialogue at the bottom, one picture of both would be
     * mostly nothing, and at 4K four times as much of it. No two areas overlap, so libass's order only matters
     * within one.
     *
     * The colours are multiplied by `dimming` as they go in, which comes out as dimming the finished picture would.
     * The pictures are BGRA in memory, as the screen takes them, so Core Animation needn't convert each on the
     * main thread: the blend treats its colours alike, so it's handed red and blue the other way round.
     */
    private static func compose(_ first: UnsafeMutablePointer<ASS_Image>?, dimming: Double) -> [Piece] {
        var images: [ASS_Image] = []
        var node = first
        while let image = node?.pointee {
            if image.w > 0, image.h > 0, image.color & 0xff != 0xff { images.append(image) }
            node = image.next
        }
        let boxes = images.map { image in
            let x = Int(image.dst_x), y = Int(image.dst_y)
            return AssBox(x0: x, y0: y, x1: x + Int(image.w), y1: y + Int(image.h))
        }
        return AssBox.areas(boxes).compactMap { area in
            guard let context = CGContext(
                data: nil, width: area.width, height: area.height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            ), let data = context.data else { return nil }
            context.clear(CGRect(x: 0, y: 0, width: area.width, height: area.height))
            let rowBytes = context.bytesPerRow
            let pixels = data.bindMemory(to: UInt8.self, capacity: rowBytes * area.height)
            for (image, box) in zip(images, boxes) where area.contains(box) {
                guard let bitmap = image.bitmap else { continue }
                aio_ass_blend(bitmap, image.w, image.h, image.stride, blendColor(image.color, dimming: dimming),
                              pixels + (box.y0 - area.y0) * rowBytes + (box.x0 - area.x0) * 4, Int32(rowBytes))
            }
            guard let picture = context.makeImage() else { return nil }
            return Piece(image: picture, rect: CGRect(x: area.x0, y: area.y0, width: area.width, height: area.height))
        }
    }

    /// libass's `RRGGBBAA` as the blend is handed it: dimmed, and with red and blue swapped.
    private static func blendColor(_ color: UInt32, dimming: Double) -> UInt32 {
        func part(_ shift: UInt32) -> UInt32 {
            UInt32((Double((color >> shift) & 0xff) * min(1, max(0, dimming))).rounded())
        }
        return part(8) << 24 | part(16) << 16 | part(24) << 8 | (color & 0xff)
    }
}

/// A rectangle in the frame's pixels, its far edges not included.
struct AssBox: Equatable {
    var x0: Int, y0: Int, x1: Int, y1: Int

    var width: Int { x1 - x0 }
    var height: Int { y1 - y0 }
    var size: Int { width * height }

    func contains(_ other: AssBox) -> Bool {
        x0 <= other.x0 && y0 <= other.y0 && x1 >= other.x1 && y1 >= other.y1
    }

    func union(_ other: AssBox) -> AssBox {
        AssBox(x0: min(x0, other.x0), y0: min(y0, other.y0), x1: max(x1, other.x1), y1: max(y1, other.y1))
    }

    /// They overlap, or have less than `near` pixels between them.
    func meets(_ other: AssBox) -> Bool {
        x0 < other.x1 + Self.near && other.x0 < x1 + Self.near && y0 < other.y1 + Self.near && other.y0 < y1 + Self.near
    }

    private static let near = 16
    private static let mostAreas = 8

    /// The fewest areas that hold every box whole without overlapping each other, `mostAreas` at most: past that,
    /// the two that waste the least together become one.
    static func areas(_ boxes: [AssBox]) -> [AssBox] {
        var areas: [AssBox] = []
        /// Takes in every area the box meets, which can make it meet more.
        func add(_ box: AssBox) {
            var box = box
            while let index = areas.firstIndex(where: { $0.meets(box) }) { box = box.union(areas.remove(at: index)) }
            areas.append(box)
        }
        for box in boxes {
            // Most of libass's bitmaps lie on the one before.
            if let last = areas.last, last.contains(box) { continue }
            add(box)
            while areas.count > mostAreas {
                var best = (first: 0, second: 1, waste: Int.max)
                for i in areas.indices {
                    for j in areas.indices where j > i {
                        let waste = areas[i].union(areas[j]).size - areas[i].size - areas[j].size
                        if waste < best.waste { best = (i, j, waste) }
                    }
                }
                let second = areas.remove(at: best.second)
                add(areas.remove(at: best.first).union(second))
            }
        }
        return areas
    }
}

/**
 * Whether subtitles are drawn at the screen's own size or at 1080p's. A 4K picture has four times the pixels to draw
 * and blend, which heavy typesetting can take longer over than the video's frames last, for longer than what's drawn
 * ahead lasts. Several slow frames in a row that weren't ready as they were due bring it down; one alone is a seek, or
 * a new line's glyphs being drawn for the first time. It goes back up once every frame for a while has been so quick that four times the work would be in time too.
 */
struct AssPace {
    private(set) var reduced = false
    private var lateInRow = 0
    private var calmSince: UInt64 = 0

    static let lateNanos: UInt64 = 33_000_000
    static let quickNanos: UInt64 = lateNanos / 5
    static let calmNanos: UInt64 = 10_000_000_000
    static let mostLate = 3

    /// A frame that took `took`, `late` when it wasn't ready as it was due; `large` when it was drawn at more than
    /// 1080p's size. True when `reduced` changed.
    mutating func note(took: UInt64, late: Bool, at now: UInt64, large: Bool) -> Bool {
        if reduced {
            // One asked for before it came down.
            guard !large else { return false }
            if took > Self.quickNanos { calmSince = now }
            guard now >= calmSince, now - calmSince >= Self.calmNanos else { return false }
            reduced = false
            lateInRow = 0
            return true
        }
        guard large, late, took > Self.lateNanos else {
            lateInRow = 0
            return false
        }
        lateInRow += 1
        guard lateInRow >= Self.mostLate else { return false }
        reduced = true
        calmSince = now
        return true
    }
}

/// One cue's events, as the engine timed them, in seconds of the source's clock.
struct SubtitleCueEvent {
    let text: String
    let start: Double
    let end: Double
}

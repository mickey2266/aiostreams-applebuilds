import Foundation

/**
 * When an ASS track's picture can change: as an event starts or ends, and at each frame of the video while one that
 * moves shows. Between those libass would draw the same picture again, so one drawn at the first moment stands until
 * the next, and signs that change every few frames, as an anime's typesetting does, are drawn once each.
 *
 * All times are milliseconds on the track's own clock.
 */
struct AssTimeline {
    struct Event {
        let start: Int64
        let end: Int64
        /// Its picture changes while it shows (`moves(_:)`).
        let moves: Bool
    }

    /// Every start and end, in order, each once.
    private var edges: [Int64] = []
    /// The events that move, by start, and the latest end of each and those before it.
    private var moving: [Event] = []
    private var reach: [Int64] = []

    mutating func add(_ events: [Event]) {
        let shown = events.filter { $0.end > $0.start }
        guard !shown.isEmpty else { return }
        // A few at a time as the video plays; a file's whole script at once.
        if shown.count <= Self.few {
            for event in shown {
                for edge in [event.start, event.end] {
                    let at = Self.count(in: edges, upTo: edge)
                    if at == 0 || edges[at - 1] != edge { edges.insert(edge, at: at) }
                }
            }
        } else {
            var all = edges
            all.reserveCapacity(edges.count + shown.count * 2)
            for event in shown {
                all.append(event.start)
                all.append(event.end)
            }
            all.sort()
            edges.removeAll(keepingCapacity: true)
            for edge in all where edges.last != edge { edges.append(edge) }
        }

        let added = shown.filter(\.moves)
        guard !added.isEmpty else { return }
        var first = moving.count
        if added.count <= Self.few {
            for event in added {
                let at = moving.firstIndexFromEnd { $0.start <= event.start }
                moving.insert(event, at: at)
                first = min(first, at)
            }
        } else {
            moving.append(contentsOf: added)
            moving.sort { $0.start < $1.start }
            first = 0
        }
        reach.removeSubrange(first...)
        for event in moving[first...] { reach.append(max(reach.last ?? .min, event.end)) }
    }

    /// How long the picture drawn at `time` stands: to the next start or end, or to the video's next frame while
    /// something moves; `.max` with nothing more to come. Frames are counted from 0, `frame` milliseconds each.
    func next(after time: Int64, frame: Double) -> Int64 {
        let at = Self.count(in: edges, upTo: time)
        let edge = at < edges.count ? edges[at] : .max
        guard moves(at: time), frame > 0 else { return edge }
        var index = (Double(time) / frame).rounded(.down) + 1
        while Int64((index * frame).rounded()) <= time { index += 1 }
        return min(edge, Int64((index * frame).rounded()))
    }

    private func moves(at time: Int64) -> Bool {
        var low = 0, high = moving.count
        while low < high {
            let middle = (low + high) / 2
            if moving[middle].start <= time { low = middle + 1 } else { high = middle }
        }
        return low > 0 && reach[low - 1] > time
    }

    /// How many of `sorted` are `value` or less.
    private static func count(in sorted: [Int64], upTo value: Int64) -> Int {
        var low = 0, high = sorted.count
        while low < high {
            let middle = (low + high) / 2
            if sorted[middle] <= value { low = middle + 1 } else { high = middle }
        }
        return low
    }

    private static let few = 32
    /// How the tags of what changes while it shows begin (`\fad` and `\fade`; `\k`, `\kf`, `\ko`, `\K`), and the effects.
    private static let changing = ["t", "move", "fad", "k", "K"].map { Array($0.utf8) }
    private static let scrolling = ["Banner", "Scroll"].map { Array($0.utf8) }

    /**
     * Whether an event line (`ReadOrder,Layer,Style,Name,MarginL,MarginR,MarginV,Effect,Text`) draws a picture that
     * changes while it shows: a transform (`\t`), a move, a fade or karaoke in its tags, or one of the effects libass
     * scrolls. One taken for moving that doesn't only costs a drawing each frame.
     */
    static func moves(_ line: [UInt8]) -> Bool {
        let backslash = UInt8(ascii: "\\"), comma = UInt8(ascii: ","), space = UInt8(ascii: " "), tab = UInt8(ascii: "\t")
        func has(_ words: [[UInt8]], at index: Int) -> Bool {
            words.contains { word in index + word.count <= line.count && line[index..<(index + word.count)].elementsEqual(word) }
        }
        var commas = 0
        var index = 0
        while index < line.count {
            let byte = line[index]
            index += 1
            if commas < 8, byte == comma {
                commas += 1
                if commas == 7, has(scrolling, at: index) { return true }
            } else if commas == 8, byte == backslash {
                while index < line.count, line[index] == space || line[index] == tab { index += 1 }
                if has(changing, at: index) { return true }
            }
        }
        return false
    }
}

private extension Array {
    /// Where to insert after the last element `holds` is true of, looking from the end, near which most go.
    func firstIndexFromEnd(where holds: (Element) -> Bool) -> Int {
        (lastIndex(where: holds) ?? -1) + 1
    }
}

/**
 * The pictures drawn for the moments from the one showing on, in order, each with how long it stands. The Android
 * app's queue of moments (its `AssSurface`), kept by time rather than by the video's frames.
 */
struct AssMoments<Picture> {
    /// A drawing. Moments whose picture didn't change share one.
    struct Drawn {
        let id: Int
        let bytes: Int
        let picture: Picture
    }

    struct Moment {
        let start: Int64
        var end: Int64
        let drawn: Drawn
    }

    private(set) var moments: [Moment] = []
    /// Where the moments drawn so far end; nil with none.
    private(set) var planned: Int64?

    /// How long after its end a picture still goes up when the next isn't drawn: a late one is better than none
    /// where drawing falls behind, and one from before a seek is not.
    static var longestLate: Int64 { 500 }

    /// The most a run ahead holds, as the Android app's.
    static var most: Int { 64 }

    mutating func removeAll() {
        moments.removeAll()
        planned = nil
    }

    /// Lines changed what shows from `start` on.
    mutating func cut(from start: Int64) {
        while let last = moments.last, last.start >= start { moments.removeLast() }
        if let last = moments.last, last.end > start { moments[moments.count - 1].end = start }
        if let planned, planned > start { self.planned = start }
    }

    /// The picture to show at `now`, and whether the one for `now` is still to be drawn. Lets go of those passed.
    mutating func take(at now: Int64) -> (drawn: Drawn?, missing: Bool) {
        guard let index = moments.lastIndex(where: { $0.start <= now }) else { return (nil, true) }
        if index > 0 { moments.removeFirst(index) }
        let moment = moments[0]
        if now < moment.end { return (moment.drawn, false) }
        return (now - moment.end < Self.longestLate ? moment.drawn : nil, true)
    }

    /// Whether the picture for `now` is drawn.
    func covers(_ now: Int64) -> Bool { moments.contains { $0.start <= now && now < $0.end } }

    /// The moment to draw next: where the run ahead ends, or `now` where there's none; nil once it reaches `window` ahead.
    func next(now: Int64, window: Int64) -> Int64? {
        guard let planned, planned > now else { return now }
        // `planned` can be `.max` and `now` below 0, so not their difference.
        return planned <= now + window ? planned : nil
    }

    /// Whether another may be drawn ahead: `most` moments in `bytes`, though always two, however large.
    func hasRoom(now: Int64, bytes: Int) -> Bool {
        guard moments.count < Self.most else { return false }
        if moments.reduce(0, { $0 + ($1.start > now ? 1 : 0) }) < 2 { return true }
        var held = 0
        var counted: Int?
        for moment in moments where moment.drawn.id != counted {
            counted = moment.drawn.id
            held += moment.drawn.bytes
        }
        return held < bytes
    }

    /// A moment drawn at the end of the run ahead.
    mutating func append(_ moment: Moment) {
        cut(from: moment.start)
        moments.append(moment)
        planned = moment.end
    }

    /// A moment that was missing as it was due, as after a seek. A run that goes on from it stays.
    mutating func fill(_ moment: Moment) {
        let later = moments.filter { $0.start > moment.start }
        guard let first = later.first, first.start <= moment.end else { return append(moment) }
        let end = planned
        append(Moment(start: moment.start, end: first.start, drawn: moment.drawn))
        moments.append(contentsOf: later)
        planned = end
    }
}

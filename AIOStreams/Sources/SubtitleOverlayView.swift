import AetherEngineFeatures
import AVFoundation
import Combine
import UIKit

/// The page's subtitle style, in the units mpv and libass share (sizes at a 720-line script).
struct SubtitleLook: Equatable {
    var scale: Double = 1
    var bold = false
    var color = UIColor.white
    var outlineColor = UIColor.black
    var outlineSize: Double = 3
    var shadowSize: Double = 0
    var fontFamily: String?
    var backColor = UIColor.clear
    var box = false
    /// Draws the page's style over a styled file's own colours.
    var forceStyle = false
    /// Percent of the height from the top where the bottom line sits.
    var position: Double = 100
    /// The page's Brightness over HDR video, in percent: how bright subtitles are drawn over HDR video.
    var hdrBrightness: Double = 100

    /// mpv's `sub-font-size` default, at 720 lines.
    static let baseFontSize = 55.0

    init() {}

    init(json: [String: Any]) {
        scale = JSON.number(json["scale"]) ?? 1
        bold = json["bold"] as? Bool ?? false
        color = JSON.color(json["color"]) ?? .white
        outlineColor = JSON.color(json["outlineColor"]) ?? .black
        outlineSize = JSON.number(json["outlineSize"]) ?? 0
        shadowSize = JSON.number(json["shadowSize"]) ?? 0
        fontFamily = SubtitleLook.family(json["font"] as? String)
        backColor = JSON.color(json["backColor"]) ?? .clear
        box = json["box"] as? Bool ?? false
        forceStyle = (json["override"] as? String) == "force"
        position = JSON.number(json["position"]) ?? 100
        hdrBrightness = min(max(JSON.number(json["hdrBrightness"]) ?? 100, 0), 100)
    }

    /// The page's font names, as iOS knows them.
    static func family(_ name: String?) -> String? {
        switch name {
        case "serif": return "Georgia"
        case "monospace", "serif-monospace": return "Menlo"
        case "casual": return "Chalkboard SE"
        case "cursive": return "Snell Roundhand"
        default: return nil
        }
    }
}

/// Draws the engine's subtitle cues over the video and beneath the page, against the source clock.
final class SubtitleOverlayView: UIView {
    var look = SubtitleLook() {
        didSet {
            guard look != oldValue else { return }
            if look.forceStyle != oldValue.forceStyle, let engine = assEngine { chooseASS(engine) }
            if look.scale != oldValue.scale || look.position != oldValue.position
                || look.hdrBrightness != oldValue.hdrBrightness {
                applyASSLayout()
                renderASS()
            }
            setNeedsDisplay()
        }
    }
    /// Whether the playing video is HDR (HDR10, HDR10+, HLG or Dolby Vision), which `look.hdrBrightness` dims for.
    private var hdrVideo = false {
        didSet { if hdrVideo != oldValue { setNeedsDisplay(); renderASS() } }
    }

    /**
     * What each colour is multiplied by: the page's Brightness over HDR video while the video is HDR, 1
     * otherwise. White text at the SDR white the screen maps the page to can glare against a dark HDR
     * picture. The percent of the gamma-encoded values, as the web player and the Apple TV app scale their
     * subtitles' colours, so a setting dims as much here as there.
     */
    private var dimming: CGFloat { hdrVideo ? CGFloat(look.hdrBrightness / 100) : 1 }

    /// Seconds the subtitles show later than the file says.
    var delay: Double = 0 { didSet { if delay != oldValue { timeMoved() } } }
    /// Off while the page's mini player or a menu covers the picture.
    var shown = true { didSet { isHidden = !shown; updateLink() } }
    var videoSize: CGSize = .zero { didSet { if videoSize != oldValue { setNeedsDisplay(); renderASS() } } }
    var gravity: AVLayerVideoGravity = .resizeAspect { didSet { setNeedsDisplay(); renderASS() } }

    private var cues: [SubtitleCue] = []
    private var time: Double = 0
    private var visible: [Int] = []

    /**
     * The engine's clock is read about every 0.1 s (AVPlayer's periodic observer), so on its own it draws ASS
     * animation, fades and karaoke at 10 frames a second and shows or removes each cue up to 100 ms late. Between
     * readings, while the video plays, a display link runs the time on from the last reading at the video's
     * speed. It's only a run-on: each reading takes over, a stopped clock isn't followed more than `runOnLimit`
     * past its last reading, and it rests while the video doesn't play or there's nothing to draw. As on the
     * Apple TV (its `SubtitleOverlay`).
     */
    private var displayLink: CADisplayLink?
    /// The last engine reading, and when it came.
    private var clockBase: (seconds: Double, at: CFTimeInterval)?
    /// Seconds of media per second of the display's time while the video plays; 0 when it doesn't.
    private var runRate: Double = 0
    private static let runOnLimit: Double = 0.3
    /// A reading this far behind where the link has run to is the same moment read a little late, not a step back.
    private static let readingJitter: Double = 0.08

    /// libass, while the active track is ASS or SSA and the page's style doesn't override it.
    private var ass: AssRenderer?
    private var assHeader: String?
    /// The track libass has, so a switch between two with the same header still starts over.
    private var assTrack: Int?
    private var assFrame: AssRenderer.Frame? { didSet { placeASS() } }
    /// Shows libass's picture, so a new one costs the main thread no drawing: `draw` would redraw the whole
    /// view for each, at the display's rate through an animation.
    private let assView = UIImageView()
    /// The pixels of a point, and the picture's size in pixels, that `assFrame` was drawn for.
    private var assScale: CGFloat = 1
    private var assSize: CGSize = .zero
    private var assRendering = false
    private var assWanted = false
    private var assFonts: [FontAttachment] = []
    private weak var assEngine: AetherEngine?
    /// The active track's events are raw ASS lines (the engine keeps their markup for libass),
    /// which, when the page's style overrides them, are drawn here as their words alone.
    private var rawASS = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
        contentMode = .redraw
        assView.isHidden = true
        addSubview(assView)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func setCues(_ cues: [SubtitleCue]) {
        self.cues = cues
        if let ass {
            // `draw` has nothing of libass's to draw, and a typeset file's lines come often.
            ass.feed(cues)
            renderASS()
        } else {
            refresh(force: true)
        }
        updateLink()
    }

    /// A reading of the engine's clock, on the track's own time.
    func setTime(_ seconds: Double) {
        // While playing, one a little behind where the link has run to is the same moment read late.
        let behind = time - seconds
        if runRate <= 0 || behind <= 0 || behind >= Self.readingJitter { time = seconds }
        clockBase = (seconds, CACurrentMediaTime())
        timeMoved()
    }

    private func timeMoved() {
        if ass != nil { renderASS() } else { refresh() }
    }

    /// The video plays at `rate` seconds of media a second, or doesn't (0): the display link runs the time
    /// on between readings while it does, and rests otherwise, the time then being the last reading.
    func setPlaying(rate: Double) {
        let next = rate.isFinite ? max(0, rate) : 0
        guard next != runRate else { return }
        runRate = next
        // Starts from where the subtitles are, not from a reading made before a pause.
        if next > 0 { clockBase = (time, CACurrentMediaTime()) }
        updateLink()
    }

    /// Runs while the video plays and there are subtitles to draw where they can be seen.
    private func updateLink() {
        let wanted = runRate > 0 && window != nil && shown && (ass != nil || !cues.isEmpty)
        guard wanted else {
            displayLink?.invalidate()
            displayLink = nil
            return
        }
        guard displayLink == nil else { return }
        let proxy = LinkProxy(self)
        let link = CADisplayLink(target: proxy, selector: #selector(LinkProxy.fire(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func runOn() {
        // Hidden while Picture in Picture has the video, say: the readings alone keep the time.
        guard !isHidden, runRate > 0, let base = clockBase else { return }
        let ahead = min((CACurrentMediaTime() - base.at) * runRate, Self.runOnLimit)
        let next = base.seconds + ahead
        guard next > time else { return }
        time = next
        timeMoved()
    }

    /// What the display link calls, so it doesn't hold the overlay: it ends itself once the overlay is gone.
    private final class LinkProxy: NSObject {
        weak var overlay: SubtitleOverlayView?
        init(_ overlay: SubtitleOverlayView) { self.overlay = overlay }

        @objc func fire(_ link: CADisplayLink) {
            MainActor.assumeIsolated {
                guard let overlay else { return link.invalidate() }
                overlay.runOn()
            }
        }
    }

    func clear() {
        cues = []
        clockBase = nil
        assFrame = nil
        refresh(force: true)
        updateLink()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateLink()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        placeASS()
        renderASS()
    }

    // MARK: ASS and SSA through libass

    /// Keeps libass on the active track while it's ASS or SSA, with the file's fonts.
    func follow(_ engine: AetherEngine, into bag: inout Set<AnyCancellable>) {
        assEngine = engine
        Publishers.Merge3(
            engine.$activeSubtitleTrackIndex.map { _ in () },
            engine.$subtitleTracks.map { _ in () },
            engine.$sidecarASSHeader.map { _ in () }
        )
        // After the change lands: a @Published sends before it stores.
        .receive(on: DispatchQueue.main)
        .sink { [weak self, weak engine] in
            guard let self, let engine else { return }
            self.chooseASS(engine)
        }
        .store(in: &bag)
        // The video's dynamic range, which can settle after the first picture (a late HDR10+ or Dolby
        // Vision label), for Brightness over HDR video.
        engine.$videoFormat
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] format in self?.hdrVideo = format != .sdr }
            .store(in: &bag)
        engine.$fontAttachments
            .receive(on: DispatchQueue.main)
            .sink { [weak self] fonts in
                self?.assFonts = fonts
                self?.ass?.add(fonts: fonts)
                self?.renderASS()
            }
            .store(in: &bag)
    }

    private func chooseASS(_ engine: AetherEngine) {
        let track = engine.subtitleTracks.first { $0.id == engine.activeSubtitleTrackIndex }
        let styled = track.map { AssRenderer.handles(codec: $0.codec) } ?? false
        rawASS = styled
        let header = styled && !look.forceStyle ? (track?.assHeader ?? engine.sidecarASSHeader) : nil
        let id = header == nil ? nil : track?.id
        guard header != assHeader || id != assTrack else { return }
        assHeader = header
        assTrack = id
        assFrame = nil
        if let header {
            if ass == nil {
                ass = AssRenderer()
                ass?.add(fonts: assFonts)
                applyASSLayout()
            }
            ass?.load(header: header)
            ass?.feed(cues)
        } else {
            ass = nil
        }
        refresh(force: true)
        renderASS()
        updateLink()
    }

    /// The page's Size and Position on libass: its position is where the bottom line sits, as a
    /// percent of the height from the top, and libass's runs from the bottom.
    private func applyASSLayout() {
        ass?.setLayout(scale: look.scale, position: 100 - look.position)
    }

    /// One frame at a time from libass, always for the latest time.
    private func renderASS() {
        guard let ass else { return }
        guard !assRendering else {
            assWanted = true
            return
        }
        let video = videoRect
        guard video.width > 0, video.height > 0 else { return }
        let scale = window?.screen.scale ?? traitCollection.displayScale
        assRendering = true
        let size = CGSize(width: (video.width * scale).rounded(), height: (video.height * scale).rounded())
        ass.render(at: time - delay, size: size, video: videoSize, dimming: Double(dimming)) { [weak self, weak ass] frame in
            guard let self else { return }
            self.assRendering = false
            // Not one from a renderer let go of meanwhile, as the track changed or went.
            if let ass, ass === self.ass, frame?.image !== self.assFrame?.image {
                self.assScale = scale
                self.assSize = size
                self.assFrame = frame
            }
            if self.assWanted {
                self.assWanted = false
                self.renderASS()
            }
        }
    }

    /// Puts libass's picture where it belongs on the video, on whole pixels so it stays sharp. Drawn for another
    /// size, as the video shrinks to the mini player or the screen turns, it goes along until the next is drawn.
    private func placeASS() {
        guard let frame = assFrame, videoRect.width > 0 else {
            assView.image = nil
            assView.isHidden = true
            return
        }
        if assView.image?.cgImage !== frame.image { assView.image = UIImage(cgImage: frame.image) }
        let video = videoRect
        let fits = abs(video.width * assScale - assSize.width) < 1
        let scale = fits ? assScale : assSize.width / video.width
        assView.frame = CGRect(
            x: ((video.minX * scale).rounded() + frame.rect.minX) / scale,
            y: ((video.minY * scale).rounded() + frame.rect.minY) / scale,
            width: frame.rect.width / scale, height: frame.rect.height / scale
        )
        assView.isHidden = false
    }

    private var showing: [SubtitleCue] {
        let at = time - delay
        return cues.filter { $0.startTime <= at && at < $0.endTime }
    }

    private func refresh(force: Bool = false) {
        let ids = showing.map(\.id)
        if force || ids != visible {
            visible = ids
            setNeedsDisplay()
        }
    }

    /// Where the picture sits in the view.
    private var videoRect: CGRect {
        guard videoSize.width > 0, videoSize.height > 0 else { return bounds }
        switch gravity {
        case .resize: return bounds
        case .resizeAspectFill:
            let scale = max(bounds.width / videoSize.width, bounds.height / videoSize.height)
            let size = CGSize(width: videoSize.width * scale, height: videoSize.height * scale)
            return CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2, width: size.width, height: size.height)
        default:
            return AVMakeRect(aspectRatio: videoSize, insideRect: bounds)
        }
    }

    override func draw(_ rect: CGRect) {
        drawSubtitles()
        // Over HDR video, everything drawn (text, its box and outline, pictures) dims to the page's Brightness
        // over HDR video, as libass's picture comes already: black at the rest of the way, only where something is drawn,
        // scales each colour and keeps its transparency.
        let factor = dimming
        guard factor < 1, let context = UIGraphicsGetCurrentContext() else { return }
        context.saveGState()
        context.setBlendMode(.sourceAtop)
        context.setFillColor(UIColor.black.withAlphaComponent(1 - factor).cgColor)
        context.fill(rect)
        context.restoreGState()
    }

    private func drawSubtitles() {
        // libass's picture is `assView`'s.
        guard ass == nil else { return }
        let cues = showing
        guard !cues.isEmpty, let context = UIGraphicsGetCurrentContext() else { return }
        let video = videoRect.intersection(bounds).isNull ? bounds : videoRect
        // Text is sized to what shows of the picture, so a cropped fill doesn't push lines off screen.
        let shownVideo = video.intersection(bounds)
        var bottomStack: [NSAttributedString] = []
        var placed: [(NSAttributedString, Int, CGPoint?)] = []
        let line = bottomLine(video: shownVideo)

        for cue in cues {
            switch cue.body {
            case .image(let image):
                drawImage(image, in: video, below: line, context: context)
            case .text(let raw):
                // A file's ASS tags in plain text are its instructions, not its words.
                let (text, alignment) = SubtitleTags.clean(rawASS ? AssRenderer.eventText(raw) : raw)
                let string = attributed(runs: nil, text: text, height: shownVideo.height)
                route(string, placement: cue.placement ?? alignment.map { SubtitleTextPlacement(alignment: $0, position: nil) },
                      bottom: &bottomStack, placed: &placed)
            case .richText(let runs):
                let string = attributed(runs: runs, text: nil, height: shownVideo.height)
                let alignment = SubtitleTags.clean(runs.map(\.text).joined()).alignment
                route(string, placement: cue.placement ?? alignment.map { SubtitleTextPlacement(alignment: $0, position: nil) },
                      bottom: &bottomStack, placed: &placed)
            @unknown default:
                break
            }
        }

        // Bottom lines stack upwards from the page's chosen height.
        var bottom = line
        for string in bottomStack.reversed() {
            let layout = TextLayout(string, width: shownVideo.width * 0.92)
            let size = measure(layout)
            let origin = CGPoint(x: shownVideo.midX - size.width / 2, y: bottom - size.height)
            drawText(layout, at: CGRect(origin: origin, size: size), context: context)
            bottom -= size.height
        }

        for (string, alignment, anchor) in placed {
            let layout = TextLayout(string, width: shownVideo.width * 0.92)
            let size = measure(layout)
            let column = (alignment - 1) % 3 // 0 left, 1 centre, 2 right
            let row = (alignment - 1) / 3 // 0 bottom, 1 middle, 2 top
            let margin = shownVideo.height * 0.04
            var point: CGPoint
            if let anchor {
                point = CGPoint(x: video.minX + video.width * anchor.x, y: video.minY + video.height * anchor.y)
            } else {
                let x = [shownVideo.minX + margin, shownVideo.midX, shownVideo.maxX - margin][column]
                let y = [shownVideo.maxY - margin, shownVideo.midY, shownVideo.minY + margin][row]
                point = CGPoint(x: x, y: y)
            }
            let x = [point.x, point.x - size.width / 2, point.x - size.width][column]
            let y = [point.y - size.height, point.y - size.height / 2, point.y][row]
            drawText(layout, at: CGRect(x: x, y: y, width: size.width, height: size.height), context: context)
        }
    }

    /// Where the lowest unplaced line's bottom sits. The page's height is a share of the screen
    /// while its controls lift the subtitles over them (`useLiftSubtitles` measures the window),
    /// and of the picture otherwise; the higher of the two clears the controls and stays on the
    /// picture where it can, as on a letterboxed or portrait video.
    private func bottomLine(video: CGRect) -> CGFloat {
        let share = min(max(look.position, 0), 100) / 100
        let onPicture = min(video.minY + video.height * share, video.maxY - video.height * 0.03)
        let onScreen = min(bounds.height * share, bounds.maxY - bounds.height * 0.03)
        return min(onPicture, onScreen)
    }

    private func route(
        _ string: NSAttributedString,
        placement: SubtitleTextPlacement?,
        bottom: inout [NSAttributedString],
        placed: inout [(NSAttributedString, Int, CGPoint?)]
    ) {
        let alignment = placement?.alignment ?? 2
        if placement?.position == nil, alignment == 2 || !(1...9).contains(alignment) {
            bottom.append(string)
        } else {
            placed.append((string, (1...9).contains(alignment) ? alignment : 2, placement?.position))
        }
    }

    private func font(size: CGFloat, bold: Bool, italic: Bool) -> UIFont {
        var descriptor: UIFontDescriptor
        if let family = look.fontFamily {
            descriptor = UIFontDescriptor(fontAttributes: [.family: family])
        } else {
            descriptor = UIFont.systemFont(ofSize: size, weight: .semibold).fontDescriptor
        }
        var traits: UIFontDescriptor.SymbolicTraits = []
        if bold || look.bold { traits.insert(.traitBold) }
        if italic { traits.insert(.traitItalic) }
        if !traits.isEmpty, let styled = descriptor.withSymbolicTraits(traits) { descriptor = styled }
        // libass, which draws mpv's subtitles in the other apps, makes a font's line (ascender to
        // descender) the size it's given, where UIKit makes its em that size. Sized as libass does,
        // each step matches the web and Android apps instead of reading about a fifth larger.
        let nominal = UIFont(descriptor: descriptor, size: size)
        let line = nominal.ascender - nominal.descender
        return line > 0 ? UIFont(descriptor: descriptor, size: size * size / line) : nominal
    }

    private func attributed(runs: [SubtitleTextRun]?, text: String?, height: CGFloat) -> NSAttributedString {
        let size = CGFloat(SubtitleLook.baseFontSize * look.scale) * height / 720
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byWordWrapping
        let result = NSMutableAttributedString()
        let base: [NSAttributedString.Key: Any] = [.paragraphStyle: paragraph]
        if let runs {
            for run in runs {
                var attributes = base
                attributes[.font] = font(size: size, bold: run.isBold, italic: run.isItalic)
                var colour = look.color
                if !look.forceStyle, let c = run.color {
                    colour = UIColor(red: CGFloat(c.r) / 255, green: CGFloat(c.g) / 255, blue: CGFloat(c.b) / 255, alpha: 1)
                }
                attributes[.foregroundColor] = colour
                if run.isUnderlined { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
                if run.isStruckThrough { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
                result.append(NSAttributedString(string: run.text, attributes: attributes))
            }
        } else if let text {
            var attributes = base
            attributes[.font] = font(size: size, bold: false, italic: false)
            attributes[.foregroundColor] = look.color
            result.append(NSAttributedString(string: text, attributes: attributes))
        }
        // Tags taken out of the line as a whole, as one can fall across a styled run's edge.
        SubtitleTags.strip(result)
        return result
    }

    /// A cue's text laid out once, by one engine, for measuring it, placing its background and
    /// drawing it: measured by one and drawn by another, a line could wrap in one and not the
    /// other, and the bands no longer sat behind the words.
    private final class TextLayout {
        let string: NSAttributedString
        let storage: NSTextStorage
        let manager = NSLayoutManager()
        let container: NSTextContainer
        /// The box the laid-out lines take up, in the container.
        let used: CGRect

        init(_ string: NSAttributedString, width: CGFloat) {
            self.string = string
            storage = NSTextStorage(attributedString: string)
            manager.usesFontLeading = true
            container = NSTextContainer(size: CGSize(width: max(width, 1), height: .greatestFiniteMagnitude))
            container.lineFragmentPadding = 0
            manager.addTextContainer(container)
            storage.addLayoutManager(manager)
            manager.ensureLayout(for: container)
            used = manager.usedRect(for: container)
        }

        var glyphs: NSRange { manager.glyphRange(for: container) }

        /// The text drawn with its top left at `origin`, with `extra` attributes for this pass.
        func draw(at origin: CGPoint, adding extra: [(NSAttributedString.Key, Any, NSRange)] = []) {
            let at = CGPoint(x: origin.x - used.minX, y: origin.y - used.minY)
            guard !extra.isEmpty else {
                manager.drawGlyphs(forGlyphRange: glyphs, at: at)
                return
            }
            // Attributes that don't move a glyph, so the layout stays as measured.
            storage.beginEditing()
            for (key, value, range) in extra { storage.addAttribute(key, value: value, range: range) }
            storage.endEditing()
            manager.drawGlyphs(forGlyphRange: glyphs, at: at)
            storage.beginEditing()
            storage.setAttributedString(string)
            storage.endEditing()
        }

        /// Where each line's text sits, alignment included, from the top left of `used`.
        func lineRects() -> [CGRect] {
            var rects: [CGRect] = []
            let text = string.string as NSString
            manager.enumerateLineFragments(forGlyphRange: glyphs) { fragment, _, _, glyphs, _ in
                // The line's text without the break or spaces it ends on: a line break's glyph reaches
                // to the end of the line, which stretched a short line's band to the cue's widest.
                var characters = self.manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
                while characters.length > 0,
                      let scalar = UnicodeScalar(text.character(at: characters.location + characters.length - 1)),
                      CharacterSet.whitespacesAndNewlines.contains(scalar) {
                    characters.length -= 1
                }
                guard characters.length > 0 else { return }
                let visible = self.manager.glyphRange(forCharacterRange: characters, actualCharacterRange: nil)
                // The glyphs' own bounds, so a centred line's band is centred, but the fragment's
                // height, so the bands of a cue's lines meet.
                let bounds = self.manager.boundingRect(forGlyphRange: visible, in: self.container)
                guard bounds.width > 0 else { return }
                rects.append(CGRect(x: bounds.minX - self.used.minX, y: fragment.minY - self.used.minY,
                                    width: bounds.width, height: fragment.height))
            }
            return rects
        }
    }

    private func measure(_ layout: TextLayout) -> CGSize {
        let pad = outlineWidth(for: layout.string) * 2
        return CGSize(width: ceil(layout.used.width) + pad, height: ceil(layout.used.height) + pad)
    }

    private func outlineWidth(for string: NSAttributedString) -> CGFloat {
        CGFloat(look.outlineSize) * bounds.height / 720
    }

    private func drawText(_ layout: TextLayout, at rect: CGRect, context: CGContext) {
        let string = layout.string
        let outline = outlineWidth(for: string)
        let inner = rect.insetBy(dx: outline, dy: outline)
        if look.box {
            // Behind each line, hugging its text, as the web app's cue background and the Android
            // app's caption background draw it, not one window round the whole cue. One shape filled
            // once, on whole pixels, so where two lines' bands meet there's no seam or darker strip.
            let pad = max(outline * 2, font(of: string) * 0.25)
            let scale = max(contentScaleFactor, 1)
            func snap(_ v: CGFloat) -> CGFloat { (v * scale).rounded() / scale }
            let path = CGMutablePath()
            for line in layout.lineRects() {
                let band = line.offsetBy(dx: inner.minX, dy: inner.minY).insetBy(dx: -pad, dy: 0)
                path.addRect(CGRect(x: snap(band.minX), y: snap(band.minY),
                                    width: snap(band.maxX) - snap(band.minX), height: snap(band.maxY) - snap(band.minY)))
            }
            context.saveGState()
            context.setShouldAntialias(false)
            context.setFillColor(look.backColor.cgColor)
            context.addPath(path)
            context.fillPath(using: .winding)
            context.restoreGState()
        }
        context.saveGState()
        if look.shadowSize > 0 {
            let offset = CGFloat(look.shadowSize) * bounds.height / 720
            context.setShadow(offset: CGSize(width: offset, height: offset), blur: offset, color: UIColor.black.withAlphaComponent(0.8).cgColor)
        }
        if outline > 0, !look.box {
            // The outline first, then the fill over it, as libass draws a border.
            let whole = NSRange(location: 0, length: string.length)
            var extra: [(NSAttributedString.Key, Any, NSRange)] = [
                (.strokeColor, look.outlineColor, whole),
                (.strokeWidth, 200 * outline / max(font(of: string), 1), whole),
            ]
            // A styled file's dark text (a sign's black over a white border, whose border colour the
            // cue doesn't carry) gets a light outline where the outline would be dark too, so it reads.
            if look.outlineColor.luminance < 0.3 {
                string.enumerateAttribute(.foregroundColor, in: whole) { value, range, _ in
                    if let colour = value as? UIColor, colour.luminance < 0.3 {
                        extra.append((.strokeColor, UIColor.white, range))
                    }
                }
            }
            // Round joins, as libass strokes: a mitred join runs out into a spike at the sharp
            // corners of letters such as M and N.
            context.setLineJoin(.round)
            context.setLineCap(.round)
            layout.draw(at: inner.origin, adding: extra)
            context.setShadow(offset: .zero, blur: 0)
        }
        layout.draw(at: inner.origin)
        context.restoreGState()
    }

    private func font(of string: NSAttributedString) -> CGFloat {
        guard string.length > 0, let font = string.attribute(.font, at: 0, effectiveRange: nil) as? UIFont else { return 1 }
        return font.pointSize
    }

    private func drawImage(_ image: SubtitleImage, in video: CGRect, below line: CGFloat, context: CGContext) {
        // `position` is normalised against the subtitle canvas, laid onto the picture.
        var frame = CGRect(
            x: video.minX + image.position.minX * video.width,
            y: video.minY + image.position.minY * video.height,
            width: image.position.width * video.width,
            height: image.position.height * video.height
        )
        // A picture in the lower half rises with the line, as the Android app lifts it, no higher than the top.
        if frame.midY > video.midY, frame.maxY > line {
            frame.origin.y = max(min(frame.minY, video.minY), frame.minY - (frame.maxY - line))
        }
        UIImage(cgImage: image.cgImage).draw(in: frame)
    }
}

/// ASS override tags left in a text subtitle, as an SRT made from an ASS file often keeps them:
/// `{\an8}` and the like are its instructions, never its words. The blocks are taken out, stray
/// forms whose brace or backslash went missing too (`\an8}`, `an8}` at a line's start), and `\N`
/// and `\h` become a line break and a space. The last `\anN` is where the line asks to sit (1
/// bottom left to 9 top right). A backslash can come as the full-width `＼`.
enum SubtitleTags {
    private static let tags = try! NSRegularExpression(pattern:
        #"\{[^{}]*[\\＼][^{}]*\}|\{?[\\＼]+(?:an?\d+|pos\([^)]*\)|move\([^)]*\)|[ibus][01]|fad?e?\([^)]*\))\}?|(?:^|(?<=\s))\{?an\d\}"#)
    private static let alignment = try! NSRegularExpression(pattern: #"(?:[\\＼]+|\{)an(\d)"#)
    private static let breaks = try! NSRegularExpression(pattern: #"[\\＼][Nn]"#)
    private static let hardSpace = try! NSRegularExpression(pattern: #"[\\＼]h"#)

    static func clean(_ text: String) -> (text: String, alignment: Int?) {
        let line = NSMutableAttributedString(string: text)
        let found = alignmentOf(text)
        strip(line)
        return (line.string.trimmingCharacters(in: .whitespaces), found)
    }

    static func alignmentOf(_ text: String) -> Int? {
        let range = NSRange(text.startIndex..., in: text)
        guard let match = alignment.matches(in: text, range: range).last,
              let digits = Range(match.range(at: 1), in: text), let value = Int(text[digits]),
              (1...9).contains(value) else { return nil }
        return value
    }

    /// Takes the tags out of a styled line in place, whichever runs they fall across.
    static func strip(_ line: NSMutableAttributedString) {
        let text = line.string
        guard text.contains("\\") || text.contains("＼") || text.contains("{") || text.contains("}") else { return }
        for match in tags.matches(in: text, range: NSRange(location: 0, length: line.length)).reversed() {
            line.deleteCharacters(in: match.range)
        }
        for match in breaks.matches(in: line.string, range: NSRange(location: 0, length: line.length)).reversed() {
            line.replaceCharacters(in: match.range, with: "\n")
        }
        for match in hardSpace.matches(in: line.string, range: NSRange(location: 0, length: line.length)).reversed() {
            line.replaceCharacters(in: match.range, with: " ")
        }
        // A tag at the start leaves the line's first space behind.
        while line.length > 0, line.string.first == " " { line.deleteCharacters(in: NSRange(location: 0, length: 1)) }
    }
}

private extension UIColor {
    /// Relative luminance, 0 for black to 1 for white.
    var luminance: CGFloat {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard getRed(&r, green: &g, blue: &b, alpha: &a) else { return 1 }
        return 0.2126 * r + 0.7152 * g + 0.0722 * b
    }
}

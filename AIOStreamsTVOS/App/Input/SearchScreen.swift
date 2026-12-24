import UIKit

/**
 * The Search page's keyboard in the page itself, as tvOS's own search screens have it: tvOS's search
 * keyboard embedded over the page (not presented over it) for as long as the Search page shows, so
 * the page's results update beneath it as each letter is typed.
 *
 * tvOS has two, and which one it draws (Settings → General → Keyboard; always the grid with an IR remote) can't be
 * chosen or asked, only measured (`layout`):
 * - The linear one runs in one row across the top, beside the page's sidebar, as Tubi's does, or under its top bar.
 *   The page's content goes below the keys, which scroll up with it (`setKeys`).
 * - The grid one is a block of keys down one side, next to the sidebar or under the top bar. The page's content goes
 *   beside it.
 * Each is laid out in a space of its own (MainViewController's `searchFrame`), so the last one drawn is remembered
 * (`KeyboardMemory`), and the screen is built again when tvOS draws the other. The page makes the room (RendererBridge's
 * `searchKeys`).
 *
 * What's typed goes straight into the page's field (`onChange`); a term the page puts there itself
 * comes back with `setText`, without going to the page again.
 */
@MainActor
final class SearchScreen: NSObject, UISearchResultsUpdating, UISearchBarDelegate {
    enum Layout: Equatable {
        /// The keys across the top: where they end, from the screen's top, in points.
        case linear(bottom: CGFloat)
        /// The block of keys with the search field over it, on the screen, in points.
        case grid(CGRect)
    }

    /// What to embed, over the page, at the screen's size.
    let controller: UIViewController
    private let search: UISearchController
    private let container: EmbeddedSearch
    /// What's in the field.
    private(set) var text: String
    private let onChange: (String) -> Void

    /// Which keyboard tvOS drew, and where it ends; called as it changes.
    var layout: (Layout) -> Void = { _ in }
    /// The keyboard's Search key, where tvOS gives it one (none is asked for).
    var submitted: () -> Void = {}
    /// The last layout measured, for the next screen to start from.
    private(set) var current: Layout?

    private var focusWatch: NSObjectProtocol?
    private var measureQueued = false

    init(text: String, prompt: String, onChange: @escaping (String) -> Void) {
        self.text = text
        self.onChange = onChange
        /*
         * A results controller only so tvOS lays the screen out as a search screen with results; see-through,
         * as the page's own results show beneath. (`showsSearchResultsController` is iOS only: the build
         * fails on it.)
         */
        search = UISearchController(searchResultsController: SeeThrough())
        container = EmbeddedSearch(searchController: search)
        controller = container
        super.init()
        search.searchResultsUpdater = self
        search.obscuresBackgroundDuringPresentation = false
        let bar = search.searchBar
        bar.delegate = self
        bar.text = text
        bar.placeholder = prompt
        /*
         * No keyboard type set: setting it to `.default`, which it already is, got tvOS's older three-row keyboard
         * (letters, digits and symbols, a space bar) where Prime Video and Tubi get the one-row one with 123 and
         * SPACE keys (tried on the TV, one trait at a time). No return key either, which the one-row keyboard
         * doesn't have: results update as each letter is typed.
         */
        bar.autocorrectionType = .no
        bar.autocapitalizationType = .none
        container.view.backgroundColor = .clear
        search.view.backgroundColor = .clear
        container.laidOut = { [weak self] in self?.measureSoon() }
        container.appeared = { [weak self] in
            // tvOS lays the keyboard out a moment after the container appears, and again as it settles.
            for delay in [0.0, 0.1, 0.3, 0.6, 1.0] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.measureSoon() }
            }
        }
        // Focus moving is when tvOS has the keyboard laid out, and when it may have swapped it.
        focusWatch = NotificationCenter.default.addObserver(
            forName: UIFocusSystem.didUpdateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.measureSoon() }
        }
        #if DEBUG
        for (name, what) in [(UITextField.textDidBeginEditingNotification, "began"), (UITextField.textDidEndEditingNotification, "ended")] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let field = note.object.map { String(describing: type(of: $0)) } ?? "?"
                MainActor.assumeIsolated {
                    guard let self else { return }
                    NSLog("[search] editing %@ in %@", what, field)
                    self.logKeyboards(after: "editing \(what) in \(field)")
                }
            }
        }
        #endif
    }

    deinit {
        if let focusWatch { NotificationCenter.default.removeObserver(focusWatch) }
    }

    func startEditing() {
        search.isActive = true
        search.searchBar.becomeFirstResponder()
    }

    /// The page's field changed on its own: onto the keyboard's field, without going back to the page.
    func setText(_ value: String) {
        guard value != text else { return }
        text = value
        search.searchBar.text = value
        fitField()
    }

    /**
     * tvOS ends the field's row with a hint ("Hold to dictate", "Press to change keyboards"), which left the grid's field
     * room for three letters of what's typed. It shows while the field is empty, and makes way for the text after. It's
     * known by the button drawn in it, a picture among its words, in any language.
     */
    private func fitField() {
        guard let field = Self.first(UITextField.self, in: search.searchBar) else { return }
        let hidden = !text.isEmpty
        var hints: [UILabel] = []
        func look(_ view: UIView) {
            if let label = view as? UILabel, label.attributedText?.string.contains("\u{FFFC}") == true { hints.append(label) }
            for subview in view.subviews { look(subview) }
        }
        let roots: [UIView] = [container.view] + keyboardHosts()
        for root in roots { look(root) }
        // Laid out again only for a change, as each layout comes back here (`measure`).
        var changed = false
        for hint in hints where hint.isHidden != hidden {
            hint.isHidden = hidden
            changed = true
        }
        if let right = field.rightView, hints.contains(where: { $0.isDescendant(of: right) }) {
            let mode: UITextField.ViewMode = hidden ? .never : .always
            if field.rightViewMode != mode {
                field.rightViewMode = mode
                changed = true
            }
        }
        if changed {
            field.setNeedsLayout()
            field.superview?.setNeedsLayout()
        }
        #if DEBUG
        logField(field, hints: hints)
        #endif
    }

    private static func first<Found: UIView>(_ type: Found.Type, in view: UIView) -> Found? {
        if let found = view as? Found { return found }
        for subview in view.subviews {
            if let found = first(type, in: subview) { return found }
        }
        return nil
    }

    #if DEBUG
    private var loggedField = Set<String>()

    /// The field's row as tvOS builds it, for the simulator walk: once empty, and once with something typed.
    private func logField(_ field: UITextField, hints: [UILabel]) {
        guard loggedField.insert(text.isEmpty ? "empty" : "typed").inserted else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self else { return }
            NSLog("[search] field \(field.frame), right view \(field.rightView.map { "\(type(of: $0)) \($0.frame)" } ?? "none"), "
                + "\(hints.count) hints, text '\(self.text)'")
            func tell(_ view: UIView, _ depth: Int) {
                let words = (view as? UILabel)?.text ?? ""
                NSLog("[search] %@%@ %@%@ %@", String(repeating: "  ", count: depth), String(describing: type(of: view)),
                      NSCoder.string(for: view.convert(view.bounds, to: nil)), view.isHidden ? " hidden" : "", words)
                if depth < 9 { for subview in view.subviews { tell(subview, depth + 1) } }
            }
            tell(self.search.searchBar, 0)
        }
    }
    #endif

    #if DEBUG
    /// Every keyboard tvOS has in the app's windows, as it's really seen, for the simulator walk.
    func logKeyboards(after what: String) {
        for wait in [0.6, 2] {
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
                guard let self, let window = self.container.view.window ?? self.hostWindow else { return }
                var found: [String] = []
                func look(_ view: UIView, _ alpha: CGFloat, _ hidden: Bool) {
                    let seen = alpha * view.alpha, gone = hidden || view.isHidden
                    let name = String(describing: type(of: view))
                    if name == "UIKeyboard" || view === self.search.searchBar {
                        found.append("\(name) \(NSCoder.string(for: view.convert(view.bounds, to: nil))) alpha \(seen)\(gone ? " hidden" : "")")
                    }
                    for subview in view.subviews { look(subview, seen, gone) }
                }
                for each in window.windowScene?.windows ?? [window] { look(each, 1, false) }
                let focused = UIFocusSystem.focusSystem(for: window)?.focusedItem
                NSLog("[search] %.1f s after %@: %@; editing %@, focus on %@", wait, what, found.joined(separator: ", "),
                      self.search.searchBar.isFirstResponder ? "the search" : "no search",
                      focused.map { String(describing: type(of: $0)) } ?? "nothing")
            }
        }
    }
    #endif

    /// The keys show; not while the page's sidebar, or a menu, has the remote and opens over where they are.
    private(set) var keysShown = true
    /// How far up the keys are, in points: the linear ones scroll with the page.
    private(set) var keysUp: CGFloat = 0
    /**
     * On the way back from a title the keys aren't seen until the page has the remote again: tvOS gives it to them as it
     * draws them, a key lit up, and they start at the screen's top wherever the page is scrolled to. Barely there rather
     * than hidden, as tvOS lays them out and `measure` reads them meanwhile.
     */
    private(set) var keysVeiled = false

    /// tvOS adds its keyboard's view when it likes, so it's looked for just before each frame is drawn: found later, it
    /// showed for a moment first. Laid out first, as the views come with that, and otherwise as the frame is drawn.
    func veilKeys() {
        guard !keysVeiled else { return }
        keysVeiled = true
        placeKeys()
        let watch = CFRunLoopObserverCreateWithHandler(
            nil, CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue, true, Self.beforeDrawing
        ) { [weak self] observer, _ in
            let veiled = MainActor.assumeIsolated { () -> Bool in
                guard let self, self.keysVeiled else { return false }
                self.container.view.window?.layoutIfNeeded()
                self.placeKeys()
                return true
            }
            if !veiled { CFRunLoopObserverInvalidate(observer) }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), watch, .commonModes)
    }

    /// Makes a change tvOS may draw its keyboard in at once, without the veiled keys being seen: a frame drawn meanwhile
    /// (tvOS flushes Core Animation as it shows a keyboard) waits for the end of the transaction.
    func unseen(_ change: () -> Void) {
        CATransaction.begin()
        change()
        if keysVeiled { placeKeys() }
        CATransaction.commit()
    }

    /// Core Animation draws what changed in a turn of the run loop from an observer of order 2,000,000.
    private static let beforeDrawing: CFIndex = 1_999_000
    /// The veiled keys come in once tvOS has put out the key it lit.
    static let unveilWait: TimeInterval = 0.15
    /// Those of a page scrolled down go up with it only once tvOS has let go of them (`placeKeys`), about a third of a
    /// second after focus left them. They're off the screen there, or nearly.
    private static let scrolledWait: TimeInterval = 0.5

    /// The veiled keys, faded in a moment later, wherever they are to be by then. Not by the animation's own delay: they
    /// were drawn whole for a frame before it had begun.
    private func unveil() {
        guard !unveiling else { return }
        unveiling = true
        DispatchQueue.main.asyncAfter(deadline: .now() + (keysUp == 0 ? Self.unveilWait : Self.scrolledWait)) { [weak self] in
            guard let self else { return }
            self.unveiling = false
            guard self.keysVeiled else { return }
            self.keysVeiled = false
            // To where the page is at once, and only then seen.
            UIView.performWithoutAnimation { self.placeKeys(alpha: Self.veil) }
            UIView.animate(withDuration: 0.2, delay: 0, options: .curveEaseOut) { self.placeKeys() }
        }
    }

    private var unveiling = false

    /**
     * Shows or fades the keys, and moves them up with the page. tvOS draws its keyboard (`UIKeyboard`) in the app's own
     * window but outside the container, so that view is found in the window and goes with it, and is put back as the
     * screen closes, as the next keyboard is drawn in it too.
     */
    func setKeys(shown: Bool, up: CGFloat, animated: Bool = true) {
        let moves = keysUp != up
        guard moves || keysVeiled || keysShown != shown else { return }
        keysShown = shown
        keysUp = up
        if keysVeiled {
            // Faded in a moment later, where the page is by then.
            placeKeys()
            return unveil()
        }
        guard animated else { return placeKeys() }
        UIView.animate(withDuration: moves ? 0.25 : 0.2, delay: 0, options: .curveEaseOut) { self.placeKeys() }
    }

    /// The page scrolled: the keys at once where it now is.
    func scrollKeys(up: CGFloat) {
        guard up != keysUp else { return }
        keysUp = up
        placeKeys()
    }

    /**
     * Another field has tvOS's keyboard, of which there's one: a playlist's name typed in a dialog over the page. The
     * views faded or moved for the keys are the ones it's drawn in, so they're put back, and left alone from here on.
     * tvOS doesn't draw the search's keys again after, so the screen is then built again (`rebuildSearchScreen`).
     */
    private(set) var isAside = false

    func stepAside() {
        isAside = true
        for each in placed {
            each.alpha = 1
            each.transform = .identity
        }
        placed.removeAll()
        showLines()
    }

    func owns(_ field: UITextField) -> Bool { field.isDescendant(of: search.searchBar) }

    /// Barely there: at 0 tvOS would take them as hidden.
    private static let veil: CGFloat = 0.02

    /**
     * The veiled keys stay where tvOS put them, wherever the page is scrolled to: moved up as focus left them, they were
     * moved up by tvOS as well, by their own height, and stayed that much too high over a page back at its top, which
     * made its room from there, until they had focus again.
     */
    private func placeKeys(alpha asked: CGFloat? = nil) {
        for host in isAside ? [] : keyboardHosts() where !placed.contains(where: { $0 === host }) {
            placed.append(host)
            Self.knownHosts.add(host)
        }
        // tvOS keeps the view its last keyboard was in: veiled before the next is put there.
        if keysVeiled, !isAside, let window = container.view.window {
            for host in Self.knownHosts.allObjects where host.window === window && !container.view.isDescendant(of: host)
                && !placed.contains(where: { $0 === host }) { placed.append(host) }
        }
        placed.removeAll { $0.window == nil && $0.superview == nil }
        let alpha: CGFloat = !keysShown ? 0 : keysVeiled ? Self.veil : asked ?? 1
        let transform = keysUp == 0 || keysVeiled ? CGAffineTransform.identity : CGAffineTransform(translationX: 0, y: -keysUp)
        let views: [UIView] = [container.view] + placed
        for each in views {
            each.alpha = alpha
            each.transform = transform
        }
    }

    /// The keyboard views faded or moved, to put back.
    private var placed: [UIView] = []
    private static let knownHosts = NSHashTable<UIView>.weakObjects()

    /**
     * tvOS's keyboard views in the window, and the field over them should tvOS have it outside the container, each up to the last view above it that doesn't hold the container (the
     * page and the keys' field must stay): what to fade for the keys.
     */
    private func keyboardHosts() -> [UIView] {
        guard let window = container.view.window ?? hostWindow else { return [] }
        hostWindow = window
        var keyboards: [UIView] = []
        func find(_ view: UIView) {
            if view === container.view { return }
            if view === search.searchBar || String(describing: type(of: view)) == "UIKeyboard" {
                keyboards.append(view)
                return
            }
            for subview in view.subviews { find(subview) }
        }
        find(window)
        return keyboards.map { keyboard in
            var host = keyboard
            while let parent = host.superview, parent !== window, !container.view.isDescendant(of: parent) {
                host = parent
            }
            return host
        }
    }

    private weak var hostWindow: UIWindow?

    /**
     * The page has gone: the keyboard with it. tvOS draws the keyboard in a window of its own, and kept it
     * on screen after its container went while its field was still editing. It empties the field and fades the keyboard
     * out besides, which showed over the page that came next: its views are hidden for that long.
     */
    func close() {
        if let focusWatch { NotificationCenter.default.removeObserver(focusWatch) }
        focusWatch = nil
        CATransaction.begin()
        defer { CATransaction.commit() }
        let hosts = isAside ? [] : keyboardHosts()
        keysShown = true
        keysUp = 0
        keysVeiled = false
        placeKeys()
        placed.removeAll()
        showLines()
        UIView.performWithoutAnimation {
            search.searchBar.resignFirstResponder()
            search.isActive = false
            container.view.endEditing(true)
        }
        container.view.isHidden = true
        search.view.isHidden = true
        Self.hideForNow(hosts)
    }

    /// tvOS's keyboard views hidden as a screen closed, which its next keyboard, any field's, may be drawn in.
    private static var hiddenHosts: [UIView] = []
    private static var hiddenTurn = 0
    /// Longer than tvOS takes to fade its keyboard out, about a third of a second.
    private static let hiddenFor: TimeInterval = 1
    /// Another field being typed in has them back at once.
    private static let hiddenWatch = NotificationCenter.default.addObserver(
        forName: UITextField.textDidBeginEditingNotification, object: nil, queue: .main
    ) { _ in
        MainActor.assumeIsolated { SearchScreen.showHosts() }
    }

    private static func hideForNow(_ hosts: [UIView]) {
        guard !hosts.isEmpty else { return }
        _ = hiddenWatch
        for host in hosts where !hiddenHosts.contains(where: { $0 === host }) {
            host.isHidden = true
            hiddenHosts.append(host)
        }
        hiddenTurn += 1
        let turn = hiddenTurn
        DispatchQueue.main.asyncAfter(deadline: .now() + hiddenFor) {
            if turn == hiddenTurn { showHosts() }
        }
    }

    /// The views hidden as the last screen closed, shown again: as the next opens, or another keyboard does.
    static func showHosts() {
        for host in hiddenHosts { host.isHidden = false }
        hiddenHosts.removeAll()
    }

    // MARK: UISearchResultsUpdating

    func updateSearchResults(for searchController: UISearchController) {
        let now = searchController.searchBar.text ?? ""
        guard now != text else { return }
        text = now
        onChange(now)
        fitField()
    }

    // MARK: UISearchBarDelegate

    func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
        submitted()
    }

    // MARK: Measuring

    private func measureSoon() {
        guard !measureQueued else { return }
        measureQueued = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.measureQueued = false
            self.measure()
        }
    }

    /**
     * Which keyboard tvOS drew, read from its views: a view of tvOS's
     * keyboard taller than 320 pt and narrower than 900 pt is the grid, a wide, short one the linear. For
     * the linear, where its row ends: the lowest of its keyboard views and the search field above them,
     * with the hairline tvOS draws under the row, so the page starts clear of it. For the grid, the narrowest of its
     * tall views, the keys themselves rather than a view around them, with the search field's row over them
     * (`withField`). In the screen's points.
     */
    private func measure() {
        // Where they are while scrolled up isn't where they go.
        guard keysUp == 0, !isAside, let window = container.view.window else { return }
        // tvOS's view for them may have come since.
        if keysVeiled || !keysShown { placeKeys() }
        let screen: UIView = window
        var keys: CGRect?
        var linear = false
        var bottom: CGFloat = 0
        func look(_ view: UIView) {
            guard !view.isHidden, view.alpha > 0.01 else { return }
            let name = String(describing: type(of: view))
            let frame = view.convert(view.bounds, to: screen)
            if name.contains("Keyboard") {
                let size = view.bounds.size
                if size.height > 320, size.width > 200, size.width < 900 {
                    if size.width < keys?.width ?? .infinity { keys = frame }
                } else if size.width > 400, size.height > 40, size.height <= 320, frame.minY < screen.bounds.midY {
                    linear = true
                    bottom = max(bottom, frame.maxY)
                }
            } else if name.contains("SearchBar") || name.contains("SearchField") {
                if frame.width > 400, frame.minY < screen.bounds.midY { bottom = max(bottom, frame.maxY) }
            }
            for subview in view.subviews { look(subview) }
        }
        // tvOS swaps the hint as focus moves.
        fitField()
        // The keyboard may be drawn in a window of its own.
        let windows = window.windowScene?.windows ?? [window]
        for each in windows { look(each) }
        let now: Layout
        if let keys {
            // Mid-way through being drawn, off the screen.
            guard screen.bounds.contains(CGPoint(x: keys.midX, y: keys.midY)) else { return }
            let block = withField(keys, in: windows, on: screen)
            hideLines(past: block, on: screen)
            // A point or two either way is the same place.
            if case let .grid(was)? = current, abs(was.minX - block.minX) <= 2, abs(was.maxX - block.maxX) <= 2,
               abs(was.minY - block.minY) <= 2, abs(was.maxY - block.maxY) <= 2 { return }
            now = .grid(block)
        } else if linear, bottom > 0 {
            // Below the hairline under the row.
            now = .linear(bottom: (bottom + Self.belowRow).rounded())
        } else {
            return
        }
        guard now != current else { return }
        current = now
        layout(now)
    }

    /**
     * The grid's keys with the search field's row above them: its glyph, its text and the hint at its end, which runs
     * past the keys' right edge, by how much depending on which it is ("Hold to dictate", "Press to change…") and
     * whether it shows: always the room for the longest, so the page beside it doesn't move as they come and go.
     */
    private func withField(_ keys: CGRect, in windows: [UIWindow], on screen: UIView) -> CGRect {
        var drawn = keys
        func look(_ view: UIView, inField: Bool) {
            guard !view.isHidden, view.alpha > 0.01 else { return }
            let name = String(describing: type(of: view))
            let within = inField || name.contains("SearchBar") || name.contains("SearchField") || name.contains("TextField")
            if within, view is UILabel || view is UIImageView {
                let frame = view.convert(view.bounds, to: screen)
                if frame.width > 0, frame.height > 0, frame.maxY <= keys.minY + 8,
                   frame.maxX > keys.minX - 120, frame.maxX < keys.maxX + 160 {
                    drawn = drawn.union(frame)
                }
            }
            for subview in view.subviews { look(subview, inField: within) }
        }
        for each in windows { look(each, inField: false) }
        let right = min(keys.maxX + Self.hintOverhang, screen.bounds.maxX)
        return CGRect(x: drawn.minX, y: drawn.minY, width: right - drawn.minX, height: drawn.height).integral
    }

    /// How far the longest of the grid's hints runs past its keys (83 pt in tvOS 27.2's simulator).
    private static let hintOverhang: CGFloat = 84

    /// tvOS's thin lines hidden while the grid keyboard shows, put back as it goes.
    private let hiddenLines = NSHashTable<UIView>.weakObjects()

    private func showLines() {
        for line in hiddenLines.allObjects { line.isHidden = false }
        hiddenLines.removeAllObjects()
    }

    /// The search field's underline runs the whole width of the grid keyboard's space, out over the page beside it.
    private func hideLines(past block: CGRect, on screen: UIView) {
        func look(_ view: UIView) {
            guard !view.isHidden else { return }
            let frame = view.convert(view.bounds, to: screen)
            if frame.height > 0, frame.height <= 3, frame.width >= 40, !(view is UILabel),
               frame.maxX > block.maxX + 1 || frame.minX < block.minX - 40 {
                view.isHidden = true
                hiddenLines.add(view)
                return
            }
            for subview in view.subviews { look(subview) }
        }
        look(container.view)
        for host in keyboardHosts() { look(host) }
    }

    /// Room below the keys' row for tvOS's hairline under it.
    private static let belowRow: CGFloat = 12
}

/// The container: says when it appears and lays out, as tvOS places the keyboard then.
private final class EmbeddedSearch: UISearchContainerViewController {
    var laidOut: () -> Void = {}
    var appeared: () -> Void = {}

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        DispatchQueue.main.async { [weak self] in self?.laidOut() }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        appeared()
    }
}

/// Where tvOS keeps a search's results: nothing of its own, so the page's results beneath show.
private final class SeeThrough: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
    }
}

/**
 * Takes tvOS's focus and does nothing with it, while the page has the remote (MainViewController's `searchHold`). It's
 * hidden otherwise: it lies over the renderer's own focus grid, and tvOS gives no focus to what another view covers.
 */
final class FocusHold: UIView {
    var holds = false {
        didSet { isHidden = !holds }
    }

    override var canBecomeFocused: Bool { holds }
}

/// What tvOS drew on the Search page last, which the next visit starts from.
enum KeyboardMemory {
    private static let gridKey = "keyboard.gridLayout.v7"
    static var grid: Bool {
        get { UserDefaults.standard.bool(forKey: gridKey) }
        set { UserDefaults.standard.set(newValue, forKey: gridKey) }
    }

    /**
     * How far into its space tvOS draws the grid keyboard's block, from the side the page's navigation is on, so the
     * space can be put where the block lands beside the navigation. 153 pt from the left in tvOS 27.2's simulator.
     */
    static func gridInset(rtl: Bool) -> CGFloat {
        CGFloat(UserDefaults.standard.object(forKey: insetKey(rtl)) as? Double ?? 153)
    }

    static func setGridInset(_ inset: CGFloat, rtl: Bool) {
        UserDefaults.standard.set(Double(inset), forKey: insetKey(rtl))
    }

    private static func insetKey(_ rtl: Bool) -> String { rtl ? "keyboard.gridInset.rtl.v8" : "keyboard.gridInset.v8" }

    /**
     * tvOS has told focus of a move between the grid keyboard's keys, as it does of the linear's. Until it has, a click
     * with no move after it can't be told from one with (MainViewController's `awaitEdge`).
     */
    static var gridReportsMoves: Bool {
        get { UserDefaults.standard.bool(forKey: "keyboard.gridReportsMoves.v8") }
        set { UserDefaults.standard.set(newValue, forKey: "keyboard.gridReportsMoves.v8") }
    }
}

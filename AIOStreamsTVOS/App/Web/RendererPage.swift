import Renderer
import UIKit

/// The renderer's own log, `renderer.log`, and the run before's beside it.
enum RendererLog {
    static let folder = AppFolders.caches.appendingPathComponent("renderer-log", isDirectory: true)

    /// Its last lines, for the app menu's report.
    static func tail(_ count: Int) -> [String] {
        guard let text = try? String(contentsOf: folder.appendingPathComponent("renderer.log"), encoding: .utf8) else { return [] }
        return text.split(separator: "\n").suffix(count).map { String($0.prefix(200)) }
    }
}

/**
 * The page in AIOStreams' renderer (github.com/AIOStreams/renderer, scripts/fetch-renderer.sh): see-through,
 * over the player, with this app's bridge (`RendererBridge`), so the page plays through the app's player and
 * its messages reach the app.
 *
 * The renderer runs no script the app hands it: the app's calls into the page (`window.__aioReceive(...)`
 * and the like) go as messages, which the bridge runs (`evaluate`). It shows the page once a launch.
 */
final class RendererPage: NSObject, RendererViewListener {
    let view = RendererView(frame: UIScreen.main.bounds)
    var onMessage: ((Message) -> Void)?
    var onFailed: ((String) -> Void)?
    var onOpenLink: ((URL) -> Void)?
    private(set) var started = false
    private let root: URL
    /// Messages the page sent, by type, and how many came, for the app menu's report.
    private(set) var counted: [String: Int] = [:]

    init(root: URL) {
        self.root = root
        super.init()
        view.backgroundColor = .clear
        // What the page leaves unpainted shows the player beneath.
        view.isSeeThrough = true
        view.listener = self
        focusWatch = NotificationCenter.default.addObserver(
            forName: UIFocusSystem.didUpdateNotification, object: nil, queue: .main
        ) { [weak self] note in
            MainActor.assumeIsolated { self?.focusMoved(note) }
        }
    }

    deinit {
        if let focusWatch { NotificationCenter.default.removeObserver(focusWatch) }
    }

    private var focusWatch: NSObjectProtocol?
    /// tvOS's fast scrolling under way: the grid it moves, from where, and since when.
    private var fastScroll: (grid: UICollectionView, from: CGPoint, began: Date)?

    /**
     * Notes how far tvOS's fast-scroll bar took the renderer's focus grid. The fork's grid (`apple/FocusGrid.m`) has the
     * page follow it row by row, so this tells whether there were any to follow. Focus on anything in the grid that
     * isn't a cell is that bar.
     */
    @MainActor private func focusMoved(_ note: Notification) {
        guard let context = note.userInfo?[UIFocusSystem.focusUpdateContextUserInfoKey] as? UIFocusUpdateContext
        else { return }
        if let next = context.nextFocusedView, next.isDescendant(of: view), !(next is UICollectionViewCell),
           let grid = Self.grid(holding: next) {
            guard fastScroll == nil else { return }
            fastScroll = (grid, grid.contentOffset, Date())
        } else if let was = fastScroll {
            fastScroll = nil
            let down = Int(was.grid.contentOffset.y - was.from.y), across = Int(was.grid.contentOffset.x - was.from.x)
            let seconds = String(format: "%.1f", Date().timeIntervalSince(was.began))
            EngineLogBook.note("[renderer] tvOS's fast scrolling moved the focus grid \(down) pt down, \(across) across in \(seconds) s")
        }
    }

    /// The collection view a focused view is in: the focus grid, for its cells and for tvOS's fast-scroll bar.
    private static func grid(holding focused: UIView) -> UICollectionView? {
        var above = focused.superview
        while let view = above, !(view is UICollectionView) { above = view.superview }
        return above as? UICollectionView
    }

    /// `customCSS` off starts the page with none (CustomCSS).
    func start(startScript: String, customCSS: Bool) {
        guard !started else { return }
        started = true
        try? FileManager.default.createDirectory(at: RendererLog.folder, withIntermediateDirectories: true)
        // Before any page starts; the run before's crash, if one ended it, comes back as a report.
        if let crash = RendererView.log(toFolder: RendererLog.folder.path) {
            EngineLogBook.note("[renderer] the last run crashed: \(crash)")
        }
        let address = customCSS ? RendererBridge.address : RendererBridge.addressWithoutCSS
        EngineLogBook.note("[renderer] starting \(address) from \(root.lastPathComponent)")
        view.startFolder(root.path, address: address, port: RendererBridge.port, startScript: startScript)
    }

    /// Runs `script` in the page, through the bridge.
    func evaluate(_ script: String) {
        guard started, let json = JSON.string(["__aioEval": script]) else { return }
        view.send(json)
    }

    /// Whether the page takes `press`: OK, Play/Pause and the rest; the arrows go through tvOS's focus to it.
    func take(_ press: UIPress, isDown: Bool) -> Bool {
        view.take(press, isDown: isDown)
    }

    /// A hole in the page for the video beneath it, in the view's points, or none.
    func cut(_ hole: CGRect?, top: CGFloat, bottom: CGFloat) {
        view.cut(hole ?? .null, topRadius: top, bottomRadius: bottom)
    }

    var summary: String {
        let messages = counted.sorted { $0.value > $1.value }.prefix(8).map { "\($0.key) \($0.value)" }.joined(separator: ", ")
        return "the page's messages: \(messages.isEmpty ? "none yet" : messages)"
    }

    // MARK: RendererViewListener, on the main thread

    func rendererDidReceiveMessage(_ message: String) {
        guard let parsed = try? JSONSerialization.jsonObject(with: Data(message.utf8)) as? Message else { return }
        counted[parsed["type"] as? String ?? "?", default: 0] += 1
        onMessage?(parsed)
    }

    func rendererDidOpenLink(_ link: String) {
        guard let url = URL(string: link) else { return }
        onOpenLink?(url)
    }

    func rendererDidFail(_ reason: String) {
        EngineLogBook.note("[renderer] can't show the page: \(reason)")
        onFailed?(reason)
    }
}

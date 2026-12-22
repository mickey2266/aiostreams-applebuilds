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
    }

    func start(startScript: String) {
        guard !started else { return }
        started = true
        try? FileManager.default.createDirectory(at: RendererLog.folder, withIntermediateDirectories: true)
        // Before any page starts; the run before's crash, if one ended it, comes back as a report.
        if let crash = RendererView.log(toFolder: RendererLog.folder.path) {
            EngineLogBook.note("[renderer] the last run crashed: \(crash)")
        }
        EngineLogBook.note("[renderer] starting \(RendererBridge.address) from \(root.lastPathComponent)")
        view.startFolder(root.path, address: RendererBridge.address, port: RendererBridge.port, startScript: startScript)
        hideScrollBars()
    }

    /**
     * The renderer's focus grid is a long, invisible collection view inside its view, which tvOS's focus moves
     * through for the arrows. Pressed quickly, tvOS took that for fast scrolling and drew its fast-scroll bar (a
     * dotted track with a knob) over the page, as the renderer leaves it on (renderer v0.6.0). Off here, and the
     * ordinary scroll indicators with it.
     */
    private func hideScrollBars() {
        var views: [UIView] = [view]
        while let next = views.popLast() {
            if let scroll = next as? UIScrollView {
                scroll.indexDisplayMode = .alwaysHidden
                scroll.showsVerticalScrollIndicator = false
                scroll.showsHorizontalScrollIndicator = false
            }
            views += next.subviews
        }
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

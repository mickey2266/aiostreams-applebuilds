#if canImport(Renderer)
import Renderer
import UIKit

/// The renderer spike's switch (App/Spike), for the next launch: the page in AIOStreams' renderer, in place of WebKit.
enum RendererSpike {
    nonisolated static var isOn: Bool {
        get { UserDefaults.standard.bool(forKey: "rendererSpike") }
        set { UserDefaults.standard.set(newValue, forKey: "rendererSpike") }
    }

    /// Where the renderer keeps its log, `renderer.log`, and the run before's beside it.
    static let logFolder = AppFolders.caches.appendingPathComponent("renderer-spike", isDirectory: true)

    /// The renderer's own log, its last lines, for the app menu's report.
    static func logTail(_ count: Int) -> [String] {
        guard let text = try? String(contentsOf: logFolder.appendingPathComponent("renderer.log"), encoding: .utf8) else { return [] }
        return text.split(separator: "\n").suffix(count).map { String($0.prefix(200)) }
    }
}

/**
 * The page in AIOStreams' renderer (github.com/AIOStreams/renderer, scripts/fetch-renderer.sh), where
 * MainViewController otherwise has WebKit (AIOWebView): see-through, over the player and its stages,
 * with this app's bridge for the renderer (`RendererBridge`), so the page plays through the app's player
 * and its messages reach the app as WebKit's do.
 *
 * The renderer runs no script the app hands it, as WebKit does: the app's calls into the page
 * (`window.__aioReceive(...)` and the like) go as messages, which the bridge runs (`evaluate`).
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
        // What the page leaves unpainted shows the player and the stages beneath, as WebKit's page does.
        view.isSeeThrough = true
        view.listener = self
    }

    func start(startScript: String) {
        guard !started else { return }
        started = true
        try? FileManager.default.createDirectory(at: RendererSpike.logFolder, withIntermediateDirectories: true)
        // Before any page starts; the run before's crash, if one ended it, comes back as a report.
        if let crash = RendererView.log(toFolder: RendererSpike.logFolder.path) {
            EngineLogBook.note("[renderer] the last run crashed: \(crash)")
        }
        EngineLogBook.note("[renderer] starting \(RendererBridge.address) from \(root.lastPathComponent)")
        view.startFolder(root.path, address: RendererBridge.address, port: RendererBridge.port, startScript: startScript)
    }

    /// Runs `script` in the page, through the bridge, as WebKit's `evaluateJavaScript` would.
    func evaluate(_ script: String) {
        guard started, let json = JSON.string(["__aioEval": script]) else { return }
        view.send(json)
    }

    /// Whether the page takes `press`: OK, Play/Pause and the rest; the arrows go through tvOS's focus to it.
    func take(_ press: UIPress, isDown: Bool) -> Bool {
        view.take(press, isDown: isDown)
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
#endif

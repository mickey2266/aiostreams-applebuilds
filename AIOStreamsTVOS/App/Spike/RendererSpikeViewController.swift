#if canImport(Renderer)
import Renderer
import UIKit

/**
 * The renderer spike: the app's web build shown by AIOStreams' renderer (github.com/AIOStreams/renderer,
 * scripts/fetch-renderer.sh) in place of WebKit, to see how the page draws and how the remote moves focus
 * there. Switched on for the next launch from the app menu (`isOn`); the web view stays the default.
 *
 * Only the page and the remote: no player, and none of this app's bridge (BridgeScript.swift). The page
 * is told it's a TV app on the renderer and nothing more, so it lays itself out for a TV and draws its
 * own art, as upstream's TV apps do; what it asks of the app goes unanswered, and is counted. Holding
 * Play/Pause opens the spike's menu: memory, the page's messages, the renderer's log, and the way back.
 */
final class RendererSpikeViewController: UIViewController, RendererViewListener {
    /// The next launch shows the page in the renderer.
    nonisolated static var isOn: Bool {
        get { UserDefaults.standard.bool(forKey: "rendererSpike") }
        set { UserDefaults.standard.set(newValue, forKey: "rendererSpike") }
    }

    /// The address the page believes it was loaded from: the renderer reads anything under it from the web build.
    private static let address = "https://aiostreams.localhost/index.html"
    /// The name on `window` of the renderer's port to the app, which the start script hands to bridge.js.
    private static let port = "aiostreamsRendererPort"

    private let renderer = RendererView(frame: UIScreen.main.bounds)
    private var started: Date?
    private var messages: [String: Int] = [:]
    private var failure: String?
    private var holding: Timer?
    private let logFolder: URL = {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return caches.appendingPathComponent("renderer-spike", isDirectory: true)
    }()

    override func loadView() {
        renderer.backgroundColor = .black
        renderer.listener = self
        view = renderer
    }

    override var preferredFocusEnvironments: [UIFocusEnvironment] { [renderer] }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard started == nil else { return }
        started = Date()
        try? FileManager.default.createDirectory(at: logFolder, withIntermediateDirectories: true)
        // Before any page starts; the run before's crash, if one ended it, comes back as a report.
        if let crash = RendererView.log(toFolder: logFolder.path) {
            NSLog("[renderer-spike] the last run crashed: %@", "\(crash)")
        }
        guard let root = WebApp.root, let bridge = try? String(contentsOf: root.appendingPathComponent("bridge.js"), encoding: .utf8) else {
            return fail("the web build or its bridge.js is missing")
        }
        NSLog("[renderer-spike] starting %@ from %@", Self.address, root.path)
        renderer.startFolder(root.path, address: Self.address, port: Self.port, startScript: bridge + "\n" + Self.startScript)
        setNeedsFocusUpdate()
    }

    /**
     * After bridge.js: the page's `window.aiostreamsApp`, as a TV app on the renderer with no player, its
     * messages posted to the renderer's port as JSON and the app's handed back. The app answers none.
     */
    private static var startScript: String {
        """
        (function () {
          var port = window[\(literal(port))];
          var deliver = aiostreamsBridge.start({
            facts: {
              protocol: 2,
              version: \(literal(Identity.version)),
              platform: 'android',
              tv: true,
              player: { features: [], options: [] },
              renderer: { active: true, choice: false },
            },
            send: function (message) { port.postMessage(JSON.stringify(message)); },
            reportsErrors: true,
          });
          port.addEventListener('message', function (event) { if (deliver) deliver(event.data); });
        })();
        """
    }

    private static func literal(_ text: String) -> String {
        let data = try? JSONSerialization.data(withJSONObject: [text])
        return data.flatMap { String(data: $0, encoding: .utf8) }.map { String($0.dropFirst().dropLast()) } ?? "''"
    }

    // MARK: The remote

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var rest = Set<UIPress>()
        for press in presses {
            if press.type == .playPause { startHolding() }
            if !renderer.take(press, isDown: true) { rest.insert(press) }
        }
        // Arrows go on to tvOS's focus, which the renderer's focus grid turns into the page's steps.
        let arrows = presses.filter { [.upArrow, .downArrow, .leftArrow, .rightArrow].contains($0.type) }
        rest.formUnion(arrows)
        if !rest.isEmpty { super.pressesBegan(rest, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var rest = Set<UIPress>()
        for press in presses {
            if press.type == .playPause { stopHolding() }
            if !renderer.take(press, isDown: false) { rest.insert(press) }
        }
        let arrows = presses.filter { [.upArrow, .downArrow, .leftArrow, .rightArrow].contains($0.type) }
        rest.formUnion(arrows)
        if !rest.isEmpty { super.pressesEnded(rest, with: event) }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        for press in presses where press.type == .playPause { stopHolding() }
        for press in presses { _ = renderer.take(press, isDown: false) }
        super.pressesCancelled(presses, with: event)
    }

    private func startHolding() {
        holding?.invalidate()
        holding = Timer.scheduledTimer(withTimeInterval: 1.2, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.showMenu() }
        }
    }

    private func stopHolding() {
        holding?.invalidate()
        holding = nil
    }

    // MARK: The page

    func rendererDidReceiveMessage(_ message: String) {
        let type = (try? JSONSerialization.jsonObject(with: Data(message.utf8)) as? [String: Any])?["type"] as? String ?? "?"
        messages[type, default: 0] += 1
        if messages[type] == 1 { NSLog("[renderer-spike] page sent %@", type) }
    }

    func rendererDidOpenLink(_ link: String) {
        NSLog("[renderer-spike] page opened a link: %@", link)
    }

    func rendererDidFail(_ reason: String) {
        fail(reason)
    }

    private func fail(_ reason: String) {
        failure = reason
        NSLog("[renderer-spike] can't show the page: %@", reason)
        showMenu()
    }

    // MARK: The spike's menu

    private func showMenu() {
        guard presentedViewController == nil else { return }
        let seconds = started.map { Int(Date().timeIntervalSince($0)) } ?? 0
        let counted = messages.sorted { $0.value > $1.value }.prefix(8).map { "\($0.key) \($0.value)" }.joined(separator: ", ")
        var lines = [
            failure.map { "Failed: \($0)" } ?? "Showing the page for \(seconds) s",
            "Memory: app \(MemoryLog.appMB.map { "\($0) MB" } ?? "?"), \(MemoryLog.leftMB) MB left",
            "Page's messages, unanswered: \(counted.isEmpty ? "none" : counted)",
        ]
        let tail = logTail(12)
        if !tail.isEmpty { lines += ["", "Renderer log, newest last:"] + tail }
        let menu = UIAlertController(title: "Renderer spike", message: lines.joined(separator: "\n"), preferredStyle: .alert)
        menu.addAction(UIAlertAction(title: "Back to the web view from the next launch", style: .destructive) { _ in
            Self.isOn = false
        })
        menu.addAction(UIAlertAction(title: "Close", style: .cancel))
        present(menu, animated: true)
    }

    /// The renderer's own log (`renderer.log` in `logFolder`), its last lines.
    private func logTail(_ count: Int) -> [String] {
        guard let text = try? String(contentsOf: logFolder.appendingPathComponent("renderer.log"), encoding: .utf8) else { return [] }
        return text.split(separator: "\n").suffix(count).map { String($0.prefix(160)) }
    }
}
#endif

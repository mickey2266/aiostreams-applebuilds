import AetherHost
import UIKit

/**
 * AetherEngine's video beneath, its subtitles over it, the page over both in AIOStreams' renderer
 * (RendererPage), see-through where the page draws nothing, and the bridge between them (RendererBridge).
 * The arrows reach the page through tvOS's focus, which the renderer's focus grid follows; the other
 * presses are handed to it here.
 */
final class MainViewController: UIViewController {
    private let videoView = AetherPlayerView(frame: .zero)
    private let subtitleView = SubtitleOverlay(frame: .zero)
    /// The two above, full screen or where the page's mini player and trailer previews put them.
    private lazy var stage = VideoStage(video: videoView, subtitles: subtitleView)
    private var page: RendererPage?
    private let status = UILabel()
    private var engine: AetherPlayer?
    private var player: PlayerChannel?
    private var pip: PictureInPicture?
    private let storage = WebStorage()
    /// The page has said hello, so it takes Back.
    private var connected = false
    /// `aiostreams://` links, held until the page listens for them.
    private var links: [String] = []
    private var linksReady = false
    /// The page's latest errors (`web-error`), for the app menu.
    private var pageErrors: [String] = []
    private static let keptPageErrors = 8
    /// A newer release found as the app launched (UpdateCheck), until it's offered; and whether the page has loaded since.
    private var updateFound: String?
    private var updateChecked = false
    private var pageReady = false
    /// Play/Pause held for the app menu.
    private var holdingPlayPause: Timer?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        AppFolders.create()
        // The torrent and usenet engine's answers and stream events.
        EngineStreams.shared.toPage = { [weak self] json in self?.sendToPage(json: json) }

        for pane in [videoView, subtitleView] as [UIView] {
            pane.isHidden = true
            pane.isUserInteractionEnabled = false
        }
        videoView.backgroundColor = .black
        // Both on one stage, which the page can draw small (`player-frame`, VideoStage).
        stage.view.frame = view.bounds
        stage.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(stage.view)
        stage.pictureInPicture = { [weak self] in self?.pip?.active == true }

        status.frame = view.bounds.insetBy(dx: 160, dy: 160)
        status.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        status.textColor = UIColor(white: 0.85, alpha: 1)
        status.font = .systemFont(ofSize: 36, weight: .medium)
        status.textAlignment = .center
        status.numberOfLines = 0

        guard let root = WebApp.root else {
            view.addSubview(status)
            return showStatus("The web app is missing from this build. Run scripts/fetch-web.sh, then build again.")
        }
        setUpPage(root: root)
        MemoryLog.doing = { [weak self] in self?.player?.playing == true ? "a video loaded" : "" }
        MemoryLog.startSampling()
        NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main
        ) { [weak self] _ in
            // Delivered on the main queue. The renderer lets go of what it can by itself.
            MainActor.assumeIsolated {
                MemoryLog.warning(playing: self?.player?.playing == true)
            }
        }
        // The subtitle font kept at an earlier launch, registered again before anything plays.
        SubtitleFontFile.shared.restore()

        startPlayer()
        startPage()
        // Once a launch: not as the app comes back from the background.
        UpdateCheck.newer(than: Identity.version) { [weak self] version in
            guard let self else { return }
            self.updateFound = version
            self.updateChecked = true
            self.offerUpdate()
        }
    }

    private func setUpPage(root: URL) {
        let page = RendererPage(root: root)
        page.view.frame = view.bounds
        page.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(page.view)
        view.addSubview(status)
        self.page = page
        stage.page = page.view
        stage.cut = { [weak page] hole, top, bottom in page?.cut(hole, top: top, bottom: bottom) }
        page.onMessage = { [weak self] in self?.receive($0) }
        page.onOpenLink = { [weak self] in self?.open($0) }
        page.onFailed = { [weak self] reason in
            self?.connected = false
            self?.showStatus("The renderer can't show the page.\n\(reason)\n\nHold Play/Pause for options.")
        }
    }

    /// The page, once a launch: the renderer shows one page for the life of its view.
    private func startPage() {
        guard let page, !page.started else { return }
        connected = false
        linksReady = false
        status.isHidden = true
        // Before the copy is read for the page: the WebKit builds' copy, sign-in included, taken in over what a
        // renderer page wrote. Read first, the page got the copy without it and put nothing back.
        let replace = storage.adopt(into: RendererBridge.origin)
        page.start(startScript: RendererBridge.make(
            version: "\(Identity.version)-tvos",
            device: Identity.device,
            deviceId: Identity.deviceId,
            hours24: Identity.hours24,
            storage: storage.json,
            // The page loading now is the one whose storage writes count, from here on.
            load: storage.begin(),
            replace: replace
        ))
        focusPage()
    }

    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        if let page { return [page.view] }
        return super.preferredFocusEnvironments
    }

    /// Focus back on the page, as something the app showed over it closes.
    private func focusPage() {
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
    }

    /**
     * Cancels tvOS's safe area for the whole screen: the page lays out edge to
     * edge and keeps its own margins, as on Android TV.
     */
    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        let safe = view.safeAreaInsets
        let added = additionalSafeAreaInsets
        let cancel = UIEdgeInsets(
            top: -(safe.top - added.top), left: -(safe.left - added.left),
            bottom: -(safe.bottom - added.bottom), right: -(safe.right - added.right)
        )
        if added != cancel { additionalSafeAreaInsets = cancel }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        focusPage()
    }

    // MARK: Remote

    /*
     * The presses that reach the app past the renderer's view. Menu goes to the page as Back, or leaves the
     * app before the page has said hello; Play/Pause held opens the app menu; the arrows go on to tvOS's
     * focus, which the renderer's focus grid turns into steps; the rest go to the page as keys.
     */
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard let page else { return super.pressesBegan(presses, with: event) }
        var rest = Set<UIPress>()
        for press in presses {
            switch press.type {
            case .menu:
                continue
            case .upArrow, .downArrow, .leftArrow, .rightArrow:
                rest.insert(press)
            case .playPause:
                holdingPlayPause?.invalidate()
                holdingPlayPause = Timer.scheduledTimer(withTimeInterval: 1, repeats: false) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.holdingPlayPause = nil
                        self?.showAppMenu()
                    }
                }
                if !page.take(press, isDown: true) { rest.insert(press) }
            default:
                if !page.take(press, isDown: true) { rest.insert(press) }
            }
        }
        if !rest.isEmpty { super.pressesBegan(rest, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard let page else { return super.pressesEnded(presses, with: event) }
        var rest = Set<UIPress>()
        for press in presses {
            switch press.type {
            case .menu:
                if connected { sendToPage(["type": "back"]) } else { leaveApp() }
            case .upArrow, .downArrow, .leftArrow, .rightArrow:
                rest.insert(press)
            case .playPause:
                holdingPlayPause?.invalidate()
                holdingPlayPause = nil
                if !page.take(press, isDown: false) { rest.insert(press) }
            default:
                if !page.take(press, isDown: false) { rest.insert(press) }
            }
        }
        if !rest.isEmpty { super.pressesEnded(rest, with: event) }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard let page else { return super.pressesCancelled(presses, with: event) }
        holdingPlayPause?.invalidate()
        holdingPlayPause = nil
        for press in presses where press.type != .menu { _ = page.take(press, isDown: false) }
        super.pressesCancelled(presses, with: event)
    }

    // MARK: Page

    private func showStatus(_ text: String) {
        status.text = text
        status.isHidden = false
    }

    /// A notice that clears itself.
    private func flashStatus(_ text: String) {
        showStatus(text)
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            if self?.status.text == text { self?.status.isHidden = true }
        }
    }

    private func sendToPage(_ message: Message) {
        guard let json = JSON.string(message) else { return }
        sendToPage(json: json)
    }

    /// A message already in JSON, such as the engine's.
    private func sendToPage(json: String) {
        page?.evaluate("window.__aioReceive&&window.__aioReceive(\(json))")
    }

    /// What the page was last told about the player's picture-in-picture button.
    private var pipButtonShown = false

    /// Shown while a video plays on the engine's AVPlayer and the page's Picture-in-picture setting is on.
    private func updatePipButton() {
        let offered = pip?.offered == true
        guard offered != pipButtonShown else { return }
        pipButtonShown = offered
        page?.evaluate("window.__aioTV&&window.__aioTV.pip(\(offered))")
    }

    // MARK: Player

    private func startPlayer() {
        do {
            let engine = try AetherPlayer(view: videoView, subtitles: subtitleView)
            self.engine = engine
            // Match Content's HDR10, HLG, Dolby Vision and frame rate are the engine's own to ask tvOS for.
            let player = PlayerChannel(
                player: engine,
                subtitlesDir: AppFolders.subtitles,
                send: { [weak self] message in self?.sendToPage(message) },
                showVideo: { [weak self] shown in
                    self?.videoView.isHidden = !shown
                    self?.subtitleView.isHidden = !shown
                }
            )
            self.player = player
            player.nowPlaying.onSeek = { [weak self] in self?.seekedFromSystem() }
            let pip = PictureInPicture(player: engine, channel: player, send: { [weak self] in self?.sendToPage($0) })
            pip.failed = { [weak self] in self?.flashStatus($0) }
            pip.window = { [weak self] in self?.view.window }
            pip.ended = { [weak self] in
                self?.focusPage()
                self?.updatePipButton()
                // A frame the page set meanwhile shows again, with its hole.
                self?.stage.refresh()
            }
            player.onStopped = { [weak pip] in pip?.stop() }
            // The engine's AVPlayer layer is there once a video has loaded.
            player.onPlayerEvent = { [weak self] in self?.updatePipButton() }
            self.pip = pip
        } catch {
            NSLog("[app] AetherEngine did not start: %@", String(describing: error))
        }
    }

    private func leaveApp() {
        player?.change(Change(paused: true))
        suspendApp()
    }

    // MARK: The app's own screens

    /**
     * The app menu's report: the app's state and its logs (the page's errors, the renderer's log, the video
     * and its sound, the engine's and the player's logs, memory, Top Shelf). The menu shows it, Open the log
     * on a phone serves it, and the page's diagnostics send it with a problem report.
     */
    private func appReport() -> String {
        // In steps: as one expression, the compiler gives up type-checking it.
        var lines: [String] = [
            "App commit: \(WebApp.appCommit)",
            "App \(Identity.version) · web app \(WebApp.commit) · \(storage.keyCount) saved keys",
            "Saved data copy: \(storage.summary); put back as the page started: \(storageRestored)", "",
        ]
        if !pageErrors.isEmpty {
            lines.append("Page errors, newest last:")
            lines += pageErrors
            lines.append("")
        }
        if let page {
            lines.append("Page: AIOStreams' renderer, \(page.summary)")
            let tail = RendererLog.tail(15)
            if !tail.isEmpty { lines += ["Renderer log, newest last:"] + tail.map { "  " + $0 } }
            lines.append("")
        }
        lines.append("Video: \(stage.summary), \(videoView.isHidden ? "video view hidden" : "video view shown")")
        lines.append("")
        lines += AppAnswers.videoLines(player: engine, window: view.window)
        lines.append("")
        lines += MemoryLog.report
        lines.append("")
        lines += TopShelf.report
        return lines.joined(separator: "\n")
    }

    /// With how the video and its sound play, to see why HDR or Atmos doesn't reach the TV.
    private func showAppMenu() {
        guard presentedViewController == nil else { return }
        let report = appReport()
        let held = AetherPlayer.heldSourceConnection
        let priming = AudioOutput.primerEnabled
        let menu = AppMenu(title: "AIOStreams", text: report, actions: [
            AppMenu.Action(title: "Open the log on a phone…", destructive: false) { [weak self] in
                self?.shareLog(report)
            },
            AppMenu.Action(title: "Play a test video…", destructive: false) { [weak self] in self?.askTestVideo() },
            AppMenu.Action(title: held ? "Use ranged source requests" : "Hold one source connection", destructive: false) {
                [weak self] in
                AetherPlayer.heldSourceConnection = !held
                self?.flashStatus(held
                    ? "Ranged source requests from the next video"
                    : "One held source connection from the next video")
            },
            AppMenu.Action(title: priming ? "Turn the Dolby primer off" : "Turn the Dolby primer on", destructive: false) {
                [weak self] in
                AudioOutput.primerEnabled = !priming
                self?.flashStatus(priming
                    ? "Dolby primer off from the next video"
                    : "Dolby primer on from the next video: for surround that plays as stereo")
            },
            AppMenu.Action(title: "Reset the app's data", destructive: true) { [weak self] in self?.confirmReset() },
            AppMenu.Action(title: "Close", destructive: false) {},
        ])
        // However it closed: an action, Close or Menu.
        menu.closed = { [weak self] in self?.focusPage() }
        present(menu, animated: true)
    }

    /// The first line of a shared or sent report: the app, the system and when.
    private func reportHeader() -> String {
        let when = DateFormatter.localizedString(from: Date(), dateStyle: .medium, timeStyle: .medium)
        return "AIOStreams for Apple TV \(Identity.version), tvOS \(UIDevice.current.systemVersion), \(when)"
    }

    /// The app menu's `report` as a text file a phone on the same network opens (`LogShareScreen`).
    private func shareLog(_ report: String) {
        guard presentedViewController == nil else { return }
        let screen = LogShareScreen(text: reportHeader() + "\n\n" + report + "\n")
        screen.closed = { [weak self] in self?.focusPage() }
        present(screen, animated: true)
    }

    /**
     * The newer release found as the app launched, once the page has loaded. Told of once: shown, it
     * isn't again. With something else on screen by then (a video, a dialog), it waits for the next
     * launch rather than come up over it.
     */
    private func offerUpdate() {
        guard updateChecked, pageReady else { return }
        guard let version = updateFound else { return }
        updateFound = nil
        // Turned off in Settings > About > Update notices (wizaarddlabs/aiostreams-applebuilds#28), which the
        // page has told by now (`pageReady`).
        guard UserDefaults.standard.object(forKey: "update.notice") as? Bool ?? true else { return }
        guard presentedViewController == nil, player?.playing != true else { return }
        UpdateCheck.markShown(version)
        // In the page's language, as the page has loaded by now (`pageReady`).
        let text = UpdateNoticeText.text(for: pageLanguage)
        let alert = UIAlertController(
            title: text.title,
            message: text.message(version, Identity.version, UpdateCheck.releases),
            preferredStyle: .alert
        )
        if let page = UpdateCheck.releasePage(version) {
            alert.addAction(UIAlertAction(title: text.viewRelease, style: .default) { [weak self] _ in
                // The handler runs as the alert goes; showLink needs nothing presented.
                DispatchQueue.main.async { self?.showLink(page) }
            })
        }
        alert.addAction(UIAlertAction(title: text.ok, style: .cancel) { [weak self] _ in
            self?.focusPage()
        })
        present(alert, animated: true)
    }

    /**
     * Signs out and forgets the servers and settings: the app's copy of the page's storage, the page's own
     * storage, and what the torrent and usenet engine kept. The renderer shows one page a launch, so the
     * page starts again empty at the next launch, which the notice asks for.
     */
    private func confirmReset() {
        let confirm = UIAlertController(
            title: "Reset the app's data?",
            message: "This signs you out and forgets your servers and settings on this Apple TV. "
                + "Close the app and open it again afterwards.",
            preferredStyle: .alert
        )
        confirm.addAction(UIAlertAction(title: "Reset", style: .destructive) { [weak self] _ in
            guard let self else { return }
            // First, so the page's clearing is no longer copied (WebStorage's `load`).
            self.storage.clear()
            self.page?.evaluate("try{localStorage.clear()}catch(e){}")
            EngineStreams.shared.reset()
            self.flashStatus("The app's data is reset. Close the app and open it again.")
            self.focusPage()
        })
        confirm.addAction(UIAlertAction(title: "Cancel", style: .cancel) { [weak self] _ in
            self?.focusPage()
        })
        present(confirm, animated: true)
    }

    /// What the bridge put back of the copy as the page started (`tvos-storage-restored`).
    private var storageRestored = "not told yet"

    /// The page's language as it last said (`tvos-language`), for the app's own screens.
    private var pageLanguage = "en-GB"

    // MARK: Links

    /// A link out of the page: an `aiostreams://` link for the page, or another app's, such as a player's.
    private func open(_ url: URL) {
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme == "aiostreams" { return receiveLink(url.absoluteString) }
        // A TV has no browser for a web link: it shows as a QR code to open on a phone.
        if scheme == "http" || scheme == "https" { return showLink(url) }
        UIApplication.shared.open(url) { [weak self] opened in
            guard !opened else { return }
            self?.flashStatus("Couldn't open the player. Check that the app for \(scheme):// links is installed.")
        }
    }

    /// A web link the page opened, as a QR code and its address (`LinkScreen`).
    private func showLink(_ url: URL) {
        if let going = presentedViewController, going.isBeingDismissed {
            // An alert still on its way out (the update notice's View This Release): after it.
            going.transitionCoordinator?.animate(alongsideTransition: nil) { [weak self] _ in
                DispatchQueue.main.async { self?.showLink(url) }
            }
            return
        }
        guard presentedViewController == nil else { return }
        let screen = LinkScreen(url: url, language: pageLanguage)
        screen.closed = { [weak self] in self?.focusPage() }
        present(screen, animated: true)
    }

    /// From the system, or a link in the page.
    func receiveLink(_ url: String) {
        guard url.lowercased().hasPrefix("aiostreams://") else { return }
        links.append(url)
        sendLinks()
    }

    private func sendLinks() {
        while linksReady, !links.isEmpty {
            sendToPage(["type": "link", "url": links.removeFirst()])
        }
    }

    // MARK: Messages

    private func receive(_ message: Message) {
        guard let type = message.text("type") else { return }
        // Before the player shows its picture, or after it stops, so the stage knows a trailer's ended.
        if type == "player-load" { stage.loading() }
        if type == "player-stop" { stage.stopped() }
        if player?.handle(type, message) == true {
            // A load, a stop or a new item may show or hide the player's picture-in-picture button.
            updatePipButton()
            return
        }
        // The torrent and usenet engine's, by prefix as the Android app routes them, so a new one upstream
        // adds reaches it; it answers through `EngineStreams.toPage`.
        if ["stream-", "torrent-", "engine-"].contains(where: type.hasPrefix) {
            if let json = JSON.string(message) { EngineStreams.shared.send(json, type: type) }
            return
        }
        switch type {
        case "hello":
            connected = true
            status.isHidden = true
            stage.place(nil)
            focusPage()
            pipButtonShown = false
            updatePipButton()
            if !pageReady {
                pageReady = true
                offerUpdate()
            }
        case "tvos-pip":
            // The player's picture-in-picture button, which the bridge adds.
            pip?.start()
        case "tvos-open-link":
            if let text = message.text("url"), let url = URL(string: text),
               ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
                showLink(url)
            }
        case "player-frame":
            // The page's mini player docked in a preview, or a trailer playing by itself in a card, the hero
            // or a title page: the video in that box, or the whole screen again for none (VideoStage).
            stage.place(VideoFrame.from(message, pageViewWidth: page?.view.bounds.width ?? view.bounds.width))
            // A trailer that goes from its box to the whole screen, or back, gets its subtitles picked again.
            player?.framed(message.object("frame") != nil)
        case "app-info":
            sendToPage(AppAnswers.appInfo())
        case "log":
            // The page's `appLog`, into the app's log. Its subtitle sync lines (`[sync]`, patches/web/0025 and 0026) also go
            // into the app menu's report, beside the app's own, and its trailer and Top Shelf lines (`[trailer]`,
            // `[top-shelf]`, patches/web/0162) into their logs; the rest, such as live recovery's, would crowd it.
            let line = String((message.text("message") ?? "").prefix(400))
            if line.hasPrefix("[sync]") {
                EngineLogBook.note("[page] \(line)")
            } else if line.hasPrefix("[trailer]") || line.hasPrefix("[top-shelf]") {
                EngineLogBook.note(line)
            } else {
                NSLog("[page] %@ %@", message.text("level") ?? "info", line)
            }
        case "player-engine":
            // The page asks for its engine choice; this app has only AetherEngine. Like the Android app's
            // ExoPlayer, it plays on the system's decoders and has no mpv options, so the page treats it as
            // that: it hides mpv's settings and asks for ExoPlayer-style statistics (`player-stats`).
            sendToPage(["type": "player-engine", "name": "exoplayer"])
        case "fullscreen":
            sendToPage(["type": "fullscreen", "value": true])
        case "levels":
            sendToPage(["type": "levels", "volume": 1.0, "brightness": 1.0])
        case "links-ready":
            linksReady = true
            sendLinks()
        case "exit":
            leaveApp()
        case "tvos-storage":
            storage.apply(message)
        case "tvos-storage-restored":
            // How many of the copy's keys the bridge put back as the page started, for the app menu.
            if let error = message.text("error") {
                storageRestored = "failed: \(error.prefix(200))"
            } else {
                let count = Int(message.number("count") ?? 0)
                storageRestored = "\(count) keys" + (message.flag("replace") == true ? ", over the page's own" : "")
            }
        case "tvos-update-notice":
            // Settings > About > Update notices, kept for the next launch's notice (`offerUpdate`).
            if let on = message.flag("on") { UserDefaults.standard.set(on, forKey: "update.notice") }
        case "watch-next":
            // Continue Watching and Next Up, for the Top Shelf.
            TopShelf.publish(message)
        case "tvos-language":
            // The page's language, which the app's own screens follow (LinkScreen).
            if let language = message.text("language"), !language.isEmpty {
                pageLanguage = language
                // And the Top Shelf's row titles, which the extension reads from the App Group.
                TopShelf.language(language)
            }
        case "mpv-config", "mpv-config-save":
            sendToPage(["type": "mpv-config", "text": MPVConfig.text])
        case "diagnostics":
            // The app menu's whole report, addresses cut short as Open the log on a phone serves it,
            // for Settings > tvOS app > Send report (patches/web/0171).
            let lines = [
                reportHeader(), "", LogExport.redacted(appReport()), "",
                "Web app: \(message.text("web") ?? "unknown")",
                "Server: \(message.text("server") ?? "none")",
            ]
            sendToPage(["type": "diagnostics", "text": lines.joined(separator: "\n")])
        case "tvos-open-log":
            // Settings > tvOS app > App log's Open, as the app menu's Open the log on a phone (patches/web/0171).
            shareLog(appReport())
        case "licenses":
            sendToPage(AppAnswers.licenses)
        case "crash-report":
            sendToPage(["type": "crash-report"])
        case "subtitle-font":
            // The page's subtitle font file: kept and registered for the player's subtitles, or dropped (SubtitleFontFile).
            do {
                try SubtitleFontFile.shared.keep(name: message["name"] as? String, base64: message["data"] as? String)
                sendToPage(["type": "subtitle-font"])
            } catch {
                EngineLogBook.note("[subtitles] font file: \(error.localizedDescription)")
                sendToPage(["type": "error", "message": "subtitle font: \(error.localizedDescription)"])
            }
        case "update-check", "update-apply":
            sendToPage(AppAnswers.updateState)
        case "youtube-resolve":
            // A trailer: its stream, for the player. Without one the page opens the link, which the YouTube app takes.
            let request = message.text("request") ?? ""
            YouTube.resolve(message.text("id") ?? "") { [weak self] url in
                self?.sendToPage(["type": "youtube-resolved", "request": request, "url": nullable(url)])
            }
        case "voice-search":
            // Dictation is on the renderer keyboard's microphone; the page doesn't offer its own here.
            sendToPage(["type": "voice-result", "text": NSNull(), "error": "failed"])
        case "web-error":
            let text = message.text("message") ?? ""
            NSLog("[page] %@", text)
            // Kept for the app menu: a page stuck on its splash shows nothing else of why.
            let time = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
            pageErrors.append("\(time): \(text.prefix(600))")
            if pageErrors.count > Self.keptPageErrors { pageErrors.removeFirst(pageErrors.count - Self.keptPageErrors) }
        default:
            // Downloads, keyboard completions and the like have no Apple TV part.
            break
        }
    }

    // MARK: Test video

    /// A video from a URL typed in the app menu plays in the page's own player, with its controls
    /// (`patches/web/0006-test-video-page.patch`), reached by an `aiostreams://test-video` link.
    private static let testURLKey = "debug.testVideoURL"

    /**
     * tvOS's keyboard: an http(s) link to a video file or an HLS playlist, which plays in the page's
     * player, with its controls and settings; Back stops it. Done plays the link in the field; an empty
     * field, or anything but a link, plays nothing.
     */
    private func askTestVideo() {
        guard presentedViewController == nil else { return }
        var typed = UserDefaults.standard.string(forKey: Self.testURLKey) ?? ""
        let field = FieldKeyboard(
            text: typed,
            prompt: "Test video: an http(s) link",
            keyboardType: .URL,
            secure: false,
            onChange: { typed = $0 },
            onClose: { [weak self] _ in
                guard let self else { return }
                let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { return self.focusPage() }
                self.startTestVideo(text)
            }
        )
        present(field, animated: true)
    }

    private func startTestVideo(_ url: String) {
        focusPage()
        guard PlayerProtocol.isWebURL(url) else { return flashStatus("That isn't an http(s) link.") }
        // The page opens it once it's loaded and listening for links; one with a video open closes that first.
        guard connected else { return flashStatus("The page hasn't loaded yet.") }
        UserDefaults.standard.set(url, forKey: Self.testURLKey)
        // The link's value is decoded once by the page, so everything but unreserved characters is escaped.
        var unreserved = CharacterSet.alphanumerics
        unreserved.insert(charactersIn: "-._~")
        let value = url.addingPercentEncoding(withAllowedCharacters: unreserved) ?? url
        receiveLink("aiostreams://test-video?url=\(value)")
    }

    // MARK: App state

    func appWillResignActive() {
        storage.save()
        holdingPlayPause?.invalidate()
        holdingPlayPause = nil
        pip?.appWillResignActive()
        // The video plays on under what tvOS draws over the app: Control Center, Siri. It pauses as the app
        // goes to the background instead, which Control Center and Siri don't send it to (`appDidEnterBackground`).
        if pip?.active != true {
            pausedForOverlay = player?.playing == true
            overlayGeneration += 1
        }
    }

    func appDidEnterBackground() {
        // Gone to the Home screen or another app: the video pauses there. The picture-in-picture window
        // keeps playing over the Home screen. The engine decides what to keep of a backgrounded video on
        // the next turn, and again on a pause while backgrounded, so a video paused here keeps its session.
        if pip?.active != true { player?.change(Change(paused: true)) }
        pausedForOverlay = false
        pip?.appDidEnterBackground()
        // tvOS takes a suspended app's sockets; the picture-in-picture window keeps the app awake.
        EngineStreams.shared.leftScreen(playingInWindow: pip?.active == true)
    }

    /// The player opens a video again that tvOS made it let go of in the background (`AetherPlayer`);
    /// a picture-in-picture window comes back into the app.
    func appDidBecomeActive() {
        pip?.appDidBecomeActive()
        focusPage()
        // What the engine served is gone: the page opens it again, where it was (patches/web/0110).
        if EngineStreams.shared.takeStoppedWhileAway() {
            sendToPage(["type": "tvos-engine-restarted"])
        }
        // Siri's seek can come just after it closes, so the pause is remembered a moment longer.
        let generation = overlayGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.overlaySeekWait) { [weak self] in
            guard let self, generation == self.overlayGeneration else { return }
            self.pausedForOverlay = false
        }
    }

    /**
     * Siri, or anything else tvOS draws over the app, takes the app's focus. A seek Siri was asked for
     * ("go to 30 minutes") landed paused when the app paused there; tvOS may still stop the sound for Siri
     * itself. This is set while a video is loaded and the app hasn't gone to the background since it lost
     * its focus, and a seek from the system then plays the video once the page has seeked (`seekedFromSystem`).
     */
    private var pausedForOverlay = false
    private var overlayGeneration = 0
    /// How long after the app gets its focus back a seek from Siri still plays the video.
    private static let overlaySeekWait: TimeInterval = 3

    /// A seek or skip from Siri or the system's Now Playing controls, already sent to the page.
    private func seekedFromSystem() {
        guard pausedForOverlay else { return }
        pausedForOverlay = false
        player?.playAfterNextSeek()
    }
}

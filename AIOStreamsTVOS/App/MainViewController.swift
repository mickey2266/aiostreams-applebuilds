import AetherHost
import UIKit

/**
 * AetherEngine's video beneath, its subtitles over it, the page over both in AIOStreams' renderer
 * (RendererPage), see-through where the page draws nothing, and the bridge between them (RendererBridge).
 * The arrows reach the page through tvOS's focus, which the renderer's focus grid follows; the other
 * presses are handed to it here.
 */
final class MainViewController: UIViewController, PressWatcher {
    private let videoView = AetherPlayerView(frame: .zero)
    private let subtitleView = SubtitleOverlay(frame: .zero)
    /// The two above, full screen or where the page's mini player and trailer previews put them.
    private lazy var stage = VideoStage(video: videoView, subtitles: subtitleView)
    private var page: RendererPage?
    private let status = UILabel()
    private var engine: AetherPlayer?
    private var player: PlayerChannel?
    private var pip: PictureInPicture?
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
        setUpInput()
        stage.page = page.view
        stage.cut = { [weak page] hole, top, bottom in page?.cut(hole, top: top, bottom: bottom) }
        page.onMessage = { [weak self] in self?.receive($0) }
        page.onOpenLink = { [weak self] in self?.open($0) }
        page.onFailed = { [weak self] reason in
            self?.connected = false
            CustomCSS.settled()
            self?.showStatus("The renderer can't show the page.\n\(reason)\n\nHold Play/Pause for options.")
        }
    }

    /// The page, once a launch: the renderer shows one page for the life of its view.
    private func startPage() {
        guard let page, !page.started else { return }
        connected = false
        linksReady = false
        status.isHidden = true
        cssNoticeDue = CustomCSS.begin()
        cssOff = CustomCSS.off
        page.start(startScript: RendererBridge.make(
            version: "\(Identity.version)-tvos",
            device: Identity.device,
            deviceId: Identity.deviceId,
            hours24: Identity.hours24,
            handover: StorageHandover.take(for: RendererBridge.origin)
        ), customCSS: !cssOff)
        focusPage()
    }

    /// This launch's page started with custom CSS off (CustomCSS).
    private var cssOff = false
    /// It's off as the last launch ended while its page started: said once this one is up.
    private var cssNoticeDue = false

    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        if let searchScreen { return [searchKeysActive ? searchScreen.controller : searchHold] }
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
        restoreSafeArea()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        placeSearchScreen()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        focusPage()
    }

    // MARK: Remote

    /*
     * The presses that reach the app past the renderer's view. Menu goes to the page as Back, or leaves the
     * app before the page has said hello; Play/Pause held opens the app menu; an arrow the window didn't take
     * for the page (`steers`) goes on to tvOS's focus; the rest go to the page as keys.
     */
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard let page, !isCovered else { return super.pressesBegan(presses, with: event) }
        var rest = Set<UIPress>()
        for press in presses {
            pagePresses[press.type] = press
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
            // One that began on a keyboard or a menu over the page ends there too, even with that gone by now.
            guard pagePresses.removeValue(forKey: press.type) != nil else {
                rest.insert(press)
                continue
            }
            switch press.type {
            case .menu:
                // Back in the Search page's results or sidebar: back to its keys. The page says so (RendererBridge).
                if searchScreen != nil, !searchKeysActive {
                    callTV("searchToKeys()")
                } else if connected {
                    sendToPage(["type": "back"])
                } else {
                    leaveApp()
                }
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
        for press in presses where pagePresses.removeValue(forKey: press.type) != nil && press.type != .menu {
            _ = page.take(press, isDown: false)
        }
        super.pressesCancelled(presses, with: event)
    }

    /// The presses that began on the page and haven't ended.
    private var pagePresses: [UIPress.PressType: UIPress] = [:]

    /**
     * Something of the app's or tvOS's is over the page, or the Search page's keys have the remote. What that doesn't
     * use of a press comes on here, as this is the next responder of what it presents: each OK on the keyboard over a
     * searchable list was Enter to the page too, which picked the first result as soon as a search had one.
     */
    private var isCovered: Bool { presentedViewController != nil || (searchScreen != nil && searchKeysActive) }

    /// Before something covers the page: what is held on it is let go, as its end may not come here, and the renderer
    /// would go on repeating it.
    private func releasePagePresses() {
        holdingPlayPause?.invalidate()
        holdingPlayPause = nil
        for (type, press) in pagePresses where type != .menu { _ = page?.take(press, isDown: false) }
        pagePresses.removeAll()
    }

    // MARK: Page

    private func showStatus(_ text: String) {
        status.text = text
        status.isHidden = false
    }

    /// A notice that clears itself.
    private func flashStatus(_ text: String, seconds: TimeInterval = 4) {
        showStatus(text)
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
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

    /// Calls `window.__aioTV.<call>` in the page (RendererBridge), where the bridge has it.
    private func callTV(_ call: String) {
        page?.evaluate("window.__aioTV&&window.__aioTV.\(call)")
    }

    private func jsString(_ text: String) -> String {
        JSON.string([text]).map { String($0.dropFirst().dropLast()) } ?? "\"\""
    }

    /// What the page was last told about the player's picture-in-picture button.
    private var pipButtonShown = false

    /// Shown while a video plays on the engine's AVPlayer and the page's Picture-in-picture setting is on.
    private func updatePipButton() {
        let offered = pip?.offered == true
        guard offered != pipButtonShown else { return }
        pipButtonShown = offered
        callTV("pip(\(offered))")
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
            "App \(Identity.version) · web app \(WebApp.commit)",
            "Saved data from an earlier version: \(storageHandedOver)", "",
        ]
        if !pageErrors.isEmpty {
            lines.append("Page errors, newest last:")
            lines += pageErrors
            lines.append("")
        }
        if let page {
            lines.append("Page: AIOStreams' renderer, \(page.summary)\(cssOff ? "; custom CSS off" : "")")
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
        let withoutCSS = CustomCSS.off
        let menu = AppMenu(title: "AIOStreams", text: report, actions: [
            AppMenu.Action(title: "Open the log on a phone…", destructive: false) { [weak self] in
                self?.shareLog(report)
            },
            AppMenu.Action(title: "Play a test video…", destructive: false) { [weak self] in self?.askTestVideo() },
            // The page reads it as it starts, once a launch.
            AppMenu.Action(title: withoutCSS ? "Turn custom CSS back on" : "Turn off custom CSS", destructive: false) {
                [weak self] in
                CustomCSS.off = !withoutCSS
                self?.flashStatus("Custom CSS is \(withoutCSS ? "on" : "off") from the next launch. "
                    + "Close the app and open it again.")
            },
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
            StorageHandover.done()
            CustomCSS.off = false
            // The page runs on until the app is closed, and nothing it still writes may be there at the next launch.
            self.page?.evaluate(
                "try{localStorage.clear();Storage.prototype.setItem=function(){}}catch(e){}"
            )
            EngineStreams.shared.reset()
            self.flashStatus("The app's data is reset. Close the app and open it again.")
            self.focusPage()
        })
        confirm.addAction(UIAlertAction(title: "Cancel", style: .cancel) { [weak self] _ in
            self?.focusPage()
        })
        present(confirm, animated: true)
    }

    /// What the page took of an earlier version's copy of its storage at this launch (`tvos-storage-handed-over`).
    private var storageHandedOver = "none handed over"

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
            // A page that loaded again has no Search page open yet.
            closeSearchScreen()
            // Nor a trailer behind it (`tvos-page-color`).
            view.backgroundColor = .black
            status.isHidden = true
            stage.place(nil)
            focusPage()
            pipButtonShown = false
            updatePipButton()
            if !pageReady {
                pageReady = true
                offerUpdate()
                DispatchQueue.main.asyncAfter(deadline: .now() + CustomCSS.settles) { CustomCSS.settled() }
            }
            if cssNoticeDue {
                cssNoticeDue = false
                flashStatus("The app closed last time as the page started, so custom CSS, if any, is off for now.\n"
                    + "Turn it back on in the app menu (hold Play/Pause).", seconds: 10)
            }
        case "tvos-repeated":
            repeatInFlight = false
        case "tvos-page-color":
            // A trailer behind the page: the page's background is hidden and its colour drawn here, behind the video
            // (RendererBridge), as the renderer doesn't apply the page's own hole in it; black again after.
            view.backgroundColor = message.text("color").flatMap(Self.pageColor) ?? .black
        case "tvos-search-screen":
            searchScreenMessage(message)
        case "tvos-search-owner":
            NSLog("[search] remote: %@", message.text("owner") ?? "keys")
            // Who has the remote on the Search page: its results, its navigation, something over it, or the keys.
            switch message.text("owner") {
            // "menu" is one clear of the keys, "cover" one that lies where they are.
            case "results", "tabs", "menu": searchToPage(covered: false, up: searchUp(message))
            case "sidebar", "cover": searchToPage(covered: true, up: searchUp(message))
            default:
                if let value = message.text("value") { setSearchText(value) }
                searchToKeys()
            }
            #if DEBUG
            searchScreen?.logKeyboards(after: message.text("owner") ?? "keys")
            #endif
        case "tvos-search-scroll":
            // Not while the keys have the remote, as they're on their way back to the page's top, or there.
            if let owner = searchOwner { searchOwner = (owner.covered, searchUp(message)) }
            if !searchKeysActive { searchScreen?.scrollKeys(up: searchUp(message)) }
        case "tvos-keyboard":
            showListKeyboard(message)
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
            // The page's `appLog`, into the app's log. Its subtitle sync lines (`[sync]`, patches/web/0025) also go
            // into the app menu's report, beside the app's own, and its trailer and Top Shelf lines (`[trailer]`,
            // patches/web/0162, and `[top-shelf]`, patches/web/0181) into their logs; the rest, such as live
            // recovery's, would crowd it.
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
        case "tvos-storage-handed-over":
            if let error = message.text("error") {
                // Handed over again at the next launch.
                storageHandedOver = "failed: \(error.prefix(200))"
            } else {
                storageHandedOver = "\(Int(message.number("count") ?? 0)) keys"
                    + (message.flag("replaced") == true ? ", over the page's own" : "")
                StorageHandover.done()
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

    // MARK: Search page

    /*
     * The Search page's keyboard in the page (`SearchScreen`): tvOS's search keyboard embedded over the page for as
     * long as the Search page shows, as Tubi's and Prime Video's are, whichever of its two tvOS draws and whether the
     * page has its sidebar or its top bar. The page hides its own field, lays its results out below the linear keys,
     * which scroll up with them (`tvos-search-scroll`), or beside the grid's (RendererBridge's search part). The remote
     * goes between the keys, the results and the page's navigation:
     * - Linear: Down to the results, Up from their top row back, or Back from anywhere in them.
     * - Grid: across from the last column to the results, and back from the results' first.
     * - Sidebar: toward it from the first key, or Back; away from it, or Back, returns to the keys.
     * - Top bar: Up from the keys, or Back; Down returns to the keys.
     */

    /// The Search page's keyboard, embedded over the page while it shows (`tvos-search-screen`).
    private var searchScreen: SearchScreen?
    /// The page's message that opened it, to build it again.
    private var searchMessage: Message?
    /// Where the page's navigation leaves room for the keys (RendererBridge's `searchPlace`), in the page's pixels.
    private struct SearchPlace: Equatable {
        var left: CGFloat = 0
        var right: CGFloat = 0
        /// The top bar's bottom.
        var top: CGFloat = 0
        var pageWidth: CGFloat = 0
        var topBar = false
        /// The page runs right to left, with its sidebar on the right.
        var rtl = false

        init() {}

        init(_ message: Message) {
            func number(_ key: String) -> CGFloat { CGFloat(message.number(key) ?? 0) }
            left = number("left")
            right = number("right")
            top = number("top")
            pageWidth = number("pageWidth")
            topBar = message.text("nav") == "top"
            rtl = message.flag("rtl") == true
        }

        func moved(from other: SearchPlace) -> Bool {
            topBar != other.topBar || rtl != other.rtl || abs(left - other.left) > 4 ||
                abs(right - other.right) > 4 || abs(top - other.top) > 4
        }
    }
    private var searchPlace = SearchPlace()
    /**
     * Has tvOS's focus while the page has the remote on the Search page, in place of the renderer's own (its FocusGrid):
     * that is a scroll view, and tvOS puts its search keyboard away as focus goes into one, and leaves it where it is
     * when what has focus doesn't scroll. The page's arrows and swipes come from the app anyway (`steers`).
     */
    private let searchHold = FocusHold()
    /// The space the keys were built in is the grid keyboard's, rather than the linear's.
    private var searchGrid = false
    /// How far into that space the grid keyboard was taken to be drawn (`KeyboardMemory.gridInset`), as it was placed.
    private var searchGridInset: CGFloat = 0
    /// The grid keyboard's keys are at the screen's right.
    private var searchGridAtRight = false
    /// How often the keys were built again on this visit, so tvOS going back and forth can't go on for ever.
    private var searchRebuilds = 0
    /// What has the remote on the Search page, unless it's the keys: whether it lies over them, and how far up they are.
    private var searchOwner: (covered: Bool, up: CGFloat)?
    /// Goes up as the keys are asked for, built again or gone, so that a wait to build them again is given up.
    private var searchTurn = 0
    private var searchNextText = ""
    private var searchFieldWatches: [NSObjectProtocol] = []
    /// Where tvOS had its keyboard before the last of those.
    private var searchReplaced: SearchScreen.Layout?
    /// The keys have the remote, rather than the page: false while its results or navigation have it.
    private var searchKeysActive = true
    /// Goes up with each click over the keys and each move between them, so a click with no move after it is told
    /// from one with (`awaitEdge`).
    private var searchKeyStep = 0
    /// When focus last moved between the keys.
    private var searchKeyMoved = Date.distantPast
    /// The arrow held down over the keys.
    private var searchKeyHeld: UIPress.PressType?
    /// How long a click's move has to come before it counts as one off the keys' edge.
    private static let searchMoveWait: TimeInterval = 0.35
    /// Play/Pause held over the keys, for the app menu; a short press is tvOS's, which switches its keyboard.
    private var keysPlayPause: Timer?
    private var searchFocusWatches: [NSObjectProtocol] = []

    /**
     * How far down the keys start beside a sidebar, in points of the 1080-high screen: the keys' container is moved down
     * this far, so tvOS's search field starts about where Tubi's does on the same Apple TV (judged from a photo of each).
     */
    private static let searchTop: CGFloat = 72
    /// Between the top bar and the keys under it.
    private static let searchBelowBar: CGFloat = 16
    /// Between the sidebar and the grid keyboard's keys.
    private static let searchGridLead: CGFloat = 24
    /// The space tvOS lays its grid keyboard out in, the one the WebKit app's keyboard over the page had: in a wider one
    /// its search field's line would run on over the results.
    private static let searchGridSize = CGSize(width: 840, height: 860)
    /// What the keys take of their space, their field and the line under them with it (`coverKeys`): the linear's height,
    /// and the grid's width.
    private static let searchCoverHeight: CGFloat = 232
    private static let searchCoverWidth: CGFloat = 690
    /// The far side of that space tvOS keeps clear, as it did there.
    private static let searchGridMargin: CGFloat = 120

    /**
     * The page reaches the screen's edges (`viewSafeAreaInsetsDidChange`), but the keys are laid out inside the margins
     * a TV shows all of, as tvOS lays its own out. Not beside the sidebar, where the keys start at its edge, nor at the
     * top, where the container itself is moved down (`placeSearchScreen`).
     */
    private func restoreSafeArea() {
        guard let searchScreen else { return }
        let added = additionalSafeAreaInsets
        let place = searchPlace
        let restored: UIEdgeInsets
        if searchGrid {
            restored = UIEdgeInsets(top: 0, left: place.rtl ? Self.searchGridMargin : 0,
                                    bottom: 0, right: place.rtl ? 0 : Self.searchGridMargin)
        } else {
            restored = UIEdgeInsets(top: 0, left: place.topBar || place.rtl ? -added.left : 0,
                                    bottom: -added.bottom, right: place.topBar || !place.rtl ? -added.right : 0)
        }
        if searchScreen.controller.additionalSafeAreaInsets != restored {
            searchScreen.controller.additionalSafeAreaInsets = restored
        }
    }

    /// Where the keys go, in the screen's points: clear of the sidebar, or of the top bar.
    private func searchEdges() -> (left: CGFloat, right: CGFloat, top: CGFloat) {
        let bounds = view.bounds
        let scale = searchPlace.pageWidth > 0 ? bounds.width / searchPlace.pageWidth : 1
        func points(_ pixels: CGFloat) -> CGFloat { min(max(0, (pixels * scale).rounded()), bounds.width / 2) }
        let top = searchPlace.topBar ? points(searchPlace.top) + Self.searchBelowBar : Self.searchTop
        return (points(searchPlace.left), points(searchPlace.right), top)
    }

    /**
     * The space tvOS lays its keyboard out in. Moved by the container's frame: tvOS places the keyboard by where the
     * container is, and took no notice of a top margin on it.
     *
     * The linear keys have the page's space, from the sidebar to the screen's other side, or under the top bar the
     * screen's whole width. The grid's have a space of the size tvOS drew them well in, put so that they land at the
     * sidebar's edge, or at the page's, for how far in tvOS draws them (`KeyboardMemory.gridInset`).
     */
    private func searchFrame() -> CGRect {
        let bounds = view.bounds
        let edges = searchEdges()
        guard searchGrid else {
            let left = searchPlace.topBar || searchPlace.rtl ? 0 : edges.left
            let right = searchPlace.topBar || !searchPlace.rtl ? 0 : edges.right
            return CGRect(x: left, y: edges.top, width: bounds.width - left - right, height: bounds.height - edges.top)
        }
        let size = CGSize(width: Self.searchGridSize.width, height: min(Self.searchGridSize.height, bounds.height - edges.top))
        let start = searchGridStart - searchGridInset
        let left = searchPlace.rtl ? bounds.width - start - size.width : start
        return CGRect(origin: CGPoint(x: left, y: edges.top), size: size)
    }

    /// Where the grid's keys should start, from the side the page starts on.
    private var searchGridStart: CGFloat {
        let edges = searchEdges()
        let edge = searchPlace.rtl ? edges.right : edges.left
        // Under the top bar, where the page's content starts, inside what a TV shows all of.
        return searchPlace.topBar ? max(edge, 80) : edge + Self.searchGridLead
    }

    private func placeSearchScreen() {
        // A frame set while they're scrolled up with the page would put them back.
        guard let searchScreen, searchScreen.keysUp == 0 else { return }
        let frame = searchFrame()
        if searchScreen.controller.view.frame != frame { searchScreen.controller.view.frame = frame }
    }

    // MARK: PressWatcher

    func noticed(_ press: UIPress) {
        guard searchScreen != nil, searchKeysActive, presentedViewController == nil else {
            searchKeyHeld = nil
            return
        }
        if let heading = Self.heading(press.type) {
            if press.phase == .began {
                searchKeyHeld = press.type
                // The linear keys are one row, so Up and Down are always off them.
                if !searchGrid, heading == .up || heading == .down {
                    leaveKeys(heading, clicked: true)
                } else {
                    awaitEdge(heading, clicked: true, wait: Self.searchMoveWait)
                }
            } else if press.phase == .ended || press.phase == .cancelled {
                searchKeyHeld = nil
            }
            return
        }
        switch (press.type, press.phase) {
        case (.playPause, .began):
            keysPlayPause?.invalidate()
            keysPlayPause = Timer.scheduledTimer(withTimeInterval: 1, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.keysPlayPause = nil
                    self?.showAppMenu()
                }
            }
        case (.playPause, .ended), (.playPause, .cancelled):
            keysPlayPause?.invalidate()
            keysPlayPause = nil
        default:
            break
        }
    }

    private static func heading(_ type: UIPress.PressType) -> UIFocusHeading? {
        switch type {
        case .upArrow: return .up
        case .downArrow: return .down
        case .leftArrow: return .left
        case .rightArrow: return .right
        default: return nil
        }
    }

    /**
     * tvOS's keyboard is one item to its focus system, spanning the window, and moves between its keys itself; each move
     * is a focus update heading the way it went, and one off its edge, with nowhere to go, makes none. So a click with
     * no move after it left the keys that way.
     */
    private func awaitEdge(_ heading: UIFocusHeading, clicked: Bool, wait: TimeInterval) {
        searchKeyStep += 1
        guard let screen = searchScreen, keysExit(heading, clicked: clicked) != nil else { return }
        // Until tvOS has once told of a move along the grid's keys, every click would look like one off their edge.
        if clicked, searchGrid, !KeyboardMemory.gridReportsMoves { return }
        let step = searchKeyStep
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self, self.searchScreen === screen, self.searchKeysActive, self.searchKeyStep == step,
                  self.presentedViewController == nil else { return }
            self.leaveKeys(heading, clicked: clicked)
        }
    }

    /**
     * tvOS found nothing to move to that way from the keys: a swipe off their edge, as a click is seen before
     * (`noticed`). Not the end of a longer swipe along them, whose last move was only just now, nor a held arrow's.
     */
    private func keysBlocked(_ heading: UIFocusHeading) {
        guard searchScreen != nil, searchKeysActive, presentedViewController == nil, searchKeyHeld == nil,
              Date().timeIntervalSince(searchKeyMoved) > 0.3,
              let way = [UIFocusHeading.up, .down, .left, .right].first(where: { heading.contains($0) }),
              keysExit(way, clicked: false) != nil else { return }
        awaitEdge(way, clicked: false, wait: 0.1)
    }

    /// What the page does (`__aioTV`) as the remote goes off the keys that way, or nil where nothing lies there.
    private func keysExit(_ heading: UIFocusHeading, clicked: Bool) -> String? {
        if searchGrid {
            if heading == (searchGridAtRight ? .left : .right) { return "searchResults()" }
        } else if heading == .down {
            return "searchResults()"
        }
        if searchPlace.topBar { return heading == .up ? "searchTabs()" : nil }
        // A swipe along the keys can't open the sidebar, only a click from the first.
        return clicked && heading == (searchPlace.rtl ? .right : .left) ? "searchSidebar()" : nil
    }

    /// The page takes the remote, if it has something there, and says so (`tvos-search-owner`).
    private func leaveKeys(_ heading: UIFocusHeading, clicked: Bool) {
        guard let exit = keysExit(heading, clicked: clicked) else { return }
        NSLog("[search] off the keys by a %@: %@", clicked ? "click" : "swipe", exit)
        callTV(exit)
    }

    /*
     * The page's arrows are the app's own, as in the WebKit app: a click on the clickpad's edge, which repeats while
     * held, and a swipe, whose length says how far focus goes (`RemoteInput`). The renderer's come from tvOS's focus
     * instead, which goes by the swipe's speed, and quick ones put tvOS in its fast scrolling. While the page has the
     * remote, tvOS sees neither the arrows nor the swipes.
     */
    private let input = RemoteInput()

    private func setUpInput() {
        input.keyDown = { [weak self] key, repeated, swipe in
            guard let self else { return }
            guard self.pageHasRemote else { return self.input.interrupt() }
            // A held key repeats at the page's pace: while the page is still on the last repeat, the next is dropped
            // rather than queued, so focus doesn't run on after the key is let go.
            if repeated {
                guard !self.repeatInFlight else { return }
            }
            self.repeatInFlight = repeated
            self.callTV("arrow(\(self.jsString(key)),true,\(repeated),\(swipe))")
        }
        input.keyUp = { [weak self] key in
            guard let self else { return }
            self.repeatInFlight = false
            self.callTV("arrow(\(self.jsString(key)),false,false,false)")
        }
    }

    /// The page hasn't said it is done with a held key's last repeat (`tvos-repeated`).
    private var repeatInFlight = false

    /// The page has tvOS's focus: nothing of the app's or tvOS's (a menu, a keyboard) is over it.
    private var pageHasRemote: Bool {
        guard let page, page.started, presentedViewController == nil, searchScreen == nil || !searchKeysActive,
              let focused = UIFocusSystem.focusSystem(for: page.view)?.focusedItem as? UIView
        else { return false }
        return !pageTypes && focused.isDescendant(of: page.view)
    }

    private static func isArrow(_ press: UIPress) -> Bool {
        [.upArrow, .downArrow, .leftArrow, .rightArrow].contains(press.type)
    }

    func steers(_ press: UIPress) -> Bool {
        guard Self.isArrow(press) else { return false }
        // The rest of a press goes where it began, even with something opened over the page since.
        guard press.phase == .began ? pageHasRemote : input.owns(press) else { return false }
        input.press(press)
        return true
    }

    func steers(_ touches: Set<UITouch>) -> Bool {
        guard pageHasRemote else {
            input.interrupt()
            return false
        }
        input.touches(touches)
        return true
    }

    /// Whatever opens over the page takes the remote from it: a held arrow stops repeating into the page first.
    override func present(_ viewControllerToPresent: UIViewController, animated flag: Bool,
                          completion: (() -> Void)? = nil) {
        input.interrupt()
        releasePagePresses()
        super.present(viewControllerToPresent, animated: flag, completion: completion)
    }

    /// Over the keys, Menu is the page's Back (it leaves Search), not tvOS's, which would close the keyboard.
    func claims(_ press: UIPress) -> Bool {
        guard searchScreen != nil, searchKeysActive, presentedViewController == nil, press.type == .menu else {
            return false
        }
        if press.phase == .ended { sendToPage(["type": "back"]) }
        return true
    }

    /**
     * While the keys have the remote, tvOS's focus never goes to the renderer's view behind them. In that view, tvOS
     * moves nothing itself: a move there would be a second arrow beside the app's own (`steers`).
     */
    override func shouldUpdateFocus(in context: UIFocusUpdateContext) -> Bool {
        if searchScreen != nil, searchKeysActive, let page, let next = context.nextFocusedView,
           next.isDescendant(of: page.view) {
            if !context.focusHeading.isEmpty { keysBlocked(context.focusHeading) }
            return false
        }
        if !context.focusHeading.isEmpty, let page, pageHasRemote,
           context.previouslyFocusedView?.isDescendant(of: page.view) == true,
           context.nextFocusedView?.isDescendant(of: page.view) == true {
            return false
        }
        return super.shouldUpdateFocus(in: context)
    }

    // MARK: Search page messages

    /// The page's `tvos-search-screen`: the Search page showed, with its field's term, or went.
    private func searchScreenMessage(_ message: Message) {
        guard message.flag("open") == true else { return closeSearchScreen() }
        let place = SearchPlace(message)
        if let searchScreen {
            if let value = message.text("value") { setSearchText(value) }
            // Where the page's content starts moved: tvOS lays its keyboard out once, so the keys are built again there.
            if searchKeysActive, place.moved(from: searchPlace) {
                searchPlace = place
                rebuildSearchScreen()
            }
            return
        }
        // A later check from the page, for keys that are open; with none, nothing.
        if message.flag("resend") == true { return }
        // Only what the keys' field says, and they're being built again.
        if message.flag("picked") == true { return setSearchText(message.text("value") ?? "") }
        searchPlace = place
        searchRebuilds = 0
        searchReplaced = nil
        searchOwner = nil
        searchTurn += 1
        // The one tvOS drew last time.
        searchGrid = KeyboardMemory.grid
        let text = message.text("value") ?? ""
        guard message.flag("back") == true || (searchUp(message) > 0 && !searchGrid) else {
            return openSearchScreen(message, text: text, veiled: false)
        }
        // Back from a title, unseen: the page says next who has the remote. A moment later, for the still to be on screen.
        searchMessage = message
        searchNextText = text
        coverKeys()
        reopenSearchScreen(turn: searchTurn, veiled: true, after: 0.05)
    }

    /// A still of the page over where the keys come, on the way back from a title.
    private var searchCover: UIWindow?

    /**
     * tvOS draws its keyboard whole for one frame as it first shows it, whatever is set on its views by then: it flashed
     * over the page. A still of what the page has there lies over it for that long, in a window of its own above tvOS's.
     * See-through but for the still, and out of the remote's reach.
     */
    private func coverKeys() {
        searchCover?.isHidden = true
        searchCover = nil
        guard let scene = view.window?.windowScene else { return }
        searchGridInset = KeyboardMemory.gridInset(rtl: searchPlace.rtl)
        let space = searchFrame()
        let place = searchGrid
            ? CGRect(x: searchPlace.rtl ? space.maxX - Self.searchCoverWidth : space.minX, y: space.minY,
                     width: Self.searchCoverWidth, height: space.height)
            : CGRect(x: 0, y: space.minY - 8, width: view.bounds.width, height: Self.searchCoverHeight)
        guard let still = view.resizableSnapshotView(from: place, afterScreenUpdates: false, withCapInsets: .zero) else { return }
        let window = UIWindow(windowScene: scene)
        window.windowLevel = .alert + 1
        window.backgroundColor = .clear
        window.isUserInteractionEnabled = false
        let holder = UIViewController()
        holder.view.backgroundColor = .clear
        still.frame = place
        holder.view.addSubview(still)
        window.rootViewController = holder
        window.isHidden = false
        searchCover = window
        // Whatever comes of the keys.
        uncoverKeys(after: 2)
    }

    /// The still off the page again, unless another has taken its place by then.
    private func uncoverKeys(after wait: TimeInterval) {
        guard let window = searchCover else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self, weak window] in
            guard let self, let window, self.searchCover === window else { return }
            self.searchCover = nil
            UIView.animate(withDuration: 0.15, animations: { window.alpha = 0 }, completion: { _ in window.isHidden = true })
        }
    }

    /// How far up the page is scrolled, as it says, in the screen's points.
    private func searchUp(_ message: Message) -> CGFloat {
        guard let up = message.number("up"), let width = message.number("pageWidth"), width > 0 else { return 0 }
        return CGFloat(up / width) * view.bounds.width
    }

    /// The page's term, for the keys' field, or for the next one with the keys being built again.
    private func setSearchText(_ text: String) {
        searchNextText = text
        searchScreen?.setText(text)
    }

    /**
     * The keys again, in the space `searchFrame` now gives, with what was typed, and the remote with whatever had it.
     * A moment after the old ones went: built in the same turn, they were drawn and took focus but typed nothing.
     */
    private func rebuildSearchScreen(replacing layout: SearchScreen.Layout? = nil) {
        guard let searchScreen, searchMessage != nil else { return }
        searchRebuilds += 1
        searchReplaced = layout
        searchNextText = searchScreen.text
        let veiled = searchScreen.keysVeiled
        closeSearchScreen(keepEditing: true)
        searchTurn += 1
        reopenSearchScreen(turn: searchTurn, veiled: veiled, after: 0.05)
    }

    private func reopenSearchScreen(turn: Int, veiled: Bool, after wait: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self, self.searchTurn == turn, self.searchScreen == nil, let message = self.searchMessage else { return }
            // Something else is being typed.
            guard self.presentedViewController == nil, !self.pageTypes else {
                return self.reopenSearchScreen(turn: turn, veiled: veiled, after: 0.25)
            }
            // Not seen until the page has the remote back (`searchLaidOut`), as what has it may lie over them.
            self.openSearchScreen(message, text: self.searchNextText, veiled: veiled || self.searchOwner != nil)
        }
    }

    /// The renderer's own full-screen keyboard types into a field in its view.
    private var pageTypes: Bool {
        page?.view.subviews.contains { $0 is UITextField && $0.isFirstResponder } == true
    }

    /// Another field than the keys' starts or stops being typed in, over the Search page (`SearchScreen.stepAside`).
    private func watchFields() {
        guard searchFieldWatches.isEmpty else { return }
        for name in [UITextField.textDidBeginEditingNotification, UITextField.textDidEndEditingNotification] {
            let began = name == UITextField.textDidBeginEditingNotification
            searchFieldWatches.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) {
                [weak self] note in
                MainActor.assumeIsolated {
                    guard let self, let screen = self.searchScreen, let field = note.object as? UITextField,
                          !screen.owns(field), !String(describing: type(of: field)).contains("Search") else { return }
                    if began { return screen.stepAside() }
                    guard screen.isAside else { return }
                    self.searchRebuilds = 0
                    self.rebuildSearchScreen()
                }
            })
        }
    }

    private func openSearchScreen(_ message: Message, text: String, veiled: Bool) {
        guard presentedViewController == nil, let page else { return }
        input.interrupt()
        releasePagePresses()
        searchMessage = message
        searchGridInset = KeyboardMemory.gridInset(rtl: searchPlace.rtl)
        let screen = SearchScreen(
            text: text,
            prompt: message.text("label") ?? "",
            onChange: { [weak self] text in
                guard let self else { return }
                self.callTV("input(\(self.jsString(text)))")
            }
        )
        screen.submitted = { [weak self] in self?.callTV("submitSearch()") }
        // After the screen's own turn, as it may be closed and built again for it.
        screen.layout = { [weak self, weak screen] layout in
            DispatchQueue.main.async {
                guard let self, let screen, self.searchScreen === screen else { return }
                self.searchLaidOut(layout)
            }
        }
        SearchScreen.showHosts()
        screen.unseen {
            addChild(screen.controller)
            view.insertSubview(screen.controller.view, aboveSubview: page.view)
            // In the page's view tree by now, which tells tvOS's keyboard views from the page's.
            if veiled { screen.veilKeys() }
            screen.controller.didMove(toParent: self)
            searchScreen = screen
            searchKeysActive = true
            searchKeyStep += 1
            searchKeyHeld = nil
            placeSearchScreen()
            restoreSafeArea()
            setNeedsFocusUpdate()
            updateFocusIfNeeded()
        }
        watchKeysFocus()
        watchFields()
    }

    /// The moves between the keys, and those that found nowhere to go (`awaitEdge`, `keysBlocked`).
    private func watchKeysFocus() {
        guard searchFocusWatches.isEmpty else { return }
        func watch(_ name: Notification.Name, _ then: @escaping @MainActor (MainViewController, UIFocusHeading) -> Void) {
            searchFocusWatches.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) {
                [weak self] note in
                MainActor.assumeIsolated {
                    guard let self, let context = note.userInfo?[UIFocusSystem.focusUpdateContextUserInfoKey]
                        as? UIFocusUpdateContext, !context.focusHeading.isEmpty else { return }
                    then(self, context.focusHeading)
                }
            })
        }
        watch(UIFocusSystem.didUpdateNotification) { controller, _ in
            controller.searchKeyStep += 1
            controller.searchKeyMoved = Date()
            if controller.searchGrid, controller.searchKeysActive { KeyboardMemory.gridReportsMoves = true }
        }
        watch(UIFocusSystem.movementDidFailNotification) { controller, heading in controller.keysBlocked(heading) }
    }

    /**
     * The page has the remote: its results or its top bar, where the keys stay, or what lies over them, its sidebar or a
     * menu (`covered`), where they fade out of its way. The linear keys go where the page is scrolled to (`up`).
     */
    private func searchToPage(covered: Bool, up: CGFloat) {
        searchOwner = (covered, up)
        uncoverKeys(after: SearchScreen.unveilWait)
        guard let searchScreen else { return }
        searchScreen.setKeys(shown: !covered, up: up, animated: up == searchScreen.keysUp)
        guard searchKeysActive else { return }
        searchKeysActive = false
        // In the renderer's view, so that what's asked of the page's focus (`pageHasRemote`) holds for it, and its presses
        // go the page's way.
        if let page, searchHold.superview !== page.view {
            searchHold.frame = page.view.bounds
            searchHold.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            page.view.addSubview(searchHold)
        }
        searchHold.holds = true
        keysPlayPause?.invalidate()
        keysPlayPause = nil
        focusPage()
    }

    /// Focus onto the keys, if they have the remote and it isn't there yet: tvOS takes it there only once its keyboard
    /// has settled, a moment after it's drawn, so it's asked again until then.
    private func focusKeys(tries: Int = 0) {
        guard let searchScreen, searchKeysActive, presentedViewController == nil else { return }
        let system = UIFocusSystem.focusSystem(for: view)
        let focused = system?.focusedItem.map { String(describing: type(of: $0)) } ?? "nothing"
        guard !focused.contains("Keyboard") else { return }
        // Not getting there by itself: the keys' field starts editing, as a press onto them has it do.
        searchScreen.unseen {
            if tries == 8 { searchScreen.startEditing() }
            // Asked of this screen, which has the page's focus in it: tvOS ignores it of the keys, which don't.
            setNeedsFocusUpdate()
            updateFocusIfNeeded()
        }
        let now = system?.focusedItem.map { String(describing: type(of: $0)) } ?? "nothing"
        if now.contains("Keyboard") || tries == 20 {
            NSLog("[search] focus was on %@, now on %@ after %d tries", focused, now, tries + 1)
        }
        guard !now.contains("Keyboard"), tries < 20 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self, weak searchScreen] in
            guard let self, let searchScreen, self.searchScreen === searchScreen else { return }
            self.focusKeys(tries: tries + 1)
        }
    }

    /// Back to the keys from the page.
    private func searchToKeys() {
        searchOwner = nil
        uncoverKeys(after: SearchScreen.unveilWait)
        guard let searchScreen else { return }
        // Before focus goes to them, as they may be off the screen; the page scrolls to its top alongside.
        searchScreen.setKeys(shown: true, up: 0)
        guard !searchKeysActive else { return }
        searchKeysActive = true
        searchHold.holds = false
        searchKeyStep += 1
        searchKeyHeld = nil
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
    }

    /**
     * tvOS laid the keyboard out, and the page makes room for it: below the linear keys, beside the grid's, in its own
     * units, which it works out from the screen's width in points. Drawn as the other one than the space was for, or the
     * grid's away from where they should start, the keys are built again; both are remembered for the next visit, so
     * that comes once.
     */
    private func searchLaidOut(_ layout: SearchScreen.Layout) {
        let bounds = view.bounds
        // Only so often, whatever tvOS does; and not under the page's remote.
        let again = searchRebuilds < 2 && searchKeysActive
        NSLog("[search] %@ in %@, built for the %@ keyboard, %d again", String(describing: layout),
              String(describing: searchScreen?.controller.view.frame ?? .zero), searchGrid ? "grid" : "linear", searchRebuilds)
        if let old = searchReplaced, old == layout {
            // Built again, and tvOS has yet to put its keyboard there: this is where it was. Looked at once more, should
            // it stay.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self, weak screen = searchScreen] in
                guard let self, let screen, self.searchScreen === screen, self.searchReplaced == old else { return }
                self.searchReplaced = nil
                self.searchLaidOut(layout)
            }
            return
        }
        searchReplaced = nil
        switch layout {
        case let .linear(bottom):
            KeyboardMemory.grid = false
            if searchGrid {
                searchGrid = false
                if again { return rebuildSearchScreen(replacing: layout) }
            }
            focusKeys()
            callTV("searchKeys({layout:'linear',bottom:\(Int(bottom)),width:\(Int(bounds.width))})")
            remoteBack()
        case let .grid(keys):
            KeyboardMemory.grid = true
            guard searchGrid else {
                searchGrid = true
                if again { return rebuildSearchScreen(replacing: layout) }
                return giveUpKeys()
            }
            let frame = searchFrame()
            let start = searchPlace.rtl ? bounds.width - keys.maxX : keys.minX
            let off = start - searchGridStart
            KeyboardMemory.setGridInset(searchPlace.rtl ? frame.maxX - keys.maxX : keys.minX - frame.minX, rtl: searchPlace.rtl)
            if abs(off) > 12, again { return rebuildSearchScreen(replacing: layout) }
            // No room left for the results beside keys this far in.
            searchGridAtRight = keys.midX > bounds.midX
            let edge = searchGridAtRight ? keys.minX : keys.maxX
            guard (searchGridAtRight ? edge : bounds.width - edge) > bounds.width / 3 else { return giveUpKeys() }
            // tvOS had no keyboard yet to give focus to as the keys were asked for, and then waited for a press.
            focusKeys()
            callTV("searchKeys({layout:'grid',side:'\(searchGridAtRight ? "right" : "left")',edge:\(Int(edge)),"
                + "width:\(Int(bounds.width))})")
            remoteBack()
        }
    }

    /// The keys were built again while the page had the remote: drawn now, which takes tvOS's focus, they give it back.
    private func remoteBack() {
        guard searchKeysActive, let owner = searchOwner else { return unveilSoon() }
        searchToPage(covered: owner.covered, up: owner.up)
    }

    /// Back from a title whose result has gone, the page may have nothing to give the remote to: the keys then keep it, seen.
    private func unveilSoon() {
        guard let screen = searchScreen, screen.keysVeiled else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self, weak screen] in
            guard let self, let screen, self.searchScreen === screen, self.searchKeysActive, screen.keysVeiled,
                  let message = self.searchMessage, self.searchUp(message) == 0 else { return }
            screen.setKeys(shown: true, up: 0)
            self.uncoverKeys(after: 0)
        }
    }

    /// The keys can't be fitted to the page: its own field until Search is left, which opens the renderer's keyboard on OK.
    private func giveUpKeys() {
        closeSearchScreen()
        callTV("searchKeysGone()")
    }

    /// The Search page went, or the page itself: the keys with it, and the remote back to the page.
    private func closeSearchScreen(keepEditing: Bool = false) {
        if !keepEditing {
            // Nor built again, should they be about to be.
            searchTurn += 1
            searchMessage = nil
            searchOwner = nil
            uncoverKeys(after: 0)
        }
        guard let screen = searchScreen else { return }
        searchScreen = nil
        searchHold.holds = false
        searchKeysActive = true
        keysPlayPause?.invalidate()
        keysPlayPause = nil
        for watch in searchFocusWatches { NotificationCenter.default.removeObserver(watch) }
        searchFocusWatches = []
        searchKeyHeld = nil
        screen.close()
        screen.controller.willMove(toParent: nil)
        screen.controller.view.removeFromSuperview()
        screen.controller.removeFromParent()
        focusPage()
        keepPageFocus()
        #if DEBUG
        logFocus()
        #endif
    }

    /**
     * The remote works in the page only while tvOS's focus is in its view (`pageHasRemote`). After the keys went, tvOS is
     * asked for it by name should it have ended up on nothing, as `setNeedsFocusUpdate` does nothing from there.
     */
    private func keepPageFocus(tries: Int = 0) {
        guard searchScreen == nil, presentedViewController == nil, let page, page.started else { return }
        let system = UIFocusSystem.focusSystem(for: view)
        if let system, system.focusedItem == nil {
            NSLog("[search] focus was on nothing after the keys went: asked for the page, %d", tries)
            system.requestFocusUpdate(to: page.view)
            system.updateFocusIfNeeded()
        }
        guard tries < 20 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in self?.keepPageFocus(tries: tries + 1) }
    }

    #if DEBUG
    /// Where tvOS's focus is after the keys went, for the simulator walk.
    private func logFocus() {
        for wait in [0, 0.5, 2, 4, 7] {
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
                guard let self else { return }
                let focused = UIFocusSystem.focusSystem(for: self.view)?.focusedItem
                NSLog("[search] %.1f s after the keys went, focus is on %@, the page %@ the remote", wait,
                      focused.map { String(describing: type(of: $0)) } ?? "nothing", self.pageHasRemote ? "has" : "hasn't")
            }
        }
    }
    #endif

    /// `rgb(r, g, b)` or `#rrggbb`, as the page gives a colour, or nil (as for `transparent`).
    static func pageColor(_ text: String) -> UIColor? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("#"), trimmed.count == 7, let value = UInt32(trimmed.dropFirst(), radix: 16) {
            return UIColor(red: CGFloat((value >> 16) & 0xff) / 255, green: CGFloat((value >> 8) & 0xff) / 255,
                           blue: CGFloat(value & 0xff) / 255, alpha: 1)
        }
        guard trimmed.hasPrefix("rgb"), let open = trimmed.firstIndex(of: "("),
              let close = trimmed.lastIndex(of: ")"), open < close else { return nil }
        let parts = trimmed[trimmed.index(after: open)..<close]
            .split(whereSeparator: { $0 == "," || $0 == " " || $0 == "/" })
            .compactMap { Double($0) }
        guard parts.count >= 3, parts.prefix(3).allSatisfy({ $0 >= 0 && $0 <= 255 }) else { return nil }
        // A see-through colour (`rgba(…, 0)`) is none.
        if parts.count >= 4, parts[3] <= 0 { return nil }
        return UIColor(red: parts[0] / 255, green: parts[1] / 255, blue: parts[2] / 255, alpha: 1)
    }

    /**
     * A searchable list's field (a picker's search box): tvOS's full-screen keyboard, typing into the field as it goes,
     * as the renderer's own keyboard can't be opened from the page there (RendererBridge, `tvos-keyboard`).
     */
    private func showListKeyboard(_ message: Message) {
        guard presentedViewController == nil else { return }
        let field = FieldKeyboard(
            text: message.text("value") ?? "",
            prompt: message.text("label") ?? "",
            keyboardType: .default,
            secure: false,
            onChange: { [weak self] text in
                guard let self else { return }
                self.callTV("input(\(self.jsString(text)))")
            },
            onClose: { [weak self] _ in
                self?.callTV("done()")
                self?.focusPage()
            }
        )
        present(field, animated: true)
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
        CustomCSS.settled()
        // The presses down now end unseen.
        input.interrupt()
        input.forgetPresses()
        releasePagePresses()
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

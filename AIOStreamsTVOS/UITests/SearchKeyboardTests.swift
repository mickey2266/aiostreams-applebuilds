import XCTest

/**
 * Walks the Search page's keyboard in Apple's tvOS simulator with the remote's buttons, for each of tvOS's keyboards and
 * each of the page's navigations, and leaves a picture of every step in $SHOTS (.github/workflows/search-simulator.yml).
 * It's looked at rather than passed: the pictures and the app's `[search]` log say what tvOS really does, which nothing
 * else here can. A swipe isn't a button, so those are for a real Apple TV.
 */
final class SearchKeyboardTests: XCTestCase {
    private let remote = XCUIRemote.shared
    private let shots = ProcessInfo.processInfo.environment["SHOTS"] ?? "/tmp/shots"
    private var scenario = ""
    private var step = 0

    override func setUp() {
        continueAfterFailure = true
        try? FileManager.default.createDirectory(atPath: shots, withIntermediateDirectories: true)
    }

    // MARK: tvOS's keyboard, Settings › General › Keyboard Layout

    func testSetLinear() { setKeyboard("Linear") }
    func testSetGrid() { setKeyboard("Grid") }

    private func setKeyboard(_ layout: String) {
        scenario = "settings-\(layout.lowercased())"
        let settings = XCUIApplication(bundleIdentifier: "com.apple.TVSettings")
        settings.launch()
        sleep(4)
        guard focus("General", in: settings) else { return dump(settings) }
        press(.select, "general", wait: 2)
        guard focus("Keyboard Layout", in: settings) else { return dump(settings) }
        press(.select, "keyboard-layout", wait: 2)
        // On the one chosen now, among Auto, Linear and Grid.
        press(.up, "to-the-first", 3)
        guard focus(layout, in: settings) else { return dump(settings) }
        press(.select, layout.lowercased(), wait: 2)
        note("keyboard layout: \(focusedLabel(in: settings))")
        remote.press(.home)
        sleep(1)
    }

    private func focusedLabel(in app: XCUIApplication) -> String {
        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        guard focused.exists else { return "" }
        let texts = focused.staticTexts.allElementsBoundByIndex.map(\.label)
        return ([focused.label, focused.value as? String ?? ""] + texts).joined(separator: " | ")
    }

    private func focus(_ name: String, in app: XCUIApplication) -> Bool {
        for _ in 0..<30 {
            let label = focusedLabel(in: app)
            if label.contains(name) { return true }
            remote.press(.down)
            usleep(400_000)
        }
        note("no \(name) in Settings")
        shot("no-\(name)")
        return false
    }

    // MARK: The Search page

    func testLinearSidebar() { linear(topBar: false) }
    func testLinearTopBar() { linear(topBar: true) }
    func testGridSidebar() { grid(topBar: false) }
    func testGridTopBar() { grid(topBar: true) }
    func testLinearPlaylists() { playlists(keyboard: "linear", topBar: false) }
    func testGridPlaylists() { playlists(keyboard: "grid", topBar: true) }

    /// Back from a title on the first row, and on the next, for a recording of the keys as they come (`back-video` steps).
    func testLinearBack() {
        openSearch(keyboard: "linear", topBar: true)
        scenario = "linear-back"
        press(.down, "to-pills", wait: 0.8)
        // Its results have the remote, on their first row.
        press(.select, "recent-search", wait: 4)
        for row in ["first", "second"] {
            if row == "second" { press(.down, "to-second-row", wait: 1) }
            press(.select, "title-\(row)", wait: 5)
            note("back-video \(row)")
            remote.press(.menu)
            sleep(5)
        }
        // From the second row to the page's top, where the keys are.
        press(.up, "after-second-up", wait: 3)
        press(.up, "after-second-keys", wait: 3)
        press(.down, "after-second-results", wait: 3)
        // Straight down after coming back to the first row, and straight up after coming back to the second.
        press(.select, "title-third", wait: 5)
        note("back-video quick down")
        remote.press(.menu)
        usleep(600_000)
        press(.down, "quick-down", wait: 2)
        press(.up, "quick-down-up", wait: 3)
        press(.down, "quick-second", wait: 1)
        press(.select, "title-fourth", wait: 5)
        note("back-video quick up")
        remote.press(.menu)
        usleep(600_000)
        press(.up, "quick-up", wait: 3)
        // From the keys to the second row without a stop.
        press(.up, "quick-keys", wait: 3)
        remote.press(.down)
        press(.down, "quick-through", wait: 2)
        press(.up, "quick-through-up", wait: 3)
    }

    /// What opens over Search: a new playlist's name, typed on tvOS's full-screen keyboard, from a result's menu, and the
    /// Playlists panel, from the sidebar or the bar's account menu.
    private func playlists(keyboard: String, topBar: Bool) {
        openSearch(keyboard: keyboard, topBar: topBar)
        scenario += "-playlists"
        let grid = keyboard == "grid"
        let toResults: XCUIRemote.Button = grid ? .right : .down
        if grid {
            // The first letter on keys just built again for the grid.
            press(.down, "to-letters", 2)
            press(.select, "type-first", wait: 4)
            press(toResults, "to-results", 6, wait: 0.8)
            press(.down, "to-row", wait: 1.2)
        } else {
            // A recent search, which leads to its results.
            press(toResults, "to-pills", wait: 0.8)
            press(.select, "recent-search", wait: 4)
        }
        openMenu()
        // Play, Play right away, Add to playlist: with none yet, on the name of a new one.
        press(.down, "menu-down", 2)
        press(.select, "add-to-playlist", wait: 2)
        press(.select, "name-keyboard", wait: 0.5)
        sleep(2)
        shot("name-keyboard-later")
        press(.menu, "name-keyboard-closed", wait: 2)
        press(.select, "name-keyboard-again", wait: 2)
        press(.right, "name-along")
        press(.select, "name-type", 2)
        // Down to its Done key, which makes the playlist.
        press(.down, "name-to-done", 8)
        press(.select, "name-done", wait: 3)
        press(.select, "added", wait: 3)
        press(.right, "results-still-move", wait: 1)
        // Back to the keys, and to Playlists.
        press(.menu, "back-to-keys", wait: 1.5)
        press(.select, "type", wait: 3)
        press(topBar ? .up : .left, "to-navigation", grid ? 6 : 1, wait: 0.8)
        press(topBar ? .right : .down, "to-entry", topBar ? 5 : 4)
        press(.select, "entry", wait: 2)
        if topBar { press(.select, "playlists", wait: 2) }
        press(.select, "new-keyboard", wait: 2)
        press(.menu, "new-keyboard-closed", wait: 2)
        press(.menu, "playlists-closed", wait: 1)
        sleep(2)
        shot("playlists-closed-later")
        press(.right, "right", wait: 1)
        press(.menu, "to-the-keys", wait: 1.5)
        press(.right, "keys-still-move", 2)
        press(.select, "type", wait: 3)
    }

    private func openMenu() {
        note("press menu-held")
        remote.press(.select, forDuration: 1.2)
        usleep(1_200_000)
        shot("menu-open")
    }

    private func linear(topBar: Bool) {
        openSearch(keyboard: "linear", topBar: topBar)
        press(.right, "along", 3)
        press(.left, "back-along", 3)
        press(.right, "one-along")
        press(.left, "and-back")
        if topBar {
            press(.up, "up-to-tabs")
            press(.down, "down-to-keys")
        } else {
            press(.left, "left-to-sidebar", wait: 1)
            press(.right, "right-to-keys", wait: 1)
        }
        press(.down, "down-to-pills", wait: 1)
        press(.right, "along-pills", 2)
        press(.up, "up-to-keys", wait: 1)
        // Past 123 and SPACE.
        press(.right, "to-letters", 3)
        type()
        press(.down, "down-to-results", wait: 1)
        press(.down, "down-again", wait: 1.2)
        menu()
        press(.down, "down-further", wait: 1.2)
        title()
        press(.up, "up", 4, wait: 1)
        press(.down, "down-once-more", 3, wait: 1)
        press(.menu, "back-to-keys", wait: 1.5)
        press(.right, "keys-still-move", 2)
        press(.menu, "back-from-keys", wait: 1.5)
    }

    private func grid(topBar: Bool) {
        openSearch(keyboard: "grid", topBar: topBar)
        press(.right, "along", 2)
        press(.down, "down-the-keys", 2)
        press(.right, "right-off-the-keys", 7, wait: 0.8)
        press(.left, "left-to-keys", wait: 1)
        press(.left, "left-off-the-keys", 8, wait: 0.8)
        if !topBar { press(.right, "right-to-keys", wait: 1) }
        press(.up, "up-off-the-keys", 8, wait: 0.8)
        // From the row that switches to numbers, or the tabs.
        if topBar { press(.down, "down-to-keys", wait: 1) }
        press(.down, "to-letters", 2)
        type()
        press(.right, "right-to-results", 8, wait: 0.8)
        press(.down, "down-to-row", wait: 1)
        menu()
        press(.down, "down-in-results", wait: 1)
        title()
        press(.menu, "back-to-keys", wait: 1.5)
        press(.down, "keys-still-move", 2)
        press(.menu, "back-from-keys", wait: 1.5)
    }

    /// OK held on a result: its menu, which Back closes.
    private func menu() {
        note("press menu-held")
        remote.press(.select, forDuration: 1.2)
        usleep(1_200_000)
        shot("menu-open")
        press(.down, "menu-down")
        press(.menu, "menu-closed", wait: 1)
    }

    /// A result's own page, and Back from it to the result.
    private func title() {
        press(.select, "title-page", wait: 3)
        // Long enough for tvOS's focus to have settled, and for losing it to show.
        sleep(6)
        shot("title-later")
        press(.right, "title-right", 2)
        press(.down, "title-down", wait: 1)
        press(.up, "title-up", wait: 1)
        press(.menu, "back-from-title", wait: 4)
    }

    private func type() {
        // Long enough to need the field's whole row.
        press(.select, "type", 7)
        press(.right, "next-key")
        press(.select, "type", wait: 4)
    }

    private func openSearch(keyboard: String, topBar: Bool) {
        scenario = "\(keyboard)-\(topBar ? "topbar" : "sidebar")"
        let app = XCUIApplication()
        app.launchArguments = ["-aiostreams.webStorageByOrigin", storage(topBar: topBar)]
        app.launch()
        sleep(12)
        shot("home")
        // Home, Discover, Search, in the sidebar or along the bar.
        if topBar {
            press(.right, "tabs", 2)
        } else {
            press(.left, "sidebar", wait: 1)
            press(.down, "sidebar", 2)
        }
        press(.select, "search", wait: 1)
        sleep(5)
        shot("search")
        dump(app)
    }

    /**
     * The page's saved data, signed in to the stand-in server (UITests/mock-server.py): handed to the app as an earlier
     * version's copy of it (StorageHandover), which goes over what the page has, as an old-style property list.
     */
    private func storage(topBar: Bool) -> String {
        let base = "http://127.0.0.1:8123/api"
        let values = [
            "aiostreams-web-servers": #"[{"base":"\#(base)","name":"Test","logo":null,"lastUsed":1}]"#,
            "aiostreams-web-server": #""\#(base)""#,
            "jellyfin_credentials": #"{"Servers":[{"Id":"srv","ManualAddress":"\#(base)","AccessToken":"t","UserId":"u1","DateLastAccessed":1,"LastConnectionMode":2}]}"#,
            "aiostreams-web-interface-tv-navigation": topBar ? #""top""# : #""rail""#,
            "aiostreams-web-search-history:u1": #"["alien","dune","heat","blade runner 2049","the lord of the rings"]"#,
            "aiostreams-web-app-update-notice": "false",
        ]
        func quoted(_ text: String) -> String {
            "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }
        return "{\"seed\" = {" + values.map { "\(quoted($0.key)) = \(quoted($0.value));" }.joined(separator: " ") + "};}"
    }

    // MARK: Steps

    private func press(_ button: XCUIRemote.Button, _ name: String, _ times: Int = 1, wait: Double = 0.6) {
        for _ in 0..<times {
            note("press \(name)")
            remote.press(button)
            usleep(UInt32(wait * 1_000_000))
            shot(name)
        }
    }

    private func shot(_ name: String) {
        step += 1
        let file = "\(shots)/\(scenario)-\(String(format: "%02d", step))-\(name).png"
        do {
            try XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: file))
        } catch {
            NSLog("[walk] %@: %@", file, error.localizedDescription)
        }
    }

    private func dump(_ app: XCUIApplication) {
        try? app.debugDescription.write(toFile: "\(shots)/\(scenario)-\(step)-tree.txt", atomically: true, encoding: .utf8)
    }

    private func note(_ text: String) { NSLog("[walk] %@ %d %@", scenario, step + 1, text) }
}

import Foundation

/**
 * Whether the page starts with custom CSS off: every theme, community CSS item and the server's CSS, by the web app's
 * own `?safe`. The renderer shows one page a launch and runs in the app's process, so this is kept for the next launch:
 * a theme that hides the page is turned off from the app menu, and one that ends the app as the page starts is turned
 * off by the launch after. It stays off until the app menu turns it back on, or the app's data is reset.
 */
enum CustomCSS {
    private static let offKey = "css.off", startingKey = "css.pageStarting"
    /// How long a page must have run, once it has the bridge, to count as started: its first screens drawn, theme and all.
    static let settles: TimeInterval = 20

    static var off: Bool {
        get { UserDefaults.standard.bool(forKey: offKey) }
        set { UserDefaults.standard.set(newValue, forKey: offKey) }
    }

    /// Before the page starts. True when the last launch ended as its page started, with custom CSS on: it's off from now.
    static func begin() -> Bool {
        let ended = UserDefaults.standard.bool(forKey: startingKey) && !off
        if ended { off = true }
        UserDefaults.standard.set(true, forKey: startingKey)
        // Written now, as a page that ends the app gives no later chance.
        UserDefaults.standard.synchronize()
        return ended
    }

    /// The page has started, or the user left the app first: this launch's end says nothing of the theme.
    static func settled() {
        UserDefaults.standard.set(false, forKey: startingKey)
    }
}

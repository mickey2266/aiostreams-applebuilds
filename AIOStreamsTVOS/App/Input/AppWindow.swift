import UIKit

/// Sees the remote's presses before tvOS routes them (`AppWindow`).
@MainActor
protocol PressWatcher: AnyObject {
    /// Every press, as it comes, whoever it then goes to.
    func noticed(_ press: UIPress)
    /// Whether the app takes the press instead of tvOS, as Menu over the Search page's keys.
    func claims(_ press: UIPress) -> Bool
    /// Whether the press is an arrow the page takes from the app (`RemoteInput`), and tvOS's focus never hears.
    func steers(_ press: UIPress) -> Bool
    /// The same for the clickpad's touches, a swipe's arrows.
    func steers(_ touches: Set<UITouch>) -> Bool
}

/**
 * The app's window. While the Search page's keys have the remote (`SearchScreen`), its presses go to tvOS's
 * keyboard, not past the renderer's view to MainViewController, so the window notices them first: those off
 * the keys' edges, to the results or the page's navigation (`noticed`), and Menu, which goes to the page as Back rather than to
 * the keyboard (`claims`). While the page has the remote, its arrows and swipes stop here too, for the app's own
 * handling of them (`steers`).
 */
final class AppWindow: UIWindow {
    weak var presses: PressWatcher?

    override func sendEvent(_ event: UIEvent) {
        if let watcher = presses, event.type == .presses, let all = (event as? UIPressesEvent)?.allPresses {
            for press in all { watcher.noticed(press) }
            // Each asked for every press, as both act on it.
            let taken = all.filter { press in
                let claimed = watcher.claims(press), steered = watcher.steers(press)
                return claimed || steered
            }
            if !taken.isEmpty, taken.count == all.count { return }
        }
        if let watcher = presses, event.type == .touches, let touches = event.allTouches {
            let clickpad = touches.filter { $0.type == .indirect }
            if !clickpad.isEmpty, clickpad.count == touches.count, watcher.steers(clickpad) { return }
        }
        super.sendEvent(event)
    }
}

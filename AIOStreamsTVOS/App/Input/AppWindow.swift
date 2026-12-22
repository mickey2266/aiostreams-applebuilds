import UIKit

/// Sees the remote's presses before tvOS routes them (`AppWindow`).
@MainActor
protocol PressWatcher: AnyObject {
    /// Every press, as it comes, whoever it then goes to.
    func noticed(_ press: UIPress)
    /// Whether the app takes the press instead of tvOS, as Menu over the Search page's keys.
    func claims(_ press: UIPress) -> Bool
    /// The clickpad's touches, to tell a swipe's arrows from a click's.
    func noticedTouches(_ touches: Set<UITouch>)
}

/**
 * The app's window. While the Search page's keys have the remote (`SearchScreen`), its presses go to tvOS's
 * keyboard, not past the renderer's view to MainViewController, so the window notices them first: Down off
 * the keys and Left from their first key (`noticed`), and Menu, which goes to the page as Back rather than to
 * the keyboard (`claims`). It sees the clickpad's touches too, as the renderer's arrows come the same from a
 * swipe and a click (`noticedTouches`).
 */
final class AppWindow: UIWindow {
    weak var presses: PressWatcher?

    override func sendEvent(_ event: UIEvent) {
        if let watcher = presses, event.type == .presses, let all = (event as? UIPressesEvent)?.allPresses {
            for press in all { watcher.noticed(press) }
            let claimed = all.filter { watcher.claims($0) }
            if !claimed.isEmpty, claimed.count == all.count { return }
        }
        if let watcher = presses, event.type == .touches, let touches = event.allTouches {
            let clickpad = touches.filter { $0.type == .indirect }
            if !clickpad.isEmpty { watcher.noticedTouches(clickpad) }
        }
        super.sendEvent(event)
    }
}

import TVServices
import UIKit

/**
 * The carousel Top Shelf's pictures, which the app draws itself, as NuvioTVOS draws its own: each title's
 * backdrop without its title, darkened toward the left, with the title's logo (else its name) at the same
 * place on every one. A landscape poster carries its title wherever its designer put it, often low in the
 * middle, where the home screen's app row covers it. Saved into every App Group folder under the title's
 * `carouselFileName`, where the extension finds them; until then it shows the landscape poster.
 */
enum TopShelfCarousel {
    /// The carousel fills the screen: 1920 by 1080 points, drawn at twice that for a 4K screen.
    private static let size = CGSize(width: 1920, height: 1080)
    private static let scale: CGFloat = 2
    /// The logo's place, as NuvioTVOS has it: 120 points from the left, centred a quarter of the way down,
    /// above the arrow tvOS draws at mid-height and the app row below.
    private static let left: CGFloat = 120
    private static let logoCentre: CGFloat = 0.26
    private static let logoBox = CGSize(width: 0.34, height: 0.18)

    private static var drawing: Task<Void, Never>?

    /// Draws the pictures the list's titles don't have yet, takes away those of titles no longer on it, and
    /// tells tvOS to ask the extension again when any were drawn. A newer list stops the one before.
    static func draw(_ items: [TopShelfItem]) {
        let last = drawing
        last?.cancel()
        drawing = Task.detached(priority: .utility) {
            await last?.value
            guard !Task.isCancelled else { return }
            // The list often comes as the app leaves the screen, which keeps it awake for 8 s (AppDelegate).
            let awake = await Awake()
            await awake.begin()
            await drawMissing(items)
            await awake.end()
        }
    }

    /// Keeps tvOS from suspending the app while pictures are drawn, for as long as tvOS allows.
    @MainActor
    private final class Awake {
        private var task = UIBackgroundTaskIdentifier.invalid

        func begin() {
            task = UIApplication.shared.beginBackgroundTask(withName: "top-shelf-carousel") { [weak self] in
                MainActor.assumeIsolated { self?.end() }
            }
        }

        func end() {
            guard task != .invalid else { return }
            UIApplication.shared.endBackgroundTask(task)
            task = .invalid
        }
    }

    private static func drawMissing(_ items: [TopShelfItem]) async {
        var drawn = 0
        var failed: [String] = []
        for item in items {
            guard !Task.isCancelled else { break }
            guard let name = item.carouselFileName, TopShelfStore.carouselFile(named: name) == nil,
                  let backdrop = item.backdrop else { continue }
            // The page asks for 1920 wide; the picture is drawn at twice that.
            let address = TopShelfStore.sized(backdrop, width: Int(size.width * scale))
            guard case let .image(image) = await download(address) else {
                failed.append(item.title)
                continue
            }
            var logo: UIImage?
            if let address = item.logo {
                switch await download(address) {
                case let .image(image): logo = image
                // No such logo, or not one UIKit reads: the title in type stands in for good.
                case .missing: break
                // The file is kept under the logo's name, so one drawn without it would stay that way.
                // Left for the next list or the app's next opening, with the landscape poster until then.
                case .unreachable:
                    failed.append(item.title)
                    continue
                }
            }
            guard !Task.isCancelled else { break }
            guard let data = autoreleasepool(invoking: { picture(image, logo: logo, title: item.title) }),
                  TopShelfStore.saveCarouselFile(data, named: name) else {
                failed.append(item.title)
                continue
            }
            drawn += 1
        }
        // Stopped by a newer list too, which finds these drawn and says nothing of them.
        if drawn > 0 { TVTopShelfContentProvider.topShelfContentDidChange() }
        guard !Task.isCancelled else { return }
        TopShelfStore.pruneCarouselFiles(keeping: Set(items.compactMap(\.carouselFileName)))
        if drawn > 0 || !failed.isEmpty {
            var line = "[top-shelf] carousel: \(drawn) pictures drawn"
            if !failed.isEmpty { line += ", not drawn: \(failed.joined(separator: ", "))" }
            EngineLogBook.note(line)
        }
    }

    /// Takes away every picture, once the Top Shelf is set to something else.
    static func clear() {
        let last = drawing
        last?.cancel()
        drawing = Task.detached(priority: .utility) {
            await last?.value
            guard !Task.isCancelled else { return }
            TopShelfStore.pruneCarouselFiles(keeping: [])
        }
    }

    private enum Download {
        case image(UIImage)
        /// The server answered, without a picture that can be drawn.
        case missing
        /// No answer, a stopped download or a server in trouble: worth asking again.
        case unreachable
    }

    private static func download(_ address: String) async -> Download {
        guard let url = URL(string: address) else { return .missing }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        guard let (data, response) = try? await URLSession(configuration: config).data(from: url) else { return .unreachable }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 200
        guard (200...299).contains(status) else {
            // Too slow, too many requests or trouble there passes; a refusal (403, 404) stays.
            return status == 408 || status == 429 || status >= 500 ? .unreachable : .missing
        }
        return UIImage(data: data).map(Download.image) ?? .missing
    }

    /// The backdrop filling the screen, a shade from the left edge for the logo and tvOS's own text, and the
    /// logo, else the title in large type, in the upper left.
    private static func picture(_ backdrop: UIImage, logo: UIImage?, title: String) -> Data? {
        let format = UIGraphicsImageRendererFormat.preferred()
        format.scale = scale
        format.opaque = true
        // Saved as 8-bit JPEG: standard range, not the 16-bit extended range a 4K screen would pick.
        format.preferredRange = .standard
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.black.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            backdrop.draw(in: filling(backdrop.size))

            let shade = [UIColor.black.withAlphaComponent(0.6).cgColor, UIColor.black.withAlphaComponent(0).cgColor]
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: shade as CFArray, locations: [0, 1]) {
                context.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: size.width * 0.6, y: 0), options: [])
            }

            let box = CGSize(width: size.width * logoBox.width, height: size.height * logoBox.height)
            if let logo, logo.size.width > 0, logo.size.height > 0 {
                let fit = min(box.width / logo.size.width, box.height / logo.size.height)
                let drawn = CGSize(width: logo.size.width * fit, height: logo.size.height * fit)
                logo.draw(in: CGRect(x: left, y: size.height * logoCentre - drawn.height / 2,
                                     width: drawn.width, height: drawn.height))
            } else {
                drawTitle(title, in: box)
            }
        }
        return image.jpegData(compressionQuality: 0.85)
    }

    /// The title where the logo would be: bold, white, up to two lines, with a shadow.
    private static func drawTitle(_ title: String, in box: CGSize) {
        let shadow = NSShadow()
        shadow.shadowColor = UIColor.black.withAlphaComponent(0.7)
        shadow.shadowBlurRadius = 8
        shadow.shadowOffset = CGSize(width: 0, height: 2)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        let font = UIFont.systemFont(ofSize: 76, weight: .heavy)
        let text = NSAttributedString(string: title, attributes: [
            .font: font, .foregroundColor: UIColor.white, .shadow: shadow, .paragraphStyle: paragraph,
        ])
        let limit = CGSize(width: box.width, height: ceil(font.lineHeight) * 2)
        let height = min(ceil(text.boundingRect(with: limit, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                                context: nil).height), limit.height)
        text.draw(with: CGRect(x: left, y: size.height * logoCentre - height / 2, width: box.width, height: height),
                  options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], context: nil)
    }

    /// The image scaled to cover the whole picture, centred.
    private static func filling(_ image: CGSize) -> CGRect {
        let fit = max(size.width / image.width, size.height / image.height)
        let drawn = CGSize(width: image.width * fit, height: image.height * fit)
        return CGRect(x: (size.width - drawn.width) / 2, y: (size.height - drawn.height) / 2,
                      width: drawn.width, height: drawn.height)
    }
}

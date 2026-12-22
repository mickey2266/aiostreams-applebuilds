import CoreText
import Foundation
import UIKit

/**
 * The page's font file for subtitles, on the Apple TV from a link (Settings > Subtitles > Font from a link,
 * patches/web/0178), as the iOS app keeps one from a file. The app downloads the link for the page
 * (`fetch`, `/font?u=<address>` on the app's scheme, so a host that blocks web pages doesn't matter), the
 * page checks and stores it as it does a picked file and sends it back as `subtitle-font`, base64, or
 * without data to drop it, and the app keeps it in its own storage, registered for this app alone, so the
 * overlay and libass's forced style draw in it by its family name. Kept across launches (`restore`).
 */
@MainActor
final class SubtitleFontFile {
    static let shared = SubtitleFontFile()

    /// The kept font's family name, while one is kept and registered.
    private(set) var family: String?
    /// The registered file, unregistered before it's replaced or dropped.
    private var registered: URL?

    /// The page's own limit (`font-file.ts`), so nothing larger is downloaded or written.
    nonisolated static let maxBytes = 20 * 1024 * 1024
    private static let prefix = "subtitle-font-"

    private init() {}

    /// The font for the page's style: the kept one where the page chose its font file, else nil.
    func font(for look: SubtitleLook?, size: CGFloat, bold: Bool, italic: Bool) -> UIFont? {
        guard look?.fontFile != nil, let family else { return nil }
        let base = UIFontDescriptor(fontAttributes: [.family: family])
        var traits: UIFontDescriptor.SymbolicTraits = []
        if bold { traits.insert(.traitBold) }
        if italic { traits.insert(.traitItalic) }
        let descriptor = base.withSymbolicTraits(traits) ?? base
        return UIFont(descriptor: descriptor, size: size)
    }

    /// The family libass is to look for in the forced style: the kept one where the page chose it.
    func familyName(for look: SubtitleLook?) -> String? {
        look?.fontFile != nil ? family : nil
    }

    /// Where the font is kept: a folder of the app's own in Caches, holding one file. tvOS gives an app no
    /// Application Support folder to write to, as iOS does ("there's no room to keep it"); Caches is where the
    /// app keeps everything else, and tvOS may empty it when it runs short of space, which takes the font with it.
    private var folder: URL? {
        let folder = AppFolders.caches.appendingPathComponent("SubtitleFont", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            EngineLogBook.note("[subtitles] font file: no folder in Caches: \(error.localizedDescription)")
            return nil
        }
        return folder
    }

    /// The font kept at an earlier launch, registered again: tvOS forgets an app's own fonts as it quits.
    func restore() {
        guard let folder, let file = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .first(where: { $0.lastPathComponent.hasPrefix(Self.prefix) }) else { return }
        if let name = register(file) {
            family = name
            EngineLogBook.note("[subtitles] font file: kept font \(name) registered")
        } else {
            EngineLogBook.note("[subtitles] font file: the kept font couldn't be registered; dropped")
            try? FileManager.default.removeItem(at: file)
        }
    }

    /**
     * The page's font, in place of any kept before, or none for `data` nil. Throws a message for the page
     * where it can't be kept, leaving no font kept.
     */
    func keep(name: String?, base64 data: String?) throws {
        drop()
        guard let data else {
            EngineLogBook.note("[subtitles] font file: dropped")
            return
        }
        guard let bytes = Data(base64Encoded: data, options: .ignoreUnknownCharacters), !bytes.isEmpty else {
            throw Failure("the font didn't arrive whole")
        }
        guard bytes.count <= Self.maxBytes else { throw Failure("\(name ?? "the font") is too big") }
        guard let folder else { throw Failure("there's no room to keep it") }
        // A new name each time: the system may hold on to a font file's earlier contents by its address.
        let file = folder.appendingPathComponent("\(Self.prefix)\(UUID().uuidString).\(Self.kind(of: bytes) ?? "ttf")")
        do {
            try bytes.write(to: file, options: .atomic)
        } catch {
            throw Failure("it couldn't be saved: \(error.localizedDescription)")
        }
        guard let registeredName = register(file) else {
            try? FileManager.default.removeItem(at: file)
            throw Failure("tvOS can't use \(name ?? "this font")")
        }
        family = registeredName
        EngineLogBook.note("[subtitles] font file: kept \(name ?? "?") as \(registeredName), \(bytes.count / 1024) KB")
    }

    /// Registers `file` for this app and returns its family name, or nil where tvOS can't use it.
    private func register(_ file: URL) -> String? {
        guard let descriptors = CTFontManagerCreateFontDescriptorsFromURL(file as CFURL) as? [CTFontDescriptor],
              let first = descriptors.first,
              let name = CTFontDescriptorCopyAttribute(first, kCTFontFamilyNameAttribute) as? String,
              !name.isEmpty else { return nil }
        var error: Unmanaged<CFError>?
        guard CTFontManagerRegisterFontsForURL(file as CFURL, .process, &error) else {
            EngineLogBook.note("[subtitles] font file: registering: \(error?.takeRetainedValue().localizedDescription ?? "?")")
            return nil
        }
        registered = file
        return name
    }

    /// The kept font unregistered and its file deleted, with any other left in the folder.
    private func drop() {
        if let registered { CTFontManagerUnregisterFontsForURL(registered as CFURL, .process, nil) }
        registered = nil
        family = nil
        guard let folder, let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        else { return }
        for file in files where file.lastPathComponent.hasPrefix(Self.prefix) { try? FileManager.default.removeItem(at: file) }
    }

    /// `ttf` or `otf` by the file's first bytes (TrueType's version, Apple's `true`, OpenType's `OTTO`), nil for anything else.
    nonisolated static func kind(of data: Data) -> String? {
        let head = [UInt8](data.prefix(4))
        guard head.count == 4 else { return nil }
        if head == [0x00, 0x01, 0x00, 0x00] || head == Array("true".utf8) { return "ttf" }
        if head == Array("OTTO".utf8) { return "otf" }
        return nil
    }

    /**
     * The font at `source` for the page (`/font?u=<address>`): `done` with its bytes and `ttf` or `otf`, or
     * nils where the link gives no font of at most 20 MB. Only http and https. `done` may be called on any thread.
     */
    nonisolated static func fetch(_ source: URL, done: @escaping @Sendable (Data?, String?) -> Void) {
        let scheme = source.scheme?.lowercased()
        guard scheme == "https" || scheme == "http" else {
            EngineLogBook.note("[subtitles] font file: link refused: only http and https")
            return done(nil, nil)
        }
        var request = URLRequest(url: source, timeoutInterval: 30)
        request.setValue("font/ttf, font/otf, application/octet-stream, */*", forHTTPHeaderField: "Accept")
        URLSession.shared.dataTask(with: request) { data, response, error in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let host = source.host ?? "?"
            guard let data, error == nil, (200..<300).contains(status) else {
                EngineLogBook.note("[subtitles] font file: link from \(host): \(error?.localizedDescription ?? "HTTP \(status)")")
                return done(nil, nil)
            }
            guard data.count <= Self.maxBytes else {
                EngineLogBook.note("[subtitles] font file: link from \(host): \(data.count / 1024) KB, over 20 MB")
                return done(nil, nil)
            }
            guard let kind = Self.kind(of: data) else {
                EngineLogBook.note("[subtitles] font file: link from \(host): not a .ttf or .otf font (\(response?.mimeType ?? "no type"))")
                return done(nil, nil)
            }
            EngineLogBook.note("[subtitles] font file: link from \(host): \(kind), \(data.count / 1024) KB")
            done(data, kind)
        }.resume()
    }

    struct Failure: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }
}

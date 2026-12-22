import Foundation

/**
 * The bundled web app (AIOStreams' standalone build, from scripts/fetch-web.sh), which AIOStreams'
 * renderer shows (RendererPage), reading it from this folder under `RendererBridge.address`.
 */
enum WebApp {
    static let root: URL? = Bundle.main.url(forResource: "WebBuild", withExtension: nil)

    /// The AIOStreams commit the build came from, and how many of patches/web/ it was built with.
    static let commit: String = {
        guard let root,
              let text = try? String(contentsOf: root.appendingPathComponent("aiostreams-commit.txt"), encoding: .utf8)
        else { return "unknown" }
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        let hash = String((lines.first ?? "unknown").prefix(10))
        let patched = lines.filter { $0.hasPrefix("patched:") }.count
        return patched > 0 ? "\(hash) + \(patched) patches" : hash
    }()

    /// This app's commit the build came from (scripts/fetch-web.sh), its short hash and subject,
    /// and whether the checkout had uncommitted changes then.
    static let appCommit: String = {
        guard let root,
              let text = try? String(contentsOf: root.appendingPathComponent("app-commit.txt"), encoding: .utf8)
        else { return "unknown" }
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        let commit = lines.first ?? "unknown"
        return lines.contains("changed") ? "\(commit) (with uncommitted changes)" : commit
    }()
}

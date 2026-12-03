import Foundation

/// The `seam://open?path=…&base=…&thread=…&pr=…&file=…&line=…` contract between the `seam` command,
/// notifications and the app (SPEC §13).
public struct SeamURL: Equatable, Sendable {
    public var path: String
    public var base: String?
    /// A thread to open once the worktree shows.
    public var thread: String?
    /// A pull request in the repo's list to open (SPEC §7.2.2).
    public var pullRequest: Int?
    /// An absolute path in the worktree for the diff to scroll to, at `line` on its new side.
    public var file: String?
    public var line: Int?

    public init(
        path: String, base: String? = nil, thread: String? = nil, pullRequest: Int? = nil,
        file: String? = nil, line: Int? = nil
    ) {
        self.path = path
        self.base = base
        self.thread = thread
        self.pullRequest = pullRequest
        self.file = file
        self.line = line
    }

    public init?(_ url: URL) {
        guard url.scheme == "seam", url.host() == "open",
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
            let path = items.first(where: { $0.name == "path" })?.value, !path.isEmpty
        else { return nil }
        self.path = path
        base = items.first { $0.name == "base" }?.value.flatMap { $0.isEmpty ? nil : $0 }
        thread = items.first { $0.name == "thread" }?.value.flatMap { $0.isEmpty ? nil : $0 }
        pullRequest = items.first { $0.name == "pr" }?.value.flatMap { Int($0) }
        file = items.first { $0.name == "file" }?.value.flatMap { $0.isEmpty ? nil : $0 }
        line = items.first { $0.name == "line" }?.value.flatMap { Int($0) }.flatMap {
            $0 > 0 ? $0 : nil
        }
    }

    public var url: URL? {
        var components = URLComponents()
        components.scheme = "seam"
        components.host = "open"
        components.queryItems =
            [URLQueryItem(name: "path", value: path)]
            + (base.map { [URLQueryItem(name: "base", value: $0)] } ?? [])
            + (thread.map { [URLQueryItem(name: "thread", value: $0)] } ?? [])
            + (pullRequest.map { [URLQueryItem(name: "pr", value: String($0))] } ?? [])
            + (file.map { [URLQueryItem(name: "file", value: $0)] } ?? [])
            + (line.map { [URLQueryItem(name: "line", value: String($0))] } ?? [])
        return components.url
    }
}

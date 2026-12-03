import Foundation

#if canImport(Glibc)
    import Glibc
#endif

/// What `seam [<path>[:<line>]]` opens (SPEC §13): a folder's worktree, or a file in one with an
/// optional line. Paths go through `realpath`, as git reports worktrees. A file that doesn't
/// exist may be one the review deletes, so it's kept, opened from its nearest existing folder.
public struct OpenTarget: Equatable, Sendable {
    public var folder: String
    public var file: String?
    public var line: Int?

    public enum Failure: Error, Equatable {
        case lineInFolder(String)
    }

    public init(folder: String, file: String? = nil, line: Int? = nil) {
        self.folder = folder
        self.file = file
        self.line = line
    }

    public init(_ argument: String, in current: URL) throws(Failure) {
        let whole = Self.absolute(argument, in: current)
        var target = whole
        var line: Int?
        if !FileManager.default.fileExists(atPath: whole.path),
            let colon = argument.lastIndex(of: ":"),
            let number = Int(argument[argument.index(after: colon)...]), number > 0
        {
            target = Self.absolute(String(argument[..<colon]), in: current)
            line = number
        }
        var isFolder: ObjCBool = false
        if FileManager.default.fileExists(atPath: target.path, isDirectory: &isFolder),
            isFolder.boolValue
        {
            guard line == nil else { throw .lineInFolder(argument) }
            self.init(folder: Self.real(target))
            return
        }
        var folder = target.deletingLastPathComponent()
        while !FileManager.default.fileExists(atPath: folder.path), folder.path != "/" {
            folder = folder.deletingLastPathComponent()
        }
        self.init(folder: Self.real(folder), file: Self.real(target), line: line)
    }

    private static func absolute(_ path: String, in current: URL) -> URL {
        URL(
            fileURLWithPath: path, relativeTo: URL(fileURLWithPath: current.path, isDirectory: true)
        )
        .standardizedFileURL
    }

    /// `realpath` of the nearest existing ancestor, with the missing rest appended.
    private static func real(_ url: URL) -> String {
        var existing = url
        var missing: [String] = []
        while !FileManager.default.fileExists(atPath: existing.path), existing.path != "/" {
            missing.insert(existing.lastPathComponent, at: 0)
            existing = existing.deletingLastPathComponent()
        }
        guard let resolved = realpath(existing.path, nil) else { return url.path }
        defer { free(resolved) }
        return ([String(cString: resolved)] + missing).joined(separator: "/")
            .replacingOccurrences(of: "//", with: "/")
    }
}

import SeamCore

/// Where the diff scrolls when it shows new content.
public enum DiffPosition: Equatable, Sendable {
    /// Keep the reader on the same file and line across a reload (SPEC §8.6).
    case keep
    case top
    case anchor(ScrollAnchor)
    case file(String)
    /// A line a little below the top, or its file's header when the line isn't drawn.
    case line(String, Int, isOld: Bool)
    /// A thread's card, with the lines it's on above it.
    case thread(String)
}

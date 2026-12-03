import DiffModel
import GitKit
import SeamCore

/// `seam <file>[:<line>]`: an agent points the reader at a file (SPEC §13).
extension RepoSession {
    /// Scrolls the selected worktree's diff to `path`, relative to the worktree, after lifting
    /// whatever hides it: the range, the filter, Search, Only Changes Since Viewed, a collapse.
    package func reveal(file path: String, line: Int?) async {
        guard let review = selected else { return }
        openNotice = nil
        func find() -> FileDiff? {
            review.diff?.files.first { $0.diff.newPath == path || $0.diff.oldPath == path }?.diff
        }
        if find() == nil, review.rangeSummary != nil {
            review.showEverything()
            await review.loaded()
        }
        guard let file = find() else {
            openNotice = (
                review.id,
                String(localized: "\(path) has no changes in this review.", bundle: .module)
            )
            return
        }
        let shown = file.path
        // The typed filter, not the diff's: the diff follows it only once typing pauses.
        if !FileFilter(review.fileFilter).matches(shown) { review.fileFilter = "" }
        if review.content?.review.files.contains(where: { $0.diff.path == shown }) != true {
            if review.isSearching { review.navigator = .files }
            if review.onlySinceViewed { await toggleOnlySinceViewed() }
        }
        if review.collapsed.contains(shown) { toggleCollapsed(shown) }
        let isOld = file.newPath == nil
        // Nothing the diff draws changed, so no update will come to carry the jump.
        if lastShown == diffShown(for: review) {
            if let line {
                diff.scroll(toLine: line, inFile: shown, side: isOld ? .old : .new)
            } else {
                diff.scroll(toFile: shown)
            }
        } else {
            fileJumps[review.id] =
                line.map { DiffPosition.line(shown, $0, isOld: isOld) } ?? .file(shown)
        }
    }

    package func dismissOpenNotice() {
        openNotice = nil
    }
}

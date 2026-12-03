import DiffModel
import Foundation
import ReviewTestSupport
import SeamCore
import TestSupport
import Testing

@testable import ReviewModel

/// `seam <file>[:<line>]` showing the reader a file (SPEC §13).
@MainActor @Suite(.timeLimit(.minutes(1))) struct OpenFileTests {
    @Test func openingAFileSelectsItsWorktreeAndScrollsToTheLine() async throws {
        let repo = try await FixtureRepo()
        let feature = try await repo.worktree("feature", branch: "feature", from: "origin/main")
        try await repo.commit("f.txt", "1\n2\n3\n", "f1", in: feature)
        let session = RepoSession(directory: repo.main, services: services(repo.git))
        await session.open()
        await session.settled()

        await session.handle(
            worktree: feature.path, base: nil, file: feature.path + "/f.txt", line: 2)
        await session.settled()

        let review = try #require(session.selected)
        #expect(review.id == feature.path)
        #expect(
            session.diffUpdate(for: review, after: nil)?.position == .line("f.txt", 2, isOld: false)
        )
        session.close()
    }

    @Test func openingAFileLiftsTheRangeAndFilterThatHideIt() async throws {
        let repo = try await FixtureRepo()
        let feature = try await repo.worktree("feature", branch: "feature", from: "origin/main")
        try await repo.commit("f.txt", "f\n", "f1", in: feature)
        try repo.write("u.txt", "u\n", in: feature)
        let session = RepoSession(directory: repo.main, services: services(repo.git))
        await session.open()
        session.select(feature.path)
        await session.settled()
        let review = try #require(session.selected)
        session.setScope(.uncommitted)
        review.fileFilter = "u.txt"
        await review.loaded()
        let shown = session.diffShown(for: review)
        _ = session.diffUpdate(for: review, after: nil)

        await session.handle(worktree: feature.path, base: nil, file: feature.path + "/f.txt")
        await session.settled()

        #expect(review.scope == .all)
        #expect(review.fileFilter == "")
        #expect(review.content?.review.files.map(\.diff.path) == ["f.txt", "u.txt"])
        #expect(session.diffUpdate(for: review, after: shown)?.position == .file("f.txt"))
        #expect(session.openNotice == nil)
        session.close()
    }

    @Test func aFileTheReviewDoesntChangeIsSaidInTheWindow() async throws {
        let repo = try await FixtureRepo()
        try repo.write("a.txt", "changed\n")
        let session = RepoSession(directory: repo.main, services: services(repo.git))
        await session.open()
        await session.settled()

        await session.handle(
            worktree: repo.main.path, base: nil, file: repo.main.path + "/b.txt", line: 3)

        #expect(session.openNotice?.worktree == repo.main.path)
        #expect(session.openNotice?.text == "b.txt has no changes in this review.")
        #expect(session.fileJumps.isEmpty)
        session.close()
    }
}

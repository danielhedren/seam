import Foundation
import SeamCore
import TestSupport
import Testing

@Suite(.timeLimit(.minutes(1))) struct OpenTargetTests {
    @Test func aFileWithALineOpensItsFolderAndNamesBoth() throws {
        let directory = try TemporaryDirectory()
        let root = directory.resolved.path
        try FileManager.default.createDirectory(
            at: directory.resolved.appending(path: "src"), withIntermediateDirectories: true)
        try Data("a\n".utf8).write(to: directory.resolved.appending(path: "src/a.txt"))
        // Unresolved, as the shell hands it over: /var, not /private/var.
        let here = directory.url.appending(path: "src")

        #expect(
            try OpenTarget("a.txt:12", in: here)
                == OpenTarget(folder: "\(root)/src", file: "\(root)/src/a.txt", line: 12))
        #expect(
            try OpenTarget("src/a.txt", in: directory.url)
                == OpenTarget(folder: "\(root)/src", file: "\(root)/src/a.txt"))
        #expect(try OpenTarget(".", in: here) == OpenTarget(folder: "\(root)/src"))
        #expect(throws: OpenTarget.Failure.lineInFolder("src:3")) {
            try OpenTarget("src:3", in: directory.url)
        }
    }

    @Test func aMissingFileIsKeptUnderItsNearestFolder() throws {
        let directory = try TemporaryDirectory()
        let root = directory.resolved.path

        #expect(
            try OpenTarget("gone/b.txt:4", in: directory.url)
                == OpenTarget(folder: root, file: "\(root)/gone/b.txt", line: 4))
    }

    @Test func aColonInAnExistingNameIsPartOfIt() throws {
        let directory = try TemporaryDirectory()
        let root = directory.resolved.path
        try Data().write(to: directory.resolved.appending(path: "c:5"))

        #expect(
            try OpenTarget("c:5", in: directory.url)
                == OpenTarget(folder: root, file: "\(root)/c:5"))
    }
}

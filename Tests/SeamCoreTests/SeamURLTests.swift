import Foundation
import SeamCore
import Testing

@Suite(.timeLimit(.minutes(1))) struct SeamURLTests {
    @Test func urlsRoundTripPathsAndBases() throws {
        // What the seam command builds, the app must read back, whatever the path holds.
        let request = SeamURL(
            path: "/Users/me/my repo/a&b=c#d+ü", base: "origin/feat/ü x", thread: "gh-7")
        let url = try #require(request.url)
        #expect(SeamURL(url) == request)
        #expect(SeamURL(try #require(URL(string: "seam://open?path=/r"))) == SeamURL(path: "/r"))
        #expect(SeamURL(try #require(URL(string: "seam://other?path=/r"))) == nil)
        #expect(SeamURL(try #require(URL(string: "seam://open"))) == nil)
    }

    @Test func urlsRoundTripAFileAndLine() throws {
        let request = SeamURL(path: "/r/src", file: "/r/src/a&b ü.swift", line: 42)
        #expect(SeamURL(try #require(request.url)) == request)
        let zero = try #require(URL(string: "seam://open?path=/r&file=/r/a.txt&line=0"))
        #expect(SeamURL(zero) == SeamURL(path: "/r", file: "/r/a.txt"))
    }
}

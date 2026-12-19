import Foundation
import Testing
@testable import SetRadio

/// A timed-out yt-dlp must not leave its ffmpeg behind: the whole process group is killed.
@Test func timeoutKillsGrandchildren() async throws {
    let marker = "98\(Int.random(in: 1000...9999))"
    // sh starts a background grandchild that holds stdout open, like ffmpeg under yt-dlp.
    await #expect(throws: (any Error).self) {
        _ = try await YT.runProcess("/bin/sh", ["-c", "sleep \(marker) & sleep \(marker)"], timeout: 2)
    }
    let check = Process()
    check.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
    check.arguments = ["-f", "sleep \(marker)"]
    check.standardOutput = Pipe()
    try check.run(); check.waitUntilExit()
    #expect(check.terminationStatus == 1, "a grandchild survived the timeout")
}

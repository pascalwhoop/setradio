import Foundation
import Testing
@testable import SetRadio

struct HLSTests {
    private func box(_ type: String, _ body: [UInt8]) -> [UInt8] {
        let n = UInt32(8 + body.count)
        return [UInt8(n >> 24), UInt8(n >> 16 & 0xff), UInt8(n >> 8 & 0xff), UInt8(n & 0xff)] + Array(type.utf8) + body
    }
    private func be32(_ v: UInt32) -> [UInt8] { [UInt8(v >> 24), UInt8(v >> 16 & 0xff), UInt8(v >> 8 & 0xff), UInt8(v & 0xff)] }

    @Test func playlistFromSidx() throws {
        let ftyp = box("ftyp", Array(repeating: 0, count: 8))   // 16 bytes
        let moov = box("moov", Array(repeating: 0, count: 8))   // ends at 32
        // sidx v0: version/flags, reference_ID, timescale 1000, earliest pts, first_offset 0, reserved, count 2
        // The expressions are split and typed: the compiler on CI gives up on one long `+` chain.
        var body: [UInt8] = [0, 0, 0, 0]
        let head: [[UInt8]] = [be32(1), be32(1000), be32(0), be32(0)]
        for part in head { body += part }
        body += [0, 0, 0, 2]
        let refs: [[UInt8]] = [be32(500), be32(10_000), be32(0x9000_0000), be32(300), be32(4_500), be32(0x9000_0000)]
        for part in refs { body += part }
        let sidx = box("sidx", body)                             // 8 + 24 + 24 = 56 bytes, ends at 88
        let text = try #require(HLS.playlist(head: Data(ftyp + moov + sidx), url: "https://x/v?a=1"))
        #expect(text.contains("#EXT-X-MAP:URI=\"https://x/v?a=1\",BYTERANGE=\"32@0\""))
        #expect(text.contains("#EXTINF:10.000,\n#EXT-X-BYTERANGE:500@88\n"))
        #expect(text.contains("#EXTINF:4.500,\n#EXT-X-BYTERANGE:300@588\n"))
        #expect(text.contains("#EXT-X-TARGETDURATION:10\n"))
        #expect(text.hasSuffix("#EXT-X-ENDLIST\n"))
    }

    @Test func noSidxNoPlaylist() {
        #expect(HLS.playlist(head: Data(box("ftyp", [0, 0, 0, 0]) + box("moov", [])), url: "https://x") == nil)
    }
}

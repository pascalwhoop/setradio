import AVFoundation

/// Plays a YouTube audio stream while it downloads.
///
/// YouTube serves m4a audio as fragmented MP4 (ftyp, moov, sidx, then fragments). AVPlayer can't
/// play that as a single progressive file until it has every byte, but it streams HLS fine.
/// The sidx box lists every fragment's byte range and duration, so we turn it into an HLS
/// playlist whose segments are byte ranges of the original URL. AVPlayer then fetches them itself.
enum HLS {
    /// Builds the playlist from the first bytes of the file. Nil if there is no complete sidx.
    static func playlist(head d: Data, url: String) -> String? {
        let b = [UInt8](d)
        func u32(_ i: Int) -> UInt64 { b[i..<i + 4].reduce(0) { $0 << 8 | UInt64($1) } }
        func u64(_ i: Int) -> UInt64 { u32(i) << 32 | u32(i + 4) }
        var i = 0, moovEnd = 0
        while i + 8 <= b.count {
            let size = Int(u32(i))
            let type = String(decoding: b[i + 4..<i + 8], as: UTF8.self)
            guard size >= 8 else { return nil }
            if type == "moov" { moovEnd = i + size }
            if type == "sidx" {
                guard i + size <= b.count, moovEnd > 0 else { return nil }
                var p = i + 8
                let version = b[p]; p += 8 // version + flags, reference_ID
                let timescale = Double(u32(p)); p += 4
                guard timescale > 0 else { return nil }
                let firstOffset: UInt64
                if version == 0 { firstOffset = u32(p + 4); p += 8 } else { firstOffset = u64(p + 8); p += 16 }
                let count = Int(u32(p) & 0xffff); p += 4 // reserved, reference_count
                guard count > 0, p + count * 12 <= i + size else { return nil }
                var offset = UInt64(i + size) + firstOffset
                var out = ""
                var longest = 1.0
                for _ in 0..<count {
                    let len = u32(p) & 0x7fff_ffff, dur = Double(u32(p + 4)) / timescale
                    p += 12
                    longest = max(longest, dur)
                    out += String(format: "#EXTINF:%.3f,\n", dur) + "#EXT-X-BYTERANGE:\(len)@\(offset)\n\(url)\n"
                    offset += len
                }
                return "#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-TARGETDURATION:\(Int(longest.rounded(.up)))\n"
                    + "#EXT-X-PLAYLIST-TYPE:VOD\n#EXT-X-INDEPENDENT-SEGMENTS\n"
                    + "#EXT-X-MAP:URI=\"\(url)\",BYTERANGE=\"\(moovEnd)@0\"\n" + out + "#EXT-X-ENDLIST\n"
            }
            i += size
        }
        return nil
    }

    /// Fetches the head of the stream (the sidx of a long set is tens of KB) and builds the playlist.
    /// A freshly issued googlevideo URL answers 403 for the first few seconds, so 403 is retried.
    static func playlist(for url: URL, headers: [String: String]) async throws -> String {
        var r = URLRequest(url: URL(string: url.absoluteString + "&range=0-524287")!, timeoutInterval: 20)
        for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
        var code = 0
        for _ in 0..<15 {
            let (data, resp) = try await session.data(for: r)
            code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if code < 300 {
                guard let text = playlist(head: data, url: url.absoluteString) else {
                    throw YTError.failed(0, "stream has no fragment index")
                }
                return text
            }
            guard code == 403 else { break }
            try await Task.sleep(for: .seconds(1))
        }
        throw YTError.failed(0, "stream answered HTTP \(code)")
    }

    private static let session = URLSession(configuration: .ephemeral)

    /// Hands AVPlayer the playlist under a custom scheme; the segments are plain https.
    final class Loader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
        let text: String
        init(_ text: String) { self.text = text }

        func makeAsset(headers: [String: String]) -> AVURLAsset {
            let asset = AVURLAsset(url: URL(string: "setradio-hls://stream/set.m3u8")!,
                                   options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
            asset.resourceLoader.setDelegate(self, queue: DispatchQueue(label: "setradio.hls"))
            return asset
        }

        func resourceLoader(_ loader: AVAssetResourceLoader,
                            shouldWaitForLoadingOfRequestedResource req: AVAssetResourceLoadingRequest) -> Bool {
            req.dataRequest?.respond(with: Data(text.utf8))
            req.finishLoading()
            return true
        }
    }
}

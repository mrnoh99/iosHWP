import Foundation

/// Step 2 of the HWP save fixes: the streams of an HWP 5 file are raw-deflate compressed, and their bytes are a list of
/// records (4-byte header: tag 10 bits, level 10 bits, size 12 bits; size 0xFFF = a 4-byte size follows).
/// Mirrors ieumoffice's `hwp5-wasm` (`read_stream` with decompress, `parse_records`).
struct HwpRecord: Equatable {
    let tag: Int
    let level: Int
    let start: Int   // first byte of the header
    let body: Int    // first byte of the record's data
    let end: Int     // one past the last byte
}

/// record tags the fixes look at (HWPTAG_BEGIN = 16)
enum HwpTag {
    static let paraHeader = 66
    static let paraText = 67
    static let ctrlHeader = 71
    static let listHeader = 72
    static let memoList = 93
}

enum HwpRecords {
    /// nil = the bytes are not a well-formed record list (cut short, or a record running past the end)
    static func parse(_ data: Data) -> [HwpRecord]? {
        let base = data.startIndex, n = data.count
        func u32(_ o: Int) -> UInt32 {
            UInt32(data[base + o]) | UInt32(data[base + o + 1]) << 8 | UInt32(data[base + o + 2]) << 16 | UInt32(data[base + o + 3]) << 24
        }
        var out: [HwpRecord] = []
        var at = 0
        while at < n {
            guard at + 4 <= n else { return nil }
            let start = at
            let word = u32(at)
            var size = Int(word >> 20)
            at += 4
            if size == 0xfff {
                guard at + 4 <= n else { return nil }
                size = Int(u32(at))
                at += 4
            }
            let body = at
            let end = at + size
            guard end <= n else { return nil }
            out.append(HwpRecord(tag: Int(word & 0x3ff), level: Int((word >> 10) & 0x3ff), start: start, body: body, end: end))
            at = end
        }
        return out
    }

    /// raw deflate (RFC 1951, no zlib header) — what HWP 5 uses; Apple's `.zlib` algorithm is exactly that
    static func inflate(_ raw: Data) -> Data? {
        guard !raw.isEmpty else { return Data() }
        return try? (raw as NSData).decompressed(using: .zlib) as Data
    }
}

extension CompoundFile {
    /// a body section ("/BodyText/Section0"), decompressed when the file says it is compressed
    func section(_ index: Int, compressed: Bool) -> Data? {
        guard let raw = stream("/BodyText/Section\(index)") else { return nil }
        return compressed ? HwpRecords.inflate(raw) : raw
    }
}

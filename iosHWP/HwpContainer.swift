import Foundation

/// A read-only reader of the OLE2 / Compound File container that holds an HWP 5 document (.hwp), and the checks on its
/// FileHeader (compressed, password-protected, distribution document, tracked changes).
/// Step 1 of the HWP save fixes (see HANDOFF): everything else — decompressing streams, parsing records, rewriting
/// streams — builds on this. Mirrors ieumoffice's `hwp5-wasm` (`inspect_hwp5`, `read_stream`).
struct CompoundFile {
    private let d: Data
    private let sectorSize: Int
    private let miniSize = 64
    private let cutoff: Int
    private var fat: [UInt32] = []
    private var miniFat: [UInt32] = []
    private var miniStream = Data()
    private(set) var entries: [Entry] = []

    struct Entry {
        let name: String
        let type: UInt8        // 1 storage, 2 stream, 5 root
        let left: UInt32, right: UInt32, child: UInt32
        let clsid: Data
        let state: UInt32
        let start: UInt32
        let size: Int
    }

    private static let magic: [UInt8] = [0xd0, 0xcf, 0x11, 0xe0, 0xa1, 0xb1, 0x1a, 0xe1]
    private static let maxRegular: UInt32 = 0xffff_fffa

    private func u16(_ o: Int) -> Int { Int(d[d.startIndex + o]) | Int(d[d.startIndex + o + 1]) << 8 }
    private func u32(_ o: Int) -> UInt32 {
        UInt32(d[d.startIndex + o]) | UInt32(d[d.startIndex + o + 1]) << 8 | UInt32(d[d.startIndex + o + 2]) << 16 | UInt32(d[d.startIndex + o + 3]) << 24
    }
    private func offset(_ sector: UInt32) -> Int { (Int(sector) + 1) * sectorSize }

    init?(_ data: Data) {
        guard data.count >= 512, Array(data.prefix(8)) == CompoundFile.magic else { return nil }
        d = data
        let sh = Int(data[data.startIndex + 0x1e]) | Int(data[data.startIndex + 0x1f]) << 8
        let msh = Int(data[data.startIndex + 0x20]) | Int(data[data.startIndex + 0x21]) << 8
        guard sh == 9 || sh == 12, msh == 6 else { return nil }
        sectorSize = 1 << sh
        cutoff = Int(UInt32(data[data.startIndex + 0x38]) | UInt32(data[data.startIndex + 0x39]) << 8 | UInt32(data[data.startIndex + 0x3a]) << 16 | UInt32(data[data.startIndex + 0x3b]) << 24)
        let dirStart = u32(0x30), miniFatStart = u32(0x3c), difStart = u32(0x44)
        let nDif = Int(u32(0x48))

        // the FAT: its sector list is in the header (109 slots), then in the DIFAT chain
        var fatSectors: [UInt32] = []
        for i in 0..<109 { let v = u32(0x4c + 4 * i); if v <= CompoundFile.maxRegular { fatSectors.append(v) } }
        var cur = difStart, n = 0
        let per = sectorSize / 4 - 1
        while cur <= CompoundFile.maxRegular, n < nDif {
            let o = offset(cur)
            guard o + sectorSize <= d.count else { return nil }
            for i in 0..<per { let v = u32(o + 4 * i); if v <= CompoundFile.maxRegular { fatSectors.append(v) } }
            cur = u32(o + per * 4); n += 1
        }
        for s in fatSectors {
            let o = offset(s)
            guard o + sectorSize <= d.count else { return nil }
            for i in 0..<(sectorSize / 4) { fat.append(u32(o + 4 * i)) }
        }
        guard let miniChain = chain(miniFatStart) else { return nil }
        for s in miniChain {
            let o = offset(s)
            guard o + sectorSize <= d.count else { return nil }
            for i in 0..<(sectorSize / 4) { miniFat.append(u32(o + 4 * i)) }
        }

        // the directory
        guard let dir = readChain(dirStart, size: nil) else { return nil }
        for i in 0..<(dir.count / 128) {
            let b = dir.startIndex + i * 128
            func w(_ o: Int) -> Int { Int(dir[b + o]) | Int(dir[b + o + 1]) << 8 }
            func l(_ o: Int) -> UInt32 { UInt32(dir[b + o]) | UInt32(dir[b + o + 1]) << 8 | UInt32(dir[b + o + 2]) << 16 | UInt32(dir[b + o + 3]) << 24 }
            let nameBytes = max(0, min(w(0x40), 64) - 2)
            let name = String(data: dir.subdata(in: b..<(b + nameBytes)), encoding: .utf16LittleEndian) ?? ""
            entries.append(Entry(name: name, type: dir[b + 0x42], left: l(0x44), right: l(0x48), child: l(0x4c),
                                 clsid: dir.subdata(in: (b + 0x50)..<(b + 0x60)), state: l(0x60), start: l(0x74), size: Int(l(0x78))))
        }
        guard let root = entries.first, root.type == 5, let ms = readChain(root.start, size: root.size) else { return nil }
        miniStream = ms
    }

    private func chain(_ start: UInt32) -> [UInt32]? {
        var out: [UInt32] = [], cur = start
        var seen = Set<UInt32>()
        while cur <= CompoundFile.maxRegular {
            guard Int(cur) < fat.count, seen.insert(cur).inserted else { return nil }   // a loop or a sector out of range: damaged
            out.append(cur); cur = fat[Int(cur)]
        }
        return out
    }

    private func readChain(_ start: UInt32, size: Int?) -> Data? {
        guard let c = chain(start) else { return nil }
        var out = Data()
        for s in c {
            let o = offset(s)
            guard o + sectorSize <= d.count else { return nil }
            out.append(d.subdata(in: (d.startIndex + o)..<(d.startIndex + o + sectorSize)))
        }
        if let size, size < out.count { out = out.prefix(size) }
        return out
    }

    private func readMini(_ start: UInt32, size: Int) -> Data? {
        var out = Data(), cur = start
        var seen = Set<UInt32>()
        while cur <= CompoundFile.maxRegular {
            guard Int(cur) < miniFat.count, seen.insert(cur).inserted else { return nil }
            let o = Int(cur) * miniSize
            guard o + miniSize <= miniStream.count else { return nil }
            out.append(miniStream.subdata(in: (miniStream.startIndex + o)..<(miniStream.startIndex + o + miniSize)))
            cur = miniFat[Int(cur)]
        }
        return out.prefix(size)
    }

    /// the entries directly inside `parent` (index into `entries`): the siblings form a tree, walked whole
    private func children(of parent: Int) -> [Int] {
        var out: [Int] = [], stack = [entries[parent].child], seen = Set<Int>()
        while let i32 = stack.popLast() {
            let i = Int(i32)
            guard i32 != 0xffff_ffff, i < entries.count, seen.insert(i).inserted else { continue }
            out.append(i); stack.append(entries[i].left); stack.append(entries[i].right)
        }
        return out
    }

    private func find(_ path: String) -> Int? {
        var cur = 0
        for part in path.split(separator: "/") {
            guard let next = children(of: cur).first(where: { entries[$0].name.caseInsensitiveCompare(String(part)) == .orderedSame }) else { return nil }
            cur = next
        }
        return cur
    }

    /// everything below the root, with its path ("/BodyText/Section0"), parents before children
    func walk() -> [(path: String, index: Int)] {
        var out: [(path: String, index: Int)] = []
        func rec(_ parent: Int, _ prefix: String) {
            for i in children(of: parent).sorted() {
                let p = prefix + "/" + entries[i].name
                out.append((p, i))
                if entries[i].type == 1 { rec(i, p) }
            }
        }
        rec(0, "")
        return out
    }

    /// 512-byte sectors (version 3), what every HWP 5 file uses
    var isVersion3: Bool { sectorSize == 512 }

    /// names inside a storage ("/BodyText")
    func names(in path: String) -> [String] {
        guard let i = find(path) else { return [] }
        return children(of: i).map { entries[$0].name }
    }

    /// the bytes of a stream ("/FileHeader", "/BodyText/Section0"), as stored (not decompressed)
    func stream(_ path: String) -> Data? {
        guard let i = find(path), entries[i].type == 2 else { return nil }
        let e = entries[i]
        return e.size < cutoff ? readMini(e.start, size: e.size) : readChain(e.start, size: e.size)
    }
}

/// what the FileHeader of an HWP 5 file says
struct HwpInfo {
    let compressed: Bool
    let encrypted: Bool         // password-protected
    let distribution: Bool      // 배포용 문서 (read only)
    let tracked: Bool           // tracked changes
    let sections: Int
    let hasViewText: Bool

    /// the document cannot be edited and saved by this app
    var protected: Bool { encrypted || distribution }

    /// nil = not an HWP 5 file (damaged, or another format)
    static func inspect(_ data: Data) -> HwpInfo? {
        guard let cf = CompoundFile(data), let fh = cf.stream("/FileHeader"), fh.count >= 40,
              fh.prefix(17) == Data("HWP Document File".utf8) else { return nil }
        let b = fh.startIndex
        let flags = UInt32(fh[b + 36]) | UInt32(fh[b + 37]) << 8 | UInt32(fh[b + 38]) << 16 | UInt32(fh[b + 39]) << 24
        let sections = cf.names(in: "/BodyText").filter { $0.hasPrefix("Section") }.count
        return HwpInfo(compressed: flags & 0x1 != 0, encrypted: flags & 0x2 != 0, distribution: flags & 0x4 != 0,
                       tracked: flags & 0x4000 != 0, sections: sections, hasViewText: !cf.names(in: "/ViewText").isEmpty)
    }
}

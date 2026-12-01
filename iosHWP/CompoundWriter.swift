import Foundation

/// Writes a Compound File (OLE2, version 3, 512-byte sectors) from a list of storages and streams.
/// Step 3 of the HWP save fixes: the container is rebuilt with some streams replaced (as ieumoffice's
/// `rewrite_streams` does), and always read back and compared before it is used.
enum CompoundWriter {
    struct Storage { let path: String; let clsid: Data; let state: UInt32 }
    struct Stream { let path: String; let data: Data; let state: UInt32 }

    fileprivate static let free: UInt32 = 0xffff_ffff, eoc: UInt32 = 0xffff_fffe, fatSect: UInt32 = 0xffff_fffd, difSect: UInt32 = 0xffff_fffc
    fileprivate static let noStream: UInt32 = 0xffff_ffff

    private final class Node {
        let name: String, type: UInt8
        var clsid: Data, state: UInt32
        var kids: [String: Node] = [:]
        var data = Data()
        var idx = 0, depth = 0
        var left = CompoundWriter.noStream, right = CompoundWriter.noStream, child = CompoundWriter.noStream
        var color: UInt8 = 1
        var start = CompoundWriter.eoc
        var size = 0
        init(_ name: String, _ type: UInt8, clsid: Data = Data(count: 16), state: UInt32 = 0) { self.name = name; self.type = type; self.clsid = clsid; self.state = state }
    }

    private static func le32(_ v: UInt32) -> [UInt8] { [UInt8(v & 0xff), UInt8((v >> 8) & 0xff), UInt8((v >> 16) & 0xff), UInt8(v >> 24)] }
    private static func le16(_ v: Int) -> [UInt8] { [UInt8(v & 0xff), UInt8((v >> 8) & 0xff)] }

    /// directory order of siblings: shorter name first, then the upper-cased UTF-16 code units
    private static func less(_ a: Node, _ b: Node) -> Bool {
        let ua = Array(a.name.utf16), ub = Array(b.name.utf16)
        if ua.count != ub.count { return ua.count < ub.count }
        return Array(a.name.uppercased().utf16).lexicographicallyPrecedes(Array(b.name.uppercased().utf16))
    }

    /// siblings as a balanced tree that is also a valid red-black tree (the deepest, incomplete level is red)
    private static func build(_ kids: [Node]) -> UInt32 {
        let s = kids.sorted(by: less)
        func rec(_ lo: Int, _ hi: Int, _ d: Int) -> UInt32 {
            if lo >= hi { return noStream }
            let mid = (lo + hi) / 2, n = s[mid]
            n.left = rec(lo, mid, d + 1); n.right = rec(mid + 1, hi, d + 1); n.depth = d
            return UInt32(n.idx)
        }
        let root = rec(0, s.count, 1)
        if let md = s.map({ $0.depth }).max() {
            let perfect = s.count == (1 << md) - 1
            for n in s { n.color = (!perfect && n.depth == md && md > 1) ? 0 : 1 }
        }
        return root
    }

    static func write(rootClsid: Data, rootState: UInt32, storages: [Storage], streams: [Stream]) -> Data? {
        let ss = 512, ms = 64
        let tree = Node("Root Entry", 5, clsid: rootClsid, state: rootState)
        func place(_ path: String, _ make: (String) -> Node) -> Bool {
            let parts = path.split(separator: "/").map(String.init)
            guard let last = parts.last else { return false }
            var cur = tree
            for p in parts.dropLast() {
                if let n = cur.kids[p] { guard n.type == 1 else { return false }; cur = n }
                else { let n = Node(p, 1); cur.kids[p] = n; cur = n }
            }
            cur.kids[last] = make(last)
            return true
        }
        for s in storages { guard place(s.path, { Node($0, 1, clsid: s.clsid, state: s.state) }) else { return nil } }
        for s in streams {
            guard place(s.path, { let n = Node($0, 2, state: s.state); n.data = s.data; return n }) else { return nil }
        }
        var order: [Node] = []
        func collect(_ n: Node) { n.idx = order.count; order.append(n); for k in n.kids.values.sorted(by: less) { collect(k) } }
        collect(tree)
        for n in order where n.type != 2 { n.child = build(Array(n.kids.values)) }

        var sectors: [Data] = []
        var fat: [UInt32] = []
        func addSectors(_ data: Data) -> (first: UInt32, count: Int) {
            let first = sectors.count, count = (data.count + ss - 1) / ss
            for k in 0..<count {
                var chunk = data.subdata(in: (data.startIndex + k * ss)..<min(data.endIndex, data.startIndex + (k + 1) * ss))
                if chunk.count < ss { chunk.append(Data(count: ss - chunk.count)) }
                sectors.append(chunk)
                fat.append(k < count - 1 ? UInt32(first + k + 1) : eoc)
            }
            return (UInt32(first), count)
        }

        var mini = Data(), miniFat: [UInt32] = []
        for n in order where n.type == 2 {
            n.size = n.data.count
            if n.data.isEmpty { n.start = eoc }
            else if n.data.count < 4096 {
                let first = miniFat.count, cnt = (n.data.count + ms - 1) / ms
                mini.append(n.data); mini.append(Data(count: cnt * ms - n.data.count))
                for k in 0..<cnt { miniFat.append(k < cnt - 1 ? UInt32(first + k + 1) : eoc) }
                n.start = UInt32(first)
            } else { n.start = addSectors(n.data).first }
        }
        if !mini.isEmpty { tree.start = addSectors(mini).first; tree.size = mini.count } else { tree.start = eoc; tree.size = 0 }
        var miniFatFirst = eoc, miniFatCount = 0
        if !miniFat.isEmpty {
            var mb = Data(); for v in miniFat { mb.append(contentsOf: le32(v)) }
            let padded = ((mb.count + ss - 1) / ss) * ss
            mb.append(Data(repeating: 0xff, count: padded - mb.count))
            let r = addSectors(mb); miniFatFirst = r.first; miniFatCount = r.count
        }
        var dir = Data()
        for n in order {
            var e = [UInt8](repeating: 0, count: 128)
            var nm = [UInt8](); for u in n.name.utf16 { nm.append(contentsOf: le16(Int(u))) }; nm.append(contentsOf: [0, 0])
            guard nm.count <= 64 else { return nil }
            e.replaceSubrange(0..<nm.count, with: nm)
            e.replaceSubrange(0x40..<0x42, with: le16(nm.count))
            e[0x42] = n.type; e[0x43] = n.color
            e.replaceSubrange(0x44..<0x48, with: le32(n.left)); e.replaceSubrange(0x48..<0x4c, with: le32(n.right)); e.replaceSubrange(0x4c..<0x50, with: le32(n.child))
            e.replaceSubrange(0x50..<0x60, with: [UInt8](n.clsid.prefix(16)) + [UInt8](repeating: 0, count: max(0, 16 - n.clsid.count)))
            e.replaceSubrange(0x60..<0x64, with: le32(n.state))
            e.replaceSubrange(0x74..<0x78, with: le32(n.start))
            e.replaceSubrange(0x78..<0x7c, with: le32(UInt32(truncatingIfNeeded: n.size)))   // the high half stays 0
            dir.append(contentsOf: e)
        }
        while dir.count % ss != 0 {
            var e = [UInt8](repeating: 0, count: 128)
            for o in [0x44, 0x48, 0x4c] { e.replaceSubrange(o..<(o + 4), with: le32(noStream)) }
            dir.append(contentsOf: e)
        }
        let d = addSectors(dir)

        // the FAT sectors describe themselves (and the DIFAT sectors, beyond 109 of them)
        let per = ss / 4
        var f = 0
        while true {
            let dd = f <= 109 ? 0 : (f - 109 + per - 2) / (per - 1)
            if f * per >= sectors.count + f + dd { break }
            f += 1
        }
        let difCount = f <= 109 ? 0 : (f - 109 + per - 2) / (per - 1)
        let fatFirst = sectors.count
        let fatIDs = (0..<f).map { UInt32(fatFirst + $0) }, difIDs = (0..<difCount).map { UInt32(fatFirst + f + $0) }
        fat += [UInt32](repeating: fatSect, count: f) + [UInt32](repeating: difSect, count: difCount)
        fat += [UInt32](repeating: free, count: f * per - fat.count)
        for i in 0..<f { var b = Data(); for v in fat[(i * per)..<((i + 1) * per)] { b.append(contentsOf: le32(v)) }; sectors.append(b) }
        let difEntries = Array(fatIDs.dropFirst(109))
        for j in 0..<difCount {
            var chunk = Array(difEntries[(j * (per - 1))..<min(difEntries.count, (j + 1) * (per - 1))])
            chunk += [UInt32](repeating: free, count: per - 1 - chunk.count)
            var b = Data(); for v in chunk { b.append(contentsOf: le32(v)) }
            b.append(contentsOf: le32(j + 1 < difCount ? difIDs[j + 1] : eoc))
            sectors.append(b)
        }

        var h = [UInt8](repeating: 0, count: 512)
        h.replaceSubrange(0..<8, with: [0xd0, 0xcf, 0x11, 0xe0, 0xa1, 0xb1, 0x1a, 0xe1])
        h.replaceSubrange(0x18..<0x1a, with: le16(0x3e)); h.replaceSubrange(0x1a..<0x1c, with: le16(3)); h.replaceSubrange(0x1c..<0x1e, with: le16(0xfffe))
        h.replaceSubrange(0x1e..<0x20, with: le16(9)); h.replaceSubrange(0x20..<0x22, with: le16(6))
        h.replaceSubrange(0x2c..<0x30, with: le32(UInt32(f))); h.replaceSubrange(0x30..<0x34, with: le32(d.first))
        h.replaceSubrange(0x38..<0x3c, with: le32(4096)); h.replaceSubrange(0x3c..<0x40, with: le32(miniFatFirst)); h.replaceSubrange(0x40..<0x44, with: le32(UInt32(miniFatCount)))
        h.replaceSubrange(0x44..<0x48, with: le32(difIDs.first ?? eoc)); h.replaceSubrange(0x48..<0x4c, with: le32(UInt32(difCount)))
        for i in 0..<109 { h.replaceSubrange((0x4c + 4 * i)..<(0x50 + 4 * i), with: le32(i < fatIDs.count ? fatIDs[i] : free)) }
        var out = Data(h)
        for s in sectors { out.append(s) }
        return out
    }
}

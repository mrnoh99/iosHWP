import Foundation
import CryptoKit

/// Step 3 of the HWP save fixes (ieumoffice's `tails.rs` and `fields.rs`): what the editor's engine drops or damages when it
/// writes an .hwp is put back from the file that is being overwritten. The result is read back and compared; if
/// anything is doubtful the editor's own bytes are saved unchanged — a fix never costs the person's edits.
///  · section tails: master pages and memo lists after the last body paragraph
///  · unknown fields ('%unk'): the field kind the engine overwrote
enum HwpFixes {
    private static let unknownField: UInt32 = 0x2575_6e6b   // '%unk'
    private static let fieldBegin = 3

    // MARK: section tails

    /// where the body ends, and the tail lists (each a slice of the section's bytes)
    static func tailSlices(_ data: [UInt8], _ recs: [HwpRecord]) -> (bodyEnd: Int, lists: [[UInt8]]) {
        guard let paraIdx = recs.lastIndex(where: { $0.level == 0 && $0.tag == HwpTag.paraHeader }) else { return (data.count, []) }
        // after the last body paragraph's own children (tags 67...71) come the post-body lists, at level 1
        var t = paraIdx + 1
        while t < recs.count {
            let r = recs[t]
            if r.level == 0 { break }
            if r.level == 1 && !(67...71).contains(r.tag) { break }
            t += 1
        }
        if t >= recs.count { return (data.count, []) }
        let bodyEnd = recs[t].start
        var lists: [[UInt8]] = []
        var j = t
        while j < recs.count {
            let r = recs[j]
            if (r.level == 0 || r.level == 1) && (r.tag == HwpTag.listHeader || r.tag == HwpTag.memoList) {
                let lv = r.level
                var next = j + 1
                while next < recs.count && !(recs[next].level <= lv && (recs[next].tag == HwpTag.listHeader || recs[next].tag == HwpTag.memoList)) { next += 1 }
                lists.append(Array(data[r.start..<recs[next - 1].end]))
                j = next
            } else { j += 1 }
        }
        return (bodyEnd, lists)
    }

    // MARK: what is kept from the original

    struct Baseline {
        var sections = 0
        var tails: [Int: [[UInt8]]] = [:]
        var fieldKinds: [String: UInt32] = [:]
        var isEmpty: Bool { tails.isEmpty && fieldKinds.isEmpty }
    }

    static func baseline(of original: Data) -> Baseline? {
        guard let info = HwpInfo.inspect(original), !info.protected, let cf = CompoundFile(original) else { return nil }
        var b = Baseline(); b.sections = info.sections
        for n in 0..<info.sections {
            guard let data = cf.section(n, compressed: info.compressed), let recs = HwpRecords.parse(data) else { return nil }
            let bytes = [UInt8](data)
            let lists = tailSlices(bytes, recs).lists
            if !lists.isEmpty { b.tails[n] = lists }
            for f in unknownFields(bytes, recs) where f.kind != unknownField { b.fieldKinds[f.digest] = f.kind }
        }
        return b
    }

    // MARK: unknown fields

    private struct FieldSpot { let at: Int; let kind: UInt32; let digest: String }

    private static func isLongChar(_ u: Int) -> Bool { (1...9).contains(u) || u == 11 || u == 12 || (14...23).contains(u) }
    private static func isExtendedChar(_ u: Int) -> Bool { (1...3).contains(u) || u == 11 || u == 12 || (14...18).contains(u) || (21...23).contains(u) }

    private static func u16(_ d: [UInt8], _ o: Int) -> Int { Int(d[o]) | Int(d[o + 1]) << 8 }
    private static func u32(_ d: [UInt8], _ o: Int) -> UInt32 { UInt32(d[o]) | UInt32(d[o + 1]) << 8 | UInt32(d[o + 2]) << 16 | UInt32(d[o + 3]) << 24 }

    private static func unknownFields(_ data: [UInt8], _ recs: [HwpRecord]) -> [FieldSpot] {
        var out: [FieldSpot] = []
        for (idx, text) in recs.enumerated() where text.tag == HwpTag.paraText {
            // the control headers of this paragraph, in order
            var controls: [HwpRecord] = []
            for r in recs[(idx + 1)...] {
                if r.level < text.level { break }
                if r.level == text.level && r.tag == HwpTag.ctrlHeader { controls.append(r) }
            }
            var at = text.body, nth = 0
            while at + 1 < text.end {
                let unit = u16(data, at)
                if unit < 32 && isLongChar(unit) {
                    if at + 16 > text.end { break }
                    if isExtendedChar(unit) {
                        if nth < controls.count, unit == fieldBegin, controls[nth].end - controls[nth].body >= 4, u32(data, controls[nth].body) == unknownField {
                            let c = controls[nth]
                            let digest = SHA256.hash(data: data[c.body..<c.end]).map { String(format: "%02x", $0) }.joined()
                            out.append(FieldSpot(at: at + 2, kind: u32(data, at + 2), digest: digest))
                        }
                        nth += 1
                    }
                    at += 16
                } else { at += 2 }
            }
        }
        return out
    }

    // MARK: putting it back

    /// `saved` = what the editor wrote; `original` = the file about to be replaced. Returns the bytes to write:
    /// `saved` with the lost parts restored, or `saved` itself when there is nothing to restore or anything is doubtful.
    static func apply(saved: Data, original: Data) -> Data {
        guard let base = baseline(of: original), !base.isEmpty,
              let info = HwpInfo.inspect(saved), !info.protected, info.sections == base.sections,
              let cf = CompoundFile(saved), cf.isVersion3 else { return saved }
        var replacements: [String: Data] = [:]
        for n in 0..<info.sections {
            guard let data = cf.section(n, compressed: info.compressed), let recs = HwpRecords.parse(data) else { return saved }
            var bytes = [UInt8](data)
            var changed = false
            // unknown field kinds (same size: the record offsets stay valid)
            if !base.fieldKinds.isEmpty {
                for f in unknownFields(bytes, recs) where f.kind == unknownField {
                    if let k = base.fieldKinds[f.digest] {
                        for i in 0..<4 { bytes[f.at + i] = UInt8((k >> (8 * UInt32(i))) & 0xff) }
                        changed = true
                    }
                }
            }
            // master pages and memo lists after the body
            if let orig = base.tails[n] {
                let (bodyEnd, existing) = tailSlices(bytes, recs)
                if existing.count < orig.count {
                    bytes = Array(bytes[0..<bodyEnd]) + orig.flatMap { $0 }
                    changed = true
                }
            }
            if changed { replacements["/BodyText/Section\(n)"] = Data(bytes) }
        }
        guard !replacements.isEmpty, let out = rewrite(saved, info: info, replacing: replacements) else { return saved }
        return out
    }

    /// the container with some body sections replaced (given decompressed); nil when it cannot be done safely
    static func rewrite(_ bytes: Data, info: HwpInfo, replacing repl: [String: Data]) -> Data? {
        guard !info.protected, !info.hasViewText, let cf = CompoundFile(bytes), cf.isVersion3 else { return nil }
        var storages: [CompoundWriter.Storage] = [], streams: [CompoundWriter.Stream] = []
        for (path, i) in cf.walk() {
            let e = cf.entries[i]
            if e.name == " Sh33tJ5" { return nil }
            if e.type == 1 { storages.append(.init(path: path, clsid: e.clsid, state: e.state)) }
            else {
                guard var d = cf.stream(path) else { return nil }
                if let r = repl[path] {
                    if info.compressed {
                        guard let c = try? (r as NSData).compressed(using: .zlib) else { return nil }
                        d = c as Data
                    } else { d = r }
                }
                streams.append(.init(path: path, data: d, state: e.state))
            }
        }
        guard let out = CompoundWriter.write(rootClsid: cf.entries[0].clsid, rootState: cf.entries[0].state, storages: storages, streams: streams),
              let check = HwpInfo.inspect(out), check.compressed == info.compressed, !check.protected,
              let cf2 = CompoundFile(out) else { return nil }
        // read back: every stream must hold what was meant, and no entry may be missing or extra
        guard Set(cf2.walk().map { $0.path }) == Set(cf.walk().map { $0.path }) else { return nil }
        for s in streams { guard cf2.stream(s.path) == s.data else { return nil } }
        return out
    }
}

import Foundation

/// Reads the build animations back out of a saved .key (Keynote's scripting can't list them).
enum BuildReader {
    struct Build { var slide: Int; var order: Int; var effect: String; var trigger: String; var duration: Double; var delay: Double; var delivery: String = "" }

    enum Val { case int(UInt64), bytes([UInt8]) }

    static func varint(_ b: [UInt8], _ i: inout Int) -> UInt64? {
        var n: UInt64 = 0, sh: UInt64 = 0
        while i < b.count && sh < 64 { let c = b[i]; i += 1; n |= UInt64(c & 0x7f) << sh; sh += 7; if c & 0x80 == 0 { return n } }
        return nil
    }
    static func fields(_ b: [UInt8]) -> [(Int, Val)] {
        var out: [(Int, Val)] = [], i = 0
        while i < b.count {
            guard let k = varint(b, &i) else { break }
            let f = Int(k >> 3)
            switch k & 7 {
            case 0: guard let v = varint(b, &i) else { return out }; out.append((f, .int(v)))
            case 1: guard i + 8 <= b.count else { return out }; out.append((f, .bytes(Array(b[i..<i + 8])))); i += 8
            case 5: guard i + 4 <= b.count else { return out }; out.append((f, .bytes(Array(b[i..<i + 4])))); i += 4
            case 2: guard let l = varint(b, &i), i + Int(l) <= b.count else { return out }; out.append((f, .bytes(Array(b[i..<i + Int(l)])))); i += Int(l)
            default: return out
            }
        }
        return out
    }
    static func bytes(_ f: [(Int, Val)], _ k: Int) -> [UInt8]? { for (n, v) in f where n == k { if case .bytes(let b) = v { return b } }; return nil }
    static func int(_ f: [(Int, Val)], _ k: Int) -> UInt64? { for (n, v) in f where n == k { if case .int(let x) = v { return x } }; return nil }
    static func double(_ b: [UInt8]?) -> Double { guard let b, b.count == 8 else { return 0 }; var u: UInt64 = 0; for (i, x) in b.enumerated() { u |= UInt64(x) << (8 * UInt64(i)) }; return Double(bitPattern: u) }

    /// All identifiers a message points at, in the order they appear.
    static func refs(_ b: [UInt8], depth: Int = 0) -> [UInt64] {
        var out: [UInt64] = []
        for (_, v) in fields(b) {
            switch v {
            case .int(let x): out.append(x)
            case .bytes(let s): if depth < 5 && s.count > 1 { out += refs(s, depth: depth + 1) }
            }
        }
        return out
    }

    static func snappy(_ b: ArraySlice<UInt8>) -> [UInt8]? {
        var i = b.startIndex
        while i < b.endIndex { let c = b[i]; i += 1; if c & 0x80 == 0 { break } }
        var out: [UInt8] = []
        while i < b.endIndex {
            let t = b[i]; i += 1
            switch t & 3 {
            case 0:
                var l = Int(t >> 2)
                if l >= 60 { let nb = l - 59; guard i + nb <= b.endIndex else { return nil }; l = 0; for k in 0..<nb { l |= Int(b[i + k]) << (8 * k) }; i += nb }
                l += 1; guard i + l <= b.endIndex else { return nil }
                out += b[i..<i + l]; i += l
            default:
                var l: Int, o: Int
                switch t & 3 {
                case 1: guard i < b.endIndex else { return nil }; l = Int((t >> 2) & 7) + 4; o = (Int(t >> 5) << 8) | Int(b[i]); i += 1
                case 2: guard i + 2 <= b.endIndex else { return nil }; l = Int(t >> 2) + 1; o = Int(b[i]) | Int(b[i + 1]) << 8; i += 2
                default: guard i + 4 <= b.endIndex else { return nil }; l = Int(t >> 2) + 1; o = Int(b[i]) | Int(b[i + 1]) << 8 | Int(b[i + 2]) << 16 | Int(b[i + 3]) << 24; i += 4
                }
                guard o > 0, o <= out.count else { return nil }
                while l > 0 { out.append(out[out.count - o]); l -= 1 }
            }
        }
        return out
    }
    static func iwa(_ d: [UInt8]) -> [UInt8] {
        var i = 0, out: [UInt8] = []
        while i + 4 <= d.count {
            let l = Int(d[i + 1]) | Int(d[i + 2]) << 8 | Int(d[i + 3]) << 16; i += 4
            guard i + l <= d.count, let s = snappy(d[i..<i + l]) else { break }
            out += s; i += l
        }
        return out
    }

    static func iwaFiles(_ path: String) throws -> [[UInt8]] {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir) else { throw KeynoteMCPError("File not found: \(path)") }
        if isDir.boolValue {
            let base = path + "/Index"
            let names = (try? FileManager.default.contentsOfDirectory(atPath: base)) ?? []
            return names.filter { $0.hasSuffix(".iwa") }.compactMap { FileManager.default.contents(atPath: base + "/" + $0).map { [UInt8]($0) } }
        }
        func run(_ args: [String]) -> Data? {
            let p = Process(), pipe = Pipe()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/unzip"); p.arguments = args
            p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
            guard (try? p.run()) != nil else { return nil }
            let d = pipe.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
            return p.terminationStatus == 0 ? d : nil
        }
        guard let list = run(["-Z1", path]) else { throw KeynoteMCPError("'\((path as NSString).lastPathComponent)' is not a Keynote file Keynote saved (could not read it as a package).") }
        let names = String(decoding: list, as: UTF8.self).split(separator: "\n").map(String.init).filter { $0.hasSuffix(".iwa") }
        return names.compactMap { n in run(["-p", path, n]).map { [UInt8]($0) } }
    }

    static func read(path: String) throws -> [Build] {
        var msgs: [UInt64: (type: UInt64, body: [UInt8])] = [:]
        for file in try iwaFiles(path) {
            let raw = iwa(file); var i = 0
            while i < raw.count {
                guard let l = varint(raw, &i), i + Int(l) <= raw.count else { break }
                let info = fields(Array(raw[i..<i + Int(l)])); i += Int(l)
                let ident = int(info, 1) ?? 0
                var off = i, first = true
                for (f, v) in info where f == 2 {
                    guard case .bytes(let mi) = v else { continue }
                    let d = fields(mi); let t = int(d, 1) ?? 0, ml = Int(int(d, 3) ?? 0)
                    guard off + ml <= raw.count else { break }
                    if first { msgs[ident] = (t, Array(raw[off..<off + ml])); first = false }
                    off += ml
                }
                i = off
            }
        }
        // slide order: the show archive (type 2) lists slide nodes (type 4); each node points at its slide (type 5)
        guard let show = msgs.values.first(where: { $0.type == 2 }) else { return [] }
        var seen = Set<UInt64>(), slides: [UInt64] = []
        for r in refs(show.body) {
            guard !seen.contains(r), let node = msgs[r], node.type == 4 else { continue }
            seen.insert(r)
            if let s = refs(node.body).first(where: { msgs[$0]?.type == 5 }) { slides.append(s) }
        }
        var out: [Build] = []
        for (n, sid) in slides.enumerated() {
            guard let slide = msgs[sid] else { continue }
            let f = fields(slide.body)
            // field 43 holds the build chunks in play order; field 2 is the unordered fallback
            var ids: [(UInt64, [(Int, Val)]?)] = []
            for (k, v) in f where k == 43 {
                guard case .bytes(let c) = v, let cid = int(fields(c), 1), let chunk = msgs[cid], chunk.type == 153, let bid = bytes(fields(chunk.body), 1).flatMap({ int(fields($0), 1) }) ?? int(fields(chunk.body), 1) else { continue }
                ids.append((bid, fields(chunk.body)))
            }
            if ids.isEmpty { for (k, v) in f where k == 2 { if case .bytes(let c) = v, let b = int(fields(c), 1) { ids.append((b, nil)) } } }
            var order = 0
            for (bid, chunk) in ids {
                guard let b = msgs[bid], b.type == 8 else { continue }
                let top = fields(b.body)
                guard let u = bytes(top, 4) else { continue }
                let inner = fields(u)
                guard let e = bytes(inner, 18) else { continue }
                let ef = fields(e)
                var name = String(decoding: bytes(ef, 2) ?? [], as: UTF8.self)
                name = name.replacingOccurrences(of: "apple:", with: "").replacingOccurrences(of: "bc-", with: "").replacingOccurrences(of: " character", with: "")
                var trig = ["0": "with previous", "1": "on click", "2": "after previous"][String(int(inner, 4) ?? 99)] ?? "unknown"
                var dur = double(bytes(ef, 3)), del = double(bytes(ef, 5))
                if let c = chunk {
                    // each step carries its own timing: start (0 click, 1 automatic), waits-for-previous, delay, duration
                    if let st = int(c, 5), let wait = int(c, 6) { trig = st == 0 ? "on click" : (wait == 0 ? "with previous" : "after previous") }
                    if let d = bytes(c, 3) { del = double(d) }
                    if let d = bytes(c, 4), double(d) > 0 { dur = double(d) }
                }
                order += 1
                out.append(Build(slide: n + 1, order: order, effect: name, trigger: trig, duration: dur, delay: del, delivery: String(decoding: bytes(top, 2) ?? [], as: UTF8.self)))
            }
        }
        return out
    }

    static func describe(path: String) throws -> String {
        let bs = try read(path: path)
        if bs.isEmpty { return "No build animations in \((path as NSString).lastPathComponent). Note: this reads the saved file, so save first if you just changed it in Keynote." }
        var lines = ["\(bs.count) build animation(s) in \((path as NSString).lastPathComponent):"]
        var cur = 0
        for b in bs {
            if b.slide != cur { cur = b.slide; lines.append("Slide \(cur):") }
            func s(_ x: Double) -> String { x == x.rounded() ? String(Int(x)) : String(format: "%.2g", x) }
            lines.append("  \(b.order). \(b.effect) (in), \(b.trigger), \(s(b.duration))s" + (b.delay > 0 ? ", delay \(s(b.delay))s" : "") + (b.delivery.isEmpty || b.delivery == "All at Once" ? "" : ", \(b.delivery.lowercased())"))
        }
        return lines.joined(separator: "\n")
    }
}

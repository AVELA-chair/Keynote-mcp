import Foundation

/// Minimal store-only ZIP writer (no dependency, no subprocess). OOXML packages accept it.
struct ZipWriter {
    private var body = Data()
    private var central = Data()
    private var count: UInt16 = 0

    private static let table: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 { c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1) }
        return c
    }
    static func crc32(_ d: Data) -> UInt32 {
        var c: UInt32 = 0xFFFFFFFF
        for b in d { c = table[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
        return c ^ 0xFFFFFFFF
    }
    private static func le16(_ v: UInt16) -> Data { Data([UInt8(v & 255), UInt8(v >> 8)]) }
    private static func le32(_ v: UInt32) -> Data { Data([UInt8(v & 255), UInt8((v >> 8) & 255), UInt8((v >> 16) & 255), UInt8(v >> 24)]) }

    mutating func add(_ name: String, _ data: Data) {
        let nameData = Data(name.utf8)
        let crc = Self.crc32(data)
        let offset = UInt32(body.count)
        let dosTime: UInt16 = 0, dosDate: UInt16 = (46 << 9) | (1 << 5) | 1   // 2026-01-01
        var h = Data()
        h += Self.le32(0x04034b50); h += Self.le16(20); h += Self.le16(0x0800); h += Self.le16(0)
        h += Self.le16(dosTime); h += Self.le16(dosDate); h += Self.le32(crc)
        h += Self.le32(UInt32(data.count)); h += Self.le32(UInt32(data.count))
        h += Self.le16(UInt16(nameData.count)); h += Self.le16(0); h += nameData
        body += h; body += data
        var c = Data()
        c += Self.le32(0x02014b50); c += Self.le16(20); c += Self.le16(20); c += Self.le16(0x0800); c += Self.le16(0)
        c += Self.le16(dosTime); c += Self.le16(dosDate); c += Self.le32(crc)
        c += Self.le32(UInt32(data.count)); c += Self.le32(UInt32(data.count))
        c += Self.le16(UInt16(nameData.count)); c += Self.le16(0); c += Self.le16(0); c += Self.le16(0); c += Self.le16(0)
        c += Self.le32(0); c += Self.le32(offset); c += nameData
        central += c; count += 1
    }
    mutating func add(_ name: String, _ text: String) { add(name, Data(text.utf8)) }

    func finish() -> Data {
        var out = body
        let cdOffset = UInt32(body.count)
        out += central
        out += Self.le32(0x06054b50); out += Self.le16(0); out += Self.le16(0)
        out += Self.le16(count); out += Self.le16(count)
        out += Self.le32(UInt32(central.count)); out += Self.le32(cdOffset); out += Self.le16(0)
        return out
    }
}

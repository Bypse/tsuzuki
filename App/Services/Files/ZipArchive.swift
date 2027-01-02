import Compression
import Foundation

/// Reads ZIP files, which is what CBZ comics are. Entries are only unpacked when asked for.
struct ZipArchive: Sendable {
    struct Entry: Sendable {
        let name: String
        fileprivate let method: Int
        fileprivate let isEncrypted: Bool
        fileprivate let packedSize: Int
        fileprivate let size: Int
        fileprivate let offset: Int
    }

    enum Problem: Error, LocalizedError {
        case damaged, encrypted, unsupported

        var errorDescription: String? {
            switch self {
            case .damaged: "This file is damaged or isn't a ZIP or CBZ file."
            case .encrypted: "This file is protected with a password."
            case .unsupported: "This file is packed in a way Tsuzuki can't open."
            }
        }
    }

    let entries: [Entry]
    private let data: Data
    /// No real page comes close, so a file claiming more is damaged or made to fill up memory.
    private static let largestEntry = 300 * 1024 * 1024

    init(url: URL) throws { try self.init(data: Data(contentsOf: url, options: .mappedIfSafe)) }

    init(data: Data) throws {
        self.data = data
        func number(_ at: Int, _ bytes: Int) throws -> Int { try Self.number(data, at, bytes) }
        // The list of entries is at the end, before a comment of up to 64 KB.
        guard data.count >= 22 else { throw Problem.damaged }
        var end = data.count - 22
        let earliest = max(0, end - 65535)
        while try number(end, 4) != 0x0605_4B50 {
            end -= 1
            guard end >= earliest else { throw Problem.damaged }
        }
        var (count, position) = (try number(end + 10, 2), try number(end + 16, 4))
        // Very large files keep the real values in a second record.
        if count == 0xFFFF || position == 0xFFFF_FFFF, end >= 20, try number(end - 20, 4) == 0x0706_4B50 {
            let record = try number(end - 12, 8)
            guard try number(record, 4) == 0x0606_4B50 else { throw Problem.damaged }
            (count, position) = (try number(record + 32, 8), try number(record + 48, 8))
        }
        var entries: [Entry] = []
        for _ in 0..<count {
            guard try number(position, 4) == 0x0201_4B50 else { throw Problem.damaged }
            let flags = try number(position + 8, 2), method = try number(position + 10, 2)
            var packed = try number(position + 20, 4), size = try number(position + 24, 4), offset = try number(position + 42, 4)
            let nameLength = try number(position + 28, 2), extraLength = try number(position + 30, 2), commentLength = try number(position + 32, 2)
            let nameStart = position + 46, extraEnd = nameStart + nameLength + extraLength
            guard extraEnd <= data.count else { throw Problem.damaged }
            var extra = nameStart + nameLength
            while extra + 4 <= extraEnd {
                let (kind, length) = (try number(extra, 2), try number(extra + 2, 2))
                if kind == 1 {
                    var field = extra + 4
                    func large(_ value: inout Int) throws {
                        guard value == 0xFFFF_FFFF, field + 8 <= extra + 4 + length else { return }
                        value = try number(field, 8)
                        field += 8
                    }
                    try large(&size); try large(&packed); try large(&offset)
                }
                extra += 4 + length
            }
            let name = Self.text(data.subdata(in: nameStart..<nameStart + nameLength))
            if !name.hasSuffix("/") {
                entries.append(Entry(name: name, method: method, isEncrypted: flags & 1 == 1, packedSize: packed, size: size, offset: offset))
            }
            position = extraEnd + commentLength
        }
        self.entries = entries
    }

    private static func number(_ data: Data, _ at: Int, _ bytes: Int) throws -> Int {
        guard at >= 0, at <= data.count - bytes else { throw Problem.damaged }
        var value: UInt64 = 0
        for index in 0..<bytes { value |= UInt64(data[data.startIndex + at + index]) << UInt64(index * 8) }
        guard let result = Int(exactly: value) else { throw Problem.damaged }
        return result
    }

    private static func text(_ data: Data) -> String {
        if let text = String(data: data, encoding: .utf8) { return text }
        // Older tools use the original IBM characters.
        let old = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.dosLatinUS.rawValue))
        return String(data: data, encoding: String.Encoding(rawValue: old)) ?? String(decoding: data, as: UTF8.self)
    }

    func contents(of entry: Entry) throws -> Data {
        guard !entry.isEncrypted else { throw Problem.encrypted }
        guard try Self.number(data, entry.offset, 4) == 0x0403_4B50 else { throw Problem.damaged }
        let start = entry.offset + 30 + (try Self.number(data, entry.offset + 26, 2)) + (try Self.number(data, entry.offset + 28, 2))
        guard entry.packedSize >= 0, entry.size > 0, entry.size <= Self.largestEntry, start <= data.count, entry.packedSize <= data.count - start else {
            throw Problem.damaged
        }
        let packed = data[(data.startIndex + start)..<(data.startIndex + start + entry.packedSize)]
        switch entry.method {
        case 0: return Data(packed)
        case 8:
            var result = Data(count: entry.size)
            let written = result.withUnsafeMutableBytes { target in
                packed.withUnsafeBytes { source -> Int in
                    guard let to = target.bindMemory(to: UInt8.self).baseAddress, let from = source.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                    return compression_decode_buffer(to, target.count, from, source.count, nil, COMPRESSION_ZLIB)
                }
            }
            guard written == entry.size else { throw Problem.damaged }
            return result
        default: throw Problem.unsupported
        }
    }
}

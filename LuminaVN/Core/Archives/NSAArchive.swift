import Foundation

/// Reads ONScripter NSA (v1 / v2) and SAR archives with multi-encoding & basename lookup support.
final class NSAArchive: VNArchive {
    enum CompressionType: UInt8 {
        case none = 0
        case spb = 1
        case lzss = 2
        case nbz = 4
    }

    private struct Entry {
        let compression: CompressionType
        let offset: UInt64
        let length: Int
        let originalLength: Int
    }

    let sourceURL: URL
    private let fileHandle: FileHandle
    private var entries: [String: Entry] = [:]
    private var basenameIndex: [String: String] = [:]
    private let lock = NSLock()

    var allNormalizedPaths: [String] {
        Array(entries.keys)
    }

    init?(url: URL, isSAR: Bool = false) {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return nil
        }
        self.sourceURL = url
        self.fileHandle = handle
        guard parseHeader(isSAR: isSAR) else {
            try? handle.close()
            return nil
        }
    }

    deinit {
        try? fileHandle.close()
    }

    func readData(normalizedPath: String) -> Data? {
        lock.lock()
        defer { lock.unlock() }

        let entry: Entry?
        if let exact = entries[normalizedPath] {
            entry = exact
        } else {
            let base = (normalizedPath as NSString).lastPathComponent
            if let key = basenameIndex[base] {
                entry = entries[key]
            } else {
                entry = nil
            }
        }
        guard let found = entry else { return nil }

        do {
            try fileHandle.seek(toOffset: found.offset)
            guard let raw = try fileHandle.read(upToCount: found.length) else {
                return nil
            }
            switch found.compression {
            case .none:
                return raw
            case .spb:
                return SPBLZSSDecoder.decodeSPBToBMP(raw) ?? raw
            case .lzss:
                return SPBLZSSDecoder.decodeLZSS(raw, expectedSize: found.originalLength)
            case .nbz:
                return SPBLZSSDecoder.decodeNBZ(raw) ?? raw
            }
        } catch {
            return nil
        }
    }

    private func parseHeader(isSAR: Bool) -> Bool {
        do {
            try fileHandle.seek(toOffset: 0)
            guard let prefix = try fileHandle.read(upToCount: 8), prefix.count >= 6 else {
                return false
            }

            var headerStart: UInt64 = 0
            // Detect NSA enhanced header (first two bytes are 0x0000 followed by 2-byte count + 4-byte offset)
            if !isSAR && prefix[0] == 0 && prefix[1] == 0 && prefix.count >= 8 {
                headerStart = 2
            }

            try fileHandle.seek(toOffset: headerStart)
            guard let meta = try fileHandle.read(upToCount: 6), meta.count == 6 else {
                return false
            }
            let fileCount = Int(UInt16(meta[0]) << 8 | UInt16(meta[1]))
            let dataOffset = UInt64(readU32BE(meta, 2)) + headerStart
            guard fileCount > 0, dataOffset > headerStart + 6, dataOffset < 64 * 1024 * 1024 else {
                return false
            }

            let indexBytesLen = Int(dataOffset - (headerStart + 6))
            guard indexBytesLen > 0,
                  let indexData = try fileHandle.read(upToCount: indexBytesLen) else {
                return false
            }

            var pos = 0
            for _ in 0..<fileCount {
                guard pos < indexData.count else { break }
                var end = pos
                while end < indexData.count && indexData[end] != 0 {
                    end += 1
                }
                let nameData = indexData.subdata(in: pos..<end)
                pos = end + 1

                let entry: Entry
                if isSAR {
                    guard pos + 8 <= indexData.count else { break }
                    let relOff = UInt64(readU32BE(indexData, pos))
                    let len = Int(readU32BE(indexData, pos + 4))
                    pos += 8
                    entry = Entry(
                        compression: .none,
                        offset: dataOffset + relOff,
                        length: len,
                        originalLength: len
                    )
                } else {
                    guard pos + 13 <= indexData.count else { break }
                    let compByte = indexData[pos]
                    let relOff = UInt64(readU32BE(indexData, pos + 1))
                    let len = Int(readU32BE(indexData, pos + 5))
                    let origLen = Int(readU32BE(indexData, pos + 9))
                    pos += 13
                    let comp = CompressionType(rawValue: compByte) ?? .none
                    entry = Entry(
                        compression: comp,
                        offset: dataOffset + relOff,
                        length: len,
                        originalLength: origLen
                    )
                }

                for rawName in EncodingHelper.allDecodedFilenameVariants(nameData) {
                    let norm = VNPathNormalizer.normalize(rawName)
                    if !norm.isEmpty {
                        entries[norm] = entry
                        let base = (norm as NSString).lastPathComponent
                        if basenameIndex[base] == nil {
                            basenameIndex[base] = norm
                        }
                    }
                }
            }
            return !entries.isEmpty
        } catch {
            return false
        }
    }

    private func readU32BE(_ data: Data, _ offset: Int) -> UInt32 {
        (UInt32(data[offset]) << 24)
        | (UInt32(data[offset + 1]) << 16)
        | (UInt32(data[offset + 2]) << 8)
        | UInt32(data[offset + 3])
    }
}

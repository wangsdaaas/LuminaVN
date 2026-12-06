import Foundation

/// Reads standard KiriKiri2 / KiriKiriZ XP3 archives (v1 & v2, zlib-compressed index and segments).
final class XP3Archive: VNArchive {
    private struct Segment {
        let flags: UInt32
        let offset: UInt64
        let originalSize: UInt64
        let archivedSize: UInt64
    }

    private struct Entry {
        let originalPath: String
        let normalizedPath: String
        let originalSize: UInt64
        let segments: [Segment]
    }

    static let signature: [UInt8] = [0x58, 0x50, 0x33, 0x0D, 0x0A, 0x20, 0x0A, 0x1A, 0x8B, 0x67, 0x01]

    let sourceURL: URL
    private let fileHandle: FileHandle
    private var entries: [String: Entry] = [:]
    private var basenameIndex: [String: String] = [:]
    private let lock = NSLock()

    var allNormalizedPaths: [String] {
        Array(entries.keys)
    }

    init?(url: URL) {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return nil
        }
        self.sourceURL = url
        self.fileHandle = handle
        guard parseIndex() else {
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

        let key = entries[normalizedPath] != nil
            ? normalizedPath
            : basenameIndex[(normalizedPath as NSString).lastPathComponent]
        guard let resolvedKey = key, let entry = entries[resolvedKey] else {
            return nil
        }

        var output = Data()
        if entry.originalSize > 0 && entry.originalSize < 256 * 1024 * 1024 {
            output.reserveCapacity(Int(entry.originalSize))
        }

        for seg in entry.segments {
            guard let chunk = readBytes(offset: seg.offset, count: Int(seg.archivedSize)) else {
                return nil
            }
            let isCompressed = (seg.flags & 0x07) != 0
            if isCompressed {
                guard let inflated = inflateZlib(chunk, expectedSize: Int(seg.originalSize)) else {
                    return nil
                }
                output.append(inflated)
            } else {
                output.append(chunk)
            }
        }
        return output
    }

    private func parseIndex() -> Bool {
        guard let header = readBytes(offset: 0, count: 64), header.count >= 19 else {
            return false
        }
        // Locate XP3 magic (normally offset 0, occasionally preceded by self-extracting stub)
        var baseOffset: UInt64 = 0
        if !matchesSignature(header, at: 0) {
            return false
        }

        var indexOffset = readU64(header, 11)
        // Check XP3 v2 header (info_offset == 0x17 followed by minor version + index flag)
        if indexOffset == 0x17 && header.count >= 40 {
            let minorVersion = readU32(header, 19)
            if minorVersion == 1 {
                // v2 header: [11..18]=0x17, [19..22]=minorVersion(1), [23]=flags(0x80), [24..31]=indexSize(0), [32..39]=realIndexOffset
                indexOffset = readU64(header, 32)
            }
        }
        baseOffset = 0

        guard let idxHeader = readBytes(offset: baseOffset + indexOffset, count: 17), idxHeader.count >= 9 else {
            return false
        }

        let indexFlags = idxHeader[0]
        let indexData: Data
        if (indexFlags & 0x01) != 0 {
            // Compressed index: [1..8]=packedSize, [9..16]=unpackedSize
            guard idxHeader.count >= 17 else { return false }
            let packedSize = Int(readU64(idxHeader, 1))
            let unpackedSize = Int(readU64(idxHeader, 9))
            guard packedSize > 0, packedSize < 128 * 1024 * 1024,
                  let packed = readBytes(offset: baseOffset + indexOffset + 17, count: packedSize),
                  let inflated = inflateZlib(packed, expectedSize: unpackedSize) else {
                return false
            }
            indexData = inflated
        } else {
            let rawSize = Int(readU64(idxHeader, 1))
            guard rawSize > 0, rawSize < 128 * 1024 * 1024,
                  let raw = readBytes(offset: baseOffset + indexOffset + 9, count: rawSize) else {
                return false
            }
            indexData = raw
        }

        parseIndexTable(indexData, baseOffset: baseOffset)
        return !entries.isEmpty
    }

    private func parseIndexTable(_ data: Data, baseOffset: UInt64) {
        var pos = 0
        while pos + 12 <= data.count {
            let tag = String(decoding: data[pos..<(pos + 4)], as: UTF8.self)
            let chunkSize = Int(readU64(data, pos + 4))
            pos += 12
            guard chunkSize >= 0, pos + chunkSize <= data.count else { break }

            if tag == "File" {
                let fileEnd = pos + chunkSize
                var subPos = pos
                var fileName = ""
                var origSize: UInt64 = 0
                var segments: [Segment] = []

                while subPos + 12 <= fileEnd {
                    let subTag = String(decoding: data[subPos..<(subPos + 4)], as: UTF8.self)
                    let subSize = Int(readU64(data, subPos + 4))
                    subPos += 12
                    guard subSize >= 0, subPos + subSize <= fileEnd else { break }

                    if subTag == "info", subSize >= 22 {
                        origSize = readU64(data, subPos + 4)
                        let nameLen = Int(readU16(data, subPos + 20))
                        let byteLen = nameLen * 2
                        if subPos + 22 + byteLen <= fileEnd {
                            let nameSlice = data.subdata(in: (subPos + 22)..<(subPos + 22 + byteLen))
                            fileName = String(data: nameSlice, encoding: .utf16LittleEndian) ?? ""
                        }
                    } else if subTag == "segm" {
                        var sPos = subPos
                        let sEnd = subPos + subSize
                        while sPos + 28 <= sEnd {
                            let sFlags = readU32(data, sPos)
                            let sOffset = readU64(data, sPos + 4) + baseOffset
                            let sOrig = readU64(data, sPos + 12)
                            let sArch = readU64(data, sPos + 20)
                            segments.append(Segment(
                                flags: sFlags,
                                offset: sOffset,
                                originalSize: sOrig,
                                archivedSize: sArch
                            ))
                            sPos += 28
                        }
                    }
                    subPos += subSize
                }

                if !fileName.isEmpty && !segments.isEmpty {
                    let norm = VNPathNormalizer.normalize(fileName)
                    let entry = Entry(
                        originalPath: fileName,
                        normalizedPath: norm,
                        originalSize: origSize,
                        segments: segments
                    )
                    entries[norm] = entry
                    let base = (norm as NSString).lastPathComponent
                    if basenameIndex[base] == nil {
                        basenameIndex[base] = norm
                    }
                }
            }
            pos += chunkSize
        }
    }

    private func readBytes(offset: UInt64, count: Int) -> Data? {
        guard count >= 0 else { return nil }
        if count == 0 { return Data() }
        do {
            try fileHandle.seek(toOffset: offset)
            return try fileHandle.read(upToCount: count)
        } catch {
            return nil
        }
    }

    private func inflateZlib(_ input: Data, expectedSize: Int) -> Data? {
        input.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                return nil
            }
            var outLen: Int = 0
            guard let outPtr = lumina_zlib_inflate(base, input.count, max(expectedSize, 0), false, &outLen) else {
                return nil
            }
            defer { lumina_free_buffer(outPtr) }
            return Data(bytes: outPtr, count: outLen)
        }
    }

    private func matchesSignature(_ data: Data, at offset: Int) -> Bool {
        guard offset + Self.signature.count <= data.count else { return false }
        for i in 0..<Self.signature.count {
            if data[offset + i] != Self.signature[i] { return false }
        }
        return true
    }

    private func readU16(_ data: Data, _ offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private func readU32(_ data: Data, _ offset: Int) -> UInt32 {
        UInt32(data[offset])
        | (UInt32(data[offset + 1]) << 8)
        | (UInt32(data[offset + 2]) << 16)
        | (UInt32(data[offset + 3]) << 24)
    }

    private func readU64(_ data: Data, _ offset: Int) -> UInt64 {
        var result: UInt64 = 0
        for i in 0..<8 {
            result |= UInt64(data[offset + i]) << UInt64(i * 8)
        }
        return result
    }
}

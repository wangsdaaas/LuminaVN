import Foundation

enum ZipExtractError: LocalizedError {
    case invalidArchive
    case unsupportedCompression(UInt16)
    case inflateFailed(String)
    case unsafePath(String)

    var errorDescription: String? {
        switch self {
        case .invalidArchive:
            return "无法识别的 ZIP 压缩包格式。"
        case .unsupportedCompression(let method):
            return "暂不支持的 ZIP 压缩算法（method=\(method)），请使用标准 ZIP 重新打包。"
        case .inflateFailed(let name):
            return "解压文件失败：\(name)"
        case .unsafePath(let name):
            return "压缩包包含不安全的路径：\(name)"
        }
    }
}

/// Zero-dependency ZIP extractor using system libz via CompressionBridge,
/// with automatic UTF-8 / GBK / Shift-JIS filename decoding for CJK visual novel archives.
struct ZipArchiveExtractor {
    static func extract(zipURL: URL, to destinationDirectory: URL) throws {
        let data = try Data(contentsOf: zipURL, options: [.mappedIfSafe])
        guard let eocdOffset = findEndOfCentralDirectory(in: data) else {
            throw ZipExtractError.invalidArchive
        }

        let totalEntries = Int(readU16(data, eocdOffset + 10))
        let centralDirOffset = Int(readU32(data, eocdOffset + 16))
        guard centralDirOffset >= 0, centralDirOffset < data.count else {
            throw ZipExtractError.invalidArchive
        }

        let fm = FileManager.default
        try fm.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
        let canonicalDest = destinationDirectory.standardizedFileURL.path

        var cursor = centralDirOffset
        for _ in 0..<totalEntries {
            guard cursor + 46 <= data.count, readU32(data, cursor) == 0x02014B50 else {
                break
            }
            let flags = readU16(data, cursor + 8)
            let method = readU16(data, cursor + 10)
            let compressedSize = Int(readU32(data, cursor + 20))
            let uncompressedSize = Int(readU32(data, cursor + 24))
            let nameLen = Int(readU16(data, cursor + 28))
            let extraLen = Int(readU16(data, cursor + 30))
            let commentLen = Int(readU16(data, cursor + 32))
            let localHeaderOffset = Int(readU32(data, cursor + 42))

            let nameStart = cursor + 46
            guard nameStart + nameLen <= data.count else { break }
            let nameData = data.subdata(in: nameStart..<(nameStart + nameLen))
            let isUTF8 = (flags & 0x0800) != 0
            let rawName = EncodingHelper.decodeFilename(nameData, isUTF8Flag: isUTF8)
                .replacingOccurrences(of: "\\", with: "/")

            cursor = nameStart + nameLen + extraLen + commentLen

            // Skip macOS metadata clutter
            if rawName.isEmpty || rawName.hasPrefix("__MACOSX/") || rawName.contains("/._") {
                continue
            }

            let sanitizedParts = rawName
                .split(separator: "/", omittingEmptySubsequences: true)
                .map(String.init)
            if sanitizedParts.contains("..") {
                throw ZipExtractError.unsafePath(rawName)
            }
            let relativeClean = sanitizedParts.joined(separator: "/")
            if relativeClean.isEmpty { continue }

            let targetURL = destinationDirectory.appendingPathComponent(relativeClean).standardizedFileURL
            guard targetURL.path.hasPrefix(canonicalDest) else {
                throw ZipExtractError.unsafePath(rawName)
            }

            if rawName.hasSuffix("/") {
                try fm.createDirectory(at: targetURL, withIntermediateDirectories: true)
                continue
            }

            // Locate local file header
            guard localHeaderOffset + 30 <= data.count,
                  readU32(data, localHeaderOffset) == 0x04034B50 else {
                throw ZipExtractError.invalidArchive
            }
            let localNameLen = Int(readU16(data, localHeaderOffset + 26))
            let localExtraLen = Int(readU16(data, localHeaderOffset + 28))
            let payloadStart = localHeaderOffset + 30 + localNameLen + localExtraLen
            let payloadEnd = payloadStart + compressedSize
            guard payloadStart >= 0, payloadEnd <= data.count else {
                throw ZipExtractError.invalidArchive
            }

            try fm.createDirectory(at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true)

            if method == 0 {
                // Stored (uncompressed)
                let slice = data.subdata(in: payloadStart..<payloadEnd)
                try slice.write(to: targetURL, options: .atomic)
            } else if method == 8 {
                // Deflate (raw RFC 1951)
                let outputData: Data = try data.withUnsafeBytes { rawBuf in
                    guard let base = rawBuf.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                        throw ZipExtractError.inflateFailed(rawName)
                    }
                    var outLen: Int = 0
                    guard let inflated = lumina_zlib_inflate(
                        base.advanced(by: payloadStart),
                        compressedSize,
                        max(uncompressedSize, 0),
                        true,
                        &outLen
                    ) else {
                        if uncompressedSize == 0 {
                            return Data()
                        }
                        throw ZipExtractError.inflateFailed(rawName)
                    }
                    defer { lumina_free_buffer(inflated) }
                    return Data(bytes: inflated, count: outLen)
                }
                try outputData.write(to: targetURL, options: .atomic)
            } else {
                throw ZipExtractError.unsupportedCompression(method)
            }
        }
    }

    private static func findEndOfCentralDirectory(in data: Data) -> Int? {
        guard data.count >= 22 else { return nil }
        let minOffset = max(0, data.count - 65557)
        var i = data.count - 22
        while i >= minOffset {
            if readU32(data, i) == 0x06054B50 {
                return i
            }
            i -= 1
        }
        return nil
    }

    private static func readU16(_ data: Data, _ offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private static func readU32(_ data: Data, _ offset: Int) -> UInt32 {
        UInt32(data[offset])
        | (UInt32(data[offset + 1]) << 8)
        | (UInt32(data[offset + 2]) << 16)
        | (UInt32(data[offset + 3]) << 24)
    }
}

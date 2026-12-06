import Foundation

/// Reads ONScripter NS2 archives (`00.ns2`, `01.ns2`, `arc.ns2`, etc.).
/// Format: uint32 LE baseOffset, followed by `"filename"` + uint32 LE length entries until `0x65` ('e') or baseOffset.
final class NS2Archive: VNArchive {
    private struct Entry {
        let offset: UInt64
        let length: Int
    }

    let sourceURL: URL
    private let fileHandle: FileHandle
    private var entries: [String: Entry] = [:]
    private var basenameIndex: [String: String] = [:]
    private let lock = NSLock()

    var allNormalizedPaths: [String] {
        Array(entries.keys)
    }

    var entryCount: Int {
        basenameIndex.count
    }

    init?(url: URL) {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return nil
        }
        self.sourceURL = url
        self.fileHandle = handle
        guard parseHeader() else {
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

        let resolved: Entry?
        if let exact = entries[normalizedPath] {
            resolved = exact
        } else {
            let base = (normalizedPath as NSString).lastPathComponent
            if let key = basenameIndex[base] {
                resolved = entries[key]
            } else {
                resolved = nil
            }
        }
        guard let entry = resolved else { return nil }

        do {
            try fileHandle.seek(toOffset: entry.offset)
            return try fileHandle.read(upToCount: entry.length)
        } catch {
            return nil
        }
    }

    private func parseHeader() -> Bool {
        do {
            try fileHandle.seek(toOffset: 0)
            guard let hdr = try fileHandle.read(upToCount: 4), hdr.count == 4 else {
                return false
            }
            let baseOffset = Int(readU32LE(hdr, 0))
            guard baseOffset > 6, baseOffset < 64 * 1024 * 1024 else {
                return false
            }

            let indexLen = baseOffset - 4
            guard let indexData = try fileHandle.read(upToCount: indexLen), indexData.count == indexLen else {
                return false
            }

            var pos = 0
            var dataCursor = UInt64(baseOffset)

            while pos < indexData.count {
                let b = indexData[pos]
                if b == 0x65 { // 'e' end marker
                    break
                }
                if b != 0x22 { // '"'
                    break
                }
                pos += 1
                let nameStart = pos
                while pos < indexData.count && indexData[pos] != 0x22 {
                    pos += 1
                }
                guard pos < indexData.count else { break }
                let nameBytes = indexData.subdata(in: nameStart..<pos)
                pos += 1 // skip closing '"'

                guard pos + 4 <= indexData.count else { break }
                let fileLen = Int(readU32LE(indexData, pos))
                pos += 4

                let entry = Entry(offset: dataCursor, length: fileLen)
                dataCursor += UInt64(max(0, fileLen))

                // Register under UTF-8, GBK, and Shift-JIS decoded keys so lookup matches regardless of script encoding
                let candidateNames = EncodingHelper.allDecodedFilenameVariants(nameBytes)
                for rawName in candidateNames {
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

    private func readU32LE(_ data: Data, _ offset: Int) -> UInt32 {
        UInt32(data[offset])
        | (UInt32(data[offset + 1]) << 8)
        | (UInt32(data[offset + 2]) << 16)
        | (UInt32(data[offset + 3]) << 24)
    }
}

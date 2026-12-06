import Foundation

/// Decoders for ONScripter NSA archive compression formats: SPB (image), LZSS, and NBZ (bzip2).
enum SPBLZSSDecoder {
    /// Decompress ONScripter LZSS stream (256-byte ring buffer, initial pos 0xEE, 1-byte/4-bit match).
    static func decodeLZSS(_ input: Data, expectedSize: Int) -> Data {
        var output = [UInt8]()
        output.reserveCapacity(max(expectedSize, 64))
        var ring = [UInt8](repeating: 0, count: 256)
        var ringPos = 0xEE

        var bitReader = MSBReader(data: input)
        while output.count < expectedSize && bitReader.hasMore {
            let flag = bitReader.readBits(1)
            if flag != 0 {
                let byteVal = UInt8(bitReader.readBits(8) & 0xFF)
                output.append(byteVal)
                ring[ringPos] = byteVal
                ringPos = (ringPos + 1) & 0xFF
            } else {
                let offset = bitReader.readBits(8)
                let length = bitReader.readBits(4) + 2
                for i in 0..<length {
                    if output.count >= expectedSize { break }
                    let c = ring[(offset + i) & 0xFF]
                    output.append(c)
                    ring[ringPos] = c
                    ringPos = (ringPos + 1) & 0xFF
                }
            }
        }
        return Data(output)
    }

    /// Decompress ONScripter SPB image stream into a standard 24-bit Windows BMP Data buffer.
    static func decodeSPBToBMP(_ input: Data) -> Data? {
        guard input.count >= 4 else { return nil }
        let width = Int(UInt16(input[0]) << 8 | UInt16(input[1]))
        let height = Int(UInt16(input[2]) << 8 | UInt16(input[3]))
        guard width > 0, height > 0, width <= 8192, height <= 8192 else { return nil }

        let widthPad = (4 - (width * 3) % 4) % 4
        let rowStride = width * 3 + widthPad
        let pixelBytes = rowStride * height
        let totalSize = 54 + pixelBytes

        var bmp = [UInt8](repeating: 0, count: totalSize)
        // BMP Header (14 bytes)
        bmp[0] = 0x42; bmp[1] = 0x4D // "BM"
        writeU32LE(&bmp, 2, UInt32(totalSize))
        writeU32LE(&bmp, 10, 54)
        // DIB Header (40 bytes)
        writeU32LE(&bmp, 14, 40)
        writeU32LE(&bmp, 18, UInt32(width))
        writeU32LE(&bmp, 22, UInt32(height))
        bmp[26] = 1; bmp[27] = 0 // planes
        bmp[28] = 24; bmp[29] = 0 // 24-bit BGR
        writeU32LE(&bmp, 34, UInt32(pixelBytes))

        let planeLen = width * height + 4
        var channelBuf = [UInt8](repeating: 0, count: planeLen)
        var bitReader = MSBReader(data: input, startByte: 4)

        // SPB stores B, G, R planes sequentially
        for channel in 0..<3 {
            var count = 0
            var c = bitReader.readBits(8)
            channelBuf[count] = UInt8(c & 0xFF)
            count += 1

            while count < width * height && bitReader.hasMore {
                let n = bitReader.readBits(3)
                if n == 0 {
                    for _ in 0..<4 {
                        if count < width * height {
                            channelBuf[count] = UInt8(c & 0xFF)
                            count += 1
                        }
                    }
                    continue
                }
                let mask: Int
                if n == 7 {
                    mask = bitReader.readBits(1) + 1
                } else {
                    mask = n + 2
                }
                for _ in 0..<4 {
                    if count >= width * height { break }
                    if mask == 8 {
                        c = bitReader.readBits(8)
                    } else {
                        let k = bitReader.readBits(mask)
                        if (k & 1) != 0 {
                            c = (c + (k >> 1) + 1) & 0xFF
                        } else {
                            c = (c - (k >> 1)) & 0xFF
                        }
                    }
                    channelBuf[count] = UInt8(c & 0xFF)
                    count += 1
                }
            }

            // Copy zigzag scanlines into bottom-up BMP BGR buffer
            var srcIdx = 0
            for y in 0..<height {
                let bmpRow = (height - 1 - y) * rowStride
                if (y & 1) == 0 {
                    for x in 0..<width {
                        bmp[54 + bmpRow + x * 3 + channel] = channelBuf[srcIdx]
                        srcIdx += 1
                    }
                } else {
                    for x in Swift.stride(from: width - 1, through: 0, by: -1) {
                        bmp[54 + bmpRow + x * 3 + channel] = channelBuf[srcIdx]
                        srcIdx += 1
                    }
                }
            }
        }

        return Data(bmp)
    }

    static func decodeNBZ(_ input: Data) -> Data? {
        guard input.count > 4 else { return nil }
        let expectedLen = Int(
            UInt32(input[0]) << 24 |
            UInt32(input[1]) << 16 |
            UInt32(input[2]) << 8 |
            UInt32(input[3])
        )
        let body = input.dropFirst(4)
        return body.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                return nil
            }
            var outLen: Int = 0
            guard let outPtr = lumina_bzip2_decompress(base, body.count, max(expectedLen, 0), &outLen) else {
                return nil
            }
            defer { lumina_free_buffer(outPtr) }
            return Data(bytes: outPtr, count: outLen)
        }
    }

    private struct MSBReader {
        let data: Data
        var bytePos: Int
        var bitMask: UInt8 = 0
        var currentByte: UInt8 = 0

        init(data: Data, startByte: Int = 0) {
            self.data = data
            self.bytePos = startByte
        }

        var hasMore: Bool {
            bytePos < data.count || bitMask != 0
        }

        mutating func readBits(_ count: Int) -> Int {
            var value = 0
            for _ in 0..<count {
                if bitMask == 0 {
                    if bytePos < data.count {
                        currentByte = data[bytePos]
                        bytePos += 1
                    } else {
                        currentByte = 0
                    }
                    bitMask = 0x80
                }
                value <<= 1
                if (currentByte & bitMask) != 0 {
                    value |= 1
                }
                bitMask >>= 1
            }
            return value
        }
    }

    private static func writeU32LE(_ buf: inout [UInt8], _ offset: Int, _ val: UInt32) {
        buf[offset] = UInt8(val & 0xFF)
        buf[offset + 1] = UInt8((val >> 8) & 0xFF)
        buf[offset + 2] = UInt8((val >> 16) & 0xFF)
        buf[offset + 3] = UInt8((val >> 24) & 0xFF)
    }
}

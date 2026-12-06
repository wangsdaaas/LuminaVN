import Foundation
import UIKit
import CoreGraphics

enum VNAlphaMode {
    case none
    /// ONScripter `:a;` — left half is RGB, right half is inverted grayscale alpha mask
    case splitMask
    /// ONScripter `:l;` — top-left pixel color is transparent
    case topLeftKey
    /// ONScripter `:r;` — top-right pixel color is transparent
    case topRightKey
    /// ONScripter `:c;` — opaque copy
    case copy
}

enum VNImageLoader {
    static let imageExtensions = ["png", "jpg", "jpeg", "bmp", "webp", "tlg", "gif"]

    static func loadImage(from vfs: VirtualFileSystem, path: String, alphaMode: VNAlphaMode = .none) -> UIImage? {
        guard let rawData = vfs.readFile(path, candidateExtensions: imageExtensions) else {
            return nil
        }
        guard let baseImage = decodeRawImage(rawData) else {
            return nil
        }
        switch alphaMode {
        case .none, .copy:
            return baseImage
        case .splitMask:
            return applySplitAlphaMask(baseImage) ?? baseImage
        case .topLeftKey:
            return applyCornerColorKey(baseImage, topRight: false) ?? baseImage
        case .topRightKey:
            return applyCornerColorKey(baseImage, topRight: true) ?? baseImage
        }
    }

    static func decodeRawImage(_ data: Data) -> UIImage? {
        if data.count >= 11 {
            let isTLG = data.withUnsafeBytes { rawBuf -> Bool in
                guard let ptr = rawBuf.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return false }
                return lumina_is_tlg(ptr, data.count)
            }
            if isTLG {
                return decodeTLG(data)
            }
        }
        return UIImage(data: data)
    }

    private static func decodeTLG(_ data: Data) -> UIImage? {
        var width: Int32 = 0
        var height: Int32 = 0
        let rgbaPtr: UnsafeMutablePointer<UInt8>? = data.withUnsafeBytes { rawBuf in
            guard let ptr = rawBuf.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return nil }
            return lumina_tlg_decode_rgba(ptr, data.count, &width, &height)
        }
        guard let pixels = rgbaPtr, width > 0, height > 0 else { return nil }
        defer { lumina_free_buffer(pixels) }

        let byteCount = Int(width) * Int(height) * 4
        let pixelData = Data(bytes: pixels, count: byteCount)
        return makeUIImage(rgbaData: pixelData, width: Int(width), height: Int(height))
    }

    /// ONScripter split-half alpha mask: image width is 2*W; left half is RGB, right half brightness is (255 - alpha).
    private static func applySplitAlphaMask(_ image: UIImage) -> UIImage? {
        guard let cg = image.cgImage, cg.width >= 2 else { return nil }
        let fullW = cg.width
        let halfW = fullW / 2
        let h = cg.height
        guard let src = extractRGBA(cg) else { return nil }

        var dst = [UInt8](repeating: 0, count: halfW * h * 4)
        for y in 0..<h {
            for x in 0..<halfW {
                let leftIdx = (y * fullW + x) * 4
                let rightIdx = (y * fullW + (x + halfW)) * 4
                let outIdx = (y * halfW + x) * 4
                let maskLuma = (Int(src[rightIdx]) + Int(src[rightIdx + 1]) + Int(src[rightIdx + 2])) / 3
                let alpha = UInt8(clamping: 255 - maskLuma)
                dst[outIdx + 0] = src[leftIdx + 0]
                dst[outIdx + 1] = src[leftIdx + 1]
                dst[outIdx + 2] = src[leftIdx + 2]
                dst[outIdx + 3] = alpha
            }
        }
        return makeUIImage(rgbaData: Data(dst), width: halfW, height: h)
    }

    /// ONScripter corner color-key transparency (`:l;` or `:r;`).
    private static func applyCornerColorKey(_ image: UIImage, topRight: Bool) -> UIImage? {
        guard let cg = image.cgImage, cg.width >= 1, cg.height >= 1 else { return nil }
        let w = cg.width
        let h = cg.height
        guard var pixels = extractRGBA(cg) else { return nil }

        let keyIdx = topRight ? (w - 1) * 4 : 0
        let kr = Int(pixels[keyIdx])
        let kg = Int(pixels[keyIdx + 1])
        let kb = Int(pixels[keyIdx + 2])

        for i in stride(from: 0, to: pixels.count, by: 4) {
            if abs(Int(pixels[i]) - kr) <= 4 &&
               abs(Int(pixels[i + 1]) - kg) <= 4 &&
               abs(Int(pixels[i + 2]) - kb) <= 4 {
                pixels[i + 3] = 0
            }
        }
        return makeUIImage(rgbaData: Data(pixels), width: w, height: h)
    }

    private static func extractRGBA(_ cg: CGImage) -> [UInt8]? {
        let w = cg.width
        let h = cg.height
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        guard let ctx = CGContext(
            data: &buf,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo.rawValue
        ) else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        return buf
    }

    private static func makeUIImage(rgbaData: Data, width: Int, height: Int) -> UIImage? {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue)
        guard let provider = CGDataProvider(data: rgbaData as CFData),
              let cgImage = CGImage(
                width: width,
                height: height,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: bitmapInfo,
                provider: provider,
                decode: nil,
                shouldInterpolate: true,
                intent: .defaultIntent
              ) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }
}

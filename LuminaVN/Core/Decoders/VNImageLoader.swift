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

    static func loadImage(
        from vfs: VirtualFileSystem,
        path: String,
        alphaMode: VNAlphaMode = .none,
        cellCount: Int = 1,
        cellIndex: Int = 0
    ) -> UIImage? {
        guard let rawData = vfs.readFile(path, candidateExtensions: imageExtensions) else {
            return nil
        }
        guard let baseImage = decodeRawImage(rawData) else {
            return nil
        }

        let alphaApplied: UIImage
        switch alphaMode {
        case .none, .copy:
            alphaApplied = baseImage
        case .splitMask:
            alphaApplied = applySplitAlphaMask(baseImage) ?? baseImage
        case .topLeftKey:
            alphaApplied = applyCornerColorKey(baseImage, topRight: false) ?? baseImage
        case .topRightKey:
            alphaApplied = applyCornerColorKey(baseImage, topRight: true) ?? baseImage
        }

        if cellCount > 1, let cg = alphaApplied.cgImage, cg.width >= cellCount {
            let clampedIdx = max(0, min(cellCount - 1, cellIndex))
            let cellW = cg.width / cellCount
            let rect = CGRect(x: clampedIdx * cellW, y: 0, width: cellW, height: cg.height)
            if let cropped = cropImage(alphaApplied, rect: rect) {
                return cropped
            }
        }
        return alphaApplied
    }

    static func cropImage(_ image: UIImage, rect: CGRect) -> UIImage? {
        guard let cg = image.cgImage else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: cg.width, height: cg.height)
        let clipped = rect.intersection(bounds)
        guard !clipped.isEmpty, let sub = cg.cropping(to: clipped) else { return nil }
        return UIImage(cgImage: sub)
    }

    static func makeSolidColorImage(width: Int, height: Int, hex: String) -> UIImage? {
        let w = max(1, min(4096, width))
        let h = max(1, min(4096, height))
        let uiColor = uiColorFromHex(hex)
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: w, height: h))
        return renderer.image { ctx in
            uiColor.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        }
    }

    static func makeTextImage(text: String, fontSize: CGFloat = 24, colorHex: String = "#FFFFFF") -> UIImage? {
        let trimmed = text.trimmingCharacters(in: .newlines)
        guard !trimmed.isEmpty else { return nil }
        let font = UIFont.systemFont(ofSize: max(12, min(72, fontSize)), weight: .medium)
        let color = uiColorFromHex(colorHex)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color
        ]
        let nsStr = trimmed as NSString
        let size = nsStr.size(withAttributes: attrs)
        let padded = CGSize(width: ceil(size.width) + 8, height: ceil(size.height) + 6)
        guard padded.width > 1, padded.height > 1 else { return nil }
        let renderer = UIGraphicsImageRenderer(size: padded)
        return renderer.image { _ in
            nsStr.draw(at: CGPoint(x: 4, y: 3), withAttributes: attrs)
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

    private static func uiColorFromHex(_ hex: String) -> UIColor {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var val: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&val)
        guard cleaned.count == 6 else { return .white }
        return UIColor(
            red: CGFloat((val >> 16) & 0xFF) / 255.0,
            green: CGFloat((val >> 8) & 0xFF) / 255.0,
            blue: CGFloat(val & 0xFF) / 255.0,
            alpha: 1.0
        )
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

        for i in Swift.stride(from: 0, to: pixels.count, by: 4) {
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

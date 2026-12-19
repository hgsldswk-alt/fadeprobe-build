import CoreImage
import Foundation

enum Imaging {
    static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
    static let context = CIContext(options: [.cacheIntermediates: false, .workingColorSpace: sRGB])
    struct Samples {
        var bytes: [UInt8]
        var width: Int
        var height: Int
        func luma(_ index: Int) -> Double {
            let offset = index * 4
            return (0.2126 * Double(bytes[offset]) + 0.7152 * Double(bytes[offset + 1])
                    + 0.0722 * Double(bytes[offset + 2])) / 255
        }
        var signature: [Double] {
            (0..<64).map { i in
                let x = min(width - 1, (i % 8 * 2 + 1) * width / 16)
                let y = min(height - 1, (i / 8 * 2 + 1) * height / 16)
                return luma(y * width + x)
            }
        }
    }

    static func samples(_ image: CIImage, limit: CGFloat = 144) -> Samples {
        let image = reduced(image, limit: limit)
        let width = max(1, Int(image.extent.width))
        let height = max(1, Int(image.extent.height))
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        bytes.withUnsafeMutableBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            context.render(image, toBitmap: base, rowBytes: width * 4,
                           bounds: CGRect(x: 0, y: 0, width: width, height: height),
                           format: .RGBA8, colorSpace: sRGB)
        }
        return Samples(bytes: bytes, width: width, height: height)
    }

    struct Tone {
        var low: [Double]
        var high: [Double]
        var monochrome: Bool
    }

    static func tone(_ sample: Samples) -> Tone {
        var channels = Array(repeating: [Int](repeating: 0, count: 256), count: 3)
        var chroma = [Double](repeating: 0, count: 2)
        var squared = chroma
        let total = sample.width * sample.height
        for offset in stride(from: 0, to: total * 4, by: 4) {
            let r = Int(sample.bytes[offset]), g = Int(sample.bytes[offset + 1]), b = Int(sample.bytes[offset + 2])
            channels[0][r] += 1
            channels[1][g] += 1
            channels[2][b] += 1
            for (i, value) in [Double(r - g), Double(b - g)].enumerated() {
                chroma[i] += value
                squared[i] += value * value
            }
        }
        func percentile(_ histogram: [Int], fraction: Double) -> Double {
            let target = max(1, Int(Double(total) * fraction))
            var count = 0
            for (i, value) in histogram.enumerated() {
                count += value
                if count >= target { return Double(i) / 255 }
            }
            return 1
        }
        let monochrome = chroma.indices.allSatisfy {
            squared[$0] / Double(total) - pow(chroma[$0] / Double(total), 2) < 125
        }
        return Tone(low: channels.map { percentile($0, fraction: 0.025) },
                    high: channels.map { percentile($0, fraction: 0.975) }, monochrome: monochrome)
    }

    static func restore(_ image: CIImage, strength: Double) -> CIImage {
        let strength = min(1, max(0, strength))
        guard strength > 0 else { return image }
        let tone = tone(samples(image))
        let pivot = 0.48
        let lows = tone.monochrome ? [Double](repeating: tone.low[1], count: 3) : tone.low
        let highs = tone.monochrome ? [Double](repeating: tone.high[1], count: 3) : tone.high
        // 2026-11-18 商店截图「修复后」整片发白：旧算法不管原图多亮都把高光拉到 0.94、偏移又被截断，天空 0.80 → 0.95+。
        // 改为白平衡式拉伸：三个通道的 2.5% 高光对齐到同一个白点（去偏黄），白点只比原图最亮通道高 0.04；暗部拉到 0.055 恢复对比
        let black = 0.055
        let white = min(0.94, (highs.max() ?? 0.9) + 0.04)
        let gains = lows.indices.map { i -> Double in
            if tone.monochrome { return min(1.6, max(1, 0.88 / max(0.12, highs[i] - lows[i]))) }
            return min(1.6, max(0.8, (white - black) / max(0.12, highs[i] - lows[i])))
        }
        let bias = lows.indices.map { i -> Double in
            if tone.monochrome { return (1 - gains[i]) * pivot }
            return black - lows[i] * gains[i]
        }
        var result = image.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: 1 + (gains[0] - 1) * strength, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: 1 + (gains[1] - 1) * strength, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: 1 + (gains[2] - 1) * strength, w: 0),
            "inputBiasVector": CIVector(x: bias[0] * strength, y: bias[1] * strength, z: bias[2] * strength, w: 0)
        ])
        if !tone.monochrome {
            result = result.applyingFilter("CIHighlightShadowAdjust", parameters: [
                "inputShadowAmount": 0.15 * strength, "inputHighlightAmount": 1 - 0.08 * strength
            ]).applyingFilter("CIVibrance", parameters: ["inputAmount": 0.17 * strength])
        }
        return result.applyingFilter("CISharpenLuminance", parameters: ["inputSharpness": 0.19 * strength])
            .cropped(to: image.extent)
    }

    static func restore2(_ image: CIImage, strength: Double) -> CIImage {
        let strength = min(1, max(0, strength))
        guard strength > 0 else { return image }
        let tone = tone(samples(image))
        let pivot = 0.48
        let lows = tone.monochrome ? [Double](repeating: tone.low[1], count: 3) : tone.low
        let highs = tone.monochrome ? [Double](repeating: tone.high[1], count: 3) : tone.high
        // 2026-11-18 商店截图「修复后」整片发白：旧算法不管原图多亮都把高光拉到 0.94、偏移又被截断，天空 0.80 → 0.95+。
        // 改为白平衡式拉伸：三个通道的 2.5% 高光对齐到同一个白点（去偏黄），白点只比原图最亮通道高 0.04；暗部拉到 0.055 恢复对比
        let black = 0.055
        let white = min(0.94, (highs.max() ?? 0.9) + 0.04)
        let gains = lows.indices.map { i -> Double in
            if tone.monochrome { return min(1.6, max(1, 0.88 / max(0.12, highs[i] - lows[i]))) }
            return min(1.6, max(0.8, (white - black) / max(0.12, highs[i] - lows[i])))
        }
        let bias = lows.indices.map { i -> Double in
            // probe: map each channel's mid (low+high)/2 to the target mid, so a capped gain can't push the channel off neutral
            let mid = tone.monochrome ? pivot : (black + white) / 2
            return mid - gains[i] * (lows[i] + highs[i]) / 2
        }
        var result = image.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: 1 + (gains[0] - 1) * strength, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: 1 + (gains[1] - 1) * strength, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: 1 + (gains[2] - 1) * strength, w: 0),
            "inputBiasVector": CIVector(x: bias[0] * strength, y: bias[1] * strength, z: bias[2] * strength, w: 0)
        ])
        if !tone.monochrome {
            result = result.applyingFilter("CIHighlightShadowAdjust", parameters: [
                "inputShadowAmount": 0.15 * strength, "inputHighlightAmount": 1 - 0.08 * strength
            ]).applyingFilter("CIVibrance", parameters: ["inputAmount": 0.17 * strength])
        }
        return result.applyingFilter("CISharpenLuminance", parameters: ["inputSharpness": 0.19 * strength])
            .cropped(to: image.extent)
    }

    static func zero(_ image: CIImage) -> CIImage {
        image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
    }

    static func reduced(_ image: CIImage, limit: CGFloat) -> CIImage {
        let ratio = min(1, limit / max(image.extent.width, image.extent.height))
        return zero(image).transformed(by: CGAffineTransform(scaleX: ratio, y: ratio))
    }
}

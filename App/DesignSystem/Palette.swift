import SwiftUI
import UIKit

extension Color {
    init(light: UInt32, dark: UInt32) {
        self.init(uiColor: UIColor { UIColor(hex: $0.userInterfaceStyle == .dark ? dark : light) })
    }
}

extension UIColor {
    convenience init(hex: UInt32) {
        self.init(red: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

/// Colors taken from a cover, adjusted so text drawn with them stays readable.
struct CoverPalette: Hashable, Sendable {
    /// Hue and saturation of the cover's strongest color.
    let hue: Double
    let saturation: Double

    /// For text, icons and buttons.
    var tint: Color {
        let (light, dark) = (Self.readable(hue, saturation, onDark: false), Self.readable(hue, saturation, onDark: true))
        return Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? dark : light })
    }

    /// For the wash behind the header.
    var backdrop: Color {
        let (h, s) = (hue, saturation)
        return Color(uiColor: UIColor {
            $0.userInterfaceStyle == .dark ? UIColor(hue: h, saturation: min(s, 0.7), brightness: 0.34, alpha: 1)
                : UIColor(hue: h, saturation: min(s, 0.32), brightness: 0.96, alpha: 1)
        })
    }

    static func contrast(_ a: UIColor, _ b: UIColor) -> Double {
        func luminance(_ color: UIColor) -> Double {
            var (r, g, b, a): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
            color.getRed(&r, green: &g, blue: &b, alpha: &a)
            func linear(_ v: CGFloat) -> Double { v <= 0.04045 ? Double(v) / 12.92 : pow((Double(v) + 0.055) / 1.055, 2.4) }
            return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
        }
        let (x, y) = (luminance(a), luminance(b))
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }

    /// Lightens or darkens the color until it reaches a 4.5:1 contrast with the page, including the tinted header.
    static func readable(_ hue: Double, _ saturation: Double, onDark: Bool) -> UIColor {
        let page = onDark ? UIColor(hue: hue, saturation: min(saturation, 0.7), brightness: 0.34, alpha: 1)
            : UIColor(hue: hue, saturation: min(saturation, 0.32), brightness: 0.96, alpha: 1)
        var (s, b) = onDark ? (min(saturation, 0.6), 0.85) : (saturation, 0.7)
        var color = UIColor(hue: hue, saturation: s, brightness: b, alpha: 1)
        for _ in 0..<40 where contrast(color, page) < 4.5 {
            if onDark {
                if b < 1 { b = min(1, b + 0.05) } else { s = max(0, s - 0.05) }
            } else { b = max(0, b - 0.03) }
            color = UIColor(hue: hue, saturation: s, brightness: b, alpha: 1)
        }
        return color
    }

    /// Picks the most prominent colorful hue. Nil for covers that are close to gray.
    static func extract(from image: UIImage) -> CoverPalette? {
        guard let cgImage = image.cgImage else { return nil }
        let size = 32
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: size, height: size))
            return true
        }
        guard drawn else { return nil }
        var weights = [Double](repeating: 0, count: 24)
        var sums = [(x: Double, y: Double, s: Double)](repeating: (0, 0, 0), count: 24)
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let (r, g, b) = (Double(pixels[i]) / 255, Double(pixels[i + 1]) / 255, Double(pixels[i + 2]) / 255)
            let (high, low) = (max(r, g, b), min(r, g, b))
            let spread = high - low
            guard high > 0.15, spread / high > 0.18 else { continue }
            var hue = high == r ? (g - b) / spread : high == g ? 2 + (b - r) / spread : 4 + (r - g) / spread
            hue = (hue < 0 ? hue + 6 : hue) / 6
            let s = spread / high, weight = s * high
            let bucket = min(23, Int(hue * 24))
            weights[bucket] += weight
            sums[bucket].x += cos(hue * 2 * .pi) * weight
            sums[bucket].y += sin(hue * 2 * .pi) * weight
            sums[bucket].s += s * weight
        }
        // Neighboring buckets count together, so a hue on a boundary isn't split.
        func total(_ i: Int) -> Double { weights[i] + 0.5 * (weights[(i + 1) % 24] + weights[(i + 23) % 24]) }
        guard let best = (0..<24).max(by: { total($0) < total($1) }), weights[best] > 8 else { return nil }
        let angle = atan2(sums[best].y, sums[best].x) / (2 * .pi)
        return CoverPalette(hue: angle < 0 ? angle + 1 : angle, saturation: min(0.9, max(0.4, sums[best].s / weights[best])))
    }
}

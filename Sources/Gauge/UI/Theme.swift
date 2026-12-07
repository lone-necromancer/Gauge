import SwiftUI
import AppKit

extension NSColor {
    convenience init(hex: UInt32) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                  green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255,
                  alpha: 1)
    }
}

extension Color {
    /// A color with separate, validated steps for light and dark appearance.
    static func adaptive(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(hex: dark) : NSColor(hex: light)
        })
    }
}

/// Categorical palette (fixed order, validated for color-vision deficiency in light and dark).
enum Palette {
    static let blue = Color.adaptive(light: 0x257de0, dark: 0x338ced)
    static let orange = Color.adaptive(light: 0xf47230, dark: 0xe76624)
    static let aqua = Color.adaptive(light: 0x00b894, dark: 0x00a888)
    static let yellow = Color.adaptive(light: 0xf2a600, dark: 0xd28e05)
    static let magenta = Color.adaptive(light: 0xee7fac, dark: 0xe24d8b)
    static let green = Color.adaptive(light: 0x008a17, dark: 0x0aac23)
    static let violet = Color.adaptive(light: 0x6a4ce2, dark: 0x9887ef)
    static let red = Color.adaptive(light: 0xec4647, dark: 0xeb6263)

    static let series: [Color] = [blue, orange, aqua, yellow, magenta, green, violet, red]
    static let other = Color.adaptive(light: 0xb4b4b4, dark: 0x5a5a5a)

    // Metric identities — one hue per metric everywhere in the app.
    static let cpu = blue
    static let gpu = orange
    static let memory = aqua
    static let network = violet
    static let energy = yellow

    // Status (reserved, always paired with an icon + label).
    static let good = Color.adaptive(light: 0x0b8a3a, dark: 0x30c060)
    static let warning = Color.adaptive(light: 0xc98a00, dark: 0xf0b429)
    static let critical = Color.adaptive(light: 0xd12f2f, dark: 0xff6b6b)
}

enum Format {
    static func percent(_ value: Double) -> String {
        if value <= 0 { return "0%" }
        if value < 0.1 { return "<0.1%" }
        if value < 10 { return String(format: "%.1f%%", value) }
        return String(format: "%.0f%%", value)
    }

    static func bytes(_ value: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(value), countStyle: .memory)
    }

    static func rate(_ bytesPerSecond: Double) -> String {
        if bytesPerSecond < 1 { return "0 B/s" }
        return ByteCountFormatter.string(fromByteCount: Int64(bytesPerSecond), countStyle: .file) + "/s"
    }

    static func watts(_ value: Double) -> String {
        if value < 0.01 { return "0 W" }
        if value < 10 { return String(format: "%.2f W", value) }
        return String(format: "%.1f W", value)
    }
}

/// App icons, cached by bundle path.
final class IconCache {
    static let shared = IconCache()
    private var cache: [String: NSImage] = [:]
    private lazy var generic: NSImage = NSWorkspace.shared.icon(for: .unixExecutable)

    func icon(for path: String?) -> NSImage {
        guard let path else { return generic }
        if let image = cache[path] { return image }
        let image = NSWorkspace.shared.icon(forFile: path)
        cache[path] = image
        return image
    }
}

struct AppIcon: View {
    let path: String?
    var size: CGFloat = 20
    var body: some View {
        Image(nsImage: IconCache.shared.icon(for: path))
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
    }
}

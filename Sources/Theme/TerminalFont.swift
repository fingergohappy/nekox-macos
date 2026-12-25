import AppKit

/// The font the terminal draws with, for text that has to look the same outside of it.
enum TerminalFont {
    static let family = "SF Mono"

    /// Regular, bold, italic, bold italic.
    static func faces(ofSize size: CGFloat) -> [NSFont] {
        // Ghostty only finds SF Mono when it is installed. Otherwise it draws with its own JetBrains Mono.
        let isInstalled = NSFontManager.shared.availableMembers(ofFontFamily: family) != nil
        let bundled = isInstalled ? [] : files.compactMap { file in
            (CTFontManagerCreateFontDescriptorsFromURL(file as CFURL) as? [CTFontDescriptor])?.first
                .map { CTFontCreateWithFontDescriptor($0, size, nil) as NSFont }
        }
        if bundled.count == 4 { return bundled }
        let upright = [NSFont.Weight.regular, .bold].map { NSFont.monospacedSystemFont(ofSize: size, weight: $0) }
        return upright + upright.map { NSFontManager.shared.convert($0, toHaveTrait: .italicFontMask) }
    }

    private static let files = ["Regular", "Bold", "Italic", "BoldItalic"].compactMap { name in
        Bundle.main.url(forResource: "JetBrainsMono-" + name, withExtension: "ttf", subdirectory: "Fonts")
            ?? Bundle.main.url(forResource: "JetBrainsMono-" + name, withExtension: "ttf")
    }
}

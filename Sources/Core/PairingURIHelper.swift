import AppKit
import CoreImage
import Foundation

public struct PairingPayload: Equatable, Sendable {
    public var url: String
    public var token: String
    public var name: String
    public var quicPort: Int?

    public init(url: String, token: String, name: String, quicPort: Int? = nil) {
        self.url = url
        self.token = token
        self.name = name
        self.quicPort = quicPort
    }
}

public enum PairingURIHelper {
    private static let qrContext = CIContext(options: [.useSoftwareRenderer: false])

    public static func buildURI(from payload: PairingPayload) -> URL? {
        let cleanURL = payload.url
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let cleanToken = payload.token.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanName = payload.name.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !cleanURL.isEmpty, !cleanToken.isEmpty else {
            return nil
        }
        guard let parsedURL = URL(string: cleanURL),
              let scheme = parsedURL.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = parsedURL.host,
              !host.isEmpty else {
            return nil
        }

        let resolvedName = cleanName.isEmpty ? host : cleanName
        var queryItems: [URLQueryItem] = [
            URLQueryItem(name: "url", value: cleanURL),
            URLQueryItem(name: "token", value: cleanToken),
            URLQueryItem(name: "name", value: resolvedName),
        ]
        if let port = payload.quicPort, (1 ... 65535).contains(port) {
            queryItems.append(URLQueryItem(name: "quicPort", value: String(port)))
        }

        var components = URLComponents()
        components.scheme = "siligo"
        components.host = "pair"
        components.queryItems = queryItems
        return components.url
    }

    public static func parse(_ uriString: String) -> PairingPayload? {
        let trimmed = uriString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let uri = URL(string: trimmed) else {
            return nil
        }
        return parse(uri)
    }

    public static func parse(_ uri: URL) -> PairingPayload? {
        guard uri.scheme?.lowercased() == "siligo",
              uri.host?.lowercased() == "pair",
              let components = URLComponents(url: uri, resolvingAgainstBaseURL: false),
              let items = components.queryItems else {
            return nil
        }

        let dict = Dictionary(
            items.compactMap { item in
                item.value.map { (item.name, $0) }
            },
            uniquingKeysWith: { _, last in last }
        )

        guard let rawURL = dict["url"]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawURL.isEmpty,
              let rawToken = dict["token"]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawToken.isEmpty else {
            return nil
        }

        let cleanURL = rawURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let hostName = URL(string: cleanURL)?.host ?? "Hub"
        let rawName = dict["name"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let name = rawName.isEmpty ? hostName : rawName
        let quicPort = dict["quicPort"]
            .flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            .flatMap { (1 ... 65535).contains($0) ? $0 : nil }

        return PairingPayload(
            url: cleanURL,
            token: rawToken,
            name: name,
            quicPort: quicPort
        )
    }

    public static func extractQuicPort(from quicAddr: String) -> Int? {
        let trimmed = quicAddr.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let colonIndex = trimmed.lastIndex(of: ":") else {
            return nil
        }
        let portString = trimmed[trimmed.index(after: colonIndex)...]
        guard let port = Int(portString), (1 ... 65535).contains(port) else {
            return nil
        }
        return port
    }

    public static func buildQuicAddr(fromURL urlString: String, quicPort: Int?) -> String? {
        guard let port = quicPort, (1 ... 65535).contains(port) else {
            return nil
        }
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let host = URL(string: trimmed)?.host, !host.isEmpty else {
            return nil
        }
        let cleanHost = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        guard !cleanHost.isEmpty else {
            return nil
        }
        if cleanHost.contains(":") {
            return "[\(cleanHost)]:\(port)"
        }
        return "\(cleanHost):\(port)"
    }

    public static func generateQRCodeImage(for text: String, dimension: CGFloat = 220) -> NSImage? {
        guard !text.isEmpty, dimension > 0, let data = text.data(using: .utf8) else {
            return nil
        }
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else {
            return nil
        }
        filter.setValue(data, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let outputImage = filter.outputImage,
              let cgImage = qrContext.createCGImage(outputImage, from: outputImage.extent) else {
            return nil
        }

        let targetSize = NSSize(width: dimension, height: dimension)
        let image = NSImage(size: targetSize, flipped: false) { rect in
            guard let context = NSGraphicsContext.current else {
                return false
            }
            context.imageInterpolation = .none
            NSColor.white.setFill()
            rect.fill()
            NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
                .draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1.0)
            return true
        }
        image.isTemplate = false
        return image
    }
}

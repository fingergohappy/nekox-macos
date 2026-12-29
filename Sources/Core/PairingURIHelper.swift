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
    /// The links Nekox makes.
    private static let ownScheme = "nekox"
    /// The links Nekox reads. Axon and older versions still make `siligo` ones.
    private static let knownSchemes: Set<String> = [ownScheme, "siligo"]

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
        components.scheme = ownScheme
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
        guard let scheme = uri.scheme?.lowercased(), knownSchemes.contains(scheme),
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

    public static func parseFirstPairingURI(in output: String) -> PairingPayload? {
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            if looksLikePairing(line), let parsed = parse(line) {
                return parsed
            }
            for token in line.split(whereSeparator: \.isWhitespace) {
                let candidate = token.trimmingCharacters(in: CharacterSet(charactersIn: "\"'<>"))
                if looksLikePairing(candidate), let parsed = parse(candidate) {
                    return parsed
                }
            }
        }
        return nil
    }

    private static func looksLikePairing(_ text: String) -> Bool {
        let text = text.lowercased()
        return knownSchemes.contains { text.hasPrefix("\($0)://pair") }
    }

    public static func discoverLocalAxonPairing() async -> PairingPayload? {
        await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let candidates = [
                fm.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/axon").path,
                "/opt/homebrew/bin/axon",
                "/usr/local/bin/axon",
            ]
            let executablePath: String
            let arguments: [String]
            if let found = candidates.first(where: { fm.isExecutableFile(atPath: $0) }) {
                executablePath = found
                arguments = ["pair"]
            } else {
                executablePath = "/usr/bin/env"
                arguments = ["axon", "pair"]
            }

            let process = Process()
            process.executableURL = URL(fileURLWithPath: executablePath)
            process.arguments = arguments
            let stdoutPipe = Pipe()
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = stdoutPipe
            process.standardError = FileHandle.nullDevice

            do {
                try process.run()
            } catch {
                return nil
            }
            let data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0,
                  let output = String(data: data, encoding: .utf8) else {
                return nil
            }
            return parseFirstPairingURI(in: output)
        }.value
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
        guard let outputImage = filter.outputImage else {
            return nil
        }
        let extent = outputImage.extent
        guard extent.width > 0, extent.height > 0 else {
            return nil
        }
        let scale = max(1, floor((dimension * 2.0) / max(extent.width, extent.height)))
        let scaled = outputImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cgImage = qrContext.createCGImage(scaled, from: scaled.extent) else {
            return nil
        }
        let image = NSImage(cgImage: cgImage, size: NSSize(width: dimension, height: dimension))
        image.isTemplate = false
        return image
    }
}

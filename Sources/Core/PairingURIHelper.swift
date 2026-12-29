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

/// Why `axon pair` gave no link.
enum PairingFailure: Error, Equatable {
    /// In the words of the command.
    case said(String)
    /// It said nothing, or something that nobody should see.
    case silent
    case timedOut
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

    static func discoverLocalAxonPairing() async -> Result<PairingPayload, PairingFailure> {
        let candidates = [
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/axon").path,
            "/opt/homebrew/bin/axon",
            "/usr/local/bin/axon",
        ]
        guard let found = candidates.first(where: FileManager.default.isExecutableFile(atPath:)) else {
            return await runPairing("/usr/bin/env", ["axon", "pair"])
        }
        return await runPairing(found, ["pair"])
    }

    static func runPairing(_ path: String, _ arguments: [String], timeout: TimeInterval = 5) async -> Result<PairingPayload, PairingFailure> {
        do {
            let output = try await CommandRun.run(path, arguments, timeout: timeout)
            if output.status == 0, let payload = parseFirstPairingURI(in: output.text) { return .success(payload) }
            return .failure(reason(in: output.errors).map(PairingFailure.said) ?? .silent)
        } catch CommandRun.Failure.timedOut {
            return .failure(.timedOut)
        } catch let CommandRun.Failure.notStarted(text) {
            return .failure(.said(text))
        } catch {
            return .failure(.silent)
        }
    }

    /// One line out of what a command wrote as its error. Nil if any of it looks like a link or a token.
    static func reason(in text: String) -> String? {
        guard !mayHoldSecret(text) else { return nil }
        var lines = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            // The parser of the config quotes the line it does not like, whatever is in it.
            .filter { !$0.isEmpty && $0 != "Caused by:" && $0.range(of: #"^\d*\s*\|"#, options: .regularExpression) == nil }
        if let first = lines.first, first.lowercased().hasPrefix("error: ") { lines[0] = String(first.dropFirst(7)) }
        let line = lines.joined(separator: ": ")
        guard !line.isEmpty else { return nil }
        return line.count > 200 ? line.prefix(199) + "…" : line
    }

    /// The name of a field, as in "requires auth_token", is no secret, and neither is `auth_token = "<your token>"`.
    private static func mayHoldSecret(_ text: String) -> Bool {
        let name = #"(?:token|secret|passw(?:or)?d|api_?key)s?["'`]?"#
        let value = #"(?!["'`]?<)\S"#
        // Folded lines are put together again.
        let joined = text.replacingOccurrences(of: #"[ \t]*\R\s*"#, with: "", options: .regularExpression)
        let isLink = [#"(?:nekox|siligo)\s*:"#, #"://pair"#, #"://[^/\s]*@"#]
        let isValue = [
            name + #"\s*="# + #"\s*"# + value,
            name + #"[ \t]*:[ \t]*"# + value,
            #"bearer\s*[:=]?\s*(?!token|auth)"# + value,
            // The next word has a number in it or is very long.
            name + #"[:\s]\s*["'`]?(?=\S*\d|\S{16})[^\s<]"#,
            // So does no word of a sentence. A path or a host has other characters in between.
            #"(?<![\w+=%-])(?=[\w+=%-]*\d)(?=[\w+=%-]*[a-z])[\w+=%-]{20,}"#,
        ]
        return [text, joined].contains { text in
            (isLink + isValue).contains { text.range(of: $0, options: [.regularExpression, .caseInsensitive]) != nil }
        }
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

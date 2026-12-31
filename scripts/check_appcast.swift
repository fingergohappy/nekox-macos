// check_appcast.swift APP APPCAST DMG URL: whether APPCAST offers just this DMG at this address, with the version of APP, and whether
// the signature fits to the key that is in APP.
import CryptoKit
import Foundation

let arguments = Array(CommandLine.arguments.dropFirst())
func fail(_ text: String) -> Never {
    FileHandle.standardError.write(Data("check_appcast.swift: \(text)\n".utf8))
    exit(1)
}
guard arguments.count == 4 else { fail("APP APPCAST DMG URL") }
guard let info = NSDictionary(contentsOfFile: arguments[0] + "/Contents/Info.plist"),
      let raw = (info["SUPublicEDKey"] as? String).flatMap({ Data(base64Encoded: $0) }),
      let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw)
else { fail("the app has no key") }
guard let appcast = try? XMLDocument(contentsOf: URL(filePath: arguments[1])), let dmg = FileManager.default.contents(atPath: arguments[2]) else {
    fail("cannot read the files")
}
let items = (try? appcast.nodes(forXPath: "/rss/channel/item")) ?? []
let enclosures = ((try? appcast.nodes(forXPath: "/rss/channel/item/enclosure")) ?? []).compactMap { $0 as? XMLElement }
guard items.count == 1, enclosures.count == 1, let offer = enclosures.first else { fail("there is not just one package") }
func value(_ name: String) -> String? { offer.attribute(forName: name)?.stringValue }
guard value("url") == arguments[3] else { fail("another address: \(value("url") ?? "")") }
guard value("length") == String(dmg.count) else { fail("another length") }
guard let signature = value("sparkle:edSignature").flatMap({ Data(base64Encoded: $0) }) else { fail("there is no signature") }
guard key.isValidSignature(signature, for: dmg) else { fail("the signature is wrong") }
// Nekox refuses a list without this, and older tools of Sparkle do not write it.
let bundle = (try? appcast.nodes(forXPath: "/rss/channel/*[name()='sparkle:bundleIdentifier']"))?.first?.stringValue
guard let bundle, bundle == info["CFBundleIdentifier"] as? String else { fail("the list is not for this app") }
let version = (items[0] as? XMLElement)?.elements(forName: "sparkle:version").first?.stringValue ?? value("sparkle:version")
guard let version, version == info["CFBundleVersion"] as? String, (Int(version) ?? 0) > 1 else { fail("another version") }

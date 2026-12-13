// Prints where the App Store versions stand: state, attached build, screenshot sets per platform, and the
// newest builds with their Beta App Review state.
//
// Usage: swift scripts/appstore-status.swift <key-id> <issuer-id> <key.p8> <bundle-id>
import CryptoKit
import Foundation

let a = CommandLine.arguments
guard a.count >= 5 else { print("usage: appstore-status.swift <key-id> <issuer-id> <key.p8> <bundle-id>"); exit(2) }
let key = try P256.Signing.PrivateKey(pemRepresentation: String(contentsOfFile: a[3], encoding: .utf8))
func b64(_ d: Data) -> String {
    d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
}
func token() throws -> String {
    let now = Int(Date().timeIntervalSince1970)
    let h = try JSONSerialization.data(withJSONObject: ["alg": "ES256", "kid": a[1], "typ": "JWT"])
    let p = try JSONSerialization.data(withJSONObject: ["iss": a[2], "iat": now, "exp": now + 900, "aud": "appstoreconnect-v1"])
    let input = b64(h) + "." + b64(p)
    return input + "." + b64(try key.signature(for: Data(input.utf8)).rawRepresentation)
}
func get(_ path: String) async throws -> [String: Any] {
    var r = URLRequest(url: URL(string: "https://api.appstoreconnect.apple.com" + path)!)
    r.setValue("Bearer " + (try token()), forHTTPHeaderField: "Authorization")
    let (d, _) = try await URLSession.shared.data(for: r)
    return (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
}
func items(_ j: [String: Any]) -> [[String: Any]] { j["data"] as? [[String: Any]] ?? [] }
func attrs(_ i: [String: Any]) -> [String: Any] { i["attributes"] as? [String: Any] ?? [:] }

guard let app = items(try await get("/v1/apps?filter[bundleId]=\(a[4])")).first, let appID = app["id"] as? String else {
    print("No app"); exit(1)
}
for version in items(try await get("/v1/apps/\(appID)/appStoreVersions?limit=10")) {
    guard let id = version["id"] as? String else { continue }
    let info = attrs(version)
    let build = (try? await get("/v1/appStoreVersions/\(id)/build"))?["data"] as? [String: Any]
    let localizations = items(try await get("/v1/appStoreVersions/\(id)/appStoreVersionLocalizations"))
    var shots: [String] = []
    if let en = localizations.first(where: { attrs($0)["locale"] as? String == "en-US" }), let enID = en["id"] as? String {
        for set in items(try await get("/v1/appStoreVersionLocalizations/\(enID)/appScreenshotSets")) {
            guard let setID = set["id"] as? String else { continue }
            let count = items(try await get("/v1/appScreenshotSets/\(setID)/appScreenshots")).count
            shots.append("\(attrs(set)["screenshotDisplayType"] ?? "?")×\(count)")
        }
    }
    print("\(info["platform"] ?? "?") \(info["versionString"] ?? "?"): \(info["appStoreState"] ?? "?") · build \(build.map { attrs($0)["version"] ?? "?" } ?? "none") · \(localizations.count) languages · screenshots \(shots.joined(separator: ", "))")
}
for build in items(try await get("/v1/builds?filter[app]=\(appID)&sort=-uploadedDate&limit=6&include=preReleaseVersion,buildBetaDetail")) {
    let info = attrs(build)
    let detail = ((build["relationships"] as? [String: Any])?["buildBetaDetail"] as? [String: Any])?["data"] as? [String: Any]
    var external = "?"
    if let detailID = detail?["id"] as? String {
        external = attrs((try await get("/v1/buildBetaDetails/\(detailID)"))["data"] as? [String: Any] ?? [:])["externalBuildState"] as? String ?? "?"
    }
    print("build \(info["version"] ?? "?") \(info["processingState"] ?? "?") · TestFlight external: \(external) · uploaded \(info["uploadedDate"] ?? "?")")
}

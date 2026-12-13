// Hands the newest uploaded builds to TestFlight's external groups: waits until App Store Connect has processed
// each platform's newest build, adds it to every external beta group of the app and submits it for Beta App Review
// (external testers only get a build once that review passed). Never submits the app itself for App Review.
//
// Usage: swift scripts/testflight-distribute.swift <key-id> <issuer-id> <key.p8> <bundle-id> [notes.md]
// Optional environment: PLATFORMS (default "IOS,MAC_OS,TV_OS"), WAIT_MINUTES (default 60), SINCE (ISO 8601; only builds
// uploaded after it count — `make upload` passes the time the upload started).
import CryptoKit
import Foundation

let arguments = CommandLine.arguments
guard arguments.count >= 5 else {
    print("usage: testflight-distribute.swift <key-id> <issuer-id> <key.p8> <bundle-id> [what to test]")
    exit(2)
}
let keyID = arguments[1], issuerID = arguments[2], keyPath = arguments[3], bundleID = arguments[4]
/// "What to Test" per locale, from a notes file with one `## <locale>` section each (docs/AppStore/testflight.md).
let notesByLocale: [(String, String)] = {
    guard arguments.count > 5, let text = try? String(contentsOfFile: arguments[5], encoding: .utf8) else { return [] }
    var result: [(String, String)] = []
    var locale: String?
    var lines: [String] = []
    func flush() {
        if let locale, case let body = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines),
           !body.isEmpty { result.append((locale, body)) }
    }
    for line in text.components(separatedBy: "\n") {
        if line.hasPrefix("## ") {
            flush()
            locale = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
            lines = []
        } else if locale != nil {
            lines.append(line)
        }
    }
    flush()
    return result
}()
let environment = ProcessInfo.processInfo.environment
let platforms = (environment["PLATFORMS"] ?? "IOS,MAC_OS,TV_OS").split(separator: ",").map(String.init)
let waitMinutes = Double(environment["WAIT_MINUTES"] ?? "60") ?? 60
/// EXTERNAL=0: internal groups only (no external groups, no Beta App Review); the notes are set either way.
let includesExternal = environment["EXTERNAL"] != "0"
let iso = ISO8601DateFormatter()
let since = environment["SINCE"].flatMap { iso.date(from: $0) }

struct APIError: Error, CustomStringConvertible { let description: String }

// MARK: Auth

let signingKey: P256.Signing.PrivateKey
do {
    signingKey = try P256.Signing.PrivateKey(pemRepresentation: String(contentsOfFile: keyPath, encoding: .utf8))
} catch {
    print("Can't read the API key at \(keyPath): \(error)")
    exit(1)
}

func base64URL(_ data: Data) -> String {
    data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
}

func token() throws -> String {
    let now = Int(Date().timeIntervalSince1970)
    let header = try JSONSerialization.data(withJSONObject: ["alg": "ES256", "kid": keyID, "typ": "JWT"])
    let payload = try JSONSerialization.data(withJSONObject: [
        "iss": issuerID, "iat": now, "exp": now + 15 * 60, "aud": "appstoreconnect-v1",
    ])
    let input = base64URL(header) + "." + base64URL(payload)
    let signature = try signingKey.signature(for: Data(input.utf8))
    return input + "." + base64URL(signature.rawRepresentation)
}

// MARK: Requests

@discardableResult
func request(_ method: String, _ path: String, body: [String: Any]? = nil) async throws -> [String: Any] {
    var request = URLRequest(url: URL(string: "https://api.appstoreconnect.apple.com" + path)!)
    request.httpMethod = method
    request.setValue("Bearer " + (try token()), forHTTPHeaderField: "Authorization")
    if let body {
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
    }
    let (data, response) = try await URLSession.shared.data(for: request)
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    guard (200..<300).contains(status) else {
        let text = String(decoding: data, as: UTF8.self)
        throw APIError(description: "\(method) \(path) → HTTP \(status): \(text)")
    }
    if data.isEmpty { return [:] }
    return (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
}

func items(_ json: [String: Any]) -> [[String: Any]] { json["data"] as? [[String: Any]] ?? [] }
func attributes(_ item: [String: Any]) -> [String: Any] { item["attributes"] as? [String: Any] ?? [:] }
func query(_ value: String) -> String { value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? value }

// MARK: Steps

func appID() async throws -> String {
    guard let app = items(try await request("GET", "/v1/apps?filter[bundleId]=\(query(bundleID))")).first,
          let id = app["id"] as? String else { throw APIError(description: "No app with bundle ID \(bundleID).") }
    return id
}

/// The platform's newest build, once processed (`VALID`); waits for it to appear and to finish processing.
func processedBuild(app: String, platform: String) async throws -> [String: Any] {
    let deadline = Date().addingTimeInterval(waitMinutes * 60)
    var lastState = ""
    while Date() < deadline {
        let path = "/v1/builds?filter[app]=\(app)&filter[preReleaseVersion.platform]=\(platform)&sort=-uploadedDate&limit=1"
        if let build = items(try await request("GET", path)).first {
            let info = attributes(build)
            let uploaded = (info["uploadedDate"] as? String).flatMap { iso.date(from: $0) } ?? .distantPast
            let state = info["processingState"] as? String ?? "?"
            if let since, uploaded < since {
                state != lastState ? print("\(platform): waiting for the new build to appear…") : ()
                lastState = "old"
            } else if state == "VALID" {
                return build
            } else if state == "FAILED" || state == "INVALID" {
                throw APIError(description: "\(platform): build \(info["version"] ?? "?") is \(state).")
            } else if state != lastState {
                print("\(platform): build \(info["version"] ?? "?") is \(state.lowercased())…")
                lastState = state
            }
        }
        try await Task.sleep(for: .seconds(30))
    }
    throw APIError(description: "\(platform): no processed build after \(Int(waitMinutes)) minutes.")
}

func distribute(build: [String: Any], app: String, platform: String) async throws {
    guard let buildID = build["id"] as? String else { return }
    let version = attributes(build)["version"] ?? "?"

    let localizations = items(try await request("GET", "/v1/builds/\(buildID)/betaBuildLocalizations"))
    for (locale, text) in notesByLocale {
        if let existing = localizations.first(where: { attributes($0)["locale"] as? String == locale }),
           let id = existing["id"] as? String {
            try await request("PATCH", "/v1/betaBuildLocalizations/\(id)", body: [
                "data": ["type": "betaBuildLocalizations", "id": id, "attributes": ["whatsNew": text]],
            ])
        } else {
            try await request("POST", "/v1/betaBuildLocalizations", body: [
                "data": [
                    "type": "betaBuildLocalizations",
                    "attributes": ["locale": locale, "whatsNew": text],
                    "relationships": ["build": ["data": ["type": "builds", "id": buildID]]],
                ],
            ])
        }
    }

    // Internal groups too: without "automatic distribution" they only get builds assigned to them, and their
    // testers can install right away (no Beta App Review).
    let groups = items(try await request("GET", "/v1/betaGroups?filter[app]=\(app)&limit=50"))
    guard !includesExternal || groups.contains(where: { attributes($0)["isInternalGroup"] as? Bool == false }) else {
        throw APIError(description: "The app has no external TestFlight group.")
    }
    for group in groups {
        guard let groupID = group["id"] as? String else { continue }
        if !includesExternal, attributes(group)["isInternalGroup"] as? Bool == false { continue }
        // Internal groups with access to all builds get every build anyway and refuse an assignment.
        if attributes(group)["hasAccessToAllBuilds"] as? Bool == true { continue }
        try await request("POST", "/v1/betaGroups/\(groupID)/relationships/builds", body: [
            "data": [["type": "builds", "id": buildID]],
        ])
        print("\(platform): build \(version) added to \"\(attributes(group)["name"] ?? groupID)\".")
    }

    guard includesExternal else {
        print("\(platform): build \(version) is for internal testers only (EXTERNAL=0).")
        return
    }
    let submission = try await request("GET", "/v1/builds/\(buildID)/betaAppReviewSubmission")
    if submission["data"] is [String: Any] {
        print("\(platform): build \(version) was already submitted for Beta App Review.")
        return
    }
    do {
        try await request("POST", "/v1/betaAppReviewSubmissions", body: [
            "data": [
                "type": "betaAppReviewSubmissions",
                "relationships": ["build": ["data": ["type": "builds", "id": buildID]]],
            ],
        ])
        print("\(platform): build \(version) submitted for Beta App Review.")
    } catch let error as APIError where error.description.contains("ANOTHER_BUILD_IN_REVIEW") {
        // Only one build per version can be in Beta App Review; run `make distribute` again once it is through.
        print("\(platform): build \(version) is in the groups, but another build of this version is still in Beta App Review — run `make distribute` again once that one is approved.")
    } catch {
        print("\(platform): Beta App Review submission failed: \(error)")
        throw error
    }
}

// MARK: Run

var failed = false
do {
    let app = try await appID()
    for platform in platforms {
        do {
            let build = try await processedBuild(app: app, platform: platform)
            try await distribute(build: build, app: app, platform: platform)
        } catch {
            print("\(error)")
            failed = true
        }
    }
} catch {
    print("\(error)")
    failed = true
}
exit(failed ? 1 : 0)

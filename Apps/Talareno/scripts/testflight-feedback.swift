// Prints the newest TestFlight feedback: crash reports (with their crash log) and screenshot feedback.
//
// Usage: swift scripts/testflight-feedback.swift <key-id> <issuer-id> <key.p8> <bundle-id> [count] [output-dir]
// Crash logs are written to <output-dir> (default .build/feedback) as <id>.crash.
import CryptoKit
import Foundation

let arguments = CommandLine.arguments
guard arguments.count >= 5 else {
    print("usage: testflight-feedback.swift <key-id> <issuer-id> <key.p8> <bundle-id> [count] [output-dir]")
    exit(2)
}
let keyID = arguments[1], issuerID = arguments[2], keyPath = arguments[3], bundleID = arguments[4]
let count = arguments.count > 5 ? Int(arguments[5]) ?? 5 : 5
let output = URL(fileURLWithPath: arguments.count > 6 ? arguments[6] : ".build/feedback")

struct APIError: Error, CustomStringConvertible { let description: String }
let signingKey = try P256.Signing.PrivateKey(pemRepresentation: String(contentsOfFile: keyPath, encoding: .utf8))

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
    return input + "." + base64URL(try signingKey.signature(for: Data(input.utf8)).rawRepresentation)
}

func request(_ path: String) async throws -> [String: Any] {
    var request = URLRequest(url: URL(string: path.hasPrefix("http") ? path : "https://api.appstoreconnect.apple.com" + path)!)
    request.setValue("Bearer " + (try token()), forHTTPHeaderField: "Authorization")
    let (data, response) = try await URLSession.shared.data(for: request)
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    guard (200..<300).contains(status) else {
        throw APIError(description: "GET \(path) → HTTP \(status): \(String(decoding: data, as: UTF8.self))")
    }
    return (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
}

func items(_ json: [String: Any]) -> [[String: Any]] { json["data"] as? [[String: Any]] ?? [] }
func attributes(_ item: [String: Any]) -> [String: Any] { item["attributes"] as? [String: Any] ?? [:] }

do {
    guard let app = items(try await request("/v1/apps?filter[bundleId]=\(bundleID)")).first, let appID = app["id"] as? String else {
        throw APIError(description: "No app with bundle ID \(bundleID).")
    }
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

    let crashes = items(try await request("/v1/apps/\(appID)/betaFeedbackCrashSubmissions?sort=-createdDate&limit=\(count)"))
    print("Crash reports: \(crashes.count)")
    for crash in crashes {
        guard let id = crash["id"] as? String else { continue }
        let info = attributes(crash)
        print("— \(info["createdDate"] ?? "?") · \(info["deviceModel"] ?? "?") · \(info["osVersion"] ?? "?") · build \(info["buildBundleId"] ?? "")")
        if let comment = info["comment"] as? String, !comment.isEmpty { print("  comment: \(comment)") }
        if let log = try? await request("/v1/betaFeedbackCrashSubmissions/\(id)/crashLog"),
           let text = attributes((log["data"] as? [String: Any]) ?? [:])["logText"] as? String {
            let file = output.appendingPathComponent("\(id).crash")
            try text.write(to: file, atomically: true, encoding: .utf8)
            print("  log: \(file.path)")
        }
    }

    let shots = items(try await request("/v1/apps/\(appID)/betaFeedbackScreenshotSubmissions?sort=-createdDate&limit=\(count)"))
    print("Screenshot feedback: \(shots.count)")
    for shot in shots {
        let info = attributes(shot)
        print("— \(info["createdDate"] ?? "?") · \(info["deviceModel"] ?? "?") · \(info["comment"] ?? "")")
        // The screenshots themselves (signed URLs that expire), saved next to the crash logs.
        let images = (info["screenshots"] as? [[String: Any]] ?? []).compactMap { $0["url"] as? String }
        for (index, link) in images.enumerated() {
            guard let url = URL(string: link), let id = shot["id"] as? String else { continue }
            let (data, _) = try await URLSession.shared.data(from: url)
            let file = output.appendingPathComponent("\(id)-\(index + 1).png")
            try data.write(to: file)
            print("  screenshot: \(file.path)")
        }
    }
} catch {
    print("✗ \(error)")
    exit(1)
}

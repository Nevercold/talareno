// Sets TestFlight's test information per language: the beta app description (from
// docs/AppStore/testflight-description.md), feedback email and privacy policy URL; the contact and notes for Beta App
// Review (REVIEW_CONTACT="First|Last|+49…|mail", notes from docs/AppStore/review-notes.md); and creates the external
// group "Externe Tester" if the app has none. Never submits anything.
//
// Usage: swift scripts/testflight-app-info.swift <key-id> <issuer-id> <key.p8> <bundle-id> <description.md> <feedback-email>
import CryptoKit
import Foundation

let arguments = CommandLine.arguments
guard arguments.count >= 7 else {
    print("usage: testflight-app-info.swift <key-id> <issuer-id> <key.p8> <bundle-id> <description.md> <feedback-email>")
    exit(2)
}
let keyID = arguments[1], issuerID = arguments[2], bundleID = arguments[4], feedbackEmail = arguments[6]
let privacyURL = "https://wltr.digital/de/rechtliches/datenschutz-talareno"
let signingKey = try P256.Signing.PrivateKey(pemRepresentation: String(contentsOfFile: arguments[3], encoding: .utf8))

/// `## <locale>` sections of the description file.
let descriptions: [(String, String)] = {
    let text = (try? String(contentsOfFile: arguments[5], encoding: .utf8)) ?? ""
    var result: [(String, String)] = []
    var locale: String?
    var lines: [String] = []
    func flush() {
        if let locale { result.append((locale, lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines))) }
        lines = []
    }
    for line in text.components(separatedBy: "\n") {
        if line.hasPrefix("## ") {
            flush()
            locale = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
        } else if locale != nil {
            lines.append(line)
        }
    }
    flush()
    return result
}()

func base64URL(_ data: Data) -> String {
    data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
}

func token() throws -> String {
    let header = base64URL(try JSONSerialization.data(withJSONObject: ["alg": "ES256", "kid": keyID, "typ": "JWT"]))
    let now = Int(Date().timeIntervalSince1970)
    let claims = base64URL(try JSONSerialization.data(withJSONObject: [
        "iss": issuerID, "iat": now, "exp": now + 600, "aud": "appstoreconnect-v1",
    ]))
    let signature = try signingKey.signature(for: Data("\(header).\(claims)".utf8))
    return "\(header).\(claims).\(base64URL(signature.rawRepresentation))"
}

struct APIError: Error, CustomStringConvertible { let description: String }

@discardableResult
func request(_ method: String, _ path: String, body: [String: Any]? = nil) async throws -> [String: Any] {
    var request = URLRequest(url: URL(string: "https://api.appstoreconnect.apple.com" + path)!)
    request.httpMethod = method
    request.setValue("Bearer \(try token())", forHTTPHeaderField: "Authorization")
    if let body {
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
    }
    let (data, response) = try await URLSession.shared.data(for: request)
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    guard (200..<300).contains(status) else {
        throw APIError(description: "\(method) \(path) → HTTP \(status): \(String(decoding: data, as: UTF8.self))")
    }
    return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
}

func items(_ json: [String: Any]) -> [[String: Any]] { json["data"] as? [[String: Any]] ?? [] }

do {
    let apps = items(try await request("GET", "/v1/apps?filter[bundleId]=\(bundleID)"))
    guard let app = apps.first?["id"] as? String else { throw APIError(description: "No app with bundle ID \(bundleID).") }
    let existing = items(try await request("GET", "/v1/apps/\(app)/betaAppLocalizations?limit=50"))
    for (locale, description) in descriptions {
        guard description.count <= 4000 else { throw APIError(description: "\(locale): description is \(description.count) characters (max 4000).") }
        let attributes: [String: Any] = [
            "description": description, "feedbackEmail": feedbackEmail, "privacyPolicyUrl": privacyURL,
        ]
        if let current = existing.first(where: { ($0["attributes"] as? [String: Any])?["locale"] as? String == locale }),
           let id = current["id"] as? String {
            try await request("PATCH", "/v1/betaAppLocalizations/\(id)", body: [
                "data": ["type": "betaAppLocalizations", "id": id, "attributes": attributes],
            ])
        } else {
            var create = attributes
            create["locale"] = locale
            try await request("POST", "/v1/betaAppLocalizations", body: [
                "data": [
                    "type": "betaAppLocalizations", "attributes": create,
                    "relationships": ["app": ["data": ["type": "apps", "id": app]]],
                ],
            ])
        }
        print("\(locale): test information set (\(description.count) characters).")
    }

    // Beta App Review: contact and notes.
    var review: [String: Any] = ["demoAccountRequired": false]
    let notesPath = URL(fileURLWithPath: arguments[5]).deletingLastPathComponent().appendingPathComponent("review-notes.md").path
    if let notes = try? String(contentsOfFile: notesPath, encoding: .utf8) {
        review["notes"] = notes.components(separatedBy: "\n").drop { $0.hasPrefix("#") || $0.isEmpty }
            .joined(separator: "\n").replacingOccurrences(of: "`", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
    if let contact = ProcessInfo.processInfo.environment["REVIEW_CONTACT"]?.split(separator: "|").map(String.init), contact.count == 4 {
        review["contactFirstName"] = contact[0]
        review["contactLastName"] = contact[1]
        review["contactPhone"] = contact[2]
        review["contactEmail"] = contact[3]
    }
    // The detail exists for every app; its id is the app id.
    try await request("PATCH", "/v1/betaAppReviewDetails/\(app)", body: [
        "data": ["type": "betaAppReviewDetails", "id": app, "attributes": review],
    ])
    print("Beta App Review: contact and notes set.")

    // An external group, so builds can be submitted for Beta App Review.
    let groups = items(try await request("GET", "/v1/betaGroups?filter[app]=\(app)&limit=50"))
    if !groups.contains(where: { ($0["attributes"] as? [String: Any])?["isInternalGroup"] as? Bool == false }) {
        try await request("POST", "/v1/betaGroups", body: [
            "data": [
                "type": "betaGroups",
                "attributes": ["name": "Externe Tester", "publicLinkEnabled": false, "feedbackEnabled": true],
                "relationships": ["app": ["data": ["type": "apps", "id": app]]],
            ],
        ])
        print("External group \"Externe Tester\" created.")
    }
} catch {
    print("\(error)")
    exit(1)
}

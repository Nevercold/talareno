// Fills the App Store listing from docs/AppStore/<lang>.md through the App Store Connect API: name, subtitle and
// privacy policy URL (app info), description, keywords, promotional text, support URL and, for updates, "What's New"
// (iOS and macOS version), categories, copyright, age rating (4+) and the review notes. Only touches versions numbered VERSION. Never submits anything for review.
// Not covered by the API: App Privacy answers, screenshots.
//
// Usage: swift scripts/appstore-metadata.swift <key-id> <issuer-id> <key.p8> <bundle-id> [docs/AppStore]
// Optional environment: VERSION (default 1.0), REVIEW_CONTACT ("First|Last|+49…|mail@…").
import CryptoKit
import Foundation

let arguments = CommandLine.arguments
guard arguments.count >= 5 else {
    print("usage: appstore-metadata.swift <key-id> <issuer-id> <key.p8> <bundle-id> [docs/AppStore]")
    exit(2)
}
let keyID = arguments[1], issuerID = arguments[2], keyPath = arguments[3], bundleID = arguments[4]
let docs = URL(fileURLWithPath: arguments.count > 5 ? arguments[5] : "docs/AppStore")
let environment = ProcessInfo.processInfo.environment
// `make listing` passes MARKETING_VERSION from project.yml.
let versionString = environment["VERSION"] ?? "1.0"

let privacyURL = "https://wltr.digital/de/rechtliches/datenschutz-talareno"
let supportURL = "https://wltr.digital/de/rechtliches/impressum"
let copyright = "2026 Moritz Walter"
/// Listing file → App Store Connect locale.
let locales: [(file: String, locale: String)] = [("en", "en-US"), ("de", "de-DE")]

struct APIError: Error, CustomStringConvertible { let description: String }

// MARK: Auth and requests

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
    return input + "." + base64URL(try signingKey.signature(for: Data(input.utf8)).rawRepresentation)
}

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
        throw APIError(description: "\(method) \(path) → HTTP \(status): \(String(decoding: data, as: UTF8.self))")
    }
    if data.isEmpty { return [:] }
    return (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
}

func items(_ json: [String: Any]) -> [[String: Any]] { json["data"] as? [[String: Any]] ?? [] }
func item(_ json: [String: Any]) -> [String: Any]? { json["data"] as? [String: Any] }
func attributes(_ item: [String: Any]) -> [String: Any] { item["attributes"] as? [String: Any] ?? [:] }
func id(_ item: [String: Any]?) -> String? { item?["id"] as? String }

/// Creates or updates the localization of `parent` for `locale`.
func upsertLocalization(type: String, listPath: String, parentKey: String, parentType: String, parentID: String,
                        locale: String, values: [String: Any]) async throws {
    let existing = items(try await request("GET", listPath)).first { attributes($0)["locale"] as? String == locale }
    if let existingID = id(existing) {
        try await request("PATCH", "/v1/\(type)/\(existingID)", body: [
            "data": ["type": type, "id": existingID, "attributes": values],
        ])
    } else {
        var created = values
        created["locale"] = locale
        try await request("POST", "/v1/\(type)", body: [
            "data": [
                "type": type, "attributes": created,
                "relationships": [parentKey: ["data": ["type": parentType, "id": parentID]]],
            ],
        ])
    }
}

// MARK: Listing files

func sections(of file: URL) throws -> [String: String] {
    var result: [String: String] = [:]
    var current: String?
    for line in try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n") {
        if line.hasPrefix("## ") { current = String(line.dropFirst(3)); result[current!] = ""; continue }
        if let current { result[current]! += (result[current]!.isEmpty ? "" : "\n") + line }
    }
    return result.mapValues { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
}

func reviewNotes() throws -> String {
    let text = try String(contentsOf: docs.appendingPathComponent("review-notes.md"), encoding: .utf8)
    // Drop the heading line; App Store Connect shows plain text.
    return text.components(separatedBy: "\n").drop { $0.hasPrefix("#") || $0.isEmpty }.joined(separator: "\n")
        .replacingOccurrences(of: "`", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
}

// MARK: Steps

var problems: [String] = []
func step(_ name: String, _ body: () async throws -> Void) async {
    do { try await body(); print("✓ \(name)") } catch {
        print("✗ \(name): \(error)")
        problems.append(name)
    }
}

guard let app = items(try await request("GET", "/v1/apps?filter[bundleId]=\(bundleID)")).first, let appID = id(app) else {
    print("No app with bundle ID \(bundleID)."); exit(1)
}

// App info: categories, age rating, name/subtitle/privacy URL per language. Only the editable info can change.
let infos = items(try await request("GET", "/v1/apps/\(appID)/appInfos"))
let editableInfo = infos.first { ["PREPARE_FOR_SUBMISSION", "DEVELOPER_REJECTED", "REJECTED", "METADATA_REJECTED", "WAITING_FOR_REVIEW"]
    .contains(attributes($0)["appStoreState"] as? String ?? attributes($0)["state"] as? String ?? "") } ?? infos.first
guard let infoID = id(editableInfo) else { print("The app has no app info."); exit(1) }

await step("Categories: Finance, Productivity") {
    try await request("PATCH", "/v1/appInfos/\(infoID)", body: [
        "data": [
            "type": "appInfos", "id": infoID,
            "relationships": [
                "primaryCategory": ["data": ["type": "appCategories", "id": "FINANCE"]],
                "secondaryCategory": ["data": ["type": "appCategories", "id": "PRODUCTIVITY"]],
            ],
        ],
    ])
}

await step("Age rating 4+") {
    guard let declaration = id(item(try await request("GET", "/v1/appInfos/\(infoID)/ageRatingDeclaration"))) else {
        throw APIError(description: "no age rating declaration")
    }
    let none = [
        "alcoholTobaccoOrDrugUseOrReferences", "contests", "gamblingSimulated", "horrorOrFearThemes",
        "matureOrSuggestiveThemes", "medicalOrTreatmentInformation", "profanityOrCrudeHumor",
        "sexualContentGraphicAndNudity", "sexualContentOrNudity", "violenceCartoonOrFantasy", "violenceRealistic",
        "violenceRealisticProlongedGraphicOrSadistic", "gunsOrOtherWeapons",
    ]
    var values: [String: Any] = Dictionary(uniqueKeysWithValues: none.map { ($0, "NONE") })
    values["gambling"] = false
    values["unrestrictedWebAccess"] = false
    values["lootBox"] = false
    // Questions added in 2025: no ads, chat, user content, social features, health topics, age checks or
    // parental controls in Talareno (groups only share expenses with people the user invites).
    for flag in ["advertising", "ageAssurance", "healthOrWellnessTopics", "messagingAndChat", "parentalControls",
                 "socialMedia", "userGeneratedContent"] {
        values[flag] = false
    }
    try await request("PATCH", "/v1/ageRatingDeclarations/\(declaration)", body: [
        "data": ["type": "ageRatingDeclarations", "id": declaration, "attributes": values],
    ])
}

let listings = try locales.map { entry in (entry.locale, try sections(of: docs.appendingPathComponent("\(entry.file).md"))) }

for (locale, listing) in listings {
    await step("App info \(locale): name, subtitle, privacy policy") {
        try await upsertLocalization(
            type: "appInfoLocalizations", listPath: "/v1/appInfos/\(infoID)/appInfoLocalizations",
            parentKey: "appInfo", parentType: "appInfos", parentID: infoID, locale: locale,
            values: ["name": listing["Name"] ?? "", "subtitle": listing["Subtitle"] ?? "", "privacyPolicyUrl": privacyURL]
        )
    }
}

// The version of each platform that is being prepared (created when missing).
for platform in ["IOS", "MAC_OS"] {
    let versions = items(try await request("GET", "/v1/apps/\(appID)/appStoreVersions?filter[platform]=\(platform)&limit=10"))
    let editable = versions.first {
        ["PREPARE_FOR_SUBMISSION", "DEVELOPER_REJECTED", "REJECTED", "METADATA_REJECTED"]
            .contains(attributes($0)["appStoreState"] as? String ?? "")
    }
    // Never put these texts on another version (a rejected 1.0 must not advertise the features of 1.1).
    if let editable, let found = attributes(editable)["versionString"] as? String, found != versionString {
        print("– \(platform): skipped, version \(found) is being prepared, not \(versionString)")
        problems.append("\(platform) (version \(found))")
        continue
    }
    // "What's New" exists only for updates; App Store Connect refuses it on a platform's first version.
    let isUpdate = versions.contains {
        ["READY_FOR_SALE", "REPLACED_WITH_NEW_VERSION", "REMOVED_FROM_SALE", "DEVELOPER_REMOVED_FROM_SALE"]
            .contains(attributes($0)["appStoreState"] as? String ?? "")
    }
    let textPrefix = ""
    var versionID = id(editable)
    if versionID == nil {
        await step("\(platform): create version \(versionString)") {
            versionID = id(item(try await request("POST", "/v1/appStoreVersions", body: [
                "data": [
                    "type": "appStoreVersions",
                    "attributes": ["platform": platform, "versionString": versionString],
                    "relationships": ["app": ["data": ["type": "apps", "id": appID]]],
                ],
            ])))
        }
    }
    guard let versionID else { continue }

    await step("\(platform): copyright") {
        try await request("PATCH", "/v1/appStoreVersions/\(versionID)", body: [
            "data": ["type": "appStoreVersions", "id": versionID, "attributes": ["copyright": copyright]],
        ])
    }
    for (locale, listing) in listings {
        await step("\(platform) \(locale): description, keywords, promotional text\(isUpdate ? ", what's new" : "")") {
            var values: [String: Any] = [
                "description": listing[textPrefix + "Description"] ?? "", "keywords": listing["Keywords"] ?? "",
                "promotionalText": listing[textPrefix + "Promotional Text"] ?? "", "supportUrl": supportURL,
            ]
            if isUpdate { values["whatsNew"] = listing["What's New"] ?? "" }
            try await upsertLocalization(
                type: "appStoreVersionLocalizations",
                listPath: "/v1/appStoreVersions/\(versionID)/appStoreVersionLocalizations",
                parentKey: "appStoreVersion", parentType: "appStoreVersions", parentID: versionID, locale: locale,
                values: values
            )
        }
    }
    await step("\(platform): review notes") {
        var values: [String: Any] = ["notes": try reviewNotes(), "demoAccountRequired": false]
        if let contact = environment["REVIEW_CONTACT"]?.split(separator: "|").map(String.init), contact.count == 4 {
            values["contactFirstName"] = contact[0]
            values["contactLastName"] = contact[1]
            values["contactPhone"] = contact[2]
            values["contactEmail"] = contact[3]
        }
        let existing = item(try await request("GET", "/v1/appStoreVersions/\(versionID)/appStoreReviewDetail"))
        if let detailID = id(existing) {
            try await request("PATCH", "/v1/appStoreReviewDetails/\(detailID)", body: [
                "data": ["type": "appStoreReviewDetails", "id": detailID, "attributes": values],
            ])
        } else {
            try await request("POST", "/v1/appStoreReviewDetails", body: [
                "data": [
                    "type": "appStoreReviewDetails", "attributes": values,
                    "relationships": ["appStoreVersion": ["data": ["type": "appStoreVersions", "id": versionID]]],
                ],
            ])
        }
    }
}

print(problems.isEmpty ? "Listing filled." : "Failed: \(problems.joined(separator: ", "))")
print("Still to do in App Store Connect: App Privacy (\"Data Not Collected\"), screenshots, price, review contact if not given.")
exit(problems.isEmpty ? 0 : 1)

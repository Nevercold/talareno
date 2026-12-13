// SPDX-License-Identifier: MPL-2.0
//
// Creates the optional tip products (consumable in-app purchases) in App Store Connect:
// product, German/English localisation, euro price with automatic prices elsewhere, availability in all
// territories. Idempotent: existing products are left as they are.
// The App Review screenshot that each product needs before its first submission is not uploaded here.
//
// Usage: swift scripts/create-tip-products.swift <key-id> <issuer-id> <key.p8> <bundle-id>
import CryptoKit
import Foundation

let arguments = CommandLine.arguments
guard arguments.count >= 5 else {
    print("usage: create-tip-products.swift <key-id> <issuer-id> <key.p8> <bundle-id>")
    exit(2)
}
let keyID = arguments[1], issuerID = arguments[2], keyPath = arguments[3], bundleID = arguments[4]

struct Product {
    let id: String
    let reference: String
    let eurPrice: String
    let de: (name: String, description: String)
    let en: (name: String, description: String)
}

let products = [
    Product(id: "digital.wltr.talareno.tip.coffee", reference: "Tip – Coffee", eurPrice: "1.99",
            de: ("Kaffee", "Ein kleines Dankeschön für Talareno."), en: ("Coffee", "A small thank-you for Talareno.")),
    Product(id: "digital.wltr.talareno.tip.lunch", reference: "Tip – Lunch", eurPrice: "4.99",
            de: ("Mittagessen", "Unterstützt die Weiterentwicklung von Talareno."), en: ("Lunch", "Supports the development of Talareno.")),
    Product(id: "digital.wltr.talareno.tip.generous", reference: "Tip – Generous", eurPrice: "9.99",
            de: ("Großzügig", "Ein großes Dankeschön – vielen Dank!"), en: ("Generous", "A big thank-you – much appreciated!")),
]

struct APIError: Error, CustomStringConvertible { let description: String }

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
    let payload = try JSONSerialization.data(withJSONObject: ["iss": issuerID, "iat": now, "exp": now + 15 * 60, "aud": "appstoreconnect-v1"])
    let input = base64URL(header) + "." + base64URL(payload)
    return input + "." + base64URL(try signingKey.signature(for: Data(input.utf8)).rawRepresentation)
}

@discardableResult
func request(_ method: String, _ pathOrURL: String, body: [String: Any]? = nil) async throws -> [String: Any] {
    let url = pathOrURL.hasPrefix("https://") ? URL(string: pathOrURL)! : URL(string: "https://api.appstoreconnect.apple.com" + pathOrURL)!
    var request = URLRequest(url: url)
    request.httpMethod = method
    request.setValue("Bearer " + (try token()), forHTTPHeaderField: "Authorization")
    if let body {
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
    }
    let (data, response) = try await URLSession.shared.data(for: request)
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    guard (200..<300).contains(status) else {
        throw APIError(description: "\(method) \(url.path) → HTTP \(status): \(String(decoding: data, as: UTF8.self))")
    }
    return data.isEmpty ? [:] : (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
}

func items(_ json: [String: Any]) -> [[String: Any]] { json["data"] as? [[String: Any]] ?? [] }
func attributes(_ item: [String: Any]) -> [String: Any] { item["attributes"] as? [String: Any] ?? [:] }

/// Follows `links.next` to collect every page.
func all(_ path: String) async throws -> [[String: Any]] {
    var result: [[String: Any]] = []
    var next: String? = path
    while let current = next {
        let page = try await request("GET", current)
        result += items(page)
        next = (page["links"] as? [String: Any])?["next"] as? String
    }
    return result
}

func run() async throws {
    guard let app = items(try await request("GET", "/v1/apps?filter[bundleId]=\(bundleID)")).first, let appID = app["id"] as? String else {
        throw APIError(description: "No app with bundle ID \(bundleID).")
    }
    let existing = Set(try await all("/v1/apps/\(appID)/inAppPurchasesV2?limit=200").compactMap { attributes($0)["productId"] as? String })
    let territories = try await all("/v1/territories?limit=200").compactMap { $0["id"] as? String }

    for product in products {
        if existing.contains(product.id) {
            print("• \(product.id): exists, skipped")
            continue
        }
        let created = try await request("POST", "/v2/inAppPurchases", body: ["data": [
            "type": "inAppPurchases",
            "attributes": ["name": product.reference, "productId": product.id, "inAppPurchaseType": "CONSUMABLE",
                           "reviewNote": "Optional tip. It unlocks nothing; all features are free."],
            "relationships": ["app": ["data": ["type": "apps", "id": appID]]],
        ]])
        guard let iapID = (created["data"] as? [String: Any])?["id"] as? String else { throw APIError(description: "No id for \(product.id)") }

        for (locale, text) in [("de-DE", product.de), ("en-US", product.en)] {
            try await request("POST", "/v1/inAppPurchaseLocalizations", body: ["data": [
                "type": "inAppPurchaseLocalizations",
                "attributes": ["locale": locale, "name": text.name, "description": text.description],
                "relationships": ["inAppPurchaseV2": ["data": ["type": "inAppPurchases", "id": iapID]]],
            ]])
        }

        let points = try await all("/v2/inAppPurchases/\(iapID)/pricePoints?filter[territory]=DEU&limit=200")
        guard let point = points.first(where: { (attributes($0)["customerPrice"] as? String) == product.eurPrice }), let pointID = point["id"] as? String else {
            throw APIError(description: "No price point \(product.eurPrice) EUR for \(product.id)")
        }
        try await request("POST", "/v1/inAppPurchasePriceSchedules", body: [
            "data": [
                "type": "inAppPurchasePriceSchedules",
                "relationships": [
                    "inAppPurchase": ["data": ["type": "inAppPurchases", "id": iapID]],
                    "baseTerritory": ["data": ["type": "territories", "id": "DEU"]],
                    "manualPrices": ["data": [["type": "inAppPurchasePrices", "id": "${price}"]]],
                ],
            ],
            "included": [[
                "type": "inAppPurchasePrices", "id": "${price}",
                "attributes": ["startDate": NSNull()],
                "relationships": ["inAppPurchasePricePoint": ["data": ["type": "inAppPurchasePricePoints", "id": pointID]]],
            ]],
        ])

        try await request("POST", "/v1/inAppPurchaseAvailabilities", body: ["data": [
            "type": "inAppPurchaseAvailabilities",
            "attributes": ["availableInNewTerritories": true],
            "relationships": [
                "inAppPurchase": ["data": ["type": "inAppPurchases", "id": iapID]],
                "availableTerritories": ["data": territories.map { ["type": "territories", "id": $0] }],
            ],
        ]])
        print("✓ \(product.id): created (\(product.eurPrice) € base price, \(territories.count) territories)")
    }
}

do {
    try await run()
} catch {
    print("✗ \(error)")
    exit(1)
}

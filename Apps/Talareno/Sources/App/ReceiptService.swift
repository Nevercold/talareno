// SPDX-License-Identifier: MPL-2.0

import Foundation
import Money
import PDFKit
import Receipts
import UniformTypeIdentifiers
import Vision

/// Receipt pipeline, fully on device (docs/architecture.md): sanitise → recognise text → suggest fields.
enum ReceiptService {
    struct Processed: Sendable {
        let data: Data
        let thumbnail: Data?
        let contentType: UTType
        let text: String?
        let suggestion: ReceiptParser.Suggestion
    }

    static func process(_ input: Data, currency: Currency) async throws -> Processed {
        let sanitized = try ImageSanitizer.sanitize(input)
        let thumbnail = sanitized.contentType == .pdf ? nil : try? ImageSanitizer.thumbnail(sanitized.data)
        let text = await recognizeText(sanitized.data, contentType: sanitized.contentType)
        let suggestion = text.map { ReceiptParser.parse($0, currency: currency) } ?? ReceiptParser.Suggestion()
        return Processed(data: sanitized.data, thumbnail: thumbnail, contentType: sanitized.contentType, text: text, suggestion: suggestion)
    }

    static func recognizeText(_ data: Data, contentType: UTType) async -> String? {
        if contentType == .pdf {
            // Text-based PDFs (e-mail invoices) carry their text; no OCR needed.
            let text = PDFDocument(data: data)?.string
            return text?.isEmpty == false ? text : nil
        }
        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = [Locale.Language(identifier: "de-DE"), Locale.Language(identifier: "en-US")]
        request.usesLanguageCorrection = false // keeps numbers as printed
        guard let observations = try? await request.perform(on: data) else { return nil }
        let lines = observations.compactMap { $0.topCandidates(1).first?.string }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }
}

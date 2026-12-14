// SPDX-License-Identifier: MPL-2.0

import CoreGraphics
import Foundation
import ImageIO
import Importing
import Money
import Testing
import UniformTypeIdentifiers
@testable import Receipts

@Suite struct ReceiptParserTests {
    @Test func supermarketReceipt() {
        let text = """
        REWE Markt GmbH
        Hauptstraße 1, 12345 Musterstadt
        Bio Milch 1,5%          1,29 A
        Brot                    2,49 A
        Äpfel 1,234 kg x 2,99   3,69 A
        SUMME EUR              7,47
        Geg. BAR               10,00
        Rückgeld               2,53
        MwSt 7%   Netto 6,98   0,49
        13.12.2026 10:42  Bon 4711
        """
        let suggestion = ReceiptParser.parse(text)
        #expect(suggestion.total == Money(minorUnits: 747, currency: .eur))
        #expect(suggestion.date?.description == "2026-12-13")
        #expect(suggestion.merchant == "REWE Markt GmbH")
        #expect(suggestion.totalLine == "SUMME EUR              7,47")
    }

    @Test func restaurantWithThousands() {
        let text = "Ristorante Da Mario\nTisch 4\nGesamtbetrag 1.234,50 €\nDatum: 2026-11-30"
        let suggestion = ReceiptParser.parse(text)
        #expect(suggestion.total == Money(minorUnits: 123_450, currency: .eur))
        #expect(suggestion.date?.description == "2026-11-30")
    }

    @Test func fallsBackToLargestAmount() {
        let suggestion = ReceiptParser.parse("Kiosk\nCola 2,50\nChips 1,99")
        #expect(suggestion.total == Money(minorUnits: 250, currency: .eur))
    }

    @Test func ignoresArticleNumbersAndQuantities() {
        #expect(ReceiptParser.amounts(in: "Art. 4006381333931 x 2") == [])
        #expect(ReceiptParser.amounts(in: "1,234 kg") == [])
        #expect(ReceiptParser.amounts(in: "2 x 1,99 = 3,98") == [Decimal(string: "1.99")!, Decimal(string: "3.98")!])
    }

    @Test func matchesTransactionByAmountAndDate() {
        let date = BankDate(year: 2026, month: 12, day: 13)!
        let hit = UUID()
        let candidates = [
            ReceiptMatcher.Candidate(id: UUID(), date: BankDate(year: 2026, month: 12, day: 1)!, amount: Money(minorUnits: -747, currency: .eur)),
            ReceiptMatcher.Candidate(id: hit, date: BankDate(year: 2026, month: 12, day: 15)!, amount: Money(minorUnits: -747, currency: .eur)),
            ReceiptMatcher.Candidate(id: UUID(), date: date, amount: Money(minorUnits: -748, currency: .eur)),
        ]
        #expect(ReceiptMatcher.bestMatch(total: Money(minorUnits: 747, currency: .eur), date: date, candidates: candidates) == hit)
        #expect(ReceiptMatcher.bestMatch(total: Money(minorUnits: 999, currency: .eur), date: date, candidates: candidates) == nil)
    }
}

@Suite struct ImageSanitizerTests {
    /// Creates a JPEG with EXIF and GPS metadata.
    func jpegWithLocation(width: Int = 3000, height: Int = 1500) throws -> Data {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 0.9, green: 0.8, blue: 0.2, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try #require(context.makeImage())
        let output = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil))
        let metadata: [CFString: Any] = [
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 52.52, kCGImagePropertyGPSLongitude: 13.40, kCGImagePropertyGPSLatitudeRef: "N", kCGImagePropertyGPSLongitudeRef: "E"],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifUserComment: "secret"],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "iPhone"],
        ]
        CGImageDestinationAddImage(destination, image, metadata as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        return output as Data
    }

    func properties(_ data: Data) -> [CFString: Any] {
        let source = CGImageSourceCreateWithData(data as CFData, nil)!
        return CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
    }

    @Test func stripsMetadataAndDownscales() throws {
        let input = try jpegWithLocation()
        #expect(properties(input)[kCGImagePropertyGPSDictionary] != nil)

        let result = try ImageSanitizer.sanitize(input)
        let output = properties(result.data)
        #expect(output[kCGImagePropertyGPSDictionary] == nil)
        #expect((output[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifUserComment] == nil)
        #expect((output[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFModel] == nil)
        #expect(max(result.pixelWidth, result.pixelHeight) == ImageSanitizer.maximumPixelDimension)
    }

    @Test func rejectsUnsupportedAndOversized() {
        #expect(throws: ReceiptError.unsupportedFormat) { try ImageSanitizer.sanitize(Data("GIF89a....".utf8)) }
        #expect(throws: ReceiptError.tooLarge(limit: ImageSanitizer.maximumInputBytes)) {
            try ImageSanitizer.sanitize(Data(count: ImageSanitizer.maximumInputBytes + 1))
        }
    }

    @Test func pdfPassesThrough() throws {
        let pdf = Data("%PDF-1.7\n%…".utf8)
        let result = try ImageSanitizer.sanitize(pdf)
        #expect(result.contentType == .pdf)
        #expect(result.data == pdf)
    }

    @Test func thumbnailIsSmall() throws {
        let thumbnail = try ImageSanitizer.thumbnail(try ImageSanitizer.sanitize(try jpegWithLocation()).data)
        #expect(thumbnail.count < 40_000)
    }
}

@Suite struct ReceiptItemTests {
    @Test func positionsWithoutTotalsAndPayment() {
        let text = """
        Trattoria Roma
        Pizza Margherita      9,50 A
        2 x Bier              7,00 A
        Tiramisu              5,90
        Summe                22,40
        MwSt 19%              3,58
        Geg. BAR             30,00
        Rückgeld              7,60
        """
        let items = ReceiptParser.items(text)
        #expect(items.map(\.name) == ["Pizza Margherita", "Bier", "Tiramisu"])
        #expect(items.map(\.amount.minorUnits) == [950, 700, 590])
    }
}

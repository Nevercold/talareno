// SPDX-License-Identifier: MPL-2.0
//
// The sample files below are SYNTHETIC: their layout follows the public export formats of the
// respective banks (column names, separators, number formats), but all data is invented.
// Replace with anonymised real exports when available.

import Foundation
import Money
import Testing
@testable import Importing

@Suite struct ValueParsingTests {
    @Test(arguments: [
        ("-1.234,56", "-1234.56"), ("1.234,56", "1234.56"), ("1,234.56", "1234.56"),
        ("12,50-", "-12.5"), ("+3,00 €", "3"), ("(12.00)", "-12"), ("−7,10", "-7.1"),
        ("1234", "1234"), ("0,5", "0.5"), ("1.234", "1234"), ("EUR -9,99", "-9.99"),
    ])
    func amounts(input: String, expected: String) {
        #expect(AmountParser.parse(input) == Decimal(string: expected)!)
    }

    @Test(arguments: ["", "abc", "-", "1-2", ","])
    func invalidAmounts(input: String) {
        #expect(AmountParser.parse(input) == nil)
    }

    @Test(arguments: [
        ("13.12.2026", "2026-12-13"), ("1.2.26", "2026-02-01"), ("2026-12-13", "2026-12-13"),
        ("2026-12-13T10:00:00+01:00", "2026-12-13"), ("13/12/2026", "2026-12-13"),
    ])
    func dates(input: String, expected: String) {
        #expect(DateParser.parse(input)?.description == expected)
    }

    @Test(arguments: ["31.02.2026", "2026-13-01", "heute", ""])
    func invalidDates(input: String) {
        #expect(DateParser.parse(input) == nil)
    }

    @Test func ibanChecksum() {
        #expect(IBAN.isValid("DE89 3704 0044 0532 0130 00"))
        #expect(!IBAN.isValid("DE89 3704 0044 0532 0130 01"))
        #expect(IBAN.normalize("de89 3704") == "DE893704")
    }
}

@Suite struct CSVParserTests {
    @Test func quotedFieldsAndLineBreaks() throws {
        let text = "a;\"b;c\";\"d \"\"x\"\"\"\r\n1;\"zwei\nZeilen\";3\n"
        let rows = try CSVParser.parse(text, delimiter: ";", maxRows: 10)
        #expect(rows == [["a", "b;c", "d \"x\""], ["1", "zwei\nZeilen", "3"]])
    }

    @Test func unterminatedQuote() {
        #expect(throws: ImportError.unterminatedQuote) { try CSVParser.parse("a;\"b\n", delimiter: ";", maxRows: 10) }
    }

    @Test func rowLimit() {
        let text = String(repeating: "a;b\n", count: 20)
        #expect(throws: ImportError.tooManyRows(limit: 5)) { try CSVParser.parse(text, delimiter: ";", maxRows: 5) }
    }

    @Test func delimiterDetection() {
        #expect(CSVParser.detectDelimiter("a;b;c\n1;2;3") == ";")
        #expect(CSVParser.detectDelimiter("a,b,c\n1,2,3") == ",")
        #expect(CSVParser.detectDelimiter("a\tb\n1\t2") == "\t")
    }
}

@Suite struct CSVImporterTests {
    @Test func sparkasseCSVCAMT() throws {
        let csv = """
        "Auftragskonto";"Buchungstag";"Valutadatum";"Buchungstext";"Verwendungszweck";"Glaeubiger ID";"Mandatsreferenz";"Kundenreferenz (End-to-End)";"Sammlerreferenz";"Lastschrift Ursprungsbetrag";"Auslagenersatz Ruecklastschrift";"Beguenstigter/Zahlungspflichtiger";"Kontonummer/IBAN";"BIC (SWIFT-Code)";"Betrag";"Waehrung";"Info"
        "DE89370400440532013000";"12.12.26";"12.12.26";"FOLGELASTSCHRIFT";"Strom Abschlag Dezember";"DE98ZZZ09999999999";"M-123";"";"";"";"";"Stadtwerke Beispiel";"DE02120300000000202051";"BYLADEM1001";"-84,00";"EUR";"Umsatz gebucht"
        "DE89370400440532013000";"11.12.26";"11.12.26";"GUTSCHR. UEBERWEISUNG";"Gehalt 12/2026";"";"";"";"";"";"";"Beispiel GmbH";"DE12500105170648489890";"INGDDEFFXXX";"3.250,00";"EUR";"Umsatz gebucht"
        """
        let result = try CSVImporter.read(Data(csv.utf8))
        #expect(result.transactions.count == 2)
        #expect(result.accountIBAN == "DE89370400440532013000")
        let first = result.transactions[0]
        #expect(first.bookingDate.description == "2026-12-12")
        #expect(first.amount == Money(minorUnits: -8400, currency: .eur))
        #expect(first.counterpartyName == "Stadtwerke Beispiel")
        #expect(first.counterpartyIBAN == "DE02120300000000202051")
        #expect(first.purpose == "Strom Abschlag Dezember")
        #expect(first.bookingText == "FOLGELASTSCHRIFT")
        #expect(result.transactions[1].amount.minorUnits == 325_000)
    }

    @Test func ingWithPreambleAndWindows1252() throws {
        let csv = """
        Umsatzanzeige;Datei erstellt am: 13.12.2026 10:00
        ;Letztes Update: aktuell

        IBAN;DE12 5001 0517 0648 4898 90
        Kontoname;Girokonto
        Bank;ING
        Kunde;Max Mustermann
        Zeitraum;01.12.2026 - 13.12.2026
        Saldo;1.234,56;EUR

        Sortierung;Datum absteigend

        Buchung;Valuta;Auftraggeber/Empfänger;Buchungstext;Verwendungszweck;Saldo;Währung;Betrag;Währung
        12.12.2026;12.12.2026;Bäckerei Müller;Lastschrift;Brötchen;1.234,56;EUR;-4,50;EUR
        12.12.2026;12.12.2026;Bäckerei Müller;Lastschrift;Brötchen;1.239,06;EUR;-4,50;EUR
        """
        let data = try #require(csv.data(using: .windowsCP1252))
        let result = try CSVImporter.read(data)
        #expect(result.transactions.count == 2)
        #expect(result.transactions[0].counterpartyName == "Bäckerei Müller")
        #expect(result.transactions[0].amount == Money(minorUnits: -450, currency: .eur))
        // Two identical purchases on the same day stay two distinct transactions.
        #expect(result.transactions[0].fingerprint != result.transactions[1].fingerprint)
    }

    @Test func dkbSeparatePayerPayeeAndPending() throws {
        let csv = """
        "Girokonto";"DE02120300000000202051"
        ""
        "Kontostand vom 13.12.2026:";"1.000,00 €"
        ""
        "Buchungsdatum";"Wertstellung";"Status";"Zahlungspflichtige*r";"Zahlungsempfänger*in";"Verwendungszweck";"Umsatztyp";"IBAN";"Betrag (€)";"Gläubiger-ID";"Mandatsreferenz";"Kundenreferenz"
        "13.12.26";"13.12.26";"Vorgemerkt";"Max Mustermann";"Online Shop GmbH";"Bestellung 4711";"Ausgang";"DE89370400440532013000";"-59,99 €";"";"";""
        "12.12.26";"12.12.26";"Gebucht";"Erika Muster";"Max Mustermann";"Pizza";"Eingang";"DE12500105170648489890";"12,00 €";"";"";""
        """
        let result = try CSVImporter.read(Data(csv.utf8))
        #expect(result.transactions.count == 2)
        #expect(result.transactions[0].counterpartyName == "Online Shop GmbH")
        #expect(result.transactions[0].isPending)
        #expect(result.transactions[0].amount.minorUnits == -5999)
        #expect(result.transactions[1].counterpartyName == "Erika Muster")
        #expect(!result.transactions[1].isPending)
    }

    @Test func n26CommaSeparated() throws {
        let csv = """
        "Booking Date","Value Date","Partner Name","Partner Iban",Type,"Payment Reference","Account Name","Amount (EUR)","Original Amount","Original Currency","Exchange Rate"
        2026-12-10,2026-12-10,"Coffee Bar",,Presentment,"-","Main Account",-3.2,-3.2,EUR,1.0
        """
        let result = try CSVImporter.read(Data(csv.utf8))
        #expect(result.transactions.count == 1)
        #expect(result.transactions[0].amount.minorUnits == -320)
        #expect(result.transactions[0].counterpartyName == "Coffee Bar")
    }

    @Test func debitCreditColumns() throws {
        let csv = """
        Datum;Verwendungszweck;Soll;Haben
        01.12.2026;Miete;750,00;
        02.12.2026;Rückzahlung;;20,00
        """
        let result = try CSVImporter.read(Data(csv.utf8))
        #expect(result.transactions.map(\.amount.minorUnits) == [-75_000, 2000])
    }

    @Test func badRowsAreSkippedNotFatal() throws {
        let csv = """
        Buchungstag;Betrag;Verwendungszweck
        01.12.2026;-10,00;ok
        kein Datum;-5,00;kaputt
        02.12.2026;;ohne Betrag
        """
        let result = try CSVImporter.read(Data(csv.utf8))
        #expect(result.transactions.count == 1)
        #expect(result.skipped.map(\.row) == [2, 3])
    }

    @Test func unknownLayoutFails() {
        #expect(throws: ImportError.noHeaderFound) { try CSVImporter.read(Data("foo;bar\n1;2".utf8)) }
    }

    @Test func sizeLimit() {
        var options = ImportOptions()
        options.maxBytes = 10
        #expect(throws: ImportError.fileTooLarge(limit: 10)) { try CSVImporter.read(Data(repeating: 65, count: 11), options: options) }
    }

    @Test func reimportIsDeduplicated() throws {
        let csv = "Buchungstag;Betrag;Verwendungszweck\n01.12.2026;-10,00;A\n02.12.2026;-20,00;B\n"
        let first = try CSVImporter.read(Data(csv.utf8))
        let overlapping = try CSVImporter.read(Data((csv + "03.12.2026;-30,00;C\n").utf8))
        let new = StatementImporter.newTransactions(in: overlapping, knownFingerprints: Set(first.transactions.map(\.fingerprint)))
        #expect(new.map(\.purpose) == ["C"])
    }
}

@Suite struct CAMTImporterTests {
    static let camt053 = """
    <?xml version="1.0" encoding="UTF-8"?>
    <Document xmlns="urn:iso:std:iso:20022:tech:xsd:camt.053.001.08">
      <BkToCstmrStmt>
        <GrpHdr><MsgId>MSG1</MsgId><CreDtTm>2026-12-13T08:00:00</CreDtTm></GrpHdr>
        <Stmt>
          <Id>STMT1</Id>
          <Acct><Id><IBAN>DE89370400440532013000</IBAN></Id><Ccy>EUR</Ccy></Acct>
          <Bal><Amt Ccy="EUR">1000.00</Amt><CdtDbtInd>CRDT</CdtDbtInd></Bal>
          <Ntry>
            <Amt Ccy="EUR">84.00</Amt>
            <CdtDbtInd>DBIT</CdtDbtInd>
            <Sts><Cd>BOOK</Cd></Sts>
            <BookgDt><Dt>2026-12-12</Dt></BookgDt>
            <ValDt><Dt>2026-12-12</Dt></ValDt>
            <AcctSvcrRef>REF-001</AcctSvcrRef>
            <BkTxCd><Prtry><Cd>NDDT+105</Cd></Prtry></BkTxCd>
            <NtryDtls><TxDtls>
              <Amt Ccy="EUR">84.00</Amt>
              <RltdPties>
                <Dbtr><Pty><Nm>Max Mustermann</Nm></Pty></Dbtr>
                <Cdtr><Pty><Nm>Stadtwerke Beispiel</Nm></Pty></Cdtr>
                <CdtrAcct><Id><IBAN>DE02120300000000202051</IBAN></Id></CdtrAcct>
              </RltdPties>
              <RmtInf><Ustrd>Strom Abschlag</Ustrd><Ustrd>Dezember</Ustrd></RmtInf>
            </TxDtls></NtryDtls>
            <AddtlNtryInf>FOLGELASTSCHRIFT</AddtlNtryInf>
          </Ntry>
          <Ntry>
            <Amt Ccy="EUR">3250.00</Amt>
            <CdtDbtInd>CRDT</CdtDbtInd>
            <Sts>PDNG</Sts>
            <BookgDt><Dt>2026-12-13</Dt></BookgDt>
            <NtryDtls><TxDtls><RltdPties>
              <Dbtr><Nm>Beispiel GmbH</Nm></Dbtr>
              <DbtrAcct><Id><IBAN>DE12500105170648489890</IBAN></Id></DbtrAcct>
            </RltdPties><RmtInf><Ustrd>Gehalt</Ustrd></RmtInf></TxDtls></NtryDtls>
          </Ntry>
        </Stmt>
      </BkToCstmrStmt>
    </Document>
    """

    @Test func statement() throws {
        let result = try CAMTImporter.read(Data(Self.camt053.utf8))
        #expect(result.accountIBAN == "DE89370400440532013000")
        #expect(result.transactions.count == 2)

        let debit = result.transactions[0]
        #expect(debit.amount == Money(minorUnits: -8400, currency: .eur))
        #expect(debit.counterpartyName == "Stadtwerke Beispiel")
        #expect(debit.counterpartyIBAN == "DE02120300000000202051")
        #expect(debit.purpose == "Strom Abschlag Dezember")
        #expect(debit.bankReference == "REF-001")
        #expect(debit.bookingText == "FOLGELASTSCHRIFT")
        #expect(!debit.isPending)

        let credit = result.transactions[1]
        #expect(credit.amount.minorUnits == 325_000)
        #expect(credit.counterpartyName == "Beispiel GmbH")
        #expect(credit.isPending)
    }

    @Test func formatDetection() {
        #expect(StatementImporter.detectFormat(Data(Self.camt053.utf8)) == .camt)
        #expect(StatementImporter.detectFormat(Data("Buchungstag;Betrag".utf8)) == .csv)
    }

    @Test func externalEntitiesAreNotResolved() throws {
        let xxe = """
        <?xml version="1.0"?>
        <!DOCTYPE Document [<!ENTITY xxe SYSTEM "file:///etc/passwd">]>
        <Document xmlns="urn:iso:std:iso:20022:tech:xsd:camt.053.001.02"><BkToCstmrStmt><Stmt>
        <Ntry><Amt Ccy="EUR">1.00</Amt><CdtDbtInd>DBIT</CdtDbtInd><BookgDt><Dt>2026-12-01</Dt></BookgDt>
        <NtryDtls><TxDtls><RmtInf><Ustrd>&xxe;</Ustrd></RmtInf></TxDtls></NtryDtls></Ntry>
        </Stmt></BkToCstmrStmt></Document>
        """
        let result = try? CAMTImporter.read(Data(xxe.utf8))
        let leaked = result?.transactions.contains { ($0.purpose ?? "").contains("root:") } ?? false
        #expect(!leaked)
    }

    @Test func nonCAMTXMLIsRejected() {
        #expect(throws: ImportError.unsupportedDocument) { try CAMTImporter.read(Data("<foo/>".utf8)) }
    }
}

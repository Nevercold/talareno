// SPDX-License-Identifier: MPL-2.0

import Importing
import PhotosUI
import QuickLook
import Receipts
import Storage
import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
import VisionKit
#endif

/// Receipts of one transaction: add (scan, photo, file), preview, delete.
/// The camera permission is only requested when "Scannen" is chosen (HIG privacy.md / onboarding.md).
struct ReceiptsSection: View {
    @Environment(AppModel.self) private var model
    let transaction: TransactionRecord

    @State private var receipts: [ReceiptRecord] = []
    @State private var photoItem: PhotosPickerItem?
    @State private var showsPhotoPicker = false
    @State private var showsFileImporter = false
    @State private var showsScanner = false
    @State private var isProcessing = false
    @State private var previewURL: URL?
    @State private var hint: String?

    var body: some View {
        Section {
            ForEach(receipts) { receipt in
                Button { preview(receipt) } label: {
                    HStack(spacing: 12) {
                        thumbnail(for: receipt)
                        VStack(alignment: .leading) {
                            Text(receipt.contentType == UTType.pdf.identifier ? "PDF-Beleg" : "Beleg")
                            Text(receipt.createdAt.formatted(date: .abbreviated, time: .shortened))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                            if let until = receipt.warrantyUntil.flatMap(BankDate.init(isoString:)) {
                                Label("Garantie bis \(until.date.formatted(date: .abbreviated, time: .omitted))", systemImage: "checkmark.shield")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .buttonStyle(.plain)
                .swipeActions {
                    Button("Löschen", systemImage: "trash", role: .destructive) {
                        model.deleteReceipt(receipt.id)
                        reload()
                    }
                }
                .contextMenu {
                    Menu("Garantie", systemImage: "checkmark.shield") {
                        ForEach([1, 2, 3, 5], id: \.self) { years in
                            Button("\(years) \(years == 1 ? "Jahr" : "Jahre")") { setWarranty(receipt, years: years) }
                        }
                        if receipt.warrantyUntil != nil {
                            Button("Keine Garantie", role: .destructive) { setWarranty(receipt, years: nil) }
                        }
                    }
                }
            }
            if isProcessing {
                HStack { ProgressView(); Text("Beleg wird gelesen …").foregroundStyle(.secondary) }
            }
            Menu("Beleg hinzufügen", systemImage: "doc.badge.plus") {
                #if os(iOS)
                if VNDocumentCameraViewController.isSupported {
                    Button("Scannen", systemImage: "doc.viewfinder") { showsScanner = true }
                }
                #endif
                Button("Foto auswählen", systemImage: "photo") { showsPhotoPicker = true }
                Button("Datei auswählen", systemImage: "folder") { showsFileImporter = true }
            }
        } header: {
            Text("Belege")
        } footer: {
            if let hint { Text(hint) }
        }
        .photosPicker(isPresented: $showsPhotoPicker, selection: $photoItem, matching: .images)
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self) { await add(data) }
                photoItem = nil
            }
        }
        .fileImporter(isPresented: $showsFileImporter, allowedContentTypes: [.pdf, .jpeg, .png, .heic]) { result in
            guard case let .success(url) = result else { return }
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            if let data = try? Data(contentsOf: url) { Task { await add(data) } }
        }
        #if os(iOS)
        .fullScreenCover(isPresented: $showsScanner) {
            DocumentScanner { pages in
                showsScanner = false
                Task { for page in pages { await add(page) } }
            }
            .ignoresSafeArea()
        }
        #endif
        .quickLookPreview($previewURL)
        .onAppear(perform: reload)
        .onChange(of: previewURL) { old, new in
            if new == nil, let old { try? FileManager.default.removeItem(at: old) } // temporary copy
        }
    }

    @ViewBuilder private func thumbnail(for receipt: ReceiptRecord) -> some View {
        Group {
            if let data = model.receiptFiles.thumbnail(for: receipt.id), let image = PlatformImage(data: data) {
                Image(platformImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: receipt.contentType == UTType.pdf.identifier ? "doc.richtext" : "doc.text.image")
                    .font(.title2)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 44, height: 44)
        .clipShape(.rect(cornerRadius: 6))
        .accessibilityHidden(true)
    }

    /// Warranty counted from the booking date; a reminder comes 30 days before it ends.
    private func setWarranty(_ receipt: ReceiptRecord, years: Int?) {
        let start = BankDate(isoString: transaction.bookingDate)?.date ?? receipt.createdAt
        let until = years.flatMap { Calendar.current.date(byAdding: .year, value: $0, to: start) }
        model.setWarranty(until: until, receipt: receipt, label: transaction.counterpartyName ?? "Beleg")
        reload()
    }

    private func reload() {
        receipts = model.receipts(for: transaction.id)
    }

    private func add(_ data: Data) async {
        isProcessing = true
        defer { isProcessing = false }
        hint = await model.addReceipt(data, to: transaction)
        reload()
    }

    /// Quick Look needs a file extension; copy to a temporary file that is removed after viewing.
    private func preview(_ receipt: ReceiptRecord) {
        guard let data = try? model.receiptFiles.data(for: receipt.id) else { return }
        let ext = UTType(receipt.contentType)?.preferredFilenameExtension ?? "bin"
        let url = FileManager.default.temporaryDirectory.appending(path: "Beleg-\(receipt.id.uuidString.prefix(8)).\(ext)")
        do {
            try data.write(to: url, options: [.atomic])
            previewURL = url
        } catch {
            model.show("Beleg konnte nicht angezeigt werden.", isError: true)
        }
    }
}

#if os(iOS)
typealias PlatformImage = UIImage
extension Image {
    init(platformImage: UIImage) { self.init(uiImage: platformImage) }
}

/// VisionKit document camera: edge detection, perspective correction, multiple pages.
struct DocumentScanner: UIViewControllerRepresentable {
    let completion: ([Data]) -> Void

    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let controller = VNDocumentCameraViewController()
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: VNDocumentCameraViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(completion: completion) }

    final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        let completion: ([Data]) -> Void
        init(completion: @escaping ([Data]) -> Void) { self.completion = completion }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
            completion((0..<scan.pageCount).compactMap { scan.imageOfPage(at: $0).jpegData(compressionQuality: 0.9) })
        }

        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) {
            completion([])
        }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: any Error) {
            completion([])
        }
    }
}
#else
typealias PlatformImage = NSImage
extension Image {
    init(platformImage: NSImage) { self.init(nsImage: platformImage) }
}
#endif

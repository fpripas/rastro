import AppKit
import PDFKit
import SwiftUI

struct PDFPreviewView: View {
    let preview: PDFPreview
    let model: BrowserModel
    @State private var controller = PDFController()
    @State private var document: PDFDocument?
    @State private var failed = false

    var body: some View {
        VStack(spacing: 0) {
            PreviewHeader(url: preview.url) {
                if document != nil {
                    Text("Page \(controller.pageIndex + 1) of \(controller.pageCount)")
                        .font(.callout)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    ControlGroup {
                        Button { controller.previousPage() } label: { Label("Previous Page", systemImage: "chevron.up") }
                            .disabled(controller.pageIndex == 0)
                            .help("Previous Page")
                        Button { controller.nextPage() } label: { Label("Next Page", systemImage: "chevron.down") }
                            .disabled(controller.pageIndex + 1 >= controller.pageCount)
                            .help("Next Page")
                    }
                    .labelStyle(.iconOnly)
                    .controlSize(.small)
                    .fixedSize()
                    ZoomButtons(zoom: controller)
                }
            }
            if let document {
                PDFKitView(document: document, controller: controller, model: model)
            } else if failed {
                UnavailablePreviewView(preview: UnavailablePreview(
                    url: preview.url, name: preview.url.lastPathComponent, kind: "PDF", size: Int64(preview.data.count),
                    reason: .undecodable))
            } else {
                Spacer()
            }
        }
        .onAppear { model.mediaZoom = controller }
        .task(id: preview.id) {
            // Parsing is lazy; creating the document is quick even for large files.
            let document = PDFDocument(data: preview.data)
            if let document, !document.isLocked {
                self.document = document
                failed = false
            } else {
                self.document = nil
                failed = true
            }
        }
    }
}

@MainActor
@Observable
final class PDFController: Zoomable {
    @ObservationIgnored weak var pdfView: PDFView?
    var pageIndex = 0
    var pageCount = 0

    func update() {
        guard let pdfView, let document = pdfView.document else { return }
        pageCount = document.pageCount
        pageIndex = pdfView.currentPage.map { document.index(for: $0) } ?? 0
    }

    func nextPage() { pdfView?.goToNextPage(nil) }
    func previousPage() { pdfView?.goToPreviousPage(nil) }
    func zoomIn() { pdfView?.autoScales = false; pdfView?.zoomIn(nil) }
    func zoomOut() { pdfView?.autoScales = false; pdfView?.zoomOut(nil) }
    func zoomToFit() { pdfView?.autoScales = true }
    func zoomToActualSize() { pdfView?.autoScales = false; pdfView?.scaleFactor = 1 }
}

private struct PDFKitView: NSViewRepresentable {
    let document: PDFDocument
    let controller: PDFController
    let model: BrowserModel

    final class Coordinator: NSObject, PDFViewDelegate {
        var observer: NSObjectProtocol?

        /// Links open only when clicked, and only web or mail links.
        func pdfViewWillClick(onLink sender: PDFView, with url: URL) {
            guard let scheme = url.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme) else { return }
            NSWorkspace.shared.open(url)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displaysPageBreaks = true
        view.backgroundColor = .textBackgroundColor
        view.delegate = context.coordinator
        view.document = document
        controller.pdfView = view
        model.previewFocusView = view
        context.coordinator.observer = NotificationCenter.default.addObserver(forName: .PDFViewPageChanged, object: view, queue: .main) { [weak controller] _ in
            MainActor.assumeIsolated { controller?.update() }
        }
        controller.update()
        return view
    }

    func updateNSView(_ view: PDFView, context: Context) {
        controller.pdfView = view
        model.previewFocusView = view
        if view.document !== document {
            view.document = document
            view.autoScales = true
            controller.update()
        }
    }

    static func dismantleNSView(_ view: PDFView, coordinator: Coordinator) {
        if let observer = coordinator.observer { NotificationCenter.default.removeObserver(observer) }
    }
}

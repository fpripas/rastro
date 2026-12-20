import AppKit
import SwiftUI

struct ImagePreviewView: View {
    let preview: ImagePreview
    let model: BrowserModel
    @State private var zoom = ZoomController()

    var body: some View {
        VStack(spacing: 0) {
            PreviewHeader(url: preview.url) {
                Text("\(preview.image.pixelWidth) × \(preview.image.pixelHeight) px · \(ByteCountFormatter.string(fromByteCount: preview.fileSize, countStyle: .file))")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                ZoomButtons(zoom: zoom)
            }
            ImageScrollRepresentable(preview: preview, zoom: zoom, model: model)
                .accessibilityElement()
                .accessibilityLabel("Image, \(preview.image.pixelWidth) by \(preview.image.pixelHeight) pixels")
        }
        .onAppear { model.mediaZoom = zoom }
    }
}

/// Zoom commands shared by image and PDF previews.
@MainActor
protocol Zoomable: AnyObject {
    func zoomIn()
    func zoomOut()
    func zoomToFit()
    func zoomToActualSize()
}

/// Zoom out, actual size (showing the current level) and zoom in for text previews. All text
/// previews share the level in the model.
struct TextZoomButtons: View {
    let model: BrowserModel

    var body: some View {
        let percent = Int((model.textZoom * 100).rounded())
        ControlGroup {
            Button { model.zoomTextOut() } label: { Label("Zoom Out", systemImage: "minus.magnifyingglass") }
                .disabled(!model.canZoomTextOut)
                .help("Zoom Out (⌘−)")
            Button { model.resetTextZoom() } label: {
                Text("\(percent)%").monospacedDigit().frame(minWidth: 34)
            }
            .help("Actual Size (⌘0)")
            .accessibilityLabel("Actual Size")
            .accessibilityValue("\(percent) percent")
            Button { model.zoomTextIn() } label: { Label("Zoom In", systemImage: "plus.magnifyingglass") }
                .disabled(!model.canZoomTextIn)
                .help("Zoom In (⌘+)")
        }
        .labelStyle(.iconOnly)
        .controlSize(.small)
        .fixedSize()
    }
}

struct ZoomButtons: View {
    let zoom: any Zoomable

    var body: some View {
        ControlGroup {
            Button { zoom.zoomOut() } label: { Label("Zoom Out", systemImage: "minus.magnifyingglass") }
                .help("Zoom Out")
            Button { zoom.zoomToFit() } label: { Label("Zoom to Fit", systemImage: "arrow.up.left.and.down.right.magnifyingglass") }
                .help("Zoom to Fit")
            Button { zoom.zoomToActualSize() } label: { Label("Actual Size", systemImage: "1.magnifyingglass") }
                .help("Actual Size")
            Button { zoom.zoomIn() } label: { Label("Zoom In", systemImage: "plus.magnifyingglass") }
                .help("Zoom In")
        }
        .labelStyle(.iconOnly)
        .controlSize(.small)
        .fixedSize()
    }
}

@MainActor
final class ZoomController: Zoomable {
    weak var scrollView: ImageScrollView?

    func zoomIn() { scrollView?.zoom(by: 1.25) }
    func zoomOut() { scrollView?.zoom(by: 0.8) }
    func zoomToFit() { scrollView?.fitToWindow() }
    func zoomToActualSize() { scrollView?.actualSize() }
}

private struct ImageScrollRepresentable: NSViewRepresentable {
    let preview: ImagePreview
    let zoom: ZoomController
    let model: BrowserModel

    final class Coordinator {
        var shownID: UUID?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> ImageScrollView {
        let view = ImageScrollView()
        zoom.scrollView = view
        model.previewFocusView = view
        return view
    }

    func updateNSView(_ view: ImageScrollView, context: Context) {
        zoom.scrollView = view
        model.previewFocusView = view
        guard context.coordinator.shownID != preview.id else { return }
        context.coordinator.shownID = preview.id
        let image = NSImage(cgImage: preview.image.cgImage, size: NSSize(width: preview.image.pixelWidth, height: preview.image.pixelHeight))
        view.setImage(image)
    }
}

/// Native magnification (pinch, buttons) with the image centered when smaller than the view.
final class ImageScrollView: NSScrollView {
    private let imageView = NSImageView()
    private(set) var fitsToWindow = true

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        contentView = CenteringClipView()
        allowsMagnification = true
        minMagnification = 0.02
        maxMagnification = 32
        hasVerticalScroller = true
        hasHorizontalScroller = true
        autohidesScrollers = true
        drawsBackground = true
        backgroundColor = .textBackgroundColor
        imageView.imageScaling = .scaleAxesIndependently
        imageView.imageFrameStyle = .none
        imageView.isEditable = false
        imageView.animates = true
        imageView.setAccessibilityElement(false)
        documentView = imageView
        NotificationCenter.default.addObserver(self, selector: #selector(userMagnified), name: NSScrollView.willStartLiveMagnifyNotification, object: self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var acceptsFirstResponder: Bool { true }

    @objc private func userMagnified() { fitsToWindow = false }

    func setImage(_ image: NSImage) {
        imageView.image = image
        imageView.frame = NSRect(origin: .zero, size: image.size)
        fitToWindow()
    }

    /// Scales large images down to fit; small images stay at actual size.
    func fitToWindow() {
        fitsToWindow = true
        guard let size = imageView.image?.size, size.width > 0, size.height > 0 else { return }
        let available = contentSize
        guard available.width > 0, available.height > 0 else { return }
        magnification = min(1, min(available.width / size.width, available.height / size.height))
    }

    func actualSize() {
        fitsToWindow = false
        setMagnification(1, centeredAt: centerOfVisibleArea)
    }

    func zoom(by factor: CGFloat) {
        fitsToWindow = false
        setMagnification(magnification * factor, centeredAt: centerOfVisibleArea)
    }

    private var centerOfVisibleArea: NSPoint {
        NSPoint(x: contentView.bounds.midX, y: contentView.bounds.midY)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if fitsToWindow { fitToWindow() }
    }
}

final class CenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposedBounds)
        guard let documentView else { return rect }
        if rect.width > documentView.frame.width { rect.origin.x = (documentView.frame.width - rect.width) / 2 }
        if rect.height > documentView.frame.height { rect.origin.y = (documentView.frame.height - rect.height) / 2 }
        return rect
    }
}

import UnspoolCore
import PencilKit
import UIKit

/// Handwriting with Apple Pencil (or a finger on iPhone), written right where the page sits in the
/// note, like Journal and Notes. The strokes are kept in "Handwriting 2026-12-04 163012.drawing"
/// in attachments/, and Unspool draws the page from them in the current light or dark look, with
/// no paper. Beside them goes a picture, ink on light paper, for other apps that open the folder.
enum Handwriting {
    static let paper = UIColor(red: 0.992, green: 0.988, blue: 0.976, alpha: 1)
    /// A new page's height before anything is written.
    static let newHeight: CGFloat = 240
    /// A finished page is never shorter than this.
    static let minHeight: CGFloat = 120
    /// Room kept below the last stroke while writing, for the next line.
    static let room: CGFloat = 160

    static func drawingURL(for image: URL) -> URL {
        image.deletingPathExtension().appendingPathExtension("drawing")
    }

    /// A picture with strokes beside it: tapping it writes on it instead of opening a preview.
    static func isPage(_ image: URL) -> Bool {
        FileManager.default.fileExists(atPath: drawingURL(for: image).path)
    }

    /// The page as a PNG at 2×: paper of `size`, with the ink where it was written.
    static func png(_ drawing: PKDrawing, size: CGSize) -> Data? {
        let rect = CGRect(origin: .zero, size: size)
        // The paper is always light, so the ink is drawn as it looks on light paper.
        var ink = UIImage()
        UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
            ink = drawing.image(from: rect, scale: 2)
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            paper.setFill()
            UIBezierPath(roundedRect: rect, cornerRadius: 14).fill()
            ink.draw(at: .zero)
        }.pngData()
    }

    /// A finished page ends just below its last line.
    static func height(for drawing: PKDrawing) -> CGFloat {
        drawing.strokes.isEmpty ? minHeight : max(minHeight, ceil(drawing.bounds.maxY + 32))
    }

    /// A page's strokes with (0, 0) at the page's top-left corner. Pages from the first version
    /// were cut to just above their first stroke; their strokes move up to match the picture.
    static func drawing(for page: URL, pageHeight: CGFloat) -> PKDrawing {
        guard let data = try? Data(contentsOf: drawingURL(for: page)), let drawing = try? PKDrawing(data: data) else { return PKDrawing() }
        let b = drawing.bounds
        guard !b.isEmpty, b.maxY > pageHeight + 1 else { return drawing }
        return drawing.transformed(using: CGAffineTransform(translationX: 0, y: -max(0, b.minY - 28)))
    }
}

/// Writing on a page where it sits in the note: a live canvas over the page's picture, with
/// Apple's tool picker. The page grows as the writing nears its bottom.
@MainActor
final class InkSession: NSObject, PKCanvasViewDelegate {
    let page: ImageAttachment
    /// A page made for this session: if nothing gets written it goes again.
    let isNew: Bool
    let canvas = PKCanvasView()
    private let picker = PKToolPicker()
    /// In page points; the canvas is scaled when the column is narrower (an iPad page on iPhone).
    let pageWidth: CGFloat
    private(set) var pageHeight: CGFloat
    private(set) var changed = false
    let started = Date()
    /// The page got taller: the note lays out again and the canvas follows.
    var onGrow: (() -> Void)?

    init(page: ImageAttachment, isNew: Bool) {
        self.page = page
        self.isNew = isNew
        let size = page.pointSize
        pageWidth = size.width
        let drawing = Handwriting.drawing(for: page.url, pageHeight: size.height)
        pageHeight = isNew ? size.height : max(size.height, drawing.bounds.isEmpty ? 0 : ceil(drawing.bounds.maxY + Handwriting.room))
        super.init()
        canvas.drawing = drawing
        // No paper: the ink goes straight on the note, in its light or dark look. A faint
        // outline shows where the page ends while writing.
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.drawingPolicy = .default
        canvas.isScrollEnabled = false
        canvas.showsVerticalScrollIndicator = false
        canvas.showsHorizontalScrollIndicator = false
        canvas.contentInsetAdjustmentBehavior = .never
        canvas.clipsToBounds = true
        canvas.delegate = self
        picker.addObserver(canvas)
        page.livePageHeight = pageHeight
    }

    func begin() {
        picker.setVisible(true, forFirstResponder: canvas)
        canvas.becomeFirstResponder()
    }

    /// `frame`: where the page is on screen.
    func place(in frame: CGRect) {
        let scale = frame.width / pageWidth
        if canvas.frame != frame { canvas.frame = frame }
        if abs(canvas.zoomScale - scale) > 0.001 {
            canvas.minimumZoomScale = scale
            canvas.maximumZoomScale = scale
            canvas.zoomScale = scale
        }
        let content = CGSize(width: frame.width, height: pageHeight * scale)
        if canvas.contentSize != content { canvas.contentSize = content }
        canvas.contentOffset = .zero
        canvas.layer.cornerRadius = 14 * scale
        canvas.layer.borderWidth = 1
        canvas.layer.borderColor = UIColor.separator.resolvedColor(with: canvas.traitCollection).cgColor
    }

    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        changed = true
        let b = canvasView.drawing.bounds
        guard !b.isEmpty, b.maxY > pageHeight - Handwriting.room / 2 else { return }
        pageHeight = ceil(b.maxY + Handwriting.room)
        page.livePageHeight = pageHeight
        onGrow?()
    }

    /// Puts the picker away and hands back what was written.
    func end() -> PKDrawing {
        picker.setVisible(false, forFirstResponder: canvas)
        picker.removeObserver(canvas)
        canvas.resignFirstResponder()
        canvas.removeFromSuperview()
        page.livePageHeight = nil
        return canvas.drawing
    }
}

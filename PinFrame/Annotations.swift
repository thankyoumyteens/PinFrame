import AppKit
import CoreText

enum Annotation {
    case arrow(start: CGPoint, end: CGPoint, unit: CGFloat)
    case text(String, anchor: CGPoint, unit: CGFloat, bounds: CGRect? = nil)
    case mosaic(CGRect, blockSize: CGFloat)
}

enum AnnotationTool: Int {
    case arrow, text, mosaic

    var instruction: String {
        switch self {
        case .arrow: return "拖动添加箭头"
        case .text: return "单击放置文字"
        case .mosaic: return "拖动覆盖需要打码的区域"
        }
    }

    func annotation(from first: CGPoint, to last: CGPoint, unit: CGFloat) -> Annotation? {
        switch self {
        case .arrow:
            guard hypot(last.x - first.x, last.y - first.y) >= 3 * unit else { return nil }
            return .arrow(start: first, end: last, unit: unit)
        case .mosaic:
            let region = CGRect(x: min(first.x, last.x), y: min(first.y, last.y),
                                width: abs(first.x - last.x), height: abs(first.y - last.y))
            guard region.width >= 2 * unit, region.height >= 2 * unit else { return nil }
            return .mosaic(region, blockSize: 12 * unit)
        case .text:
            return nil
        }
    }

    func drawDraft(in context: CGContext, from first: CGPoint, to last: CGPoint, clippedTo rect: CGRect) {
        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: rect)
        switch self {
        case .arrow:
            AnnotationRenderer.drawArrow(in: context, start: first, end: last, unit: 1)
        case .mosaic:
            let outline = NSBezierPath(rect: CGRect(x: min(first.x, last.x), y: min(first.y, last.y),
                                                   width: abs(first.x - last.x), height: abs(first.y - last.y)))
            NSColor.black.withAlphaComponent(0.3).setFill()
            outline.fill()
            NSColor.white.setStroke()
            outline.setLineDash([4, 4], count: 2, phase: 0)
            outline.stroke()
        case .text:
            break
        }
    }
}

struct AnnotationDocument {
    let image: CGImage
    private(set) var output: CGImage
    private var annotations: [Annotation] = []

    var canUndo: Bool { !annotations.isEmpty }

    init(image: CGImage) {
        self.image = image
        output = image
    }

    mutating func add(_ annotation: Annotation) throws {
        try update(annotations + [annotation])
    }

    mutating func undo() throws {
        guard canUndo else { return }
        try update(Array(annotations.dropLast()))
    }

    private mutating func update(_ newAnnotations: [Annotation]) throws {
        output = try AnnotationRenderer.render(image, annotations: newAnnotations)
        annotations = newAnnotations
    }
}

enum AnnotationRenderer {
    static func render(_ image: CGImage, annotations: [Annotation]) throws -> CGImage {
        guard !annotations.isEmpty else { return image }
        guard let context = makeContext(width: image.width, height: image.height, colorSpace: image.colorSpace) else {
            throw ScreenshotError.renderFailed
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        for annotation in annotations {
            switch annotation {
            case let .arrow(start, end, unit):
                drawArrow(in: context, start: start, end: end, unit: unit)
            case let .text(text, anchor, unit, bounds):
                drawText(in: context, text: text, anchor: anchor, unit: unit, bounds: bounds)
            case let .mosaic(rect, blockSize):
                try drawMosaic(in: context, rect: rect, blockSize: blockSize)
            }
        }
        guard let rendered = context.makeImage() else { throw ScreenshotError.renderFailed }
        return rendered
    }

    static func drawArrow(in context: CGContext, start: CGPoint, end: CGPoint, unit: CGFloat) {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let length = hypot(dx, dy)
        guard length > 0 else { return }
        let headLength = min(16 * unit, length * 0.5)
        let base = CGPoint(x: end.x - dx / length * headLength, y: end.y - dy / length * headLength)
        let wing = CGPoint(x: -dy / length * headLength * 0.55, y: dx / length * headLength * 0.55)

        context.saveGState()
        context.setLineWidth(3 * unit)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.setStrokeColor(CGColor(red: 1, green: 0.23, blue: 0.27, alpha: 1))
        context.move(to: start)
        context.addLine(to: end)
        context.move(to: CGPoint(x: base.x + wing.x, y: base.y + wing.y))
        context.addLine(to: end)
        context.addLine(to: CGPoint(x: base.x - wing.x, y: base.y - wing.y))
        context.strokePath()
        context.restoreGState()
    }

    private static func drawText(in context: CGContext, text: String, anchor: CGPoint, unit: CGFloat,
                                 bounds: CGRect?) {
        let font = CTFontCreateUIFontForLanguage(.emphasizedSystem, 18 * unit, nil)
            ?? CTFontCreateWithName("Helvetica" as CFString, 18 * unit, nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1)
        ]))
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil))
        let inset = 4 * unit
        let region = bounds ?? CGRect(x: 0, y: 0, width: context.width, height: context.height)
        let x = min(anchor.x, max(region.minX + inset, region.maxX - width - inset))
        let baseline = max(region.minY + descent + inset, min(anchor.y - ascent, region.maxY - ascent - inset))
        let background = CGRect(x: x - inset, y: baseline - descent - inset,
                                width: width + 2 * inset, height: ascent + descent + 2 * inset)
        context.saveGState()
        context.setFillColor(CGColor(gray: 0, alpha: 0.78))
        context.fill(background)
        context.textMatrix = .identity
        context.textPosition = CGPoint(x: x, y: baseline)
        CTLineDraw(line, context)
        context.restoreGState()
    }

    private static func drawMosaic(in context: CGContext, rect: CGRect, blockSize: CGFloat) throws {
        let bounds = CGRect(x: 0, y: 0, width: context.width, height: context.height)
        let rect = rect.standardized.integral.intersection(bounds)
        guard !rect.isEmpty, !rect.isNull else { return }
        let cropRect = CGRect(x: rect.minX, y: bounds.height - rect.maxY, width: rect.width, height: rect.height)
        let columns = max(1, Int(rect.width / blockSize))
        let rows = max(1, Int(rect.height / blockSize))
        guard let patch = context.makeImage()?.cropping(to: cropRect),
              let small = makeContext(width: columns, height: rows, colorSpace: context.colorSpace) else {
            throw ScreenshotError.renderFailed
        }
        small.interpolationQuality = .medium
        small.draw(patch, in: CGRect(x: 0, y: 0, width: columns, height: rows))
        guard let mosaic = small.makeImage() else { throw ScreenshotError.renderFailed }
        context.saveGState()
        context.interpolationQuality = .none
        context.setBlendMode(.copy)
        context.draw(mosaic, in: rect)
        context.restoreGState()
    }

    private static func makeContext(width: Int, height: Int, colorSpace: CGColorSpace?) -> CGContext? {
        guard let colorSpace = colorSpace.flatMap({ $0.model == .rgb ? $0 : nil })
                ?? CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                         bytesPerRow: 0, space: colorSpace,
                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }
}

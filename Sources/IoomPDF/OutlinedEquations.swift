import CoreGraphics
import Foundation

extension PageLayout {
    /// Some PDFs draw each math glyph as a filled Bézier path. A compound
    /// equals sign between such glyphs in a text gap gives us a display region,
    /// even when the text extractor returns neither an operator nor a label.
    func outlinedEquations(outside visuals: [PaperBlock], marks: () -> PDFTableMarks?) -> [PaperBlock] {
        guard split == nil, (6...22).contains(bodyHeight), sourceLines.count >= 2 else { return [] }
        let h = bodyHeight
        let rows = sourceLines.sorted { $0.bounds.minY < $1.bounds.minY }
        // Avoid a content scan on dense pages with no room for a display.
        guard zip(rows, rows.dropFirst()).contains(where: { $1.bounds.minY - $0.bounds.maxY > 1.5 * h })
                || rows.contains(where: { $0.text.first == "(" && Self.equationNumber($0.text) != nil }),
              let shapes = marks()?.outlines, (5..<2048).contains(shapes.count) else { return [] }
        return outlinedEquations(shapes, outside: visuals)
    }

    func outlinedEquations(_ shapes: [PDFTableMarks.Outline], outside visuals: [PaperBlock]) -> [PaperBlock] {
        let h = bodyHeight
        let page = CGRect(origin: .zero, size: size)
        var results: [PaperBlock] = []
        let outlines = shapes.filter { shape in
            let b = shape.bounds
            return b.minY >= topLimit && b.maxY <= bottomLimit && page.contains(b)
                && b.width <= 2 * h && b.height <= 3.5 * h
        }.sorted { $0.bounds.minY < $1.bounds.minY }
        var band: [PDFTableMarks.Outline] = []
        var bounds = CGRect.null
        func isEquals(_ shape: PDFTableMarks.Outline) -> Bool {
            let b = shape.bounds
            return shape.contours == 2 && (0.42 * h...1.25 * h).contains(b.width)
                && (2.25...4.25).contains(b.width / b.height)
        }
        func flush() {
            defer { bounds = .null; band.removeAll(keepingCapacity: true) }
            guard (5...180).contains(band.count), bounds.height >= 0.45 * h, bounds.height <= h * 4,
                  bounds.width > 2 * h,
                  !visuals.contains(where: { $0.bounds.intersects(bounds) || $0.captionBounds?.intersects(bounds) == true })
            else { return }
            let equation = band.contains { shape in
                let b = shape.bounds
                let centeredArrow = shape.rightArrow && band.count >= 8 && b.width > 0.75 * h
                    && abs(b.midX - bounds.midX) < bounds.width * 0.25
                    && abs(bounds.midX - size.width / 2) < h
                return (isEquals(shape) || centeredArrow)
                    && b.minX - bounds.minX > h * 0.32 && bounds.maxX - b.maxX > h * 0.32
            }
            guard equation else { return }
            // Reject chart axes, icons, isolated symbols within a sentence and
            // paths superimposed on a usable text layer.
            let neighbors = sourceLines.filter { $0.bounds.maxY > bounds.minY && $0.bounds.minY < bounds.maxY }
            var labels: [PaperEquationNumber] = []
            for line in neighbors {
                guard line.text.first == "(", let number = Self.equationNumber(line.text),
                      line.bounds.width < 5 * h, !line.bounds.intersects(bounds),
                      max(line.bounds.minX - bounds.maxX, bounds.minX - line.bounds.maxX) < 6 * h else { return }
                labels.append(PaperEquationNumber(value: number, bounds: line.bounds))
            }
            guard labels.count <= 1 else { return }
            let body = labels.isEmpty ? outlinedBody(band, in: bounds) : bounds
            if let tag = labels.first { bounds = bounds.union(tag.bounds) }
            let box = bounds.insetBy(dx: -1, dy: -1).intersection(page)
            var block = PaperBlock(.equation, bounds: box, equationNumbers: labels.isEmpty ? nil : labels)
            block.equationBodyBounds = body
            block.equationPreviewOnly = true
            results.append(block)
        }
        for (index, shape) in outlines.enumerated() {
            if !band.isEmpty, shape.bounds.minY > bounds.maxY + h * 0.4 {
                // A line ending at the equals sign may continue at the same
                // left margin. Only bridge a single, short gap.
                let continued = shape.bounds.minY - bounds.maxY < h * 1.5 && bounds.height < h * 1.6
                    && band.count >= 4 && band.contains { isEquals($0) && $0.bounds.maxX >= bounds.maxX - 1 }
                    && outlines[index...].prefix(160).prefix { $0.bounds.minY < shape.bounds.minY + h }
                        .contains { abs($0.bounds.minX - bounds.minX) < h * 0.6 }
                if !continued { flush() }
            }
            band.append(shape)
            bounds = bounds.union(shape.bounds)
        }
        flush()
        return results
    }

    /// A widely separated parenthesized path group is useful for selecting
    /// just the expression. There is no text evidence for the tag's digits.
    private func outlinedBody(_ shapes: [PDFTableMarks.Outline], in box: CGRect) -> CGRect? {
        let h = bodyHeight
        let ordered = shapes.sorted { $0.bounds.minX < $1.bounds.minX }
        guard let end = ordered.last?.bounds, end.height > h * 0.75, end.width < h * 0.45 else { return nil }
        var body = CGRect.null
        for (i, shape) in ordered.enumerated() {
            let start = shape.bounds
            if (3...7).contains(ordered.count - i), start.minX - body.maxX > h * 1.25,
               body.width > h * 2, end.maxX - start.minX < h * 4,
               abs(start.minY - end.minY) < 0.8, abs(start.height - end.height) < 0.8,
               abs(start.width - end.width) < 0.8 {
                return body.insetBy(dx: -1, dy: -1).intersection(box.insetBy(dx: -1, dy: -1))
            }
            body = body.union(start)
        }
        return nil
    }
}

import CoreGraphics

struct PDFGridRules {
    struct Line {
        let position: CGFloat
        var span: ClosedRange<CGFloat>
    }

    var horizontal: [Line] = []
    var vertical: [Line] = []

    init() {}

    init(on geometry: PageGeometry) {
        self = GridRuleScanner(geometry: geometry).read()
        horizontal = Self.joined(horizontal, gap: 1.8)
        // Some generators leave a gap in vertical borders at each row boundary.
        vertical = Self.joined(vertical, gap: 7)
    }

    private static func joined(_ rules: [Line], gap: CGFloat) -> [Line] {
        var result: [Line] = []
        let ordered = rules.sorted { $0.position < $1.position }
        var start = ordered.startIndex
        while start < ordered.endIndex {
            let position = ordered[start].position
            let end = ordered[start...].firstIndex { $0.position - position > 1.15 } ?? ordered.endIndex
            let group = ordered[start..<end]
            let axis = (position + group.last!.position) / 2
            for rule in group.sorted(by: { $0.span.lowerBound < $1.span.lowerBound }) {
                if let last = result.last, last.position == axis, rule.span.lowerBound <= last.span.upperBound + gap {
                    result[result.count - 1].span = last.span.lowerBound...max(last.span.upperBound, rule.span.upperBound)
                } else {
                    result.append(Line(position: axis, span: rule.span))
                }
            }
            start = end
        }
        return result
    }
}

/// Reads painted rules directly from the PDF content stream without decoding images.
private final class GridRuleScanner {
    private struct State {
        var transform = CGAffineTransform.identity
        var dashed = false
    }

    private let geometry: PageGeometry
    private var state = State()
    private var stack: [State] = []
    private var paths: [[CGPoint]] = []
    private var points: [CGPoint] = []
    private var curved = false
    private var rules = PDFGridRules()
    private var exceededBudget = false

    init(geometry: PageGeometry) { self.geometry = geometry }

    func read() -> PDFGridRules {
        guard let operators = Self.operators else { return PDFGridRules() }
        let content = CGPDFContentStreamCreateWithPage(geometry.page)
        defer { CGPDFContentStreamRelease(content) }
        let scanner = CGPDFScannerCreate(content, operators, Unmanaged.passUnretained(self).toOpaque())
        defer { CGPDFScannerRelease(scanner) }
        guard CGPDFScannerScan(scanner), !exceededBudget else { return PDFGridRules() }
        return rules
    }

    private static let operators: CGPDFOperatorTableRef? = {
        guard let table = CGPDFOperatorTableCreate() else { return nil }
        let callbacks: [(String, CGPDFOperatorCallback)] = [
            ("q", { _, info in
                let s = context(info)
                if s.stack.count < 64 { s.stack.append(s.state) } else { s.exceededBudget = true }
            }),
            ("Q", { _, info in let s = context(info); if let saved = s.stack.popLast() { s.state = saved } }),
            ("cm", { scanner, info in
                let s = context(info)
                if let matrix = pdfPopMatrix(scanner) { s.state.transform = matrix.concatenating(s.state.transform) }
            }),
            ("d", { scanner, info in
                _ = pdfPopNumber(scanner)
                context(info).state.dashed = pdfPopArray(scanner).map { CGPDFArrayGetCount($0) > 0 } ?? false
            }),
            ("m", { scanner, info in context(info).point(scanner, startsPath: true) }),
            ("l", { scanner, info in context(info).point(scanner, startsPath: false) }),
            ("h", { _, info in context(info).closePath() }),
            ("re", { scanner, info in context(info).rectangle(scanner) }),
            ("c", { _, info in context(info).curved = true }),
            ("v", { _, info in context(info).curved = true }),
            ("y", { _, info in context(info).curved = true }),
            ("S", { _, info in context(info).paint(stroke: true, fill: false) }),
            ("s", { _, info in context(info).paint(stroke: true, fill: false, close: true) }),
            ("f", { _, info in context(info).paint(stroke: false, fill: true) }),
            ("F", { _, info in context(info).paint(stroke: false, fill: true) }),
            ("f*", { _, info in context(info).paint(stroke: false, fill: true) }),
            ("B", { _, info in context(info).paint(stroke: true, fill: true) }),
            ("B*", { _, info in context(info).paint(stroke: true, fill: true) }),
            ("b", { _, info in context(info).paint(stroke: true, fill: true, close: true) }),
            ("b*", { _, info in context(info).paint(stroke: true, fill: true, close: true) }),
            ("n", { _, info in context(info).clearPath() }),
        ]
        for (name, callback) in callbacks { CGPDFOperatorTableSetCallback(table, name, callback) }
        return table
    }()

    private static func context(_ info: UnsafeMutableRawPointer?) -> GridRuleScanner {
        Unmanaged<GridRuleScanner>.fromOpaque(info!).takeUnretainedValue()
    }

    private func upright(x: CGFloat, y: CGFloat) -> CGPoint {
        let p = CGPoint(x: x, y: y).applying(state.transform).applying(geometry.pdfToQuartz)
        return CGPoint(x: p.x, y: geometry.size.height - p.y)
    }

    private func point(_ scanner: CGPDFScannerRef, startsPath: Bool) {
        guard !exceededBudget, let y = pdfPopNumber(scanner), let x = pdfPopNumber(scanner) else { return }
        if startsPath { finishSubpath() }
        guard !curved, points.count < 512 else { return }
        points.append(upright(x: x, y: y))
    }

    private func rectangle(_ scanner: CGPDFScannerRef) {
        guard !exceededBudget, let height = pdfPopNumber(scanner), let width = pdfPopNumber(scanner),
              let y = pdfPopNumber(scanner), let x = pdfPopNumber(scanner) else { return }
        finishSubpath()
        let start = upright(x: x, y: y)
        points = [start, upright(x: x + width, y: y), upright(x: x + width, y: y + height),
                  upright(x: x, y: y + height), start]
        finishSubpath()
    }

    private func finishSubpath() {
        if !curved, points.count >= 2, paths.count < 512 { paths.append(points) }
        points.removeAll(keepingCapacity: true)
        curved = false
    }

    private func closePath() {
        if let start = points.first { points.append(start) }
    }

    private func clearPath() {
        points.removeAll(keepingCapacity: true)
        paths.removeAll(keepingCapacity: true)
        curved = false
    }

    private func paint(stroke: Bool, fill: Bool, close: Bool = false) {
        defer { clearPath() }
        guard !exceededBudget else { return }
        if close { closePath() }
        finishSubpath()
        for path in paths {
            if fill, path.count >= 4 {
                let rect = path.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
                if rect.width <= 2 || rect.height <= 2 {
                    record(from: CGPoint(x: rect.minX, y: rect.minY),
                           to: CGPoint(x: rect.maxX, y: rect.maxY), tolerance: 2)
                    continue
                }
            }
            if stroke, !state.dashed {
                for (start, end) in zip(path, path.dropFirst()) { record(from: start, to: end, tolerance: 0.65) }
            }
        }
    }

    private func record(from a: CGPoint, to b: CGPoint, tolerance: CGFloat) {
        guard a.x.isFinite, a.y.isFinite, b.x.isFinite, b.y.isFinite else { return }
        guard rules.horizontal.count + rules.vertical.count < 2048 else { exceededBudget = true; return }
        let dx = abs(a.x - b.x), dy = abs(a.y - b.y)
        if dx >= 6, dy <= tolerance {
            let position = (a.y + b.y) / 2
            let start = max(0, min(a.x, b.x))
            let end = min(geometry.size.width, max(a.x, b.x))
            if (0...geometry.size.height).contains(position), end - start >= 6 {
                rules.horizontal.append(.init(position: position, span: start...end))
            }
        } else if dy >= 6, dx <= tolerance {
            let position = (a.x + b.x) / 2
            let start = max(0, min(a.y, b.y))
            let end = min(geometry.size.height, max(a.y, b.y))
            if (0...geometry.size.width).contains(position), end - start >= 6 {
                rules.vertical.append(.init(position: position, span: start...end))
            }
        }
    }
}

import AppKit
import GlintCore

enum Tool: String, CaseIterable, Identifiable {
    case select, arrow, rectangle, ellipse, line, pen, highlight, spotlight, text, counter, blur, pixelate, redact, crop
    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .select: "cursorarrow"
        case .arrow: "arrow.up.right"
        case .rectangle: "rectangle"
        case .ellipse: "circle"
        case .line: "line.diagonal"
        case .pen: "scribble"
        case .highlight: "highlighter"
        case .spotlight: "light.max"
        case .text: "textformat"
        case .counter: "1.circle"
        case .blur: "drop.halffull"
        case .pixelate: "checkerboard.rectangle"
        case .redact: "rectangle.fill"
        case .crop: "crop"
        }
    }

    /// Single-letter shortcut, shown in the tooltip.
    var key: Character {
        switch self {
        case .select: "v"; case .arrow: "a"; case .rectangle: "r"; case .ellipse: "o"; case .line: "l"
        case .pen: "d"; case .highlight: "h"; case .spotlight: "s"; case .text: "t"; case .counter: "n"
        case .blur: "u"; case .pixelate: "p"; case .redact: "b"; case .crop: "c"
        }
    }

    var title: String {
        switch self {
        case .select: "Select"; case .arrow: "Arrow"; case .rectangle: "Rectangle"; case .ellipse: "Ellipse"
        case .line: "Line"; case .pen: "Pen"; case .highlight: "Highlight"; case .spotlight: "Spotlight"
        case .text: "Text"; case .counter: "Step counter"; case .blur: "Blur"; case .pixelate: "Pixelate"
        case .redact: "Black out"; case .crop: "Crop"
        }
    }
}

enum StrokeSize: CGFloat, CaseIterable, Identifiable {
    case small = 3, medium = 6, large = 10
    var id: CGFloat { rawValue }
}

@MainActor
final class EditorModel: ObservableObject {
    @Published private(set) var document: Document
    @Published var tool: Tool = .arrow { didSet { if tool != .select { selectedID = nil } } }
    @Published var color: RGBA = .red { didSet { restyleSelection() } }
    @Published var size: StrokeSize = .medium { didSet { restyleSelection() } }
    @Published var selectedID: Annotation.ID?
    /// What a scan found, and how much of it wasn't covered yet.
    struct Redaction { let found: Int, covered: Int }
    /// The running Redact scan, if any. Until it ends, an export would show the secrets.
    @Published private(set) var redaction: Task<Redaction, Error>?
    var isRedacting: Bool { redaction != nil }
    @Published var backdrop: Int? { didSet { document.apply { $0.backdrop = backdrop.map { Backdrop.presets[$0] } } } }

    let capture: Capture

    init(capture: Capture) {
        self.capture = capture
        document = Document(image: capture.bareWindow ?? capture.image, scale: capture.scale, windowShadow: capture.bareWindow != nil)
    }

    /// Stroke width in image pixels — same visual weight on Retina and non-Retina shots.
    var lineWidth: CGFloat { size.rawValue * document.scale }
    var textSize: CGFloat { (14 + size.rawValue * 2.5) * document.scale }

    func mutate(_ change: (inout Document) -> Void) { change(&document) }

    func add(_ kind: Annotation.Kind) {
        let annotation = Annotation(kind, color: kind.hasOwnStyle ? .black : color, lineWidth: lineWidth)
        mutate { $0.add(annotation) }
        selectedID = annotation.id
    }

    func undo() { mutate { $0.undo() }; selectedID = nil }
    func redo() { mutate { $0.redo() }; selectedID = nil }

    func deleteSelection() {
        guard let id = selectedID else { return }
        mutate { $0.remove(id: id) }
        selectedID = nil
    }

    func nudge(_ d: CGSize) {
        guard let id = selectedID, let a = document.annotations.first(where: { $0.id == id }) else { return }
        mutate { $0.replace(a.offset(by: d)) }
    }

    private func restyleSelection() {
        guard let id = selectedID, var a = document.annotations.first(where: { $0.id == id }), !a.kind.hasOwnStyle else { return }
        a.color = color
        a.lineWidth = lineWidth
        if case let .text(s, o, _) = a.kind { a.kind = .text(s, at: o, size: textSize) }
        mutate { $0.replace(a) }
    }

    /// Finds emails, phone numbers, IBANs, card numbers, API keys, tokens and IPs with
    /// on-device OCR and covers them — as ordinary annotations, so each can be moved
    /// or deleted if it caught too much.
    func autoRedact() async throws -> Redaction {
        if let redaction { return try await redaction.value }
        let scan = Task { try await coverSensitiveRegions() }
        redaction = scan
        return try await scan.value
    }

    private func coverSensitiveRegions() async throws -> Redaction {
        capture.withdrawCopy()
        defer { redaction = nil }  // before anyone waiting for the scan carries on
        let regions = try await TextRecognizer.sensitiveRegions(in: document.image, kinds: Prefs.redactKinds, customTerms: Prefs.customTerms)
        let existing = document.annotations.compactMap { a -> CGRect? in
            switch a.kind {
            case let .filledRectangle(r): r
            // Weaker than a solid box: when that's the style now, cover it again.
            case let .pixelate(r), let .blur(r): Prefs.redactStyle == .solid ? nil : r
            default: nil
            }
        }
        let new = regions.filter { !existing.contains($0) && !existing.contains($0.integral) }
        if !new.isEmpty {
            mutate { doc in doc.apply { state in state.annotations += new.map(Prefs.redactStyle.annotation) } }
        }
        capture.returnCopy(as: try export())
        return Redaction(found: regions.count, covered: new.count)
    }

    func recognizedText() async throws -> String { try await TextRecognizer.text(in: export()) }

    /// Throws rather than falling back to the bare screenshot, which would show what's covered.
    func export() throws -> CGImage {
        guard let image = document.render() else { throw Capture.FileError.encoding }
        return image
    }
}

extension Annotation.Kind {
    /// Marks that ignore the color and stroke pickers: their look is the point.
    var hasOwnStyle: Bool {
        switch self { case .pixelate, .blur, .filledRectangle, .spotlight: true; default: false }
    }
}

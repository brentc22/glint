import CoreGraphics
@preconcurrency import Vision

/// On-device text recognition (Apple Vision) — nothing leaves the Mac.
public enum TextRecognizer {
    public struct Line: Sendable {
        public let text: String
        /// Image pixels, top-left origin.
        public let frame: CGRect
    }

    public enum ReadError: LocalizedError {
        case failed
        public var errorDescription: String? { "Glint couldn't read this image" }
    }

    /// All text in the image, top to bottom. Vision often returns one line in pieces
    /// (a label, then a value); pieces at the same height are joined left to right.
    public static func text(in image: CGImage) async throws -> String {
        joinRows(try await recognize(image).map(\.line))
    }

    static func joinRows(_ lines: [Line]) -> String {
        var rows: [[Line]] = []
        for line in lines.sorted(by: { $0.frame.midY < $1.frame.midY }) {
            if let last = rows.last?.first,
               abs(last.frame.midY - line.frame.midY) < min(last.frame.height, line.frame.height) / 2 {
                rows[rows.count - 1].append(line)
            } else {
                rows.append([line])
            }
        }
        return rows.map { $0.sorted { $0.frame.minX < $1.frame.minX }.map(\.text).joined(separator: " ") }
            .joined(separator: "\n")
    }

    /// Payloads of QR codes and other barcodes in the image.
    public static func barcodes(in image: CGImage) async -> [String] {
        await Task.detached(priority: .userInitiated) {
            let request = VNDetectBarcodesRequest()
            try? VNImageRequestHandler(cgImage: image).perform([request])
            return (request.results ?? []).compactMap(\.payloadStringValue)
        }.value
    }

    /// Pixel rectangles covering sensitive values, padded a little so glyph edges
    /// don't peek out from under the cover. Throws when the image couldn't be read: that is
    /// not the same as "nothing sensitive here", and callers must not treat it that way.
    public static func sensitiveRegions(in image: CGImage,
                                        kinds: Set<SensitiveMatcher.Kind> = Set(SensitiveMatcher.Kind.allCases),
                                        customTerms: [String] = []) async throws -> [CGRect] {
        let results = try await recognize(image)
        // A form or table puts the label and the password in separate pieces of text.
        let labelled = kinds.contains(.apiKey) ? labelledValues(results.map(\.line)) : []
        return results.enumerated().flatMap { index, result -> [CGRect] in
            if labelled.contains(index) { return [padded(result.line.frame)] }
            return SensitiveMatcher.matches(in: result.line.text, kinds: kinds, customTerms: customTerms).map { match in
                // No box for just the match: cover the whole line rather than nothing.
                guard let box = try? result.candidate.boundingBox(for: match.range)?.boundingBox else { return padded(result.line.frame) }
                return padded(pixels(box, result.tileSize).offsetBy(dx: 0, dy: CGFloat(result.offsetY)))
            }
        }
    }

    private static func padded(_ rect: CGRect) -> CGRect { rect.insetBy(dx: -rect.height * 0.2, dy: -rect.height * 0.2) }

    /// Indices of the lines that are the value next to a "Password" or "API key" label: the
    /// nearest piece of text to the right of it, at the same height.
    static func labelledValues(_ lines: [Line]) -> Set<Int> {
        var found: Set<Int> = []
        for label in lines where SensitiveMatcher.isSecretLabel(label.text) {
            let right = lines.indices.filter {
                lines[$0].frame.minX >= label.frame.maxX
                    && abs(lines[$0].frame.midY - label.frame.midY) < min(lines[$0].frame.height, label.frame.height) / 2
            }
            if let value = right.min(by: { lines[$0].frame.minX < lines[$1].frame.minX }),
               SensitiveMatcher.isSecret(lines[value].text, labelled: label.text) { found.insert(value) }
        }
        return found
    }

    private struct Recognized: @unchecked Sendable {  // VNRecognizedText is immutable once produced
        let line: Line
        let candidate: VNRecognizedText
        /// The candidate's boxes are normalized to its tile: where it starts, how big it is.
        let offsetY: Int
        let tileSize: CGSize
    }

    private static func recognize(_ image: CGImage) async throws -> [Recognized] {
        try await Task.detached(priority: .userInitiated) {
            // Vision scales the whole image to its working size, so on a tall scrolling
            // capture the text ends up too small to read. Tall images go in overlapping
            // tiles; a line found twice in an overlap is kept once.
            var found: [Recognized] = []
            for tile in tiles(width: image.width, height: image.height) {
                guard let piece = image.cropping(to: tile) else { throw ReadError.failed }
                for r in try recognizeTile(piece) {
                    let frame = r.line.frame.offsetBy(dx: 0, dy: tile.minY)
                    let duplicate = found.contains { $0.line.text == r.line.text && $0.line.frame.intersects(frame) }
                    if !duplicate {
                        found.append(Recognized(line: Line(text: r.line.text, frame: frame), candidate: r.candidate,
                                                offsetY: Int(tile.minY), tileSize: tile.size))
                    }
                }
            }
            return found.sorted { ($0.line.frame.minY, $0.line.frame.minX) < ($1.line.frame.minY, $1.line.frame.minX) }
        }.value
    }

    /// Tiles at most 1.5× as tall as wide (min 1000 px), overlapping by 80 px so no line
    /// is only ever seen cut in half.
    static func tiles(width: Int, height: Int) -> [CGRect] {
        let tileHeight = max(1000, width * 3 / 2)
        guard height > tileHeight else { return [CGRect(x: 0, y: 0, width: width, height: height)] }
        let overlap = 80
        return stride(from: 0, to: height - overlap, by: tileHeight - overlap).map {
            CGRect(x: 0, y: $0, width: width, height: min(tileHeight, height - $0))
        }
    }

    /// macOS prepares its text model the first time a new version of an app uses it, which can
    /// take half a minute. Doing that ahead of time keeps it out of the first Redact.
    public static func prepare() async throws {
        guard let sample = Renderer.draw(size: CGSize(width: 400, height: 100), { ctx in
            ctx.setFillColor(CGColor(gray: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 400, height: 100))
        }).flatMap({ Renderer.render($0, annotations: [Annotation(.text("Glint 123", at: CGPoint(x: 40, y: 30), size: 36), color: .black)]) })
        else { throw ReadError.failed }
        _ = try await text(in: sample)
    }

    /// One at a time: two first scans at once make macOS prepare the model twice, which is slow
    /// and can leave the Neural Engine failing for the rest of the process.
    private static let vision = NSLock()

    private static func perform(_ request: VNRecognizeTextRequest, on image: CGImage) throws -> [VNRecognizedTextObservation] {
        try vision.withLock {
            do {
                try VNImageRequestHandler(cgImage: image).perform([request])
            } catch {
                // The same model on the CPU: slower, equally accurate, and unaffected.
                for (stage, devices) in try request.supportedComputeStageDevices {
                    if let cpu = devices.first(where: { if case .cpu = $0 { true } else { false } }) {
                        request.setComputeDevice(cpu, for: stage)
                    }
                }
                try VNImageRequestHandler(cgImage: image).perform([request])
            }
            guard let results = request.results else { throw ReadError.failed }
            return results
        }
    }

    private static func recognizeTile(_ image: CGImage) throws -> [Recognized] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        // Correction "fixes" codes, keys and IBANs into dictionary words.
        request.usesLanguageCorrection = false
        request.automaticallyDetectsLanguage = true
        let results: [VNRecognizedTextObservation]
        do { results = try perform(request, on: image) } catch { throw ReadError.failed }
        let size = CGSize(width: image.width, height: image.height)
        return results.compactMap { observation -> Recognized? in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            return Recognized(line: Line(text: candidate.string, frame: pixels(observation.boundingBox, size)),
                              candidate: candidate, offsetY: 0, tileSize: size)
        }
    }

    /// Vision's normalized, bottom-left boxes → image pixels, top-left origin.
    static func pixels(_ box: CGRect, _ size: CGSize) -> CGRect {
        CGRect(x: box.minX * size.width, y: (1 - box.maxY) * size.height,
               width: box.width * size.width, height: box.height * size.height)
    }
}

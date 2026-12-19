import CoreGraphics
import Foundation
import ImageIO
import Vision

protocol ImageTextExtracting: Sendable {
    func extractText(from imageData: Data) async -> String?
    func extractQRCode(from imageData: Data) async -> String?
}

struct VisionImageExtractor: ImageTextExtracting {
    struct LeadingTokenParts: Equatable {
        let trimmed: String
        let firstToken: String
        let firstTokenRange: Range<String.Index>
        let rest: String
        let nextWord: String
        let nextWordRange: Range<String.Index>
    }

    struct DecodedImage {
        let image: CGImage
        let orientation: CGImagePropertyOrientation
    }

    private final class CancellableRequestBox: @unchecked Sendable {
        private let lock = NSLock()
        private var request: VNRequest?
        private var isCancelled = false

        var cancelled: Bool {
            lock.withLock { isCancelled }
        }

        func register(_ request: VNRequest) -> Bool {
            let shouldCancelNow: Bool = lock.withLock {
                if isCancelled {
                    return true
                }
                self.request = request
                return false
            }
            if shouldCancelNow {
                request.cancel()
                return false
            }
            return true
        }

        func clear() {
            lock.withLock {
                request = nil
            }
        }

        func cancel() {
            let active: VNRequest? = lock.withLock {
                isCancelled = true
                return request
            }
            active?.cancel()
        }
    }

    init() {}

    func extractText(from imageData: Data) async -> String? {
        await runCancellable(imageData: imageData) { data, box in
            Self.recognizeTextSync(from: data, cancellationBox: box)
        }
    }

    func extractQRCode(from imageData: Data) async -> String? {
        await runCancellable(imageData: imageData) { data, box in
            Self.detectQRCodeSync(from: data, cancellationBox: box)
        }
    }

    private func runCancellable(
        imageData: Data,
        work: @escaping @Sendable (Data, CancellableRequestBox) -> String?
    ) async -> String? {
        guard !Task.isCancelled else {
            return nil
        }
        let box = CancellableRequestBox()
        let detached = Task.detached(priority: .userInitiated) { () -> String? in
            guard !box.cancelled, !Task.isCancelled else {
                return nil
            }
            let result = work(imageData, box)
            guard !box.cancelled, !Task.isCancelled else {
                return nil
            }
            return result
        }
        return await withTaskCancellationHandler {
            await detached.value
        } onCancel: {
            box.cancel()
            detached.cancel()
        }
    }

    static func recognizeTextSync(from imageData: Data) -> String? {
        recognizeTextSync(from: imageData, cancellationBox: nil)
    }

    private static func recognizeTextSync(
        from imageData: Data,
        cancellationBox: CancellableRequestBox?
    ) -> String? {
        guard cancellationBox?.cancelled != true,
              let decoded = decodeCGImage(from: imageData) else {
            return nil
        }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        if let supported = try? request.supportedRecognitionLanguages() {
            let languages = resolvedRecognitionLanguages(supportedLanguages: supported)
            if !languages.isEmpty {
                request.recognitionLanguages = languages
            }
        }

        if let cancellationBox, !cancellationBox.register(request) {
            return nil
        }
        defer { cancellationBox?.clear() }

        let handler = VNImageRequestHandler(
            cgImage: decoded.image,
            orientation: decoded.orientation,
            options: [:]
        )
        do {
            try handler.perform([request])
        } catch {
            return nil
        }

        guard cancellationBox?.cancelled != true,
              let observations = request.results,
              !observations.isEmpty else {
            return nil
        }
        let lines = observations.compactMap { cleanRecognizedLine(from: $0) }
        guard !lines.isEmpty else {
            return nil
        }
        return lines.joined(separator: "\n")
    }

    static func resolvedRecognitionLanguages(
        preferredLanguages: [String] = Locale.preferredLanguages,
        supportedLanguages: [String]
    ) -> [String] {
        guard !supportedLanguages.isEmpty else {
            return []
        }
        let supportedByLowercased = Dictionary(
            supportedLanguages.map { ($0.lowercased(), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var result: [String] = []
        var seen: Set<String> = []
        for candidate in preferredLanguages + ["ru-RU", "en-US"] {
            let normalized = candidate.replacingOccurrences(of: "_", with: "-").lowercased()
            let matched: String?
            if let exact = supportedByLowercased[normalized] {
                matched = exact
            } else {
                let prefix = normalized.split(separator: "-").first.map(String.init) ?? normalized
                matched = supportedLanguages.first {
                    $0.lowercased().split(separator: "-").first.map(String.init) == prefix
                }
            }
            if let matched, seen.insert(matched).inserted {
                result.append(matched)
            }
        }
        return result
    }

    static func extractLeadingTokenParts(from raw: String) -> LeadingTokenParts? {
        guard let contentStart = raw.firstIndex(where: { !$0.isWhitespace && !$0.isNewline }),
              let lastContent = raw.lastIndex(where: { !$0.isWhitespace && !$0.isNewline }) else {
            return nil
        }
        let contentEnd = raw.index(after: lastContent)
        let trimmed = String(raw[contentStart..<contentEnd])

        guard let firstWhitespace = raw[contentStart..<contentEnd].firstIndex(where: { $0.isWhitespace }),
              firstWhitespace > contentStart,
              let restStart = raw[firstWhitespace..<contentEnd].firstIndex(where: { !$0.isWhitespace }) else {
            return nil
        }

        let firstTokenRange = contentStart..<firstWhitespace
        let firstToken = String(raw[firstTokenRange])
        let restRange = restStart..<contentEnd
        let rest = String(raw[restRange])

        guard firstToken.count == 1,
              let restFirst = rest.unicodeScalars.first,
              CharacterSet.alphanumerics.contains(restFirst) else {
            return nil
        }

        let nextWordEnd = raw[restRange].firstIndex(where: { $0.isWhitespace }) ?? contentEnd
        let nextWordRange = restStart..<nextWordEnd
        let nextWord = String(raw[nextWordRange])
        guard nextWord.count >= 2 else {
            return nil
        }

        return LeadingTokenParts(
            trimmed: trimmed,
            firstToken: firstToken,
            firstTokenRange: firstTokenRange,
            rest: rest,
            nextWord: nextWord,
            nextWordRange: nextWordRange
        )
    }

    /// Strips a leading UI icon that accurate neural OCR occasionally hallucinates as a
    /// standalone single glyph (e.g. `C`, `•`, `©`) in front of menu or list text, while
    /// preserving real single-letter words (`A`, `I`, `В`, `С`) and normal bullet lists.
    private static func cleanRecognizedLine(from observation: VNRecognizedTextObservation) -> String? {
        let candidates = observation.topCandidates(5)
        guard let top = candidates.first else {
            return nil
        }
        let trimmed = top.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return nil
        }

        guard let parts = extractLeadingTokenParts(from: top.string),
              let firstScalar = parts.firstToken.unicodeScalars.first,
              let tokenBox = try? top.boundingBox(for: parts.firstTokenRange)?.boundingBox,
              let nextWordBox = try? top.boundingBox(for: parts.nextWordRange)?.boundingBox,
              nextWordBox.width > 0 else {
            return trimmed
        }

        let averageCharacterWidth = nextWordBox.width / Double(parts.nextWord.count)
        guard averageCharacterWidth > 0 else {
            return trimmed
        }
        let widthRatio = tokenBox.width / averageCharacterWidth
        let spanRatio = (nextWordBox.minX - tokenBox.minX) / averageCharacterWidth

        let isSymbolLike = !CharacterSet.alphanumerics.contains(firstScalar)
        var distinctLeadingTokens: Set<String> = [parts.firstToken]
        var hasOmissionCandidate = false
        for candidate in candidates.dropFirst() where candidate.confidence >= 0.4 {
            let text = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
            if text == parts.rest {
                hasOmissionCandidate = true
                distinctLeadingTokens.insert("")
            } else if text.hasSuffix(" " + parts.rest) {
                let prefix = String(text.dropLast(parts.rest.count + 1))
                    .trimmingCharacters(in: .whitespaces)
                if !prefix.isEmpty {
                    distinctLeadingTokens.insert(prefix)
                }
            }
        }
        let isDisputed = hasOmissionCandidate || distinctLeadingTokens.count >= 2

        let isHallucinatedIcon = (widthRatio >= 1.80)
            || ((widthRatio >= 1.42 || spanRatio >= 1.72) && (isSymbolLike || isDisputed))
        return isHallucinatedIcon ? parts.rest : trimmed
    }

    static func detectQRCodeSync(from imageData: Data) -> String? {
        detectQRCodeSync(from: imageData, cancellationBox: nil)
    }

    private static func detectQRCodeSync(
        from imageData: Data,
        cancellationBox: CancellableRequestBox?
    ) -> String? {
        guard cancellationBox?.cancelled != true,
              let decoded = decodeCGImage(from: imageData) else {
            return nil
        }
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]

        if let cancellationBox, !cancellationBox.register(request) {
            return nil
        }
        defer { cancellationBox?.clear() }

        let handler = VNImageRequestHandler(
            cgImage: decoded.image,
            orientation: decoded.orientation,
            options: [:]
        )
        do {
            try handler.perform([request])
        } catch {
            return nil
        }

        guard cancellationBox?.cancelled != true,
              let observations = request.results,
              !observations.isEmpty else {
            return nil
        }
        let entries: [(payload: String, boundingBox: CGRect)] = observations.compactMap { observation in
            guard let payload = observation.payloadStringValue?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                  !payload.isEmpty else {
                return nil
            }
            return (payload: payload, boundingBox: observation.boundingBox)
        }
        let payloads = orderedQRPayloads(from: entries)
        guard !payloads.isEmpty else {
            return nil
        }
        return payloads.joined(separator: "\n")
    }

    /// Sorts QR observations top-to-bottom (descending normalized Y in Vision coordinates)
    /// and left-to-right (ascending X) within visual rows, then deduplicates payloads.
    static func orderedQRPayloads(from entries: [(payload: String, boundingBox: CGRect)]) -> [String] {
        guard !entries.isEmpty else {
            return []
        }
        let sortedByY = entries.sorted { lhs, rhs in
            if lhs.boundingBox.midY != rhs.boundingBox.midY {
                return lhs.boundingBox.midY > rhs.boundingBox.midY
            }
            if lhs.boundingBox.minX != rhs.boundingBox.minX {
                return lhs.boundingBox.minX < rhs.boundingBox.minX
            }
            return lhs.payload < rhs.payload
        }

        var rows: [[(payload: String, boundingBox: CGRect)]] = []
        for entry in sortedByY {
            if let lastRowIndex = rows.indices.last,
               let anchor = rows[lastRowIndex].first {
                let tolerance = max(0.02, min(anchor.boundingBox.height, entry.boundingBox.height) * 0.5)
                if abs(anchor.boundingBox.midY - entry.boundingBox.midY) <= tolerance {
                    rows[lastRowIndex].append(entry)
                    continue
                }
            }
            rows.append([entry])
        }

        var seen: Set<String> = []
        var payloads: [String] = []
        for row in rows {
            let sortedRow = row.sorted { lhs, rhs in
                if lhs.boundingBox.minX != rhs.boundingBox.minX {
                    return lhs.boundingBox.minX < rhs.boundingBox.minX
                }
                if lhs.boundingBox.midY != rhs.boundingBox.midY {
                    return lhs.boundingBox.midY > rhs.boundingBox.midY
                }
                return lhs.payload < rhs.payload
            }
            for entry in sortedRow where seen.insert(entry.payload).inserted {
                payloads.append(entry.payload)
            }
        }
        return payloads
    }

    static func decodeCGImage(from data: Data) -> DecodedImage? {
        guard !data.isEmpty,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }
        let orientation = readImageOrientation(from: source)
        return DecodedImage(image: cgImage, orientation: orientation)
    }

    private static func readImageOrientation(from source: CGImageSource) -> CGImagePropertyOrientation {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            return .up
        }
        if let rawValue = (properties[kCGImagePropertyOrientation] as? NSNumber)?.uint32Value,
           let orientation = CGImagePropertyOrientation(rawValue: rawValue) {
            return orientation
        }
        if let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any],
           let rawValue = (tiff[kCGImagePropertyTIFFOrientation] as? NSNumber)?.uint32Value,
           let orientation = CGImagePropertyOrientation(rawValue: rawValue) {
            return orientation
        }
        return .up
    }
}

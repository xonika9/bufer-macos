import BuferCore
import CoreGraphics
import Foundation
import Vision

protocol ImageTextExtracting: Sendable {
    func extractText(from imageData: Data) async -> String?
    func extractQRCode(from imageData: Data) async -> String?
}

struct VisionImageExtractor: ImageTextExtracting {
    private static let maxVisionDimension = 4096

    struct LeadingTokenParts: Equatable {
        let trimmed: String
        let firstToken: String
        let firstTokenRange: Range<String.Index>
        let rest: String
        let restRange: Range<String.Index>
        let nextWord: String
        let nextWordRange: Range<String.Index>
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

    private static func performRequest<Observation>(
        on imageData: Data,
        cancellationBox: CancellableRequestBox?,
        makeRequest: () -> VNRequest,
        results: (VNRequest) -> [Observation]?
    ) -> [Observation]? {
        guard cancellationBox?.cancelled != true,
              let cgImage = decodeCGImage(from: imageData) else { return nil }
        let request = makeRequest()
        if let cancellationBox, !cancellationBox.register(request) { return nil }
        defer { cancellationBox?.clear() }
        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return nil
        }
        guard cancellationBox?.cancelled != true,
              let observations = results(request),
              !observations.isEmpty else { return nil }
        return observations
    }

    private static func recognizeTextSync(
        from imageData: Data,
        cancellationBox: CancellableRequestBox?
    ) -> String? {
        guard let observations = performRequest(
            on: imageData,
            cancellationBox: cancellationBox,
            makeRequest: {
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
                return request
            },
            results: { ($0 as? VNRecognizeTextRequest)?.results }
        ) else { return nil }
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
            restRange: restRange,
            nextWord: nextWord,
            nextWordRange: nextWordRange
        )
    }

    /// Evaluates whether a leading single-glyph token is a hallucinated UI icon based on
    /// line geometry. Preferring the full remaining text width keeps the character-width
    /// reference accurate even when Vision absorbs the icon-to-label gap into the first
    /// word's box, while incorporating `observationBox.minX` and the visual gap catches
    /// narrow icons separated from menu labels.
    static func shouldStripLeadingToken(
        firstToken: String,
        tokenBox: CGRect,
        nextWordBox: CGRect,
        nextWordCount: Int,
        restBox: CGRect? = nil,
        restNonSpaceCount: Int = 0,
        observationBox: CGRect? = nil,
        isDisputed: Bool
    ) -> Bool {
        guard firstToken.count == 1,
              let firstScalar = firstToken.unicodeScalars.first,
              !tokenBox.isNull,
              tokenBox.width > 0,
              tokenBox.width.isFinite,
              tokenBox.minX.isFinite,
              tokenBox.maxX.isFinite,
              !nextWordBox.isNull,
              nextWordBox.width > 0,
              nextWordBox.width.isFinite,
              nextWordBox.minX.isFinite,
              nextWordCount > 0 else {
            return false
        }

        let averageCharacterWidth: Double
        if let restBox,
           !restBox.isNull,
           restBox.width > 0,
           restBox.width.isFinite,
           restNonSpaceCount > 0 {
            averageCharacterWidth = restBox.width / Double(restNonSpaceCount)
        } else {
            averageCharacterWidth = nextWordBox.width / Double(nextWordCount)
        }
        guard averageCharacterWidth > 0, averageCharacterWidth.isFinite else {
            return false
        }

        let leadingMinX: Double
        if let observationBox,
           !observationBox.isNull,
           observationBox.width > 0,
           observationBox.minX.isFinite {
            leadingMinX = min(tokenBox.minX, observationBox.minX)
        } else {
            leadingMinX = tokenBox.minX
        }

        let effectiveTokenWidth = max(tokenBox.width, tokenBox.maxX - leadingMinX)
        let widthRatio = effectiveTokenWidth / averageCharacterWidth
        let spanRatio = max(0, nextWordBox.minX - leadingMinX) / averageCharacterWidth
        let gapRatio = max(0, nextWordBox.minX - tokenBox.maxX) / averageCharacterWidth

        let isSymbolLike = !CharacterSet.alphanumerics.contains(firstScalar)
        return (widthRatio >= 1.80)
            || ((widthRatio >= 1.42 || spanRatio >= 1.72 || gapRatio >= 1.15) && (isSymbolLike || isDisputed))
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
              let tokenBox = try? top.boundingBox(for: parts.firstTokenRange)?.boundingBox,
              let nextWordBox = try? top.boundingBox(for: parts.nextWordRange)?.boundingBox,
              nextWordBox.width > 0 else {
            return trimmed
        }

        let restBox = try? top.boundingBox(for: parts.restRange)?.boundingBox
        let restNonSpaceCount = parts.rest.reduce(into: 0) { count, character in
            if !character.isWhitespace {
                count += 1
            }
        }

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

        let isHallucinatedIcon = shouldStripLeadingToken(
            firstToken: parts.firstToken,
            tokenBox: tokenBox,
            nextWordBox: nextWordBox,
            nextWordCount: parts.nextWord.count,
            restBox: restBox,
            restNonSpaceCount: restNonSpaceCount,
            observationBox: observation.boundingBox,
            isDisputed: isDisputed
        )
        return isHallucinatedIcon ? parts.rest : trimmed
    }

    static func detectQRCodeSync(from imageData: Data) -> String? {
        detectQRCodeSync(from: imageData, cancellationBox: nil)
    }

    private static func detectQRCodeSync(
        from imageData: Data,
        cancellationBox: CancellableRequestBox?
    ) -> String? {
        guard let observations = performRequest(
            on: imageData,
            cancellationBox: cancellationBox,
            makeRequest: {
                let request = VNDetectBarcodesRequest()
                request.symbologies = [.qr]
                return request
            },
            results: { ($0 as? VNDetectBarcodesRequest)?.results }
        ) else { return nil }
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

    /// `BuferImageCodec.decodeBoundedImage` already applies EXIF orientation, so Vision
    /// must receive `.up` for the returned bitmap to avoid rotating it twice.
    static func decodeCGImage(from data: Data) -> CGImage? {
        guard !data.isEmpty, data.count <= BuferConstants.maxImagePayloadBytes else {
            return nil
        }
        return BuferImageCodec.decodeBoundedImage(from: data, maxPixelSize: maxVisionDimension)
    }
}

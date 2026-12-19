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

    init() {}

    func extractText(from imageData: Data) async -> String? {
        await Task.detached(priority: .userInitiated) {
            Self.recognizeTextSync(from: imageData)
        }.value
    }

    func extractQRCode(from imageData: Data) async -> String? {
        await Task.detached(priority: .userInitiated) {
            Self.detectQRCodeSync(from: imageData)
        }.value
    }

    static func recognizeTextSync(from imageData: Data) -> String? {
        guard let cgImage = decodeCGImage(from: imageData) else {
            return nil
        }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return nil
        }

        guard let observations = request.results, !observations.isEmpty else {
            return nil
        }
        let lines = observations.compactMap { cleanRecognizedLine(from: $0) }
        guard !lines.isEmpty else {
            return nil
        }
        return lines.joined(separator: "\n")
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

        guard let firstSpace = trimmed.firstIndex(of: " "),
              firstSpace > trimmed.startIndex,
              let restStart = trimmed[firstSpace...].firstIndex(where: { !$0.isWhitespace }) else {
            return trimmed
        }
        let firstToken = String(trimmed[trimmed.startIndex..<firstSpace])
        let rest = String(trimmed[restStart...])

        guard firstToken.count == 1,
              let firstScalar = firstToken.unicodeScalars.first,
              let restFirst = rest.unicodeScalars.first,
              CharacterSet.alphanumerics.contains(restFirst) else {
            return trimmed
        }

        let nextWordEnd = rest.firstIndex(where: { $0.isWhitespace }) ?? rest.endIndex
        let nextWord = rest[rest.startIndex..<nextWordEnd]
        guard nextWord.count >= 2,
              let tokenRange = top.string.range(of: firstToken),
              let nextWordRange = top.string.range(
                of: String(nextWord),
                range: tokenRange.upperBound..<top.string.endIndex
              ),
              let tokenBox = try? top.boundingBox(for: tokenRange)?.boundingBox,
              let nextWordBox = try? top.boundingBox(for: nextWordRange)?.boundingBox,
              nextWordBox.width > 0 else {
            return trimmed
        }

        let averageCharacterWidth = nextWordBox.width / Double(nextWord.count)
        guard averageCharacterWidth > 0 else {
            return trimmed
        }
        let widthRatio = tokenBox.width / averageCharacterWidth
        let spanRatio = (nextWordBox.minX - tokenBox.minX) / averageCharacterWidth

        let isSymbolLike = !CharacterSet.alphanumerics.contains(firstScalar)
        var distinctLeadingTokens: Set<String> = [firstToken]
        var hasOmissionCandidate = false
        for candidate in candidates.dropFirst() where candidate.confidence >= 0.4 {
            let text = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
            if text == rest {
                hasOmissionCandidate = true
                distinctLeadingTokens.insert("")
            } else if text.hasSuffix(" " + rest) {
                let prefix = String(text.dropLast(rest.count + 1))
                    .trimmingCharacters(in: .whitespaces)
                if !prefix.isEmpty {
                    distinctLeadingTokens.insert(prefix)
                }
            }
        }
        let isDisputed = hasOmissionCandidate || distinctLeadingTokens.count >= 2

        let isHallucinatedIcon = (widthRatio >= 1.80)
            || ((widthRatio >= 1.42 || spanRatio >= 1.72) && (isSymbolLike || isDisputed))
        return isHallucinatedIcon ? rest : trimmed
    }

    static func detectQRCodeSync(from imageData: Data) -> String? {
        guard let cgImage = decodeCGImage(from: imageData) else {
            return nil
        }
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return nil
        }

        guard let observations = request.results, !observations.isEmpty else {
            return nil
        }
        var seen: Set<String> = []
        var payloads: [String] = []
        for observation in observations {
            guard let payload = observation.payloadStringValue?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                  !payload.isEmpty,
                  seen.insert(payload).inserted else {
                continue
            }
            payloads.append(payload)
        }
        guard !payloads.isEmpty else {
            return nil
        }
        return payloads.joined(separator: "\n")
    }

    private static func decodeCGImage(from data: Data) -> CGImage? {
        guard !data.isEmpty, data.count <= BuferConstants.maxImagePayloadBytes else {
            return nil
        }
        return BuferImageCodec.decodeBoundedImage(
            from: data,
            maxPixelSize: Self.maxVisionDimension
        )
    }
}

import CoreGraphics
import Foundation
import ImageIO
import Vision

protocol ImageTextExtracting: Sendable {
    func extractText(from imageData: Data) async -> String?
    func extractQRCode(from imageData: Data) async -> String?
}

/// Offline text (OCR) and QR code extraction backed by Apple's local Vision framework.
struct VisionImageExtractor: ImageTextExtracting {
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
        let lines = observations.compactMap { observation -> String? in
            let text = observation.topCandidates(1).first?.string
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return (text?.isEmpty == false) ? text : nil
        }
        guard !lines.isEmpty else {
            return nil
        }
        return lines.joined(separator: "\n")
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
        guard !data.isEmpty,
              let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return nil
        }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }
}

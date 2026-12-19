import CoreGraphics
import Foundation
import ImageIO

public enum BuferImageCodec {
    public static func encodePNG(_ image: CGImage) -> Data? {
        guard let output = CFDataCreateMutable(nil, 0),
              let destination = CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            return nil
        }
        return output as Data
    }

    public static func scaleToSRGB(
        _ image: CGImage,
        maxDimension: Int,
        redrawIfWithinBounds: Bool = true
    ) -> CGImage? {
        let width = image.width
        let height = image.height
        let largest = max(width, height)
        guard largest > 0, maxDimension > 0 else {
            return nil
        }
        if !redrawIfWithinBounds, largest <= maxDimension {
            return image
        }

        let scale = min(1.0, Double(maxDimension) / Double(largest))
        let targetWidth = max(1, Int((Double(width) * scale).rounded()))
        let targetHeight = max(1, Int((Double(height) * scale).rounded()))

        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil,
                width: targetWidth,
                height: targetHeight,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return nil
        }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))
        return context.makeImage()
    }
}

import CoreGraphics
import Foundation
import ImageIO

public enum BuferImageCodec {
    public struct ImageHeader: Sendable, Equatable {
        public let pixelWidth: Int
        public let pixelHeight: Int
        public let orientation: UInt32

        /// Dimensions after applying EXIF orientation (orientations 5...8 swap axes).
        public var orientedWidth: Int {
            swapsAxes ? pixelHeight : pixelWidth
        }

        public var orientedHeight: Int {
            swapsAxes ? pixelWidth : pixelHeight
        }

        public var largestDimension: Int {
            max(pixelWidth, pixelHeight)
        }

        public var requiresOrientationTransform: Bool {
            orientation >= 2 && orientation <= 8
        }

        private var swapsAxes: Bool {
            orientation >= 5 && orientation <= 8
        }
    }

    /// Fails closed when image header properties are missing, non-positive, or exceed
    /// `maxDimension` / `maxPixels`, preventing pixel-bomb allocation before decoding.
    public static func validateHeader(
        of source: CGImageSource,
        maxDimension: Int = BuferConstants.maxImageDimension,
        maxPixels: Int = BuferConstants.maxImagePixels
    ) -> ImageHeader? {
        guard maxDimension > 0,
              maxPixels > 0,
              CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = positiveIntProperty(properties[kCGImagePropertyPixelWidth]),
              let height = positiveIntProperty(properties[kCGImagePropertyPixelHeight]),
              width <= maxDimension,
              height <= maxDimension else {
            return nil
        }

        let (pixelCount, overflow) = Int64(width).multipliedReportingOverflow(by: Int64(height))
        guard !overflow, pixelCount > 0, pixelCount <= Int64(maxPixels) else {
            return nil
        }

        let tiffProperties = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.uint32Value
            ?? (tiffProperties?[kCGImagePropertyTIFFOrientation] as? NSNumber)?.uint32Value
            ?? 1

        return ImageHeader(
            pixelWidth: width,
            pixelHeight: height,
            orientation: orientation
        )
    }

    /// Validates image headers fail-closed and decodes an EXIF-oriented `CGImage`,
    /// downscaling during decode when the source exceeds `maxPixelSize` (never upscaling).
    public static func decodeBoundedImage(
        from source: CGImageSource,
        header: ImageHeader? = nil,
        maxPixelSize: Int? = nil,
        maxSourceDimension: Int = BuferConstants.maxImageDimension,
        maxSourcePixels: Int = BuferConstants.maxImagePixels
    ) -> CGImage? {
        guard let validatedHeader = header ?? validateHeader(
            of: source,
            maxDimension: maxSourceDimension,
            maxPixels: maxSourcePixels
        ) else {
            return nil
        }

        let targetMaxPixelSize: Int
        if let maxPixelSize {
            guard maxPixelSize > 0 else {
                return nil
            }
            targetMaxPixelSize = min(maxPixelSize, validatedHeader.largestDimension)
        } else {
            targetMaxPixelSize = validatedHeader.largestDimension
        }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: targetMaxPixelSize
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }

        let width = image.width
        let height = image.height
        let (decodedPixels, overflow) = Int64(width).multipliedReportingOverflow(by: Int64(height))
        guard width > 0,
              height > 0,
              width <= maxSourceDimension,
              height <= maxSourceDimension,
              !overflow,
              decodedPixels <= Int64(maxSourcePixels) else {
            return nil
        }

        if let maxPixelSize, max(width, height) > maxPixelSize {
            return scaleToSRGB(image, maxDimension: maxPixelSize, redrawIfWithinBounds: false)
        }
        return image
    }

    public static func decodeBoundedImage(
        from data: Data,
        maxPixelSize: Int? = nil,
        maxSourceDimension: Int = BuferConstants.maxImageDimension,
        maxSourcePixels: Int = BuferConstants.maxImagePixels
    ) -> CGImage? {
        guard !data.isEmpty,
              let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return nil
        }
        return decodeBoundedImage(
            from: source,
            maxPixelSize: maxPixelSize,
            maxSourceDimension: maxSourceDimension,
            maxSourcePixels: maxSourcePixels
        )
    }

    private static func positiveIntProperty(_ value: Any?) -> Int? {
        if let intValue = value as? Int {
            return intValue > 0 ? intValue : nil
        }
        guard let number = value as? NSNumber else {
            return nil
        }
        let doubleValue = number.doubleValue
        guard doubleValue.isFinite, doubleValue > 0, doubleValue < Double(Int.max) else {
            return nil
        }
        let intValue = number.intValue
        return intValue > 0 ? intValue : nil
    }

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

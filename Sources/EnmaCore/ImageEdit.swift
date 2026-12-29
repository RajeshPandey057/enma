import AppKit
import CoreImage
import Vision

/// Picture edits on the Mac itself. Each takes encoded image data and returns PNG.
public enum ImageEdit {
    public static func size(_ data: Data) -> (width: Int, height: Int)? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil), let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return (w, h)
    }

    /// Never enlarges.
    public static func resize(_ data: Data, longestSide: Int) -> Data? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(src, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: longestSide,
        ] as CFDictionary).flatMap(png)
    }

    public static func rotateRight(_ data: Data) -> Data? {
        guard let image = CIImage(data: data, options: [.applyOrientationProperty: true])?.oriented(.right) else { return nil }
        return CIContext().createCGImage(image, from: image.extent).flatMap(png)
    }

    /// Nil when no clear subject is found.
    public static func removeBackground(_ data: Data) -> Data? {
        let handler = VNImageRequestHandler(data: data), request = VNGenerateForegroundInstanceMaskRequest()
        guard (try? handler.perform([request])) != nil, let found = request.results?.first, !found.allInstances.isEmpty,
              let buffer = try? found.generateMaskedImage(ofInstances: found.allInstances, from: handler, croppedToInstancesExtent: false) else { return nil }
        let image = CIImage(cvPixelBuffer: buffer)
        return CIContext().createCGImage(image, from: image.extent).flatMap(png)
    }

    private static func png(_ image: CGImage) -> Data? { NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) }
}

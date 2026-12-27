// GPL-3.0 · AiImageEncoder. No clipboard access, frame capture or network IO.
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

extension CompanionImage {
    static func prepare(_ data:Data) async throws -> CompanionImage {
        try Task.checkCancellation()
        let worker = Task.detached(priority:.userInitiated) { try Self.encodeSelection(data) }
        let image = try await withTaskCancellationHandler(operation:{ try await worker.value },
                                                           onCancel:{ worker.cancel() })
        try Task.checkCancellation()
        return image
    }
    private static func encodeSelection(_ data:Data) throws -> CompanionImage {
        try Task.checkCancellation()
        let unavailable = Failure("无法读取所选图片，请重新选择")
        let options = [kCGImageSourceShouldCache:false] as CFDictionary
        guard !data.isEmpty,let source = CGImageSourceCreateWithData(data as CFData,options),
              CGImageSourceGetCount(source) > 0,let identifier = CGImageSourceGetType(source),
              UTType(identifier as String)?.conforms(to:.image) == true else { throw unavailable }
        // Apply orientation before drawing. Only the first still frame goes
        // to a new sRGB bitmap. Source EXIF, GPS, XMP and thumbnails stay out.
        let settings:[CFString:Any] = [kCGImageSourceCreateThumbnailFromImageAlways:true,
                                       kCGImageSourceCreateThumbnailWithTransform:true,
                                       kCGImageSourceThumbnailMaxPixelSize:edges[0],
                                       kCGImageSourceShouldCacheImmediately:true]
        guard let small = CGImageSourceCreateThumbnailAtIndex(source,0,settings as CFDictionary),
              small.width > 0,small.height > 0,let space = CGColorSpace(name:CGColorSpace.sRGB)
        else { throw unavailable }
        var previous = 0
        for edge in edges {
            try Task.checkCancellation()
            let size = scaled(width:small.width,height:small.height,edge:edge)
            let longest = max(size.width,size.height)
            if longest == previous { continue }
            previous = longest
            guard let raster = CGContext(data:nil,width:size.width,height:size.height,bitsPerComponent:8,
                                         bytesPerRow:0,space:space,bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue)
            else { throw unavailable }
            let rect = CGRect(x:0,y:0,width:CGFloat(size.width),height:CGFloat(size.height))
            raster.setFillColor(red:1,green:1,blue:1,alpha:1)
            raster.fill(rect)
            raster.interpolationQuality = .high
            raster.draw(small,in:rect)
            guard let pixels = raster.makeImage() else { throw unavailable }
            for quality in qualities {
                try Task.checkCancellation()
                let bytes = NSMutableData()
                guard let destination = CGImageDestinationCreateWithData(bytes,UTType.jpeg.identifier as CFString,1,nil)
                else { throw unavailable }
                let compression = [kCGImageDestinationLossyCompressionQuality:quality] as CFDictionary
                CGImageDestinationAddImage(destination,pixels,compression)
                guard CGImageDestinationFinalize(destination),bytes.length <= encodingTarget else { continue }
                let result = CompanionImage(jpeg:bytes as Data,width:size.width,height:size.height)
                try validate([result])
                return result
            }
        }
        throw Failure("图片压缩后仍然过大，请选择其他图片")
    }
}

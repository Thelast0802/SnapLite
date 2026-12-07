import CoreGraphics
import ImageIO
import Foundation
import UniformTypeIdentifiers

final class ImageEncoder: Sendable {
    
    /// 将内存 CGImage 压缩为最大边长不超过 1536px 的 JPEG Data（零临时文件）
    static func encodeToJPEGData(image: CGImage, maxDimension: CGFloat = 1536, quality: CGFloat = 0.8) -> Data? {
        let width = CGFloat(image.width)
        let height = CGFloat(image.height)
        
        let targetImage: CGImage
        if max(width, height) > maxDimension {
            let scale = maxDimension / max(width, height)
            let newWidth = Int(width * scale)
            let newHeight = Int(height * scale)
            
            guard let colorSpace = image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(
                    data: nil,
                    width: newWidth,
                    height: newHeight,
                    bitsPerComponent: 8,
                    bytesPerRow: 0,
                    space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else {
                targetImage = image
                return compress(cgImage: targetImage, quality: quality)
            }
            
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: newWidth, height: newHeight))
            targetImage = context.makeImage() ?? image
        } else {
            targetImage = image
        }
        
        return compress(cgImage: targetImage, quality: quality)
    }
    
    /// 硬件加速压缩并输出 Base64 Data URL
    static func encodeToBase64URL(image: CGImage, maxDimension: CGFloat = 1536, quality: CGFloat = 0.8) -> String? {
        guard let data = encodeToJPEGData(image: image, maxDimension: maxDimension, quality: quality) else {
            return nil
        }
        let base64 = data.base64EncodedString()
        return "data:image/jpeg;base64,\(base64)"
    }
    
    private static func compress(cgImage: CGImage, quality: CGFloat) -> Data? {
        let mutableData = CFDataCreateMutable(nil, 0)!
        guard let destination = CGImageDestinationCreateWithData(
            mutableData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        
        let options: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: quality
        ]
        
        CGImageDestinationAddImage(destination, cgImage, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            return nil
        }
        
        return mutableData as Data
    }
}

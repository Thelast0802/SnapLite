import AppKit
import CoreGraphics
import Foundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

// MARK: - 原生零依赖 ImageIO 图片格式转换与压缩服务

enum ImageOutputFormat: String, CaseIterable, Identifiable, Sendable {
    case png
    case jpeg
    case heic
    case avif
    case tiff
    case bmp
    case pdf

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .png: return "PNG"
        case .jpeg: return "JPEG"
        case .heic: return "HEIC"
        case .avif: return "AVIF"
        case .tiff: return "TIFF"
        case .bmp: return "BMP"
        case .pdf: return "PDF"
        }
    }

    var fileExtension: String {
        switch self {
        case .jpeg: return "jpg"
        default: return rawValue
        }
    }

    var utiIdentifier: CFString {
        switch self {
        case .png: return UTType.png.identifier as CFString
        case .jpeg: return UTType.jpeg.identifier as CFString
        case .heic: return UTType.heic.identifier as CFString
        case .avif: return "public.avif" as CFString
        case .tiff: return UTType.tiff.identifier as CFString
        case .bmp: return UTType.bmp.identifier as CFString
        case .pdf: return UTType.pdf.identifier as CFString
        }
    }

    var supportsLossyQuality: Bool {
        switch self {
        case .jpeg, .heic, .avif: return true
        case .png, .tiff, .bmp, .pdf: return false
        }
    }

    var isSupportedOnCurrentSystem: Bool {
        let supported = (CGImageDestinationCopyTypeIdentifiers() as? [String]) ?? []
        return supported.contains(utiIdentifier as String)
    }
}

struct ImageConvertOptions: Sendable {
    var format: ImageOutputFormat
    var quality: Double          // 0.1 ... 1.0
    var maxEdgePixels: Int?      // nil 表示保持原始分辨率
    var suffix: String

    static func forPreset(_ preset: FinderImageConvertPreset) -> ImageConvertOptions {
        switch preset {
        case .toPNG:
            return ImageConvertOptions(format: .png, quality: 1.0, maxEdgePixels: nil, suffix: "")
        case .toJPEGHigh:
            return ImageConvertOptions(format: .jpeg, quality: 0.90, maxEdgePixels: nil, suffix: "")
        case .compressJPEG:
            return ImageConvertOptions(format: .jpeg, quality: 0.72, maxEdgePixels: 2560, suffix: "_compressed")
        case .toHEIC:
            return ImageConvertOptions(format: .heic, quality: 0.78, maxEdgePixels: nil, suffix: "")
        case .toAVIF:
            return ImageConvertOptions(format: .avif, quality: 0.75, maxEdgePixels: nil, suffix: "")
        case .toPDF:
            return ImageConvertOptions(format: .pdf, quality: 0.92, maxEdgePixels: nil, suffix: "")
        case .customPanel:
            return ImageConvertOptions(format: .jpeg, quality: 0.82, maxEdgePixels: nil, suffix: "_converted")
        }
    }
}

struct ImageBatchConvertResult: Sendable {
    let outputURLs: [URL]
    let totalInputBytes: Int64
    let totalOutputBytes: Int64
    let failedCount: Int
    let firstErrorMessage: String?

    var summaryToast: String {
        guard !outputURLs.isEmpty else {
            return firstErrorMessage ?? "图片转换失败"
        }
        let inStr = ByteCountFormatter.string(fromByteCount: totalInputBytes, countStyle: .file)
        let outStr = ByteCountFormatter.string(fromByteCount: totalOutputBytes, countStyle: .file)
        let countLabel = outputURLs.count == 1 ? "已转换 1 张图片" : "已转换 \(outputURLs.count) 张图片"
        if totalInputBytes > 0, totalOutputBytes < totalInputBytes {
            let pct = Int((Double(totalInputBytes - totalOutputBytes) / Double(totalInputBytes) * 100.0).rounded())
            return "\(countLabel) · 体积减少 \(pct)% (\(inStr) → \(outStr))"
        }
        return "\(countLabel) (\(inStr) → \(outStr))"
    }
}

enum ImageConverterService {

    /// 读取本地图片并正确应用 EXIF 旋转方向，返回全分辨率 CGImage
    static func loadOrientedCGImage(from url: URL, maxPixelSize: Int? = nil) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        if let maxEdge = maxPixelSize, maxEdge > 0 {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxEdge,
                kCGImageSourceShouldCacheImmediately: true
            ]
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        }

        // 获取原图最大边，利用 ThumbnailWithTransform 自动应用 EXIF 方向（避免竖拍照片横躺）
        if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let width = props[kCGImagePropertyPixelWidth] as? Int,
           let height = props[kCGImagePropertyPixelHeight] as? Int,
           max(width, height) > 0 {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: max(width, height),
                kCGImageSourceShouldCacheImmediately: true
            ]
            if let oriented = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                return oriented
            }
        }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    static func convertBatch(urls: [URL], options: ImageConvertOptions) -> ImageBatchConvertResult {
        var outputs: [URL] = []
        var totalIn: Int64 = 0
        var totalOut: Int64 = 0
        var failed = 0
        var firstErr: String?

        guard options.format.isSupportedOnCurrentSystem else {
            return ImageBatchConvertResult(
                outputURLs: [],
                totalInputBytes: 0,
                totalOutputBytes: 0,
                failedCount: urls.count,
                firstErrorMessage: "当前系统暂不支持导出 \(options.format.displayName) 格式"
            )
        }

        for url in urls {
            do {
                let inSize = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
                let outURL = try convertSingle(url: url, options: options)
                let outSize = (try? FileManager.default.attributesOfItem(atPath: outURL.path)[.size] as? NSNumber)?.int64Value ?? 0
                outputs.append(outURL)
                totalIn += inSize
                totalOut += outSize
            } catch {
                failed += 1
                if firstErr == nil { firstErr = error.localizedDescription }
            }
        }

        return ImageBatchConvertResult(
            outputURLs: outputs,
            totalInputBytes: totalIn,
            totalOutputBytes: totalOut,
            failedCount: failed,
            firstErrorMessage: firstErr
        )
    }

    private static func convertSingle(url: URL, options: ImageConvertOptions) throws -> URL {
        guard let cgImage = loadOrientedCGImage(from: url, maxPixelSize: options.maxEdgePixels) else {
            throw NSError(
                domain: "SnapLiteImageConverter",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "无法读取图片：\(url.lastPathComponent)"]
            )
        }

        let directory = url.deletingLastPathComponent()
        let stem = url.deletingPathExtension().lastPathComponent
        let baseName = stem + options.suffix
        let destinationURL = FinderOfficeTemplateGenerator.uniqueURL(
            in: directory,
            baseName: baseName,
            ext: options.format.fileExtension
        )

        if options.format == .pdf {
            try writeSingleImagePDF(cgImage, to: destinationURL)
            return destinationURL
        }

        guard let dest = CGImageDestinationCreateWithURL(
            destinationURL as CFURL,
            options.format.utiIdentifier,
            1,
            nil
        ) else {
            throw NSError(
                domain: "SnapLiteImageConverter",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "无法创建目标文件：\(destinationURL.lastPathComponent)"]
            )
        }

        var props: [CFString: Any] = [:]
        if options.format.supportsLossyQuality {
            props[kCGImageDestinationLossyCompressionQuality] = max(0.1, min(1.0, options.quality))
        }

        // JPEG/BMP 不支持透明通道时用纯白底合成，避免透明区域变黑
        let finalImage: CGImage
        if (options.format == .jpeg || options.format == .bmp) && hasAlphaChannel(cgImage) {
            finalImage = flattenAlphaOnWhite(cgImage) ?? cgImage
        } else {
            finalImage = cgImage
        }

        CGImageDestinationAddImage(dest, finalImage, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            try? FileManager.default.removeItem(at: destinationURL)
            throw NSError(
                domain: "SnapLiteImageConverter",
                code: 3,
                userInfo: [NSLocalizedDescriptionKey: "编码 \(options.format.displayName) 失败：\(url.lastPathComponent)"]
            )
        }

        return destinationURL
    }

    private static func writeSingleImagePDF(_ image: CGImage, to url: URL) throws {
        var mediaBox = CGRect(x: 0, y: 0, width: CGFloat(image.width), height: CGFloat(image.height))
        guard let ctx = CGContext(url as CFURL, mediaBox: &mediaBox, nil) else {
            throw NSError(
                domain: "SnapLiteImageConverter",
                code: 4,
                userInfo: [NSLocalizedDescriptionKey: "无法创建 PDF 文件"]
            )
        }
        ctx.beginPDFPage(nil)
        ctx.draw(image, in: mediaBox)
        ctx.endPDFPage()
        ctx.closePDF()
    }

    private static func hasAlphaChannel(_ image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .first, .last, .premultipliedFirst, .premultipliedLast:
            return true
        default:
            return false
        }
    }

    private static func flattenAlphaOnWhite(_ image: CGImage) -> CGImage? {
        let colorSpace = image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: image.width,
            height: image.height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return nil }
        ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return ctx.makeImage()
    }
}

// MARK: - 自定义图片格式与压缩轻量浮窗

@MainActor
final class ImageConvertPanelController {
    static let shared = ImageConvertPanelController()
    private var panel: NSPanel?

    func show(for urls: [URL], onComplete: @escaping (ImageBatchConvertResult) -> Void) {
        panel?.close()

        let p = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 340),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        p.title = "图片转换与压缩"
        p.titlebarAppearsTransparent = true
        p.isReleasedWhenClosed = false
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let view = ImageConvertSheetView(urls: urls) { [weak self] result in
            self?.panel?.close()
            self?.panel = nil
            onComplete(result)
        } onCancel: { [weak self] in
            self?.panel?.close()
            self?.panel = nil
        }

        p.contentView = NSHostingView(rootView: view)
        let screen = FloatingHUDPanel.resolveTargetScreen(for: nil)
        let sf = screen.visibleFrame
        p.setFrameOrigin(NSPoint(x: sf.midX - 210, y: sf.midY - 170))
        self.panel = p
        p.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

@MainActor
private final class ImageConvertSheetModel: ObservableObject {
    @Published var format: ImageOutputFormat = .jpeg
    @Published var quality: Double = 0.82
    @Published var maxEdgeChoice: Int = 0 // 0 = 原尺寸
    @Published var isWorking: Bool = false
}

private struct ImageConvertSheetView: View {
    let urls: [URL]
    let onComplete: (ImageBatchConvertResult) -> Void
    let onCancel: () -> Void

    @StateObject private var model = ImageConvertSheetModel()

    private let maxEdgeOptions: [(label: String, value: Int)] = [
        ("保持原尺寸", 0),
        ("最长边 2560px", 2560),
        ("最长边 1920px", 1920),
        ("最长边 1280px", 1280)
    ]

    private var availableFormats: [ImageOutputFormat] {
        ImageOutputFormat.allCases.filter(\.isSupportedOnCurrentSystem)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: "photo.on.rectangle.angled")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(SnapTheme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("图片转换与压缩")
                        .font(.system(size: 15, weight: .semibold))
                    Text("已选 \(urls.count) 张图片 · 原生 Apple ImageIO 离线处理")
                        .font(.system(size: 11.5))
                        .foregroundColor(.secondary)
                }
                Spacer()
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("目标格式")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(.secondary)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 74), spacing: 8)], spacing: 8) {
                    ForEach(availableFormats) { fmt in
                        Button(action: { model.format = fmt }) {
                            Text(fmt.displayName)
                                .font(.system(size: 12.5, weight: model.format == fmt ? .semibold : .medium))
                                .foregroundColor(model.format == fmt ? .white : .primary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 7)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(model.format == fmt ? SnapTheme.accent : SnapTheme.fclashInnerBg)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if model.format.supportsLossyQuality {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("压缩质量")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundColor(.secondary)
                        Spacer()
                        Text("\(Int((model.quality * 100).rounded()))%")
                            .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                            .foregroundColor(SnapTheme.accent)
                    }
                    Slider(value: $model.quality, in: 0.25...1.0, step: 0.01)
                        .tint(SnapTheme.accent)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("分辨率缩放")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(.secondary)
                Picker("", selection: $model.maxEdgeChoice) {
                    ForEach(maxEdgeOptions, id: \.value) { opt in
                        Text(opt.label).tag(opt.value)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            Spacer(minLength: 4)

            HStack {
                Text("自动在原目录生成新文件，不覆盖原图")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                Spacer()
                Button("取消", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button(action: runConvert) {
                    if model.isWorking {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("开始转换")
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(SnapTheme.accent)
                .disabled(model.isWorking)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 420, height: 340)
        .background(SnapTheme.fclashCanvasBg)
    }

    private func runConvert() {
        model.isWorking = true
        let opts = ImageConvertOptions(
            format: model.format,
            quality: model.quality,
            maxEdgePixels: model.maxEdgeChoice > 0 ? model.maxEdgeChoice : nil,
            suffix: model.maxEdgeChoice > 0 ? "_compressed" : ""
        )
        let targetURLs = urls
        Task.detached(priority: .userInitiated) {
            let result = ImageConverterService.convertBatch(urls: targetURLs, options: opts)
            await MainActor.run {
                model.isWorking = false
                onComplete(result)
            }
        }
    }
}

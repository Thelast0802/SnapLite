import AppKit

@MainActor
public enum FinderMenuBuilder {
    private static var symbolCache: [String: NSImage] = [:]
    private static var appIconCache: [String: NSImage] = [:]
    private static var missingAppIconKeys: Set<String> = []
    private static var resolvedAppPathCache: [String: String] = [:]

    private static let weTypeAppPath = "/Library/Input Methods/WeType.app"
    private static let xiaomiAppPath = "/Applications/小米互联服务.app"

    public static func invalidateAppCaches() {
        appIconCache.removeAll()
        missingAppIconKeys.removeAll()
        resolvedAppPathCache.removeAll()
    }

    /// 扩展启动或偏好变更时后台/异步预热应用图标与常用 SF Symbol，让首次右键也能毫秒级弹出
    public static func prewarm(preferences: FinderPreferences, appearance: NSAppearance? = nil) {
        let menuAppearance = appearance ?? NSApp?.effectiveAppearance ?? NSAppearance.currentDrawing()
        for symbol in [
            "link", "doc.on.doc", "textformat", "number", "sparkles",
            "photo.on.rectangle.angled", "square.and.arrow.up", "paperplane",
            "doc.zipper", "archivebox", "macwindow", "doc.badge.plus",
            "eye", "eye.slash", "folder.badge.gearshape"
        ] {
            _ = menuSymbol(symbol, appearance: menuAppearance)
        }
        if preferences.weTypeInstalled {
            _ = cachedAppIcon(forPath: weTypeAppPath, bundleID: "com.tencent.inputmethod.wetype")
        }
        if preferences.xiaomiShareInstalled {
            _ = cachedAppIcon(forPath: xiaomiAppPath, bundleID: "com.xiaomi.hyperConnect")
        }
        for app in preferences.quickApps {
            _ = cachedAppIcon(forPath: app.path, bundleID: app.id)
        }
    }

    /// 将多分辨率 `.icns` 一次性预光栅化为 16×16 @2x (32×32 px) 位图并常驻内存，
    /// 彻底避免每次右键触发 IconServices IPC、Bundle Info.plist 读取以及跨 XPC 传输巨型多分辨率图标
    private static func cachedAppIcon(forPath path: String, bundleID: String?) -> NSImage? {
        let cacheKey = bundleID ?? path
        if let cached = appIconCache[cacheKey] { return cached }
        if missingAppIconKeys.contains(cacheKey) { return nil }

        let targetPath: String? = {
            if let resolved = resolvedAppPathCache[cacheKey] { return resolved }
            if !path.isEmpty, FileManager.default.fileExists(atPath: path) {
                resolvedAppPathCache[cacheKey] = path
                return path
            }
            if let bundleID,
               let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                resolvedAppPathCache[cacheKey] = url.path
                return url.path
            }
            return nil
        }()

        guard let targetPath else {
            missingAppIconKeys.insert(cacheKey)
            return nil
        }

        let rasterized = autoreleasepool { () -> NSImage in
            let rawIcon = NSWorkspace.shared.icon(forFile: targetPath)
            let canvasSize = NSSize(width: 16, height: 16)
            let scale = 2
            guard let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: Int(canvasSize.width) * scale,
                pixelsHigh: Int(canvasSize.height) * scale,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            ), let ctx = NSGraphicsContext(bitmapImageRep: rep) else {
                rawIcon.size = canvasSize
                return rawIcon
            }
            rep.size = canvasSize
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = ctx
            ctx.imageInterpolation = .high
            rawIcon.draw(in: NSRect(origin: .zero, size: canvasSize), from: .zero, operation: .sourceOver, fraction: 1)
            NSGraphicsContext.restoreGraphicsState()
            let img = NSImage(size: canvasSize)
            img.addRepresentation(rep)
            img.isTemplate = false
            return img
        }

        if appIconCache.count >= 64 { appIconCache.removeAll() }
        appIconCache[cacheKey] = rasterized
        return rasterized
    }

    /// 针对 Finder 跨进程位图菜单按当前深/浅外观实时着色的单色 SF Symbol，避免深色模式变黑不可见
    private static func menuSymbol(_ name: String, appearance: NSAppearance) -> NSImage? {
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let cacheKey = "\(name)|\(isDark ? "dark" : "light")"
        if let cached = symbolCache[cacheKey] { return cached }
        return autoreleasepool {
            let config = NSImage.SymbolConfiguration(pointSize: 13.5, weight: .regular)
            guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(config) else { return nil }
            let canvasSize = NSSize(width: 16, height: 16)
            let scale = 2
            guard let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: Int(canvasSize.width) * scale,
                pixelsHigh: Int(canvasSize.height) * scale,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            ) else { return symbol }
            rep.size = canvasSize
            guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return symbol }
            NSGraphicsContext.saveGraphicsState()
            appearance.performAsCurrentDrawingAppearance {
                NSGraphicsContext.current = ctx
                ctx.imageInterpolation = .high
                let src = symbol.size
                let maxSide = max(src.width, src.height, 1)
                let factor = min(1, 15.0 / maxSide)
                let drawSize = NSSize(width: src.width * factor, height: src.height * factor)
                let drawRect = NSRect(
                    x: (canvasSize.width - drawSize.width) / 2,
                    y: (canvasSize.height - drawSize.height) / 2,
                    width: drawSize.width,
                    height: drawSize.height
                )
                symbol.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1)
                NSColor.labelColor.setFill()
                NSRect(origin: .zero, size: canvasSize).fill(using: .sourceIn)
            }
            NSGraphicsContext.restoreGraphicsState()
            let img = NSImage(size: canvasSize)
            img.addRepresentation(rep)
            img.isTemplate = false
            if symbolCache.count >= 48 { symbolCache.removeAll() }
            symbolCache[cacheKey] = img
            return img
        }
    }

    public static func buildMenu(
        for selection: FinderSelection,
        preferences: FinderPreferences,
        appearance: NSAppearance? = nil,
        makeItem: (String, FinderMenuAction) -> NSMenuItem
    ) -> NSMenu? {
        guard preferences.enabled else { return nil }
        let menuAppearance = appearance ?? NSApp?.effectiveAppearance ?? NSAppearance.currentDrawing()
        let analysis = selection.analyzeForMenu()
        let menu = NSMenu(title: "简映")

        func add(_ title: String, _ symbol: String, _ action: FinderMenuAction, to parent: NSMenu) {
            let entry = makeItem(title, action)
            entry.image = menuSymbol(symbol, appearance: menuAppearance)
            parent.addItem(entry)
        }

        func submenu(_ title: String, _ symbol: String, to parent: NSMenu = menu) -> NSMenu {
            let entry = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            entry.image = menuSymbol(symbol, appearance: menuAppearance)
            let sub = NSMenu(title: title)
            entry.submenu = sub
            parent.addItem(entry)
            return sub
        }

        // 1. 最高频核心：拷贝路径（一级菜单直达，支持全盘与外置硬盘）
        if preferences.copyPath {
            let pathTitle = selection.urls.count > 1 ? "拷贝路径 (\(selection.urls.count) 项)" : "拷贝路径"
            add(pathTitle, "link", .copyPaths, to: menu)
        }

        if preferences.copyExtras {
            let copyMenu = submenu("复制路径与名称", "doc.on.doc")
            add("复制文件名", "textformat", .copyNames, to: copyMenu)
            add("拷贝 Markdown 链接", "number", .copyMarkdownLinks, to: copyMenu)
        }

        // 2. 简映独家 AI & 视觉联动（仅选中图片或文本/代码文件时智能浮现）
        if preferences.snapLiteAILinks {
            if analysis.imageCount > 0 {
                let aiMenu = submenu("简映 · 视觉与 AI", "sparkles")
                add("离线 OCR 提取文字", "text.viewfinder", .perform(.snapLiteOCR), to: aiMenu)
                add("图片翻译", "character.bubble", .perform(.snapLiteTranslateImage), to: aiMenu)
                add("AI 识图提问", "wand.and.stars", .perform(.snapLiteAskAIImage), to: aiMenu)
            } else if analysis.hasTextOrCodeSingleFile {
                add("简映 · 问 AI（解释 / 总结）", "sparkles", .perform(.snapLiteAskAIText), to: menu)
            }
        }

        // 3. 图片原生格式转换与压缩（零第三方依赖，仅选中图片时显示）
        if preferences.imageConvert, analysis.imageCount > 0 {
            let imgCount = analysis.imageCount
            let title = imgCount > 1 ? "图片转换与压缩 (\(imgCount) 张)" : "图片转换与压缩"
            let convertMenu = submenu(title, "photo.on.rectangle.angled")
            for preset in FinderImageConvertPreset.allCases {
                if preset == .customPanel {
                    convertMenu.addItem(.separator())
                }
                add(preset.menuTitle, preset.symbolName, .perform(.convertImage(preset)), to: convertMenu)
            }
        }

        // 4. 文件夹 / 文件分享与打包（补齐外置硬盘与文件夹缺失的微信输入法隔空传送 / 小米互传入口）
        if preferences.folderShare, !selection.isContainer {
            let showWeType = preferences.enableWeTypeBridge && preferences.weTypeInstalled
            let showXiaomi = preferences.enableXiaomiShareBridge && preferences.xiaomiShareInstalled
            let needsTopLevelTransfer = analysis.isOnExternalVolume || analysis.containsFolder

            let weTypeIcon = showWeType
                ? (cachedAppIcon(forPath: weTypeAppPath, bundleID: "com.tencent.inputmethod.wetype")
                    ?? menuSymbol("paperplane.circle", appearance: menuAppearance))
                : nil
            let xiaomiIcon = showXiaomi
                ? (cachedAppIcon(forPath: xiaomiAppPath, bundleID: "com.xiaomi.hyperConnect")
                    ?? menuSymbol("dot.radiowaves.left.and.right", appearance: menuAppearance))
                : nil

            // 外置移动硬盘 / U 盘或文件夹上，原生微信输入法与小米互传不会出现，直接在一级菜单补齐独立入口
            if needsTopLevelTransfer {
                if showWeType {
                    let entry = makeItem("隔空传送（微信输入法）", .perform(.sendToWeType))
                    entry.image = weTypeIcon
                    menu.addItem(entry)
                }
                if showXiaomi {
                    let entry = makeItem("使用小米互传发送", .perform(.sendToXiaomiShare))
                    entry.image = xiaomiIcon
                    menu.addItem(entry)
                }
            }

            let shareMenu = submenu(analysis.containsFolder ? "分享文件夹 / 打包互传" : "分享与打包", "square.and.arrow.up")
            if showWeType {
                let entry = makeItem("微信输入法 · 隔空传送", .perform(.sendToWeType))
                entry.image = weTypeIcon
                shareMenu.addItem(entry)
            }
            if showXiaomi {
                let entry = makeItem("使用小米互传发送", .perform(.sendToXiaomiShare))
                entry.image = xiaomiIcon
                shareMenu.addItem(entry)
            }
            if showWeType || showXiaomi {
                shareMenu.addItem(.separator())
            }
            if analysis.containsFolder {
                add("打包 ZIP 并系统共享（AirDrop / 微信等）", "paperplane", .perform(.share(.systemShare)), to: shareMenu)
                add("打包为 ZIP 并选中", "doc.zipper", .perform(.share(.packZipAndReveal)), to: shareMenu)
            } else {
                add("系统共享（AirDrop / 微信等）", "paperplane", .perform(.share(.systemShare)), to: shareMenu)
                add("打包为 ZIP 并选中", "doc.zipper", .perform(.share(.packZipAndReveal)), to: shareMenu)
                add("打包为 ZIP 并系统共享", "archivebox", .perform(.share(.packZipAndShare)), to: shareMenu)
            }
        }

        // 5. 快捷打开（置顶常用软件/终端 + 二级列表）
        if preferences.quickOpen {
            func addAppItem(_ app: FinderQuickApp, to parent: NSMenu) {
                let action: FinderCommand = app.isTerminal ? .openInTerminal(app.id) : .openWithApp(app.id)
                let title = app.isTerminal ? "在 \(app.name) 中打开" : "用 \(app.name) 打开"
                let entry = makeItem(title, .perform(action))
                entry.image = cachedAppIcon(forPath: app.path, bundleID: app.id)
                    ?? menuSymbol(app.isTerminal ? "terminal" : "macwindow", appearance: menuAppearance)
                parent.addItem(entry)
            }

            let pinnedApps = preferences.quickApps.filter(\.pinned)
            let unpinnedApps = preferences.quickApps.filter { !$0.pinned }
            for app in pinnedApps {
                addAppItem(app, to: menu)
            }
            if !unpinnedApps.isEmpty {
                let openMenu = submenu("快捷打开", "macwindow")
                for app in unpinnedApps {
                    addAppItem(app, to: openMenu)
                }
                openMenu.addItem(.separator())
                add("选择其他软件…", "ellipsis", .perform(.chooseApplication), to: openMenu)
            } else if pinnedApps.isEmpty {
                add("选择指定软件打开…", "macwindow", .perform(.chooseApplication), to: menu)
            }
        }

        // 6. 新建文件（内置 5 大格式 + 自定义模板文件夹）
        if preferences.newFile,
           (!preferences.builtinTemplates.isEmpty || !preferences.customTemplates.isEmpty),
           analysis.hasCreationDirectory {
            let newMenu = submenu("新建文件", "doc.badge.plus")
            for template in FinderBuiltinTemplate.allCases where preferences.builtinTemplates.contains(template) {
                add("\(template.title) (.\(template.rawValue))", template.symbolName, .perform(.createBuiltin(template)), to: newMenu)
            }
            if !preferences.customTemplates.isEmpty {
                if !newMenu.items.isEmpty { newMenu.addItem(.separator()) }
                for custom in preferences.customTemplates {
                    let label = custom.fileExtension.isEmpty ? custom.displayName : "\(custom.displayName) (.\(custom.fileExtension))"
                    add(label, "doc.on.clipboard", .perform(.createCustomTemplate(custom.fileName)), to: newMenu)
                }
            }
            newMenu.addItem(.separator())
            add("打开自定义模板文件夹…", "folder.badge.gearshape", .perform(.openTemplatesFolder), to: newMenu)
        }

        // 7. 实用小动作：显示 / 隐藏系统隐藏文件
        if preferences.toggleHiddenFiles {
            let isShowing = preferences.showingHiddenFiles
            add(
                isShowing ? "隐藏系统隐藏文件" : "显示系统隐藏文件",
                isShowing ? "eye.slash" : "eye",
                .perform(.toggleHiddenFiles),
                to: menu
            )
        }

        return menu.items.isEmpty ? nil : menu
    }
}

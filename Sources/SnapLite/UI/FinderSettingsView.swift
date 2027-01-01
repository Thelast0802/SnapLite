import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
private final class FinderSettingsUIModel: ObservableObject {
    @Published var showManualGuide: Bool = false
    @Published var isApplyingOneClick: Bool = false
}

struct FinderSettingsView: View {
    @ObservedObject var executor = FinderCommandExecutor.shared
    @StateObject private var ui = FinderSettingsUIModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            statusHeroCard
            coreSwitchesCard
            newFileTemplatesCard
            quickAppsCard
        }
        .onAppear {
            executor.loadAndSyncPreferences()
            executor.refreshExtensionStatus()
        }
    }

    // MARK: - 1. 扩展状态与「一步到位」一键启用卡片

    private var statusHeroCard: some View {
        FClashBentoCard(cornerRadius: 18, padding: 18) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .center, spacing: 16) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(executor.isExtensionEnabled ? SnapTheme.successGreen.opacity(0.14) : SnapTheme.warningAmber.opacity(0.16))
                            .frame(width: 48, height: 48)
                        Image(systemName: "cursorarrow.click.2")
                            .font(.system(size: 22, weight: .semibold))
                            .foregroundColor(executor.isExtensionEnabled ? SnapTheme.successGreen : SnapTheme.warningAmber)
                    }

                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 8) {
                            Text("简映访达右键助手")
                                .font(.system(size: 15.5, weight: .semibold))
                            Text(executor.isExtensionEnabled ? "扩展已启用" : "待启用")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundColor(executor.isExtensionEnabled ? SnapTheme.fclashRunningGreenText : SnapTheme.warningOrange)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(executor.isExtensionEnabled ? SnapTheme.fclashRunningGreenBg : SnapTheme.warningAmber.opacity(0.18))
                                )
                        }

                        Text(executor.extensionStatusHint)
                            .font(.system(size: 12.5))
                            .foregroundColor(.secondary)
                            .lineLimit(2)
                    }

                    Spacer()

                    HStack(spacing: 8) {
                        // 一步到位主按钮：自动注册 pluginkit + 启用扩展 + 重启访达立即生效，无需去系统设置翻找
                        Button(action: triggerOneClickApply) {
                            if ui.isApplyingOneClick {
                                HStack(spacing: 6) {
                                    ProgressView().controlSize(.small)
                                    Text("正在应用…")
                                        .font(.system(size: 12.5, weight: .medium))
                                }
                            } else {
                                Label(
                                    executor.isExtensionEnabled ? "一键刷新访达" : "一键启用并生效",
                                    systemImage: executor.isExtensionEnabled ? "arrow.triangle.2.circlepath" : "bolt.fill"
                                )
                                .font(.system(size: 12.5, weight: .medium))
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(executor.isExtensionEnabled ? SnapTheme.accent : SnapTheme.successGreen)
                        .disabled(ui.isApplyingOneClick)
                        .help("自动完成系统扩展注册、勾选启用并刷新访达，一步到位无需手动翻找系统设置")

                        Button(action: {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                ui.showManualGuide.toggle()
                            }
                        }) {
                            Label(ui.showManualGuide ? "收起指引" : "手动指引", systemImage: "questionmark.circle")
                                .font(.system(size: 12.5, weight: .medium))
                        }
                        .buttonStyle(.bordered)
                    }
                }

                if ui.showManualGuide || !executor.isExtensionEnabled {
                    VStack(alignment: .leading, spacing: 10) {
                        Divider().opacity(0.45)

                        HStack {
                            Text("如系统弹窗拦截或右键仍未出现，按以下 3 步手动核对：")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(.primary)
                            Spacer()
                            Button(action: { executor.openFinderExtensionsSystemSettings() }) {
                                Label("直达「登录项与扩展」", systemImage: "arrow.up.right.square")
                                    .font(.system(size: 11.5, weight: .medium))
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }

                        VStack(alignment: .leading, spacing: 6) {
                            guideStepRow(number: "1", text: "点击右上角「直达登录项与扩展」（路径：系统设置 → 通用 → 登录项与扩展）。")
                            guideStepRow(number: "2", text: "滚动至页面底部「扩展」栏，点击「添加的文件提供程序」或「访达」右侧的 ⓘ 图标。")
                            guideStepRow(number: "3", text: "确认打开「简映右键助手」右侧开关，回到此处点击「一键刷新访达」即可。")
                        }
                    }
                    .padding(12)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(SnapTheme.fclashInnerBg)
                    )
                }
            }
        }
    }

    private func triggerOneClickApply() {
        ui.isApplyingOneClick = true
        executor.enableExtensionViaPluginkit(restartFinder: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
            ui.isApplyingOneClick = false
            executor.refreshExtensionStatus()
        }
    }

    private func guideStepRow(number: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(number)
                .font(.system(size: 10.5, weight: .bold, design: .rounded))
                .foregroundColor(.white)
                .frame(width: 17, height: 17)
                .background(Circle().fill(SnapTheme.accent))
            Text(text)
                .font(.system(size: 12))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - 2. 核心功能开关矩阵

    private var coreSwitchesCard: some View {
        FClashBentoCard(cornerRadius: 18, padding: 18) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("右键菜单能力")
                        .font(.system(size: 14.5, weight: .semibold))
                    Spacer()
                    Text("支持全盘、外置硬盘、U 盘与移动硬盘")
                        .font(.system(size: 11.5))
                        .foregroundColor(.secondary)
                }

                toggleRow(
                    icon: "power",
                    iconColor: SnapTheme.accent,
                    title: "启用访达右键菜单",
                    subtitle: "关闭后扩展将不再向访达右键插入任何菜单项",
                    binding: binding(\.enabled)
                )

                Divider().opacity(0.45)

                toggleRow(
                    icon: "link",
                    iconColor: SnapTheme.accent,
                    title: "拷贝路径（一级菜单直达）",
                    subtitle: "支持多选文件/文件夹与外置硬盘，直接粘贴给 AI Agent 使用",
                    binding: binding(\.copyPath)
                )

                toggleRow(
                    icon: "doc.on.doc",
                    iconColor: .secondary,
                    title: "复制文件名与 Markdown 链接",
                    subtitle: "在二级菜单中提供「复制文件名」与「拷贝 Markdown 链接」",
                    binding: binding(\.copyExtras)
                )

                Divider().opacity(0.45)

                toggleRow(
                    icon: "sparkles",
                    iconColor: SnapTheme.aiPurple,
                    title: "简映 · 视觉与 AI 联动",
                    subtitle: "右键图片直达离线 OCR / 翻译 / AI 识图；右键文本或代码文件一键问 AI",
                    binding: binding(\.snapLiteAILinks)
                )

                toggleRow(
                    icon: "photo.on.rectangle.angled",
                    iconColor: SnapTheme.successGreen,
                    title: "图片原生格式转换与压缩",
                    subtitle: "零第三方依赖（Apple ImageIO）：PNG / JPEG / HEIC / AVIF / TIFF / BMP / PDF",
                    binding: binding(\.imageConvert)
                )

                Divider().opacity(0.45)

                toggleRow(
                    icon: "square.and.arrow.up",
                    iconColor: SnapTheme.accent,
                    title: "分享与文件夹打包 ZIP",
                    subtitle: "支持系统共享（AirDrop / 微信等）及文件夹自动打包互传",
                    binding: binding(\.folderShare)
                )

                if executor.preferences.folderShare {
                    VStack(spacing: 10) {
                        toggleRow(
                            icon: "paperplane.circle.fill",
                            iconColor: SnapTheme.successGreen,
                            title: "补齐「微信输入法 · 隔空传送」" + (executor.preferences.weTypeInstalled ? "（已检测）" : "（未安装）"),
                            subtitle: "在外置移动硬盘、U 盘或选中文件夹时自动出现独立入口（文件夹自动打 ZIP 发送）",
                            binding: binding(\.enableWeTypeBridge)
                        )

                        toggleRow(
                            icon: "dot.radiowaves.left.and.right",
                            iconColor: SnapTheme.warningOrange,
                            title: "补齐「使用小米互传发送」" + (executor.preferences.xiaomiShareInstalled ? "（已检测）" : "（未安装）"),
                            subtitle: "在外置移动硬盘、U 盘或选中文件夹时自动出现独立入口（文件夹自动打 ZIP 发送）",
                            binding: binding(\.enableXiaomiShareBridge)
                        )
                    }
                    .padding(12)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(SnapTheme.fclashInnerBg)
                    )
                }

                Divider().opacity(0.45)

                toggleRow(
                    icon: "eye",
                    iconColor: SnapTheme.warningAmber,
                    title: "显示 / 隐藏系统隐藏文件",
                    subtitle: "在访达右键一键切换 .DS_Store / .env 等系统隐藏文件可见性",
                    binding: binding(\.toggleHiddenFiles)
                )
            }
        }
    }

    // MARK: - 3. 新建文件与自定义模板

    private var newFileTemplatesCard: some View {
        FClashBentoCard(cornerRadius: 18, padding: 18) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("新建文件与自定义模板")
                            .font(.system(size: 14.5, weight: .semibold))
                        Text("除内置 5 种常用格式外，可将任意文件放入自定义模板文件夹")
                            .font(.system(size: 11.5))
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    FClashSwitch(isOn: binding(\.newFile))
                }

                if executor.preferences.newFile {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 138), spacing: 10)], spacing: 10) {
                        ForEach(FinderBuiltinTemplate.allCases) { tpl in
                            let enabled = executor.preferences.builtinTemplates.contains(tpl)
                            Button(action: {
                                executor.updatePreferences { prefs in
                                    if prefs.builtinTemplates.contains(tpl) {
                                        prefs.builtinTemplates.remove(tpl)
                                    } else {
                                        prefs.builtinTemplates.insert(tpl)
                                    }
                                }
                            }) {
                                HStack(spacing: 8) {
                                    Image(systemName: tpl.symbolName)
                                        .font(.system(size: 13))
                                        .foregroundColor(enabled ? SnapTheme.accent : .secondary)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(tpl.title)
                                            .font(.system(size: 12.5, weight: .medium))
                                            .foregroundColor(.primary)
                                        Text(".\(tpl.rawValue)")
                                            .font(.system(size: 10.5, design: .monospaced))
                                            .foregroundColor(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: enabled ? "checkmark.circle.fill" : "circle")
                                        .font(.system(size: 13.5))
                                        .foregroundColor(enabled ? SnapTheme.accent : .secondary.opacity(0.45))
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 9)
                                .background(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(enabled ? SnapTheme.accentSoft : SnapTheme.fclashInnerBg)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    HStack(spacing: 10) {
                        Text("已发现自定义模板：\(executor.preferences.customTemplates.count) 个")
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                        Spacer()
                        Button(action: { executor.reloadCustomTemplates() }) {
                            Label("刷新模板", systemImage: "arrow.clockwise")
                                .font(.system(size: 12))
                        }
                        .buttonStyle(.bordered)
                        Button(action: { executor.openTemplatesFolderInFinder() }) {
                            Label("打开模板文件夹", systemImage: "folder")
                                .font(.system(size: 12))
                        }
                        .buttonStyle(.bordered)
                    }
                    .padding(.top, 2)
                }
            }
        }
    }

    // MARK: - 4. 快捷打开（常用软件与终端）

    private var quickAppsCard: some View {
        FClashBentoCard(cornerRadius: 18, padding: 18) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("快捷打开（常用软件与终端）")
                            .font(.system(size: 14.5, weight: .semibold))
                        Text("置顶项会直接出现在访达右键一级菜单，其余收入「快捷打开」子菜单")
                            .font(.system(size: 11.5))
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    FClashSwitch(isOn: binding(\.quickOpen))
                }

                if executor.preferences.quickOpen {
                    if executor.preferences.quickApps.isEmpty {
                        Text("尚未添加常用软件，点击下方按钮添加终端或代码编辑器。")
                            .font(.system(size: 12.5))
                            .foregroundColor(.secondary)
                            .padding(.vertical, 6)
                    } else {
                        VStack(spacing: 8) {
                            ForEach(executor.preferences.quickApps) { app in
                                HStack(spacing: 10) {
                                    if let url = app.resolvedURL {
                                        Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                                            .resizable()
                                            .frame(width: 24, height: 24)
                                    } else {
                                        Image(systemName: app.isTerminal ? "terminal" : "app")
                                            .frame(width: 24, height: 24)
                                    }

                                    VStack(alignment: .leading, spacing: 1) {
                                        HStack(spacing: 6) {
                                            Text(app.name)
                                                .font(.system(size: 13, weight: .medium))
                                            if app.isTerminal {
                                                Text("终端目录模式")
                                                    .font(.system(size: 10, weight: .medium))
                                                    .foregroundColor(SnapTheme.accent)
                                                    .padding(.horizontal, 6)
                                                    .padding(.vertical, 2)
                                                    .background(Capsule().fill(SnapTheme.accentSoft))
                                            }
                                        }
                                        Text(app.path)
                                            .font(.system(size: 10.5))
                                            .foregroundColor(.secondary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }

                                    Spacer()

                                    Button(action: {
                                        executor.updatePreferences { prefs in
                                            if let idx = prefs.quickApps.firstIndex(where: { $0.id == app.id }) {
                                                prefs.quickApps[idx].pinned.toggle()
                                            }
                                        }
                                    }) {
                                        Label(app.pinned ? "已置顶" : "置顶", systemImage: app.pinned ? "pin.fill" : "pin")
                                            .font(.system(size: 11.5, weight: .medium))
                                    }
                                    .buttonStyle(.bordered)
                                    .tint(app.pinned ? SnapTheme.accent : .secondary)

                                    Button(action: {
                                        executor.updatePreferences { prefs in
                                            prefs.quickApps.removeAll { $0.id == app.id }
                                        }
                                    }) {
                                        Image(systemName: "trash")
                                            .font(.system(size: 12))
                                            .foregroundColor(SnapTheme.dangerRed)
                                    }
                                    .buttonStyle(.plain)
                                    .help("移除此应用")
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(SnapTheme.fclashInnerBg)
                                )
                            }
                        }
                    }

                    HStack {
                        Button(action: addQuickApp) {
                            Label("添加应用程序 / 终端…", systemImage: "plus.circle.fill")
                                .font(.system(size: 12.5, weight: .medium))
                        }
                        .buttonStyle(.bordered)
                        Spacer()
                    }
                }
            }
        }
    }

    // MARK: - 通用行组件与辅助方法

    private func toggleRow(
        icon: String,
        iconColor: Color,
        title: String,
        subtitle: String,
        binding: Binding<Bool>
    ) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(iconColor)
                .frame(width: 24, height: 24)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(iconColor.opacity(0.12))
                )

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13.5, weight: .medium))
                Text(subtitle)
                    .font(.system(size: 11.5))
                    .foregroundColor(.secondary)
            }

            Spacer()

            FClashSwitch(isOn: binding)
        }
    }

    private func binding(_ keyPath: WritableKeyPath<FinderPreferences, Bool>) -> Binding<Bool> {
        Binding(
            get: { executor.preferences[keyPath: keyPath] },
            set: { newValue in
                executor.updatePreferences { prefs in
                    prefs[keyPath: keyPath] = newValue
                }
            }
        )
    }

    private func addQuickApp() {
        let panel = NSOpenPanel()
        panel.title = "选择要加入右键菜单的应用程序"
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        guard panel.runModal() == .OK else { return }

        executor.updatePreferences { prefs in
            for url in panel.urls {
                guard let bundle = Bundle(url: url),
                      let bid = bundle.bundleIdentifier,
                      !prefs.quickApps.contains(where: { $0.id == bid }) else { continue }
                let isTerm = FinderQuickApp.knownTerminalBundleIDs.contains(bid)
                if let item = FinderQuickApp(url: url, isTerminal: isTerm, pinned: false) {
                    prefs.quickApps.append(item)
                }
            }
        }
    }
}

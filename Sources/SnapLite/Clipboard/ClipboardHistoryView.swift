import SwiftUI
import AppKit

// MARK: - 剪贴板面板视图模型 (严格遵守红线 5：ObservableObject + @MainActor)

@MainActor
final class ClipboardHistoryViewModel: ObservableObject {
    @Published var searchQuery: String = "" {
        didSet {
            ensureValidSelection()
        }
    }
    @Published var selectedItemId: UUID? = nil
    @Published var hoveredFooterAction: String? = nil
    @Published var focusTrigger: Int = 0
    
    var onSelectAndPaste: ((ClipboardItem, Bool, Bool) -> Void)?
    var onOpenOCR: ((ClipboardItem) -> Void)?
    var onOpenTranslate: ((ClipboardItem) -> Void)?
    var onOpenAskAI: ((ClipboardItem) -> Void)?
    var onStartCapture: (() -> Void)?
    var onOpenMainSettings: (() -> Void)?
    var onOpenClipboardSettings: (() -> Void)?
    var onTogglePreviewPane: ((Bool) -> Void)?
    var onClose: (() -> Void)?
    
    var filteredItems: [ClipboardItem] {
        ClipboardManager.shared.filteredItems(query: searchQuery)
    }
    
    var selectedItem: ClipboardItem? {
        let list = filteredItems
        if let id = selectedItemId, let found = list.first(where: { $0.id == id }) {
            return found
        }
        return list.first
    }
    
    func resetForShow() {
        searchQuery = ""
        selectedItemId = ClipboardManager.shared.items.first?.id
        hoveredFooterAction = nil
        focusTrigger += 1
    }
    
    func ensureValidSelection() {
        let list = filteredItems
        if let id = selectedItemId, list.contains(where: { $0.id == id }) {
            return
        }
        selectedItemId = list.first?.id
    }
    
    func moveSelection(delta: Int) {
        let list = filteredItems
        guard !list.isEmpty else {
            selectedItemId = nil
            return
        }
        guard let currentId = selectedItemId,
              let idx = list.firstIndex(where: { $0.id == currentId }) else {
            selectedItemId = delta >= 0 ? list.first?.id : list.last?.id
            return
        }
        let nextIdx = (idx + delta + list.count) % list.count
        selectedItemId = list[nextIdx].id
    }
    
    func triggerSelectedPaste(plainTextOnly: Bool = false, forceCopyOnly: Bool = false) {
        guard let item = selectedItem else { return }
        onSelectAndPaste?(item, plainTextOnly, forceCopyOnly)
    }
    
    func triggerQuickIndex(_ oneBasedIndex: Int, plainTextOnly: Bool = false) {
        let list = filteredItems
        let idx = oneBasedIndex - 1
        guard idx >= 0 && idx < list.count else { return }
        onSelectAndPaste?(list[idx], plainTextOnly, false)
    }
    
    func togglePinSelected() {
        guard let item = selectedItem else { return }
        ClipboardManager.shared.togglePin(id: item.id)
        ensureValidSelection()
    }
    
    func deleteSelected() {
        let list = filteredItems
        guard let item = selectedItem,
              let currentIdx = list.firstIndex(where: { $0.id == item.id }) else { return }
        ClipboardManager.shared.deleteItem(id: item.id)
        let updated = filteredItems
        if updated.isEmpty {
            selectedItemId = nil
        } else {
            let nextIdx = min(currentIdx, updated.count - 1)
            selectedItemId = updated[nextIdx].id
        }
    }
    
    func togglePreview() {
        let next = !ClipboardConfig.shared.showPreviewPane
        ClipboardConfig.shared.showPreviewPane = next
        onTogglePreviewPane?(next)
    }
}

// MARK: - 原生零焦点环自动聚焦搜索框（支持中文输入法 hasMarkedText 精准判断）

struct ClipboardNativeSearchField: NSViewRepresentable {
    @Binding var text: String
    let focusTrigger: Int
    var placeholder: String = "搜索剪贴板（支持文本、应用名、图片内文字）..."
    
    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }
    
    func makeNSView(context: Context) -> NSTextField {
        let tf = NSTextField()
        tf.isBordered = false
        tf.isBezeled = false
        tf.drawsBackground = false
        tf.focusRingType = .none
        tf.font = NSFont.systemFont(ofSize: 13.5, weight: .regular)
        tf.textColor = .labelColor
        tf.placeholderString = placeholder
        tf.lineBreakMode = .byTruncatingTail
        tf.usesSingleLineMode = true
        tf.delegate = context.coordinator
        return tf
    }
    
    func updateNSView(_ nsView: NSTextField, context: Context) {
        if nsView.stringValue != text {
            nsView.stringValue = text
        }
        if context.coordinator.lastFocusTrigger != focusTrigger {
            context.coordinator.lastFocusTrigger = focusTrigger
            DispatchQueue.main.async {
                nsView.window?.makeFirstResponder(nsView)
            }
        }
    }
    
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: ClipboardNativeSearchField
        var lastFocusTrigger: Int = -1
        
        init(_ parent: ClipboardNativeSearchField) {
            self.parent = parent
        }
        
        func controlTextDidChange(_ obj: Notification) {
            guard let tf = obj.object as? NSTextField else { return }
            parent.text = tf.stringValue
        }
    }
}

// MARK: - 原生毛玻璃背景桥接

struct ClipboardVisualEffectBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .popover
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }
    
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

// MARK: - Maccy 2.x 风格主界面（紧凑列表 + 可折叠右侧预览 + SnapLite 联动操作）

struct ClipboardHistoryView: View {
    @ObservedObject var vm: ClipboardHistoryViewModel
    @ObservedObject var manager = ClipboardManager.shared
    @ObservedObject var config = ClipboardConfig.shared
    
    private var items: [ClipboardItem] {
        manager.filteredItems(query: vm.searchQuery)
    }
    
    private var pinnedItems: [ClipboardItem] {
        items.filter { $0.isPinned }
    }
    
    private var unpinnedItems: [ClipboardItem] {
        items.filter { !$0.isPinned }
    }
    
    var body: some View {
        HStack(spacing: 0) {
            // 左侧主面板（对标 Maccy 2.x 极简紧凑布局）
            VStack(spacing: 0) {
                headerSearchBar
                
                Divider().opacity(0.32)
                
                if items.isEmpty {
                    emptyStateView
                        .frame(maxHeight: .infinity)
                } else {
                    historyListView
                        .frame(maxHeight: .infinity, alignment: .top)
                }
                
                Divider().opacity(0.32)
                
                footerActionsView
            }
            .frame(width: ClipboardHistoryPanel.compactCardWidth)
            
            // 右侧可折叠预览与 SnapLite 联动区
            if config.showPreviewPane {
                Divider().opacity(0.35)
                previewPaneView
                    .frame(width: ClipboardHistoryPanel.previewPaneWidth)
            }
        }
        .background(
            ZStack {
                ClipboardVisualEffectBackground()
                SnapTheme.fclashCanvasBg.opacity(0.45)
            }
        )
        .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .stroke(Color.primary.opacity(0.11), lineWidth: 0.8)
        )
        .shadow(color: Color.black.opacity(0.20), radius: 14, x: 0, y: 6)
        .padding(ClipboardHistoryPanel.shadowPadding)
    }
    
    // MARK: - 1. 顶部搜索与预览切换栏
    
    private var headerSearchBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(.secondary)
                
                ClipboardNativeSearchField(
                    text: $vm.searchQuery,
                    focusTrigger: vm.focusTrigger,
                    placeholder: manager.isPaused ? "剪贴板记录已暂停 · 可搜索历史..." : "搜索..."
                )
                .frame(height: 20)
                
                if !vm.searchQuery.isEmpty {
                    Button(action: { vm.searchQuery = "" }) {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundColor(.secondary.opacity(0.75))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(0.06))
            )
            
            Button(action: { vm.togglePreview() }) {
                Image(systemName: "sidebar.right")
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundColor(config.showPreviewPane ? SnapTheme.accent : .secondary)
                    .frame(width: 28, height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(config.showPreviewPane ? SnapTheme.accent.opacity(0.14) : Color.clear)
                    )
            }
            .buttonStyle(.plain)
            .help(config.showPreviewPane ? "折叠右侧预览面板 (Tab)" : "展开右侧预览与 OCR/翻译/AI 操作 (Tab)")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
    }
    
    // MARK: - 2. 历史记录高密度列表
    
    private var historyListView: some View {
        let allItems = items
        let hasPinnedSection = !pinnedItems.isEmpty && !unpinnedItems.isEmpty
        let firstUnpinnedId = unpinnedItems.first?.id
        
        return ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: true) {
                LazyVStack(spacing: 2) {
                    ForEach(Array(allItems.enumerated()), id: \.element.id) { index, item in
                        if hasPinnedSection && item.id == firstUnpinnedId {
                            Divider()
                                .opacity(0.32)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 3)
                        }
                        
                        clipboardRow(item: item, index: index)
                            .id(item.id)
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 6)
            }
            .onChange(of: vm.selectedItemId) {
                if let targetId = vm.selectedItemId {
                    proxy.scrollTo(targetId)
                }
            }
        }
        .frame(maxHeight: 332)
    }
    
    private func clipboardRow(item: ClipboardItem, index: Int) -> some View {
        let isSelected = (vm.selectedItem?.id == item.id)
        
        return HStack(spacing: 8) {
            // 左侧内容缩略/图标
            rowLeadingVisual(item: item, isSelected: isSelected)
            
            // 中间单行中段省略标题
            VStack(alignment: .leading, spacing: 1) {
                Text(item.singleLineDisplayTitle)
                    .font(.system(size: 13, weight: .regular))
                    .foregroundColor(isSelected ? .white : .primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                
                if item.kind == .image, let w = item.imageWidth, let h = item.imageHeight {
                    Text("\(w) × \(h)" + (item.ocrText != nil ? " · 可搜文字" : ""))
                        .font(.system(size: 10.5, weight: .regular))
                        .foregroundColor(isSelected ? .white.opacity(0.82) : .secondary)
                        .lineLimit(1)
                }
            }
            
            Spacer(minLength: 6)
            
            // 右侧状态与快捷键序号 (⇧⌘1 ~ ⇧⌘9，复刻用户截图)
            HStack(spacing: 5) {
                if item.isPinned {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(isSelected ? .white.opacity(0.92) : SnapTheme.accent)
                }
                if index < 9 {
                    Text("⇧⌘\(index + 1)")
                        .font(.system(size: 11.5, weight: .regular, design: .rounded))
                        .foregroundColor(isSelected ? .white.opacity(0.88) : .secondary.opacity(0.75))
                }
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, item.kind == .image ? 5 : 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isSelected ? SnapTheme.accent : Color.clear)
        )
        .onHover { hovering in
            if hovering {
                vm.selectedItemId = item.id
            }
        }
        .onTapGesture {
            let flags = NSEvent.modifierFlags
            let plainOnly = flags.contains(.shift)
            let copyOnly = flags.contains(.option)
            vm.onSelectAndPaste?(item, plainOnly, copyOnly)
        }
        .contextMenu {
            Button("粘贴") {
                vm.onSelectAndPaste?(item, false, false)
            }
            if item.kind == .text || item.kind == .fileURL {
                Button("纯文本粘贴 (⇧↵)") {
                    vm.onSelectAndPaste?(item, true, false)
                }
            }
            Button("仅写入剪贴板 (⌥↵)") {
                vm.onSelectAndPaste?(item, false, true)
            }
            Divider()
            if item.kind == .image {
                Button("提取文字 (Vision OCR)") {
                    vm.onOpenOCR?(item)
                }
                Button("翻译图片文字") {
                    vm.onOpenTranslate?(item)
                }
                Button("问问 AI") {
                    vm.onOpenAskAI?(item)
                }
                Divider()
            } else if item.kind == .text {
                Button("翻译此文本") {
                    vm.onOpenTranslate?(item)
                }
                Button("问问 AI") {
                    vm.onOpenAskAI?(item)
                }
                Divider()
            }
            Button(item.isPinned ? "取消置顶 (⌥P)" : "置顶此条 (⌥P)") {
                ClipboardManager.shared.togglePin(id: item.id)
            }
            Button("删除 (⌥⌫)", role: .destructive) {
                ClipboardManager.shared.deleteItem(id: item.id)
                vm.ensureValidSelection()
            }
        }
    }
    
    @ViewBuilder
    private func rowLeadingVisual(item: ClipboardItem, isSelected: Bool) -> some View {
        switch item.kind {
        case .image:
            if let thumb = ClipboardStore.shared.loadThumbnail(for: item) {
                Image(nsImage: thumb)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 40, height: 30)
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .stroke(isSelected ? Color.white.opacity(0.45) : Color.primary.opacity(0.12), lineWidth: 0.7)
                    )
            } else {
                Image(systemName: "photo")
                    .font(.system(size: 13))
                    .foregroundColor(isSelected ? .white : .secondary)
                    .frame(width: 22, height: 22)
            }
            
        case .fileURL:
            Image(systemName: "doc.fill")
                .font(.system(size: 12.5))
                .foregroundColor(isSelected ? .white : SnapTheme.accent)
                .frame(width: 18)
            
        case .text:
            if let bundleId = item.sourceAppBundleId,
               let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                    .resizable()
                    .frame(width: 16, height: 16)
            } else {
                Image(systemName: "doc.plaintext")
                    .font(.system(size: 12))
                    .foregroundColor(isSelected ? .white.opacity(0.85) : .secondary)
                    .frame(width: 16)
            }
        }
    }
    
    // MARK: - 3. 空状态提示
    
    private var emptyStateView: some View {
        VStack(spacing: 8) {
            Image(systemName: vm.searchQuery.isEmpty ? "doc.on.clipboard" : "magnifyingglass")
                .font(.system(size: 24, weight: .regular))
                .foregroundColor(.secondary.opacity(0.55))
            Text(vm.searchQuery.isEmpty ? "剪贴板历史为空" : "未找到匹配「\(vm.searchQuery)」的记录")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundColor(.secondary)
            if vm.searchQuery.isEmpty {
                Text("复制任意文本、图片或截图后会自动记录于此")
                    .font(.system(size: 11.5))
                    .foregroundColor(.secondary.opacity(0.75))
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 140)
    }
    
    // MARK: - 4. 底部极简功能区（对标用户截图底部 + SnapLite 快捷入口）
    
    private var footerActionsView: some View {
        VStack(spacing: 1) {
            footerRow(
                id: "capture",
                icon: "viewfinder",
                title: "截屏 / OCR / 翻译",
                shortcut: HotKeyManager.shared.currentDisplay
            ) {
                vm.onStartCapture?()
            }
            
            footerRow(
                id: "pause",
                icon: manager.isPaused ? "play.circle" : "pause.circle",
                title: manager.isPaused ? "恢复记录剪贴板" : "暂停记录剪贴板",
                shortcut: manager.isPaused ? "已暂停" : nil,
                accentHint: manager.isPaused ? SnapTheme.warningOrange : nil
            ) {
                manager.togglePause()
            }
            
            footerRow(
                id: "clear",
                icon: "trash",
                title: manager.pinnedCount > 0 ? "全部清除（保留 \(manager.pinnedCount) 条置顶）" : "全部清除",
                shortcut: "⌥⇧⌘⌫",
                isDisabled: manager.unpinnedCount == 0
            ) {
                manager.clearUnpinnedHistory()
                vm.ensureValidSelection()
            }
            
            footerRow(
                id: "mainSettings",
                icon: "slider.horizontal.3",
                title: "简映设置（主页）...",
                shortcut: nil
            ) {
                vm.onOpenMainSettings?()
            }
            
            footerRow(
                id: "settings",
                icon: "gearshape",
                title: "剪贴板偏好设置...",
                shortcut: "⌘,"
            ) {
                vm.onOpenClipboardSettings?()
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 6)
    }
    
    private func footerRow(
        id: String,
        icon: String,
        title: String,
        shortcut: String? = nil,
        accentHint: Color? = nil,
        isDisabled: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        let isHovered = (vm.hoveredFooterAction == id && !isDisabled)
        
        return Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(isHovered ? .white : (accentHint ?? .secondary))
                    .frame(width: 16)
                
                Text(title)
                    .font(.system(size: 12.5, weight: .regular))
                    .foregroundColor(isHovered ? .white : (isDisabled ? .secondary.opacity(0.45) : .primary))
                    .lineLimit(1)
                
                Spacer()
                
                if let sc = shortcut {
                    Text(sc)
                        .font(.system(size: 11, weight: .regular, design: .rounded))
                        .foregroundColor(isHovered ? .white.opacity(0.88) : (accentHint ?? .secondary.opacity(0.7)))
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5.5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isHovered ? SnapTheme.accent : Color.clear)
            )
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .onHover { h in
            vm.hoveredFooterAction = h ? id : nil
        }
    }
    
    // MARK: - 5. 右侧可折叠详情预览与 SnapLite 多模态联动操作区
    
    private var previewPaneView: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let item = vm.selectedItem {
                // 顶部元信息
                HStack(spacing: 6) {
                    Text(item.metadataSummary)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                    Spacer()
                    Text(item.relativeTimeString)
                        .font(.system(size: 10.5))
                        .foregroundColor(.secondary.opacity(0.8))
                }
                
                // 中部详情内容
                Group {
                    switch item.kind {
                    case .text:
                        ScrollView {
                            Text(item.text ?? "")
                                .font(.system(size: 12.5, weight: .regular))
                                .lineSpacing(4.5)
                                .foregroundColor(.primary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(10)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(SnapTheme.fclashCardBg.opacity(0.88))
                        )
                        
                    case .image:
                        VStack(alignment: .leading, spacing: 8) {
                            if let fullImg = ClipboardStore.shared.loadFullNSImage(for: item) {
                                Image(nsImage: fullImg)
                                    .resizable()
                                    .scaledToFit()
                                    .frame(maxWidth: .infinity, maxHeight: 200)
                                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                                            .stroke(Color.primary.opacity(0.08), lineWidth: 0.7)
                                    )
                            }
                            if let ocr = item.ocrText, !ocr.isEmpty {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("离线识别索引")
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundColor(SnapTheme.accent)
                                    ScrollView {
                                        Text(ocr)
                                            .font(.system(size: 11.5))
                                            .lineSpacing(3)
                                            .foregroundColor(.secondary)
                                            .textSelection(.enabled)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    .frame(maxHeight: 90)
                                }
                                .padding(8)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(SnapTheme.fclashCardBg.opacity(0.85))
                                )
                            }
                            Spacer(minLength: 0)
                        }
                        
                    case .fileURL:
                        ScrollView {
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(item.filePaths ?? [], id: \.self) { path in
                                    HStack(spacing: 6) {
                                        Image(systemName: "doc")
                                            .font(.system(size: 11))
                                            .foregroundColor(SnapTheme.accent)
                                        Text(path)
                                            .font(.system(size: 11.5, design: .monospaced))
                                            .foregroundColor(.primary)
                                            .textSelection(.enabled)
                                    }
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(10)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(SnapTheme.fclashCardBg.opacity(0.88))
                        )
                    }
                }
                .frame(maxHeight: .infinity)
                
                // 底部 SnapLite 联动操作按钮组
                VStack(spacing: 6) {
                    HStack(spacing: 6) {
                        previewActionButton(
                            title: config.autoPaste ? "粘贴" : "复制",
                            icon: "doc.on.clipboard",
                            isPrimary: true
                        ) {
                            vm.onSelectAndPaste?(item, false, false)
                        }
                        
                        if item.kind == .image {
                            previewActionButton(title: "提取文字", icon: "text.viewfinder") {
                                vm.onOpenOCR?(item)
                            }
                        } else if item.kind == .text {
                            previewActionButton(title: "纯文本", icon: "text.alignleft") {
                                vm.onSelectAndPaste?(item, true, false)
                            }
                        }
                        
                        if item.kind == .image || item.kind == .text {
                            previewActionButton(title: "翻译", icon: "character.bubble") {
                                vm.onOpenTranslate?(item)
                            }
                        }
                    }
                    
                    HStack(spacing: 6) {
                        if item.kind == .image || item.kind == .text {
                            previewActionButton(title: "问 AI", icon: "sparkles", tint: SnapTheme.aiPurple) {
                                vm.onOpenAskAI?(item)
                            }
                        }
                        
                        previewActionButton(
                            title: item.isPinned ? "取消置顶" : "置顶",
                            icon: item.isPinned ? "pin.slash" : "pin"
                        ) {
                            ClipboardManager.shared.togglePin(id: item.id)
                            vm.ensureValidSelection()
                        }
                        
                        previewActionButton(title: "删除", icon: "trash", tint: SnapTheme.dangerRed) {
                            vm.deleteSelected()
                        }
                    }
                }
                
                // 快捷键速查提示
                Text("↵ 粘贴 · ⇧↵ 纯文本 · ⌥P 置顶 · ⌥⌫ 删除")
                    .font(.system(size: 10))
                    .foregroundColor(.secondary.opacity(0.75))
                    .frame(maxWidth: .infinity, alignment: .center)
            } else {
                Spacer()
                Text("选择任意条目查看详情")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity)
                Spacer()
            }
        }
        .padding(12)
    }
    
    private func previewActionButton(
        title: String,
        icon: String,
        isPrimary: Bool = false,
        tint: Color? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 10.5, weight: .medium))
                Text(title)
                    .font(.system(size: 11.5, weight: isPrimary ? .semibold : .medium))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(
                        isPrimary
                        ? SnapTheme.accent
                        : (tint != nil ? tint!.opacity(0.12) : SnapTheme.fclashCardBg.opacity(0.9))
                    )
            )
            .foregroundColor(isPrimary ? .white : (tint ?? .primary.opacity(0.88)))
        }
        .buttonStyle(.plain)
    }
}

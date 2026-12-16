# 简映 (SnapLite) GUI 界面设计规范与底层接口契约文档 (v3.0.2)

> **文档版本**: v3.0.2（同步日期：2026-12-16）  
> **应用名称**: **简映**（`CFBundleDisplayName = 简映`，Bundle ID 保持 `com.snaplite.app`，内部可执行文件 `SnapLite`，现有 `AppIcon.icns` / `AppIcon.png` 保持不变）  
> **适用对象**: 负责「简映」界面迭代、交互优化、功能扩展与稳定性维护的开发 Agent 及工程师。  
> **工程目录**: 仓库根目录 (`./`)  
> **技术栈与产物**: Native Swift 6 / SwiftUI / AppKit / macOS 14.0+（ARM64 纯原生编译，`./build_release.sh` 构建，零第三方依赖，`.app` 约 `2.7 MB`，核心二进制约 `1.7 MB`）。

---

## 目录
1. [系统整体定位、源码拓扑与核心交互流](#1-系统整体定位源码拓扑与核心交互流)
2. [设计系统与全局视觉令牌 (Design Tokens)](#2-设计系统与全局视觉令牌-design-tokens)
3. [窗口层级、多屏锚点与生命周期架构](#3-窗口层级多屏锚点与生命周期架构)
4. [核心 GUI 视图组件规格 (View Specifications)](#4-核心-gui-视图组件规格-view-specifications)
   - [4.1 截屏选区、轻量标注与原位翻译 (`SelectionView` & `AnnotationModel`)](#41-截屏选区轻量标注与原位翻译-selectionview--annotationmodel)
   - [4.2 悬浮展开卡片容器 (`FloatingHUDPanel`)](#42-悬浮展开卡片容器-floatinghudpanel)
   - [4.3 离线 OCR 提取视图与静默直复制 (`OCRResultView`)](#43-离线-ocr-提取视图与静默直复制-ocrresultview)
   - [4.4 双模翻译视图与输入框零剪贴板替换 (`TranslateView` & `InputTextReplacer`)](#44-双模翻译视图与输入框零剪贴板替换-translateview--inputtextreplacer)
   - [4.5 多模态与全局划词 AI 提问视图 (`AskAIView`)](#45-多模态与全局划词-ai-提问视图-askaiview)
   - [4.6 全局划词胶囊条与 6 层防误触机制 (`QuickSelectionManager`)](#46-全局划词胶囊条与-6-层防误触机制-quickselectionmanager)
   - [4.7 原生剪贴板历史浮窗 (`ClipboardHistoryPanel` & `ClipboardHistoryView`)](#47-原生剪贴板历史浮窗-clipboardhistorypanel--clipboardhistoryview)
   - [4.8 主控制台与偏好设置中心 (`SettingsView` · 7 大板块)](#48-主控制台与偏好设置中心-settingsview--7-大板块)
   - [4.9 权限引导与拖拽授权面板 (`OnboardingPermissionPanel` & `PermissionDragHUDPanel`)](#49-权限引导与拖拽授权面板-onboardingpermissionpanel--permissiondraghudpanel)
5. [底层后端与服务接口契约 (Engine & Data APIs)](#5-底层后端与服务接口契约-engine--data-apis)
6. [界面演进与工程避坑红线 (Hard Rules)](#6-界面演进与工程避坑红线-hard-rules)

---

## 1. 系统整体定位、源码拓扑与核心交互流

**简映**是一款极简、超轻量（约 `2.7 MB`）、零第三方依赖的 macOS 原生桌面效率中枢，定位为高资源占用客户端（如臃肿型桌面 AI 套件）的原生轻量替代方案，集 **截屏与轻量标注**、**Apple Vision ANE 离线 OCR**、**屏幕原位/浮窗/输入框替换翻译**、**全局无感划词**、**多模态 AI 问答** 与 **Maccy 2.x 风格原生剪贴板历史** 于一体。

### 1.1 源码目录拓扑（共 29 个 Swift 源文件）

```text
Sources/SnapLite/
├── App/
│   ├── main.swift                      # 主入口（MainActor 启动 AppDelegate）
│   ├── AppDelegate.swift               # 生命周期、App Nap 禁用、菜单栏左右键分流、全局浮窗/Toast 调度
│   ├── HotKeyManager.swift             # Carbon + NSEvent 双通道双槽位全局热键（截屏 / 剪贴板）与唤醒自愈
│   └── DiagnosticLogger.swift          # 默认关闭的轻量本地错误诊断日志（512 KB 轮转 + NSException 兜底）
├── Capture/
│   ├── CaptureManager.swift            # 屏幕录制权限真实双重校验、二进制指纹 TCC 自动清理、屏幕捕获与裁剪
│   ├── AccessibilityManager.swift      # 辅助功能权限真实校验与 tccutil 重置引导
│   ├── OverlayPanel.swift              # 非激活零延迟全屏截屏面板（独立 GPU 零拷贝 CALayer.contents 背景层 + 非激活态全局按键兜底）
│   ├── SelectionView.swift             # 选区交互、智能窗口吸附、9×9 放大镜、安全字体缓存、标注栏、复制/OCR 悬停二级栏、原位翻译层
│   ├── AnnotationModel.swift           # 5 工具轻量标注模型与 CoreGraphics Retina 无损合成器
│   └── InputTextReplacer.swift         # 划词来源上下文、选区屏幕坐标解析（原生 + 浏览器 TextMarker）、三级零剪贴板替换引擎
├── Clipboard/
│   ├── ClipboardItem.swift             # 剪贴板条目数据模型、弹出位置/菜单栏偏好与 ClipboardConfig 配置中心
│   ├── ClipboardStore.swift            # 轻量 JSON + Blob 磁盘存储、缩略图缓存、Mach phys_footprint 物理内存采样
│   ├── ClipboardManager.swift          # 只读 changeCount 轮询、去重、后台离线 Vision OCR 建索引、实时内存超限/退出自动清理、模糊搜索
│   ├── ClipboardHistoryPanel.swift     # Maccy 2.x 风格无边框面板、三位置精准定位、全键盘流与中文 IME 放行
│   └── ClipboardHistoryView.swift      # 紧凑列表 + 可折叠右侧预览 + 一键联动 OCR/翻译/问 AI
├── CloudAI/
│   ├── AIConfig.swift                  # 多服务商隔离配置、翻译呈现/OCR 默认模式、可自定义问 AI 快捷常用语、划词黑名单
│   ├── OpenAIClient.swift              # OpenAI 兼容 SSE 流式请求客户端
│   └── ImageEncoder.swift              # CGImage 硬件缩放压缩（最大 1536px JPEG）与 Base64 Data URL 编码
├── LocalEngine/
│   ├── VisionOCRService.swift          # 串行队列 Vision 高精度多设备兜底 (ANE → GPU → CPU) + <0.05ms 纯几何智能段落排版 + 自检修复
│   └── LocalTranslationBridge.swift    # 免 Key 双源翻译（Google 优先 / MyMemory 备选）+ 智能中英混杂保留 + AI 逐行空间对齐翻译
└── UI/
    ├── DesignTokens.swift              # FClash Bento 浅/深色自适应色板与核心自定义组件库
    ├── FloatingHUDPanel.swift          # 透明无直角底影悬浮容器、多屏感知与四向零遮挡智能锚点定位、图钉常驻
    ├── OCRResultView.swift             # 离线 OCR 结果浮窗（全选/复制全部/复制单行/AI 结构化提取）
    ├── TranslateView.swift             # 双模翻译浮窗（双栏对照、AVSpeechSynthesizer 朗读、输入框一键替换原文、中文转英提示）
    ├── AskAIView.swift                 # 多模态截图 / 全局划词连续对话流、自定义快捷胶囊、MarkdownRichTextView
    ├── QuickSelectionManager.swift     # 全局只读 AX 划词监听、6 层防误触护栏、非激活胶囊栏
    ├── SettingsView.swift              # 7 大板块 Bento 主控制台 / 仪表盘
    ├── OnboardingPermissionPanel.swift # 首次启动权限引导向导（自动清理旧版 TCC 残留）
    └── PermissionDragHUDPanel.swift    # 屏幕底缘物理拖拽授权浮窗
```

### 1.2 核心业务交互闭环

```mermaid
flowchart TD
    Trigger["用户触发入口"] --> Entry{"触发途径"}

    Entry -- "截屏热键 (默认 ⌥A) / 菜单" --> Overlay["全屏非激活选区 (OverlayPanel + SelectionView)"]
    Overlay --> Annotate["可选：轻量标注 (画笔/荧光笔/箭头/直线/矩形框)"]
    Annotate --> CapAction{"主工具条 / 单键操作"}
    CapAction -- "复制 (↵ / C)" --> CopyImg["无损合成标注并写入剪贴板"]
    CapAction -- "保存 (悬停复制 / S / ⌘S)" --> SaveImg["无损合成标注并保存至本地 PNG/JPEG"]
    CapAction -- "提取文字 (O / ⇧O / 悬停二级按钮)" --> OCRMode{"OCR 模式"}
    OCRMode -- "展开浮窗" --> HUDOCR["FloatingHUDPanel -> OCRResultView"]
    OCRMode -- "直接复制" --> SilentOCR["静默 Vision OCR 写剪贴板 + 非激活 Toast 轻提示"]
    CapAction -- "翻译 (T)" --> TransMode{"翻译呈现模式"}
    TransMode -- "屏幕原位覆盖" --> InPlace["原位文本块覆盖渲染 (语种切换/对比/复制/展开)"]
    TransMode -- "独立悬浮窗" --> HUDTrans["FloatingHUDPanel -> TranslateView"]
    CapAction -- "问问 AI (A)" --> HUDAI["FloatingHUDPanel -> AskAIView (视觉多模态)"]

    Entry -- "全局鼠标划词 (100% 只读 AX)" --> Guard["6 层防误触护栏 (拦截图片/按钮/远距旧选区)"]
    Guard --> Capsule["非激活划词胶囊 (QuickSelectionBarView)"]
    Capsule -- "翻译" --> HUDTransText["TranslateView (输入框可零剪贴板一键替换原文)"]
    Capsule -- "复制" --> CopyText["仅点击时写入剪贴板"]
    Capsule -- "问 AI" --> HUDAIText["AskAIView (划选原文嵌入首条 user 消息)"]

    Entry -- "剪贴板热键 (默认 ⌥⌘V) / 菜单栏左键" --> ClipPanel["剪贴板历史浮窗 (ClipboardHistoryPanel)"]
    ClipPanel -- "回车 / ⇧↵ / ⌥↵ / ⇧⌘1~9" --> ClipPaste["写回剪贴板并可选自动粘贴 (⌘V)"]
    ClipPanel -- "右侧预览 / 右键联动" --> ClipLink["一键送入 OCR / 翻译 / 问 AI 浮窗"]

    Entry -- "菜单栏右键 / ⌘," --> Console["主控制台 / 仪表盘 (SettingsView · 7 大板块)"]
```

---

## 2. 设计系统与全局视觉令牌 (Design Tokens)

全部设计令牌与通用组件定义于 `Sources/SnapLite/UI/DesignTokens.swift`，全面采用 **FClash Bento 现代桌面级视觉规范**，所有表面色均通过 `NSColor(name: nil, dynamicProvider:)` 原生自适应 macOS 浅色与深色外观。

### 2.1 品牌色与自适应表面色板 (`SnapTheme`)

| 令牌名 | 浅色模式 (Aqua) | 深色模式 (DarkAqua) | 语义与用途 |
| :--- | :--- | :--- | :--- |
| `accent` | `#1278FF` (`0.07, 0.47, 1.0`) | 同左 | FClash 品牌电光蓝，核心按钮、选中态边框、关键高亮 |
| `aiPurple` | `#8C59FA` (`0.55, 0.35, 0.98`) | 同左 | AI 灵动紫，AI 精翻、结构化提取、多模态问答标识 |
| `successGreen` | `#22C55E` (`0.13, 0.77, 0.45`) | 同左 | 成功提示、连通状态、「替换原文」主按钮 |
| `warningAmber` / `warningOrange` | `#F59E0B` / `(0.98, 0.55, 0.12)` | 同左 | 待授权状态、高内存水位预警、告警提示 |
| `dangerRed` | `(0.95, 0.28, 0.28)` | 同左 | 删除操作、全部清空、超高内存水位告警 |
| `fclashSidebarBg` | `rgb(0.918, 0.925, 0.941)` (`#EBECEF`) | `rgb(0.10, 0.11, 0.13)` | 主控制台左侧导航栏雾面冷灰底色 |
| `fclashSidebarSelectedBg` | `rgb(0.871, 0.886, 0.910)` | `rgb(0.16, 0.18, 0.22)` | 侧边栏激活胶囊底色 |
| `fclashCanvasBg` | `rgb(0.953, 0.961, 0.973)` (`#F3F5F8`) | `rgb(0.08, 0.09, 0.11)` | 右侧主画布与悬浮 HUD 外框冷灰背景 |
| `fclashCardBg` | `#FFFFFF` | `rgb(0.12, 0.13, 0.16)` | Bento 纯白圆角卡片与浮窗内容区底色 |
| `fclashInnerBg` | `rgb(0.949, 0.957, 0.969)` (`#F2F4F7`) | `rgb(0.16, 0.18, 0.22)` | 卡片内部次级容器、输入框、次级按钮底色 |
| `fclashHeroWave` | `rgb(0.878, 0.929, 1.0)` (`#E0EDFF`) | `accent 16%` | Hero 欢迎/总览卡片右侧有机波浪装饰色 |
| `fclashRunningGreenBg` / `Text` | `#6DE684` / `(0.05, 0.32, 0.12)` | 同左 | 标志性亮绿运行状态胶囊（「服务运行中」「使用中」「Vision ANE」） |

### 2.2 核心视觉组件库 (`DesignTokens.swift`)

* **`FClashBentoCard`**: 标准化圆角 Bento 卡片容器（默认 `cornerRadius = 18`, `padding = 16`, `0.8pt` 极细描边 + 轻柔投影，支持 `isSelected` 高亮态）。
* **`FClashSwitch`**: `46 × 25 pt` 现代弹簧胶囊开关，替代原生小型 Checkbox。
* **`KeycapBadge`**: 物理键帽质感徽章（如 `⌥A`、`⌥⌘V`、`↩ Return`），支持 `isHighlighted` 品牌蓝高亮。
* **`FClashScallopShape` & `FClashHeroWaveShape`**: 12 瓣花瓣印章按钮形状（仪表盘一键截屏触发器）与 Hero 卡片右侧双贝塞尔波浪背景。
* **`FClashSparklineView` & `FClashWavyProgressView`**: 平滑面积曲线图与正弦波浪进度条。
* **`StatusIndicatorDot`**: 双层光晕状态指示圆点。
* **`ModernSegmentedControl`**: 蓝底圆角分段选择器。
* **`WindowDragHandleView`**: 原生 `NSView.performDrag(with:)` 拖拽桥接视图。

### 2.3 无直角底影渲染规范

所有无边框浮窗（`FloatingHUDPanel`、`ClipboardHistoryPanel`、`QuickSelectionPanel`、`PermissionDragHUDPanel`、`toastPanel`）均遵循同一零伪影渲染方案：
1. `NSPanel` 样式**禁止**混用 `.borderless` 与 `.resizable`；
2. 面板设置 `isOpaque = false`、`backgroundColor = .clear`、`hasShadow = false`；
3. 内容宿主统一使用 `TransparentHostingView`（重写 `isOpaque = false` 并强制 `layer?.isOpaque = false`、`layer?.backgroundColor = .clear`）；
4. SwiftUI 根视图外围预留纯透明阴影呼吸边距（大浮窗 `12pt`，小胶囊 `8pt`），由内部圆角卡片自行绘制连续圆角阴影。

---

## 3. 窗口层级、多屏锚点与生命周期架构

### 3.1 窗口与面板全景表

| 面板 / 窗口 | 类名 / 基础类型 | Style Mask | Window Level | Collection Behavior | 尺寸与交互特性 |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **全屏截屏画布** | `OverlayPanel: NSPanel` | `[.borderless, .nonactivatingPanel]` | `.screenSaver` | `[.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]` | 零激活防首拍拖拽中断；精准覆盖当前鼠标所在物理屏；内置 `fallbackGlobalKeyMonitor` 在全屏应用持焦时兜底响应 ESC 与单键指令。 |
| **悬浮展开卡片** | `FloatingHUDPanel: NSPanel` | `[.borderless]` | `.floating` | `[.canJoinAllSpaces, .fullScreenAuxiliary, .transient]` | 默认 `544 × 460 pt`（含 `12pt` 阴影边距）；多屏感知 + 四向零遮挡锚点定位；顶部 `60pt`（排除右侧 `96pt` 按钮）支持物理拖拽；点击外部自动关闭，点击图钉锁定常驻。 |
| **划词快捷胶囊** | `QuickSelectionPanel: NSPanel` | `[.borderless, .nonactivatingPanel]` | `.floating` | `[.canJoinAllSpaces, .fullScreenAuxiliary, .transient]` | `canBecomeKey = false`（绝不抢占宿主焦点）；宽 `>= 264pt` × 高 `52pt`（含 `8pt` 阴影边距）；优先停靠选中文字正上方 `6pt`，顶边不足自动翻至正下方。 |
| **剪贴板历史面板** | `ClipboardHistoryPanel: NSPanel` | `[.borderless]` | `.floating` | `[.canJoinAllSpaces, .fullScreenAuxiliary, .transient]` | 紧凑宽 `368pt`（展开预览 `+292pt`）+ `12pt` 阴影边距；高度随条目动态伸缩（最高 `516pt`）；支持光标/居中/菜单栏下方 3 种定位；全键盘流 + IME `hasMarkedText()` 放行。 |
| **静默轻提示胶囊** | `AppDelegate.toastPanel: NSPanel` | `[.borderless, .nonactivatingPanel]` | `.floating` | `[.canJoinAllSpaces, .fullScreenAuxiliary, .transient]` | `ignoresMouseEvents = true`，静默 OCR 直复制后锚定于选区附近淡入展示 `1.55s` 后淡出退场。 |
| **权限引导向导** | `OnboardingPermissionPanel: NSPanel` | `[.titled, .closable, .fullSizeContentView]` | `.floating` | `[.canJoinAllSpaces, .fullScreenAuxiliary]` | `620 × 620 pt`，居中于当前活动屏，`0.8s` 轮询真实权限状态，支持一键重置旧版 TCC 权限与拖拽授权。 |
| **拖拽授权浮窗** | `PermissionDragHUDPanel: NSPanel` | `[.borderless, .nonactivatingPanel]` | `.floating` | `[.canJoinAllSpaces, .fullScreenAuxiliary, .transient]` | `504 × 114 pt`，位于活动屏底缘上方 `32pt` 居中，支持 `.screenRecording` / `.accessibility`，授权生效后 `1.2s` 自动关闭。 |
| **主控制台 / 设置** | `SettingsView` 宿主 `NSWindow` | `[.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]` | `.normal` | 默认 | 默认 `960 × 670 pt`（最小 `900 × 620 pt`），隐藏标题栏，左侧 `196pt` 可折叠侧边栏 + 7 大 Tab；支持 `--settings` 启动参数。 |

### 3.2 后台保活、菜单栏交互与系统唤醒自愈

* **禁用 App Nap（零冷启动延迟）**: `AppDelegate.applicationDidFinishLaunching` 启动即申请 `ProcessInfo.processInfo.beginActivity(options: [.userInteractive, .automaticTerminationDisabled, .suddenTerminationDisabled])`，彻底消除闲置数小时后快捷键首次唤醒卡顿（且不影响系统正常息屏休眠）。
* **启动预热**: 依次安装 `DiagnosticLogger` 未捕获异常处理器 → `CaptureManager.autoResetStalePermissionsIfNeeded()`（检测二进制 SHA-256 变化自动清理失效 TCC 权限）→ 预热 `SelectionCanvasFont.warmup()` 与 `VisionOCRService.warmup()` → 启动 `GlobalSelectionManager` 与 `ClipboardManager`。
* **菜单栏图标 (`NSStatusItem`) 左右键分流**:
  * 默认模式（`clipboardOnLeftClick`）：**左键直接展开/收起剪贴板历史面板**（紧贴图标正下方），**右键 / Ctrl+左键弹出完整功能菜单**（截屏、剪贴板历史、暂停/恢复记录、清除未置顶历史、打开主控制台、剪贴板偏好设置、权限向导、退出简映）。
  * 可选模式（`menuOnLeftClick`）：左键直接弹出精简功能菜单。
* **系统唤醒自愈 (`HotKeyManager`)**: 监听 `didWakeNotification`、`screensDidWakeNotification`、`sessionDidBecomeActiveNotification`、`didChangeScreenParametersNotification` 及 `com.apple.screenIsUnlocked`，延迟 `0.55s` 自动重建全部 Carbon + NSEvent 热键注册并刷新全局划词监听。
* **截屏防误中断保护**: 截屏面板刚打开 `< 0.55s` 或 `SelectionView.isInteracting == true`（拖拽/标注/原位翻译中）时，忽略重复触发热键，防止首次拖拽意外被打断。

---

## 4. 核心 GUI 视图组件规格 (View Specifications)

### 4.1 截屏选区、轻量标注与原位翻译 (`SelectionView` & `AnnotationModel`)

* **智能窗口侦测与吸附**:
  * 异步扫描当前屏幕上的可见窗口列表，鼠标悬停时自动高亮窗口边界并在顶部绘制蓝色胶囊「`单击捕获此窗口`」，支持**单击**或按 **`Space`** 一键选中整窗。
* **9×9 像素放大镜取色器 (Loupe)**:
  * 移动鼠标或拖拽选区边界时实时渲染，仅裁剪解码 `9 × 9 = 81` 像素局部缓冲区（杜绝整屏位图拷贝），显示中心像素 **HEX 色值** 与逻辑坐标，尺寸徽章实时显示物理像素宽高。
  * **字体崩溃免疫 (`SelectionCanvasFont`)**: 所有画布文字绘制均通过预热的静态安全字体缓存（直连磁盘 `Menlo-Bold`/`Menlo-Regular` → `monospacedDigitSystemFont` → `systemFont` → `labelFont` + 非空指针与有限字号校验），彻底根治 macOS 27.x 动态字体丢失引发的 CoreText `SIGABRT`。
* **选区主操作条 (Action Toolbar)**:
  位于选区右下角外侧（四向自适应防屏幕溢出，全屏选区自动停靠底边内侧），排列顺序：
  1. `[ 📄 复制 ]`: 点击或按 `↵` / `C` 无损合成标注（若有）并写入剪贴板；**鼠标悬停 `0.14s` 后自动滑出二级下拉按钮「保存」**（与「提取文字」悬停互斥，键盘按 `S` / `⌘S` 亦可一键触发），弹出原生 `NSSavePanel`（自动记忆上次保存目录，默认桌面）将带标注的高清截图导出为本地 PNG / JPEG 文件。
  2. `[ ✏️ 标注 (D) ]`: 展开/收起二级轻量标注工具栏（默认激活圆角矩形框选工具）。
  3. `[ 🔍 提取文字 ]`: 点击或按 `O` 执行 `AIConfig.shared.ocrDefaultAction` 默认动作；**鼠标悬停 `0.14s` 后自动滑出互补二级下拉按钮**（默认展开浮窗时滑出「提取并复制文本」，默认直接复制时滑出「提取并展开浮窗」），键盘按 `⇧O` 亦可一键触发互补动作，无需在主栏增加额外按钮。
  4. `[ 💬 翻译 (T) ]`: 按 `AIConfig.shared.translationStyle` 进入屏幕原位覆盖翻译或独立浮窗翻译。
  5. 分隔线
  6. `[ ✕ 取消 (Esc) ]`: 退出截屏（亦支持右键取消）。
  7. `[ ✨ 问问 AI (A) ]`: 紫色高亮按钮，将当前选区（含标注圈注）直接送入 `AskAIView`。
* **二级轻量标注工具栏 (`AnnotationModel.swift`)**:
  * **5 种高频工具**: 默认选中圆角矩形框 (`5`)，同时支持自由画笔 (`1`, 二次贝塞尔平滑曲线)、荧光笔划线 (`2`, 36% 透明粗笔触)、实心锐利箭头 (`3`)、直线 (`4`)；按住 `Shift` 时矩形约束为正方形、直线/箭头吸附 45° 倍数方向。
  * **5 高对比色圆点**: 标记红、活力橙、品牌蓝、翡翠绿、高亮黄。
  * **3 档线宽**: 细 (`2.4pt`)、中 (`4.0pt`)、粗 (`6.5pt`)。
  * **历史控制**: 撤销上一笔 (`⌘Z`)、清空全部标注。
  * **导出合成**: 调用 `AnnotationRenderer.composeAnnotatedImage` 在 Retina 原生像素分辨率下无损绘制，所见即所得。
* **屏幕原位翻译覆盖层 (`InPlaceTranslateOverlayView`) 与原位工具条**:
  * 根据原文块边界自适应字号、防多行重叠碰撞、居中无裁切覆盖渲染。
  * 原位工具条排列：`[ 🌐 译为: 简体中文 ▾ ]` | `[ 📄 复制全部 ]` | `[ 👁 对比原文 / 显示译文 ]` | `[ ⤢ 展开窗口 ]` | `[ ✕ 关闭 ]`。

### 4.2 悬浮展开卡片容器 (`FloatingHUDPanel`)

* **尺寸与边距**: 默认外框 `544 × 460 pt`，含外围 `12pt` 透明阴影呼吸边距，可视卡片宽 `520pt`、圆角 `18pt`；`TransparentHostingView.sizingOptions = []` 禁止 SwiftUI 隐式改写窗口几何位置。
* **多屏感知与四向零遮挡锚点算法 (`computeAnchoredFrame`)**:
  * 通过 `resolveTargetScreen(for:)` 先按锚点中心/最大交集面积锁定物理显示器，副屏操作绝不飞回主屏。
  * 计入 `12pt` 阴影边距，使可视卡片与选区/文字边缘保持 `10pt` 舒适间距：
    * `.besideSelection`（截屏展开）：按 **右 → 左 → 下 → 上** 顺序选择零越界零遮挡方位。
    * `.nearTextSelection`（划词展开）：按 **下 → 上 → 右 → 左** 顺序排布，确保绝不遮挡当前行原文。
    * 超大/满屏选区兜底：选取可视卡片与锚点重叠面积最小、次选距离最近的候选位置。
* **物理拖拽与防误关**:
  * 重写 `sendEvent`，窗口顶部 `60pt`（扣除 `12pt` 阴影即卡片顶栏 `48pt`）且 `x < frame.width - 96` 区域支持原生物理拖拽，自动避让右上角图钉与关闭按钮。
  * 全局 + 局部鼠标监听仅在 `!HUDState.shared.isPinned && !frame.contains(mouseLocation)` 时关闭，内部任意点击绝不误关。

### 4.3 离线 OCR 提取视图与静默直复制 (`OCRResultView`)

* **双提取模式 (`OCRDefaultAction`)**:
  * **展开浮窗模式 (`expandWindow`，默认)**: 打开 `FloatingHUDPanel` 承载 `OCRResultView`，顶栏显示「离线文字识别」+ 亮绿 `Vision ANE` 胶囊 + 字符计数 + 图钉 + 关闭；中部为可编辑纯白 Bento `TextEditor`（经 `VisionOCRService.mergeText` 几何排版重构）；底栏提供 `[ 📄 复制全部 ]`、`[ ➗ 复制单行 ]`、`[ ✨ AI 结构化提取 ]`（无 Key 时优雅降级保持本地结果）。
  * **直接提取并复制模式 (`copyDirectly`)**: 跳过大浮窗，由 `AppDelegate.performSilentOCRAndCopy` 调用离线 Vision OCR 合并文本后直接写入剪贴板，并在原选区附近弹出非激活轻提示胶囊（「已提取并复制文本（共 N 字）」）。

### 4.4 双模翻译视图与输入框零剪贴板替换 (`TranslateView` & `InputTextReplacer`)

* **顶部语言胶囊**: 源语言菜单（自动检测 / 英语 / 中文 / 日语 / 韩语 / 法语 / 德语 / 俄语）+ 一键互换按钮 `⇄` + 目标语言菜单（默认 `中文（简体）`，支持英/日/韩/繁中/法/德/西/俄）。
* **双栏对比与朗读**: 支持单栏可编辑译文与上下「原文 vs 译文」对照模式平滑切换；集成 `SpeechService`（`AVSpeechSynthesizer`）按目标语种本地语音朗读。
* **输入框零剪贴板译文替换（专属增强）**:
  * 当划词来源为可编辑输入框（`sourceContext?.isEditable == true`）时：
    * 底栏最左侧出现翡翠绿主按钮 **`[ ↻ 替换原文 ]`**，点击后未锁图钉时先暂藏浮窗交还焦点，通过 `InputTextReplacer.replace` 三级零剪贴板策略精准覆盖原输入框选区（保留首尾空格、多行换行自动转 `Shift+Return` 防止聊天框误发送）。
    * 若输入框原文为中文且在默认「中文（简体）」目标下被原样保留，底部自动浮现引导胶囊：「`检测到输入框中文原文` → **`译为英语 →`**」，方便用户一键中译英并回写替换。
* **底部控制栏**: `[ ↻ 替换原文 ]`（仅可编辑输入框） | `[ 📄 复制 / 复制译文 ]` | `[ ⇄ 对比原文 / 单栏译文 ]` | `[ 🔊 朗读 / 停止 ]` | `[ ✨ AI 精翻 / AI 深度精翻 ]`。

### 4.5 多模态与全局划词 AI 提问视图 (`AskAIView`)

* **双模式顶栏**:
  * 截图模式：显示 `38 × 28 pt` 截图缩略图 +「多模态视觉提问」+ 像素尺寸 + 激活服务商绿色胶囊。
  * 划词模式：紫色火花图标 +「全局划词 AI 提问」+「已选中 N 字符：预览…」+ 激活服务商绿色胶囊。
* **可自定义快捷常用语胶囊流**:
  * 动态读取 `AIConfig.shared.imageQuickPrompts`（截图模式）或 `textQuickPrompts`（划词模式），胶囊流末尾附带 `slider.horizontal.3` 图标按钮一键直达「模型服务」设置页自定义编辑。
* **跨平台单 `system` 消息上下文协议**:
  * 划词文本模式仅发送 1 条 `role="system"` 指令，将划选原文直接随首条 `user` 消息正文发送（杜绝 AWS Bedrock / Claude / Gemini / OpenAI 兼容网关静默丢弃第二条 `system` 消息导致 AI 看不见划词内容的缺陷），并天然支持后续多轮追问。
* **原生连续对话流与 `MarkdownRichTextView`**:
  * 用户气泡右侧蓝底对齐，AI 回复为单一连贯纯白 Bento 卡片（带「复制回答」按钮）。
  * `MarkdownRichTextView` 支持 `H1~H4` 标题、品牌蓝圆点无序列表、有序列表、左侧竖条引用块、行内粗体/代码，以及深色圆角代码块（带语言标签与独立「复制代码」按钮）。

### 4.6 全局划词胶囊条与 6 层防误触机制 (`QuickSelectionManager`)

* **胶囊外观 (`QuickSelectionBarView`)**: 悬浮纯白圆角胶囊（高度 `36pt` + `8pt` 阴影边距），按钮：`[ 💬 翻译 ]` | `[ 📄 复制 ]`（仅用户点击时写剪贴板，弹簧切换为 `✓ 已复制`）| `[ ✨ 问 AI ]` | `[ ✕ ]`；未授辅助功能权限时弹出橙色描边引导胶囊「`划词需辅助功能权限 · 去授权`」。
* **6 层网页图片/按钮防误触护栏（根治相册快速双击翻页误弹窗）**:
  1. **连点取消与手势门限**: 新 `mouseDown` 立刻取消挂起中的延迟检测；拖拽位移阈值 `> 8.0pt`；多击仅允许 `clickCount == 2 || 3`（4 连击及以上一律忽略），且受 `isQuickSelectionMultiClickEnabled` 开关控制；多击延迟 `0.11s` 便于连续翻图自动取消。
  2. **双向 AX Hit-Test 角色拦截**: 在 `mouseDown` 和 `mouseUp` 分别对光标坐标执行 `AXUIElementCopyElementAtPosition`，命中 `hardNonTextRoles`（`AXImage`、`AXButton`、`AXSlider`、`AXScrollBar`、`AXToolbar` 等 24 类非文本控件）时直接拦截。
  3. **不可见占位符清洗与容器高度校验**: 剔除 `U+FFFC`（Chromium 选中 `<img>` 产生的对象替换符）、`U+FFFD`、零宽字符及控制字符；多击模式拒绝含 `U+FFFC`、无有效字母/数字/汉字的文本，以及双击却高度 `> 180pt` 且字数 `< 40` 的图片大容器选区。
  4. **点击前旧选区快照**: 在 `clickCount <= 1` 时记录 `preClickSelectionText`，防止点击非文本区时复读页面他处残留旧选区。
  5. **双路径真实选区坐标校验**: `InputTextReplacer.resolveSelectedTextScreenBounds` 同时支持原生 `kAXBoundsForRangeParameterizedAttribute` 与浏览器/Electron `AXSelectedTextMarkerRange` + `AXBoundsForTextMarkerRange`（向上回溯 4 层）；返回 `.farFromMouse` 时坚决中止，绝不降级回 `mouseRect`。
  6. **无坐标严格兜底**: 当宿主返回 `.unavailable` 时，多击模式要求选区内容与 `preClickSelectionText` 不同，且命中 `explicitTextRoles` 或当前系统光标为 `I-Beam` 文本光标。

### 4.7 原生剪贴板历史浮窗 (`ClipboardHistoryPanel` & `ClipboardHistoryView`)

* **整体布局（对标 Maccy 2.x 并融合简映多模态能力）**:
  * **左侧主面板 (`368pt`)**:
    1. **顶栏搜索与预览开关**: 原生零焦点环自动聚焦 `NSTextField`（支持中文 IME 组字态不拦截方向键/回车）+ 右侧 `sidebar.right` 按钮（`Tab` 键切换右侧预览区）。
    2. **高密度历史列表**: 置顶条目分组常驻顶部（带 `pin.fill` 图标与分隔线）；支持文本（显示来源 App 图标 + 中段省略单行预览）、图片（`40 × 30` 缩略图 + 尺寸 + `可搜文字` 离线 OCR 标记）、文件 URL；前 9 条右侧展示 `⇧⌘1 ~ ⇧⌘9` 快捷序号；右键菜单提供粘贴、纯文本粘贴、仅写入剪贴板、OCR/翻译/问 AI、置顶、删除。
    3. **底部极简功能区**: `截屏 / OCR / 翻译`、`暂停/恢复记录剪贴板`、`全部清除（保留置顶）(⌥⇧⌘⌫)`、`剪贴板偏好设置 (⌘,)`。
  * **右侧可折叠预览与联动区 (`292pt`)**:
    * 顶部展示类型/字数/尺寸/来源应用与相对时间；中部展示可选择全文、高清原图 + 离线 OCR 索引文本或完整文件路径列表；底部按钮组支持一键「粘贴/复制」「提取文字」「纯文本」「翻译」「问 AI」「置顶/取消置顶」「删除」。
* **全键盘流指令表**:
  * `↑` / `↓`: 上下切换条目 | `↵`: 粘贴（或复制） | `⇧↵`: 去格式纯文本粘贴 | `⌥↵`: 仅写入剪贴板 | `⇧⌘1~9` / `⌘1~9`: 直达前 9 条 | `Tab`: 展开/折叠右侧预览 | `⌥P`: 置顶/取消置顶 | `⌥⌫`: 删除选中条目 | `⌥⇧⌘⌫`: 清除全部未置顶历史 | `⌘,`: 打开剪贴板设置 | `ESC`: 关闭面板。
* **后台离线图片搜字**: 复制图片后由后台 `.utility` 任务静默调用 `VisionOCRService` 建立最多 2000 字 `ocrText` 索引，支持空格分词模糊检索历史截图文字。

### 4.8 主控制台与偏好设置中心 (`SettingsView` · 7 大板块)

主窗口采用左导航（`196pt`，可折叠）+ 右画布 Bento 架构，顶栏常驻当前页标题、「`立即截屏 (⌥A)`」胶囊按钮及权限健康圆点，共 **7 大板块**（`SettingsTab`）：

1. **仪表盘 (`dashboard` · 工作台总览)**:
   * 行 1：核心工作台 Hero 卡片（运行状态胶囊、热键监听状态、当前 AI 协同模型与翻译策略摘要、右侧 12 瓣花瓣一键截屏按钮）+ 核心交互开关卡（屏幕原位覆盖 / 独立悬浮窗口切换 + 全局划词快捷条总开关）。
   * 行 2：AI 服务商快捷切换矩阵（双列 6 卡，一键切换当前激活服务商）+ 系统权限与引擎状态诊断卡（屏幕录制、辅助功能、Vision ANE 状态，内置「清理旧版权限」与一键自检）。
   * 行 3：全宽快捷键与截屏单键指令 6 宫格速查卡。
2. **模型服务 (`models` · 云端 AI 服务商)**:
   * **多服务商卡片矩阵**: 内置 5 大预设（`小米 MIMO` 默认、`智谱清言`、`DeepSeek`、`OpenAI`、`火山方舟 豆包`）+ 无限扩展「自定义 / 反代」卡片；每个服务商独立存储 `apiKey` / `baseURL` / `model` 互不覆盖；提供「设为当前使用中」、API Key 安全倒计时明文切换、一键粘贴、常用模型胶囊切换、实时连通性与毫秒延迟测试。
   * **「问 AI」快捷常用语自定义管理卡片**: 切换「划词文本常用语」与「截图视觉常用语」两套列表，支持内联编辑标题与提示词、上下排序、删除、新增及一键恢复默认。
3. **划词配置 (`preferences` · 翻译与划词配置)**:
   * 截屏翻译默认呈现方式（屏幕原位覆盖 / 独立悬浮窗）。
   * **提取文字 (OCR) 默认行为**: 选择「提取并展开浮窗」或「直接提取并复制文本」，附悬停/ `⇧O` 互补提示。
   * 全局划词总开关 + **允许双击 / 三击选词触发**子开关（默认开启，内置防误触护栏）。
   * 划词过滤黑名单：支持从「应用程序」文件夹或当前运行应用中一键添加/移除排除应用。
4. **剪贴板 (`clipboard` · 剪贴板历史管理)**:
   * 总开关 + 「立即呼出面板」+ 剪贴板全局热键录制与预设（默认 `⌥⌘V`，可选 `⇧⌘V` / `⇧⌘C` / `⌥V`）。
   * 交互习惯：自动粘贴 (`⌘V`) 开关、默认展开右侧预览区、3 种弹出位置（跟随光标附近 / 当前屏幕居中 / 菜单栏图标下方）、菜单栏左键点击行为（左键剪贴板·右键菜单 / 左键精简菜单）。
   * **实时内存监控与自动清理**:
     * 双实时监测仪表：**简映实时物理内存**（Mach `task_vm_info.phys_footprint`，与活动监视器一致）与 **剪贴板历史占用**（磁盘 Blob + 文本字节），附带**峰值水位进度条**与最近自动清理时间戳通知。
     * **最大占用阈值自动清理**: 默认开启、默认上限 `2 GB`，提供 `256 MB` / `512 MB` / `1 GB` / `2 GB` 快捷按钮及 `32 MB ~ 32 GB` 自定义输入（支持 `MB` / `GB` 切换）；超限时同步清空全部内存缩略图缓存并淘汰未置顶旧历史。
     * **退出「简映」时自动清理剪贴板**: 默认开启，附「退出清理时保留已置顶条目」子开关，退出前同步删除磁盘 Blob 与缩略图缓存。
     * 历史最大保留条数（`50` / `100` / `200` / `500`）、记录图片开关、本地离线搜索截图文字开关，以及「清除未置顶历史」「全部清空（含置顶）」按钮（均同步清空全部缩略图缓存）。
   * 隐私保护：自动忽略密码与敏感内容开关（内置 8 种敏感剪贴板类型与 11 款密码管理器 Bundle ID）+ 自定义忽略应用名单。
5. **离线引擎 (`offlineModels` · 本地神经引擎)**:
   * 「一键检查与自愈修复」总控卡片 + Apple Vision ANE 引擎卡 + `LocalTranslationBridge` 免 Key 在线翻译通道卡（含跳转翻译与划词配置入口）+ Apple NaturalLanguage 语种分析卡。
6. **快捷指令 (`shortcuts` · 快捷键设置)**:
   * 截屏热键（默认 `⌥A`，含 `⌥S` / `⌥D` / `⌘⇧A` / `⌃⌥A` 预设）与剪贴板热键双槽位录制器（自动检测双槽位冲突）+ 截屏单键指令速查卡 + 剪贴板键盘指令速查卡。
7. **工具与权限 (`about` · 系统工具与权限)**:
   * 旧版本权限残留一键自动修复 + 屏幕录制与辅助功能双权限卡（左侧蓝色图标支持直接拖拽至系统设置列表 + 清理旧记录并重授 + 刷新状态）+ 打开完整权限向导。
   * **本地错误诊断日志卡片**: 默认严格关闭，明确标注「**开启后可以向开发者提供错误日志信息**」，展示当前日志状态与磁盘占用；开启或存在历史日志时显示「打开日志目录」「查看系统崩溃报告」「清空日志」操作按钮。

### 4.9 权限引导与拖拽授权面板 (`OnboardingPermissionPanel` & `PermissionDragHUDPanel`)

* 首次启动或任一核心权限未真实生效时自动居中弹出 `OnboardingPermissionPanel`；提供一键「重置旧版残留权限」、跳转系统设置、呼出屏幕底缘随动 `PermissionDragHUDPanel`，图标均实现 `.onDrag { NSItemProvider(object: Bundle.main.bundleURL as NSURL) }` 物理拖拽授权。

---

## 5. 底层后端与服务接口契约 (Engine & Data APIs)

扩展或重构界面时，请直接复用以下现成底层服务，**禁止重复造轮子**：

### 5.1 本地离线 OCR 与几何排版服务 (`VisionOCRService`)
```swift
// 开机预热 Apple Neural Engine
VisionOCRService.warmup()

// 识别 CGImage（严格保持 .accurate 中文精度，按 Default ANE → GPU → CPU 自动容错，自动 sRGB 标准化，串行队列防 ANE 争抢）
let blocks: [OCRBlock] = try await VisionOCRService.recognize(cgImage: cgImage)

// < 0.05ms 纯几何智能排版（同行碎片合并 + 宽栏间距保留 + 折行自然段自动拼接）
let fullText: String = VisionOCRService.mergeText(from: blocks)

// 引擎自检与自愈诊断
let (ok, message) = await VisionOCRService.testAndRepairEngine()
```

### 5.2 免 Key 与云端双模翻译引擎 (`LocalTranslationBridge`)
```swift
// 1. 免 API Key 单段翻译（Google 优先，MyMemory 备选，内置中英混杂中文保留策略）
let result: String = try await LocalTranslationBridge.translateFree(text: "Hello", targetLang: "中文（简体）")

// 2. 免 API Key 多文本块并发原位翻译
let translatedBlocks: [TranslatedBlock] = try await LocalTranslationBridge.translateBlocksFree(blocks: blocks, targetLang: "中文（简体）")

// 3. 云端大模型逐行编号空间对齐翻译
let aiBlocks: [TranslatedBlock] = try await LocalTranslationBridge.translateWithAI(blocks: blocks, targetLang: "中文（简体）")
```

### 5.3 大模型、常用语与交互配置中心 (`AIConfig` / `OpenAIClient` / `ImageEncoder`)
```swift
let config = AIConfig.shared
let isConfigured: Bool = config.isConfigured                    // 当前激活服务商是否已填有效 API Key
let activeModel: String = config.activeModel                    // 当前激活模型名
let activePreset: AIConfig.Preset? = config.activePreset        // 当前激活服务商元数据

config.activateProvider(id: "deepseek")                         // 切换当前「使用中」服务商
config.updateSettings(for: "mimo", apiKey: "sk-...", baseURL: nil, model: "mimo-v2.6-flash")
_ = config.saveCustomPreset(name: "私有节点", baseURL: "https://...", model: "...", apiKey: "...")

// 交互偏好与自定义快捷常用语
let style: TranslationPresentationStyle = config.translationStyle  // .inPlace | .hudWindow
let ocrMode: OCRDefaultAction = config.ocrDefaultAction            // .expandWindow | .copyDirectly
let multiClickOn: Bool = config.isQuickSelectionMultiClickEnabled
config.addQuickPrompt(forImage: false, title: "🌐 解释", prompt: "...")

// 图像无临时文件硬件压缩 + OpenAI 兼容流式对话
let dataURL = ImageEncoder.encodeToBase64URL(image: cgImage, maxDimension: 1536, quality: 0.8)
let reply = try await OpenAIClient.shared.streamChat(messages: apiMessages) { token in /* 流式回调 */ }
```

### 5.4 屏幕捕获、权限治理与标注合成 (`CaptureManager` / `AccessibilityManager` / `AnnotationRenderer`)
```swift
// 二进制 SHA-256 指纹变化时自动 tccutil reset 清理旧签名残留权限
CaptureManager.autoResetStalePermissionsIfNeeded()

// 真实权限双重校验（防 TCC 缓存假阳性 + 进程级已验缓存防冷启动耗时）
let hasScreen: Bool = CaptureManager.hasScreenCaptureAccess()
let hasAX: Bool = AccessibilityManager.isAccessibilityTrusted()

// 屏幕捕获、Retina 像素裁剪、带标注无损合成、写入剪贴板与本地 PNG/JPEG 导出
let screenImg = CaptureManager.captureScreen(targetScreen)
let cropped = CaptureManager.crop(image: screenImg, selectionInPoints: rect, screenHeight: h, scale: scale)
let annotated = AnnotationRenderer.composeAnnotatedImage(baseImage: cropped, selectionSizeInPoints: rect.size, annotations: items)
CaptureManager.copyToPasteboard(image: annotated)
try CaptureManager.saveImage(annotated, to: targetURL)
```

### 5.5 零剪贴板输入框替换与选区坐标解析 (`InputTextReplacer`)
```swift
// 1. 解析可编辑目标控件（支持原生输入框与 WebKit/Chromium AXEditableAncestor）
let (editableEl, isEditable) = InputTextReplacer.resolveEditableElement(from: rawElement)

// 2. 解析选中文本在 AppKit 屏幕坐标下的真实矩形（兼容原生 AXBoundsForRange 与浏览器 TextMarkerRange）
let boundsResult: SelectedTextBoundsResult = InputTextReplacer.resolveSelectedTextScreenBounds(
    from: selectionElement, range: selectedRange, nearMouseRect: mouseRect, maxDistance: 52
) // .matched(CGRect) | .farFromMouse(CGRect) | .unavailable

// 3. 三级零剪贴板替换（AXSelectedText -> AXValue UTF-16 -> CGEvent Unicode 0xFFFF + Shift+Return）
let replaceResult: InputReplaceResult = await InputTextReplacer.replace(context: ctx, with: translatedText)
```

### 5.6 双槽位热键管理器 (`HotKeyManager`)
```swift
HotKeyManager.shared.register { AppDelegate.shared?.startCapture() }
HotKeyManager.shared.registerClipboardHotKey { AppDelegate.shared?.toggleClipboardHistoryFromHotKey() }
let conflict = HotKeyManager.shared.conflictsWithOtherSlot(keyCode: code, modifiers: mods, excluding: .capture)
```

### 5.7 剪贴板历史与实时内存守护 (`ClipboardManager` / `ClipboardStore` / `ClipboardConfig`)
```swift
ClipboardManager.shared.startMonitoring()                  // 0.35s 只读轮询 changeCount + 2.1s 内存巡检
ClipboardManager.shared.refreshMemoryMetrics(triggerAutoClear: true)
ClipboardManager.shared.clearUnpinnedHistory()             // 同步清空全部缩略图缓存，保留置顶条目
ClipboardManager.shared.clearAllHistoryIncludingPinned()   // 彻底清空含置顶 + 全部缩略图缓存
ClipboardManager.shared.performQuitCleanupIfNeeded()       // 退出时同步落盘与回收磁盘文件
let matched = ClipboardManager.shared.filteredItems(query: "关键词 截图")
let physBytes = ClipboardStore.currentProcessMemoryBytes() // Mach TASK_VM_INFO phys_footprint
```

### 5.8 轻量本地错误诊断日志 (`DiagnosticLogger`)
```swift
// 默认严格关闭（SnapLite_DiagnosticLoggingEnabled_v1 = false），关闭状态下零磁盘写入
DiagnosticLogger.shared.installUncaughtExceptionHandler()  // 捕获未处理 NSException 同步写堆栈
DiagnosticLogger.shared.log("Captured screen", category: "Capture")
DiagnosticLogger.shared.logError("Failed", category: "OCR")
// 日志路径：~/Library/Logs/SnapLite/diagnostic.log（512 KB 自动轮转至 diagnostic.prev.log，总量 <= 1 MB）
```

---

## 6. 界面演进与工程避坑红线 (Hard Rules)

在为 **简映** 开发任何新界面或新能力时，**必须严格遵守以下 8 条硬红线**：

1. **剪贴板纯洁性原则 (Iron Rule)**:
   * 全程**严禁**在未经用户明确点击「复制 / 粘贴 / 提取并复制文本」按钮或快捷键的情况下写入或篡改 `NSPasteboard`。
   * 全局划词、翻译加载、输入框「替换原文」、剪贴板历史轮询监听均必须保持 **100% 零剪贴板污染**（`ClipboardManager` 仅在用户主动选中历史条目粘贴/复制时才写回并立刻同步 `lastChangeCount`）。

2. **浮窗关闭、事件透传与无直角底影规范**:
   * `FloatingHUDPanel` 与 `ClipboardHistoryPanel` 的外部点击关闭逻辑仅对 `!frame.contains(mouseLocation)` 生效，内部按钮、输入框、菜单点击绝不可误关闭浮窗；`FloatingHUDPanel` 顶部 `60pt` 拖拽区必须排除右侧 `96pt` 图钉与关闭按钮。
   * 无边框圆角浮窗严禁组合 `.borderless` + `.resizable`，必须采用 `TransparentHostingView` + `hasShadow = false` + 内部卡片圆角阴影与呼吸边距。

3. **零 API Key 解耦原则 (Zero API Key Dependency)**:
   * 截屏、标注、Vision ANE 离线 OCR、静默直复制、免配置原位/浮窗翻译、划词翻译、输入框替换、剪贴板历史与本地截图 OCR 搜字，**必须在未配置任何 API Key 时 100% 极速、无阻断运行**。云端大模型仅作为「问 AI / AI 深度精翻 / AI 结构化提取」的增强项。

4. **翻译语言智能保留原则**:
   * 目标语言默认严格为 `中文（简体）`。在中英混杂内容下，**必须保留原有中文不变，仅翻译外文**；只有当用户显式切换目标语言（如点击「译为英语」或顶栏切换）时才反向翻译中文。

5. **Swift 6 命令行编译与打包兼容性**:
   * 工程通过 `./build_release.sh` 使用 `swiftc -Osize -wmo -target arm64-apple-macos14.0` 纯原生独立编译打包，**不依赖 Xcode 工程或第三方包**。
   * 所有视图模型统一采用 `@MainActor final class ...: ObservableObject` + SwiftUI `@StateObject` / `@ObservedObject`，禁止在独立 Struct 中引入未经验证的 `@Observable` 宏。每次改动必须经 `./build_release.sh` 编译通过且保持 0 错误、0 警告。

6. **CoreText 本地磁盘字体安全原则（根治 macOS 27.x 截屏闪退）**:
   * 在 `SelectionView` 等底层 AppKit / CoreGraphics 绘制路径中，**严禁调用 `NSFont.monospacedSystemFont`**（其在 macOS 27.x 上无本地 `kCTFontURLAttribute`，休眠唤醒长时间运行后经 `fontd` XPC 解析异常易导致 `TAttributes::ApplyFont` 往字典插入 `nil` 触发 `SIGABRT`）。
   * 必须统一使用已预热的 `SelectionCanvasFont`（直连磁盘 `Menlo` / `monospacedDigitSystemFont` / `systemFont` + 非空指针防御校验）。

7. **跨平台 AI 接口单 `system` 消息原则**:
   * 调用 `OpenAIClient.streamChat` 时，消息数组中**最多只允许出现 1 条且位于首位的 `role="system"` 消息**。划词原文上下文、截图多模态内容必须随首条 `user` 消息发送，确保 AWS Bedrock、Claude、Gemini 及各类 OpenAI 兼容网关 100% 正常读取上下文。

8. **本地错误诊断日志隐私与默认关闭原则**:
   * `DiagnosticLogger` 必须保持**默认关闭**（未开启时零磁盘写入），并在设置界面明确注明「**开启后可以向开发者提供错误日志信息**」。
   * 日志文件严格限流（`512 KB` 自动轮转，总磁盘占用 `<= 1 MB`），且**严禁记录任何用户剪贴板内容、OCR 识别文本、翻译文本、划词原文或 API Key**。

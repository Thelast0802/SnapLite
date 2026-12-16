<div align="center">
  <img src="Resources/AppIcon.png" alt="简映 SnapLite Icon" width="112" height="112" />
  <h1>简映 · SnapLite</h1>
  <p><strong>2.7 MB 原生纯粹 · 零第三方依赖的 macOS 极速效率中枢</strong></p>
  <p>集 <strong>截屏标注</strong> · <strong>Apple Vision 离线 OCR</strong> · <strong>原位/输入框替换翻译</strong> · <strong>全局划词</strong> · <strong>多模态问 AI</strong> · <strong>可搜截图的剪贴板历史</strong> 于一体</p>

  <p>
    <img src="https://img.shields.io/badge/macOS-14.0%2B%20Apple%20Silicon-007AFF?style=flat-square&logo=apple&logoColor=white" alt="macOS 14.0+ Apple Silicon" />
    <img src="https://img.shields.io/badge/Swift-6%20Native-F05138?style=flat-square&logo=swift&logoColor=white" alt="Swift 6 Native" />
    <img src="https://img.shields.io/badge/App%20Size-~2.7%20MB-10B981?style=flat-square" alt="App Size ~2.7 MB" />
    <img src="https://img.shields.io/badge/Dependencies-Zero-6366F1?style=flat-square" alt="Zero Dependencies" />
    <img src="https://img.shields.io/badge/License-MIT-22C55E?style=flat-square" alt="MIT License" />
  </p>
</div>

---

## ✨ 为什么打造「简映」？

如果你只是想要顺手的 **截屏、OCR 提取文字、原位翻译、划词查词、截图标注问 AI 与剪贴板历史**，没必要在 Mac 后台常驻一个动辄 1 GB+、内嵌整套 Chromium 渲染内核的 Electron 客户端。

**简映（SnapLite）** 完全使用 **Swift 6 + SwiftUI + AppKit + Apple Vision ANE** 原生构建，**零第三方包依赖**，编译后的完整 `.app` 仅约 **2.7 MB**（安装包约 **1.7 MB**），在 Apple 芯片上后台静默 GPU 占用 **0%**、整机 CPU **< 0.3%**、冷启常驻内存仅约 **42 MB**，且所有基础效率能力 **无需配置任何 API Key 即可开箱即用**。

| 核心指标 | 简映 (SnapLite) 原生版 | 传统 Electron 桌面 AI 客户端 |
| :--- | :--- | :--- |
| **底层技术栈** | 纯原生 Swift 6 / AppKit / SwiftUI / Vision ANE | Electron + Chromium 多进程渲染 |
| **安装包体积** | **~1.7 MB**（`.pkg` / `.zip`） | 通常 300–500 MB+ |
| **安装后磁盘占用** | **~2.7 MB** | 通常 1 GB+ |
| **后台静默 GPU** | **0%** | 常驻渲染进程持续占用 |
| **核心能力免 Key** | 截屏 / 标注 / 离线 OCR / 免 Key 翻译 / 剪贴板历史 100% 开箱即用 | 依赖账号登录或云端服务 |
| **剪贴板纯洁性** | 全局划词、翻译与输入框替换 **100% 零剪贴板污染** | 部分工具依赖模拟 `⌘C`/`⌘V` 覆盖剪贴板 |

---

## 📸 核心功能一览

### 1. Bento 现代主控制台与工作台总览
原生自适应 macOS 浅色 / 深色外观，一屏掌控运行状态、12 瓣花瓣一键截屏触发器、翻译呈现模式、全局划词开关、多 AI 服务商快捷切换，以及屏幕录制 / 辅助功能 / Vision ANE 硬件引擎实时自检。

<p align="center">
  <img src="docs/images/dashboard.png" alt="简映主控制台与工作台总览" width="92%" />
</p>

### 2. 屏幕原位混合翻译 & 一键原文对照
按下 `⌥A` 框选任意区域后点击翻译（或按 `T`），支持 **屏幕原位直接覆盖** 与 **独立悬浮窗** 双模式：
- **中英混杂智能保留**：默认译为简体中文时自动保留原有中文标题与段落不变，只精准翻译外文，版式不乱。
- **原位极速操控**：底栏支持即时切换目标语种、`复制全部`、`对比原文 / 显示译文` 一键切换与 `展开窗口`。

<p align="center">
  <img src="docs/images/inplace-translate.png" alt="屏幕原位混合翻译" width="92%" />
</p>

### 3. Apple Vision ANE 离线 OCR & 悬停直复制
基于 Apple Neural Engine 硬件直驱与 `.accurate` 高精度多计算设备容错（Default ANE → Apple GPU → CPU，绝不降级至不支持中文的 `.fast` 模式），**100% 本地离线识别、隐私不上传**，内置 `< 0.05ms` 纯几何智能段落排版重构：
- 支持在设置中选择默认行为（`提取并展开浮窗` 或 `直接提取并复制文本`）。
- 鼠标悬停在 `提取文字` 按钮 `0.14s` 自动滑出互补二级按钮（亦支持快捷键 `O` / `⇧O`），静默提取后在选区旁轻提示退场，不打断思路。

<p align="center">
  <img src="docs/images/hover-ocr.png" alt="Apple Vision 离线 OCR 与悬停快捷复制" width="92%" />
</p>

### 4. 轻量截图标注 & 多模态代码问 AI
选区工具栏内置 5 种高频标注工具（默认矩形框 `5`，支持自由画笔 `1`、荧光笔 `2`、实心箭头 `3`、直线 `4`，按住 `Shift` 吸附正方与 45° 方向），在 Retina 原生分辨率下无损合成：
- 悬停 `复制` 按钮 `0.14s` 自动滑出二级 `保存` 按钮（亦支持快捷键 `S` / `⌘S`），可将带标注的高清截图直接保存为本地 PNG / JPEG 文件并自动记忆上次目录。
- 带着红框与箭头圈注直接点击 **`问问 AI`**（或按 `A`），自动硬件压缩编码并通过 SSE 流式输出多模态分析与 Markdown 代码高亮回复（支持一键复制代码块与自定义快捷常用语）。
- 内置 **小米 MIMO / 智谱清言 / DeepSeek / OpenAI / 火山方舟豆包** 及无限扩展 **自定义 / OpenAI 兼容反代**，各服务商独立隔离存储参数。

<p align="center">
  <img src="docs/images/annotate-ai.png" alt="轻量截图标注与多模态问 AI" width="96%" />
</p>

### 5. 全局只读划词 & 输入框零剪贴板原地替换
在任意软件中鼠标划选文字即自动浮出非激活胶囊条（内置 **6 层网页图片 / 按钮防误触护栏**，支持应用黑名单）：
- **输入框直译替换**：当划词来源为可编辑输入框时，翻译浮窗自动亮出翡翠绿 **`替换原文`** 按钮，通过三级零剪贴板引擎直接将中文草稿替换为地道英文，**不覆盖你的系统剪贴板**，多行自动转为 `Shift+Return` 防止聊天框误发送。

<p align="center">
  <img src="docs/images/quick-replace.png" alt="输入框零剪贴板原地替换" width="92%" />
</p>

### 6. 原生剪贴板历史 · 离线搜索历史截图文字
对标 Maccy 2.x 的高密度全键盘流剪贴板面板（默认 `⌥⌘V` 或菜单栏左键直达）：
- **后台离线截图建索引**：复制截图后后台静默调用 Apple Vision OCR 提取文字索引，直接输入关键词即可**秒搜历史截图**。
- **Tab 高清预览与多模态联动**：按 `Tab` 展开右侧预览面板，可对任意历史文本或图片一键送入 **提取文字 / 翻译 / 问 AI**。
- **隐私自动过滤**：内置 8 类敏感剪贴板标记与 11 款主流密码管理器自动忽略规则。

<p align="center">
  <img src="docs/images/clipboard-search.png" alt="剪贴板历史离线搜索截图文字与右侧预览联动" width="92%" />
</p>

### 7. 实时物理内存守护 & 超限自动清理
直接调用 Mach 内核 `task_vm_info.phys_footprint` 实时监测进程真实物理内存与剪贴板磁盘占用：
- 支持自定义占用上限（`256 MB` – `32 GB`），超限时自动清空内存缩略图缓存并按需淘汰未置顶旧记录。
- 默认开启 **退出简映时自动清理剪贴板**（可选保留置顶条目），彻底告别常驻工具越用越臃肿。

<p align="center">
  <img src="docs/images/memory-guard.png" alt="实时物理内存监控与自动清理设置" width="92%" />
</p>

---

## ⌨️ 快捷指令速查

| 场景 | 快捷键 | 功能说明 |
| :--- | :--- | :--- |
| **全局唤醒** | `⌥A`（可自定义） | 呼出全屏非激活截屏画布（自动吸附鼠标悬停窗口） |
| **全局唤醒** | `⌥⌘V` / 菜单栏左键 | 呼出 / 收起原生剪贴板历史面板 |
| **截屏画布** | `Space` / 单击 | 一键选中鼠标当前悬停的窗口 |
| **截屏画布** | `↵` / `C` / `S` | 无损合成标注并复制截图到剪贴板 / 悬停「复制」或按 `S`/`⌘S` 保存至本地文件夹 |
| **截屏画布** | `D`（`1`–`5` / `⌘Z`） | 展开轻量标注工具栏（默认矩形框 `5`，支持画笔/荧光笔/箭头/直线/撤销） |
| **截屏画布** | `O` / `⇧O` | 执行默认 OCR 提取 / 执行互补模式（展开浮窗 ⇄ 静默直复制） |
| **截屏画布** | `T` / `A` / `Esc` | 翻译选区 / 携带标注问 AI / 取消截屏 |
| **剪贴板面板** | `↑` `↓` / `↵` / `⇧↵` / `⌥↵` | 切换条目 / 粘贴 / 去格式纯文本粘贴 / 仅写入剪贴板 |
| **剪贴板面板** | `Tab` / `⇧⌘1`–`9` / `⌥P` / `⌥⌫` | 展开右侧预览 / 直达前 9 条 / 置顶切换 / 删除条目 |

---

## 🚀 安装与从源码构建

### 方式一：直接下载安装包（推荐）
前往右侧 [**Releases**](https://github.com/Thelast0802/SnapLite/releases/latest) 页面下载最新版本（仅约 **1.7 MB**）：
- **`SnapLite-v3.0.2-arm64.pkg`**：双击按向导一键安装至 `/Applications/简映.app`。
- **`SnapLite-v3.0.2-arm64.zip`**：解压后将 `简映.app` 拖入「应用程序」文件夹即可。

> **首次打开提示**：由于开源版采用本地 Ad-hoc 签名（未接入付费 Apple Developer 公证），若系统提示「无法验证开发者」，请前往 **系统设置 → 隐私与安全性** 点击「仍要打开」，或在终端执行 `xattr -cr /Applications/简映.app`。

### 方式二：从源码编译（零 Xcode、零第三方依赖）

#### 环境要求
- **系统**：macOS 14.0 (Sonoma) 或更高版本
- **架构**：Apple Silicon (`arm64`)
- **工具链**：Xcode Command Line Tools（内置 Swift 6 `swiftc`，**无需安装完整 Xcode，无需联网拉取第三方依赖**）

#### 一键编译与打包

```bash
# 1. 克隆仓库
git clone https://github.com/Thelast0802/SnapLite.git
cd SnapLite

# 2. 构建正式版 简映.app 及独立安装包 (.pkg / .zip)
chmod +x build_release.sh
./build_release.sh
```

构建完成后，产物将输出至 `build/` 目录：
- `build/简映.app`（约 2.7 MB）
- `build/简映-Installer.pkg`（约 1.7 MB，双击即可安装到 `/Applications`）
- `build/简映-Installer.zip`（约 1.7 MB，解压拖入应用程序即可）

> 如需本地开发调试并自动同步至 `/Applications/简映.app`，也可运行 `./build_app.sh`；如需制作 `.dmg` 镜像，可运行 `./create_dmg.sh`。

### 首次启动权限说明
1. **屏幕录制权限**：用于截取选区画面与 Apple Vision 本地离线 OCR 识别。
2. **辅助功能权限**：用于在任意应用中只读获取划选文本坐标，以及输入框零剪贴板「替换原文」功能。
3. 首次启动会自动弹出权限引导向导，支持 **物理拖拽图标至系统设置列表** 与 **旧签名 TCC 残留一键重置**。

---

## 🔒 隐私与安全设计

- **离线优先**：截屏、轻量标注、Apple Vision OCR 与剪贴板历史截图搜字 **100% 在本地设备离线完成**，不上传任何画面或剪贴板数据。
- **API 密钥系统钥匙串加密**：所有云端服务商的 API Key 均通过 macOS **Keychain（系统钥匙串）** 加密存储，绝不明文写入 `UserDefaults` `.plist` 配置文件。
- **剪贴板本地私有隔离**：无任何统计埋点与强制账号体系；剪贴板历史仅存于本机 `~/Library/Application Support/SnapLite/Clipboard/`（强制 `0700`/`0600` 仅当前用户可读写权限、自动排除未加密备份，并防护路径穿越），默认在退出时自动清理。
- **密码管理器保护**：剪贴板监听自动跳过 1Password、Bitwarden、KeePassXC、钥匙串等 11 款密码管理器及 8 种系统敏感剪贴板类型。
- **本地错误诊断日志默认严格关闭**：仅在用户手动开启后写入 `~/Library/Logs/SnapLite/diagnostic.log`（`0600` 权限，512 KB 自动轮转），且**绝不记录任何剪贴板内容、OCR 文本、翻译内容或 API Key**。
- **按需无痕联网与 HTTPS 强校验**：免 Key 翻译仅在你主动触发翻译时通过无痕会话（零磁盘缓存、零 Cookie）请求公共在线翻译通道（Google / MyMemory）；云端 AI 仅在主动点击「问 AI / AI 精翻 / AI 结构化提取」时直连你配置的 `https://` 接口（仅本机 `localhost` 允许 `http://`），跨域重定向自动剥离鉴权头，不经过任何第三方中转服务器。

---

## 🗂️ 项目结构与架构文档

```text
SnapLite/
├── Package.swift                  # SwiftPM 清单
├── Info.plist                     # 应用元数据与权限描述
├── build_release.sh               # 正式版原生编译 + .pkg / .zip 打包脚本
├── build_app.sh                   # 本地快速编译并同步至 /Applications
├── create_dmg.sh                  # DMG 安装镜像打包脚本
├── generate_icon.swift            # 原生 macOS Squircle 图标生成脚本
├── GUI_DESIGN_AND_SPECS.md        # 完整 GUI 设计规范与底层接口契约文档
├── Resources/                     # AppIcon.icns / AppIcon.png / AppIcon.iconset
├── docs/images/                   # README 高清功能截图
└── Sources/SnapLite/              # 29 个纯原生 Swift 源文件
    ├── App/                       # 入口、生命周期、App Nap 禁用、双槽位热键、诊断日志
    ├── Capture/                   # 截屏选区、窗口吸附、9×9 取色放大镜、标注合成、零剪贴板替换
    ├── Clipboard/                 # 剪贴板模型、磁盘存储、Mach 内存采样、离线 OCR 检索面板
    ├── CloudAI/                   # 多服务商隔离配置、SSE 流式客户端、硬件图像压缩
    ├── LocalEngine/               # Apple Vision ANE 离线 OCR、免 Key 双源与原位翻译引擎
    └── UI/                        # Bento 设计令牌、多屏无遮挡 HUD、划词胶囊与 7 板块主控制台
```

更详尽的窗口层级、多屏锚点算法、6 层防误触护栏与底层服务 API 契约请参阅 [GUI_DESIGN_AND_SPECS.md](GUI_DESIGN_AND_SPECS.md)。

---

## 📄 开源协议

本项目基于 [MIT License](LICENSE) 开源，欢迎 Star、Issue 与 Pull Request。

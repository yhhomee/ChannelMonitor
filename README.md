<div align="center">

<img src="docs/images/icon.png" width="96" height="96" alt="ChannelMonitor App Icon" />

# ChannelMonitor

**轻量、只读、纯本机运行的 macOS 网络配置与代理残留监测工具**

[![Release](https://img.shields.io/github/v/release/yhhomee/ChannelMonitor)](https://github.com/yhhomee/ChannelMonitor/releases)
[![Platform](https://img.shields.io/badge/platform-macOS%2014%2B-007AFF?logo=apple&logoColor=white)](https://www.apple.com/macos/)
[![Swift](https://img.shields.io/badge/Swift-5.9%2B-F05138?logo=swift&logoColor=white)](https://swift.org/)
[![Dependencies](https://img.shields.io/badge/dependencies-zero-2EA44F)](Package.swift)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

**简体中文** · [English](README.en.md)

</div>

> [!NOTE]
> **关于本项目（纯 AI 开发说明）**
> ChannelMonitor 是一个**完全通过 AI 编程工具开发的个人实验性开源项目**，涵盖架构设计、代码实现、测试验证与文档编写全过程。
> 开发过程中先后使用的模型包括：前期使用 **GLM5.3** 与 **GLM5.3 (Claude Code)**，后期使用 **GPT-6.3 Astra** 与 **Gemini 4 Neon（Orca）**。

---

## 简介

**ChannelMonitor** 是一款面向 macOS 14+ 的原生菜单栏应用与命令行工具，基于 Swift 与 SwiftUI 构建，**零第三方依赖**。它通过只读方式持续观测系统代理、PAC、虚拟网络接口、路由表、DNS 以及本地代理监听端口的变化，并基于首次干净采集建立的**网络基线**，帮助你快速判断：

- 关闭代理或 VPN 后，是否存在系统代理 / PAC 配置残留；
- 本地代理端口是否仍有后台进程在持续监听；
- 是否新增了非基线虚拟接口，或默认路由是否仍指向虚拟隧道。

> [!IMPORTANT]
> **声明与边界**：ChannelMonitor 仅在本地执行只读采集，**无任何网络请求、不修改系统配置、不拦截流量、不读取通信内容或解密 TLS**。监测结果仅反映本机网络配置的技术状态与相对基线的变化，最高提示等级为 **「注意」**，不构成任何合规判定或法律结论。

---

## 界面预览

> 以下截图均由内置的隔离测试环境与模拟数据生成（使用 RFC 5737 示例网段 `192.0.2.x` 与本地回环 `127.0.0.1`），不包含任何真实主机或网络信息。

| 注意状态与证据展示 | 正常状态与基线概览 |
| :---: | :---: |
| ![注意状态与告警证据](docs/images/attention.png) | ![正常状态与基线概览](docs/images/status.png) |
| **网络配置详情与基线对比** | **事件时间线与状态筛选** |
| ![网络配置详情](docs/images/configuration.png) | ![事件时间线](docs/images/timeline.png) |

---

## 核心特性

- **五维只读采集**：覆盖系统代理/PAC、网络接口、路由表、DNS 设置及本地监听端口，结合 `SCDynamicStore` 系统变更推送与分采集器兜底轮询，采用变化驱动的快照存储机制，避免网络配置未变化时重复写入快照，降低资源占用。
- **自动基线与差异解释**：首次干净采集自动建立网络基线（纳入既有默认虚拟接口，避免 macOS 系统自带 `utun` 误报），后续变化均相对基线解释并给出证据与排查建议。
- **原生菜单栏与四页主窗口**：
  - 菜单栏五态图标指示：`正常` / `注意` / `数据不足` / `已暂停` / `未开始监测`。
  - 主窗口提供 **当前状态（`⌘1`）**、**网络配置（`⌘2`）**、**事件时间线（`⌘3`）**、**设置（`⌘4` / `⌘,`）** 四个视图。
  - 支持侧边栏与顶部导航自由切换、浅色/深色/跟随系统外观、可选隐藏 Dock 图标、正文拖选复制（`⌘C`），关窗时释放视图而不中断后台监测。
- **事件生命周期与精细控制**：支持对持续事件标记 **「忽略此事件」** 或 **「标记已处理」**，保留客观记录同时静音本次提醒；恢复后再次触发会生成新事件。
- **严格隐私与本地数据可控**：纯本机 SQLite 存储，提供 4 档历史保留策略（24 小时 / 7 天 / 30 天 / 不保存历史）、一键清空历史与 **恢复出厂设置**。
- **附带完整 CLI 工具**：提供 `channelmon` 命令行工具，支持单次快照、全链路评估、持续观测与历史清理，方便脚本集成与排障。

---

## 安装与构建

### 方式一：从 GitHub Releases 下载安装（推荐）

仅需 **macOS 14.0（Sonoma）或更高版本**，无需安装 Swift 或开发工具：

1. 前往 [GitHub Releases](https://github.com/yhhomee/ChannelMonitor/releases) 页面，下载最新版本的 `ChannelMonitor-<version>-<arch>.dmg`（请确认安装包与本机芯片架构匹配；如无匹配架构可采用下方源码构建）。
2. 推荐核对发布页提供的 SHA-256 校验值，确认下载文件完整：
   ```bash
   shasum -a 256 ~/Downloads/ChannelMonitor-*.dmg
   ```
3. 双击打开 `.dmg` 镜像，将 `ChannelMonitor.app` 拖入「应用程序」文件夹即可启动。

> [!WARNING]
> **关于代码签名与 macOS Gatekeeper 提示**
> 本项目发布产物采用 **ad-hoc 签名**（`codesign --sign -`），未经 Apple Developer ID 签名及公证。
> - 从 [GitHub Releases](https://github.com/yhhomee/ChannelMonitor/releases) 下载并首次打开时，macOS 可能会提示「无法验证开发者」或阻止启动；请先确认来源可信并核对校验值，然后前往 **系统设置 → 隐私与安全性** 点击 **「仍要打开」**，或参阅 [Apple 官方安全打开说明](https://support.apple.com/zh-cn/102445)。
> - 如自行从源码构建，可直接在本地运行。

### 方式二：从源码构建

- **构建环境**：macOS 14.0+、Swift 5.9+ 与 macOS Command Line Tools（`xcode-select --install`），无需安装完整 Xcode
- **第三方依赖**：无（纯 Swift Package Manager + 系统框架与系统 `sqlite3`）

以下命令均在仓库根目录执行：

```bash
# 构建 Release 版本、组装 build/ChannelMonitor.app 并立即启动
./Scripts/bundle-app.sh --launch
```

如需自行制作标准 macOS `.dmg` 安装镜像：

```bash
# 生成 build/ChannelMonitor-<version>-<arch>.dmg 并输出 SHA-256 校验值
./Scripts/bundle-dmg.sh
```

打开生成的 DMG 镜像，将 `ChannelMonitor.app` 拖入「应用程序」文件夹即可。

---

## 使用说明

### 首次启动与监测控制

1. **显式同意后采集**：首次启动会展示引导页，即使本机已有旧数据库，也只有在点击 **「开始监测」** 后才会读取历史并启动采集。
2. **菜单栏与 Dock**：默认同时在菜单栏与 Dock 显示图标，可在 **设置** 中关闭「在 Dock 中显示图标」。关闭主窗口不会退出应用，点击菜单栏、Dock 图标或再次打开应用均可恢复窗口。
3. **暂停与开关区别**：
   - 菜单栏 **「暂停监测」** 仅对本次运行生效；恢复时记录观察窗口，并与暂停前快照对比。
   - **设置 → 启用监测** 会跨启动保存，关闭后停止采集，仍可查看或清理历史。
   - 睡眠/唤醒事件接线已在代码中实现，但尚未完成覆盖多机型的长时实机验证。

### 命令行工具（`channelmon`）

> 命令行工具目前需从源码构建运行，[GitHub Releases](https://github.com/yhhomee/ChannelMonitor/releases) 中的 DMG 安装包仅包含图形界面应用。

| 命令 | 说明 |
| :--- | :--- |
| `channelmon snapshot [--pretty]` | 执行一次完整只读采集并输出 JSON 快照（接口、路由、代理、PAC、DNS、监听端口与归因） |
| `channelmon evaluate [--db <path>]` | 运行完整链路：基线学习 → 快照差异 → 事件生命周期 → 规则匹配 → 落库并输出状态摘要 |
| `channelmon watch [--db <path>] [--interval <s>]` | 持续监测（`SCDynamicStore` 推送 + 兜底轮询，变化驱动快照存储，`--interval 5` 为默认节奏，`Ctrl-C` 停止） |
| `channelmon wipe [--db <path>] [--yes]` | 清空事件、告警、快照和采集错误并执行 `VACUUM`，保留网络基线 |

使用 `-h` 或 `--help` 查看帮助。支持 `--db 路径` 和 `--db=路径`。清空默认库需在终端输入 `yes` 确认，非交互运行须显式传入 `--yes`。指定其他独立数据库时会直接清空其历史。

在不影响日常数据库的情况下快速试用 CLI：

```bash
swift run -c release channelmon snapshot --pretty
swift run -c release channelmon evaluate --db "$(mktemp -d)/events.sqlite"
```

---

## 基线与检测规则

### 基线建立规则

首次采集同时满足以下条件时自动建立基线，并将当前已存在的虚拟接口纳入基线集合：

1. 核心采集器无错误；
2. 存在默认路由，且出口为非虚拟接口；
3. 未启用系统代理或 PAC。

基线建立后，若检测到新增虚拟接口，系统会阻止基线自动刷新以防止异常状态污染基线。

### 检测规则表（`RuleEngine.swift`）

所有告警等级上限均为 **注意（`attention`）**：

| 规则 ID | 规则名称 | 触发条件 | 影响总体状态 |
| :--- | :--- | :--- | :---: |
| `R-P0-101` | 系统代理已启用 | 全局或服务代理/PAC 启用，且基线为关闭 | 是 |
| `R-P0-102` | 代理配置残留 | 已配置明确的本地代理端点，但对应端口无进程监听 | 是 |
| `R-P0-103` | 代理服务仍在运行 | 已配置明确的本地代理端点，且对应端口存在监听（归属可为未知） | 是 |
| `R-P0-104` | 默认路由指向虚拟接口 | 默认路由出口为虚拟接口，且与基线不一致 | 是 |
| `R-P0-105` | 新增虚拟接口 | 存在不在基线集合中的活跃虚拟接口 | 是 |
| `R-P0-106` | PAC 配置启用 | 启用了 PAC URL 或自动代理发现（WPAD） | 是 |
| `R-P0-107` | DNS 配置变化 | 当前 DNS 服务器集合与基线不同（辅助信息） | **否** |

> 监听状态仅对明确的本地回环/本机端点按地址、地址族与端口匹配；远程代理地址或无法确认指向本机的主机名仅展示配置，**绝不主动发起 DNS 解析或网络连接**。

---

## 隐私、数据存储与卸载

### 隐私设计原则

- **纯本地运行**：全部采集、分析与存储均在本机完成，源码中不发起任何对外网络请求。
- **最小必要信息**：不读取通信内容、文件内容或钥匙串凭据，不主动采集网络接口的 MAC 地址；监听端口归属仅通过 `lsof`、`netstat` 与 `proc_pidpath` 获取进程名、PID 和可执行文件路径，不读取命令行参数或环境变量。
- **PAC 地址**仅保留协议、主机、端口与路径。新采集的地址在保存前移除用户信息、查询参数和片段，并用 `[redacted]` 标记省略内容。历史记录不会被改写，分享前仍需检查路径是否含敏感信息。
- **权限收紧**：本地数据库目录权限设为 `0700`，数据库文件权限设为 `0600`。

### 数据位置与历史保留

- **默认数据库路径**：`~/Library/Application Support/ChannelMonitor/events.sqlite`
- **自定义覆盖**：CLI 支持 `--db <path>`；应用调试/冒烟支持环境变量 `CHANNELMON_DB_PATH`。
- **历史保留策略**：

| 策略 | 清理规则 |
| :--- | :--- |
| **24 小时** / **7 天（默认）** / **30 天** | 按结束/恢复时间自动清理历史事件与告警；快照按时间清理且上限 500 条；持续中事件与未恢复告警不按年龄清除。 |
| **不保存历史** | 仅保留最新快照、持续中事件、未恢复告警与网络基线（仍使用本地 SQLite）。 |

> 启动时、每小时定时及每轮写入都会执行维护；缩短保留期限或删除全部历史均需二次确认。CLI 独立运行时默认使用 7 天策略，若不希望影响应用策略请使用 `--db` 指定独立库。

### 彻底清理与卸载

单独删除 `ChannelMonitor.app` 会保留本地历史与偏好配置。如需彻底卸载：

1. 退出正在运行的 CLI 实例及其他副本；
2. 打开 **设置 → 本地历史 → 数据管理**，核对当前数据库路径后点击 **「恢复出厂设置」**（将不可逆地删除数据库、基线与应用偏好）；
3. 退出应用并将 `ChannelMonitor.app` 移至废纸篓。

---

## 架构与开发测试

### 分层架构

```mermaid
flowchart LR
    UI["ChannelMonitorApp<br/>(菜单栏 + SwiftUI 主窗口)"] --> Session["MonitorSession & Pipeline<br/>(SCDynamicStore + 分节奏调度)"]
    CLI["channelmon<br/>(CLI 工具)"] --> Session
    Session --> Engine["ChannelMonitorCore / Engine<br/>(Baseline · Diff · Event · Rule)"]
    Engine --> Collectors["Collectors & Parsers<br/>(Proxy · Interface · Route · DNS · Port)"]
    Engine --> Store["SQLiteEventStore<br/>(系统 sqlite3 · 串行访问 · 保留策略)"]
```

### 目录结构

```text
ChannelMonitor/
├── Package.swift                      # SwiftPM 包定义（macOS 14+，Swift 5.9+，零外部依赖）
├── Assets/
│   └── ChannelMonitor.icns            # macOS 应用图标资源
├── Sources/
│   ├── ChannelMonitorCore/            # 无 UI 依赖的核心库（Collectors / Engine / Store / Support）
│   ├── ChannelMonitorApp/             # 菜单栏、AppModel 与 AppKit 托管的 SwiftUI 主窗口
│   └── channelmon/                    # CLI 可执行目标
├── Tests/
│   ├── ChannelMonitorTests/           # 核心解析器、引擎、存储与展示模型断言测试
│   ├── AppLifecycleTests.swift        # 应用生命周期与状态管理测试
│   ├── WindowReview.swift             # 模拟数据窗口预览渲染与开关性能测试
│   └── CheckLaunch.swift              # 隔离启动与 Dock/窗口状态校验工具
├── Scripts/
│   ├── bundle-app.sh                  # Release 构建、组装 .app 并执行 ad-hoc 签名
│   ├── bundle-dmg.sh                  # 制作并校验 .dmg 安装镜像
│   ├── verify.sh                      # 一键隔离回归校验（断言 + 模型 + 预览 + 冒烟采样）
│   ├── test-cli.sh                    # CLI 参数与隔离清理测试
│   ├── test-app-model.sh              # 应用模型、窗口测试、模拟预览与性能测试
│   ├── smoke-app.sh                   # 隔离临时库与临时应用包启动冒烟脚本
│   └── render-icon.swift              # 程序化绘制 10 种规格应用图标
└── docs/images/                       # README 使用的脱敏预览图与图标
```

- **不启用 App Sandbox**：应用需要调用系统命令（`lsof` / `netstat`）并读取网络配置，因此采用非沙盒运行方式。

### 运行测试与回归校验

```bash
# 1. 运行核心断言测试
swift run channelmon-tests

# 2. 运行应用模型与窗口测试（使用独立偏好域与临时数据库）
./Scripts/test-app-model.sh

# 3. 一键运行完整隔离回归校验（核心断言 + 模型测试 + 模拟预览 + 30 秒冒烟采样）
# 需要 macOS 图形会话与 python3；不改动系统代理/路由，不影响正在运行的日常实例
./Scripts/verify.sh

# 4. 仅使用模拟数据生成窗口预览图（输出至 build/preview/）
./Scripts/test-app-model.sh --preview

# 5. 隔离 Release 窗口性能测试（需桌面解锁；模拟 32 条持续事件并重复开关 20 次）
./Scripts/test-app-model.sh --performance
```

重新绘制并更新应用图标：

```bash
swift Scripts/render-icon.swift build/ChannelMonitor.iconset
iconutil -c icns -o Assets/ChannelMonitor.icns build/ChannelMonitor.iconset
./Scripts/bundle-app.sh
```

---

## 已知限制

1. **路由器级代理不可见**：若代理或 VPN 部署在路由器侧，本机仅可见普通局域网路由，工具无法感知。
2. **不做流量内容与协议识别**：不抓包、不解密 TLS，无法区分不同加密协议的实际业务用途，也无法获知隧道内最终访问的目标内容。
3. **进程归属权限边界**：非当前用户的监听进程在无 root 权限下对 `lsof` 不可见，应用会如实展示为「无法确认归属」。
4. **环境差异容错**：系统 API、权限或 macOS 版本差异导致核心采集项连续失败时，状态会如实回退为 **「数据不足」** 而非误报「正常」。
5. **非合规/法律工具**：技术配置信息无法推断服务资质、企业授权或法律责任；应用亦不通过主动访问外部网站来测试通道。

---

## 开源协议

本项目基于 [MIT License](LICENSE) 开源。

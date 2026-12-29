<img src="assets/OrbitDesk.png" width="112" alt="OrbitDesk">

# OrbitDesk

OrbitDesk 是一款由 **[hechaofeng-cell](https://github.com/hechaofeng-cell)** 独立开发的原生 macOS 多智能体工作台。

在同一个窗口中连接本机和 SSH 远端项目，让多个智能体协作处理任务，随时查看代码、批注文档或记录笔记。

## 界面预览

> 以下界面均基于虚构示例项目渲染，不含任何个人消息记录。

### 对话工作区与项目文档检查器

![OrbitDesk 对话工作区与文档检查器](assets/screenshot-chat.png)

### 多智能体协作室（`@点名` 接力 / 并行讨论）

![OrbitDesk 多智能体协作室](assets/screenshot-collab.png)

### 知识笔记与待办工作台

<table>
  <tr>
    <td><img src="assets/screenshot-notes.png" alt="OrbitDesk Markdown 知识笔记" /></td>
    <td><img src="assets/screenshot-todos.png" alt="OrbitDesk 本地待办清单" /></td>
  </tr>
  <tr>
    <td align="center"><sub>原生 Markdown 分栏笔记、双向链接与目录大纲</sub></td>
    <td align="center"><sub>本地待办清单、子任务进度与 Apple 提醒事项同步</sub></td>
  </tr>
</table>

## 核心特性

- **纯原生 macOS 体验**
  - `NavigationSplitView` 原生毛玻璃侧栏、Unified Toolbar、MenuBarExtra 菜单栏常驻、标准 macOS 快捷键（`⌘N`、`⇧⌘G`、`⌘O`、`⌘S`、`⌘K`、`⌘\`、`⌘⇧E`、`⇧⌘R`、`⌘R`、`⌘,`）。
  - 简洁单行项目树：启动时不逐个检查外部历史目录，悬停/右键可定位或拷贝完整路径。
- **统一管理本机与 SSH 远端 Agent（Codex & Antigravity）**
  - 同时接入 `codex app-server` 与 `agy acp`（JSON-RPC 2.0），Antigravity 支持切换「全部 / 桌面端 / CLI」数据源，并在连接 SSH 时自动识别远端目录与授权状态。
  - **SWR 本地磁盘缓存 + 常驻 RPC 连接池**：会话列表与模型目录自动缓存至 `Application Support/OrbitDesk/cache/`，冷启动秒开、超期后台静默刷新；常驻 `PersistentAgentPool`（空闲 4 分钟自动回收、断线透明重连）配合 `-oGSSAPIAuthentication=no` 与远端二进制路径缓存，大幅缩短本机与 SSH 响应延迟。
  - **可靠删除与清晰诊断**：批量删除复用单一 RPC 连接，完整保留错误码、stderr 与多端写锁提示，避免旧刷新回写已删项。
- **4 档原生权限浮层（对话 & 协作室通用）**
  - 采用圆角 `.popover` 卡片呈现 4 档权限，并精确映射到底层协议：
    1. **只读规划**：Codex `read-only` / Antigravity `plan`
    2. **请求批准**：Codex `workspace-write + on-request (user)` / Antigravity `default + --sandbox`
    3. **自动批准**：Codex `workspace-write + on-request (auto_review)` / Antigravity `auto + --sandbox`
    4. **完全访问**（高危红棕色警示）：Codex `danger-full-access + never` / Antigravity 无 `--sandbox` + `--dangerously-skip-permissions`
- **同窗口多智能体协作室（「协作」Tab，`⌥2`）**
  - 统一群聊时间线，支持 `@Codex`、`@Antigravity`、`@All` 及自定义智能体 `@handle` 实时补全；支持**顺序接力**（前一位回复自动喂给下一位）、**并行发言**与消息卡片一键「交给 `@xxx` 接力」。
  - **原生支持 SSH 远端协作**：可在协作室直接浏览并绑定远端 SSH 项目子目录，与右侧文件树和文档编辑器联动；内置防并发写冲突保护（多人同时发言自动降级只读）。
- **可插拔外部智能体接口（设置 → 智能体与插件）**
  - 开放统一 `AgentProviderAdapter` 协议与 `plugins.json`（`0600` 权限），内置 4 类快捷模板：
    - **OpenAI 兼容 HTTP API**（SSE 流式，开箱支持本机 Ollama、DeepSeek、OpenRouter、自定义网关，并可直接加入 SSH 协作室参与讨论）
    - **通用 ACP 协议 CLI**（支持本机与可选远端 SSH 执行）
    - **通用命令行 CLI**（支持 `{{prompt}}` / `{{cwd}}` 或 stdin 流式输入，支持可选远端 SSH 执行）
- **原生文档检查器 + 轻量化知识笔记与待办**
  - 右侧可拖拽 `HSplitView` 多标签文档检查器（单聊与协作室共享），支持目录树、Markdown 实时编辑/分段、代码语法高亮、原生 **PDFKit** 批注、Quick Look 与离线沙箱 `.docx` 编辑器，以及文件版本冲突保护。
  - 内置本地 Markdown 知识笔记、待办清单与笔记、图片和待办 ZIP 备份（`⇧⌘B`）。

## 文件访问与插件权限

- 启动时不加载笔记和待办。打开相关页面后才读取工作区并启动已启用的提醒事项同步。默认目录仍为 `~/Documents/OrbitDesk`。可在设置中选择其他目录或打开 macOS 隐私设置。
- 新配置默认关闭 SSH 自动连接。ZIP 仅收录非隐藏 Markdown 笔记、支持的图片和待办，排除符号链接。
- 自定义 CLI 和 ACP 需要单独选择完全访问。仅运行你信任的程序。HTTP 插件发送前会确认接收方，非本机服务要求 HTTPS，直接输入的密钥存入系统钥匙串。
- Antigravity CLI 删除失败时保留原数据。桌面端会话请在原应用内删除。

## 环境要求

- macOS 14.0+（Apple Silicon / arm64）
- Swift 6.0+ / Xcode Command Line Tools
- 按需安装本机或远端 CLI：`codex`、`agy`（或通过「设置 → 智能体与插件」接入任意 OpenAI 兼容 API / CLI）

## 构建、测试与安装

```sh
# 1. 运行全部单元测试
swift test

# 2. 直接运行调试版
swift run OrbitDesk

# 3. 打包并 ad-hoc 签名原生 Release .app（默认输出至 /tmp，可指定目标目录）
chmod +x scripts/build-app.sh
./scripts/build-app.sh ~/Applications
```

> 离线 Word 编辑器资源 `Sources/OrbitDeskApp/Resources/word-editor.html` 与应用图标 `assets/AppIcon.icns` 已内置在仓库中，克隆后无需 Node 环境即可直接编译打包。

## 架构概览

- `Sources/OrbitDeskCore/`：协议与核心引擎（`AgentSession`、`PersistentAgentPool`、`ThreadCacheStore`、`SSHConfig`、`RemoteManager`、`AntigravityCleaner`、`AgentPlugin`、`ProviderRunners`、`CollaborationModels`、`ProjectFileService`、`WorkbenchStorage`）
- `Sources/OrbitDeskApp/`：纯原生 SwiftUI + AppKit 界面与 `@Observable` 状态层（`AppModel`、`SidebarView`、`ConversationView`、`CollaborationWorkspaceView`、`ComposerView`、`InspectorView`、`SettingsView` 等）
- `Tests/OrbitDeskCoreTests/`：Swift Testing 自动化测试套件

如需重新生成 Word 编辑器资源，在仓库根目录运行 `npm ci` 和 `npm run build:word`。

## 作者与许可

Copyright © 2026 hechaofeng-cell

本版自有代码采用 [Zlib 许可证](LICENSE)。允许商用和修改，禁止冒充原作者；修改过的源码须明确标注并保留许可声明。此前以 MIT 发布的版本继续适用原许可。

[名称与图标使用说明](BRAND.md) · [验证官方构建来源](PROVENANCE.md)

内置 Word 编辑器所用的开源组件及其许可见[第三方声明](THIRD_PARTY_NOTICES.txt)。

## 苹果提醒事项

在已打包的 OrbitDesk.app 中打开「待办 → 同步到提醒事项」，确认后授予系统权限。默认关闭。每个工作区首次启用时会在默认提醒事项账户新建一个名为 OrbitDesk 的清单，并将该工作区的全部待办加入其中。使用 iCloud 账户时，清单可经 iCloud 同步。已有的其他清单不会被导入。

- 在专用清单和应用之间同步新建事项、标题、备注、优先级、完成状态和截止时间（精确到分钟）。同时修改同一字段时，以提醒事项中的值为准。
- 本地修改后、系统通知变化时和应用回到前台时会同步。也可点「立即同步」。关闭同步保留两端现有数据。
- 删除不会跨端传播，另一端的副本将保留。项目标签、子任务、重复提醒和闹钟不参与同步。删除或失去专用清单访问权会导致同步暂停。

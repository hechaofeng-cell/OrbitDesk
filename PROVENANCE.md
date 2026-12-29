# 验证 OrbitDesk 的来源

原作者为 [hechaofeng-cell](https://github.com/hechaofeng-cell)。官方仓库为 [hechaofeng-cell/OrbitDesk](https://github.com/hechaofeng-cell/OrbitDesk)。请从该地址独立取得验证工具，不要直接执行随陌生文件提供的脚本。

## 核对下载包

在官方仓库的 [构建记录](https://github.com/hechaofeng-cell/OrbitDesk/actions/workflows/provenance.yml) 中找到目标运行，下载并解开外层 Actions 附件。保留内层 OrbitDesk.zip 原样。用已登录的 GitHub CLI 和可信仓库中的脚本验证，第二个参数为该次运行对应的完整提交号：

```sh
./scripts/verify-origin.sh /path/to/OrbitDesk.zip "$(git rev-parse HEAD)"
```

仅当本地 HEAD 就是目标版本时才直接使用上面的命令。提交号不同时替换为目标值。脚本同时限制官方仓库、工作流、main 分支、GitHub 托管执行器和源码提交。验证失败时不要打开来源不明的应用。SHA256SUMS 仅用于核对内容，单独的校验值、关于窗口和包内字段均可被仿制。

## 签名与留存

从 main 手动触发工作流。它运行测试、打包应用和源码快照，并为两份 ZIP 生成 GitHub 构建证明。下载后自行长期保存 ZIP、校验文件和构建记录。Actions 附件会过期。GitHub 的签名证明该构建来自指定工作流，并不认定著作权，也不等于 Apple 签名或公证。

本地默认使用 ad-hoc 签名。已有 Apple Developer ID Application 分发证书时，可指定完整证书名称构建。若证书不可用，脚本直接失败。开发者身份由 macOS 钥匙串管理。

```sh
ORBITDESK_SIGN_IDENTITY='Developer ID Application: Your Name (TEAMID)' ./scripts/build-app.sh
```

签名后仍需按 Apple 流程另行公证。使用下列命令检查安装包实际签名与完整性：

```sh
codesign --verify --deep --strict /path/to/OrbitDesk.app
codesign -dvv /path/to/OrbitDesk.app
```

维护者可在干净仓库中运行 `./scripts/archive-evidence.sh /absolute/path/to/new-folder`，保留完整 main 历史与标签、源码快照、许可证及 SHA-256 校验表。请在仓库外安全备份，历史中可能含个人邮箱，勿把私人证据包作为下载包发布。

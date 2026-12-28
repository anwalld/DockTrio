# DockTrio

macOS 菜单栏与 Dock 应用状态聚合工具，基于 Apache-2.0 授权的 [Status Trio](https://github.com/lingyired/status-trio) 独立开发。

## 安装与升级

首个公开预览版支持 Apple Silicon 和 macOS 13 及以上系统。首次安装可从 [更新目录](updates/) 取得 DockTrio 压缩包，解压后把应用放入「应用程序」。旧聚合开发版没有更新通道，需要先安装一次 DockTrio。

打开 DockTrio 主面板，点「检查更新…」。发现新版时，在 Sparkle 窗口确认安装并重新启动。更新来自本仓库的 [appcast.xml](appcast.xml)，Sparkle 校验更新包的 Ed25519 签名。预览版使用 Ad-hoc 代码签名，未经 Apple 公证。系统可能拦截首次打开，或在更新后要求重新确认辅助功能权限。

## 应用聚合

在「应用聚合」新建图标，分别编辑「图标设计」和「状态面板」。从卡片的更多菜单选择菜单栏或程序坞。快捷键打开聚合首页。支持从菜单栏模板生成状态图案、单独配色和按需读取 Dock 角标。[功能范围与授权说明](docs/verification/app-status-signal-audit.md)

## 开发

- 使用支持 macOS 26 或更新 SDK 的 Xcode。测试入口为 `bash scripts/test.sh`。
- 预览渠道使用 `bash scripts/build-docktrio.sh <版本> <构建号>`。两个值均须高于已发布版本。签名需要维护者钥匙串中的对应密钥。脚本只生成本地产物。
- 发布新预览时先验证构建、签名、下载地址和文件长度，再将对应 ZIP 放入 `updates/`，同步 `Support/Info.plist` 的版本号与根目录的更新清单。不得提交私钥或用户配置。
- 源码中保留了原工程的兼容性测试、历史文档与正式发布工具。个人预览通道不使用原项目的发布源和签名密钥，也不启用特权电源 Helper 或遥测。

版权与改动说明见 [NOTICE](NOTICE) 和 [LICENSE](LICENSE)。

## 本地完整验证

仓库没有启用 GitHub Actions。运行需要工作流样本的本地合同测试前，执行 `mkdir -p .github/workflows && cp -n Support/WorkflowTemplates/*.yml .github/workflows/`，再运行 `bash scripts/verify-local.sh release`。这些模板仅供离线验证，应用内更新不依赖 Actions。

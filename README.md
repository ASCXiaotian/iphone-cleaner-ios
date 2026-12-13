# iPhone 空间清理

面向 iOS 16 及以上版本的个人自签工具，使用原生 Swift 和 SwiftUI，无需越狱。当前为 Phase 1 脚手架。

| 入口 | 现在能用 | 后续计划 |
| --- | --- | --- |
| 空间总览 | 系统储存空间查看路径 | 读取容量、比较前后可用量 |
| 相册清理 | 未扫描状态与功能说明 | 重复与相似照片、截图录屏、大视频、实况照片静态化和压缩 |
| 缓存向导 | 微信、QQ、抖音、小红书、Safari 的手动路径与风险提示 | 仅在有安全公开入口时提供跳转 |
| 更多工具 | 规划说明 | 联系人备份与合并预览、日历检查、授权目录文件整理 |

App 启动不索权，当前没有设备扫描、写入或删除。分组、保留推荐、联系人候选、空间差值和删除复核已在纯 Swift 包中实现。项目不读取其他 App 的私有缓存，也不承诺清理系统数据。

## 快速测试

在仓库根目录使用 Swift 5.9 或更新工具链，Linux 和 macOS 均可运行。

```sh
swift --version
swift test --package-path Packages/CleanerCore
```

这只验证 [CleanerCore](Packages/CleanerCore)，不覆盖 SwiftUI、设备权限或签名。

## 生成工程与自签安装

在装有 Xcode 15 或更新版本的 Mac 上，从仓库根目录执行以下命令。首次使用需安装 [XcodeGen](https://github.com/yonaskolb/XcodeGen)。

```sh
brew install xcodegen
xcodegen generate --spec project.yml
open iPhoneCleaner.xcodeproj
```

1. 选中 `iPhoneCleaner` scheme。可先选择 iOS 16+ 模拟器运行，检查四个标签页与向导详情。
2. 连接自己的 iPhone，在 Xcode 添加 Apple 账户。在主 target 的 Signing & Capabilities 中启用自动签名，选择自己的 Team，将示例 Bundle ID 换为唯一值。按设备提示启用开发者模式，选择真机并运行。重新生成工程会覆盖工程里的本机设置。
3. 也可将已获授权构建的 `iPhoneCleaner-unsigned.ipa` 从 artifact 中解压，导入 [AltStore Classic](https://faq.altstore.io/altstore-classic/your-altstore)、[SideStore](https://sidestore.io/) 或 [Sideloadly](https://sideloadly.io/) 在本机重签安装。未签名包不能直接安装。使用 Xcode 时从源码构建。

默认仅有主 App，无扩展，不额外占用 App ID。签名期限、设备及 App ID 限额以 [Apple 账户说明](https://developer.apple.com/help/account/basics/about-your-developer-account) 和工具实际提示为准，到期需要续签。不要上传凭据、证书或描述文件。

## 开发与安全

- 分组只提供建议。未来任何删除都须预览、明确确认并复核，保留项和整组受保护。转换须先验证副本，联系人合并须先备份。估算量与可用量变化分开展示。
- 反重力调度员统筹，Grok 负责需求与验收，ChatGPT 负责技术方案与主开发，Claude 独立评审与测试。写审分离，作者不自批。
- 每次推送和 PR 自动运行 [Linux 测试](.github/workflows/ci-linux.yml)。私仓可能消耗 GitHub Actions 所含额度，超额可能收费，详见 [GitHub 计费说明](https://docs.github.com/en/billing/concepts/product-billing/github-actions)。[macOS 未签名打包](.github/workflows/build-ios-unsigned.yml) 仅在确实需要安装包且获授权后手动运行。

设计细节见 [架构](docs/ARCHITECTURE.md)，开发与验收流程见 [贡献指南](CONTRIBUTING.md)。

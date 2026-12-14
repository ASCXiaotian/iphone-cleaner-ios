# iPhone 空间清理

面向 iOS 16.0 及以上版本的个人自签工具，使用原生 Swift 和 SwiftUI，无需越狱。当前为 V0.2 Slice 1。相册流程仍须用同一提交的 Release 包和真机验收。

| 入口 | 现在能用 | 后续计划 |
| --- | --- | --- |
| 空间总览 | 本机总容量、可用空间、最近扫描的分类估算、前后对比和本机历史 | 核对重签后的存档 |
| 相册清理 | 截图、大视频、录屏、模糊照片、过暗照片和相似照片的离线扫描、手选复核与移入「最近删除」 | 验证各系统的大小读取及照片筛选阈值 |
| 缓存向导 | 微信、QQ、抖音、小红书、Safari 的手动路径、风险提示和空间记录 | 按真机菜单校订路径 |

## 复核一批照片

1. 从「相册清理」或总览进入某一类别。点「允许访问照片」才请求读写权限。只允许部分照片时，可用「管理所选照片」调整范围。仅统计已授权的照片。
2. 点「开始扫描」。截图和录屏可按时间或大小排序，截图可全选。大视频包括短视频和录屏，按原件大小降序排列，未知排在已知之后。录屏只列系统标记的视频，导入或转码后可能漏检。模糊和过暗按清晰度或亮度从低到高排列，基于本地缩略图离线辅助筛选，仅作参考。相似照片只在批内比较，跨批可能漏分。不同类别可能重叠，体积不能相加。不会主动下载原件。停止时保留完成的批次，开始新扫描会替换上次结果。
3. 手动选择后点「复核并移入最近删除」，每次最多 500 项，超限请减少勾选。整组全选须逐组点「仍然全部移入」。达到 20 项或本机预计释放达到 500 MB 时还有一页确认。检查收藏、近 7 天和共享风险，无法确认共享图库归属时请先到系统「照片」核实，移入共享图库项目会影响所有参与者。
4. 本 App 确认后系统可能再次询问。取消不新增成功记录。图库或权限变化后请重新勾选、复核。移入的是整个资源。iCloud 照片会同步到其他设备，仅云端项目主要影响 iCloud 空间。系统「最近删除」通常保留约 30 天，期间仍可能占空间。能否恢复取决于系统，本 App 不永久删除或清空「最近删除」。
5. 成功后到总览核对记录。本机估算只包括已知大小且确认在本机的原件。编辑版本及多原件位置可能无法确认。若出现中断提示，先到系统「照片」核对。App 不会自动续删。真机验收仅用新建的测试素材，见[验收清单](docs/ACCEPTANCE_CHECKLIST.md)。

## 记录一次空间变化

1. 在「空间总览」或「缓存向导」的某一份向导内点「记录清理前空间」，等候显示前快照。同一时间只能有一次测量。
2. 请先展开风险提示。前四个向导可尝试「打开 App」，打不开时手动进入。Safari 请前往系统设置。操作路径和跳转均未经真机核验，以本机显示为准。切回本工具只刷新容量，未完成的测量可从总览继续，也可在原入口确认放弃。
3. 手动操作后在原入口点「记录当前可用空间」，再到总览查看最新一条或全部历史。可用量为估算值，与系统设置可能略有差异。变化是后测减前测，可能为负或零，系统回收缓存也会影响读数。

启动零索权。项目不能访问其他 App 的缓存。历史、进行中的快照及操作日志仅保存在本机 Application Support 下，不上传。照片、缩略图和 Vision 特征不写入历史。升级时保留同一 Bundle ID 和签名身份，直接覆盖安装，勿先卸载。保留情况需按 [I-07](docs/ACCEPTANCE_CHECKLIST.md) 在真机核验。

## 快速测试

在仓库根目录使用 Swift 5.9 或更新工具链，Linux 和 macOS 均可运行。

```sh
swift --version
swift test --package-path Packages/CleanerCore --build-system native
```

与 CI 一致的完整检查见[贡献指南](CONTRIBUTING.md)，包含导入限制和 100% 生产源码可执行行覆盖率。`bash Scripts/verify-core.sh` 另用 Linux Swift 解析 App 语法，并以模拟容量和临时目录验证实际存档适配器。SwiftUI 类型检查、设备读数、隐私清单入包、真机操作及签名仍需独立验证。

## 生成工程与自签安装

在装有 Xcode 15 或更新版本的 Mac 上，从仓库根目录执行以下命令。首次使用需安装 [XcodeGen](https://github.com/yonaskolb/XcodeGen)，复现手动工作流时使用 [2.49.1](https://github.com/yonaskolb/XcodeGen/releases/tag/2.49.1)。

```sh
brew install xcodegen
xcodegen generate --spec project.yml
open iPhoneCleaner.xcodeproj
```

1. 选中 `iPhoneCleaner` scheme。可先选择 iOS 16+ 模拟器运行，检查三个标签页与向导详情。
2. 真机自签时在本机新建 `Config/App.local.xcconfig`，写入一行 `PRODUCT_BUNDLE_IDENTIFIER = com.yourname.iphonecleaner`，替换为自己的唯一值并长期沿用。此文件已被 Git 忽略，重新生成工程仍保留。缺少本机配置时，Debug 和 Release 都使用 [默认值](Config/App.xcconfig)。连接自己的 iPhone，在 Xcode 添加 Apple 账户，在主 target 的 Signing & Capabilities 中选择自动签名和自己的 Team，按提示启用开发者模式并运行。
3. 也可将已获授权构建的 `iPhoneCleaner-unsigned.ipa` 从 artifact 中解压，导入 [AltStore Classic](https://faq.altstore.io/altstore-classic/your-altstore)、[SideStore](https://sidestore.io/) 或 [Sideloadly](https://sideloadly.io/) 在本机重签安装。未签名包不能直接安装。使用 Xcode 时从源码构建。

默认仅有主 App，无扩展，不额外占用 App ID。签名期限、设备及 App ID 限额以 [Apple 账户说明](https://developer.apple.com/help/account/basics/about-your-developer-account) 和工具实际提示为准，到期需要续签。不要上传凭据、证书或描述文件。

## 开发与安全

- 默认零预选。收藏、最近编辑、较新拍摄时间和稳定 ID 依次决定建议保留项。可手动选它。若整组全选，还要对该组单独二次确认。每批最多 500 项，确认页按选中项列出收藏、共享图库和近 7 天的数量。转换须先验证副本，联系人合并须先备份。预计大小与前后观测的可用量变化分开展示，后者可能为负。
- 反重力调度员统筹，Grok 负责需求与验收，ChatGPT 负责技术方案与主开发，Claude 独立评审与测试。写审分离，作者不自批。
- 每次推送和 PR 自动运行 [Linux 测试](.github/workflows/ci-linux.yml)。私仓可能消耗 GitHub Actions 所含额度，超额可能收费，详见 [GitHub 计费说明](https://docs.github.com/en/billing/concepts/product-billing/github-actions)。[macOS 未签名打包](.github/workflows/build-ios-unsigned.yml) 仅按需获授权后手动运行。Windows 开发的 App 层 PR 合并前还需要同一提交的 Release 编译与验包证据。

设计细节见 [架构](docs/ARCHITECTURE.md)，开发与验收流程见 [贡献指南](CONTRIBUTING.md)。

# iPhone 空间清理

面向 iOS 16.0 及以上版本的个人自签工具，使用原生 Swift 和 SwiftUI，无需越狱。当前为 V0.3 Slice 3。App 流程仍须用同一提交的 Release 包和真机验收。

| 入口 | 现在能用 | 后续计划 |
| --- | --- | --- |
| 空间总览 | 本机总容量、可用空间、最近扫描的分类估算、前后对比和本机历史 | 核对重签后的存档 |
| 相册 | 截图、录屏、大视频、相似照片、模糊与过暗照片、Live Photo 瘦身。录屏和大视频可单条压缩 | 验证大小读取、筛选阈值、转换与回读 |
| 缓存向导 | 微信、QQ、抖音、小红书、Safari、哔哩哔哩、淘宝、快手和 iOS 系统数据排查，支持前后测量 | 按真机菜单校订路径 |
| 更多工具 | 授权文件夹、通讯录、日历。安装可选扩展时另有短信过滤 | 核验权限、覆盖安装与扩展共享 |

默认包不包含扩展。通讯录与日历只在用户主动进入相应工具并请求后申请权限。短信扩展只对系统交给它的新消息作离线判断。

## 复核一个文件夹

1. 打开「更多工具 → 授权文件夹清理」，通过系统选择器选择一个目录。仅使用系统书签恢复授权，之后也需手动发起扫描。书签失效或权限被撤销时，请重新选择。
2. 大文件按实际大小降序排列，未知单列。仅对同大小且可核实在本机的文件分块计算 SHA-256。隐藏项、链接和特殊文件跳过，云端占位或信息不足的文件不能勾选。两个列表共用一份勾选，默认全不选。请先备份重要文件。
3. 每批最多 500 项，手动选中整个重复组后须逐组确认。满 20 项或 500 MB 还要再次确认。**程序删除可能永久丢失。若位于 iCloud Drive，删除会同步移除所有设备上的副本。** 文件大小不能保证等量释放本机空间。
4. 复核时会重新扫描。即使只有未选文件发生变化，原确认也会失效，请重新扫描并确认。整批预检失败不删除。执行中遇到变化、撤权或取消就停止后续操作，已删除的文件无法撤回。
5. 操作中断时，空间总览按确认顺序列出相对于所选文件夹的路径和各项状态。请到「文件」手动核对，状态未知的项可能已删除。旧版日志只能显示序号和状态。核对成功后清除中断日志，本次不生成空间记录。App 不会自动重试。测试请只用专门新建的临时样本。

## 复核一批照片

1. 从「相册」或总览进入某一类别。点「允许访问照片」才请求读写权限。只允许部分照片时，可用「管理所选照片」调整范围。仅统计已授权的照片。
2. 点「开始扫描」。截图和录屏可按时间或大小排序，截图可全选。大视频包括短视频和录屏，按原件大小降序排列，未知排在已知之后。录屏只列系统标记的视频，导入或转码后可能漏检。模糊与过暗按拍摄时间从新到旧排列，仅用本机缩略图打分。未评分项单列，切换分段会清空勾选并重新扫描。相似照片只在批内比较，跨批可能漏分。不同类别可能重叠，体积不能相加。不会主动下载原件。停止时保留完成的批次，开始新扫描会替换上次结果。
3. 手动选择后点「复核并移入最近删除」，每次最多 500 项，超限请减少勾选。整组全选须逐组点「仍然全部移入」。达到 20 项或本机预计释放达到 500 MB 时还有一页确认。检查收藏、近 7 天和共享风险，无法确认共享图库归属时请先到系统「照片」核实，移入共享图库项目会影响所有参与者。
4. 本 App 确认后系统可能再次询问。取消不新增成功记录。图库或权限变化后请重新勾选、复核。移入的是整个资源。iCloud 照片会同步到其他设备，仅云端项目主要影响 iCloud 空间。系统「最近删除」通常保留约 30 天，期间仍可能占空间。能否恢复取决于系统，本 App 不永久删除或清空「最近删除」。
5. 成功后到总览核对记录。本机估算只包括已知大小且确认在本机的原件。编辑版本及多原件位置可能无法确认。若出现中断提示，先到系统「照片」核对。App 不会自动续删。真机验收仅用新建的测试素材，见[验收清单](docs/ACCEPTANCE_CHECKLIST.md)。

## 另存一份视频或静态图

1. 从录屏或大视频的单条操作点「压缩」，选择省空间、均衡或清晰。默认均衡，最高 720p。HDR、杜比视界、慢动作和电影效果会跳过。静态图从「Live Photo 瘦身」点「导出静态图」，保留当前画面。删除实况原件会失去动态效果、声音和编辑记录。
2. 只处理已核实在本机、大小已知的原件。写入相册前可取消。提交后请等待回执，若提示回读失败，请到系统「照片」手动检查副本，App 不自动删除。
3. 对比后可保留两份。若另选移入原件，还须核对两份资产并确认。原件达到 500 MB 时会再确认一次。只有原件确实移入「最近删除」才记成功。预计净省按原件减副本计算，副本较大时记 0。实测可用空间变化单列。中断后请先检查总览提示。真机步骤见 [V0.2 验收清单](docs/V0.2_ACCEPTANCE_CHECKLIST.md)。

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

与 CI 一致的完整检查见[贡献指南](CONTRIBUTING.md)，包含导入限制和 100% 生产源码可执行行覆盖率。`bash Scripts/verify-core.sh` 另用 Linux Swift 解析 App 语法，以模拟容量和临时目录验证实际存档、文件遍历、分块读取、非递归删除和中断回执。SwiftUI 类型检查、系统文件协调与书签、设备读数、隐私清单入包、真机操作及签名仍需独立验证。

## 生成工程与自签安装

在装有 Xcode 15 或更新版本的 Mac 上，从仓库根目录执行以下命令。首次使用需安装 [XcodeGen](https://github.com/yonaskolb/XcodeGen)，复现手动工作流时使用 [2.49.1](https://github.com/yonaskolb/XcodeGen/releases/tag/2.49.1)。

```sh
brew install xcodegen
xcodegen generate --spec project.yml
open iPhoneCleaner.xcodeproj
```

1. 选中 `iPhoneCleaner` scheme。可先选择 iOS 16+ 模拟器运行，检查四个标签页与向导详情。
2. 真机自签时在本机新建 `Config/App.local.xcconfig`，写入一行 `PRODUCT_BUNDLE_IDENTIFIER = com.yourname.iphonecleaner`，替换为自己的唯一值并长期沿用。此文件已被 Git 忽略，重新生成工程仍保留。缺少本机配置时，Debug 和 Release 都使用 [默认值](Config/App.xcconfig)。连接自己的 iPhone，在 Xcode 添加 Apple 账户，在主 target 的 Signing & Capabilities 中选择自动签名和自己的 Team，按提示启用开发者模式并运行。
3. 也可将已获授权构建的 `iPhoneCleaner-unsigned.ipa` 从 artifact 中解压，导入 [AltStore Classic](https://faq.altstore.io/altstore-classic/your-altstore)、[SideStore](https://sidestore.io/) 或 [Sideloadly](https://sideloadly.io/) 在本机重签安装。未签名包不能直接安装。使用 Xcode 时从源码构建。

默认仅有主 App，无扩展，不额外占用 App ID。签名期限、设备及 App ID 限额以 [Apple 账户说明](https://developer.apple.com/help/account/basics/about-your-developer-account) 和工具实际提示为准，到期需要续签。不要上传凭据、证书或描述文件。

## 可选短信过滤与真机验收

在同一提交上，经授权手动运行 **iOS unsigned IPA**。本地从源码生成时，替换上面命令中的规格文件。两种构建都沿用同一主 App Bundle ID。

| `include_sms_extension` | XcodeGen 规格 | 下载的 artifact | 解压得到 |
| --- | --- | --- | --- |
| 不传或 `false` | `project.yml` | `iPhoneCleaner-unsigned` | `iPhoneCleaner-unsigned.ipa` |
| `true` | `project-sms.yml` | `iPhoneCleaner-with-sms-extension-unsigned` | `iPhoneCleaner-with-sms-extension-unsigned.ipa` |

**可选扩展包会额外占用 1 个 App ID，并可能占用签名工具（如 Sideloadly / AltStore）的 App 名额。** 两种未签名包都不要求 App Group。扩展包默认可以编辑本机规则，但未配置共享时不能传给扩展。

1. **M-01**　先重签默认包。检查 `Payload/iPhoneCleaner.app` 内没有 `PlugIns`。启动后「更多工具」只有授权文件夹、通讯录和日历。用隔离样本建立一条本机测量记录。
2. **M-02**　保留同一主 ID、Team 和签名身份，用可选包覆盖安装。确认重签后仍有 `PlugIns/SMSFilter.appex`，扩展 ID 是主 ID 加点和独立后缀。检查「更多工具 → 短信过滤」。若工具移除了扩展，入口应消失。若免费账号不能签发或名额不足，记录报错，继续验证默认包。
3. **配置共享**　需要支持 [App Groups](https://developer.apple.com/documentation/xcode/configuring-app-groups) 的账户和两个 App ID。使用可选规格时，在已忽略的 `Config/App.local.xcconfig` 保留原有 `PRODUCT_BUNDLE_IDENTIFIER`，另加 `SMS_APP_GROUP = group.com.yourname.iphonecleaner`，替换为自己注册的真实组。在 Xcode 分别为主 App 和 SMSFilter 的 Signing & Capabilities 添加同一个 App Group，确认两份描述文件和签名的 `com.apple.security.application-groups` 都包含该组。重新生成工程后复核本机能力设置，勿提交凭据或签名文件。
4. **重签与降级**　使用其他工具时也要在签名前将两份 Info.plist 的 `SMSAppGroupIdentifier` 同步为重签后的组名，并核对双方实际授权。只改 plist 无法获得权限。缺配置、错配或主端没有容器时，页面提示「规则还不能交给短信扩展，过滤不会生效。」主端读回一致也无法证明扩展拥有权限或系统已开启。扩展无法取得容器时放行。
5. **验证规则**　在两端共享可用时，用专门的测试发件人和关键词逐条添加、启用、停用和移除，测试白名单与黑名单冲突、预设及清空。新增默认停用。若共享失败，先在设置关闭过滤，核对本机规则再重试共享。请只用新建测试样本验证系统行为。

> 只过滤以后收到的陌生号码短信。读不到旧短信，也删不掉短信。请到「设置 → 信息 → 未知与过滤信息」里自己打开。规则只存在这台手机上。

**M-03**　保持同签名、同主 ID，不卸载，覆盖装回默认包。复核入口消失，原有历史、中断日志和其他工具仍在。再次覆盖回扩展包时核对本机规则，若显示未共享，确认内容后重试共享。更换安装目录后旧快照不能直接生效。以上均需[真机验收](docs/V0.3_ACCEPTANCE_CHECKLIST.md)。

## 开发与安全

- 默认零预选。收藏、最近编辑、较新拍摄时间和稳定 ID 依次决定建议保留项。可手动选它。若整组全选，还要对该组单独二次确认。每批最多 500 项，确认页按选中项列出收藏、共享图库和近 7 天的数量。转换须先验证副本，联系人合并须先备份。预计大小与前后观测的可用量变化分开展示，后者可能为负。
- 反重力调度员统筹，Grok 负责需求与验收，ChatGPT 负责技术方案与主开发，Claude 独立评审与测试。写审分离，作者不自批。
- 每次推送和 PR 自动运行 [Linux 测试](.github/workflows/ci-linux.yml)。私仓可能消耗 GitHub Actions 所含额度，超额可能收费，详见 [GitHub 计费说明](https://docs.github.com/en/billing/concepts/product-billing/github-actions)。[macOS 未签名打包](.github/workflows/build-ios-unsigned.yml) 仅按需获授权后手动运行。Windows 开发的 App 层 PR 合并前还需要同一提交的 Release 编译与验包证据。

设计细节见 [架构](docs/ARCHITECTURE.md)，开发与验收流程见 [贡献指南](CONTRIBUTING.md)。

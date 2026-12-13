# Phase 1 架构

原生 Swift / SwiftUI，iPhone，iOS 16.0+，个人自签，非越狱。当前只展示空状态、能力说明和手动向导。下文的授权、扫描、系统写入和扩展均为后续设计。

## 分层与数据流

| 层 | 当前职责 | 后续边界 |
| --- | --- | --- |
| `App/` 视图 | 空间总览、相册清理、缓存向导三个标签页及向导详情 | 显示权限状态、进度、候选、冲突、确认及失败原因 |
| App 用例与适配器（规划） | 暂无设备访问 | 按功能请求权限，调用系统框架，生成值类型，保存原始记录，重新验证并执行 |
| `Packages/CleanerCore` | 空间快照、媒体分组、联系人候选、复核、向导配置 | 只接受值并返回计算结果或错误，无权限、网络、持久化及删除操作 |

依赖单向从 App 指向 CleanerCore。核心只用 Swift 标准库和跨平台 Foundation。单测通过公开接口提供人工构造的输入，Linux 上从仓库根目录运行 `swift test --package-path Packages/CleanerCore --build-system native`。CI 用 `bash Scripts/verify-core.sh` 检查导入并强制全部生产源码的可执行行覆盖率为 100%，详见[贡献指南](../CONTRIBUTING.md)。SwiftUI 和系统框架由 Apple SDK 编译，另做集成与设备测试。

当前 `GuideList` 从 `CleanupGuide.all` 直接读取路径和风险提示。后续清理流程如下。

1. 用户进入具体功能后主动发起扫描。App 解释用途并按需请求最小权限，拒绝、有限授权、撤销和无数据分别展示。启动不批量请求权限。
2. 适配器只读获取授权范围内的资源，输出稳定 ID、版本与必要元数据。大批量读取可取消，避免在主线程解码，原始内容不进入日志。
3. 核心返回候选及保留建议。界面让用户逐组预览，初始不勾选。用户确认时记录选择、资源版本、权限范围和操作类型。
4. 提交前重新读取并核对资源。变化、缺失、权限不足或取消均终止。仅适配器可在复核通过后调用系统写入接口。未来执行前写入本地计划日志，逐项记录结果。按实际成功、失败、取消分别展示，操作后重新测量。发生中断时保留勾选，重新启动后提示未完成项，废弃确认，不自动续跑。

## 核心规则

- **空间**。适配器未来对同一卷读取 `volumeTotalCapacityKey` 与 `volumeAvailableCapacityForImportantUsageKey`，使用 `Int64` 字节。总量非正、可用量越界或读不到数据时显示未知。总量改变不比较。分别记录操作前后观测值。可用量差值为后测减前测，下降、持平和增加都如实展示。系统缓存与「最近删除」都会影响数字，既不能把观测差值归因于本次操作，也不能把预计大小记成已释放量。未来读取容量时按实际 API 和用途核对 [Apple 隐私清单要求](https://developer.apple.com/documentation/technotes/tn3183-adding-required-reason-api-entries-to-your-privacy-manifest)。
- **媒体**。`MediaGrouping` 拒绝无效或重复 ID。优先按同类型、同一完整内容摘要分组，跳过空白和首尾带空白的摘要。剩余照片按 ID 排序，对 64 位感知哈希逐组比较，仅加入与每个成员汉明距离均不超过 4 的首个组。单项不成组，同一项不会跨组。阈值是样例规则，最坏二次复杂度，仅供小批量预览。优先收藏，再优先确有编辑的照片（`isEdited`）。已编辑的按 `editDate` 从新到旧，未编辑的忽略该时间。再按拍摄时间 `creationDate` 从新到旧，两类时间均为已知优先、同为缺失时比较下一项，最后按稳定 ID 升序。像素数只作为快照属性。相似不证明重复，摘要也须由适配器确保算法和资源范围一致。
- **联系人**。`ContactMatching` 仅去除空格、括号和连字符，保留前导加号，要求完整的 7 至 15 位 ASCII 数字，不推断国家码，不按姓名、尾号或空号码匹配。同号只产生候选，多个号码不传递合并。整组须为同一非空容器的可写记录，跨容器、只读或容器不明时不产生该候选。展示值先去首尾空白再取并集，姓名和单位冲突并列呈现，`records` 保留完整输入原值。共用电话仍须人工判断。

### 批量删除复核（GEN-01/02/03/06、PH-07/08）

1. 所有组初始零预选。用户可手选建议保留项，只要还剩其他成员，无须整组确认。汇集所有组和原始选择数组，`DeletionReview` 先验证成员与选择各自的 ID，拒绝跨组重复、空选择、未知 ID 或超过 500 项。分批需逐批确认，下一批重读重分组。选中项须有版本、可删除且来源明确，共享相簿不得进入计划。共享图库会影响所有参与者。
2. `summary` 只统计选中项目。收藏、共享图库、近 7 天分别计数，保护总数按项去重，保护提示不另弹窗。App 建立本批预览时从设备时钟注入固定的 `referenceDate`，按拍摄时间处于闭区间 [基准减 168 小时，基准] 判断近期，时间缺失或在未来不计入。复核沿用本批基准，新预览重新取时。
3. 已知大小按字节相加，溢出时中止。未知大小单列数量，全未知时已知合计为 nil。未来确认页须写明件数、约计大小、未知项、去向、同步影响、分类数量及整组风险。20 项或 500 MB 的批量提醒由后续界面处理，不能代替整组确认。
4. 用户确认摘要后才记录普通快照。每个手动全选的组都在 `summary.fullGroups` 中，只有逐组点击「仍然全部移入」才调用 `confirmEntireGroup`，凭证绑定当时整批快照及该组。重读后用 `validate(confirmedReview:fullGroupConfirmations:)` 比较。成员、属性、资源版本、授权范围标识、选择或时间基准改变都使旧确认失效，包括同数量换项、追加整组。仅顺序变化不影响结果。缺失、重复或过期的整组凭证一律拒绝。
5. 核心仅核对不可变值。未来 App 负责可信的版本及授权范围标识、真实手动交互与一次性确认生命周期，取消、重新选择或中断即销毁全部凭证。

## 系统接入边界（规划）

### 相册与媒体

- [PhotoKit](https://developer.apple.com/documentation/photos/phauthorizationstatus) 使用读写授权状态，只遍历可见资源。按 [媒体子类型](https://developer.apple.com/documentation/photos/phassetmediasubtype) 区分截图、录屏和实况照片。按可核实的字节数降序列出大视频，未知大小单列。有限授权时标注「仅统计已授权的照片」。
- **资源大小（PH-04/05）**。仅在未来的系统适配层用单独函数处理。编译 SDK 提供声明且运行时可用时，优先读取公开的 [PHAssetResource.dataSize](https://developer.apple.com/documentation/photos/phassetresource/datasize-5lxva)（Apple 标注 iOS 27.0 起）。**仅 iOS 16–18** 允许只读 `PHAssetResource.value(forKey: "fileSize")` 兜底。该键未公开，可能随系统变化或失效。不支持或无法先确认能安全访问时不得盲调，Swift 的 [do/catch 不能捕获 Objective-C 异常](https://developer.apple.com/documentation/swift/handling-cocoa-errors-in-swift)，包括 `NSUndefinedKeyException`。其他版本不走此兜底。
- 无可用接口、安全性不明、返回 nil、类型错误或数值无效时标「大小未知」，不计零、不按像素或时长猜测。读取大小绝不触发下载。本地、仅云端和位置不明的资源须分开说明，资源字节数不代表本机能回收的空间。此处只约定策略，本阶段没有 KVC、Objective-C 或设备访问代码。
- 重复检测对完整资源计算一致的内容摘要，实况照片需覆盖静态图和配对视频。相似检测可对缩略图计算感知哈希，或用 [Vision 特征距离](https://developer.apple.com/documentation/vision/analyzing-image-similarity-with-feature-print) 复核。Vision 特征向量与核心的 64 位哈希分别处理。
- Live Photo 静态化只新建静态资源，明确提示会丢失动态画面与声音。图像压缩使用 Image I/O，视频转码使用 [AVFoundation](https://developer.apple.com/documentation/avfoundation/avassetexportsession)。检查工作空间后写出新副本，待保存成功后按新 ID 回读，确认与原件不同、能解码或播放，核对尺寸、时长、声音、方向与预期大小。失败、取消、节省不足或无法核实都保留原件。
- 核验副本后展示对比，删除原件需要另一次明确确认，并复核原件与新副本。分组删除也须逐组复核。仅此后可在 `PHPhotoLibrary.performChanges` 中调用 [PHAssetChangeRequest.deleteAssets](https://developer.apple.com/documentation/photos/phassetchangerequest)，尊重系统确认与回调。删除通常进入[最近删除](https://support.apple.com/zh-cn/104967)，iCloud 照片可能同步删除其他设备上的内容。不自动清空，不承诺即时释放或一定可恢复。

### 联系人、日历和文件

- **Contacts**。获得授权后以 `unifyResults = false` 获取原始记录。不同候选可能重叠，例如 A/B 和 B/C，故每次合并前都要逐个重读、重新核对容器、可写性、字段和授权，不能复用第一次合并前的快照。用 [CNContactVCardSerialization](https://developer.apple.com/documentation/contacts/cncontactvcardserialization) 导出 `.vcf` 到用户选择的位置，回读核验数量与关键字段。匹配投影不用于覆盖源记录。保留标签、多值字段及未建模内容，备份不完整、字段无法保留或冲突未决时停止。确认合并预览后再写入并回读，不自动删除来源。自签不读取或备份备注，明确提醒用户手动核对来源。
- **EventKit**。iOS 16 按事件类型申请访问，iOS 17 起读取已有事件须按 [EventKit 授权变更](https://developer.apple.com/documentation/technotes/tn3153-adopting-api-changes-for-eventkit-in-ios-macos-and-watchos) 申请完整访问。订阅日历或 `allowsContentModifications == false` 的日历只读，提示在系统日历中自行管理。按时区和结束时间筛选已过期日程，区分全天事件与重复事件的单次实例，禁止隐式改动整个系列。
- **文件**。借助[系统目录选择器](https://developer.apple.com/documentation/uikit/providing-access-to-directories) 获取用户指定的安全作用域 URL，访问成功后用 `defer` 配对释放。仅遍历所选目录，跳过符号链接和无法确认归属的路径。大文件按大小排序，重复文件先比大小，再分块摘要与内容复核。遇到权限撤销或云端未下载时明确跳过，不把同名当成重复。

### 手动缓存向导

| 应用 | 参考路径 |
| --- | --- |
| 微信 | 打开微信 → 我 → 设置 → 通用 → 存储空间 → 只清理缓存 |
| QQ | 打开 QQ → 设置 → 通用 → 存储空间 → 只清理缓存 |
| 抖音 | 打开抖音 → 我 → 菜单 → 设置 → 按页面提示清理缓存 |
| 小红书 | 打开小红书 → 我 → 设置 → 查看存储空间或清除缓存选项 |
| [Safari](https://support.apple.com/zh-cn/105082) | 打开“设置” → App（iOS 16、17 跳过）→ Safari 浏览器 → 清除历史记录与网站数据 |

参考路径未经真机核验，菜单随版本变化。提示用户保护聊天记录、文件和草稿，清除历史记录与网站数据会退出网站登录。不能越过沙盒读写其他 App 的缓存或推算其可清容量。当前配置没有 URL。未来只有经核实的公开入口才允许由用户点按跳转，校验目标并检查打开结果，失败回退文字指引。禁止私有 URL、猜测设置路径或自动执行清理。

## 工程、签名和裁剪

根目录 [project.yml](../project.yml) 是 [XcodeGen 工程定义](https://github.com/yonaskolb/XcodeGen/blob/master/Docs/ProjectSpec.md)。`xcodegen generate --spec project.yml` 生成 `iPhoneCleaner.xcodeproj` 和同名 scheme。主 App 链接本地 CleanerCore，由构建设置生成 Info.plist。Debug 和 Release 共用 `Config/App.xcconfig`，可选的 `Config/App.local.xcconfig` 在末尾覆盖示例 Bundle ID，重生成工程不丢失。后续首次接入敏感能力时在同一 PR 补用途文案和对应权限测试。

默认只构建主 App，零扩展，不额外消耗 App ID。若将来需要[陌生号码短信过滤](https://developer.apple.com/documentation/identitylookup/sms-and-mms-message-filtering)，另建可选 XcodeGen 规格，单独声明实现 `ILMessageFilterExtension` 的扩展 target、独立 Bundle ID、签名及嵌入依赖。只在选择该规格时构建并嵌入，默认规格不引用扩展。该机制针对未知发件人的 SMS/MMS，不能读取历史短信、清理收件箱或处理 iMessage。

Linux 自动跑包测试。macOS 仅通过获授权的手动工作流生成工程，面向 generic iOS device 编译关闭签名的 Release，使用固定校验和的 XcodeGen 2.49.1，检查并打包 `Payload/iPhoneCleaner.app`，验证 ZIP、Info.plist、可执行文件及无 PlugIns。Windows 开发的 App 层 PR 合并前需附同一提交的手动 Release 构建和验包链接。未签名 IPA 可供 AltStore Classic、SideStore 或 Sideloadly 在本机重签。也可在 Xcode 选择个人 Team 从源码自签，详见 [安装步骤](../README.md)。密钥与描述文件留在本机。

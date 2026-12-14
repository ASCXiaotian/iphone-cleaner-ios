# Phase 1 架构

原生 Swift / SwiftUI，iPhone，iOS 16.0+，个人自签，非越狱。V0.1 Slice 1 已接入本机卷容量、手动测量和五份缓存向导。相册页保持未扫描状态。授权、媒体扫描、系统数据修改和扩展均为后续设计。

## 分层与数据流

| 层 | 当前职责 | 后续边界 |
| --- | --- | --- |
| `App/` 视图 | 空间总览、相册清理、缓存向导三个标签页及向导详情 | 显示权限状态、进度、候选、冲突、确认及失败原因 |
| App 用例与适配器 | 读取卷容量，按用户操作持久化测量，尝试打开指定应用 | 按功能请求权限，调用系统框架，生成值类型，保存原始记录，重新验证并执行 |
| `Packages/CleanerCore` | 快照校验、差值与格式化、历史状态和编解码、媒体分组、联系人候选、批量复核、向导配置 | 无权限、网络、文件位置及删除操作 |

依赖单向从 App 指向 CleanerCore。核心只用 Swift 标准库和跨平台 Foundation。单测通过公开接口提供人工构造的输入，Linux 上从仓库根目录运行 `swift test --package-path Packages/CleanerCore --build-system native`。CI 用 `bash Scripts/verify-core.sh` 检查导入并强制全部生产源码的可执行行覆盖率为 100%，详见[贡献指南](../CONTRIBUTING.md)。SwiftUI 和系统框架由 Apple SDK 编译，另做集成与设备测试。

## 空间测量与本地历史（SB-01/02/04、I-07）

- App 级 `StorageModel` 在三个标签页和所有导航层级共享读数、历史与恢复状态。操作反馈只在发起测量的来源显示。总览出现、手动刷新和回到前台只更新读数，不结束测量。`MeasurementService` 在独立 actor 上串行执行采样及文件操作，校验或保存失败后重新采样，读取本身失败才显示容量不可用。界面在等待时禁用操作，期间收到的刷新请求合并后处理。
- `DataVolume` 每次新建沙盒主目录 URL 并移除资源缓存，一次读取 `volumeTotalCapacityKey` 和 `volumeAvailableCapacityForImportantUsageKey`。统一使用同一数据卷、同一口径的 `Int64` 字节。总量非正、可用量越界、采样时间无效或读取失败均不展示旧读数。十进制显示截取最多两位小数，标注「约」。与系统设置的结果可能不同。
- 用户从总览或某一向导开始后，只允许一个待完成项。前快照、来源与 UUID 一起落盘。只有对应入口显式完成时再采样，时间须递增且总量相同。放弃须确认，不新增历史。系统回收进程后恢复前快照，仍需主动完成。手动测量无法核实删除项数和预计释放量，界面明确说明，不记录虚构的零值。
- `SpaceHistory` 以完成时间倒序存储。每条变化为后测可用量减前测，增减和零都保留。合计只包含各测量区间，忽略区间之间的变化，溢出时保留明细并提示。系统缓存和「最近删除」都会影响数字，不能把变化归因于本次操作。
- `HistoryFile` 每次启动解析 Application Support 下的 `SpaceMeasurements/history.json`，目录按需创建并排除系统备份。版本 1 存档包含记录及可空的待完成项，解码时复验容量、时间、顺序和唯一性。首次无存档、无备份时为空历史。写前再次比对磁盘内容，副本原子落盘成功才发布。同一 Bundle ID 同签名身份覆盖安装后能否读回，需真机按 I-07 验收。
- 文件丢失、读取或权限错误、存档版本不支持均不提供损坏重置。仅当完整读出后解码或数据校验失败，才允许用户选择「备份损坏文件并重新开始」。取消、重新载入及回前台均不移动或覆盖原件。二次确认后，actor 消耗一次性凭证，复验文件编号、原始字节和损坏状态，将原件改名为同目录的 `history.corrupt-<UUID>.json`。备份失败立即停止。备份成功后把空的版本 1 存档写入临时文件，再用同目录硬链接原子发布，目标已存在时失败。若初始化失败或中断，保留备份，用户可重试创建空历史或重新载入已有文件。
- [Apple 磁盘空间用途](https://developer.apple.com/documentation/bundleresources/app-privacy-configuration/nsprivacyaccessedapitypes/nsprivacyaccessedapitype)仅用于本机展示及本地历史对比。`project.yml` 把 `Config/PrivacyInfo.xcprivacy` 显式加入主应用 Copy Bundle Resources，声明 `NSPrivacyAccessedAPICategoryDiskSpace` 的 `85F4.1`。容量与派生值不离开本机，验包时检查 `.app/PrivacyInfo.xcprivacy`。

## 后续清理流程

1. 用户进入具体功能后主动发起扫描。App 解释用途并按需请求最小权限，拒绝、有限授权、撤销和无数据分别展示。启动不批量请求权限。
2. 适配器只读获取授权范围内的资源，输出稳定 ID、版本与必要元数据。大批量读取可取消，避免在主线程解码，原始内容不进入日志。
3. 核心返回候选及保留建议。界面让用户逐组预览，初始不勾选。用户确认时记录选择、资源版本、权限范围和操作类型。
4. 提交前重新读取并核对资源。变化、缺失、权限不足或取消均终止。仅适配器可在复核通过后调用系统写入接口。未来执行前写入本地计划日志，逐项记录结果。按实际成功、失败、取消分别展示，操作后重新测量。发生中断时保留勾选，重新启动后提示未完成项，废弃确认，不自动续跑。

## 核心规则

- **空间**。当前口径见上文。后续相册的预计大小须与实测可用量变化分开，不能把预计大小记成已释放量。
- **媒体**。`MediaGrouping` 拒绝无效或重复 ID。优先按同类型、同一完整内容摘要分组，跳过空白和首尾带空白的摘要。剩余照片按 ID 排序，对 64 位感知哈希逐组比较，仅加入与每个成员汉明距离均不超过 4 的首个组。单项不成组，同一项不会跨组。阈值是样例规则，最坏二次复杂度，仅供小批量预览。优先收藏，再优先确有编辑的照片（`isEdited`）。已编辑的按 `editDate` 从新到旧，未编辑的忽略该时间。再按拍摄时间 `creationDate` 从新到旧，两类时间均为已知优先、同为缺失时比较下一项，最后按稳定 ID 升序。像素数只作为快照属性。相似不证明重复，摘要也须由适配器确保算法和资源范围一致。
- **联系人**。`ContactMatching` 仅去除空格、括号和连字符，保留前导加号，要求完整的 7 至 15 位 ASCII 数字，不推断国家码，不按姓名、尾号或空号码匹配。同号只产生候选，多个号码不传递合并。整组须为同一非空容器的可写记录，跨容器、只读或容器不明时不产生该候选。展示值先去首尾空白再取并集，姓名和单位冲突并列呈现，`records` 保留完整输入原值。共用电话仍须人工判断。

### 批量删除复核（GEN-01/02/03/06、PH-07/08）

截图、大视频列表与相似照片分组是独立入口。从列表删除时，即使所选项目恰好覆盖某个相似组，也不触发整组确认，这是预期行为。从分组入口手动全选时仍须逐组二次确认。

1. 分组与不分组列表都零预选。截图和大视频通过 `DeletionReview(list:items:…)` 传入对应媒体类型的原始扫描列表，不接受带分组摘要或感知哈希的成员。分组必须走 `init(groups:…)`，不能拆组送进列表。两者共享私有校验入口，绑定列表种类、全部候选属性、分组与选择。拒绝无效或重复 ID、空选择、未知 ID 或超过 500 项。选中项须有有效版本、可删除且来源明确，共享相簿不得进入计划。共享图库会影响所有参与者。手选建议保留项后仍有其他成员时，无须整组确认。分批需逐批确认，下一批重读候选。
2. `summary` 只统计选中项目。收藏、共享图库、近 7 天分别计数，保护总数按项去重，保护提示不另弹窗。App 建立本批预览时从设备时钟注入固定的 `referenceDate`，按拍摄时间处于闭区间 [基准减 168 小时，基准] 判断近期，时间缺失或在未来不计入。复核沿用本批基准，新预览重新取时。
3. 已知大小按字节相加，溢出时中止。未知大小单列数量，全未知时已知合计为 nil。未来确认页须写明件数、约计大小、未知项、去向、同步影响、分类数量及整组风险。20 项或 500 MB 的批量提醒由后续界面处理，不能代替整组确认。
4. 用户确认摘要后才记录普通快照。每个手动全选的组都在 `summary.fullGroups` 中，只有逐组点击「仍然全部移入」才调用 `confirmEntireGroup`，凭证绑定当时整批快照及该组。重读后用 `validate(confirmedReview:fullGroupConfirmations:)` 比较。成员、属性、资源版本、授权范围标识、选择或时间基准改变都使旧确认失效，包括同数量换项、追加整组。仅顺序变化不影响结果。缺失、重复或过期的整组凭证一律拒绝。
5. 核心仅核对不可变值。未来 App 负责可信的版本及授权范围标识、真实手动交互与一次性确认生命周期，取消、重新选择或中断即销毁全部凭证。

## 系统接入边界（规划）

### 相册与媒体

- [PhotoKit](https://developer.apple.com/documentation/photos/phauthorizationstatus) 使用读写授权状态，只遍历可见资源。按 [媒体子类型](https://developer.apple.com/documentation/photos/phassetmediasubtype) 区分截图、录屏和实况照片。按可核实的字节数降序列出大视频，未知大小单列。有限授权时标注「仅统计已授权的照片」。
- **资源大小（PH-04/05）**。仅在未来的系统适配层用单独函数处理。编译 SDK 提供声明且运行时可用时优先读取公开的 [PHAssetResource.dataSize](https://developer.apple.com/documentation/photos/phassetresource/datasize-5lxva)。公开 API 可用但读不到有效值时显示「大小未知」，不转用 KVC。只有系统尚不支持该 API（包括 iOS 16–18 和 iOS 26），且能预先确认安全访问时，才允许只读 `PHAssetResource.value(forKey: "fileSize")` 兜底。旧 SDK 未声明属性本身不能证明运行系统不支持。该键未公开，可能随系统变化或失效。Swift 的 [do/catch 不能捕获 Objective-C 异常](https://developer.apple.com/documentation/swift/handling-cocoa-errors-in-swift)，包括 `NSUndefinedKeyException`，不得盲调。
- 无可用接口、安全性不明、返回 nil、类型错误或数值无效时标「大小未知」，不计零、不按像素或时长猜测。任一必要资源大小未知，整项不计入预计释放。读取大小绝不触发下载。本地、仅云端和位置不明的资源须分开说明，资源字节数不代表本机能回收的空间。本阶段没有 PhotoKit 或 KVC 接入。
- 重复检测对完整资源计算一致的内容摘要，实况照片需覆盖静态图和配对视频。相似检测可对缩略图计算感知哈希，或用 [Vision 特征距离](https://developer.apple.com/documentation/vision/analyzing-image-similarity-with-feature-print) 复核。Vision 特征向量与核心的 64 位哈希分别处理。
- Live Photo 静态化只新建静态资源，明确提示会丢失动态画面与声音。图像压缩使用 Image I/O，视频转码使用 [AVFoundation](https://developer.apple.com/documentation/avfoundation/avassetexportsession)。检查工作空间后写出新副本，待保存成功后按新 ID 回读，确认与原件不同、能解码或播放，核对尺寸、时长、声音、方向与预期大小。失败、取消、节省不足或无法核实都保留原件。
- 核验副本后展示对比，删除原件需要另一次明确确认，并复核原件与新副本。分组删除也须逐组复核。仅此后可在 `PHPhotoLibrary.performChanges` 中调用 [PHAssetChangeRequest.deleteAssets](https://developer.apple.com/documentation/photos/phassetchangerequest)，尊重系统确认与回调。删除通常进入[最近删除](https://support.apple.com/zh-cn/104967)，iCloud 照片可能同步删除其他设备上的内容。不自动清空，不承诺即时释放或一定可恢复。

### 联系人、日历和文件

- **Contacts**。获得授权后以 `unifyResults = false` 获取原始记录。不同候选可能重叠，例如 A/B 和 B/C，故每次合并前都要逐个重读、重新核对容器、可写性、字段和授权，不能复用第一次合并前的快照。用 [CNContactVCardSerialization](https://developer.apple.com/documentation/contacts/cncontactvcardserialization) 导出 `.vcf` 到用户选择的位置，回读核验数量与关键字段。匹配投影不用于覆盖源记录。保留标签、多值字段及未建模内容，备份不完整、字段无法保留或冲突未决时停止。确认合并预览后再写入并回读，不自动删除来源。自签不读取或备份备注，明确提醒用户手动核对来源。
- **EventKit**。iOS 16 按事件类型申请访问，iOS 17 起读取已有事件须按 [EventKit 授权变更](https://developer.apple.com/documentation/technotes/tn3153-adopting-api-changes-for-eventkit-in-ios-macos-and-watchos) 申请完整访问。订阅日历或 `allowsContentModifications == false` 的日历只读，提示在系统日历中自行管理。按时区和结束时间筛选已过期日程，区分全天事件与重复事件的单次实例，禁止隐式改动整个系列。
- **文件**。借助[系统目录选择器](https://developer.apple.com/documentation/uikit/providing-access-to-directories) 获取用户指定的安全作用域 URL，访问成功后用 `defer` 配对释放。仅遍历所选目录，跳过符号链接和无法确认归属的路径。大文件按大小排序，重复文件先比大小，再分块摘要与内容复核。遇到权限撤销或云端未下载时明确跳过，不把同名当成重复。

## 手动缓存向导（已接入）

| 应用 | 参考路径 |
| --- | --- |
| 微信 | 打开微信 → 我 → 设置 → 通用 → 存储空间 → 只清理缓存 |
| QQ | 打开 QQ → 设置 → 通用 → 存储空间 → 只清理缓存 |
| 抖音 | 打开抖音 → 我 → 菜单 → 设置 → 按页面提示清理缓存 |
| 小红书 | 打开小红书 → 我 → 设置 → 查看存储空间或清除缓存选项 |
| [Safari](https://support.apple.com/zh-cn/105082) | 打开“设置” → App（iOS 16、17 跳过）→ Safari 浏览器 → 清除历史记录与网站数据 |

参考路径未经真机核验，菜单随版本变化。步骤默认展示，风险区折叠，提示保护聊天记录、文件和草稿，说明 Safari 清除历史记录与网站数据会退出网站登录。不能越过沙盒读写其他 App 的缓存或推算其可清容量。按 PRD §7.6，只有用户点按后才用 SwiftUI `openURL` 尝试打开微信、QQ、抖音、小红书的固定 Scheme，不带参数、不探测安装状态。失败提示并保留操作路径。Safari 只给步骤。跳转不写记录，禁止私有设置 URL 和自动执行清理。

## 工程、签名和裁剪

根目录 [project.yml](../project.yml) 是 [XcodeGen 工程定义](https://github.com/yonaskolb/XcodeGen/blob/master/Docs/ProjectSpec.md)。`xcodegen generate --spec project.yml` 生成 `iPhoneCleaner.xcodeproj` 和同名 scheme。主 App 链接本地 CleanerCore，由构建设置生成 Info.plist。Debug 和 Release 共用 `Config/App.xcconfig`，可选的 `Config/App.local.xcconfig` 在末尾覆盖示例 Bundle ID，重生成工程不丢失。后续首次接入敏感能力时在同一 PR 补用途文案和对应权限测试。

默认只构建主 App，零扩展，不额外消耗 App ID。若将来需要[陌生号码短信过滤](https://developer.apple.com/documentation/identitylookup/sms-and-mms-message-filtering)，另建可选 XcodeGen 规格，单独声明实现 `ILMessageFilterExtension` 的扩展 target、独立 Bundle ID、签名及嵌入依赖。只在选择该规格时构建并嵌入，默认规格不引用扩展。该机制针对未知发件人的 SMS/MMS，不能读取历史短信、清理收件箱或处理 iMessage。

Linux 自动跑包测试。macOS 仅通过获授权的手动工作流生成工程，面向 generic iOS device 编译关闭签名的 Release，使用固定校验和的 XcodeGen 2.49.1，检查并打包 `Payload/iPhoneCleaner.app`，验证 ZIP、Info.plist、可执行文件及无 PlugIns。上传前要求暂存的 `Payload/iPhoneCleaner.app/PrivacyInfo.xcprivacy` 是文件且通过 `plutil -lint`，再在 ZIP 条目中精确匹配该完整路径。Windows 开发的 App 层 PR 合并前需附同一提交的手动 Release 构建和验包链接。未签名 IPA 可供 AltStore Classic、SideStore 或 Sideloadly 在本机重签。也可在 Xcode 选择个人 Team 从源码自签，详见 [安装步骤](../README.md)。密钥与描述文件留在本机。

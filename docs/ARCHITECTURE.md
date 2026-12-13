# Phase 1 架构

原生 Swift / SwiftUI，iPhone，iOS 16+，个人自签，非越狱。当前只展示空状态、能力说明和手动向导。下文的授权、扫描、系统写入和扩展均为后续设计。

## 分层与数据流

| 层 | 当前职责 | 后续边界 |
| --- | --- | --- |
| `App/` 视图 | 四个标签页、向导列表和详情 | 显示权限状态、进度、候选、冲突、确认及失败原因 |
| App 用例与适配器（规划） | 暂无设备访问 | 按功能请求权限，调用系统框架，生成值类型，保存原始记录，重新验证并执行 |
| `Packages/CleanerCore` | 空间快照、媒体分组、联系人候选、复核、向导配置 | 只接受值并返回计算结果或错误，无权限、网络、持久化及删除操作 |

依赖单向从 App 指向 CleanerCore。核心只用 Swift 标准库和跨平台 Foundation。单测通过公开接口提供人工构造的输入，Linux 上从仓库根目录运行 `swift test --package-path Packages/CleanerCore`。SwiftUI 和系统框架由 Apple SDK 编译，另做集成与设备测试。

当前 `GuideList` 从 `CleanupGuide.all` 直接读取路径和风险提示。后续清理流程如下。

1. 用户进入具体功能后主动发起扫描。App 解释用途并按需请求最小权限，拒绝、有限授权、撤销和无数据分别展示。启动不批量请求权限。
2. 适配器只读获取授权范围内的资源，输出稳定 ID、版本与必要元数据。大批量读取可取消，避免在主线程解码，原始内容不进入日志。
3. 核心返回候选及保留建议。界面让用户逐组预览，初始不勾选。用户确认时记录选择、资源版本、权限范围和操作类型。
4. 提交前重新读取并核对资源。变化、缺失、权限不足或取消均终止。仅适配器可在复核通过后调用系统写入接口。按实际成功、失败、取消分别展示，操作后重新测量。

## 核心规则

- **空间**。同一卷按同一口径取总量和可用量，使用 `Int64` 字节。总量非正、可用量越界或读不到数据时显示未知。总量改变不比较。可用量差值为后测减前测，可能为负，也受系统缓存等影响。预计节省不能记成已释放空间。未来读取容量时按实际 API 和用途核对 [Apple 隐私清单要求](https://developer.apple.com/documentation/technotes/tn3183-adding-required-reason-api-entries-to-your-privacy-manifest)。
- **媒体**。`MediaGrouping` 拒绝无效或重复 ID。优先按同类型、同一完整内容摘要分组，跳过空白和首尾带空白的摘要。剩余照片按 ID 排序，对 64 位感知哈希逐组比较，仅加入与每个成员汉明距离均不超过 4 的首个组。单项不成组，同一项不会跨组。阈值是样例规则，最坏二次复杂度，仅供小批量预览。收藏优先，其次像素数降序，再按 ID 升序推荐保留。相似不证明重复，摘要也须由适配器确保算法和资源范围一致。
- **删除复核**。`DeletionReview` 只接受真实分组中的非空、无重复选择，拒绝未知 ID、保留项及整组。只有用户明确确认后，App 才保存当时的 review。用最新分组与选择重建 review，再调用 `validate(confirmedReview:)` 比较完整分组和 ID 集合。无确认或快照不同即拒绝。该值比较无法代替用户交互、版本核对或系统授权，确认不得跨操作复用。
- **联系人**。`ContactMatching` 仅去除空格、括号和连字符，保留前导加号，要求完整的 7 至 15 位 ASCII 数字，不推断国家码，不按姓名、尾号或空号码匹配。同号只产生候选，多个号码不传递合并。保留每条来源，电话和邮箱取原值并集，姓名、单位并列呈现冲突。共用电话仍须人工判断。

## 系统接入边界（规划）

### 相册与媒体

- [PhotoKit](https://developer.apple.com/documentation/photos/phauthorizationstatus) 使用读写授权状态，只遍历可见资源。按 [媒体子类型](https://developer.apple.com/documentation/photos/phassetmediasubtype) 区分截图、录屏和实况照片。按可核实的字节数降序列出大视频，未知大小单列。使用公开资源接口分块读取，云端原件下载前提示流量与等待，不用私有 KVC 取大小。
- 重复检测对完整资源计算一致的内容摘要，实况照片需覆盖静态图和配对视频。相似检测可对缩略图计算感知哈希，或用 [Vision 特征距离](https://developer.apple.com/documentation/vision/analyzing-image-similarity-with-feature-print) 复核。Vision 特征向量与核心的 64 位哈希分别处理。
- Live Photo 静态化只新建静态资源，明确提示会丢失动态画面与声音。图像压缩使用 Image I/O，视频转码使用 [AVFoundation](https://developer.apple.com/documentation/avfoundation/avassetexportsession)。检查工作空间后写出新副本，待保存成功后按新 ID 回读，确认与原件不同、能解码或播放，核对尺寸、时长、声音、方向与预期大小。失败、取消、节省不足或无法核实都保留原件。
- 核验副本后展示对比，删除原件需要另一次明确确认，并复核原件与新副本。分组删除也须逐组复核。仅此后可在 `PHPhotoLibrary.performChanges` 中调用 [PHAssetChangeRequest.deleteAssets](https://developer.apple.com/documentation/photos/phassetchangerequest)，尊重系统确认与回调。删除通常进入[最近删除](https://support.apple.com/zh-cn/104967)，iCloud 照片可能同步删除其他设备上的内容。不自动清空，不承诺即时释放或一定可恢复。

### 联系人、日历和文件

- **Contacts**。获取授权后从原始联系人用 [CNContactVCardSerialization](https://developer.apple.com/documentation/contacts/cncontactvcardserialization) 导出 `.vcf` 到用户选择的位置，回读核验数量与关键字段。匹配投影不用于覆盖源记录。保留标签、多值字段及未建模内容，备份不完整、字段无法保留或冲突未决时停止。确认合并预览后再写入并回读，不自动删除来源。
- **EventKit**。iOS 16 按事件类型申请访问，iOS 17 起读取已有事件须按 [EventKit 授权变更](https://developer.apple.com/documentation/technotes/tn3153-adopting-api-changes-for-eventkit-in-ios-macos-and-watchos) 申请完整访问。订阅日历或 `allowsContentModifications == false` 的日历只读，提示在系统日历中自行管理。按时区和结束时间筛选已过期日程，区分全天事件与重复事件的单次实例，禁止隐式改动整个系列。
- **文件**。借助[系统目录选择器](https://developer.apple.com/documentation/uikit/providing-access-to-directories) 获取用户指定的安全作用域 URL，访问成功后用 `defer` 配对释放。仅遍历所选目录，跳过符号链接和无法确认归属的路径。大文件按大小排序，重复文件先比大小，再分块摘要与内容复核。遇到权限撤销或云端未下载时明确跳过，不把同名当成重复。

### 手动缓存向导

| 应用 | 参考路径 |
| --- | --- |
| 微信 | 我 → 设置 → 通用 → 存储空间 → 缓存 |
| QQ | 头像 → 设置 → 通用 → 存储空间 → 清理缓存 |
| 抖音 | 我 → 右上角菜单 → 设置 → 清理占用空间 → 缓存 |
| 小红书 | 我 → 菜单 → 设置 → 清理缓存 |
| [Safari](https://support.apple.com/zh-cn/105082) | 系统设置 → App（旧版跳过）→ Safari 浏览器 → 高级 → 网站数据 |

路径随版本变化，仅供手动查找。提示用户保护聊天记录、文件和草稿，移除网站数据可能退出登录。不能越过沙盒读写其他 App 的缓存或推算其可清容量。当前配置没有 URL。未来只有经核实的公开入口才允许由用户点按跳转，校验目标并检查打开结果，失败回退文字指引。禁止私有 URL、猜测设置路径或自动执行清理。

## 工程、签名和裁剪

根目录 [project.yml](../project.yml) 是 [XcodeGen 工程定义](https://github.com/yonaskolb/XcodeGen/blob/master/Docs/ProjectSpec.md)。`xcodegen generate --spec project.yml` 生成 `iPhoneCleaner.xcodeproj` 和同名 scheme。主 App 链接本地 CleanerCore，由构建设置生成 Info.plist。后续接入敏感能力时再补用途文案和对应权限测试。

默认只构建主 App，零扩展，不额外消耗 App ID。若将来需要[陌生号码短信过滤](https://developer.apple.com/documentation/identitylookup/sms-and-mms-message-filtering)，另建可选 XcodeGen 规格，单独声明实现 `ILMessageFilterExtension` 的扩展 target、独立 Bundle ID、签名及嵌入依赖。只在选择该规格时构建并嵌入，默认规格不引用扩展。该机制针对未知发件人的 SMS/MMS，不能读取历史短信、清理收件箱或处理 iMessage。

Linux 自动跑包测试。macOS 仅通过获授权的手动工作流生成工程，面向 generic iOS device 编译关闭签名的 Release，检查并打包 `Payload/iPhoneCleaner.app`。未签名 IPA 可供 AltStore Classic、SideStore 或 Sideloadly 在本机重签。也可在 Xcode 选择个人 Team 从源码自签，详见 [安装步骤](../README.md)。密钥与描述文件留在本机。

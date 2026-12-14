# Phase 1 架构

原生 Swift / SwiftUI，iPhone，iOS 16.0+，个人自签，非越狱。V0.3 Slice 3 在「更多工具」依次提供授权文件夹、通讯录、日历，仅在确有扩展时显示短信过滤。启动及进入总览不请求任何数据访问权。

总览按顺序保留截图、大视频、相似照片、清理向导四个入口（N-01）。相册按截图、录屏、大视频、相似照片、模糊与过暗照片、Live Photo 瘦身排列。压缩仅在录屏和大视频行内提供。

## 分层与数据流

| 层 | 当前职责 | 后续边界 |
| --- | --- | --- |
| `App/` 视图 | 空间总览、相册清理、缓存向导、更多工具四个标签页，展示权限、进度、候选、复核与执行结果 | 不直接调用写入相册接口 |
| App 用例与适配器 | 读取卷容量、持久化测量、尝试打开指定应用，按需授权，转换 PhotoKit 数据，计算 Vision 距离，重读并提交 | 平台对象不进入核心层 |
| `SMSFilter/` 可选扩展 | IdentityLookup 回调、只读共享规则、返回分类 | 不写文件、不联网、不留存查询 |
| `Packages/CleanerCore` | 快照校验、差值与格式化、历史状态和编解码、媒体分组、联系人合并、日历计划、文件判定、离线短信规则、向导配置 | 不自行申请权限、联网或读写用户文件 |

主 App 与可选扩展分别依赖 CleanerCore，各自可独立编译。核心只用 Swift 标准库和跨平台 Foundation。单测通过公开接口提供人工构造的输入，Linux 上从仓库根目录运行 `swift test --package-path Packages/CleanerCore --build-system native`。CI 用 `bash Scripts/verify-core.sh` 检查导入并强制全部生产源码的可执行行覆盖率为 100%，详见[贡献指南](../CONTRIBUTING.md)。SwiftUI 和系统框架由 Apple SDK 编译，另做集成与设备测试。

## 空间测量与本地历史（SB-01/02/04、I-07）

- App 级 `StorageModel` 在四个标签页和所有导航层级共享读数、历史与恢复状态。操作反馈只在发起测量的来源显示。总览出现、手动刷新和回到前台只更新读数，不结束测量。`MeasurementService` 在独立 actor 上串行执行采样及存档操作。文件删除期间由 `FolderWorker` 独占同一历史写入口，结束后从磁盘重载。界面在等待时禁用操作，期间收到的刷新请求合并后处理。
- `DataVolume` 每次新建沙盒主目录 URL 并移除资源缓存，一次读取 `volumeTotalCapacityKey` 和 `volumeAvailableCapacityForImportantUsageKey`。统一使用同一数据卷、同一口径的 `Int64` 字节。总量非正、可用量越界、采样时间无效或读取失败均不展示旧读数。十进制显示截取最多两位小数，标注「约」。与系统设置的结果可能不同。
- 用户从总览或某一向导开始后，只允许一个待完成项。前快照、来源与 UUID 一起落盘。只有对应入口显式完成时再采样，时间须递增且总量相同。放弃须确认，不新增历史。系统回收进程后恢复前快照，仍需主动完成。手动测量无法核实删除项数和预计释放量，界面明确说明，不记录虚构的零值。
- `SpaceHistory` 以完成时间倒序存储。每条变化为后测可用量减前测，增减和零都保留。合计只包含各测量区间，忽略区间之间的变化，溢出时保留明细并提示。系统缓存和「最近删除」都会影响数字，不能把变化归因于本次操作。
- `HistoryFile` 每次启动解析 Application Support 下的 `SpaceMeasurements/history.json`，目录按需创建并排除系统备份。版本 1 存档包含记录及可空的待完成项，解码时复验容量、时间、顺序和唯一性。首次无存档、无备份时为空历史。写前再次比对磁盘内容，副本原子落盘成功才发布。同一 Bundle ID 同签名身份覆盖安装后能否读回，需真机按 I-07 验收。
- 文件丢失、读取或权限错误、存档版本不支持均不提供损坏重置。仅当完整读出后解码或数据校验失败，才允许用户选择「备份损坏文件并重新开始」。取消、重新载入及回前台均不移动或覆盖原件。二次确认后，actor 消耗一次性凭证，复验文件编号、原始字节和损坏状态，将原件改名为同目录的 `history.corrupt-<UUID>.json`。备份失败立即停止。备份成功后把空的版本 1 存档写入临时文件，再用同目录硬链接原子发布，目标已存在时失败。若初始化失败或中断，保留备份，用户可重试创建空历史或重新载入已有文件。
- [Apple 磁盘空间用途](https://developer.apple.com/documentation/bundleresources/app-privacy-configuration/nsprivacyaccessedapitypes/nsprivacyaccessedapitype)仅用于本机展示及本地历史对比。`project.yml` 把 `Config/PrivacyInfo.xcprivacy` 显式加入主应用 Copy Bundle Resources，声明 `NSPrivacyAccessedAPICategoryDiskSpace` 的 `85F4.1`。容量与派生值不离开本机，验包时检查 `.app/PrivacyInfo.xcprivacy`。

### 中断、升级与锁屏（GEN-05/07、H-01）

- `history.json` 使用[首次解锁后可访问](https://developer.apple.com/documentation/foundation/nsdata/writingoptions/completefileprotectionuntilfirstuserauthentication)的保护等级。进行中的文件夹批次在主文件只留 UUID。相册、视频和 Live Photo 提交后的后台结算只比对及原子更新这一索引和测量数据，无须解锁敏感文件。设备重启后首次解锁前仍不可用，后台时间也不保证充足。
- `folder.json`、`contacts.json`、`calendar.json` 分别使用[完整保护](https://developer.apple.com/documentation/foundation/nsdata/writingoptions/completefileprotection)，所在目录排除系统备份。写入后检查文件保护属性及实际字节。锁屏导致回执保存失败时，保留最后可靠状态。权限不足、缺失被引用的日志、日志冲突或不可解析时阻断受影响的操作，不能按空日志覆盖。解锁、返回前台或手动刷新会重试载入，绝不重放写入。
- 旧版 `history.json` 内嵌 `folderLog` 时，先把批次单独写盘并读回复验，再比对原存档，最后原子替换主文件，绝不先放宽含路径文件的保护。中断后若两份日志一致，可继续拆分。若已结算而清理前退出，必须匹配 UUID、起始快照及逐项状态才清掉残留。索引写入前中断留下的独立日志会恢复为待核对。对没有内嵌日志、仍沿用旧保护属性的历史，成功解码后才校正属性。已确认保留的损坏原件使用完整保护。
- 通讯录和日历各只允许一批待处理。`ToolJournal` 在进程锁内校验批次的执行者，活动批次不能被总览清除。每次提交前将受影响项从「未尝试」改记为「未知」并落盘。系统标识以每批 UUID 加盐做 SHA-256，分别记录目标、来源与固定字段类别，或实例、日历与单次范围。日志不含个人字段值、事件正文、书签、导出路径或系统错误原文。总览显示备份文件随机编号、目标序号和计划字段类别，按确认顺序列出完成、失败、未知和未尝试。未知或部分完成需人工核对，清除不补记成功。整批核实完成后同一次原子写入只留下时间、批次号和数量，独立于空间差值。

## 相册事务与中断（GEN-01/05/07、D-01、S-08、V-05）

1. 用户进入具体功能后主动发起扫描。App 解释用途并按需请求最小权限，拒绝、有限授权、撤销和无数据分别展示。启动不批量请求权限。
2. 适配器只读获取授权范围内的资源，输出稳定 ID、版本与必要元数据。大批量读取可取消，避免在主线程解码，原始内容不进入日志。
3. 核心返回候选及保留建议。界面让用户逐组预览，初始不勾选。用户确认时记录选择、资源版本、权限范围和操作类型。
4. 用户确认后由 `StorageModel` 独占写入口，串行前测并原子保存 `PhotoLog`。计划包含批次 UUID、入口、前测、估算和逐个目标的加盐摘要（SHA-256，批次 UUID 作盐）。不保存照片、特征或原始 ID。预写失败零提交。兼容版本 1 的旧 JSON。相册记录独立计时，同存档内待完成的向导继续保留，时间段重叠时合计可能重复反映变化。
5. `PhotoObserver` 在获得权限后注册，撤销或模型释放时注销。在回调线程同步更新代号，主线程取消旧扫描、撤销复核与整组凭证，清除失效的界面数据。进入后台清除结果，前台重新检查。扫描代号隔离不同任务。确认期间失效时要求重选。最后复核允许用户停止。
6. `PhotoScanner.check` 离开主线程重读全部候选的位置，再取可见 ID 集、完整有序类别、已扫描部分每个对象的资格与版本。版本含修改时间、子类型、尺寸、时长、连拍和资源结构。收藏、编辑、拍摄时间等也是快照属性。各批输入及版本一致才沿用 Vision 分组，不重新推断或拆组。PhotoKit 不提供内容的原子比较写入，本地锁只保证收到通知的顺序。最终还须由系统决定是否允许整批修改。
7. `PhotoCommit` 校验确认与提交目标，最后同步检查前台、授权级别、变更代号、来源和删除能力。只请求一个整批 PhotoKit 事务。提交后通知提前到达不会撤销已提交状态，只有同一批号首个 completion 能结算。系统拒绝或失败时整批记为取消或失败，保留仍可选的勾选，重试必须重新确认。
8. 成功时后测并原子替换预写日志为一条记录。后测失败时单列整批已移入，缺少空间对比。保存失败或进程中断只读回最后可靠状态。若仅有预写日志，全批结果未知，无法从可见集消失推断已删除。总览提示用户去系统核实并显式关闭，不自动续删。损坏历史恢复期间刷新使旧确认过期并提示重试。

## 核心规则

- **空间**。相册已知原件总量、本机预计释放以及实测可用量变化分开展示。仅本机且大小已知的原件计入本机估算。
- **媒体**。`MediaGrouping` 拒绝无效或重复 ID。优先按同类型、同一完整内容摘要分组，跳过空白和首尾带空白的摘要。剩余照片按 ID 排序，对 64 位感知哈希逐组比较，仅加入与每个成员汉明距离均不超过 4 的首个组。单项不成组，同一项不会跨组。阈值是样例规则，最坏二次复杂度，仅供小批量预览。优先收藏，再优先确有编辑的照片（`isEdited`）。已编辑的按 `editDate` 从新到旧，未编辑的忽略该时间。再按拍摄时间 `creationDate` 从新到旧，两类时间均为已知优先、同为缺失时比较下一项，最后按稳定 ID 升序。像素数只作为快照属性。相似不证明重复，摘要也须由适配器确保算法和资源范围一致。
- **联系人**。`ContactMatching` 仅去除空格、括号和连字符，保留前导加号，要求完整的 7 至 15 位 ASCII 数字，不推断国家码，不按姓名、尾号或空号码匹配。同号只产生候选，多个号码不传递合并。整组须为同一非空容器内允许尝试更新的原始记录，跨容器、已知只读或受管、容器不明时不产生该候选。展示值先去首尾空白再取并集，姓名和单位冲突并列呈现，`records` 保留完整输入原值。共用电话仍须人工判断。

### 批量删除复核（GEN-01/02/03/06、PH-07/08）

截图、大视频、录屏、模糊、过暗、Live Photo 均按列表复核，模糊和过暗共用页面。从列表删除时，即使所选项目恰好覆盖某个相似组，也不触发整组确认。从分组入口手动全选时仍须逐组二次确认。

1. 分组与不分组列表都零预选。六种列表通过 `DeletionReview(list:items:…)` 传入对应媒体类型的展示候选，不接受带分组摘要或感知哈希的成员。分组必须走 `init(groups:…)`，不能拆组送进列表。两者共享私有校验入口，绑定列表种类、全部候选属性、分组与选择。拒绝无效或重复 ID、空选择、未知 ID 或超过 500 项。选中项须有有效版本、可删除且来源明确，共享相簿不得进入计划。共享图库会影响所有参与者。手选建议保留项后仍有其他成员时，无须整组确认。分批需逐批确认，下一批重读候选。
2. `summary` 只统计选中项目。收藏、共享图库、近 7 天分别计数，保护总数按项去重，保护提示不另弹窗。App 建立本批预览时从设备时钟注入固定的 `referenceDate`，按拍摄时间处于闭区间 [基准减 168 小时，基准] 判断近期，时间缺失或在未来不计入。复核沿用本批基准，新预览重新取时。
3. 已知大小按字节相加，溢出时中止。未知大小单列数量，全未知时已知合计为 nil。确认页写明件数、约计大小、未知项、去向、同步影响、分类数量及整组风险。20 项或本机预计释放达 500,000,000 字节时增加一页确认。逐组确认仍然生效。
4. 用户确认摘要后才记录普通快照。每个手动全选的组都在 `summary.fullGroups` 中，只有逐组点击「仍然全部移入」才调用 `confirmEntireGroup`，凭证绑定当时整批快照及该组。重读后用 `validate(confirmedReview:fullGroupConfirmations:)` 比较。成员、属性、资源版本、授权范围标识、选择或时间基准改变都使旧确认失效，包括同数量换项、追加整组。仅顺序变化不影响结果。缺失、重复或过期的整组凭证一律拒绝。
5. 核心仅核对不可变值。App 负责版本及授权范围标识、真实手动交互与一次性确认生命周期，取消、重新选择或中断即销毁全部凭证。

## 系统接入边界

### 相册与媒体

- **录屏**。在可见视频中只取带 [videoScreenRecording](https://developer.apple.com/documentation/photos/phassetmediasubtype/videoscreenrecording) 标记的项目，大视频仍保留全部视频。文件名、分辨率和时长都不能作为录屏证据。
- **模糊与过暗**。串行请求禁联网缩略图，保持宽高比绘制到最长边 160 像素的灰度缓冲区。按水平与垂直相邻像素绝对差的均值 ≤ 3、平均亮度 ≤ 32 分别初筛。按拍摄时间降序展示，未评分项单列可手选。位置另行核实，拿不到缩略图不推断仅云。切段取消旧扫描并换代，清空勾选。重读已扫描输入并重算分数，结果变化须重新确认。纯色和夜景可能误入，阈值待真机校准。
- [PhotoKit](https://developer.apple.com/documentation/photos/phauthorizationstatus) 使用读写授权状态，只遍历可见资源。按 [媒体子类型](https://developer.apple.com/documentation/photos/phassetmediasubtype) 区分截图、录屏和实况照片。按可核实的字节数降序列出大视频，未知大小单列。有限授权时标注「仅统计已授权的照片」。
- **来源（PH-06/07）**。仅读取 [typeUserLibrary](https://developer.apple.com/documentation/photos/phassetsourcetype/typeuserlibrary) 且可删除、未隐藏的候选。[typeCloudShared](https://developer.apple.com/documentation/photos/phassetsourcetype/typecloudshared) 是共享相簿，连同无效、混合和同步来源一律排除。[PHAsset](https://developer.apple.com/documentation/photos/phasset) 没有公开可靠的逐项 iCloud 共享图库归属标志。当前将合法用户图库记作「归属未知」，纳入保护并提示可能影响所有参与者。对确定的共享图库，核心保留单独计数和成员风险提示。有限授权可通过[系统选择器](https://developer.apple.com/documentation/photos/phphotolibrary/presentlimitedlibrarypicker(from:completionhandler:))调整。
- **资源大小（PH-04）**。唯一读取函数为 `App/PhotoBridge.m` 的 `CleanerResourceSize`。iOS 27 起 [Swift dataSize](https://developer.apple.com/documentation/photos/phassetresource/datasize-5lxva) 为 Int?，[Objective-C 声明](https://developer.apple.com/documentation/photos/phassetresource/datasize-6cf5k) 是可空 NSNumber。低版本 SDK 用相同公开签名及运行时检查，公开接口返回 nil 不降级。仅 iOS 16–18、26 等无该 API 的系统允许只读 KVC `fileSize`。实际 getter 存在、响应且签名符合才访问，另用 Objective-C 异常边界防止未定义键崩溃。该键未公开，随时可能失效。拒绝布尔、非整数、负数和超出 Int 的值。
- **原件与位置（PH-04/05/09）**。按 [资源角色](https://developer.apple.com/documentation/photos/phassetresourcetype) 统计原始照片、附加照片、Live 配对视频或原始视频。编辑渲染和调整基底不重复算。角色不确定、重复、缺少原件或任一大小未知时整项未知。只读元数据取大小。另以禁联网的原始视频请求或单原件未编辑照片的编辑输入 URL 核实位置。多原件、编辑照片、一般错误和取消按未知处理。仅系统明确指示云端或 [需要联网](https://developer.apple.com/documentation/photos/phphotoserror-swift.struct/code/networkaccessrequired) 才标仅云。缩略图不能证明原件在本机。
- **相似（PH-08）**。按拍摄时间降序和稳定 ID 划分最多 32 项一批。串行取最大 320 点目标缩略图，用 [Vision 特征](https://developer.apple.com/documentation/vision/analyzing-image-similarity-with-feature-print) 固定 revision 1 和 scaleFit，在批内按 ID 顺序加入每个成员距离均不超过 5 的第一组。阈值为初始保守经验值，需 M-06 真机校准。无全库距离矩阵，跨批可能漏分。取消保留已完成批次。跳过数包含无法取得特征或比较失败的项目。旧摘要和感知哈希路径保留给原有测试，不用于实际扫描。仅当 hasAdjustments 为真时，以 modificationDate 近似编辑时间。元数据变化也可能更新此时间，所有项目的修改时间均参与版本复核。

### 单条转换（VC-01/02/03、GEN-05）

1. `ConversionSession` 独占一次转换。用 `PHAssetResourceManager` 禁联网流式读完每份原件，Live Photo 包含配对视频。拒绝大小未知、非正或无法核实的项目。视频同时检查原片和当前版本的特殊效果。按重要用途容量预检，移动入库需 `ceil(原件字节 × 1.5) + 200_000_000` 字节。若改复制必须按两倍原件加余量重新预检，App 只走移动。
2. 在排除备份的 `SpaceMeasurements/conversion.json` 原子写入并读回操作 UUID、阶段、类型和本地原件 ID，写入成功后补记副本 ID。该短期日志独立于匿名删除历史。申请后台时间，导出到 `tmp/iPhoneCleaner-Conversion/<UUID>` 对应的 MOV 或 JPEG。视频用 [AVAssetExportSession](https://developer.apple.com/documentation/avfoundation/avassetexportsession)，Live Photo 从当前版本的全尺寸数据渲染正向静态画面。中断时等写文件的任务退出再清扫。
3. 从磁盘复读。视频用 AVURLAsset 读取轨道、验证可播放、按样本时间戳解码首中尾。静态图用 Image I/O 解码并校验像素尺寸。将实际字节、轨道、几何和解码证据交给 `ConversionReview`，视频节省不足 10% 不入库。保留临时文件字节和几何供后续复核。
4. 复核权限、可见范围、原件和版本，写入意向日志必须先落盘。主线程在同一个观察者锁内同步调用 `submitWrite()` 和 `performChanges`，带上原拍摄时间、位置和收藏状态。提交后停止接受取消。超时提示核对，系统仍可能在写，不能提前清扫。
5. 成功回执后只按占位 ID 重取并解码。核对媒体类型、尺寸、方向、元数据以及视频时长与音轨。失败保留两者。原列表仍按每次通知失效。转换允许写入后重新取观察代号，但 `ConversionScope` 只接受可见集恰好新增本次副本，确认页创建后冻结代号。
6. 单独对比、请求移入、重读两项、确认。500 MB 门槛按原件判断。失去前台即撤销未提交的删除确认。提交前再验两份资产与可见范围，`PhotoCommit` 和 `ConversionReview` 共同放行才提交唯一原件。只有系统确认移入才结算历史。版本 1 增加可选 `copyBytes`，已知原件量保留，本机预计净省最小为零。实际差值从导出前量到删除后，允许为零或负。
7. 只清扫本次普通文件，已移走视为完成。分开报告原件状态、清扫及持久化错误。每次进程启动至多清扫一次专属目录的 UUID 文件，读取上次日志并在总览提示，缺少写入或移入回执按未知处理。启动不请求照片权限，不续写、不续删。

### 通讯录、日历的用户备份

用户在系统「文件」中选择目录。`BackupDirectory` 只保留本次 URL，逐次开启和释放[安全作用域](https://developer.apple.com/documentation/uikit/providing-access-to-directories)，用 `NSFileCoordinator` 核对实际目的地。用目录描述符和独占创建写入新文件，拒绝覆盖和链接。关闭后重新打开，核对普通文件身份、长度及版本。单份超过 128 MiB 时停止核验和提交，以限制替换文件造成的内存占用。取消或失败不会自动删除用户目录中的文件，可能留下不完整备份。备份含个人信息，云端位置会按文件提供方的规则同步，用户负责保管。保护等级及排除系统备份的约束只适用于 App 私有日志。

### 通讯录（CT-01～07）

1. 只在用户主动请求时访问 Contacts。iOS 18 起区分有限访问。以 `unifyResults = false` 枚举可见原始 ID 和空卡。用[系统默认新建容器的标识](https://developer.apple.com/documentation/contacts/cncontactstore/defaultcontaineridentifier())唯一匹配实际容器，类型限本机或 [CardDAV](https://developer.apple.com/documentation/contacts/cncontainertype/carddav)，后者包括 iCloud 等服务。必须能读到变更令牌。默认标识或类型、可见集合、权限、版本变化都会使旧计划失效。不按名称猜测账户，排除非默认、Exchange、目录、未知来源及已知只读或受管记录。[CNContainer](https://developer.apple.com/documentation/contacts/cncontainer) 不提供可靠的逐账户受管或可写标志。成为候选不保证可写，系统或服务器仍可能拒绝目标更新。确认页提示 iCloud 同步和延迟，回执不明不重试。空卡只提示自行核对。
2. 用户选参与人后，按白名单字段构造脱离数据库的副本。仅在副本上检查 [vCard 所需键](https://developer.apple.com/documentation/contacts/cncontactvcardserialization/descriptorforrequiredkeys())，不向数据库请求备注键或不透明的序列化描述符。逐张用系统序列化器导出，拒绝含备注的输出。一次性 UID 绑定原卡及序列化字节，顺序不作凭证。回读时逐张解码，复核数量、标识、字段、标签和多值次数。照片、复合字段或自定义标签无法无损往返时不放行。
3. 备份通过后选择目标，逐项选择保留或写入。`ContactMergeSession` 每次只放行一组，提交前重新核对实际文件、可见集合、容器、版本及重叠分组。仅在最新原始目标的可变副本上更新用户确认的字段，禁止删除联系人。已有电话和邮箱按规范化值去重，来源原标签仍保留。写后以新读取核对目标和全部来源。已包含的对不再建议追加，已核实的冲突选择另以受完整保护的加盐版本摘要对识别。Contacts 无公开的原子版本比较写入，最后复核和提交之间仍有并发变更窗口，回读不可证实时保留待核对。

### 过期日程（CA-01～06）

1. 用户主动点击后，iOS 16 按事件类型申请访问，iOS 17 起按 [EventKit 授权变更](https://developer.apple.com/documentation/technotes/tn3153-adopting-api-changes-for-eventkit-in-ios-macos-and-watchos) 申请完全访问。仅添加不调用查询和删除。排除不可写、订阅、生日和节假日日历。用设备时区的日历运算倒推四年、90 或 180 天，按结束时刻严格小于截止值筛选，无结束时刻用开始时刻。全天取排他结束日零点，浮动时区按本机解释。实例由日历、项目标识和[原始发生时间](https://developer.apple.com/documentation/eventkit/ekevent/occurrencedate)区分。邀请单列、手选，均零预选。
2. 确认、二次确认后先落日志，再写 JSON 和单次事件 ICS。逐份按实际文件字节核验。ICS 使用新 UID、UTC 或浮动时间或全天日期，转义文本并按 UTF-8 字节折行。重复规则仅存注记，不能无损表示的提醒或时间阻断提交。原生导入只能尽力恢复单次日程，不恢复原标识、系列、参会人。App 不自动导入。
3. 独占事件库，复核范围、权限、可写性和事件内容后，仅用 `.thisEvent` 逐条暂存。无法证明保全系列例外，禁止选择以后所有实例。暂存前及全部暂存后都从所选目录重新读回并核对两份备份，提交前用独立读库再核对日程，全批只提交一次。失败、取消和成功均 [reset](https://developer.apple.com/documentation/eventkit/ekeventstore/reset()) 后丢弃旧对象并重查。reset 不撤销已提交更改。回执不明、日历不可见或同日历未选实例同时消失时不能据缺失判成功。EventKit 不提供跨库原子比较与提交，仍需真机验证账户同步和例外实例。

4. R-04 沿用确认时按实例标识固定的顺序，序号从 1 开始。两份 `Calendar-<批次号>` 文件中，JSON 的 `entries[].number` 对应每个 VEVENT 的 `X-CLEANER-NUMBER`，批次号对应 `X-CLEANER-BATCH`。首次双文件读回核验通过后，将两份文件各自的 SHA-256 按 JSON、ICS 顺序拼接并再做 SHA-256，只把这个摘要追加到完整保护的待核对日志。持久化失败不暂存。重启后用户可在总览重选原文件夹，重新核对两个文件的摘要、批次号、顺序、逐项实例和日历的加盐摘要，只在内存中显示截短的标题、开始时间和原定时间。不查询日历、不续删。旧日志或尚未绑定摘要的批次保留原序号与状态，只提供手动对照。

### 短信（P0-SG-01/02、P1-SG-03/04）

- `SMSInstallation` 从 `Bundle.main.builtInPlugInsURL` 检查 .appex、宿主 ID 前缀、扩展点、入口和可执行文件。移除扩展后入口消失。两个进程各读自己的 Info.plist 并核对另一端的 `SMSAppGroupIdentifier`。配置一致时各自请求系统容器，不用偏好设置推断扩展、权限或开关。
- 主 App 是唯一写入者。草稿保存在 Application Support 的 `SMSFilter/rules.json`，完整数据保护。共享目录为组容器内的 `<扩展 Bundle ID>/rules.json`，首次解锁后可读。两个目录均排除系统备份。测量历史和各中断日志不参与共享。主端写前核对本机原始字节，拒绝覆盖损坏、不支持或同安装下意外变化的规则。先撤回旧共享文件，再原子写入和读回草稿，最后原子发布并读回共享副本。撤回与发布间允许短暂放行。发布失败保留本机版本，无法核实结果时提示用户核对并重试。
- `SMSRules` 版本 1 校验编号、类型、长度和规范化重复项，最多 500 条，每条输入上限 512 个 UTF-8 字节。共享快照绑定组名、扩展 ID 和本次安装包父目录标识。容器无权访问、文件缺失、版本不支持、解析失败、安装范围变化或空列表都放行。覆盖安装后可重新发布原草稿，不自动恢复预设。
- 按 [Apple 的短信过滤说明](https://developer.apple.com/documentation/identitylookup/sms-and-mms-message-filtering)，只在系统交付陌生发件人的新 SMS/MMS 时读取一次规则。`ILMessageFilterQueryHandling` 回调在内存中调用 `MessageFilter`，只回复一次 allow 或 junk。优先级为发件人白名单、黑名单、关键词、高风险、博彩、营销。反诈提醒豁免预设。扩展只使用已启用的条目，不写共享目录、不延迟到网络、不记录发件人或正文，不接触旧短信或 iMessage。

### 授权文件夹（FS-01～07、GEN-01/05）

1. 通过[系统目录选择器](https://developer.apple.com/documentation/uikit/providing-access-to-directories)获得安全作用域 URL。在沙盒 Application Support 中以完整文件保护保存最小书签并排除系统备份。解析用 [withoutImplicitStartAccessing](https://developer.apple.com/documentation/foundation/nsurl/bookmarkresolutionoptions/withoutimplicitstartaccessing)，过期、解析失败、开启访问失败或撤权都要求重选。每次成功开启后以 defer 释放，覆盖整个后台 actor 调用。不保存路径兜底。[隐私清单](https://developer.apple.com/documentation/bundleresources/app-privacy-configuration/nsprivacyaccessedapitypes/nsprivacyaccessedapitypereasons)按用户选择文件元数据声明 3B52.1。
2. `NSFileCoordinator` [只协调可立即取得的元数据](https://developer.apple.com/documentation/foundation/nsfilecoordinator/readingoptions/immediatelyavailablemetadataonly)时枚举目录。原始组件、规范化结果和根必须一致。根使用 O_NOFOLLOW_ANY，子目录通过 openat 逐层禁用链接，末项用 fstatat 不跟随链接，跳过隐藏项、硬链接及特殊文件。iCloud 未下载项或无内容占位只展示。只有可核实在本机的同大小项才申请协调读取，按 256 KiB 分块算 SHA-256，检查长度及读前、读后身份版本。任一读取无法核实即停止本轮扫描。
3. 两个列表共用按身份去重的手选集合。确认页按本批顺序列出相对路径。复核时重扫并重建整个目录快照、摘要分组及计划。选中或未选文件导致快照不符时，整批不写入，提示重新扫描并确认。授权和协调失败另行提示。确认绑定本次授权、选择与整组凭证。切后台取消，后续不能沿用旧确认。最多 500 项，20 项或 500 MB 要再次确认。
4. 在协调删除回调内重查实际 URL、各级目录身份、普通文件类型、资源标识、设备号与 inode、创建和修改时间、状态变更时间、大小与云端状态。父目录由文件描述符固定，末次检查不跟随符号链接。`unlinkat(fd, name, 0)` 的 `flags = 0` 禁止删除目录，不递归，也不跟随末级链接。末次检查与系统调用之间仍有极窄的 TOCTOU 窗口。有目录写权限且不参与文件协调的进程可在其间换入同名普通文件，导致误删换入的文件。
5. 首项删除前，在 `folder.json` 中原子写入本批 UUID、前测和按确认及执行顺序排列的全部相对路径与初始状态。每项先预写「状态未知」，再执行并保存回执，任一步失败即停。日志不含授权根绝对路径或书签。路径仅用于本机人工核对，不用于恢复授权、访问文件或续删。
6. 后测或结算失败时保留最后可靠日志。重启后，空间总览按序号、状态和相对路径逐项展示，转义换行、双向控制符和反斜杠。旧日志缺少路径时明确标注文件名无法还原。核对前阻止新批次，未知项不计成功。点击「已核对」并保存成功后清除该批日志，不补记空间记录。清除失败时保留提示和阻断。正常结算只对确有已删除项且前后测可比的批次生成空间对比，保留部分完成和真实有符号差值。长期记录中的 `files` 只保留匿名状态和测量信息。

## 手动缓存向导（已接入）

| 应用 | 参考路径 |
| --- | --- |
| 微信 | 打开微信 → 我 → 设置 → 通用 → 存储空间 → 只清理缓存 |
| QQ | 打开 QQ → 设置 → 通用 → 存储空间 → 只清理缓存 |
| 抖音 | 打开抖音 → 我 → 菜单 → 设置 → 按页面提示清理缓存 |
| 小红书 | 打开小红书 → 我 → 设置 → 查看存储空间或清除缓存选项 |
| [Safari](https://support.apple.com/zh-cn/105082) | 打开“设置” → App（iOS 16、17 跳过）→ Safari 浏览器 → 清除历史记录与网站数据 |
| [哔哩哔哩](https://www.bilibili.com/opus/1037476855331946498) | 我的 → 设置 → 缓存设置，核对离线视频 |
| [淘宝版本参考](https://jingyan.baidu.com/article/86fae3466350b47c48121a0b.html) | 我的淘宝 → 设置 → 通用 → 清除缓存 |
| [快手](https://privacy.kuaishou.com/guide) | 菜单 → 设置 → 存储空间或清理缓存，以本机版本为准 |
| iOS 系统数据暴涨排查指南 | 查看[储存空间](https://support.apple.com/zh-cn/108429)、[网站数据](https://support.apple.com/zh-cn/105082)、[信息附件](https://support.apple.com/zh-cn/108922)、[语音备忘录](https://support.apple.com/zh-cn/guide/iphone/iphc9bdaee83/ios)、[未安装更新包](https://support.apple.com/zh-cn/108905)，可[重启](https://support.apple.com/zh-cn/118259)后再测。不会保证减少系统数据 |

参考路径未经真机核验，菜单随版本变化。步骤默认展示，风险区折叠，提示保护聊天记录、文件和草稿，说明 Safari 清除历史记录与网站数据会退出网站登录。不能越过沙盒读写其他 App 的缓存或推算其可清容量。按 PRD §7.6，只有用户点按后才用 SwiftUI `openURL` 尝试打开微信、QQ、抖音、小红书的固定 Scheme，不带参数、不探测安装状态。失败提示并保留操作路径。Safari 只给步骤。跳转不写记录，禁止私有设置 URL 和自动执行清理。

## 工程、签名和裁剪

根目录 [project.yml](../project.yml) 是 [XcodeGen 工程定义](https://github.com/yonaskolb/XcodeGen/blob/master/Docs/ProjectSpec.md)。`xcodegen generate --spec project.yml` 生成 `iPhoneCleaner.xcodeproj` 和同名 scheme。主 App 链接本地 CleanerCore，构建设置中的两项相册、通讯录、两项日历用途说明与 `Config/Info.plist` 的有限授权提示开关合入最终 Info.plist。Debug 和 Release 共用 `Config/App.xcconfig`，可选的 `Config/App.local.xcconfig` 在末尾覆盖示例 Bundle ID，重生成工程不丢失。Linux 对照五条原文，拒绝配置或资源覆盖以及仅添加日历、提醒事项旧版访问和完全访问三项用途键。手动验包复核最终五键原文与禁键，逐字节对比 ZIP 内的 Info.plist、隐私清单和可执行文件。

默认 `project.yml` 只构建主 App。`project-sms.yml` 叠加一个启用扩展安全 API 的 iOS 16 app-extension，依赖本地 CleanerCore，加入宿主的 PlugIns 嵌入阶段。两目标读取同一 xcconfig，扩展在 target 设置中继承主 Bundle ID 并追加 `.SMSFilter`。没有强制 entitlements。签名和共享条件见[安装步骤](../README.md)。

push 和 PR 只跑 Linux。除 XCTest 和实际临时文件外，`Scripts/verify-sms.py` 检查工程、配置、离线边界与模拟成品。获授权的手动工作流用 XcodeGen 2.49.1 和 Xcode 26.6 面向 generic iOS device 构建未签名 Release。仅 `include_sms_extension=true` 选择扩展规格。每次使用独立的 DerivedData 和暂存目录。两版均验证五条用途原文、三项禁键、隐私清单、可执行文件、ZIP 完整性及逐文件内容。默认拒绝任何 PlugIns 或扩展，扩展版只接受指定路径的一个短信扩展，并检查 ID、入口、共享配置和禁网络键。合并前须补同一提交的两份实际构建及验包证据。

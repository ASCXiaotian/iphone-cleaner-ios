# 贡献指南

## 谁负责什么

| 成员 | 职责 |
| --- | --- |
| 反重力调度员 | 统筹范围、优先级、分支协作、成本与交付 |
| Grok | 明确需求、权限边界、验收条件和复现场景 |
| ChatGPT | 技术负责人和主开发，提交实现、测试、设计说明和自检证据 |
| Claude | 独立评审与测试，复现异常并核查安全红线 |

写审分离。作者自测并处理反馈，不自批、不代替独立评审。提交 PR 后由统筹者安排验收与合并。

## 提交与复核

1. 拉取 `origin/main`，在独立功能分支开发。保持改动聚焦，不改其他人并行维护的文件。只暂存本次文件，不提交生成工程、真机数据、Apple 账户信息、签名文件或打包产物。
2. 纯算法放入 `Packages/CleanerCore`，同时更新 XCTest。SwiftUI 和系统访问留在 `App/`。工程结构改动写入根目录 `project.yml`，生成命令见 [README](README.md)。
3. 在根目录执行下列检查。没有 Swift 工具链时在 PR 说明，并核实 Linux 日志。

   ```sh
   swift test --package-path Packages/CleanerCore --build-system native
   git diff --check
   git diff --cached --check
   git diff --cached --name-only
   ```

4. 向 `main` 发起 PR，写清能力边界、风险、验证结果和未验证项。用 `gh pr checks <编号>` 查看检查，另用 `gh run list --branch <分支> --commit <完整 SHA>` 和 `gh run view <运行 ID> --log` 分别核对 push、pull_request 事件、最终提交及实际测试汇总。跳过、旧提交或没有检查均不能算通过。
5. Claude 独立检查分组稳定性、字段保护与误删风险。具备 Mac 或真机条件时，验证首次启动无授权弹窗、空间总览、相册清理、缓存向导三个标签页可达、向导能返回。相册只用新建测试素材，按验收清单复测授权收缩、D-01、系统拒绝及成功恢复。记录设备、系统版本及复现步骤，截图去除个人信息。

## Linux 检查门槛

从 Phase 1 起，所有 push 和 pull_request 都在 ubuntu-latest 内用[官方 Swift 镜像](https://github.com/docker-library/official-images/blob/master/library/swift) `swift:6.4.3-noble` 跑以下脚本。在仓库根目录选择与环境相符的一条命令即可。

```sh
# 同版 Linux 工具链
bash Scripts/verify-core.sh
# 或使用 Docker，不必在宿主安装 Swift
docker run --rm -v "$PWD:/work:ro" -w /work swift:6.4.3-noble bash Scripts/verify-core.sh
```

- `Scripts/VerifyCore.swift` 用工具链附带的 SwiftSyntax 检查 `Packages/CleanerCore/Sources/CleanerCore` 下所有 Swift 文件，包括未激活条件分支。标准库隐式可用，显式模块仅允许 Foundation。测试目标可以使用 XCTest。检查器会实际解析合法、带属性、限定导入及条件编译等样例。
- 在独立临时目录运行 `swift test --build-system native --enable-code-coverage`，只接受紧跟 `All tests` 通过行的正数 XCTest 汇总。Swift 6.4.3 默认构建方式在 WSL 临时工具链上曾漏掉全部 XCTest。该版本仍支持已弃用的 `native` 构建方式，升级镜像时须复核测试发现和产物路径。
- 用 `llvm-cov export -summary-only` 读取测试二进制及本次 profile。按完整路径逐一匹配生产源码，排除测试和生成代码。可执行行总数必须大于 0，逐文件命中数必须等于总行数（100%）。工具失败、报告空白、漏文件、重复文件或漏一行都失败。日志以 XCTest 的 `All tests` 汇总及整数命中数为准。
- 每条适用红线至少对应一个直接测试，方法按 `test_P0_PH_08_rejectsEntireGroupWithoutAcknowledgement` 命名，用下划线代替编号中的连字符。覆盖正常路径、边界和失败或中断后的拒绝路径。

## 防误删红线

- 默认不勾选。建议和执行分离，禁止后台清理。先查跨组重复及无效 ID，再校验选择。拒绝空选择、未知项目和超过 500 项的单批计划。选中建议保留项后组里仍有剩余即可继续。手动全选某组须额外逐组确认「仍然全部移入」，普通确认不能代替。
- 用户核对具体对象和后果，按所选项列明收藏、共享图库、近 7 天分类数量和去重总数。权限、资源、分组或选择改变后废弃确认。取消、失败或复核不通过时停止，不静默重试。
- 静态化与压缩必须先另存、回读核验，再单独确认是否删除原件。解释 iCloud 同步与「最近删除」限制，绝不自动清空。预计节省、实际可用量差值和操作成功数分别记录。
- 联系人合并前逐候选重读，仅处理同容器的可写记录，导出并核验 `.vcf`，保留来源与冲突字段。跳过只读日历，只处理明确授权的文件目录。禁止越过沙盒、使用私有跳转或记录私人内容。仅在系统尚不支持 `dataSize`（含 iOS 16–18 和 iOS 26）且可预先确认安全时，按[架构约束](docs/ARCHITECTURE.md)允许相册适配层只读 `fileSize` 兜底。
- 在有 PyYAML 的 Linux 根目录运行 `python3 Scripts/verify-photos.py`，验证主 target 的 Debug、Release 用途说明和负例。仅在获授权的手动验包中传入最终 Info.plist，使用 Python 标准库验证用途与有限授权提示开关。

## CI 成本闸门

优先本地快速测试。自动工作流只用 Linux，私仓可能消耗所含额度，超额可能付费。两类事件会各运行一次，请避免无意义推送与重跑。

macOS 只用于获授权的按需打包，禁止添加定时、推送、PR 或其他自动触发器。工作流进入默认分支后，按 [GitHub 手动运行说明](https://docs.github.com/en/actions/how-tos/manage-workflow-runs/manually-run-a-workflow) 选择 **iOS unsigned IPA** 和目标分支，核对提交与预算后再运行。下载 artifact 后本机自签。Linux 通过不代表 iOS 已编译或真机已验证。

App 层 PR 合并前须提供 Mac 本地 Xcode 构建或归档证据。Windows 开发时须经授权对同一提交手动完成 Release build 并附运行链接。验包检查 `Payload/iPhoneCleaner.app` 中的 Info.plist、可执行文件、无 PlugIns 和 ZIP 完整性。若默认分支尚无该工作流或没有授权，标记编译证据待补，不能用静态检查替代。

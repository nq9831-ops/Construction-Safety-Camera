# AI 交接文档

> 写给接手本项目的 AI（或新会话的模型）。生成于 2026-12-19，基线 commit `8b6ae8b`；同日下午已合并批次 E（证据链）、批次 H（自动备份/健康度/存储体检）、备份 DTO 补字段与向量重冻结、CI/脚本与 CameraScreen 拆分到 main。**状态以代码为准**——本文与代码不符时，先查代码再改本文。

## 0. 项目一句话与角色

**「施工相机·安全员」**：面向专职安全员的 iOS 施工安全影像日志。正在按 `docs/roadmap.md`（迭代总案 v2）从单人取证工具升级为「合规底座 + 证据级隐患闭环 + 数据不出内网」的项目安全管理工具，覆盖项目部下分包商安全员。

三条产品铁律（已措辞升级，见 roadmap §6）：

1. **只允许实拍 → 来源可证**：无相册选择器/导入入口（受控导入+`provenance` 标记是唯一例外路径，`.imported` 必须可见标注，项目级「严格模式」可关闭导入）；
2. **九栏目即拍摄分类**：拍摄动作内完成归类；九个内置栏目 id 不可删，`hazard`/`rectify_before`/`rectify_after` 三个 id 钉死不可改名（统计、词库、隐患流转都依赖它们）；
3. **全链路离线 → 离线优先在线增强**：核心链路（拍摄→加密→哈希→水印→导出）任何在线能力都不阻塞；增强能力（天气/地址/时间戳背书）有网自动、无网排队。

## 1. 仓库与构建（必须先会跑）

| 项 | 值 |
| --- | --- |
| 本地路径 | `/Users/hc/Documents/Construction-Safety-Camera Public` |
| 唯一远端 | `https://github.com/nq9831-ops/Construction-Safety-Camera.git`（push 直连；GitHub 443 时常抖动，失败就后台循环重试） |
| 工程生成 | `xcodegen generate`（`.xcodeproj` 不入库，project.yml 是唯一工程源） |
| 逻辑层测试 | `swift test --disable-sandbox`（当前 **CSCoreTests 492 + MacStationCoreTests 43 = 535 用例全绿**；CSCore 不含 UIKit，macOS 直跑；本机沙箱下必须加 `--disable-sandbox`；计数要看两段 xctest 汇总） |
| iOS 构建 | `xcodebuild -project ConstructionSafetyCamera.xcodeproj -scheme ConstructionSafetyCamera -destination 'platform=iOS Simulator,name=iPhone 17' build` |
| macOS 管理端 | scheme `MacStation`（`-destination 'platform=macOS'`） |
| 真机 | iPhone 17 Pro，UDID `00008150-001E15A40133C01C`；装/启：`xcrun devicectl device install/launch --device <UDID> … com.nq9831.ConstructionSafetyCamera` |
| 签名 | **免费签名 2026-12-21 到期**，续签 `-allowProvisioningUpdates`；DEVELOPMENT_TEAM 必须与 Xcode 登录账号 teamID 一致；免费 Apple ID 最多同时 3 个自签 App |
| 提交 | 中文提交信息，风格见 `git log --oneline`；所有提交推 main；commit 之前确认 `swift test` 绿 |

**真机构建注意**：scheme 方式可能静默跳过 App 目标（BUILD SUCCEEDED 但装的是旧包）——安装前核对二进制时间戳与关键符号，兜底用 `-target -sdk iphoneos`。

## 2. 当前状态（截至 2026-12-19，全部已推送）

### 2.1 已完成（2026-12-31 窗口交付，全部在 main）

| 交付 | 要点 |
| --- | --- |
| 批次 A 数据迁移 | schema 12→15 实体：`Subcontractor`(+`SubcontractorOfficer`)+`SubcontractorStaffing` 配比函数、`Hazard`(状态机 `HazardStateMachine`、编号 `HazardNumberGenerator`(`安字第 YYMMDD-NN 号`)、五要素、超期判定)、`Capture.provenance`/`subcontractorID`、`Project` 规模档位/抬头/部门名、`CategoryCatalog` 保护 API + `JGJ59Template` 幂等导入；全字段默认值轻量迁移 |
| 批次 B 隐患闭环 MVP | 确认页选 `hazard`/`rectify_before` → 分包商+时限 → `HazardFlow.issue` 建单；`HazardNoticePDFBuilder` 三联单 PDF（存根/被检/复查三页、联名红角标、水印照片+防伪二维码）；`HazardListView`/`HazardDetailView` 状态机守门流转、回复代记、`HazardPairing` 复查配对推荐（时间序+同检查项+同分包）、超期 UNUserNotificationCenter 提醒 |
| 批次 C 合规底座核心 | `Sources/CSCore/Compliance/StaffingCalculator`（建质规〔2025〕3号默认+91号文对比，每档注释标条文号）+ `ComplianceCalculatorView` 双入口 + 设置页合规日历卡（853 号令倒计时） |
| macOS 管理端 MacStation | 新 target（XcodeGen）：备份包导入(PBKDF2 解封/指纹去重/多包切换)、台账管理台(NavigationSplitView+筛选排序+大图/视频预览)、验真站(SHA-256+二维码四态结论+《校验报告》PDF)、报告工厂 v1(周报 PDF)；隐患列/分包商列经宽容读取桥点亮 |
| 备份层 | `LibrarySerializer`/`BackupLibraryPayload` 覆盖三新实体（可省略 section，**向后兼容不 bump 版本**——追加字段不加版本号是铁律）；跨设备恢复丢数据的上传路径 bug 已修（媒体必须 `files/` 前缀，规范 v1 为准） |
| 跨平台基石 | `docs/backup-format-spec-v1.md`（逐字段核对源码）+ `docs/vectors/` 五组真实加密测试向量（生成器 `csc-vectors` target）；Windows/Android/鸿蒙实现按同一组向量验收 |
| 批次 E 证据链（2026-12-19 下午） | `Sources/CSCore/Evidence/`：`EvidenceChain`/`EvidenceChainService`/`EvidenceVerificationPage`/`RFC3161TimeStamp`/`TimestampQueue`。哈希链 `H(n)=SHA256(mediaHash_n+H(n-1))` 覆盖照片+视频主媒体；存量锚点创世段；`BackupManifest.evidenceChain` 可选字段（nil 不编码、不 bump 版本）；PDF 封面链头/锚点；导出 ZIP 附 `校验说明.html`；新拍摄入库即续链（`handleCaptureStored`），备份/导出惰性兜底，恢复时本机无链状态才按 manifest 重建；RFC3161 客户端 + 无网队列 + 设置页 TSA 配置（默认 `https://freetsa.org/tsr` 公开测试服务，仅供联调非司法认可，未校验证书链签名） |
| 批次 H 数据安全（2026-12-19 下午） | `Sources/CSCore/Backup/BackupHealth.swift`（`BackupHealth`/`AutoBackupPolicy`/`StorageAudit`）；`App/Sync/AutoBackupScheduler.swift` BGProcessingTask（`com.nq9831.ConstructionSafetyCamera.autobackup`，`project.yml` info 段生成 `App/Info.plist`，已 gitignore）；设置页与图库顶部健康度提示条、存储体检；真机待验见 `docs/device-checklist.md` |
| DTO 与向量（2026-12-19 下午） | `CaptureDTO` 补 `provenance`/`subcontractorID`；`ProjectDTO` 补 `scale`/`fullTitle`/`noticePrefix`/`departmentName`/`parentCompanyTitle`；`LibraryPayload.encoded()` 加 `.sortedKeys`；`csc-vectors` 改确定性（固定 nonce 仅限向量生成器，生产加密仍随机）；`docs/vectors/` 全部重冻结，`Scripts/check-vectors.sh` 语义校验通过 |
| 关键路径测试与闭环字段修复（2026-12-19 下午） | `Tests/CSCoreTests/` 新增隐患闭环端到端、导出链路、备份往返、合规档位边界 27 例；`Tests/AppTests/HazardStatusUITests.swift` 8 例；`docs/device-checklist.md` 真机待验清单。测试暴露并已修复：`HazardDTO` 原缺整改回复（`rectificationReply`/`replyItemsRaw`）与复查结论（`reviewResult`/`reviewedAt`），跨设备恢复会丢闭环记录——已补为可省略字段并同步规范（向量 nil 不编码，无需重冻结） |
| 工程化（2026-12-19 下午） | `.github/workflows/ci.yml`（swift test / 向量校验 / 模拟器构建）；`Scripts/check-vectors.sh`、`Scripts/push-device.sh`（自动递增构建号、`-target` 构建、时间戳/符号校验防旧包）；`App/Screens/Camera/CameraScreen.swift` 拆为 5 个文件（行为不变） |

### 2.2 测试水位

`swift test --disable-sandbox` 535 全绿（CSCoreTests 492 + MacStationCoreTests 43，较合并前 397+42 净增 96）；AppTests 17 个（模拟器，`-only-testing:AppTests`；新增隐患状态展示/栏目/拍摄草稿契约 8 例）；UITests 逐屏截图+翻页回归（真机）；真机待验清单见 `docs/device-checklist.md`。

## 3. 下一步（按 roadmap §4 里程碑）

1. **已完成（2026-12-19）**：批次 E（哈希链+存量锚点+链头进 manifest/PDF 封面+校验说明页+RFC3161 客户端）、批次 H（BGProcessingTask 自动增量备份+健康度提示条+存储体检）、DTO 补字段与向量重冻结、CI/推送脚本/CameraScreen 拆分。
2. **已完成（2026-12-19 批次C余项）**：排查清单范围/内容/方法/频次 + 巡查提醒调度器；月检报告生成/签字/分享 + 3 年留存提示；180 日 3 次同类重大隐患自动倒查统计（含台账入口）；重大隐患判定表（目录从空开始，用户自行维护，**不内置未核实的法规条文**）；挂牌督办标记（纯人工，无自动化约束）；验收后 3 日报告监管部门提醒（从销号 `reviewedAt` 起算，本地通知 + 台账「标记已报告」）。
3. **2027-01-01 前剩余（853 号令余项）**：重大隐患判定表的具体条目内容——「建质规〔2024〕5号」原文多次检索未果，当前目录为空壳，需要用户提供可信来源或权威文本后逐条录入（入口：设置页「重大隐患判定表维护」）；整改后深链拍摄、拍后自动配对成闭环。
4. **待真机/实测**：`docs/device-checklist.md` 全部条目（BGProcessingTask 真机回调、TSA 联网与排队、导出说明页/PDF 封面、健康度提示条各状态、SE 宽度）；GitHub Actions 首次远程运行验证；TSA 正式服务（当前默认 `freetsa.org` 仅联调、未校验证书链签名，待询价后替换）；91 号文第三档界线按标准原件核对（公开文本 1.5 亿与「档距改 2 亿」有出入，代码注释已标）。
5. 2027 Q2：批次 D 周报/分包考核卡完备、Windows 验真器→Excel 检查表导入→内网协同站、AI3/AI4（Foundation Models 端侧文书起草）、TestFlight（待付费账号）。
6. 2027 H2：Android 拍摄端（Kotlin）→ 鸿蒙评估（ArkTS）；多平台实现都以格式规范+测试向量为契约。

**等用户输入的事**：付费开发者账号（TestFlight/CloudKit 前置）、要直连的网盘名单+开放平台密钥、分包商安全员装 App 意愿、JGJ59 表 B.1~B.19 编号的标准 PDF 原件。

## 4. 工作方式（照此执行，已被验证有效）

- **大任务用并行子代理 + 独立工作树**：`git worktree add .build-wt/<name> -b feat/<name>`，每个代理一份任务书（含：先读哪些文档/代码、硬约束「不动哪些层」、验收门槛、小步提交、不 push 不合并 main）；主会话负责复验（`swift test` + 对应 scheme 构建）→ 合并 → 推送。
- **网络不稳是常态**：子代理常被 EPIPE/EADDRNOTAVAIL 打断——任务书里写明「每完成一个可编译单元就小步提交」，断线后用 SendMessage 带 agentId 恢复并让它先 `git status` 核对半成品。
- **验收门槛**：逻辑改动 `swift test` 全绿（用例数只能增）；App 层改动加模拟器构建；相机/UI 真机项列入「真机待验清单」交给主会话/用户。
- **文档规范**（`docs/README.md`）：代码 > 文档 > 口头结论；状态以代码为准，不符时改文档；新增设计决策写进对应文档不另起一份（本交接文档是用户特别要求的例外）。

## 5. 踩坑清单（必读，全部实测复现过）

| 坑 | 处置 |
| --- | --- |
| 模拟器长时间开机媒体管线劣化 | AVAssetWriter 类单测挂起/超时（writer finished 超时、readyForMoreMediaData 不回真）→ **重启那台模拟器**即恢复；AppTests 冷启动超时+Mach -308 崩溃属同类，非代码问题 |
| SwiftData 宏坑 | 关系双向声明只在一侧写 `inverse:`（双侧会循环展开）；默认值里的 `Date.now` 必须全限定 |
| 备份媒体路径 | 上传必须 `files/` 前缀（`e8319de` 修过一次，勿回退）；manifest 结构注释/恢复用例/规范三方一致 |
| `LibraryPayload` 版本策略 | 加字段=可省略 section+`decodeIfPresent`，**不 bump 版本**；`schemaVersion` 只有结构转换时才动 |
| 字段名 | 通知单抬头字段实名是 `Project.parentCompanyTitle`/`departmentName`（早期任务书里写的 `subsidiaryHeader`/`deptName` 不存在） |
| JGJ59 | 汇总表 10 大分项+19 分项表已落模板，但表 B.1~B.19 逐一致编号公开副本不一致，待标准 PDF 原件核对 |
| 锁屏快拍三件套 | CameraCaptureIntent 必须同时编进主 App/拍摄扩展/控件三个 target；锁屏扩展必须挂 `AVCaptureEventInteraction` |
| 免费签名 | 7 天有效期、3 App 上限；真机「无法验证」先查信任设置与到期 |
| `swift test` 数字 | 输出分 XCTest（多 suite 汇总行）与 swift-testing 两段，grep 计数要全部拉出来看，别只取 tail；CSCoreTests 与 MacStationCoreTests 是两段独立汇总 |
| 本机沙箱构建 | xcodebuild 包解析/宏插件报 `sandbox-exec: sandbox_apply: Operation not permitted` → `defaults write com.apple.dt.Xcode IDEPackageSupportDisableManifestSandbox -bool YES` + `OTHER_SWIFT_FLAGS='$(inherited) -disable-sandbox'`；`swift test` 必须加 `--disable-sandbox`；需要时 Bash 传 dangerouslyDisableSandbox |
| 真机推送 | 构建号 `CURRENT_PROJECT_VERSION` **每次真机推送递增**（设置页版本可区分新包）；推荐用 `Scripts/push-device.sh`（自动 +1、`-target` 构建、时间戳/符号校验防旧包）；免费签名 2026-12-21 到期 |
| 向量确定性 | `csc-vectors` 已改确定性（固定 GCM nonce 仅限向量生成器，生产加密仍随机）+ `LibraryPayload.encoded()` `.sortedKeys`；`Scripts/check-vectors.sh` 做语义比对；重跑生成器应无 diff |
| 证据链 | 新拍摄在 `CloudBackupStore.handleCaptureStored` 即时 `sync`；备份/导出惰性兜底；恢复仅在**本机无链状态**时按 manifest `evidenceChain` 重建（不覆盖本机链）；TSA 客户端只核对 `messageImprint`/`nonce`，未校验证书链签名 |

## 6. 事实基础（调研结论，细节见 roadmap §2）

- **法规**：建质规〔2025〕3号 **已生效**（2026-03-26 起，现行配备标准，91号文废止）；国令 853 号《生产安全事故隐患排查治理条例》**2027-01-01 施行**（排查清单化/月检≥1次/报告签字存档≥3年/重大隐患五要素+验收后3日报告/180日3次同类倒查）——「如实记录、保存≥3年、不得篡改」是哈希链的法定用武之地。
- **竞品（2026-12-19 实测）**：四大空白=纯本地全链路取证/哈希自证/拍摄即分类/免费无墙单人工具；今日水印已把「照片验真」列为主推（云端 API 路线）；AI 全是 B 端付费钩子；免费版数据墙是反面教材。哈希自证叙事定位为司法存证体系的**补充层**（机会式对接可信时间戳为背书层，费用待询价）。
- **产品叙事**：合规底座（监管者语言）× 证据级闭环（水印+哈希行业空白）× 数据不出内网+端侧 AI 无限次。

## 7. 用户偏好（长期有效）

1. 中文交流、中文提交信息；推送唯一远端 main。
2. 大型多模块任务用并行子代理，不要主会话串行手写。
3. 真机可能正在被用户使用——向真机推送安装前先截图确认，在用就只装不启动。
4. 不开广告（接口保持 provider=nil）、不做团队协作云 SaaS、不做云端按次 AI（端侧 Foundation Models/Vision 优先，设备门槛如实降级）。
5. 硬约束：HIG/Apple 官方示例优先、不引第三方库、iPhone SE 宽度可用、CSCore 零 UIKit（依赖方向 App→CSCore 绝不反向）、模拟器无相机（相机项一律真机验）。
6. 每次真机推送构建号递增（`project.yml` `CURRENT_PROJECT_VERSION`），优先用 `Scripts/push-device.sh`；真机验收按 `docs/device-checklist.md` 勾选。

## 8. 相关文档索引

`docs/roadmap.md`（迭代总案 v2，**先读这个**）→ `docs/architecture.md`（三约束/分层/数据模型）→ `docs/prd.md`（需求原文，冲突以 roadmap §6 修正表为准）→ `docs/backup-format-spec-v1.md`（跨平台契约）→ `docs/ui-design.md`（UI 判据+竞品实测）→ `docs/device-checklist.md`（真机待验清单）→ `docs/development-baseline.md`（含 CI/脚本说明 §10）、`docs/apple-resources.md`。

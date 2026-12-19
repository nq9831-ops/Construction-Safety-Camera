| `majorCriteriaCheckedIds` | Array\<String\> \| null | 判定为重大隐患时勾中的判定表条目 id（`MajorHazardCriterion.id`）；留痕字段，无默认推导；`null` = 旧备份未带该键 |


| | |
|---|---|
| 规格版本 | 1（对应代码 `BackupManifest.currentFormatVersion = 1`；2026-12-19 追加分包商/安全员/隐患三个可省略 section，版本号不 bump，见 §5「版本策略」） |
| 事实来源 | `Sources/CSCore/Backup/`、`Sources/CSCore/Crypto/`、`App/Sync/CloudBackupStore.swift` |
| 读者 | macOS 管理端、Windows 验真器、Android / 鸿蒙拍摄端的格式层实现者 |
| 测试向量 | `docs/vectors/`（真实代码生成的加密样本，见本文 §9） |

> 本文档的每个参数值（迭代次数、nonce 长度、字段名、路径形态）都从仓库源码反推，源码是唯一事实。
> 读者预期用 Kotlin / C# 等语言重新实现格式层，本文不假设读者会 Swift。

---

## 1. 备份包是什么

备份包（交接包）是一个**文件夹**，不是单文件 ZIP。固定布局：

```
<备份根目录>/
  manifest.json        清单（明文 JSON，人类可读）
  library.enc          全部业务数据的密文（AES-GCM）
  key.wrap             被备份密码封装的主密钥（JSON 信封）
  files/<库内相对路径>  媒体密文（照片/视频），保持库内相对路径
```

- iOS 端通过系统「文件」App 把这个文件夹放在 iCloud 云盘或其他网盘（`FilesFolderProvider`）；
  也可以是任意 SMB/本地目录——格式层只关心上面四个条目，不关心存放介质。
- v1 不定义单文件打包。如需离线交接（U 盘等），由传输层把整个文件夹压成一个压缩包，
  解压后必须还原为上述目录布局；格式层不定义压缩容器本身。
- 恢复端按 `manifest.json` 驱动一切：先读清单，再按需取其他文件。
  三个固定文件名之外，目录里可能出现上一轮残留的多余文件，恢复端**忽略**它们。

### 1.1 已知偏差（实现方必须按本规范执行）

历史偏差已修复（commit `e8319de`）：早期 iOS 编排器曾在上传媒体文件时直接写到
`<库内相对路径>`（缺 `files/` 前缀）。现行 `CloudBackupStore.performBackup` 的
上传（`provider.upload(data:to:)`）与下载（`provider.download(from:)`）均已统一
使用 `"files/" + entry.path`，与本规范 §2 的 `files/` 布局一致，无需再修正。

`MacStation/Core/PackageIO.swift` 的 `locateMedia` 仍保留对无 `files/` 前缀旧包的
回退兼容（`files/<relPath>` 找不到时退回顶层 `<relPath>`）——这是为了不让修复前
生成的历史备份包失效，不代表当前写入路径还有这个问题。跨平台新实现只需按
`files/` 写、按 `files/` 读；是否实现旧包回退由各实现自行决定（非强制）。

---

## 2. 容器内路径约定

### 2.1 顶层条目

| 路径 | 内容 | 是否必须 | 完整性依据 |
|---|---|---|---|
| `manifest.json` | 清单，§5 | 必须 | 人眼可核对；本身无哈希、无签名（§6.3） |
| `library.enc` | 库快照密文，§7 | 必须 | AES-GCM 认证标签（篡改即解密失败） |
| `key.wrap` | 密钥封装信封，§4 | 必须 | AES-GCM 认证标签（同上） |
| `files/<relPath>` | 媒体密文，每个对应清单 `files[]` 一条 | 与清单条目一一对应 | 清单 SHA-256（对密文算） |

### 2.2 媒体相对路径（`relPath`）形态

`relPath` 是**库内相对路径**：既相对 iOS 沙盒 `Documents/` 根（`FileStore.root`），
也是备份包内 `files/` 之后的路径。清单条目里的 `path` **不含** `files/` 前缀。

| 形态 | 内容 | 产生方 |
|---|---|---|
| `Photos/original/<captureId>.enc` | 照片原图密文（拍摄管线，`CapturePipeline`） |
| `Photos/watermarked/<captureId>.enc` | 照片水印成品密文（同上） |
| `Videos/<captureId>.enc` | 视频源片密文（`VideoPipeline`） |
| `Videos/<captureId>-wm.enc` | 视频水印版密文（App 层烧录后写入，编排逻辑见 `App/Domain/VideoWatermarkBurner.swift`） |

- `<captureId>` 是记录 id（App 生成 UUID 字符串，格式层不校验其形态）。
- `.enc` 后缀表示「该文件整体是一段 AES-GCM combined 密文」（§3.1）。
- **缩略图不进备份包**：`FileAsset(kind=thumb)`、`Photo.thumbPath`（形如
  `Caches/thumbs/<photoId>@<maxEdge>.jpg`，明文，存 iOS Caches）都不入清单、不入 `files/`。
  恢复后由原图密文现解现建（§9.5）。
- 媒体密文是**不透明字节**：格式层不解析、不校验媒体内容（HEIC/JPEG/MOV 由拍摄层决定）。
- 路径安全规则（iOS `FileStore` 的闸门，跨平台实现应同规则拒绝）：
  绝对路径、空路径、含 `..` 段、含 NUL 的 relPath 一律拒绝。

### 2.3 备份路径集合（哪些文件入包）

入包路径 = 以下两处的并集，去重、按字典序排序（`LibrarySerializer.backedUpRelPaths`）：

1. `FileAsset.relPath`（仅 `isEncrypted == true` 的资产行，即 `original` / `watermarked` 两种 kind）；
2. `Photo.originalPath` 与 `Photo.watermarkedPath`（非空字符串；防个别存量记录缺资产行）。

清单条目的字节数与哈希在**实际读取文件时**计算（`BackupScanner.scanEntries`）：
读不到的路径不进清单，记入「不可读路径」如实上报（§6.4），不静默跳过。

---

## 3. 加密信封

### 3.1 密文形态（`FileCrypto`，媒体与库快照共用）

| 参数 | 值 | 说明 |
|---|---|---|
| 算法 | AES-256-GCM | CryptoKit `AES.GCM`，跨平台等价实现均可 |
| 密钥长度 | 32 字节（256 位） | `FileCrypto.keyByteCount = 32`；长度不符必须报错，不许截断/补零 |
| nonce | 12 字节，每次加密随机生成 | 无计数器、无重用；同明文两次加密密文必然不同 |
| AAD | **不使用**（空） | `AES.GCM.seal(plaintext, using: key)` 未传认证数据 |
| 密文布局 | `nonce(12) \| ciphertext \| tag(16)` | CryptoKit combined 形态；tag 在**末尾** 16 字节 |
| 密文总长 | `明文长度 + 28` | 12 + 16 的固定开销 |

- 一次落盘即自带解密所需全部参数；解密时先按 combined 解析（长度必须 ≥ 28）。
- 任何字节被翻转/截断，或密钥不符 → GCM 认证失败 → 解密报错（防篡改依据）。
- **没有文件头、没有版本字节**：密文就是裸 combined 串。

### 3.2 密钥层级

```
备份密码（用户输入，明文，绝不落盘/写日志）
   │  PBKDF2-HMAC-SHA256（盐 = key.wrap 里的 salt，迭代 = key.wrap 里的 iterations，dkLen = 32）
   ▼
封装密钥 KEK（32 字节）
   │  AES-256-GCM 封装（nonce 12B 随机，密文 = combined）
   ▼
主密钥 Ks（32 字节）  ← 媒体文件与 library.enc 的实际加密密钥
```

- 主密钥 Ks 在拍摄设备上由 Keychain 保管（iOS：`kSecClassGenericPassword`，
  service `com.csc.construction-safety-camera`，account `file-encryption-master-key`，
  默认不随 iCloud 迁移）。**格式层只要求「拿到 32 字节 Ks」**，
  Ks 怎么生成/保管是各平台自己的事，不进备份包明文。
- Ks 生成方式：32 字节密码学随机数（`FileCrypto.generateKeyData()`）。
- 备份密码规则（App 层）：去首尾空白后至少 4 个字符；派生前拒绝空密码。
- 备份包中**只有** key.wrap 里那一份封装密文；拿到包的人没有密码就只有媒体密文。

### 3.3 key.wrap（密钥封装信封）

JSON，UTF-8，`prettyPrinted + sortedKeys`（缩进 2 空格，键按字典序）。
字段（`KeyWrapEnvelope`，键名即 JSON 键）：

| JSON 键 | 类型 | 必填 | v1 取值/语义 |
|---|---|---|---|
| `version` | Int | 是 | 信封结构版本，写 `1`；读到非 1 → 硬报错 |
| `kdf` | String | 是 | KDF 标识，写 `"PBKDF2-HMAC-SHA256"`；读到其他值 → 硬报错 |
| `iterations` | Int | 是 | PBKDF2 迭代次数；生产默认 `600000`；必须 > 0 |
| `salt` | String | 是 | 随机盐，**标准 base64**。生产生成 32 字节；解码后长度 < 16 字节 → 报错 |
| `wrapped` | String | 是 | 被 KEK 封装的主密钥，AES-GCM combined，**长度恒 60 字节**（12+32+16），标准 base64 |

样例（v1 实际输出形态，`wrapped` 为示例值；注意 Foundation 序列化把 `/` 转义为 `\/`）：

```json
{
  "iterations" : 600000,
  "kdf" : "PBKDF2-HMAC-SHA256",
  "salt" : "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8=",
  "version" : 1,
  "wrapped" : "d6bP+joZQZLSSL41ydSlnPFo5aFd1e6mhrfduJfy1Vll9JtGXIuo20j+CtFS61upc4auLk7Jl2MCW5W5"
}
```

JSON 编码的两个全局事实（对 manifest.json、key.wrap、library.enc 一并适用）：

1. **`/` 被转义为 `\/`**：Apple Foundation 的 JSONEncoder 输出（合法 JSON 转义）。
   读端按标准 JSON 解析即可，**不要假设路径无转义，也不要复刻这个转义**。
2. **可选字段省略键，不写 `null`**：Swift Optional 为 nil 时整个键不出现在输出里
   （JSONEncoder 的 encodeIfPresent 语义）。读端必须把「键缺失」与「显式 null」
   当作同一种「无值」处理；写端二选一皆可，但不得要求读端区分二者。
3. 文件末尾**没有换行符**。

### 3.4 PBKDF2 参数（`BackupKeyWrapper`）

| 参数 | 值 |
|---|---|
| PRF | HMAC-SHA256（`kCCPRFHmacAlgSHA256`） |
| 迭代次数 | 生产默认 `600000`（`defaultIterations`）；实际值以信封 `iterations` 为准 |
| 盐 | 信封 `salt` 解 base64；强制 ≥ 16 字节，生产生成 32 字节 |
| dkLen | 32 字节（= AES-256 密钥长度） |
| 密码编码 | UTF-8 字节序列（按字节处理，不做字符串规范化） |
| 实现 | Apple CommonCrypto `CCKeyDerivationPBKDF`；跨平台等价实现须与 RFC 2898 一致 |

选 600,000 次迭代的目的：把离线穷举单次尝试的成本抬到毫秒级。跨平台实现**必须**支持
「信封里任意正迭代次数」——不能把 600000 写死成常量去解旧包，也不能拒绝更大的值。

### 3.5 失败语义

- 密码错误与 key.wrap 被篡改，对外**统一**按「密码不对」报错（iOS 枚举 `wrongPassword`），
  不得区分两种细节——攻击者不能借区分结果探测密文。
- 主密钥解封后长度 ≠ 32 字节 → 报错（`invalidMasterKeyLength`）。
- 用 KEK 封装/解封也走 AES-256-GCM（同 §3.1 参数）。

### 3.6 版本化与算法协商

三个独立版本字段 + 一个算法标识，各自硬校验：

| 字段 | 所在文件 | v1 值 | 读到不认识的值时 |
|---|---|---|---|
| `formatVersion` | manifest.json | `1` | 硬报错（iOS：`unsupportedFormatVersion`），绝不带病解析 |
| `schemaVersion` | library.enc 解密后的 JSON | `1` | 硬报错（`unsupportedSchemaVersion`） |
| `version` | key.wrap | `1` | 硬报错（`unsupportedKeyWrapVersion`） |
| `kdf` | key.wrap | `"PBKDF2-HMAC-SHA256"` | 硬报错（`unsupportedKDF`） |

规则：
1. **版本不认识 = 明确报错**，不是「尽力解析」。备份是最后退路，猜一半再写库比失败更危险。
2. 除上述四个字段外，**任何未知 JSON 字段一律忽略**（Swift `JSONDecoder` 的默认行为，
   也是对未来的兼容承诺）：未来版本加字段时，旧实现必须能继续读完旧字段。
3. 同一实现写出格式 v1；读取端遇到更高版本报错并提示升级，遇到更低版本（理论上不存在）同样报错。

---

## 4. manifest.json

明文 JSON，UTF-8，`prettyPrinted + sortedKeys`，日期 ISO-8601（UTC，秒精度，如
`"2026-12-19T00:00:00Z"`）。顶层结构（`BackupManifest`）：

| JSON 键 | 类型 | 必填 | 语义 |
|---|---|---|---|
| `formatVersion` | Int | 是 | 清单格式版本，写 `1` |
| `createdAt` | String(ISO-8601) | 是 | 本轮备份完成时刻 |
| `deviceName` | String | 是 | 生成备份的设备名（恢复前给用户确认「这是哪台手机的备份」） |
| `appVersion` | String | 是 | 生成备份的 App 版本，形如 `"0.1.0 (12)"`（短版本号 (build)） |
| `recordCount` | Int | 是 | 库快照里的记录总数（15 个实体记录之和，含 userProfile 至多 1 条；旧备份无新实体 section 时为 12 个实体之和；与 library.enc 的 `recordCount` 同源） |
| `files` | Array\<Entry\> | 是 | `files/` 下媒体条目；可以为空数组（空库备份） |

键序（sortedKeys 实际输出顺序）：`appVersion, createdAt, deviceName, files, formatVersion, recordCount`。

`files[]` 条目（`BackupFileEntry`）：

| JSON 键 | 类型 | 必填 | 语义 |
|---|---|---|---|
| `path` | String | 是 | 库内相对路径（§2.2），**不含 `files/` 前缀**；条目间唯一 |
| `byteCount` | Int | 是 | 密文字节数 |
| `sha256` | String | 是 | 密文 SHA-256，小写 hex，64 字符（§6.1） |

样例（v1 实际输出形态；哈希为示例值，完整真实样本见 `docs/vectors/`）：

```json
{
  "appVersion" : "0.1.0 (1)",
  "createdAt" : "2025-10-09T09:18:20Z",
  "deviceName" : "vector-source-iphone",
  "files" : [
    {
      "byteCount" : 850,
      "path" : "Photos\/original\/cap-vector-photo.enc",
      "sha256" : "81b055fa366cc3c79bce8e092f701bead290a2f9b70d7977d5c5e5dabbc76a87"
    }
  ],
  "formatVersion" : 1,
  "recordCount" : 87
}
```

派生量（读端可自行复算）：`files[]` 全部 `byteCount` 之和 = 媒体总字节数（恢复前给用户预估体积）。

兼容规则：未知字段忽略（§3.6）；`formatVersion ≠ 1` 硬报错；`files` 缺失或 JSON 损坏
按「清单无法解析」报错（iOS：`malformed`）。

### 4.1 可选字段 `evidenceChain`（批次 E 证据链摘要）

**追加字段，向后兼容，不 bump `formatVersion`（仍为 1）**：旧实现读新清单按 §3.6 忽略该键；
新实现读旧清单时键缺失 → 解码为 `nil`（不报错）。无证据链摘要时（`nil`）整个键**省略**，
不写 `null`，因此旧备份包与既有测试向量的清单字节不受影响。

| JSON 键 | 类型 | 必填 | 语义 |
|---|---|---|---|
| `algorithm` | String | 是 | 哈希算法标识，写 `"SHA-256"` |
| `anchor` | String | 是 | 存量锚点（genesis anchor），64 位小写 hex |
| `head` | String | 是 | 链头，64 位小写 hex；无增量段时等于 `anchor` |
| `count` | Int | 是 | 入链记录总数（存量锚点段 + 增量链段） |
| `legacyCount` | Int \| 缺省 | 否 | 存量锚点段条数；`orderedCaptureIds` 前 `legacyCount` 个为存量段 |
| `updatedAt` | String(ISO-8601) | 是 | 链状态最近一次更新时间（UTC） |
| `orderedCaptureIds` | Array\<String\> \| 缺省 | 否 | 入链顺序：存量段按 `captureId` 升序在前，增量段按链序在后；供恢复端重建链状态并核对锚点/链头 |

链公式与字节拼接规范（与 `Sources/CSCore/Evidence/EvidenceChain.swift` 一致）：

- 媒体哈希 `mediaHash_n`：对每条记录的主原图（或主视频原文件）**明文编码字节**算 SHA-256，
  输出 64 位小写 hex（即 `PhotoDTO.originalHash` 规范化值）。
- 存量锚点：`anchor = SHA-256( mediaHash_1 || … || mediaHash_k )`，存量 Capture 按
  `captureId` 升序（UTF-8 字节序）排列后直接拼接各自媒体哈希（无分隔符、小写 hex ASCII）；
  无存量记录时 `anchor = SHA-256(空字节) = e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855`。
- 增量链：`H(n) = SHA-256( ASCII(mediaHash_n) || ASCII(H(n-1)) )`，`H(0) = anchor`，
  操作数均为 64 位小写 hex 的 ASCII 字节串（每个 64 字节），结果取小写 hex；`head` 为最后一条 `H(n)`。
- 存量数据本身不加链、不改哈希；新增记录自锚点续链。恢复端可用 `anchor`/`head`/`count`
  与 `orderedCaptureIds` 对照恢复后的库重建链状态（`EvidenceChainService.restore(from:in:)`）。

---

## 5. library.enc 的明文（库快照 JSON）

`library.enc` = 库快照 JSON 经主密钥 Ks 的 AES-GCM combined 密文（§3.1）。
明文 JSON 编码：**紧凑**（无缩进、无排序键——键序不作承诺，读端必须按 JSON 解析，不许按字节比对），
日期 ISO-8601，二进制字段（`mapTileData`）标准 base64。

顶层结构（`LibraryPayload`，schemaVersion = 1）：

| JSON 键 | 类型 | 必填 | 语义 |
|---|---|---|---|
| `schemaVersion` | Int | 是 | 快照 schema 版本，写 `1`；读到非 1 硬报错 |
| `exportedAt` | String(ISO-8601) | 是 | 快照导出时刻 |
| `projects` | Array\<ProjectDTO\> | 是 | 工程（可为空数组） |
| `sites` | Array\<SiteDTO\> | 是 | 施工地点 |
| `categories` | Array\<CategoryDTO\> | 是 | 九栏目 |
| `templates` | Array\<TemplateDTO\> | 是 | 水印模板 |
| `watermarkRules` | Array\<WatermarkRuleDTO\> | 是 | 水印字段规则 |
| `captures` | Array\<CaptureDTO\> | 是 | 巡检记录 |
| `photos` | Array\<PhotoDTO\> | 是 | 照片/视频媒体记录 |
| `fileAssets` | Array\<FileAssetDTO\> | 是 | 落盘文件记录 |
| `tags` | Array\<TagDTO\> | 是 | 标签 |
| `auditLogs` | Array\<AuditLogDTO\> | 是 | 审计留痕 |
| `userProfile` | UserProfileDTO \| 缺省 | 否 | 用户配置单例，至多一条；**无 profile 时整个键省略**（§5 结构约定） |
| `checklistItems` | Array\<ChecklistItemDTO\> | 是 | 检查项词条（内置 + 自定义） |
| `subcontractors` | Array\<SubcontractorDTO\> \| 缺省 | 否 | 分包商名录（批次 A 实体）；**可省略 section，见下方「版本策略」** |
| `subcontractorOfficers` | Array\<SubcontractorOfficerDTO\> \| 缺省 | 否 | 分包商名下专职安全员；**可省略 section** |
| `hazards` | Array\<HazardDTO\> | 否 | 隐患单据；**可省略 section** |
| `monthlyInspectionReports` | Array\<MonthlyInspectionReportDTO\> | 否 | 月度检查报告元数据（批次C余项，853号令第19条）；**可省略 section**；PDF 本身走 `FileAsset`/`files/` 老路径备份 |
| `majorHazardCriteria` | Array\<MajorHazardCriterionDTO\> | 否 | 重大事故隐患判定表条目（批次C余项，853号令第17条）；**可省略 section**；目录默认空，由用户自行维护 |

**版本策略（2026-12-19 追加 section 的依据）**：新增的 section 均为**追加字段**，属
向后兼容变更，`schemaVersion` 与 `formatVersion` 均**不 bump**（仍为 1）：
- 旧实现读新备份：按 §3.6 规则 2 忽略未知键，照常恢复旧字段（新实体的数据被旧版
  App 忽略，属预期）；
- 新实现读旧备份：三个键缺失 → 解码为「无值」（Swift Optional 数组的 decodeIfPresent
  语义，`nil` 合并阶段视同空数组），照常恢复——**禁止**因缺这三个键报错；
- 「键缺失」与「显式 null」同义（§3.3 全局约定 2），读端同等对待；
- 何时才需要 bump：只有当读端必须做**转换**（改字段名、拆分结构、语义变更）时才递增
  版本并在读端为新旧版本分别写转换逻辑。纯追加可省略字段永远不 bump。
- 同一策略适用于 DTO 级追加字段（`CaptureDTO.provenance` / `CaptureDTO.subcontractorID`、
  `ProjectDTO` 的配置字段）：全部可选、旧备份无键解码为 nil、恢复端按模型默认值补齐，
  `schemaVersion` 仍为 1。

结构约定：
- **键序不作承诺**：紧凑 JSON（当前 iOS 实现为 `sortedKeys`，键序稳定仅便于导出比对
  与测试向量逐字节复现）；键序仍不是契约——读端必须按 JSON 对象解析，
  **不许按字节比对明文**（密文哈希对密文算，见 §6.1）。
- **可选字段省略键，不写 `null`**：全部 `X \| null` 字段（含顶层 `userProfile` 与三个
  可省略 section）在无值时整个键不存在。读端把「键缺失」与「显式 null」同等对待。
- **关系一律用 id 表达**，不嵌套子对象：`projectId` / `siteId` / `categoryId` / `templateId` /
  `captureId` / `photoId` / `subcontractorId` 等引用字段指向同快照内对应 DTO 的 `id`。
  多对多（标签）只落在 `CaptureDTO.tagIds` 单侧；隐患对证据记录的多对多引用只落在
  `HazardDTO.beforeCaptureIds` / `afterCaptureIds` 单侧，避免两处记录互相矛盾。
- 各数组按实体 id 升序输出（导出排序，保证两次导出可逐字段比对）；读端不得依赖此顺序。
- `recordCount` = 15 个集合元素数之和 +（`userProfile` 有值 ? 1 : 0）；旧备份（无三个
  新 section）= 12 个集合元素数之和 +（`userProfile` 有值 ? 1 : 0）。

### 5.1 各 DTO 字段表

公共约定：所有 DTO 的 `id` 为 String，无格式校验；`id` 在同集合内唯一。

**ProjectDTO**

| 字段 | 类型 | 语义 |
|---|---|---|
| `id` | String | |
| `name` | String | 工程名 |
| `createdAt` | String(ISO-8601) | |
| `scale` | String \| null | 规模档位枚举（模型 `Project.scale`，落库 `scaleRaw`；§5.2）：`small` / `medium` / `large` / `super`；null/缺省 = `small`（未设定） |
| `fullTitle` | String \| null | 项目部全称（文书抬头）；null = 未填，文书缺省用 `name` |
| `noticePrefix` | String \| null | 通知单编号前缀；null/缺省 = `"安字第"` |
| `departmentName` | String \| null | 项目部安全管理部门名；null/缺省 = `"安质部"` |
| `parentCompanyTitle` | String \| null | 子公司抬头；null = 未填 |

> 后五个配置字段为批次 A 追加的可选字段：旧备份无键/显式 null 解码为 nil，恢复端按
> 上表默认值补齐；缺键 = 默认值（比对本机已有工程时按补齐后的语义比较，不误报冲突）。

**SiteDTO**

| 字段 | 类型 | 语义 |
|---|---|---|
| `id` | String | |
| `name` | String | 地点名 |
| `lat` | Double | 纬度 |
| `lng` | Double | 经度 |
| `projectId` | String \| null | 所属工程 |

**CategoryDTO**

| 字段 | 类型 | 语义 |
|---|---|---|
| `id` | String | 栏目 id；内置栏目用固定 id（见 §5.2） |
| `name` | String | 展示名 |
| `sortOrder` | Int | 排序 |

**TemplateDTO**

| 字段 | 类型 | 语义 |
|---|---|---|
| `id` | String | |
| `name` | String | |
| `layoutJSON` | String \| null | 版式 JSON（不透明字符串，二次解析由水印层负责） |
| `isBuiltIn` | Bool | |
| `categoryId` | String \| null | 所属栏目 |

**WatermarkRuleDTO**

| 字段 | 类型 | 语义 |
|---|---|---|
| `id` | String | |
| `fieldKey` | String | 水印字段标识 |
| `label` | String | 展示名 |
| `sourceRaw` | String | 取值来源枚举（§5.2） |
| `isRequired` | Bool | |
| `sortOrder` | Int | |
| `templateId` | String \| null | 所属模板 |

**CaptureDTO**

| 字段 | 类型 | 语义 |
|---|---|---|
| `id` | String | 记录 id；媒体路径里 `<captureId>` 即它 |
| `projectId` | String \| null | 当前归档工程（可随「移动照片」变化） |
| `siteId` | String \| null | 当前归档地点 |
| `categoryId` | String | 拍摄时选定的栏目（必填） |
| `templateId` | String \| null | 拍摄时选定的模板 |
| `itemName` | String | 检查项名称（用户拍前输入） |
| `projectNameSnapshot` | String | 拍摄时工程名，已烧进像素，**永不修改** |
| `siteNameSnapshot` | String | 拍摄时地点名，同上 |
| `capturedAt` | String(ISO-8601) | 拍摄时刻 |
| `lat` / `lng` | Double | 拍摄坐标；拿不到时如实为 `0` |
| `addressCache` | String \| null | 逆地理编码地址（可人工修正，不入像素） |
| `note` | String \| null | 备注 |
| `altitude` | Double \| null | 海拔（米）；null = 当时没拿到定位 |
| `heading` | Double \| null | 方位角（度，0=正北）；null = 罗盘不可用 |
| `locationAccuracy` | Double \| null | 水平定位精度（米）；null = 未记录 |
| `weatherText` | String \| null | 天气文案；断网必须是 null 而不是空串 |
| `mapTileData` | String(base64) \| null | 定位小地图瓦片 PNG 字节（拍摄时刻快照，随快照走） |
| `deletedAt` | String(ISO-8601) \| null | 回收站时刻；null = 正常可见 |
| `isArchived` | Bool | `false` = 待归档 |
| `tagIds` | Array\<String\> | 挂的标签 id（多对多单侧表达，导出时升序） |
| `provenance` | String \| null | 影像来源枚举（模型 `Capture.provenance`，落库 `provenanceRaw`；§5.2）：`camera` / `lockscreen` / `imported`；null/缺省 = `camera`（旧备份无键按实拍恢复） |
| `subcontractorID` | String \| null | 隐患责任单位（分包商）id，索引语义（同 `projectId`，不要求分包商在快照里）；null = 未指定 |

**PhotoDTO**

| 字段 | 类型 | 语义 |
|---|---|---|
| `id` | String | |
| `roleRaw` | String | 角色枚举（§5.2） |
| `originalPath` | String | 原图库内相对路径（密文） |
| `watermarkedPath` | String | 水印图路径；视频烧录前为空串 `""` |
| `originalHash` | String \| null | **明文**原图（编码后字节）的 SHA-256 小写 hex；拍摄瞬间计算落库（防伪二维码内容即它） |
| `thumbPath` | String \| null | 缩略图路径（`Caches/thumbs/<photoId>@<maxEdge>.jpg` 形态；文件不进备份包） |
| `durationSeconds` | Double \| null | 视频时长（秒）；照片为 null |
| `captureId` | String \| null | 所属记录 |

**FileAssetDTO**

| 字段 | 类型 | 语义 |
|---|---|---|
| `id` | String | |
| `kindRaw` | String | 资产类型枚举（§5.2） |
| `relPath` | String | 库内相对路径 |
| `isEncrypted` | Bool | 缩略图为 `false`，媒体为 `true` |
| `byteSize` | Int | **明文**字节数（注意与清单 `byteCount`（密文）区分） |
| `photoId` | String \| null | 所属照片 |

**TagDTO**：`id` / `name` / `colorHex`（形如 `"#FF6B00"`）。

**AuditLogDTO**

| 字段 | 类型 | 语义 |
|---|---|---|
| `id` | String | |
| `actionRaw` | String | 动作枚举（§5.2） |
| `field` | String \| null | 变更字段名 |
| `fromValue` / `toValue` | String \| null | 变更前后值 |
| `at` | String(ISO-8601) | |
| `captureId` | String \| null | 所属记录 |

**UserProfileDTO**（单例，App 固定 id `"user-profile-singleton"`）

| 字段 | 类型 | 语义 |
|---|---|---|
| `id` | String | |
| `inspectorName` | String | 拍摄人姓名（水印用） |
| `faceIdEnabled` | Bool | |
| `defaultProjectId` | String \| null | 拍摄默认工程 |
| `watermarkFieldKeys` | Array\<String\> \| null | 水印字段选择与顺序；null = 全部按默认 |
| `watermarkStyleJSON` | String \| null | 水印样式 JSON 快照（不透明字符串） |
| `itemNameRequired` | Bool | 检查项是否必填 |
| `weatherEnabled` / `mapTileEnabled` / `quickCaptureEnabled` / `video4KEnabled` / `micMuted` | Bool | 各拍摄开关 |
| `icloudSyncEnabled` | Bool | 主密钥是否随 iCloud 钥匙串同步（iOS 概念，其他平台按「密钥云同步开关」对齐） |
| `themeModeRaw` | String | 主题枚举（§5.2） |
| `hasSeenOnboarding` | Bool | |

**ChecklistItemDTO**

| 字段 | 类型 | 语义 |
|---|---|---|
| `id` | String | |
| `name` | String | 词条名 |
| `categoryId` | String | 所属栏目 id |
| `isBuiltIn` | Bool | 内置词条随版本分发；两台设备同内容词条 id 不同（恢复按内容键去重，§9.4） |
| `sortOrder` | Int | |
| `createdAt` | String(ISO-8601) | |
| `scope` | String \| null | 排查范围（853号令第15条，批次C余项）；`null` = 未配置 |
| `content` | String \| null | 排查内容；`null` = 未配置 |
| `method` | String \| null | 排查方法；`null` = 未配置 |
| `frequencyRaw` | String \| null | 排查频次枚举 raw（§5.2）；`null` = 未配置，不参与巡查提醒 |

**SubcontractorDTO**（可省略 section；§5「版本策略」）

| 字段 | 类型 | 语义 |
|---|---|---|
| `id` | String | |
| `name` | String | 分包商名 |
| `managerName` | String \| null | 负责人姓名 |
| `phone` | String \| null | 负责人/资料电话 |
| `workerCount` | Int | 施工人数；**0 = 未知**（不编造，配比合规检查对 0 按未知豁免） |
| `qualification` | String \| null | 资质（如「模板脚手架专业承包不分等级」） |
| `statusRaw` | String | 状态枚举（§5.2）：`on_record` 在册 / `discharged` 清退；清退不删除，名录保留供台账追溯 |
| `createdAt` | String(ISO-8601) | |
| `projectId` | String \| null | 所属工程（分包商随工程级联删除，引用按 id） |

**SubcontractorOfficerDTO**（可省略 section；随分包商级联删除）

| 字段 | 类型 | 语义 |
|---|---|---|
| `id` | String | 有独立 id，恢复按 id 合并（无需内容键去重） |
| `name` | String | 安全员姓名 |
| `phone` | String \| null | |
| `isCertified` | Bool | 是否持证（专职安全员证书）；未核验如实为 `false` |
| `subcontractorId` | String \| null | 所属分包商；引用不在快照里 → 恢复时置空，不阻断（§7.3） |

**HazardDTO**（可省略 section；隐患单据）

| 字段 | 类型 | 语义 |
|---|---|---|
| `id` | String | |
| `projectId` | String \| null | 所属工程（索引语义，与 CaptureDTO.projectId 同款，非关系强绑定） |
| `number` | String | 自动编号，如「安字第 261219-01 号」（形制见源码 `HazardNumberGenerator`） |
| `subcontractorId` | String \| null | 受检单位（责任分包商）；`null` = 未指派，或分包商已删除（删除规则 .nullify 后导出为空）。分包商不在快照里 → 恢复时置空，**隐患单据本身必须插入**（§7.3） |
| `content` | String | 隐患内容正文 |
| `location` | String \| null | 部位（如「2#楼东侧 12 层临边」） |
| `rectificationAdvice` | String \| null | 整改建议 |
| `deadline` | String(ISO-8601) \| null | 整改时限（通知单口径「限于×年×月×日前」）；`null` = 未限定 |
| `issuedBy` | String \| null | 签发人 |
| `statusRaw` | String | 状态枚举（§5.2）：`open` / `pending_review` / `closed` / `overdue` / `major` |
| `noticeNumber` | String \| null | 通知单号；与 `number` 可同值可不同（补录历史单据） |
| `createdAt` | String(ISO-8601) | |
| `majorMeasures` / `majorResponsibility` / `majorFunds` / `majorEmergencyPlan` | String \| null | 重大隐患治理方案五要素（853 号令 §17）：措施/责任/资金/应急预案 |
| `majorPlanDeadline` | String(ISO-8601) \| null | 治理方案时限（方案口径，与通知单口径的 `deadline` 分列） |
| `beforeCaptureIds` | Array\<String\> | 整改前现状照片的记录 id（多对多单侧表达，导出时升序）；引用的记录不在快照里 → 恢复时跳过该引用，不阻断 |
| `afterCaptureIds` | Array\<String\> | 整改后复核照片的记录 id（同上） |
| `rectificationReply` | String \| null | 整改回复正文（批次 B 闭环记录；可省略，旧包缺键 → nil） |
| `replyItemsRaw` | String(base64) \| null | 逐条整改完成情况：模型 `Data`（JSON `[String]` 字节）原样镜像为 base64（与既有 `Data` 字段编码一致）；旧包缺键 → nil |
| `reviewResult` | String \| null | 复查结论（复查销号/复查不合格退回时记录）；旧包缺键 → nil |
| `reviewedAt` | String(ISO-8601) \| null | 复查时间；`null` = 未复查 |
| `wasEverMajor` | Bool \| null | 曾判定为重大（持久标记，状态流转到待复查/已关闭后仍保留）；`null` = 旧备份未带该键，恢复时按 `statusRaw == "major"` 回落 |

### 5.2 枚举 raw 值对照表

DTO 存的是**字符串 raw 值**，不是整数索引。读端遇到未知 raw 值时的回落值也在此规定
（与 iOS 导入行为一致，§9.4）：

| 枚举 | raw 值全集 | 未知值回落 |
|---|---|---|
| `PhotoRole`（PhotoDTO.roleRaw） | `cover` `detail` `before` `after` `video` | 按 `cover` 处理 |
| `FileAssetKind`（FileAssetDTO.kindRaw） | `original` `watermarked` `thumb` | 按 `watermarked` 处理 |
| `AuditAction`（AuditLogDTO.actionRaw） | `move` `edit` `delete` `archive` | 按 `edit` 处理 |
| `WatermarkFieldSource`（WatermarkRuleDTO.sourceRaw） | `system` `gps` `user_profile` `user_input` `weather` | 按 `user_input` 处理 |
| `ThemeMode`（UserProfileDTO.themeModeRaw） | `system` `light` `dark` | 按 `system` 处理 |
| `SubcontractorStatus`（SubcontractorDTO.statusRaw） | `on_record` `discharged` | 按 `on_record` 处理 |
| `HazardStatus`（HazardDTO.statusRaw） | `open` `pending_review` `closed` `overdue` `major` | 按 `open` 处理（`closed` 为终态，仅由业务流转产生，恢复端只按 raw 原样落库） |
| `CaptureProvenance`（CaptureDTO.provenance） | `camera` `lockscreen` `imported` | 按 `camera` 处理 |
| `ProjectScale`（ProjectDTO.scale） | `small` `medium` `large` `super`（超大型 raw 为 `super`） | 按 `small` 处理 |
| `InspectionFrequency`（ChecklistItemDTO.frequencyRaw） | `per_shift` `daily` `weekly` `monthly` | 未知值不回落，按「未配置频次」处理（`nil`），不参与巡查提醒 |

内置栏目 id（`BuiltInCategory.rawValue`，`CategoryDTO.id` / `categoryId` 引用它们）：

`daily_patrol`（日常巡检）、`hazard`（隐患记录）、`rectify_before`（整改前）、
`rectify_after`（整改后）、`pre_shift_briefing`（班前教育）、`special_equipment`（特种设备）、
`edge_opening`（临边洞口）、`fire_hot_work`（消防动火）、`civilized_construction`（文明施工）。

---

**MonthlyInspectionReportDTO**（可省略 section；批次C余项，853号令第19条）

| 字段 | 类型 | 语义 |
|---|---|---|
| `id` | String | |
| `projectId` | String \| null | 所属工程（索引语义） |
| `periodStart` / `periodEnd` | String(ISO-8601) | 报告覆盖的检查月份起止 |
| `generatedAt` | String(ISO-8601) | 报告生成时刻 |
| `signerName` | String \| null | 签字人姓名；`null` = 尚未签字 |
| `signedAt` | String(ISO-8601) \| null | 签字时间戳；`null` = 尚未签字 |
| `pdfRelPath` | String | PDF 密文的库内相对路径（`Reports/monthly/<id>.enc` 形态），与对应 `FileAsset.relPath` 同值 |
| `contentHash` | String \| null | 签字后最终版 PDF 明文 SHA-256（小写 hex）；`null` = 尚未签字固化 |

---

**MajorHazardCriterionDTO**（可省略 section；批次C余项，853号令第17条）

目录用户自行维护，见模型文件头注释——不内置任何条目。

| 字段 | 类型 | 语义 |
|---|---|---|
| `id` | String | |
| `text` | String | 条目描述（用户填写的判定依据文字） |
| `sourceNote` | String | 出处说明；默认「待核对」 |
| `sortOrder` | Int | 列表展示顺序 |
| `createdAt` | String(ISO-8601) | |

## 6. 哈希与完整性

### 6.1 算法与对象

| 对象 | 算法 | 对什么算 |
|---|---|---|
| 清单 `files[].sha256` | SHA-256，小写 hex，64 字符 | **密文**字节（备份包内 `files/<path>` 的原始字节） |
| `PhotoDTO.originalHash` | SHA-256，小写 hex | **明文**原图（编码后文件字节），拍摄瞬间计算 |
| `VideoPipeline` 视频 `originalHash` | SHA-256，小写 hex | **明文**视频字节（`VideoPipeline.persist`） |

对密文算哈希的原因：备份包里只有密文，任何人拿到包都能复算校验，不需要密钥；
且同一明文两次加密密文不同（GCM 随机 nonce），「哈希一致 ⟺ 字节逐位一致」正是增量判断需要的语义。

### 6.2 校验顺序（恢复端）

1. 读 `manifest.json` → 解析 + `formatVersion` 校验（失败即终止，不动本机任何数据）；
2. 读 `key.wrap` → 解析 + `version`/`kdf` 校验 → PBKDF2 派生 KEK → GCM 解封主密钥 Ks
   （失败 = 密码不对/信封被改，**在写任何本机文件之前**终止）；
3. 逐媒体文件：读 `files/<path>` → 复算 SHA-256 与清单 `sha256` 比对
   （**任何不一致必须如实报告为校验失败，绝不静默跳过**——静默跳过等于把「备份损坏」
   伪装成「备份成功」）；单文件失败不中断其余文件；
4. 哈希一致的文件 → Ks 解密（GCM 认证失败也按校验失败报告，不写入坏数据）→
   按恢复决策处理（§7.2）；
5. `library.enc` → Ks 解密 → JSON 解析 + `schemaVersion` 校验 → 按 id 合并（§7.3）。

### 6.3 包内三个固定文件的完整性

| 文件 | 保护机制 |
|---|---|
| `manifest.json` | 无哈希、无签名。它是哈希的载体，不能自证。人眼可核对；被整体替换/删除时表现为「读不到或解析失败」。v1 已知限制：**备份包不提供清单防篡改**。 |
| `library.enc` | AES-GCM 认证标签；篡改即解密失败。 |
| `key.wrap` | AES-GCM 认证标签；篡改统一表现为「密码不对」。 |

### 6.4 备份方向的清点纪律

- 清点（`BackupScanner.scanEntries`）逐文件读取 + 算哈希；单个文件读失败**不中断整轮备份**，
  该路径记入「不可读路径」清单，由编排器如实提示
  （「有 N 个文件读取失败，未纳入本轮备份」）——这些内容没有备份，用户必须知道。
- 增量判断（`BackupPlanner.planUpload`）：本地条目 vs 远端清单逐条比对
  `path → sha256`；哈希一致即跳过（不变），不一致或远端缺失即上传。
  远端没有清单（或解析失败）按空目录处理 → 全量上传。
- 上传顺序（iOS 编排器）：媒体文件 → `key.wrap` → `library.enc` → `manifest.json`。
  **清单最后写**：它是增量语义的锚点，写清单之前的任何中断只留下冗余字节，不破坏一致性。

---

## 7. 恢复语义（跨设备）

恢复要解的核心问题：备份包里的媒体密文是**源设备主密钥 Ks** 加密的，
恢复目标设备的主密钥是 Kt（通常不同）。规则：**恢复完成后整库只保留 Kt 一把密钥**。

```
key.wrap ──密码──▶ Ks          （文件哈希校验全用密文字节，不受重加密影响）
files/<path> ──Ks 解密──▶ 明文 ──Kt 重加密──▶ 落目标设备沙盒
library.enc ──Ks 解密──▶ 快照 JSON ──按 id 合并──▶ 目标库
```

### 7.1 执行顺序（iOS 编排器 `performRestore`，跨平台必须同序）

1. 读清单 + 解封（**密码错误在此暴露，不写任何本机文件**）；
2. 取「本机被记录占用的路径」集合（合并前取，恢复出来的不算）：
   = 全部 `FileAsset.relPath` ∪ 非空 `Photo.originalPath` ∪ 非空 `Photo.watermarkedPath`
   （含缩略图路径、含未加密路径）；
3. 逐媒体文件：本机同路径字节哈希与清单一致 → 不下载；否则下载 `files/<path>`；
   然后按 §7.2 决策处理；
4. `library.enc` 解密 → 合并 → 调用方自行保存（序列化器不落库，见 §7.3）；
5. 缩略图重建（§7.4）。

### 7.2 单文件决策（`RestoreFileResolver.resolve`，严格按此顺序）

输入：清单条目、本机现有字节（可无）、下载到的字节（本机哈希已一致时为无）、
该路径是否被本机记录占用、本机密钥与 Ks 是否不同、两个加解密器（Ks 的与 Kt 的）。

| 顺序 | 条件 | 决策 |
|---|---|---|
| 1 | 未提供下载字节（本机字节哈希已与清单一致）且 Ks ≠ Kt | `rewrapInPlace`：Ks 解密本机字节 → Kt 重加密 → **原地替换** |
| 2 | 同上且 Ks = Kt | `alreadySynchronized`：无需任何处理 |
| 3 | 有下载字节 → 先哈希校验 | 不一致 → `verificationFailed`（给出期望/实际哈希），继续处理其余文件 |
| 4 | 哈希一致，且本机路径被既有记录占用、本机字节与备份不同 | `conflictKeptLocal`：**保留本机版本**，备份版本仅校验不落地 |
| 5 | 哈希一致，其余情况 | `writeRestored`：Ks 解密 → （Ks ≠ Kt 时）Kt 重加密 → 落盘（落盘的一律是 **Kt** 密文） |
| — | Ks 解密失败（哈希对得上但密文不是这把密钥加密的） | 按 `verificationFailed` 报告，不写入坏数据 |

补充：
- 「未提供下载字节但本机也无字节」属调用方失误，按 `verificationFailed` 如实上报。
- 落盘必须原子（iOS：同目录临时文件 + 原子替换；进程中途被杀不留半截文件）。
- 全部结果如实进恢复报告，**绝不静默**。

### 7.3 库合并（`LibrarySerializer.importPayload`）——按 id 非破坏性

铁律：**绝不删除、绝不改写本机已有数据**。逐实体逐条：

| 情形 | 处置 |
|---|---|
| 本机没有该 id | 插入备份记录，按 id 重建引用关系 |
| 本机有该 id 且逐字段一致 | 跳过（计入 `skippedIdentical`） |
| 本机有该 id 但内容不同 | **保留本机**，冲突条目如实记入 `conflictsKeptLocal`（形态 `"实体:id"`，如 `"Capture:cap-1"`），绝不静默吞掉 |

精确规则：

1. **插入顺序**（父实体先落，子实体才能接上引用）：
   `Project → Site → Category → Template → WatermarkRule → Tag → Capture → Photo → FileAsset → AuditLog → Subcontractor → SubcontractorOfficer → Hazard → UserProfile → ChecklistItem`。
   隐患必须排在 Capture/Photo 之后：它的整改前后证据引用记录 id；
   分包商必须排在安全员与隐患之前：两者都引用分包商 id。
2. 关系重建：`Site.projectId` → Project 对象；`Template.categoryId` → Category；
   `WatermarkRule.templateId` → Template；`Photo.captureId` → Capture；
   `FileAsset.photoId` → Photo；`AuditLog.captureId` → Capture；
   `Subcontractor.projectId` → Project；`SubcontractorOfficer.subcontractorId` → Subcontractor；
   `Hazard.subcontractorId` → Subcontractor；
   `Hazard.beforeCaptureIds` / `afterCaptureIds` 逐个查 Capture 重建（SwiftData 反向指针
   `Capture.hazardBefore` / `hazardAfter` 随关系自动接上）。
   **引用的对象不在快照里时跳过该引用，不阻断恢复**（标签、分包商、证据记录同规则）；
   隐患单据本身必须插入——证据丢了单据不能丢。
3. 枚举 raw 值未知 → 按表 §5.2 回落，不报错。
4. **UserProfile 单例**：本机已有任何配置 → 保留本机（新手机上恢复后仍以本机当前设置为准）；
   全新装机才把备份里的设置带过来。
5. **ChecklistItem 去重键是内容**：`(categoryId, name, isBuiltIn)` 三元组相同即视为同一条
   ——**不比较 id 与 createdAt**（内置词条每次启动幂等补种，两台设备的 id 天然不同，
   按 id 合并会插出同名重复词条）。键相同 → 跳过；键不同（含同内容不同 id 的内置词条）→ 跳过。
   即：词条只有「本机没有这个内容键」时才插入。
6. **三个新实体均按 id 合并**（Subcontractor / SubcontractorOfficer / Hazard 都有独立 id，
   无需内容键去重；与 ChecklistItem 的内容键规则相区分）。旧备份缺这三个 section
   → 解码为空，合并零插入零冲突；恢复旧备份**不得**删除/改写本机已有的新实体数据。
7. 序列化器**从不**调用保存：写库时机归编排器（恢复是「文件先落地、库后合并」的多阶段流程，
   中途取消不应留下半截合并）。合并全部完成后由调用方一次性保存。
8. 合并报告（跨平台需对齐的三组数字）：各实体新增条数（键为实体名，
   如 `Capture` / `Photo` / `FileAsset` / `Subcontractor` / `SubcontractorOfficer` /
   `Hazard` / `UserProfile` / `ChecklistItem`…）、`skippedIdentical` 总数、
   `conflictsKeptLocal` 标签数组。

### 7.4 缩略图重建

- 照片：从恢复后的原图密文（**本机密钥 Kt** 加密）现解现建明文 JPEG 缩略图，
  落缓存目录（iOS：`Caches/thumbs/<photoId>@<maxEdge>.jpg`，默认 maxEdge = 512）。
- 视频：缩略图由各平台播放器取首帧重建（iOS 用 AVFoundation 取 0.5s 处，失败退 0s；长边 ≤ 1024）。
- 单张失败不阻断恢复整体：缩略图缺失只影响列表流畅度，界面回落占位图。只计成功数。

### 7.5 失败上报

| 失败 | 行为 |
|---|---|
| 密码不对 / key.wrap 被改 | 终止，不动本机任何文件 |
| 清单版本不认识 / JSON 损坏 | 终止 |
| 媒体哈希不符 | 该文件记 `verificationFailed`（期望/实际哈希），**继续处理其余文件**；最后统一报告 |
| 库快照 schemaVersion 不认识 | 终止（此时文件可能已落盘，重跑幂等） |
| 单个文件解密失败 | 按 `verificationFailed` 报告，不写入坏数据 |

---

## 8. 平台侧注意事项（格式层之外，但影响互通）

| 事项 | iOS 现状 | 跨平台要求 |
|---|---|---|
| Ks 保管 | Keychain（ThisDeviceOnly 默认） | 各平台等价安全存储；Ks 永不写明文文件 |
| KEK 缓存（免重输密码的自动备份） | Keychain account `backup-wrap-key` + UserDefaults 存盐与迭代 | 各平台自定；盐与迭代不是机密，KEK 是 |
| 改密码 | 立即用新 KEK 重写远端 key.wrap（否则「改完密码还没备份」的窗口期内远端封装指向旧密码） | 同规则 |
| 每轮备份 | 重写 key.wrap / library.enc / manifest.json（Ks 可能轮换，封装必须跟随） | 同规则 |
| 密文文件排除系统云备份 | iOS 给沙盒密文文件打 `isExcludedFromBackup` 标记（防 iCloud 双重备份） | 各平台按需；与备份包本身无关 |
| 时间基准 | 全部 ISO-8601 UTC | 各平台解析时接受秒精度 |

---

## 9. 测试向量

真实代码生成的加密样本见 **`docs/vectors/`**，目录结构与生成方法、期望中间值
（KEK 十六进制、各明文/密文 SHA-256、解密期望）全部记录在 `docs/vectors/README.md`。

| 向量 | 覆盖 |
|---|---|
| `case-1-empty-library` | 空库备份（recordCount = 0，files = []；三个新 section 键整个缺失——正是「旧备份」形态） |
| `case-2-photo-video` | 1 照片记录 + 1 视频记录 + 工程/地点/栏目/标签/审计/配置/词条全套关系；ProjectDTO 配置五字段全量非默认；Capture `provenance=camera/imported`、`subcontractorID` 缺省 |
| `case-3-wrong-password` | 错误密码失败路径（GCM 认证失败 → 统一按密码错误报） |
| `case-4-corrupted-file` | 密文翻转一个字节 → 哈希校验失败如实报告 |
| `case-5-subcontractor-hazard` | 批次 A 三实体全字段：2 分包商（在册/清退）+ 2 安全员（持证/未持证）+ 1 隐患（编号/时限/五要素/整改前后 Capture 引用）+ 证据媒体；Capture `provenance=lockscreen/camera`、`subcontractorID=sub-vector-1`；ProjectDTO 配置键缺省（旧形态） |

> 全部向量样本可逐字节复现（生成器对 GCM nonce 使用按标签派生的固定值、快照明文按
> `sortedKeys` 编码，仅用于测试向量；生产加密必须每次随机 nonce）。期望哈希与字节数
> 以 `docs/vectors/README.md` 为准。

明文样本（解密后应逐字节等于的参照）与逐文件哈希见同目录 `plaintext/` 与 README。

---

## 10. 实现方检查清单

Windows 验真器 / Android / 鸿蒙拍摄端按此自验，全部打勾才算实现完成。

**清单（manifest.json）**

- [ ] 解析 `manifest.json`：未知字段忽略；`formatVersion ≠ 1` 报错；缺字段/坏 JSON 报错
- [ ] `files[].path` 接受库内相对路径并拒绝越界写法（绝对路径、`..`、空、NUL）
- [ ] `files[].byteCount` 之和能对上实际媒体总字节
- [ ] 能正确处理 `files = []` 的空库包

**密钥封装（key.wrap）**

- [ ] 解析信封：`version ≠ 1` 报错；`kdf ≠ "PBKDF2-HMAC-SHA256"` 报错
- [ ] PBKDF2-HMAC-SHA256（盐 = `salt` 解 base64，迭代 = `iterations`，dkLen = 32）派生 KEK
- [ ] 盐 < 16 字节报错；`iterations ≤ 0` 报错
- [ ] KEK + `wrapped` 做 AES-256-GCM 开封：combined 解析（≥ 28 字节，nonce 取前 12，tag 取末 16），无 AAD
- [ ] 认证失败与密码错误统一按「密码不对」上报
- [ ] 解封结果 ≠ 32 字节报错
- [ ] 封装方向：每次新随机盐（32 字节）+ 新随机 nonce；同密码两次封装密文不同

**媒体/库密文（FileCrypto）**

- [ ] AES-256-GCM combined：`nonce(12) | ciphertext | tag(16)`，无 AAD、无文件头
- [ ] 解密失败按认证失败处理，不写坏数据
- [ ] 密钥长度 ≠ 32 字节在构造时即报错

**库快照（library.enc）**

- [ ] 解密后按 JSON 解析（不依赖键序）；`schemaVersion ≠ 1` 报错
- [ ] 「键缺失 = 显式 null = 无值」三条路都测过；无 profile 的包顶层没有 `userProfile` 键
- [ ] 旧备份（无 `subcontractors` / `subcontractorOfficers` / `hazards` 三个键）照常恢复；
      新备份的三个键被旧实现忽略；恢复旧备份不删本机已有的新实体数据
- [ ] 旧备份缺 `CaptureDTO.provenance` / `subcontractorID`、`ProjectDTO` 配置字段键（或显式 null）
      照常解码为 nil 并按默认值恢复（`camera` / `small` / `安字第` / `安质部`）；新备份的追加键被旧实现忽略
- [ ] `\/` 转义（Apple 输出特征）能正常解析
- [ ] §5.1 全部 DTO 字段可解析；`mapTileData` 等 base64 字段正确解码
- [ ] §5.2 枚举 raw 值对照正确，未知 raw 值按回落处理
- [ ] `recordCount` 复算一致（15 集合 + userProfile；旧备份为 12 集合 + userProfile）

**完整性**

- [ ] 逐文件 SHA-256（小写 hex）对**密文**复算，与清单比对；任何不一致如实报告，绝不静默跳过
- [ ] 单文件校验失败不中断其余文件

**恢复**

- [ ] 密码错误时本机零写入
- [ ] §7.2 决策树逐条实现（顺序敏感：哈希校验先于冲突判定）
- [ ] §7.3 非破坏性合并逐条实现：同 id 一致跳过 / 不一致保留本机并报告 / 缺失插入；
      UserProfile 保留本机；ChecklistItem 按内容键去重；悬空引用跳过不阻断
- [ ] 分包商删除 → 隐患受检单位置空的往返可复现（恢复端不得凭空挂回分包商）；
      隐患引用的 Capture 缺失时单据存活、引用置空
- [ ] 落盘原子替换；恢复后整库只有本机密钥（Kt）能解开全部文件
- [ ] 缩略图可由恢复后的原图密文重建；单张失败不阻断

**备份（拍摄端）**

- [ ] 入包路径集合 = §2.3（加密资产 ∪ 照片路径；缩略图排除）
- [ ] 清单最后写；增量判断按密文哈希
- [ ] 每轮重写 key.wrap（Ks 轮换后封装跟随）；改密码后立即重写远端封装
- [ ] 读不到的本机文件如实上报，不静默

# 备份格式测试向量（v1）

配套 `docs/backup-format-spec-v1.md` §9。全部样本由仓库内 `csc-vectors` 可执行目标
（`Sources/csc-vectors/main.swift`）生成：清单/信封/快照结构与哈希走 **CSCore 的真实格式层**
（`BackupManifest` / `KeyWrapEnvelope` / `LibraryPayload` / `BackupHashing`），
GCM 加密为逐字节可复现使用按标签派生的固定 nonce（combined 形态与 `FileCrypto` 一致），
生成器内置自检用 `FileCrypto` 解密、`BackupKeyWrapper` 解封、`BackupVerifier` 校验
逐项通过后才写盘。

再生成：仓库根目录执行 `swift run csc-vectors`（会整目录重写 `docs/vectors/`）。

## 生成脚本导出的哈希参考（每项均为实测值，见下）

- `kek_hex`：`28687d71a78ec54b3e078e5e1ed9eb7dc61e0e5997d5a8003c32a751fc5339ac`（密码+盐+迭代派生的封装密钥）
- `wrong_kek_hex`：`a0255103918d6ffca2d36701b965b75e871ad55ff7057488d8ae10a1db4528cc`（错误密码派生，用于失败路径）

## 固定参数（全部向量共用）

| 参数 | 值 | 备注 |
|---|---|---|
| 主密钥 Ks（hex） | `0102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f20` | 32 字节 `0x01…0x20`；媒体与 library.enc 的加密密钥 |
| 目标设备密钥 Kt（hex） | `2122232425262728292a2b2c2d2e2f303132333435363738393a3b3c3d3e3f40` | 32 字节 `0x21…0x40`；重加密演练用，不出现在任何备份包里 |
| 备份密码 | `csc-vector-2026` | |
| 错误密码 | `wrong-password` | |
| 盐（hex / base64） | `000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f` / `AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8=` | 32 字节固定值；真实 App 每次随机，向量取固定盐使 KEK 可复现 |
| 迭代次数 | `600000` | `BackupKeyWrapper.defaultIterations` |
| KEK（hex，期望中间值） | `28687d71a78ec54b3e078e5e1ed9eb7dc61e0e5997d5a8003c32a751fc5339ac` | PBKDF2-HMAC-SHA256(密码, 盐, 600000, dkLen=32)，确定性 |
| 错误密码的 KEK（hex） | `a0255103918d6ffca2d36701b965b75e871ad55ff7057488d8ae10a1db4528cc` | PBKDF2(“wrong-password”, 同盐, 同迭代) |
| exportedAt | `2025-10-09T09:10:00Z` | |
| manifest createdAt | `2025-10-09T09:18:20Z` | |
| deviceName / appVersion | `vector-source-iphone` / `0.1.0 (1)` | |

**可复现性与随机性**：PBKDF2 派生是确定性的（KEK 十六进制值可逐位复现）。
为了让仓库冻结样本可重复重跑，**向量生成器**对 GCM nonce 取按加密标签派生的固定
12 字节（`SHA256(label)` 前 12 字节），并让库快照明文按 `sortedKeys` 编码——
因此同一份生成器代码连续运行两次产出逐字节相同的样本（`git diff` 干净）。
生产实现（`FileCrypto` / `BackupKeyWrapper`）**必须**每次随机生成 nonce，绝不重用；
固定 nonce 只存在于测试向量生成器。下方每条期望值都对应当前冻结文件。

## 目录结构

```
case-1-empty-library/     空库备份
  manifest.json / key.wrap / library.enc
case-2-photo-video/       1 照片记录 + 1 视频记录 + 全套支撑实体
  manifest.json / key.wrap / library.enc
  files/Photos/original/cap-vector-photo.enc
  files/Photos/watermarked/cap-vector-photo.enc
  files/Videos/cap-vector-video.enc
  files/Videos/cap-vector-video-wm.enc
case-3-wrong-password/    与 case-1 相同的包（自包含），配错误密码走失败路径
case-4-corrupted-file/    与 case-2 相同的包，但照片原图密文第 0 字节翻转
case-5-subcontractor-hazard/  分包商 + 专职安全员 + 隐患（批次 A 实体全字段）
  manifest.json / key.wrap / library.enc
  files/Photos/original/cap-vector-before.enc
  files/Photos/watermarked/cap-vector-before.enc
  files/Photos/original/cap-vector-after.enc
  files/Photos/watermarked/cap-vector-after.enc
plaintext/                解密参照（密文用 Ks 解密后应与这些文件逐字节一致）
  photo-original.jpg / photo-watermarked.jpg
  video-original.bin / video-watermarked.bin
  hazard-before-original.jpg / hazard-before-watermarked.jpg
  hazard-after-original.jpg / hazard-after-watermarked.jpg
  library-case-1.json / library-case-2.json / library-case-5.json
```

## case-1-empty-library：空库备份

- 未做任何种子数据的真空库：12 个实体数组全空、无 userProfile → `recordCount = 0`、`files = []`。
- `library.enc` 明文 = `plaintext/library-case-1.json`（218 字节）。
  注意顶层**没有 `userProfile` 键**，也**没有 `subcontractors` / `subcontractorOfficers` /
  `hazards` 三个键**（可选字段省略键，见规范 §5）——这份空库样本同时就是
  「旧版备份无新 section」的向后兼容用例。
- 期望：清单 `formatVersion=1`；`recordCount=0`；library.enc 解密后 JSON 的
  `schemaVersion=1`；对空库恢复 = 什么都不插入（全部跳过/无冲突）。

## case-2-photo-video：1 照片 + 1 视频

内容（`recordCount = 87`）：

| 实体 | 条数 | 要点 |
|---|---|---|
| categories | 9 | 九栏目（`daily_patrol`…`civilized_construction`，中文名与 App 端展示一致） |
| projects / sites | 1 / 1 | `厦沙高速` / `基坑东侧`（24.79, 118.08）；ProjectDTO 配置字段全量非默认：`scale=large`、`fullTitle=中铁十二局集团厦沙高速项目部`、`noticePrefix=厦沙安字第`、`departmentName=安全质量部`、`parentCompanyTitle=中铁十二局集团第一工程有限公司` |
| templates / watermarkRules | 1 / 1 | 规则挂模板 id `tpl-vector-1` |
| captures | 2 | `cap-vector-photo`（hazard，已归档，挂 2 个标签，带 8×8 PNG 小地图瓦片，`provenance=camera`，`subcontractorID` 缺省）；`cap-vector-video`（daily_patrol，**待归档** `isArchived=false`，`provenance=imported`，`subcontractorID` 缺省） |
| photos | 2 | 照片 role=`cover`；视频 role=`video`、`durationSeconds=12.5` |
| fileAssets | 6 | 每媒体 3 行：original / watermarked（密文）+ thumb（明文，**不进 files/**，只有资产行） |
| tags | 2 | 多对多由 `CaptureDTO.tagIds` 单侧表达 |
| auditLogs | 1 | `move` 动作，挂照片记录 |
| userProfile | 1 | 单例 id `user-profile-singleton`，主题 dark |
| checklistItems | 60 | 直接取 CSCore `BuiltInChecklist.items`（与真机装机补种同源） |
| （三个新 section） | 无 | 顶层**没有** `subcontractors` / `subcontractorOfficers` / `hazards` 键——nil 走 encodeIfPresent 省略，同「旧备份」形态 |

注：`library-case-2.json` 相对上一版冻结样本新增了 `projects[].scale/fullTitle/noticePrefix/departmentName/parentCompanyTitle`
与 `captures[].provenance`（`cap-vector-video` 的 `subcontractorID` 为 nil 故省略键）；
当前实现按 `sortedKeys` 输出（键序仍不作承诺，规范 §5）。三个新 section 键缺失。

期望中间值（当前冻结样本）：

| 文件 | 字节数 | SHA-256 |
|---|---|---|
| `plaintext/photo-original.jpg` | 822 | `8433906ecbe6ba2173fbdb7cb4493d8d29329d8cd90c371b4596878fec793a8f` |
| `plaintext/photo-watermarked.jpg` | 865 | `f0d4682f716de95a3e398f338854bb93a45fd5b67fe2f549d739bf4a2f95d9b2` |
| `plaintext/video-original.bin` | 2048 | `4dddad41ecee95591e3897bda624cc97436c5c6ff92879ef0fe961cf4b870258` |
| `plaintext/video-watermarked.bin` | 4096 | `c0f238bbcae8dfb3b7ee3a7fcb98c566b37174bbe62a79ac03b929131babe27a` |
| `plaintext/library-case-2.json` | 13936 | `19aa2ec2e507d0887fe64d68ec9bfa8876e59a1fd0083b1c864d35a04e8680fa` |
| `library.enc`（密文） | 13964 | `d3ff0583dd997b987a5cfe9505add31f6911228d884953814890b25bf6a29c1b` |
| `files/Photos/original/cap-vector-photo.enc` | 850 | `4b0a6e5e1669d102910048e90cf79e2967ce5d1036a66c823d7c2b2338cb3a7c` |
| `files/Photos/watermarked/cap-vector-photo.enc` | 893 | `310b6d5e76b3b7bbfd716accd96f07f30d7a81645a0f1b3ff04d752533ea1dfa` |
| `files/Videos/cap-vector-video.enc` | 2076 | `8ac1a8d8664037413e31218cc07b27d55dd4b70ad0a9ab6697dd813b177c8623` |
| `files/Videos/cap-vector-video-wm.enc` | 4124 | `db58510b9d4ca0228f613aed2e0f7fa892cd20834b8c2f9964c7c40b33ee6fac` |

验证步骤（实现方）：
1. 清单 4 条 `files[].sha256` == 上表 4 个媒体密文实算 SHA-256（小写 hex）；
2. `key.wrap`：盐解 base64 + 密码 + 600000 → 必须得到 KEK `2868…39ac`；
   用 KEK 对 `wrapped` 做 AES-256-GCM 开封（combined：nonce 前 12 / tag 末 16，无 AAD）
   → 明文 == Ks `0102…1f20`；
3. `library.enc` 用 Ks 解密 → 字节 == `plaintext/library-case-2.json`（13936 字节）；
4. 4 个媒体密文用 Ks 解密 → 分别等于 `plaintext/` 下 4 个参照文件；
5. `PhotoDTO.originalHash` == 对应明文的 SHA-256（如照片原图 `8433…3a8f`）。

## case-3-wrong-password：错误密码失败路径

- 三个固定文件与 case-1 相同（自包含）。
- 期望：用密码 `csc-vector-2026` → 解封成功得到 Ks；
  用 `wrong-password` → PBKDF2 得 KEK `a025…28cc`，GCM 认证失败 →
  **统一按「密码不对」报错**（iOS 枚举 `wrongPassword`），且恢复流程在写任何本机文件之前终止。
- 也可以只把 `wrong-password` 派生的 KEK 直接对 `wrapped` 开封来验证 GCM 失败，
  不需要跑完整恢复流程。

## case-4-corrupted-file：损坏密文失败路径

- 与 case-2 相同的清单（`files[0].sha256` 仍是完好密文的哈希），但
  `files/Photos/original/cap-vector-photo.enc` 的**第 0 字节被翻转**（`^= 0x01`）。
- 期望：该文件复算 SHA-256 = `d4798a9d24a4cb37970d68711ec2e98f89c4dde3b93e2daf2b9dc5642024942c`
  ≠ 清单登记的 `4b0a…3a7c` → 如实报告「校验失败」（给出期望/实际哈希），
  **继续处理其余 3 个文件**，绝不静默跳过；该文件不落地。
- 其余 3 个媒体文件与 library.enc 仍应全部通过（可与 case-2 的期望值逐项对照）。

## case-5-subcontractor-hazard：分包商 + 专职安全员 + 隐患

批次 A 三个新实体的完整样本（`recordCount = 23`）。模板/规则/标签/词条/配置省略
（空数组或缺省键），聚焦新 section 本身。新增固定日期（其余共用上方固定参数）：

| 日期 | 值（UTC） | 用途 |
|---|---|---|
| d6 | `2025-10-09T09:01:40Z` | 分包商/安全员/隐患 createdAt |
| d7 | `2025-10-10T12:40:00Z` | 隐患整改时限 `deadline`（通知单口径） |
| d8 | `2025-10-10T12:48:20Z` | 治理方案时限 `majorPlanDeadline`（方案口径） |
| d9 / d10 | `2025-10-09T09:03:20Z` / `2025-10-09T09:05:00Z` | 整改前/后记录 capturedAt |

内容（`recordCount = 23`）：

| 实体 | 条数 | 要点 |
|---|---|---|
| projects | 1 | `proj-vector-1` 厦沙高速；ProjectDTO 配置字段全部缺省（`scale`/`fullTitle`/`noticePrefix`/`departmentName`/`parentCompanyTitle` 键省略，恢复按默认值） |
| categories | 9 | 九栏目全集（记录的 categoryId 引用它们） |
| captures | 2 | `cap-vector-before`（rectify_before，`provenance=lockscreen`，`subcontractorID=sub-vector-1`）/ `cap-vector-after`（rectify_after，`provenance=camera`，`subcontractorID=sub-vector-1`） |
| photos | 2 | role=`before` / role=`after`，`originalHash` = 对应明文 SHA-256 |
| fileAssets | 4 | 每媒体 2 行（original / watermarked，密文），无 thumb 行 |
| subcontractors | 2 | `sub-vector-1` 在册（workerCount=120，挂 proj-vector-1）；`sub-vector-2` 清退（`discharged`，workerCount=0） |
| subcontractorOfficers | 2 | `off-vector-1` 持证 / `off-vector-2` 未持证，都挂 `sub-vector-1` |
| hazards | 1 | `hz-vector-1`：编号「安字第 261219-01 号」、受检单位 `sub-vector-1`、整改时限 d7、五要素齐备、`beforeCaptureIds=["cap-vector-before"]`、`afterCaptureIds=["cap-vector-after"]` |

期望中间值（当前冻结样本）：

| 文件 | 字节数 | SHA-256 |
|---|---|---|
| `plaintext/hazard-before-original.jpg` | 825 | `ac128d6936aa1ea4684d3d6cc1919fc062cf703ad47c968af6a8311cf9e1f9c6` |
| `plaintext/hazard-before-watermarked.jpg` | 861 | `f088e41c95595724d931a1cf9a66120696bba0c2f0d72d9ac7e7ef78d96c6155` |
| `plaintext/hazard-after-original.jpg` | 822 | `68711f67d5970fd8eceb67370de6f77473999f32025064c8514a8f3699439a0a` |
| `plaintext/hazard-after-watermarked.jpg` | 865 | `05c7836307f6db67124840091cd2d8f612e143f6141b7df1cbe7293db90fa66c` |
| `plaintext/library-case-5.json` | 4277 | `49e26f6e7b5ab8054e554403318c62cf3ea26c767edf2b700724ac8fecf04ad5` |
| `library.enc`（密文） | 4305 | `fccaeeb00dffbdd33942fae144aa8ece9e7e98cc9f638a571db952c31b32e61e` |
| `files/Photos/original/cap-vector-before.enc` | 853 | `3f732e939cf9e97630e7dfee6dce9d1651b62288e5bb29dc5b09b25ca0a2f389` |
| `files/Photos/watermarked/cap-vector-before.enc` | 889 | `c2bd9a0048d4ae551b7bac621a665f069ae91f98193c56d9a0ab061c9ba6dd63` |
| `files/Photos/original/cap-vector-after.enc` | 850 | `51a7051e3274401107d1dacccd752e6938c08eb1c7c9b030a030a7f26a5cdc07` |
| `files/Photos/watermarked/cap-vector-after.enc` | 893 | `14faafc20a50a266f5dc7eb9b8b51cb966ec791f3484e12537dae8727fe41e0f` |

验证步骤（实现方，与 case-2 同法）：
1. 清单 4 条 `files[].sha256` == 上表 4 个媒体密文实算 SHA-256；
2. `library.enc` 用 Ks 解密 → 字节 == `plaintext/library-case-5.json`（4277 字节）；
3. 4 个媒体密文用 Ks 解密 → 分别等于 `plaintext/` 下 4 个参照文件；
4. 解析快照：`subcontractors=2` / `subcontractorOfficers=2` / `hazards=1`，
   隐患的 `beforeCaptureIds`/`afterCaptureIds` 指向同快照内的记录 id；
   两条记录的 `provenance` 分别为 `lockscreen`/`camera`、`subcontractorID` 均为 `sub-vector-1`；
   `projects[0]` 的配置字段键省略（按默认值恢复：`scale=small`、`noticePrefix=安字第`、`departmentName=安质部`）；
   合并恢复后 `recordCount` 复算 = 23。

## 覆盖矩阵

| 向量 | 清单解析 | 密钥封装 | 媒体解密 | 库快照解析 | 失败路径 |
|---|---|---|---|---|---|
| case-1 | files=[]、recordCount=0 | ✓ | 无 | 空数组、无 userProfile 键、无三个新 section 键（旧备份形态；无工程/记录故新 DTO 键也缺省） | — |
| case-2 | 4 条目、全集实体 | ✓ | 照片+视频 | 12 实体、多对多、枚举、base64 瓦片、Project 配置全字段、Capture provenance=camera/imported | — |
| case-3 | — | 错误密码 → wrongPassword | — | — | ✓（解封失败） |
| case-4 | 哈希比对 | — | — | — | ✓（校验失败） |
| case-5 | 4 条目 | ✓ | 整改前/后照片 | 15 实体、三个新 section、隐患证据 id 引用、双状态枚举、Capture provenance=lockscreen/camera + subcontractorID、Project 配置键缺省 | — |

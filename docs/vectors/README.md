# 备份格式测试向量（v1）

配套 `docs/backup-format-spec-v1.md` §9。全部样本由仓库内 `csc-vectors` 可执行目标
（`Sources/csc-vectors/main.swift`）调用 **CSCore 的真实格式层**
（`BackupManifest` / `KeyWrapEnvelope` / `LibraryPayload` / `FileCrypto` /
`BackupKeyWrapper` / `BackupHashing`）生成，生成器内置自检（解封、解密、哈希校验
逐项断言通过后才写盘）。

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

**可复现性与随机性**：PBKDF2 派生是确定性的（KEK 十六进制值可逐位复现）；
GCM nonce 每次生成随机，因此**密文字节不可逐位重现**——实现方校验的是
仓库里冻结样本的自洽性（下方每条期望值都对应当前冻结文件）。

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
plaintext/                解密参照（密文用 Ks 解密后应与这些文件逐字节一致）
  photo-original.jpg / photo-watermarked.jpg
  video-original.bin / video-watermarked.bin
  library-case-1.json / library-case-2.json
```

## case-1-empty-library：空库备份

- 未做任何种子数据的真空库：12 个实体数组全空、无 userProfile → `recordCount = 0`、`files = []`。
- `library.enc` 明文 = `plaintext/library-case-1.json`（218 字节）。
  注意顶层**没有 `userProfile` 键**（可选字段省略键，见规范 §5）。
- 期望：清单 `formatVersion=1`；`recordCount=0`；library.enc 解密后 JSON 的
  `schemaVersion=1`；对空库恢复 = 什么都不插入（全部跳过/无冲突）。

## case-2-photo-video：1 照片 + 1 视频

内容（`recordCount = 87`）：

| 实体 | 条数 | 要点 |
|---|---|---|
| categories | 9 | 九栏目（`daily_patrol`…`civilized_construction`，中文名与 App 端展示一致） |
| projects / sites | 1 / 1 | `厦沙高速` / `基坑东侧`（24.79, 118.08） |
| templates / watermarkRules | 1 / 1 | 规则挂模板 id `tpl-vector-1` |
| captures | 2 | `cap-vector-photo`（hazard，已归档，挂 2 个标签，带 8×8 PNG 小地图瓦片）；`cap-vector-video`（daily_patrol，**待归档** `isArchived=false`） |
| photos | 2 | 照片 role=`cover`；视频 role=`video`、`durationSeconds=12.5` |
| fileAssets | 6 | 每媒体 3 行：original / watermarked（密文）+ thumb（明文，**不进 files/**，只有资产行） |
| tags | 2 | 多对多由 `CaptureDTO.tagIds` 单侧表达 |
| auditLogs | 1 | `move` 动作，挂照片记录 |
| userProfile | 1 | 单例 id `user-profile-singleton`，主题 dark |
| checklistItems | 60 | 直接取 CSCore `BuiltInChecklist.items`（与真机装机补种同源） |

期望中间值（当前冻结样本）：

| 文件 | 字节数 | SHA-256 |
|---|---|---|
| `plaintext/photo-original.jpg` | 822 | `8433906ecbe6ba2173fbdb7cb4493d8d29329d8cd90c371b4596878fec793a8f` |
| `plaintext/photo-watermarked.jpg` | 865 | `f0d4682f716de95a3e398f338854bb93a45fd5b67fe2f549d739bf4a2f95d9b2` |
| `plaintext/video-original.bin` | 2048 | `4dddad41ecee95591e3897bda624cc97436c5c6ff92879ef0fe961cf4b870258` |
| `plaintext/video-watermarked.bin` | 4096 | `c0f238bbcae8dfb3b7ee3a7fcb98c566b37174bbe62a79ac03b929131babe27a` |
| `plaintext/library-case-2.json` | 13680 | `6c9c2e23200acbfe58319594e2c8abf0b40ebc19b7e30c9fc6e71e4ebeee4ebb` |
| `library.enc`（密文） | 13708 | `c32fe74771422e50da53a3c0c98fd6bb7b09dff5b22778c288a5fc4cc86c2671` |
| `files/Photos/original/cap-vector-photo.enc` | 850 | `664b857447ec605e4bc1d45dc0224dba9d806fb088002da1a2a12f2e36690f84` |
| `files/Photos/watermarked/cap-vector-photo.enc` | 893 | `79ff3cccbf5c3443b1a491e844b5aa6e1435f264f65fe9e36ea07662a3b88726` |
| `files/Videos/cap-vector-video.enc` | 2076 | `9790c5dd87aec3ed9e6e3d8a4c0041f81f7710d15be1f7554a0aca3864ce11d9` |
| `files/Videos/cap-vector-video-wm.enc` | 4124 | `6849fddc3c2036b2e2555b6bea1465defec3be24b6cf02d24c5fc777bf267871` |

验证步骤（实现方）：
1. 清单 4 条 `files[].sha256` == 上表 4 个媒体密文实算 SHA-256（小写 hex）；
2. `key.wrap`：盐解 base64 + 密码 + 600000 → 必须得到 KEK `2868…39ac`；
   用 KEK 对 `wrapped` 做 AES-256-GCM 开封（combined：nonce 前 12 / tag 末 16，无 AAD）
   → 明文 == Ks `0102…1f20`；
3. `library.enc` 用 Ks 解密 → 字节 == `plaintext/library-case-2.json`（13680 字节）；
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
- 期望：该文件复算 SHA-256 = `3928a8d055e3a4011e84161e87b1d20064dba3f2f8a15b9a4794403be9883414`
  ≠ 清单登记的 `664b…0f84` → 如实报告「校验失败」（给出期望/实际哈希），
  **继续处理其余 3 个文件**，绝不静默跳过；该文件不落地。
- 其余 3 个媒体文件与 library.enc 仍应全部通过（可与 case-2 的期望值逐项对照）。

## 覆盖矩阵

| 向量 | 清单解析 | 密钥封装 | 媒体解密 | 库快照解析 | 失败路径 |
|---|---|---|---|---|---|
| case-1 | files=[]、recordCount=0 | ✓ | 无 | 空数组、无 userProfile 键 | — |
| case-2 | 4 条目、全集实体 | ✓ | 照片+视频 | 12 实体、多对多、枚举、base64 瓦片 | — |
| case-3 | — | 错误密码 → wrongPassword | — | — | ✓（解封失败） |
| case-4 | 哈希比对 | — | — | — | ✓（校验失败） |

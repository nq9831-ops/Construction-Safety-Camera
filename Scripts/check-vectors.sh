#!/usr/bin/env bash
# 备份格式测试向量冻结校验（本地 / CI 共用）。
#
# 做法：把 csc-vectors 构建出来后，在临时目录里重跑一遍生成器（输出写到临时目录，
# 不污染仓库工作区），再与仓库里冻结的 docs/vectors/ 做**语义比对**。
#
# 为什么不直接 `git diff --exit-code docs/vectors`：
#   - GCM nonce 每次随机 → 所有 .enc / key.wrap 的密文字节必然变化；
#   - manifest.json 里的 files[].sha256 是密文哈希，随之变化；
#   - Swift JSONEncoder 的键序不作承诺 → plaintext/*.json 字节顺序也会变。
# 因此逐字节 diff 恒有差异、无法作为冻结判据。这里比对的是真正应该冻结的东西：
#   - 文件清单一致（不多不少，README.md 除外）；
#   - plaintext/*.json 解析后逐键相等；plaintext 二进制逐字节相等；
#   - manifest.json 除 files[].sha256 外全等（含 recordCount / byteCount / path）；
#   - key.wrap 除 wrapped（随机 nonce 的密文）外全等（kdf / salt / iterations）；
#   - 密文 .enc 字节数一致；
#   - 冻结样本自洽（manifest 的 byteCount / sha256 与冻结密文一致，case-4 故意损坏除外）；
#   - 生成器内置自检全部通过（输出里不得出现 false / 异常）。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

if ! command -v python3 >/dev/null 2>&1; then
  echo "错误：需要 python3 做向量 JSON 语义比对（macOS 自带或 brew install python）" >&2
  exit 1
fi

echo "==> 构建向量生成器 csc-vectors"
swift build --disable-sandbox --product csc-vectors >/dev/null

BIN="$(swift build --disable-sandbox --show-bin-path)/csc-vectors"
if [ ! -x "$BIN" ]; then
  echo "错误：找不到生成器可执行文件：$BIN" >&2
  exit 1
fi

TMP="$(mktemp -d "${TMPDIR:-/tmp}/csc-vectors-check.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

echo "==> 在临时目录重跑生成器（不污染 docs/vectors）"
LOG="$TMP/vectors.log"
if ! (cd "$TMP" && "$BIN" >"$LOG"); then
  echo "错误：csc-vectors 运行失败，日志如下：" >&2
  cat "$LOG" >&2
  exit 1
fi

if grep -qE ': false|异常！' "$LOG"; then
  echo "错误：生成器内置自检未全部通过：" >&2
  grep -nE ': false|异常！' "$LOG" >&2
  exit 1
fi

echo "==> 语义比对 docs/vectors 与重新生成结果"
python3 - "$ROOT/docs/vectors" "$TMP/docs/vectors" <<'PY'
import hashlib
import json
import os
import sys

frozen_root, generated_root = sys.argv[1], sys.argv[2]
IGNORED = {"README.md"}


def collect(root):
    files = {}
    for dirpath, _, names in os.walk(root):
        for name in names:
            path = os.path.join(dirpath, name)
            rel = os.path.relpath(path, root)
            if rel in IGNORED:
                continue
            files[rel] = path
    return files


def strip_volatile(obj, mode):
    """去掉每次生成都会变的字段：密文哈希与随机 nonce 封装密文。"""
    if isinstance(obj, dict):
        out = {}
        for k, v in obj.items():
            if mode == "manifest" and k == "sha256":
                continue
            if mode == "keywrap" and k == "wrapped":
                continue
            out[k] = strip_volatile(v, mode)
        return out
    if isinstance(obj, list):
        return [strip_volatile(v, mode) for v in obj]
    return obj


def load_json(path, kind):
    with open(path, "rb") as fh:
        data = json.load(fh)
    if kind == "manifest":
        return strip_volatile(data, "manifest")
    if kind == "keywrap":
        return strip_volatile(data, "keywrap")
    return data


def kind_of(rel):
    base = os.path.basename(rel)
    if base == "manifest.json":
        return "manifest"
    if base == "key.wrap":
        return "keywrap"
    if base.endswith(".json"):
        return "json"
    return "binary"


frozen = collect(frozen_root)
generated = collect(generated_root)
errors = []

only_frozen = sorted(set(frozen) - set(generated))
only_generated = sorted(set(generated) - set(frozen))
if only_frozen:
    errors.append("冻结目录多出文件（生成器不再产出）：" + ", ".join(only_frozen))
if only_generated:
    errors.append("生成器产出新文件（未冻结）：" + ", ".join(only_generated))

checked = 0
for rel in sorted(set(frozen) & set(generated)):
    kind = kind_of(rel)
    with open(frozen[rel], "rb") as fh:
        frozen_bytes = fh.read()
    with open(generated[rel], "rb") as fh:
        generated_bytes = fh.read()

    if kind in ("manifest", "keywrap", "json"):
        try:
            a = load_json(frozen[rel], kind)
            b = load_json(generated[rel], kind)
        except Exception as exc:  # noqa: BLE001
            errors.append(f"{rel}: JSON 解析失败：{exc}")
            continue
        if a != b:
            errors.append(f"{rel}: 语义不一致（冻结样本与重新生成结果不同）")
    elif rel.startswith("plaintext/"):
        if frozen_bytes != generated_bytes:
            errors.append(f"{rel}: 明文参照字节不一致")
    else:
        # 密文 .enc：nonce 随机导致字节不同，但长度必须一致（明文长度 + nonce12 + tag16）
        if len(frozen_bytes) != len(generated_bytes):
            errors.append(
                f"{rel}: 密文长度不一致（冻结 {len(frozen_bytes)}，生成 {len(generated_bytes)}）"
            )
    checked += 1

# 冻结样本自洽：manifest 的 byteCount / sha256 必须对得上冻结密文。
# case-4-corrupted-file 故意翻转了照片原图密文第 0 字节，跳过哈希比对。
for rel, path in sorted(frozen.items()):
    if os.path.basename(rel) != "manifest.json":
        continue
    case_dir = os.path.dirname(rel)
    if os.path.basename(case_dir) == "case-4-corrupted-file":
        continue
    with open(path, "rb") as fh:
        manifest = json.load(fh)
    for entry in manifest.get("files", []):
        target = os.path.join(frozen_root, case_dir, "files", entry["path"])
        if not os.path.exists(target):
            errors.append(f"{case_dir}: manifest 引用的文件不存在：{entry['path']}")
            continue
        with open(target, "rb") as fh:
            data = fh.read()
        if len(data) != entry["byteCount"]:
            errors.append(
                f"{case_dir}: {entry['path']} byteCount 不符（manifest {entry['byteCount']}，实际 {len(data)}）"
            )
        digest = hashlib.sha256(data).hexdigest()
        if digest != entry["sha256"]:
            errors.append(f"{case_dir}: {entry['path']} sha256 与 manifest 不符")

if errors:
    print("向量冻结校验失败：", file=sys.stderr)
    for err in errors:
        print("  - " + err, file=sys.stderr)
    sys.exit(1)

print(f"向量冻结校验通过：{checked} 个文件语义一致，冻结样本自洽。")
PY

echo "==> 完成"

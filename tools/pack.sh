#!/usr/bin/env bash
# 把某个模块目录打成可直接刷入的 Magisk zip。
#
#   ./tools/pack.sh modules/lgv60-hifi-mixer
#   ./tools/pack.sh modules/lgv60-hifi-mixer dist/lgv60-hifi-mixer-custom.zip
#
# 产物默认放 dist/，文件名取 module.prop 里的 id + version。
set -euo pipefail

SRC="${1:-}"
OUT="${2:-}"
[ -n "$SRC" ] || { echo "用法: $0 <模块目录> [输出 zip]"; exit 1; }
[ -f "$SRC/module.prop" ] || { echo "错误: $SRC 下没有 module.prop"; exit 1; }

id=$(sed -n 's/^id=//p'   "$SRC/module.prop" | tr -d '\r' | head -n1)
ver=$(sed -n 's/^version=//p' "$SRC/module.prop" | tr -d '\r' | head -n1)
[ -n "$id" ] || { echo "错误: module.prop 缺少 id="; exit 1; }
[ -n "$OUT" ] || OUT="dist/${id}-${ver}.zip"

mkdir -p "$(dirname "$OUT")"

# 打进 zip 时不带仓库文档
EXCLUDES=(README.md .gitignore .git)

pack_with_zip() {
  local args=()
  for e in "${EXCLUDES[@]}"; do args+=(--exclude "$e" --exclude "*/$e"); done
  ( cd "$SRC" && zip -qr -X "$(cd "$(dirname "$OUT")" && pwd)/$(basename "$OUT")" . "${args[@]}" )
}

pack_with_python() {
  python - "$SRC" "$OUT" "${EXCLUDES[@]}" <<'PY'
import os, stat, sys, zipfile
src, out, excludes = sys.argv[1], sys.argv[2], set(sys.argv[3:])
def mode(path):
    # .sh 一律 0755；vendor 下的无扩展名 ELF 服务也要可执行
    name = os.path.basename(path)
    if name.endswith(('.sh', '.prop', '.txt', '.xml', '.conf', '.apk', '.so')):
        return 0o644
    if name.endswith('-service'):
        return 0o755
    return 0o644
with zipfile.ZipFile(out, 'w', zipfile.ZIP_DEFLATED) as z:
    for root, dirs, files in os.walk(src):
        dirs[:] = [d for d in dirs if d not in excludes]
        for f in sorted(files):
            if f in excludes:
                continue
            full = os.path.join(root, f)
            arc = os.path.relpath(full, src).replace(os.sep, '/')
            zi = zipfile.ZipInfo(arc)
            zi.compress_type = zipfile.ZIP_DEFLATED
            zi.create_system = 3                      # unix，让权限位进 zip
            zi.external_attr = (stat.S_IFREG | mode(full)) << 16
            zi.date_time = (2026, 1, 1, 0, 0, 0)
            with open(full, 'rb') as fh:
                z.writestr(zi, fh.read())
print(f"packed {out}")
PY
}

if command -v zip >/dev/null 2>&1; then
  pack_with_zip
else
  pack_with_python
fi

echo "-> $OUT ($(du -h "$OUT" | cut -f1))"

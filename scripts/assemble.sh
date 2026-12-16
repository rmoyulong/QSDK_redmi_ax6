#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="$ROOT/artifacts"
IMG_DIR="$ROOT/openwrt/bin/targets/qualcommax/ipq807x"
QSDK_COMMIT="${QSDK_COMMIT:-unknown}"

rm -rf "$OUT"
mkdir -p "$OUT"

shopt -s nullglob
count=0
for f in "$IMG_DIR"/*redmi_ax6*; do
  case "$f" in
    *.bin|*.ubi|*.itb|*.img|*.fit)
      cp -v "$f" "$OUT/"
      count=$((count + 1))
      ;;
  esac
done

if [[ "$count" -eq 0 ]]; then
  echo "[assemble] 未找到 redmi_ax6 固件镜像，目录内容如下：" >&2
  ls -R "$IMG_DIR" 2>/dev/null | head -80 >&2
  exit 1
fi

# 校验和
( cd "$OUT" && sha256sum *.bin *.ubi *.itb *.img *.fit 2>/dev/null > sha256sums.txt || true )

# 构建信息
cat > "$OUT/build-info.txt" <<EOF
设备:        Redmi AX6 (IPQ8071A, 512MB RAM, 128MB NAND)
源码:        QSDK 14.0 (everything411/qsdk @ $QSDK_COMMIT)
内核:        Linux 6.6 (QSDK 14.0 baseline)
目标:        qualcommax/ipq807x · redmi_ax6
构建时间:    $(date -u '+%Y-%m-%d %H:%M:%S UTC')
运行地址:    ${GITHUB_SERVER_URL:-https://github.com}/${GITHUB_REPOSITORY:-local}/actions/runs/${GITHUB_RUN_ID:-local}
EOF

# Release 说明
cat > "$OUT/release-notes.md" <<'EOF'
## Redmi AX6 · QSDK 14.0 固件

| 文件 | 用途 |
| --- | --- |
| `*-factory.ubi` | 自定义 U-Boot 网页直刷；或在原厂系统下 `sysupgrade -n -F` 强制写入 |
| `*-sysupgrade.bin` | OpenWrt/QSDK 系统内升级：`sysupgrade -n`（不要保留配置） |
| `sha256sums.txt` | 校验和 |

### 刷机要点
1. 先备份 ART / 校准分区（换机或刷错可救砖）。
2. 原厂分区机型建议先刷自定义 U-Boot，再在 U-Boot Web 页面（192.168.1.1）上传 factory.ubi。
3. 首次启动 Wi-Fi 默认关闭，进 LuCI → 网络 → 无线手动启用。
4. 若刷入后无法启动，断电按住 RESET 进 U-Boot 恢复模式重刷。

### 风险提示
固件由自动化工作流编译，未经逐台实机验证。刷机有变砖风险，请自行承担。
EOF

echo "[assemble] 完成，产物数量: $count"
ls -lh "$OUT"

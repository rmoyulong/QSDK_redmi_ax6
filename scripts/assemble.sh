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
目标:        qualcommax/ipq807x · redmi_ax6（大分区）+ redmi_ax6-stock（原厂分区）
构建时间:    $(date -u '+%Y-%m-%d %H:%M:%S UTC')
运行地址:    ${GITHUB_SERVER_URL:-https://github.com}/${GITHUB_REPOSITORY:-local}/actions/runs/${GITHUB_RUN_ID:-local}
EOF

# Release 说明
cat > "$OUT/release-notes.md" <<'EOF'
## Redmi AX6 · QSDK 14.0 固件

| 文件 | 用途 |
| --- | --- |
| `*redmi_ax6-squashfs-factory.ubi` | 大分区（自定义 U-Boot）固件：U-Boot 网页上传，或原系统 `sysupgrade -n -F` |
| `*redmi_ax6-squashfs-sysupgrade.bin` | 大分区系统内升级：`sysupgrade -n`（不要保留配置） |
| `*redmi_ax6-stock-squashfs-factory.ubi` | 原厂分区（stock layout）固件：适用于保留原厂分区表、未改大分区的 AX6 |
| `*redmi_ax6-stock-squashfs-sysupgrade.bin` | 原厂分区系统内升级：`sysupgrade -n`，会写入另一启动槽位并切换 |
| `sha256sums.txt` | 校验和 |

### 两种分区布局怎么选
- **已刷自定义/不死 U-Boot、扩容过大分区**：用不带 `stock` 的 `redmi_ax6` 固件。
- **原厂 NAND 分区（`0:rootfs` / `0:rootfs_1` 双槽位，各 35.75 MiB）**：用 `redmi_ax6-stock` 固件。
  可在 SSH 执行 `cat /proc/mtd` 确认：有 `rootfs` 与 `rootfs_1` 两个等大分区即为原厂布局；只有一个大 `rootfs` 则为大分区布局。
- 两者镜像文件名与 `supported_devices` 不同，切勿混刷。

### 刷机要点
1. 先备份 ART / 校准分区（换机或刷错可救砖）。
2. 大分区机型在自定义 U-Boot Web（192.168.1.1）上传 `redmi_ax6-*-factory.ubi`。
3. 原厂分区机型：系统内升级用 `sysupgrade -n` 写另一槽位；首次从旧系统迁移时可 `ubiformat /dev/mtd13 -y -f *redmi_ax6-stock-squashfs-factory.ubi`，再按需 `fw_setenv flag_boot_rootfs 1` 切槽（操作前务必 `cat /proc/mtd` 核对槽位）。
4. 首次启动 Wi-Fi 默认关闭，进 LuCI → 网络 → 无线手动启用。
5. 若刷入后无法启动，断电按住 RESET 进 U-Boot 恢复模式重刷。

### 风险提示
固件由自动化工作流编译，未经逐台实机验证。刷机有变砖风险，请自行承担。
EOF

echo "[assemble] 完成，产物数量: $count"
ls -lh "$OUT"

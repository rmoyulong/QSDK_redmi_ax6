#!/usr/bin/env bash
# 为 QSDK 14.0 的 qualcommax/ipq807x 增加 Redmi AX6 原厂分区（stock layout）支持。
# 参考 ImmortalWrt 的 redmi_ax6-stock 实现：
#   - 原厂 bootloader 通过 SMEM 提供分区表：0:rootfs / 0:rootfs_1 双槽位（各 0x23c0000 = 35.75 MiB）
#   - sysupgrade 写入非当前启动槽位并切换 flag_boot_rootfs / flag_last_success
# 已刷大分区 U-Boot 的设备继续使用 redmi_ax6，二者互不影响。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OW="${1:-$ROOT/openwrt}"
SRC_DTS="$ROOT/patches/qualcommax/ipq8071-ax6-stock.dts"
DTS_DIR="$OW/target/linux/qualcommax/files/arch/arm64/boot/dts/qcom"

[[ -d "$OW" ]] || { echo "[ax6-stock] 找不到源码目录 $OW" >&2; exit 1; }
[[ -f "$SRC_DTS" ]] || { echo "[ax6-stock] 找不到 $SRC_DTS" >&2; exit 1; }

mkdir -p "$DTS_DIR"
cp "$SRC_DTS" "$DTS_DIR/ipq8071-ax6-stock.dts"

python3 - "$OW" <<'PYEOF'
import pathlib
import sys

ow = pathlib.Path(sys.argv[1])


def edit(rel, transform):
    p = ow / rel
    s = p.read_text()
    n = transform(s)
    if n == s:
        print(f"[ax6-stock] 未变化（已应用或无需修改）: {rel}")
        return
    p.write_text(n)
    print(f"[ax6-stock] 已修改: {rel}")


# 1) 镜像/设备定义
def image_mk(s):
    if "define Device/redmi_ax6-stock" in s:
        return s
    anchor = """define Device/redmi_ax6
\t$(call Device/xiaomi_ax3600)
\tDEVICE_VENDOR := Redmi
\tDEVICE_MODEL := AX6
\tDEVICE_PACKAGES := ipq-wifi-redmi_ax6
endef
TARGET_DEVICES += redmi_ax6
"""
    block = """
define Device/redmi_ax6-stock
\t$(call Device/redmi_ax6)
\tDEVICE_VARIANT := (stock layout)
\tDEVICE_ALT0_VENDOR := Redmi
\tDEVICE_ALT0_MODEL := AX6
\tDEVICE_ALT0_VARIANT := (custom U-Boot layout)
\tKERNEL_SIZE :=
\tARTIFACTS :=
endef
TARGET_DEVICES += redmi_ax6-stock
"""
    if anchor not in s:
        raise SystemExit("未找到 Device/redmi_ax6 定义，无法插入 redmi_ax6-stock")
    return s.replace(anchor, anchor + block, 1)


edit("target/linux/qualcommax/image/ipq807x.mk", image_mk)


# 2) 板级 LED
def leds(s):
    if "redmi,ax6-stock)" in s:
        return s
    old = "redmi,ax6)\n"
    if old not in s:
        raise SystemExit("01_leds: 未找到 redmi,ax6) 分支")
    return s.replace(old, "redmi,ax6|\\\nredmi,ax6-stock)\n", 1)


edit("target/linux/qualcommax/ipq807x/base-files/etc/board.d/01_leds", leds)


# 3) 网络接口
def network(s):
    if "redmi,ax6-stock" in s:
        return s
    old = "\tredmi,ax6|\\\n"
    if old not in s:
        raise SystemExit("02_network: 未找到 redmi,ax6 分支")
    return s.replace(old, "\tredmi,ax6|\\\n\tredmi,ax6-stock|\\\n", 1)


edit("target/linux/qualcommax/ipq807x/base-files/etc/board.d/02_network", network)


# 4) Wi-Fi 校准数据提取
def caldata(s):
    if "redmi,ax6-stock" in s:
        return s
    old = "\tredmi,ax6|\\\n"
    if old not in s:
        raise SystemExit("11-ath11k-caldata: 未找到 redmi,ax6 分支")
    return s.replace(old, "\tredmi,ax6|\\\n\tredmi,ax6-stock|\\\n", 1)


edit(
    "target/linux/qualcommax/ipq807x/base-files/etc/hotplug.d/firmware/11-ath11k-caldata",
    caldata,
)


# 5) uboot-envtools 环境变量位置
def envtools(s):
    if "redmi,ax6-stock" in s:
        return s
    old = "redmi,ax6|\\\nxiaomi,ax3600|\\\n"
    if old not in s:
        raise SystemExit("uboot-envtools: 未找到 redmi,ax6 分支")
    return s.replace(old, "redmi,ax6|\\\nredmi,ax6-stock|\\\nxiaomi,ax3600|\\\n", 1)


edit("package/boot/uboot-envtools/files/qualcommax_ipq807x", envtools)


# 6) bootcount：清掉 OTA 残留标志
def bootcount(s):
    if "redmi,ax6-stock" in s:
        return s
    old = "\tlinksys,mx8500)\n\t\tmtd resetbc s_env || true\n\t;;\n\tesac\n"
    new = (
        "\tlinksys,mx8500)\n\t\tmtd resetbc s_env || true\n\t;;\n"
        "\tredmi,ax6-stock)\n"
        "\t\t# OTA handling should not be used. Reset it just in case.\n"
        "\t\tfw_setenv flag_ota_reboot 0\n"
        "\t\t# Not strictly needed but useful to handle partition crash condition\n"
        "\t\tfw_setenv flag_boot_success 1\n"
        "\t;;\n\tesac\n"
    )
    if old not in s:
        raise SystemExit("bootcount: 未找到插入位置")
    return s.replace(old, new, 1)


edit("target/linux/qualcommax/ipq807x/base-files/etc/init.d/bootcount", bootcount)


# 7) sysupgrade：stock 布局写非当前槽位并切换启动槽位
def platform(s):
    if "redmi,ax6-stock)" in s:
        return s
    anchor = """\tredmi,ax6|\\
\txiaomi,ax3600|\\
\txiaomi,ax9000)
\t\t# Make sure that UART is enabled
\t\tfw_setenv boot_wait on
\t\tfw_setenv uart_en 1

\t\t# Enforce single partition.
\t\tfw_setenv flag_boot_rootfs 0
\t\tfw_setenv flag_last_success 0
\t\tfw_setenv flag_boot_success 1
\t\tfw_setenv flag_try_sys1_failed 8
\t\tfw_setenv flag_try_sys2_failed 8

\t\t# Kernel and rootfs are placed in 2 different UBI
\t\tCI_KERN_UBIPART="ubi_kernel"
\t\tCI_ROOT_UBIPART="rootfs"
\t\tnand_do_upgrade "$1"
\t\t;;
"""
    extra = """\tredmi,ax6-stock)
\t\tpart_num="$(fw_printenv -n flag_boot_rootfs)"
\t\tif [ "$part_num" = "1" ]; then
\t\t\tCI_UBIPART="rootfs_1"
\t\t\ttarget_num=1
\t\t\t# Reset fail flag for the current partition
\t\t\tfw_setenv flag_try_sys2_failed 0
\t\telse
\t\t\tCI_UBIPART="rootfs"
\t\t\ttarget_num=0
\t\t\t# Reset fail flag for the current partition
\t\t\tfw_setenv flag_try_sys1_failed 0
\t\tfi

\t\t# Tell uboot to switch partition
\t\tfw_setenv flag_boot_rootfs "$target_num"
\t\tfw_setenv flag_last_success "$target_num"

\t\t# Reset success flag
\t\tfw_setenv flag_boot_success 0

\t\tnand_do_upgrade "$1"
\t\t;;
"""
    if anchor not in s:
        raise SystemExit("platform.sh: 未找到 redmi,ax6 do_upgrade 分支")
    return s.replace(anchor, anchor + extra, 1)


edit("target/linux/qualcommax/ipq807x/base-files/lib/upgrade/platform.sh", platform)
PYEOF

echo "[ax6-stock] 原厂分区（redmi_ax6-stock）支持已就绪"

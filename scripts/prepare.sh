#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OW="$ROOT/openwrt"
SEED="$ROOT/config/ax6-qsdk14.seed"
NSS_SEED="$ROOT/config/ax6-nss-extra.seed"
EXTRA_FEEDS="$ROOT/config/feeds-extra.conf"
ENABLE_NSS="${ENABLE_NSS:-false}"

[[ -d "$OW" ]] || { echo "找不到 $OW，请先克隆 QSDK 源码" >&2; exit 1; }
[[ -f "$SEED" ]] || { echo "找不到 $SEED" >&2; exit 1; }

cd "$OW"

# 1) 写入种子配置
cp "$SEED" .config
if [[ "$ENABLE_NSS" == "true" ]]; then
  echo "[prepare] 叠加 NSS 实验性配置"
  cat "$NSS_SEED" >> .config
fi

# 2) 组装 feeds.conf：第三方源在前，官方源最后（install -a -f 时后者覆盖同名包）
# 过滤掉纯 "#" 行：QSDK 的 scripts/feeds 用 s/#.+$// 去注释，
# 单独一行的 "#" 不会被移除，会被当成配置行导致 Syntax error。
sanitize_feeds() { sed '/^[[:space:]]*#[[:space:]]*$/d'; }

: > feeds.conf
if [[ -f "$EXTRA_FEEDS" ]]; then
  sanitize_feeds < "$EXTRA_FEEDS" >> feeds.conf
fi
if [[ "$ENABLE_NSS" == "true" ]]; then
  # QSDK 14 的 qca/feeds 默认不在 feeds.conf.default 中，需要显式注册
  cat >> feeds.conf <<'EOF'
src-link nss_base qca/feeds/nss/base
src-link nss_clients qca/feeds/nss/clients
src-link nss_apps qca/feeds/nss/apps-oss
src-link nss_profiles qca/feeds/nss/profiles
src-link qca_packages qca/feeds/packages
src-link qca_platform qca/feeds/platform_utils
EOF
fi
# git.openwrt.org 在国内/部分网络极慢，改用 GitHub 官方镜像（同一份源码，仅换传输地址）
sanitize_feeds < feeds.conf.default \
  | sed -E 's#https://git\.openwrt\.org/feed/#https://github.com/openwrt/#g; s#https://git\.openwrt\.org/project/#https://github.com/openwrt/#g' \
  >> feeds.conf

# 3) 拉取/安装 feeds。QSDK 的 package/symlinks 会执行 feeds update -a -b 与 install -a -f
make package/symlinks

# 4) 处理 QSDK 14 镜像缺失的 openwrt-patches 目录
# QSDK 14.0 的 config/Config-build.in 里 source 了 openwrt-patches/config/Config-build.in
# 和 Config-kernel.in，但 everything411/qsdk 镜像没有带这个目录，defconfig 会直接报
# "glob failed: No files found"。这两行只是可选补丁扩展点，直接注释掉最稳，
# 不依赖 Kconfig 对 source 相对路径的解析基准。
if grep -q 'source "openwrt-patches/' config/Config-build.in 2>/dev/null; then
  sed -i -E 's|^([[:space:]]*)source "openwrt-patches/[^"]+"|\1# disabled: QSDK mirror lacks openwrt-patches/|' config/Config-build.in
  echo "[prepare] 已注释 config/Config-build.in 中缺失的 openwrt-patches source"
fi
# 双保险：同时创建占位文件，兼容其它 Kconfig 文件也可能引用该目录。
# Kconfig 的 source 路径基准可能是 TOPDIR 或 config/ 目录，两个层级都放一份。
mkdir -p openwrt-patches/config config/openwrt-patches/config
printf '# placeholder\n' > openwrt-patches/config/Config-build.in
printf '# placeholder\n' > openwrt-patches/config/Config-kernel.in
printf '# placeholder\n' > config/openwrt-patches/config/Config-build.in
printf '# placeholder\n' > config/openwrt-patches/config/Config-kernel.in

# 4b) 补齐 QSDK 14 镜像缺失的 target/linux/feeds/files 目录
# toolchain/kernel-headers 的 Makefile 把 target/linux/feeds 当补丁目录，
# 编译时会执行 cp "$(FILES_DIR)/."，目录不存在则直接报错。开源镜像没带这个目录。
# 注意：只创建 files/ 子目录，不要创建 feeds/<board>/，否则 include/target.mk 里
# firstword(wildcard feeds/$(BOARD) $(BOARD)) 会命中空目录，导致平台目录解析错误。
mkdir -p target/linux/feeds/files

# 4c) 修复 QSDK 14 hostapd 源码与构建的三处问题
# (a) QSDK 的 hostapd 打了 30+ 个 WiFi7/MLD 补丁，遗留多处 -Werror 未使用警告，
#     开源 ath11k(AX6 无 WiFi7) 下会编译失败。去掉 -Werror 让这些无害警告通过。
sed -i 's/TARGET_CFLAGS += -fPIC -Wall -Werror -g/TARGET_CFLAGS += -fPIC -Wall -Wno-error -g/' \
  package/network/services/hostapd/Makefile
# (a2) QSDK 记录的 hostapd PKG_MIRROR_HASH(5d1b2299...) 与当前源码重新打包结果不符，
#      由 include/download.mk 的 git->tar.zst 流程在 Ubuntu 22.04 上实际产物 sha256 固定为
#      191685eb...，不修正会在 make download 阶段 hash mismatch 中断。
sed -i -E 's/^PKG_MIRROR_HASH:=.*/PKG_MIRROR_HASH:=191685eb3dd6167955dbf62c01ccf084ca729f42d62c2bb64afb8c8169324d70/' \
  package/network/services/hostapd/Makefile
# (b) 应用 MLD include 循环修复补丁（sta_info.h 类型前向定义 + bool_txt unused）
if [[ -f "$ROOT/patches/hostapd/999-qsdk-mld-fix.patch" ]]; then
  cp "$ROOT/patches/hostapd/999-qsdk-mld-fix.patch" \
    package/network/services/hostapd/patches/999-qsdk-mld-fix.patch
fi
# (c) QSDK 的 wpad install 无条件安装 openwrt-patches/.../hostapd.sysctl，
#     但开源镜像没带该文件。补一个最小占位（关闭 rp_filter，利于 WiFi 桥接）。
mkdir -p openwrt-patches/package/network/services/hostapd/files
printf '# QSDK hostapd sysctl tuning\nnet.ipv4.conf.all.rp_filter=0\nnet.ipv4.conf.default.rp_filter=0\n' \
  > openwrt-patches/package/network/services/hostapd/files/hostapd.sysctl
echo "[prepare] 已应用 hostapd 修复（-Werror / MLD patch / sysctl 占位）"

# 4d) 修复 QSDK 14 mac80211/ath11k 的补丁版本错配与打包遗漏
# (a) 这两个 WiFi7(EHT/11be) 补丁与 backports-6.6.15 源码对不上（hunk FAILED），
#     AX6(ath11k WiFi6)也用不到，直接移出 patches 目录（PatchDir 会应用目录内所有文件，
#     改后缀 .disabled 无效，必须移走）。
for p in \
  "package/kernel/mac80211/patches/subsys/330-wifi-cfg80211-add-option-for-vif-allowed-radios.patch" \
  "package/kernel/mac80211/patches/subsys/342-wifi-mac80211-Support-EHT-1024-aggregation-size-in-T.patch"; do
  if [[ -f "$p" ]]; then
    mkdir -p "$ROOT/disabled-patches"
    mv "$p" "$ROOT/disabled-patches/"
  fi
done
# (b) backports nl80211.c 的 genlmsg_multicast_allns 调用为 5 参数，内核 6.6 原生为 4 参数
if [[ -f "$ROOT/patches/mac80211/999-genlmsg-fix.patch" ]]; then
  cp "$ROOT/patches/mac80211/999-genlmsg-fix.patch" \
    package/kernel/mac80211/patches/subsys/999-genlmsg-fix.patch
fi
# (c) ath.mk: 补回官方 qcom-qmi-helpers 包定义 + ath11k 依赖；拆分 ath11k 变体 FILES
#     （QSDK 把 ath11k_ahb/pci.ko 全塞进 common 包，未选 pci 变体时打包失败）
python3 - <<'PYEOF'
p = 'package/kernel/mac80211/ath.mk'
s = open(p).read()
if 'qcom-qmi-helpers\n' not in s.split('PKG_DRIVERS')[1][:400]:
    s = s.replace(
        '\tath11k ath11k-ahb ath11k-pci ath12k carl9170 owl-loader ar5523 wil6210\n',
        '\tath11k ath11k-ahb ath11k-pci ath12k carl9170 owl-loader ar5523 wil6210 qcom-qmi-helpers\n', 1)
if 'config-$(call config_package,qcom-qmi-helpers)' not in s:
    s = s.replace('\tWIL6210_TRACING\nendif\n',
                  '\tWIL6210_TRACING\nendif\n\nconfig-$(call config_package,qcom-qmi-helpers) += QCOM_QMI_HELPERS\n', 1)
if 'define KernelPackage/qcom-qmi-helpers' not in s:
    block = ('define KernelPackage/qcom-qmi-helpers\n'
             '  $(call KernelPackage/mac80211/Default)\n'
             '  TITLE:=Qualcomm QMI backports helpers\n'
             '  HIDDEN:=1\n'
             '  FILES:=$(PKG_BUILD_DIR)/drivers/soc/qcom/qmi_helpers.ko\n'
             '  AUTOLOAD:=$(call AutoProbe,qmi_helpers)\n'
             'endef\n\n')
    s = s.replace('define KernelPackage/ath\n', block + 'define KernelPackage/ath\n', 1)
if '+kmod-qcom-qmi-helpers' not in s:
    s = s.replace('+ATH11K_THERMAL:kmod-thermal\n',
                  '+ATH11K_THERMAL:kmod-thermal +kmod-qcom-qmi-helpers\n', 1)
s = s.replace(
    '''  FILES:=$(PKG_BUILD_DIR)/drivers/net/wireless/ath/ath11k/ath11k.ko \\
        $(PKG_BUILD_DIR)/drivers/net/wireless/ath/ath11k/ath11k_ahb.ko \\
        $(PKG_BUILD_DIR)/drivers/net/wireless/ath/ath11k/ath11k_pci.ko
  AUTOLOAD:=$(call AutoProbe,ath11k ath11k_ahb ath11k_pci)''',
    '''  FILES:=$(PKG_BUILD_DIR)/drivers/net/wireless/ath/ath11k/ath11k.ko
  AUTOLOAD:=$(call AutoProbe,ath11k)''', 1)
open(p, 'w').write(s)
PYEOF
# (d) mac80211 Makefile 两处：
#     1) 去掉 KernelPackage/mac80211 对 kmod-qca-nss-ppe / -vp / -ds 的硬依赖
#        （开源镜像没有这些 NSS 包，opkg 安装阶段会报 unresolved dependency）
#     2) 注释掉安装开源 backports 中不存在的闭源 SAWF 头文件
python3 - <<'PYEOF'
p = 'package/kernel/mac80211/Makefile'
s = open(p).read()
old_deps = (' +hostapd-common \\\n'
            '\t+kmod-qca-nss-ppe \\\n'
            '\t+kmod-qca-nss-ppe-vp \\\n'
            '\t+kmod-qca-nss-ppe-ds')
if old_deps in s:
    s = s.replace(old_deps, ' +hostapd-common')
    open(p, 'w').write(s)
PYEOF
sed -i -E 's,^([[:space:]]*)\$\(CP\) \$\(PKG_BUILD_DIR\)/include/ath/(ath_sawf|ath_fse|ath_dp_accel_cfg)\.h ,\1# &,' \
  package/kernel/mac80211/Makefile
echo "[prepare] 已应用 mac80211/ath11k 修复（禁用 2 补丁 / genlmsg patch / qmi-helpers / SAWF 头 / 去 NSS 依赖）"

# 4e) 添加 Redmi AX6 原厂分区（stock layout, redmi_ax6-stock）设备支持
#     含 stock 版 DTS（qcom,smem-part 由 bootloader 动态提供 0:rootfs/0:rootfs_1 双槽位）、
#     Device/redmi_ax6-stock 镜像定义、LED/网络/校准数据/uboot-env 识别、bootcount
#     清理与 sysupgrade 写另一槽位并切换 flag_boot_rootfs 的逻辑。
bash "$ROOT/scripts/ax6-stock-support.sh" "$OW"

# 5) 注入 files/ 覆盖配置（国内 NTP 源等）
# include/image.mk 的 prepare_rootfs 会把源码根目录 files/. 覆盖进 rootfs，
# 本仓库 files/etc/uci-defaults/99-ntp-cn 会在首次启动时执行并自删除。
if [[ -d "$ROOT/files" ]]; then
  mkdir -p files
  cp -a "$ROOT/files/." files/
  echo "[prepare] 已注入 files/ 覆盖配置（国内 NTP 源）"
fi

# 6) 展开为完整 .config
# 前面改过 package/kernel/mac80211/ath.mk（新增 qcom-qmi-helpers 包定义）和 Makefile 依赖，
# 必须丢弃 package/symlinks 阶段可能生成的旧包元数据，让 defconfig 重新扫描，否则
# CONFIG_PACKAGE_kmod-qcom-qmi-helpers 不会进入 .config，导致 package/install 阶段
# opkg 报 cannot find dependency kmod-qcom-qmi-helpers。
# 同时丢弃 target 元数据：本次新增了 Device/redmi_ax6-stock 与 ipq8071-ax6-stock.dts，
# 否则旧 tmp/.targetinfo 里没有 redmi_ax6-stock 选项，defconfig 无法选中该机型。
rm -f tmp/.packageinfo tmp/.config-package.in tmp/.packageauxvars tmp/.packagedeps \
      tmp/.targetinfo tmp/.config-target.in
make defconfig

# 7) 校验目标确实选中，避免“编译成功但产出的是别的机型”
grep -q '^CONFIG_TARGET_qualcommax_ipq807x=y' .config || {
  echo "[prepare] 目标未选中 ipq807x，请检查 seed 配置" >&2; exit 1;
}
grep -q '^CONFIG_TARGET_DEVICE_qualcommax_ipq807x_DEVICE_redmi_ax6=y' .config || {
  echo "[prepare] 设备 redmi_ax6 未选中，请检查 seed 配置" >&2; exit 1;
}

echo "[prepare] defconfig 完成，选取的关键配置："
grep -E '^CONFIG_TARGET_(BOARD|SUBTARGET|DEVICE_qualcommax_ipq807x_DEVICE_redmi_ax6)=' .config || true

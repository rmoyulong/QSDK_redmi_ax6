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
sanitize_feeds < feeds.conf.default >> feeds.conf

# 3) 拉取/安装 feeds。QSDK 的 package/symlinks 会执行 feeds update -a -b 与 install -a -f
make package/symlinks

# 4) 展开为完整 .config
make defconfig

# 5) 校验目标确实选中，避免“编译成功但产出的是别的机型”
grep -q '^CONFIG_TARGET_qualcommax_ipq807x=y' .config || {
  echo "[prepare] 目标未选中 ipq807x，请检查 seed 配置" >&2; exit 1;
}
grep -q '^CONFIG_TARGET_DEVICE_qualcommax_ipq807x_DEVICE_redmi_ax6=y' .config || {
  echo "[prepare] 设备 redmi_ax6 未选中，请检查 seed 配置" >&2; exit 1;
}

echo "[prepare] defconfig 完成，选取的关键配置："
grep -E '^CONFIG_TARGET_(BOARD|SUBTARGET|DEVICE_qualcommax_ipq807x_DEVICE_redmi_ax6)=' .config || true

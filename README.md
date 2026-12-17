# Redmi AX6 · QSDK 14.0 · GitHub Actions 云编译

一套可直接 Fork 的 GitHub Actions 工程：用 **Qualcomm QSDK 14.0** 源码云编译 **Redmi AX6** 固件，产出 `factory.ubi` 与 `sysupgrade.bin`，自动上传 Artifact 并发布 Release。

---

## 1. 方案说明

| 项目    | 值                                                                                                     |
| ----- | ----------------------------------------------------------------------------------------------------- |
| 源码    | `everything411/qsdk` 分支 `14.0`（QSDK 14.0 开源镜像，tag `build/14.0.1595.1670`）                             |
| 上游    | <https://git.codelinaro.org/clo/qsdk>，GPL-2.0                                                         |
| 内核    | Linux 6.6                                                                                             |
| Feeds | OpenWrt `openwrt-24.10`（packages / luci / routing / telephony）                                        |
| 目标    | `qualcommax/ipq807x`，设备 `redmi_ax6`                                                                   |
| 设备支持  | QSDK 14.0 源码树原生包含 `target/linux/qualcommax/image/ipq807x.mk` 的 `Device/redmi_ax6` 与 `ipq8071-ax6.dts` |
| 机型硬件  | IPQ8071A（4×A53 1.4GHz）/ 512MB RAM / 128MB NAND / Wi-Fi 6                                              |

> **为什么不用 QSDK 官方 profile 脚本？**  
> QSDK 14 的 `setup-environment` 支持列表只有 ipq95xx/ipq53xx/ipq54xx 等新平台，ipq807x 是基线 OpenWrt 遗留 target。本工程直接用 OpenWrt 风格 `.config` 选择 `qualcommax/ipq807x/redmi_ax6`，绕过该限制。

---

## 2. 快速开始

1. **Fork 本仓库** 到你自己的 GitHub 账号。若你拿到的是本地目录，先初始化并推送：
   ```bash
   cd redmi-ax6-qsdk14
   git init && git add . && git commit -m "QSDK 14 AX6 builder"
   git remote add origin https://github.com/<你的用户名>/<仓库名>.git
   git push -u origin main
   ```
2. 进入 `Actions` 页，确认已启用 Workflow（首次需点击 "I understand my workflows"）。
3. 选择 **Build Redmi AX6 (QSDK 14.0)**，点击 **Run workflow**：
   - `enable_nss`：默认 `false`。开启会叠加 QSDK 14 的 `qca-nss-drv / qca-nss-ecm`，属实验性，可能编译失败（见第 5 节）。
   - `make_release`：默认 `true`，编译成功后自动发布 Release。
4. 编译约 1–3 小时。完成后到 **Actions → 本次运行 → Artifacts** 或仓库 **Releases** 下载固件。

> 首次运行建议先不开启 NSS，确认基础流程可跑通。

---

## 3. 目录结构

```
.
├── .github/workflows/build-ax6.yml   # 主工作流：拉源码 → 编译 → 上传 → 发版
├── config/
│   ├── ax6-qsdk14.seed               # 基础机型/软件包配置（种子文件）
│   ├── ax6-nss-extra.seed            # 可选 NSS 卸载配置
│   └── feeds-extra.conf              # 第三方 LuCI 应用源（autoreboot/homeproxy 等）
├── scripts/
│   ├── prepare.sh                    # 写 .config、注册 feeds、打补丁、注入 files/、make defconfig
│   ├── ax6-stock-support.sh          # 为 QSDK 14 增加 redmi_ax6-stock 原厂分区支持
│   └── assemble.sh                   # 收集镜像、生成校验和与 Release 说明
├── files/
│   └── etc/uci-defaults/99-ntp-cn    # 首启注入国内 NTP 源（编译时覆盖进固件）
└── README.md
```

---

## 4. 刷机步骤（重点）

| 固件                          | 分区布局              | 使用场景                                                   |
| --------------------------- | ----------------- | ------------------------------------------------------ |
| `*redmi_ax6-squashfs-factory.ubi`       | 大分区（自定义 U-Boot） | U-Boot 网页直刷，或原系统 `sysupgrade -n -F`                  |
| `*redmi_ax6-squashfs-sysupgrade.bin`    | 大分区（自定义 U-Boot） | 系统内升级：`sysupgrade -n`                                   |
| `*redmi_ax6-stock-squashfs-factory.ubi` | 原厂分区（stock）      | 保留原厂分区表（`0:rootfs` / `0:rootfs_1` 双槽位）的设备           |
| `*redmi_ax6-stock-squashfs-sysupgrade.bin` | 原厂分区（stock）   | 原厂布局系统内升级：`sysupgrade -n`，自动写另一槽位并切换启动槽     |

> **怎么判断用哪个？** SSH 执行 `cat /proc/mtd`：同时存在 `rootfs` 与 `rootfs_1` 两个等大（各 35.75 MiB）分区 → 原厂 stock；只有一个大 `rootfs`（`ubi_kernel` + 大 `rootfs`）→ 大分区。两种镜像的 `supported_devices` 不同，请勿混刷。

1. **先备份 ART 分区**（Wi-Fi 校准数据），刷错可救。
2. 原厂分区机型：建议先刷 **自定义 U-Boot**（暗云/志平类），断电按住 RESET 上电进入 U-Boot Web（192.168.1.1），上传 `factory.ubi`，等 3–5 分钟自动重启。
3. 已在第三方系统：SSH 执行 `sysupgrade -n /tmp/xxx-sysupgrade.bin`。
4. 首次启动 **Wi-Fi 默认关闭**，进 LuCI → 网络 → 无线手动启用；国家码选 CN，信道按需设置。

---

## 5. NSS 硬件卸载（实验性）

QSDK 14 的 NSS 组件（`qca/feeds/nss`）主要面向 ipq95xx/ipq53xx 等新平台，AX6 的 ipq807x 属于遗留 target：

- 基础镜像已包含 QSDK 默认的 `kmod-qca-nss-dp`（target `DEFAULT_PACKAGES`）。
- 勾选 `enable_nss=true` 会额外注册 QSDK 的 NSS feed 并编译 `kmod-qca-nss-drv`、`kmod-qca-nss-ecm-standard`。
- **若编译失败或启动异常**，关闭该开关重编；也可改用社区成熟方案（`qosmio/openwrt-ipq`、`VIKINGYFY/immortalwrt`）获取 AX6 满血 NSS 固件——它们基于不同的 NSS 分支，不在本工程范围内。

---

## 6. 自定义

- **加/减软件包**：编辑 `config/ax6-qsdk14.seed`，按 OpenWrt 的 `CONFIG_PACKAGE_xxx=y` 语法增删。若新增的包不在官方 feed 中，还需在 `config/feeds-extra.conf` 里补上对应 feed；`prepare.sh` 会把第三方源放在官方源之前，避免覆盖官方 luci 核心组件。
- **当前已集成的第三方应用来源**：`autoreboot / ramfree`（immortalwrt/luci 24.10）、`homeproxy`（immortalwrt/luci 24.10，依赖 immortalwrt/packages 的 sing-box）、`onliner`（kiddin9/luci-1，依赖 wrtbwmon）。`ddns / firewall / upnp / udpxy / theme-material` 来自官方源，无需额外 feed。`easymesh`（及 `batman-adv / dawn`）已从 seed 移除：QSDK 14 的 wpad 开启 `CONFIG_IEEE80211BE` 后存在补丁与头文件循环依赖，开源镜像下编译不过。
- **时间同步**：原先的 `luci-app-ntpc` 依赖 `ntpclient`，而该包在 QSDK 14 自带的包、OpenWrt 24.10 官方 packages、immortalwrt/packages 24.10 中均不存在，已改用 **busybox ntpd（sysntpd）**。LuCI 核心模块 `luci-mod-system` 自带「系统 → 时间同步」页面（对应 `sysntpd` init 脚本和 `/etc/config/system` 的 `ntp` 段），无需额外 feed；seed 中已开启 `BUSYBOX_CONFIG_NTPD` 与 `FEATURE_NTPD_SERVER`。
  - **默认 NTP 服务器已在编译时改为国内源**：`files/etc/uci-defaults/99-ntp-cn` 会在首次启动时把 server 列表写成 `ntp.aliyun.com`、`ntp.ntsc.ac.cn`、`ntp.tuna.tsinghua.edu.cn`、`1.cn.pool.ntp.org`（`prepare.sh` 把 `files/` 复制进源码根目录，OpenWrt 打包时覆盖进固件）。想换源直接编辑该文件即可；`use_dhcp=1` 保留 DHCP 下发 NTP 的兼容能力。
- **网络/无线选型**：homeproxy 需要 firewall4 + nftables，seed 已使用 firewall4 而非 iptables；无线认证组件固定用 `wpad-basic-mbedtls`（QSDK 14 的 openssl 变体带 WiFi7/11be MLD 补丁，开启 11be 时会编译失败，详见 `prepare.sh` 注释）。
- **换源码版本**：修改 `.github/workflows/build-ax6.yml` 的 `env.QSDK_REF`（如 `13.0` 或某个 tag）。注意不同版本的设备定义可能不同。
- **AX6 双布局支持**：`scripts/ax6-stock-support.sh` 会在 `prepare.sh` 中被调用，为 QSDK 14.0 增加 `redmi_ax6-stock` 设备（DTS `ipq8071-ax6-stock.dts` 使用 `qcom,smem-part` 动态分区、`root=/dev/ubiblock0_1`；镜像定义、LED/网络/校准/uboot-env 识别、sysupgrade 双槽位切换均已适配）。seed 同时选中 `redmi_ax6` 与 `redmi_ax6-stock`，一次编译产出两套固件。
- **本地调试**：把 QSDK 克隆到本仓库根目录的 `openwrt/`，设置 `ENABLE_NSS=false bash scripts/prepare.sh`，再 `cd openwrt && make -j$(nproc) V=s`。

---

## 7. 已知事项与风险

- QSDK 14 对 ipq807x 的维护力度低于新平台；内核 6.6 + ath11k 开源驱动的 160MHz 表现与社区 5.15/6.12 分支可能有差异。
- 固件由 CI 自动编译，**未逐台实机验证**；变砖风险自负。
- 源码来自 Qualcomm CodeLinaro 开源镜像，NSS 固件二进制有独立分发条款，请自行确认合规性。
- 本工程仅提供构建框架，不托管任何预编译固件。
- **不要在 `dl/` 里无差别删除小文件**：Go 模块缓存 `dl/go-mod-cache` 内有上千个 <1KB 的源码与元数据文件（如 `sing/common/debug/debug.go` 仅 54 字节、Tailscale 的 `ALPINE.txt` 仅 4 字节、`.mod/.info/.ziphash` 也都很小）。`find dl -type f -size -1024c -delete` 若把该目录一起扫到，随后编译 sing-box 会大面积报 `no required module provides package ...`。工作流已改为 `find dl -path 'dl/go-mod-cache' -prune -o -type f -size -1024c -delete`，并在编译前主动清空 `dl/go-mod-cache` 重新下载；本地若手动清理过 `dl`，直接 `rm -rf dl/go-mod-cache` 后重编即可。
- `config/ax6-qsdk14.seed` 中 **不要打开 `CONFIG_TARGET_PER_DEVICE_ROOTFS`**：该模式要求把全部设备 profile 都选中，只选 `redmi_ax6` 时其他设备 `ROOTFS_ID` 为空，`target/linux/install` 会报 `No rule to make target 'target-dir-'`。本工程使用单 rootfs 模式，一次编译会顺带生成 ipq807x 全系机型镜像，`assemble.sh` 只收集 AX6 的两份。

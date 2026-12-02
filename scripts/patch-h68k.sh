#!/usr/bin/env bash
# H68K（OPC-H68K c-d-f USB3.0）设备支持（唯一需要改动内核/设备树的设备）
#
# 官方 OpenWrt 25.12 的 rockchip/armv8 没有 Hinlink H68K。适配内容参考
# Beaverfffan/immortalwrt-hinlink 的 h68k-c-d-f-usb 档（一机一 DTS、映射写死）：
#   - package/boot/uboot-rockchip：H68K U-Boot 目标（BUILD_DEVICES/UBOOT_TARGETS）
#   - target/linux/rockchip/image/armv8.mk：Device/hinlink_opc-h68k-c-d-f-usb
#   - target/linux/rockchip/patches-6.12/073-1：DTS + 公共 dtsi + Makefile 登记
#   - base-files 的 board.d：01_leds（blue:wan→eth0）、02_network（LAN eth1/2/3，WAN eth0）
# 与上游的差异只有两处，均为本仓基底（6.12 + 官方 25.12）所必需：
#   1. DTS 不在 files/ 覆盖，而是走 patches-6.12（官方树没有这个 dtsi）
#   2. 补上 &usb_host0_xhci：上游只关 sata0 没开 host0，复合口会没有控制器
# 另外补一个 RK3568 PCIe3 PHY SRAM 固件上传补丁：2022 旧版 H68K 的 PCIe3 PHY
# 内部 SRAM 自动加载永不完成（p3phy lock failed → probe -110），导致 eth2/eth3
# （RTL8125B 2.5G）不出现；该补丁手动上传 PHY 固件绕过硬件批次缺陷。
#
# 除以上两项，本仓库不改任何内核源码。
#
# 补丁应用的守卫语义（fuzz=0 预检 / .rej 扫描 / CRLF 检查）统一在 lib.sh，
# 与 patch-fullcone.sh 共用同一套，避免两份拷贝各自漂移。
set -uo pipefail
. "$(cd "$(dirname "$0")" && pwd)/lib.sh"

[ $# -ge 2 ] || usage_die "patch-h68k.sh <openwrt目录> <补丁目录>"
enter "$1"
PATCH_DIR="$2"
[ -d "$PATCH_DIR" ] || die "补丁目录不存在: $PATCH_DIR"

BACKPORT="${PATCH_DIR}/h68k-backport.patch"
PHYFW="${PATCH_DIR}/105-phy-rockchip-snps-pcie3-sram-firmware.patch"
require_file "$BACKPORT"
require_file "$PHYFW"
check_no_crlf "$PATCH_DIR"

# 补丁里的 DTS 与 U-Boot 补丁写死在 patches-6.12 路径下。内核主版本一变，它们会落到
# 一个不存在的目录里并静默失效——设备定义仍在，所以照样能编出固件，只是没有 H68K 支持。
# 这里直接拦住，避免产出"看起来成功但刷不进去"的镜像。
KPVER="$(sed -n 's/^KERNEL_PATCHVER[^0-9]*\([0-9][0-9.]*\).*/\1/p' target/linux/rockchip/Makefile 2>/dev/null | head -1 | tr -d '[:space:]')"
[ -n "$KPVER" ] || die "读不到 target/linux/rockchip/Makefile 的 KERNEL_PATCHVER"
[ "$KPVER" = "6.12" ] || die "rockchip 当前内核为 ${KPVER}，本套补丁只针对 6.12 编写与验证；升级内核需重新 rebase backport 与 PHY 驱动补丁后再改这里"
step "内核版本 ${KPVER}，补丁目标目录 patches-${KPVER}"

step "应用 H68K 设备支持补丁（PR#21270 backport）"
apply_patch_strict "$BACKPORT"
check_rej target package

# 设备定义必须真的进了 armv8.mk，否则 defconfig 会丢弃 DEVICE_hinlink_opc-h68k-c-d-f-usb
has_text 'Device/hinlink_opc-h68k-c-d-f-usb' target/linux/rockchip/image/armv8.mk ||
	die "armv8.mk 里没有 hinlink_opc-h68k-c-d-f-usb 设备定义"
has_text 'UBOOT_DEVICE_NAME := hinlink-h68k-rk3568' target/linux/rockchip/image/armv8.mk ||
	die "设备定义里没有 UBOOT_DEVICE_NAME，defconfig 会丢 u-boot 包"

step "应用 RK3568 PCIe3 PHY SRAM 固件补丁"
put "$PHYFW" "target/linux/rockchip/patches-${KPVER}" "$(basename "$PHYFW")"

# 确认 DTS 补丁确实落在当前内核的补丁目录（而不是被打进了一个新建的旧版本目录）
DTS_PATCH="$(ls "target/linux/rockchip/patches-${KPVER}/"073-1-*H68K*.patch 2>/dev/null | head -1)"
[ -n "$DTS_PATCH" ] || die "DTS 补丁没有落到 patches-${KPVER}"

# 只把 DTS 文件塞进去不够：内核 Makefile 没登记就不会编出 dtb，
# 镜像阶段会报 image-rk3568-hinlink-h68k-c-d-f-usb.dtb: No such file。
# rockchip 的 KERNELNAME 是 "Image dtbs"，只编 Makefile 里列出的那些。
has_text 'rk3568-hinlink-h68k-c-d-f-usb.dtb' "$DTS_PATCH" ||
	die "DTS 补丁没有在 arch/arm64/boot/dts/rockchip/Makefile 登记 dtb"
has_text 'rk3568-hinlink-h68k-c-d-f-usb.dts' "$DTS_PATCH" ||
	die "DTS 补丁里没有 rk3568-hinlink-h68k-c-d-f-usb.dts"

step "H68K 补丁应用完成（U-Boot + DTS/dtsi + 设备定义 + 网口/指示灯映射 + PCIe3 PHY 固件）"

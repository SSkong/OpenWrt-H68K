#!/usr/bin/env bash
# ==============================================================================
# 安装 H68K 设备适配（零自维护补丁）
#
# 适配内容原样来自 Beaverfffan/immortalwrt-hinlink 的 h68k-c-d-f-usb 档，
# 全部放在 device/h68k/ 下。本脚本只做「拷贝 + 合并」，与上游 APPLY.md 的
# 思路一致（上游用 integrate.py，这里用 bash + 内联 python 做同样的事）：
#
#   1. DTS / dtsi  -> target/linux/rockchip/files/arch/arm64/boot/dts/rockchip/
#      （rockchip 的 DEVICE_DTS_DIR 就是内核树的这个目录，OpenWrt 的
#        Device/Build/dtb 会用 dtc 直接编 DEVICE_DTS，不需要改内核 Makefile）
#   2. armv8.mk    -> 追加 Device/hinlink_opc-h68k-c-d-f-usb 定义
#   3. board.d     -> 把 case 分支合并进官方 01_leds / 02_network（不整文件覆盖）
#   4. U-Boot      -> 放入上游 106 板级补丁 + 在 uboot-rockchip/Makefile 登记
#                     BUILD_DEVICES / UBOOT_TARGETS
#   5. 可选 errata -> H68K_PCIE3_ERRATA=1 时把 PCIe3 PHY SRAM 补丁放进
#                     patches-<内核版本>/（2022 早期批次的硅缺陷绕过）
#
# 每一步都带断言：匹配不到就 die，不做「静默跳过」。重复执行是幂等的。
#
# 用法：scripts/install-h68k.sh <openwrt目录> [device/h68k目录]
# ==============================================================================

set -uo pipefail
. "$(cd "$(dirname "$0")" && pwd)/lib.sh"

[ $# -ge 2 ] || usage_die "install-h68k.sh <openwrt目录> <device/h68k目录>"
enter "$1"
DEV="$(cd "$2" && pwd)"
[ -d "$DEV" ] || die "设备目录不存在: $2"

for f in dts/rk3568-hinlink-h68k-c-d-f-usb.dts dts/rk3568-hinlink-opc.dtsi \
	board.d/01_leds.fragment board.d/02_network.interfaces.fragment \
	board.d/02_network.macs.fragment image/armv8.mk.fragment \
	uboot/106-board-rockchip-add-HINLINK-H66K-H68K.patch; do
	require_file "$DEV/$f"
done

DTS_DIR="target/linux/rockchip/files/arch/arm64/boot/dts/rockchip"

# ---------- 1. DTS / dtsi ----------
step "安装 DTS / dtsi → $DTS_DIR"
mkdir -p "$DTS_DIR" || die "创建 $DTS_DIR 失败"
cp -f "$DEV"/dts/rk3568-hinlink-opc.dtsi "$DTS_DIR/" ||
	die "拷贝 rk3568-hinlink-opc.dtsi 失败"
cp -f "$DEV"/dts/rk3568-hinlink-h68k-c-d-f-usb.dts "$DTS_DIR/" ||
	die "拷贝 rk3568-hinlink-h68k-c-d-f-usb.dts 失败"
# DTS 里 include 的是同目录的 dtsi，两者必须一起在
has_text 'rk3568-hinlink-opc.dtsi' "$DTS_DIR/rk3568-hinlink-h68k-c-d-f-usb.dts" ||
	die "DTS 没有 include rk3568-hinlink-opc.dtsi，拷错文件了？"
sub "已放入 $(ls "$DTS_DIR" | wc -l) 个 dts/dtsi 文件"

# ---------- 2. armv8.mk 设备定义 ----------
step "追加设备定义 → target/linux/rockchip/image/armv8.mk"
MK=target/linux/rockchip/image/armv8.mk
require_file "$MK"
if has_text 'Device/hinlink_opc-h68k-c-d-f-usb' "$MK"; then
	sub "设备定义已存在，跳过"
else
	printf '\n' >> "$MK" || die "写 $MK 失败"
	cat "$DEV/image/armv8.mk.fragment" >> "$MK" || die "追加设备定义失败"
	has_text 'Device/hinlink_opc-h68k-c-d-f-usb' "$MK" ||
		die "追加后 armv8.mk 里仍看不到设备定义"
	sub "已追加 Device/hinlink_opc-h68k-c-d-f-usb"
fi
has_text 'UBOOT_DEVICE_NAME := hinlink-h68k-rk3568' "$MK" ||
	die "设备定义里没有 UBOOT_DEVICE_NAME，defconfig 会丢 u-boot 包"

# ---------- 3. board.d 合并 ----------
# 合并规则：在指定函数（01_leds 无函数）里找到 case 块，把分支插到官方
# `*)` 兜底之前；没有兜底就插到 esac 之前。绝不整文件覆盖 —— 官方其它
# 机型的配置必须原样保留。
merge_case() {
	local file="$1" func="$2" frag="$3"
	python3 - "$file" "$func" "$frag" <<'PY' || return 1
import io, re, sys
path, func, fragpath = sys.argv[1:4]
s = io.open(path, encoding="utf-8", newline="").read()
frag = io.open(fragpath, encoding="utf-8", newline="").read()
if not frag.endswith("\n"):
    frag += "\n"
lines = s.splitlines(keepends=True)
start = 0
if func:
    pat = re.compile(r"^%s\(\)\s*$" % re.escape(func))
    for i, l in enumerate(lines):
        if pat.match(l.rstrip("\n")):
            start = i
            break
    else:
        sys.exit("找不到函数 %s" % func)
ci = None
for i in range(start, len(lines)):
    if re.match(r'^\t?case\s+"?\$(board|1)"?\s+in\s*$', lines[i].rstrip("\n")):
        ci = i
        break
if ci is None:
    sys.exit("在 %s 里找不到 case 块" % path)
indent = "\t" if lines[ci].startswith("\t") else ""
end = None
for i in range(ci + 1, len(lines)):
    if lines[i].rstrip("\n") == indent + "esac":
        end = i
        break
if end is None:
    sys.exit("%s 的 case 块没有闭合" % path)
# 幂等判断必须限定在这个函数的 case 块内：同一个文件里要合并两个分支
# （接口映射 / MAC 生成），整文件出现机型名不能说明本分支已经加过。
if any("hinlink,opc-h68k-c-d-f-usb" in l for l in lines[ci:end]):
    print("  (该分支已存在，跳过)")
    sys.exit(0)
ins = end
for i in range(ci + 1, end):
    if lines[i].rstrip("\n") == indent + "*)":
        ins = i
        break
lines[ins:ins] = [frag]
io.open(path, "w", encoding="utf-8", newline="").write("".join(lines))
print("  已插入分支（%s 第 %d 行）" % (path, ins + 1))
PY
}

step "合并 board.d 分支"
merge_case target/linux/rockchip/armv8/base-files/etc/board.d/01_leds "" \
	"$DEV/board.d/01_leds.fragment" || die "合并 01_leds 失败"
merge_case target/linux/rockchip/armv8/base-files/etc/board.d/02_network \
	rockchip_setup_interfaces "$DEV/board.d/02_network.interfaces.fragment" ||
	die "合并 02_network 接口映射失败"
merge_case target/linux/rockchip/armv8/base-files/etc/board.d/02_network \
	rockchip_setup_macs "$DEV/board.d/02_network.macs.fragment" ||
	die "合并 02_network MAC 生成失败"

# 两处必须同时生效：网口对了但 WAN 灯跟错接口，是最典型的「只改一半」
for f in 01_leds 02_network; do
	has_text 'hinlink,opc-h68k-c-d-f-usb' \
		"target/linux/rockchip/armv8/base-files/etc/board.d/$f" ||
		die "board.d/$f 里没有本机型分支"
done
sub "01_leds / 02_network 均已包含本机型"

# ---------- 4. U-Boot ----------
step "登记 U-Boot 变体 hinlink-h68k-rk3568"
UB_PATCH_DIR=package/boot/uboot-rockchip/patches
UB_MK=package/boot/uboot-rockchip/Makefile
require_dir "$UB_PATCH_DIR" "找不到 $UB_PATCH_DIR（源码树不对？）"
require_file "$UB_MK"
cp -f "$DEV/uboot/106-board-rockchip-add-HINLINK-H66K-H68K.patch" "$UB_PATCH_DIR/" ||
	die "放入 U-Boot 板级补丁失败"

if has_text 'U-Boot/hinlink-h68k-rk3568' "$UB_MK"; then
	sub "U-Boot 条目已存在，跳过"
else
	python3 - "$UB_MK" <<'PY' || die "改写 uboot-rockchip/Makefile 失败"
import io, sys
p = sys.argv[1]
s = io.open(p, encoding="utf-8", newline="").read()
define = """define U-Boot/hinlink-h68k-rk3568
  $(U-Boot/rk3568/Default)
  NAME:=HINLINK H68K
  BUILD_DEVICES:= \\
    hinlink_opc-h68k-c-d-f-usb
endef

"""
anchor = "define U-Boot/nanopi-r5c-rk3568\n"
if anchor not in s:
    sys.exit("找不到 U-Boot 定义插入点（%s）" % anchor.strip())
s = s.replace(anchor, define + anchor, 1)
tgt = "  fastrhino-r66s-rk3568 \\\n"
if tgt not in s:
    sys.exit("UBOOT_TARGETS 里找不到 fastrhino-r66s-rk3568")
s = s.replace(tgt, tgt + "  hinlink-h68k-rk3568 \\\n", 1)
io.open(p, "w", encoding="utf-8", newline="").write(s)
print("  已登记 U-Boot 变体")
PY
fi
has_text 'hinlink_opc-h68k-c-d-f-usb' "$UB_MK" ||
	die "BUILD_DEVICES 没指向本 profile，defconfig 会丢 u-boot 包"
has_text 'hinlink-h68k-rk3568' "$UB_MK" ||
	die "UBOOT_TARGETS 里没有本变体，不会生成 u-boot 包"

# ---------- 5. 可选 errata ----------
if [ "${H68K_PCIE3_ERRATA:-0}" = "1" ]; then
	step "安装 PCIe3 PHY SRAM errata"
	KPVER="$(sed -n 's/^KERNEL_PATCHVER[^0-9]*\([0-9][0-9.]*\).*/\1/p' \
		target/linux/rockchip/Makefile 2>/dev/null | head -1 | tr -d '[:space:]')"
	[ -n "$KPVER" ] || die "读不到 KERNEL_PATCHVER"
	ERRATA="$DEV/errata/105-phy-rockchip-snps-pcie3-sram-firmware.patch"
	require_file "$ERRATA"
	cp -f "$ERRATA" "target/linux/rockchip/patches-${KPVER}/" ||
		die "放入 errata 补丁失败"
	sub "已放入 patches-${KPVER}（2022 早期批次的 p3phy 加载缺陷）"
else
	sub "跳过 PCIe3 PHY errata（需要时设 H68K_PCIE3_ERRATA=1）"
fi

step "H68K 适配安装完成（DTS + 设备定义 + 网口/指示灯映射 + U-Boot 登记）"

#!/usr/bin/env bash
# ==============================================================================
# 安装 H68K 设备适配（官方 OpenWrt 基底 + 最小补丁）
#
# 适配内容来自 leesonaa/h68k-build 2022 版固件的**运行时设备树**（实机验证可用），
# 全部放在 device/h68k/ 下。本脚本只做「拷贝 + 合并」：
#
#   1. DTS   -> target/linux/rockchip/files/arch/arm64/boot/dts/rockchip/
#      （rockchip 的 DEVICE_DTS_DIR 就是这里；OpenWrt 的 Device/Build/dtb
#        用 dtc 直接编 DEVICE_DTS，不需要改内核 Makefile）
#   2. r8125 -> package/kernel/r8125/
#      （官方 OpenWrt 没有这个包；2.5G 口必须用它，内核自带 r8169 带不起来）
#   3. armv8.mk -> 追加 Device/hinlink_h68k
#   4. board.d  -> 把 case 分支合并进官方 01_leds / 02_network（不整文件覆盖）
#   5. U-Boot   -> 放入上游 106 板级补丁 + 在 uboot-rockchip/Makefile 登记
#   6. 可选 errata -> H68K_PCIE3_ERRATA=1 时把 PCIe3 PHY SRAM 补丁放进 patches-<ver>/
#
# 每一步都带断言：匹配不到就 die，不做「静默跳过」。重复执行是幂等的。
#
# 用法：scripts/install-h68k.sh <openwrt目录> <device/h68k目录>
# ==============================================================================

set -uo pipefail
. "$(cd "$(dirname "$0")" && pwd)/lib.sh"

[ $# -ge 2 ] || usage_die "install-h68k.sh <openwrt目录> <device/h68k目录>"
enter "$1"
DEV="$(cd "$2" && pwd)"
[ -d "$DEV" ] || die "设备目录不存在: $2"

for f in dts/rk3568-hinlink-h68k.dts \
	base-files/lib/preinit/79_h68k_grow \
	packages/r8125/patches/120-add-LED-configuration-from-OF.patch \
	board.d/01_leds.fragment board.d/02_network.interfaces.fragment \
	board.d/02_network.macs.fragment image/armv8.mk.fragment \
	uboot/106-board-rockchip-add-HINLINK-H66K-H68K.patch; do
	require_file "$DEV/$f"
done

DTS_DIR="target/linux/rockchip/files/arch/arm64/boot/dts/rockchip"

# ---------- 1. DTS ----------
step "安装 DTS → $DTS_DIR"
mkdir -p "$DTS_DIR" || die "创建 $DTS_DIR 失败"
cp -f "$DEV/dts/rk3568-hinlink-h68k.dts" "$DTS_DIR/" ||
	die "拷贝 DTS 失败"
# 这份 DTS 是完整展开的树，不 include 任何 dtsi；出现 include 说明拷错了文件
if grep -q '^#include' "$DTS_DIR/rk3568-hinlink-h68k.dts"; then
	die "DTS 里出现了 #include，应为完整展开树（不再依赖 opc.dtsi）"
fi
has_text 'compatible = "hinlink,h68k"' "$DTS_DIR/rk3568-hinlink-h68k.dts" ||
	die "DTS 的 compatible 不是 hinlink,h68k，board.d 会匹配不上"
sub "已放入 rk3568-hinlink-h68k.dts（$(grep -c '' "$DTS_DIR/rk3568-hinlink-h68k.dts") 行）"

# ---------- 1.5 首次开机扩容脚本 ----------
# 放在 target 的 base-files 里（会进 squashfs），preinit 阶段 79 执行，
# 早于 80_mount_root —— 那时 /overlay 还没建，扩完分区 fstools 会直接按新
# 分区大小格式化 f2fs，一次开机到位，不需要二次重启。
step "安装首次开机扩容脚本 → armv8/base-files/lib/preinit"
PRE_DIR="target/linux/rockchip/armv8/base-files/lib/preinit"
ensure_dir "$PRE_DIR"
cp -f "$DEV/base-files/lib/preinit/79_h68k_grow" "$PRE_DIR/" ||
	die "拷贝 79_h68k_grow 失败"
chmod 0755 "$PRE_DIR/79_h68k_grow" || die "设置 79_h68k_grow 可执行位失败"
[ -x "$PRE_DIR/79_h68k_grow" ] || die "79_h68k_grow 不可执行，preinit 不会跑它"
has_text 'resizepart 2 100%' "$PRE_DIR/79_h68k_grow" ||
	die "扩容脚本内容不对"
has_text 'boot_hook_add preinit_main' "$PRE_DIR/79_h68k_grow" ||
	die "扩容脚本没有注册到 preinit_main"
# ★ /etc/preinit 用 ". /lib/preinit/*" 逐个 source，脚本里任何 exit 都会
#   终止整个 preinit：boot_run_hook 不执行、系统不 pivot、灯亮但无网络。
#   2026-12-05 的 8debe0e 就是这样把机器刷成半砖的，这里永久设防。
if sed 's/#.*//' "$PRE_DIR/79_h68k_grow" |
	grep -qE '(^|[^[:alnum:]_])exit([^[:alnum:]_]|$)'; then
	die "preinit 脚本里不能出现 exit（/etc/preinit 是 source 它的）"
fi
sub "已放入 79_h68k_grow（boot_hook_add preinit_main，早于 mount_root）"

# ---------- 2. r8125 驱动的 DT 补丁 ----------
# 官方 OpenWrt 25.12 已经自带 package/kernel/r8125（9.016.01，含 200- 打印速率补丁），
# 缺的只是从 DT 读 label / realtek,led-data 这两个补丁（ImmortalWrt 加的）。
# ★ 不能连 Makefile 一起覆盖：版本相同，但会把官方的 200- 补丁和我们的 110- 一起打，
#   同一个改动应用两次，patch 直接失败（2026-12-04 实编译踩过）。
step "补充 r8125 的 DT 补丁 → package/kernel/r8125/patches"
DST_PKG="package/kernel/r8125"
require_file "$DST_PKG/Makefile" \
	"官方树里没有 package/kernel/r8125 —— 这版 OpenWrt 不满足前提"
ensure_dir "$DST_PKG/patches"
cp -f "$DEV/packages/r8125/patches/120-add-LED-configuration-from-OF.patch" \
	"$DST_PKG/patches/" || die "拷贝 120 LED 补丁失败"
cp -f "$DEV/packages/r8125/patches/130-add-devname-configuration-from-OF.patch" \
	"$DST_PKG/patches/" || die "拷贝 130 网口名补丁失败"
# 官方包自己带的 200- 打印速率补丁必须还在，且不能出现重复的 110-
[ -f "$DST_PKG/patches/200-r8125-print-link-speed-and-duplex-mode.patch" ] ||
	die "官方 r8125 的 200- 补丁不见了，源码树版本不对？"
[ ! -f "$DST_PKG/patches/110-r8125-print-link-speed-and-duplex-mode.patch" ] ||
	die "出现重复的 110- 补丁，会与官方 200- 冲突"
sub "已补充 2 个 DT 补丁（label / realtek,led-data），保留官方 200-"

# ---------- 3. armv8.mk 设备定义 ----------
step "追加设备定义 → target/linux/rockchip/image/armv8.mk"
MK=target/linux/rockchip/image/armv8.mk
require_file "$MK"
if has_text 'Device/hinlink_h68k' "$MK"; then
	sub "设备定义已存在，跳过"
else
	printf '\n' >> "$MK" || die "写 $MK 失败"
	cat "$DEV/image/armv8.mk.fragment" >> "$MK" || die "追加设备定义失败"
	has_text 'Device/hinlink_h68k' "$MK" ||
		die "追加后 armv8.mk 里仍看不到设备定义"
	sub "已追加 Device/hinlink_h68k"
fi
has_text 'UBOOT_DEVICE_NAME := hinlink-h68k-rk3568' "$MK" ||
	die "设备定义里没有 UBOOT_DEVICE_NAME，defconfig 会丢 u-boot 包"
has_text 'kmod-r8125' "$MK" ||
	die "设备定义里没有 kmod-r8125，2.5G 口不会工作"

# ---------- 4. board.d 合并 ----------
# 在指定函数里找到 case 块，把分支插到官方 `*)` 兜底之前；没有兜底就插到 esac 前。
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
# 幂等判断限定在这个函数的 case 块内：同一文件要合并两个分支
if any("hinlink,h68k" in l for l in lines[ci:end]):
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
	has_text 'hinlink,h68k' \
		"target/linux/rockchip/armv8/base-files/etc/board.d/$f" ||
		die "board.d/$f 里没有本机型分支"
done
sub "01_leds / 02_network 均已包含本机型"

# ---------- 5. U-Boot ----------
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
    hinlink_h68k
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
has_text 'hinlink_h68k' "$UB_MK" ||
	die "BUILD_DEVICES 没指向本 profile，defconfig 会丢 u-boot 包"
has_text 'hinlink-h68k-rk3568' "$UB_MK" ||
	die "UBOOT_TARGETS 里没有本变体，不会生成 u-boot 包"

# ---------- 6. 可选 errata ----------
if [ "${H68K_PCIE3_ERRATA:-0}" = "1" ]; then
	step "安装 PCIe3 PHY SRAM errata"
	KPVER="$(sed -n 's/^KERNEL_PATCHVER[^0-9]*\([0-9][0-9.]*\).*/\1/p' \
		target/linux/rockchip/Makefile 2>/dev/null | head -1 | tr -d '[:space:]')"
	[ -n "$KPVER" ] || die "读不到 KERNEL_PATCHVER"
	ERRATA="$DEV/errata/105-phy-rockchip-snps-pcie3-sram-firmware.patch"
	require_file "$ERRATA"
	cp -f "$ERRATA" "target/linux/rockchip/patches-${KPVER}/" ||
		die "放入 errata 补丁失败"
	sub "已放入 patches-${KPVER}"
else
	sub "跳过 PCIe3 PHY errata（实测这版固件不需要；需要时设 H68K_PCIE3_ERRATA=1）"
fi

step "H68K 适配安装完成（DTS + r8125 + 设备定义 + 网口/指示灯映射 + U-Boot 登记）"

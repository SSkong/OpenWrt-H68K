# device/h68k —— H68K 适配（以实机固件为准）

本目录的适配内容来自 **lee'sonaa/h68k-build 的 2022 版固件**（ImmortalWrt 25.12.2 /
kernel 6.12.103）。该固件是唯一在这台机器上验证可用的版本，所以设备树直接取它运行中的
DTB 反编译而来，而不是用上游仓库那份"按文档推演"的 DTS。

## 文件与去向

| 本目录 | 安装到 | 说明 |
|---|---|---|
| `dts/rk3568-hinlink-h68k.dts` | `target/linux/rockchip/files/arch/arm64/boot/dts/rockchip/` | 实机设备树（完整展开，不 include dtsi） |
| `packages/r8125/patches/` | `package/kernel/r8125/patches/` | 两个 DT 补丁（`label` / `realtek,led-data`）；官方包已自带 9.016.01 和 200- 补丁 |
| `image/armv8.mk.fragment` | 追加到 `target/linux/rockchip/image/armv8.mk` | `Device/hinlink_h68k` |
| `board.d/01_leds.fragment` | 合并进 `.../board.d/01_leds` | `blue:net → eth3`（WAN）、`amber:sata` 作系统状态灯（heartbeat） |
| `board.d/02_network.interfaces.fragment` | 合并进 `.../board.d/02_network` | LAN `eth0 eth1 eth2` / WAN `eth3` |
| `board.d/02_network.macs.fragment` | 同上（`rockchip_setup_macs`） | LAN 取 eMMC CID，WAN = LAN+1 |
| `uboot/106-…H66K-H68K.patch` | `package/boot/uboot-rockchip/patches/` | 上游 U-Boot 板级支持 |
| `errata/105-…pcie3-sram.patch` | 默认不装，`H68K_PCIE3_ERRATA=1` 时进 `patches-6.12/` | 备用 |

`scripts/install-h68k.sh` 还会在 `package/boot/uboot-rockchip/Makefile` 里登记
`U-Boot/hinlink-h68k-rk3568`（`BUILD_DEVICES := hinlink_h68k`）与 `UBOOT_TARGETS`。

## 设备树的关键点

这份 DTS 与 OpenWrt 主线 `rk3568-hinlink-h68k.dts` 的差别，就是这台机器能跑的原因：

| 项 | 实机 DTS | 主线 |
|---|---|---|
| GMAC | `tx_delay/rx_delay` = 0x3c/0x2f、0x4f/0x26，`snps,reset-gpio` | 无延迟，PHY 侧复位 |
| PHY | YT8531（`ethernet-phy@0`，`reg=<1>`，带 `leds` 子节点） | 通用 PHY |
| 2.5G | `pcie3x1`/`pcie3x2` 下有 `pcie-eth@10,0`、`@20,0`，带 `label=eth2/eth3` 和 `realtek,led-data` | 无这些子节点 |
| 第二颗 2.5G | `pcie@fe280000` 有 `rockchip,init-delay-ms = <100>` | 驱动不认识该属性 |
| LED | `blue:net` / `amber:sata` / `green:work` | `blue:wan` / `amber:disk` / `green:status` |
| rfkill | `rfkill-wifi` / `rfkill-bt`（M.2 位，`shutdown-gpios`） | 无 |
| SATA/USB3 | `sata0` okay；`usb@fcc00000`(host0) disabled；`usb@fd000000`(host1) okay | 同 |

`label` 与 `realtek,led-data` 由 r8125 包里的两个补丁（`120-*`、`130-*`）读取——
**没有这两个补丁，网口名和 LED 都不会按 DTS 走**。

## 为什么必须用 r8125

这批板子的两颗 RTL8125B 在内核自带 `r8169` 下带不起来（实测镜像里 `eth2/eth3` 不出现）。
Realtek 官方驱动 `r8125` 正常。

官方 OpenWrt 25.12 **已经自带** `package/kernel/r8125`（9.016.01，含打印速率的 200- 补丁），
本目录只补它缺的两个补丁：

- `120-add-LED-configuration-from-OF.patch` —— 读 DT 的 `realtek,led-data`
- `130-add-devname-configuration-from-OF.patch` —— 读 DT 的 `label`，把网口名钉死成 eth2/eth3

> ⚠️ 不要把 Makefile 一起覆盖。官方和 ImmortalWrt 都是 9.016.01，但补丁编号不同
> （官方 `200-print-link-speed`，ImmortalWrt `110-print-link-speed`），两份同时存在会把
> 同一个改动打两遍，`patch` 直接失败。2026-12-04 的真实编译就挂在这里。

`kmod-r8125` 的 `PROVIDES:=@kmod-r8169-any` 意味着**不能同时装 kmod-r8169**；
设备定义里只写 `kmod-r8125`。


### LED 说明

- `blue:net`：WAN 指示灯，netdev trigger 绑 `eth3`，支持 link/tx/rx 与 2500M 速率位；
- `amber:sata`：**系统状态灯**，heartbeat（心跳）。原名带 sata，但内核 6.12 没有
  `disk-activity` 触发器（OpenWrt 也没有对应 kmod），且本机未接 SATA 盘，
  当磁盘灯用没有意义，故改为状态指示；
- `green:work`：DTS 里是 OpenWrt 的 `led-boot/failsafe/running/upgrade` 别名目标，
  由系统按状态驱动，不额外配置。

想改成常亮就把 `ucidef_set_led_heartbeat` 换成 `ucidef_set_led_default "status" "STATUS" "amber:sata" 1`。

## 首次开机自动扩容

两道保险，互为兜底：

**① 镜像根分区就是 8G**（`config/h68k.config` 的 `CONFIG_TARGET_ROOTFS_PARTSIZE=8192`）。
刷完开箱即可用，不依赖任何脚本。

**② preinit 脚本再把 p2 扩到磁盘末尾**（这台 eMMC 是 29G，所以最终 overlay ≈ 28G）：

`base-files/lib/preinit/79_h68k_grow` 被装到
`target/linux/rockchip/armv8/base-files/lib/preinit/`，随镜像进 squashfs，
注册到 `preinit_main`，早于 `80_mount_root` 执行。此时 `/overlay` 还不存在，
扩完分区 fstools 会按新分区大小在 squashfs 之后新建 f2fs，**同一次开机生效**，
不需要二次重启。

### ⚠️ 写 preinit 脚本的铁律：不能用 exit

`/etc/preinit` 是这样加载这个目录的：

```sh
for pi_source_file in /lib/preinit/*; do
	. $pi_source_file
done
```

是 **source**，不是执行。所以脚本里任何 `exit` 都会终止整个 preinit 进程：
`boot_run_hook` 不再执行、系统永远不会 pivot 到 rootfs，表现为
**指示灯亮、拿不到 IP、SSH 和 LuCI 全都不通**，只能重刷救砖。

2026-12-05 的 `8debe0e` 就是第一行写了 `[ -b /dev/mmcblk0 ] || exit 0`，
把机器刷成了这个状态。现在的写法是：

```sh
h68k_grow_rootfs() {
	[ -b /dev/mmcblk0 ] || return 0
	...
	return 0
}
boot_hook_add preinit_main h68k_grow_rootfs
```

`install-h68k.sh` 里有对应的静态断言：脚本必须含 `boot_hook_add preinit_main`，
且去掉注释后不允许出现 `exit`，否则安装阶段直接报错。

### 约束

- 分区已在末尾（余量 < 64 MiB）时直接返回，幂等；
- `parted` 缺失或失败只静默返回，最坏情况是 overlay 保持 8G，不影响启动；
- 已有 overlay 的老系统不会被改大（f2fs 尺寸写死），要享受扩容需重刷镜像。

## 怎么更新这份 DTS

在设备上（需要 `dtc`）：

```sh
apk add dtc
dtc -I dtb -O dts /sys/firmware/fdt > /tmp/live.dts
```

取回后手工剥掉运行时注入项（这三类由 U-Boot/board.d 负责，写死会出问题）：

- `serial-number`
- `local-mac-address`（两个 ethernet 节点）
- `/chosen { bootargs = ... }`（只保留 `stdout-path`）

## PCIe3 PHY errata（默认关闭）

`errata/105-*` 是另一条路线（主线 DTS + r8169 时代）对付 `p3phy lock failed` 的补丁。
现在用实机 DTS + r8125，实测不需要它。若哪天 2.5G 又不出现，可先看
`dmesg | grep -i p3phy`，再决定是否 `H68K_PCIE3_ERRATA=1`。

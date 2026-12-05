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

## 分区与 overlay

镜像根分区固定 **1G**（`CONFIG_TARGET_ROOTFS_PARTSIZE=1024`）：
p1 32M kernel，p2 是 squashfs + 尾部 f2fs overlay，刷完 `/overlay` 约 860M。

**不做任何自动扩容**。29G 的 eMMC 里剩下约 28G 未分配，需要时手工处理：

```sh
parted -s /dev/mmcblk0 resizepart 2 100%
reboot                       # 让 fstools 按新分区重建 loop
resize.f2fs /dev/loop0       # 仅当 f2fs 未挂载/只读挂载；在线挂载会被拒绝
```

在线扩容 f2fs 通常不成立（`resize.f2fs` 只接受未挂载或只读挂载），
想少折腾就在构建时直接调大 `CONFIG_TARGET_ROOTFS_PARTSIZE`。

> 历史教训：曾经用 `lib/preinit/79_h68k_grow` 在 preinit 阶段 `parted` 扩分区。
> 但 `/etc/preinit` 是用 `. /lib/preinit/*` **source** 这些脚本的，脚本里任何
> `exit` 都会终止整个 preinit，系统不 pivot、没网络、没 SSH，只能重刷。
> 该方案已整体移除，这里只记录结论，不要再往 `/lib/preinit/` 里放带 `exit` 的脚本。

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

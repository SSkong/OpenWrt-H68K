# device/h68k —— H68K 适配（以实机固件为准）

本目录的适配内容来自 **lee'sonaa/h68k-build 的 2022 版固件**（ImmortalWrt 25.12.2 /
kernel 6.12.103）。该固件是唯一在这台机器上验证可用的版本，所以设备树直接取它运行中的
DTB 反编译而来，而不是用上游仓库那份"按文档推演"的 DTS。

## 文件与去向

| 本目录 | 安装到 | 说明 |
|---|---|---|
| `dts/rk3568-hinlink-h68k.dts` | `target/linux/rockchip/files/arch/arm64/boot/dts/rockchip/` | 实机设备树（完整展开，不 include dtsi） |
| `base-files/etc/` | 合并进 `target/linux/rockchip/armv8/base-files/etc/` | 开机脚本：`init.d/optmount`（/opt 自动分区挂载）、`uci-defaults/99-optmount`（首次开机启用） |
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

## 分区布局

镜像自带固定分区表，p3 由开机脚本在首次启动时补上：

| 分区 | 范围 | 内容 |
|---|---|---|
| p1 | 32–64 MiB | kernel（ext2，`boot.scr` + `Image`） |
| p2 | 96–1120 MiB | squashfs（只读）+ 尾部 f2fs overlay，`/overlay` 约 860M |
| p3 | 1120 MiB → 磁盘末尾 | ext4，挂 `/opt`，约 27.4G（**首次开机自动创建**，见下节） |

**overlay 固定 860M，不做自动扩容**（`CONFIG_TARGET_ROOTFS_PARTSIZE=1024`）。
要更大就在构建时改这个参数；运行时扩容 f2fs 基本走不通——`resize.f2fs`
只接受未挂载或只读挂载，而 overlay 一开机就挂上了：

```sh
parted -s /dev/mmcblk0 resizepart 2 100%
reboot                       # 让 fstools 按新分区重建 loop
resize.f2fs /dev/loop0       # 仍会因卷已挂载被拒绝
```

> **历史教训**：曾经用 `lib/preinit/79_h68k_grow` 在 preinit 阶段 `parted` 扩分区。
> `/etc/preinit` 是用 `. /lib/preinit/*` **source** 这些脚本的，脚本里任何 `exit`
> 都会终止整个 preinit：系统不 pivot、没网络、没 SSH，只能重刷。
> 该方案已整体移除。**不要往 `/lib/preinit/` 放任何带 `exit` 的脚本。**

## /opt 的自动创建

`base-files/etc/init.d/optmount`（S99）在开机时把 eMMC 剩余空间做成 **ext4** 挂到
`/opt`，挂载参数 `noatime,discard`；`base-files/etc/uci-defaults/99-optmount` 负责首次开机启用并立即执行一次。

行为：

| 情形 | 动作 |
|---|---|
| `/opt` 已挂载 | 直接退出 |
| p3 存在且能认出文件系统 | 只挂载 |
| p3 存在但不是 ext4 | `mkfs.ext4` 后挂载（原来的 f2fs 会被格掉一次） |
| p3 不存在、磁盘有剩余 | 建 p3（p2 末尾 → 磁盘末尾）→ 挂载 → 写 fstab |

**sysupgrade 后数据不会丢**：镜像自带的分区表会覆盖 MBR，p3 的定义消失，
但数据还在 1120 MiB 之后。下次开机 optmount 用 `p2.start + p2.size` 算出同一个
起始扇区重建分区，`blkid` 认出原有 ext4 就**跳过格式化**直接挂载。

> 这一点在 2026-12-06 实机验证过：删掉 p3 再让脚本重建，UUID 与删除前完全一致，
> 说明走的是「识别已有文件系统」而不是重新 mkfs。
>
> 格式化参数：`mkfs.ext4 -F -L opt -m 0`（`-m 0` 是别给 root 留 5% 的保留块，
> 28G 上那是 1.4G）。挂载用 `-o noatime,discard`——`discard` 不能省，ext4 没有
> f2fs 那样的 GC，不 TRIM 会让 eMMC 写入放大。

**为什么用 init.d 而不是 preinit**：`/etc/preinit` 是 `. /lib/preinit/*` 逐个
source 的，脚本里任何 `exit` 都会终止整个 preinit（系统不 pivot、无网络、只能重刷）。
`init.d` 的 `start()` 是独立调用，出错最多是这个服务没起来。2026-12-05 就是
在 preinit 里写了 `exit` 把机器刷坏的。

不想要这个行为就 `chmod -x /etc/init.d/optmount` 或删掉 `/etc/rc.d/S99optmount`。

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

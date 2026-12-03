# device/h68k —— H68K 适配（原样取自上游）

本目录是 [Beaverfffan/immortalwrt-hinlink](https://github.com/Beaverfffan/immortalwrt-hinlink)
里 **h68k-c-d-f-usb** 这一档的拷贝，由 `scripts/install-h68k.sh` 安装进 OpenWrt 源码树。
**不再维护自研适配补丁**：升级适配 = 重新从上游复制文件，diff 一眼可见。

## 文件与去向

| 本目录 | 安装到 | 说明 |
|---|---|---|
| `dts/rk3568-hinlink-opc.dtsi` | `target/linux/rockchip/files/arch/arm64/boot/dts/rockchip/` | RK3568 公共设备树（含 LED aliases） |
| `dts/rk3568-hinlink-h68k-c-d-f-usb.dts` | 同上 | 机型 DTS：compatible 首串、GMAC 时序、`&sata0 disabled` |
| `image/armv8.mk.fragment` | 追加到 `target/linux/rockchip/image/armv8.mk` | `Device/hinlink_opc-h68k-c-d-f-usb` |
| `board.d/01_leds.fragment` | 合并进 `.../armv8/base-files/etc/board.d/01_leds` | `blue:wan → eth0` |
| `board.d/02_network.interfaces.fragment` | 合并进 `.../board.d/02_network` 的 `rockchip_setup_interfaces()` | LAN `eth1 eth2 eth3` / WAN `eth0` |
| `board.d/02_network.macs.fragment` | 合并进 `.../board.d/02_network` 的 `rockchip_setup_macs()` | 从 eMMC CID 生成 LAN/WAN MAC |
| `uboot/106-…H66K-H68K.patch` | `package/boot/uboot-rockchip/patches/` | 上游 U-Boot 板级支持（defconfig + u-boot dtsi） |
| `errata/105-…pcie3-sram-firmware.patch` | 默认**不安装**，`H68K_PCIE3_ERRATA=1` 时进 `patches-6.12/` | 见下 |

`scripts/install-h68k.sh` 还会在 `package/boot/uboot-rockchip/Makefile` 里登记
`U-Boot/hinlink-h68k-rk3568`（`BUILD_DEVICES` 指向本 profile）和 `UBOOT_TARGETS`。
这两处是 OpenWrt 的强制要求，不是可选的「适配补丁」：漏了 `make defconfig` 会把
`CONFIG_PACKAGE_u-boot-hinlink-h68k-rk3568` 丢掉，镜像阶段报找不到
`hinlink-h68k-rk3568-u-boot-rockchip.bin`。

## 为什么 DTS 不需要内核补丁

rockchip 的 `DEVICE_DTS_DIR = $(DTS_DIR)/rockchip`，而 OpenWrt 的
`Device/Build/dtb` 会用 `dtc` **直接编译** `DEVICE_DTS`（见
`include/image.mk` 的 `Image/BuildDTB`），并不依赖内核
`arch/arm64/boot/dts/rockchip/Makefile` 里的 `dtb-$(CONFIG_ARCH_ROCKCHIP)` 列表。
所以把 dts/dtsi 放进 target 的 `files/` 就够了，内核侧零补丁。

## 上游没有覆盖的一处（需按实机确认）

上游的 `-usb` DTS 只把 `&sata0` 设成 `disabled`，**没有打开 `&usb_host0_xhci`**；
而 `opc.dtsi` 里使能的是 `&usb_host1_xhci`（USB3-A，走 combphy1）。

- 若你的 USB3 口走 host1（固定 USB3-A）→ 现状即可用。
- 若「USB3.0 口」是原 SATA/Type-C 复合位（走 combphy0）→ 需要额外追加：

```dts
&usb_host0_xhci {
	dr_mode = "host";
	status = "okay";
};

&usb2phy0_otg {
	phy-supply = <&vcc5v0_usb30_otg0>;
	status = "okay";
};
```

判定方法：插一块 USB3 盘，`lsusb -t` 看该设备是否 5000M；只有 480M 或干脆不枚举，
就说明需要上面这段。改完记得 `dmesg | grep -i xhci` 复核。

## PCIe3 PHY errata（本机实测需要，CI 已常开）

`errata/105-phy-rockchip-snps-pcie3-sram-firmware.patch` 是 2022 早期批次 H68K 的
**硅缺陷绕过**：PCIe3 PHY 内部 SRAM 固件自动加载不完成（`p3phy lock failed`，
probe 返回 -110），导致 `eth2/eth3`（RTL8125B）不出现。它不属于机型适配，
上游也没有。

实测：刷入不带该补丁的 `b344689` 后**看不到 2.5G 口**，因此本仓 CI 常开。
workflow 的「安装 H68K 设备适配」步骤里有 `env: H68K_PCIE3_ERRATA: "1"`。

本地复现：

```sh
H68K_PCIE3_ERRATA=1 bash scripts/install-h68k.sh openwrt device/h68k
```

判断依据（刷机后）：

```sh
lspci | grep -i ethernet          # 期望看到两颗 RTL8125
dmesg | grep -i pcie3             # 有 p3phy lock failed 就是缺这个补丁
ip -br link                       # 期望有 eth0..eth3
```

## 与上游对齐

`dts/` 下两个文件是**逐字节拷贝**，便于用 `diff` 对照上游更新：

```sh
curl -fsSL https://raw.githubusercontent.com/Beaverfffan/immortalwrt-hinlink/main/\
target/linux/rockchip/files/arch/arm64/boot/dts/rockchip/rk3568-hinlink-h68k-c-d-f-usb.dts \
  | diff -u dts/rk3568-hinlink-h68k-c-d-f-usb.dts -
```

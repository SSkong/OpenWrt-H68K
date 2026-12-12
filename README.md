# OpenWrt-H68K

从 [`SSkong/OpenWrt-Pure`](https://github.com/SSkong/OpenWrt-Pure) 拆分出来的**单设备**固件构建仓库，只编译 H68K。

原仓库保留为归档与源码总仓；三个设备仓库各自独立编译、独立发布 Release，互不干扰 —— 一台失败不会拖累另外两台，也不会把别人的产物从同一个 Release 里删掉。

## 当前基线

- 官方 OpenWrt 25.12.x + LuCI（中文）
- SONiC fullcone NAT 补丁：`patches/fullcone/`，由 `scripts/patch-fullcone.sh` 应用
- H68K 设备适配：`device/h68k/`，由 `scripts/install-h68k.sh` 拷贝并合并进源码树；
  设备树取自 lee'sonaa/h68k-build 2022 版固件的运行时 DTB（实机验证可用），
  2.5G 用原样引入的 `r8125` 包，**不维护任何自研补丁**
- **42 个第三方源**，清单见 `scripts/fetch-packages.sh`，启用项见 `config/base.config` 第三节
- 私有插件 `ps5-autojb` + `luci-app-ps5-autojb`（私有仓 `SSkong/luci-app-ps5autojb`）：
  CI 用仓库 secret `PS5AUTOJB_TOKEN` 克隆 feed，并在编译期用它拉取私有 `SSkong/ps5autojb-rs` 源码
  （`ps5-autojb` 是 Rust 核心，`PKG_BUILD_DEPENDS:=rust/host`；`luci-app-ps5-autojb` 是面板）
- dae/daed 需要 BPF 宿主工具链（workflow 已配置）与内核 BTF 选项
- `/opt` 自动占用 eMMC 剩余空间（ext4，首次开机由 `device/h68k/base-files/etc/init.d/optmount` 创建）

> **互斥提醒**：三套主题（aurora / argon / shadcn）会同时装进镜像，运行时只启用一套；
> 代理类套件（clashoo / daede / nikki / openclash / passwall / fchomo）功能高度重叠，
> 构建可同时通过，但开机后会争抢 53 端口与 nft 规则，生产环境请只保留一套。

## 设备参数

| 项 | 值 |
|---|---|
| 设备名 | `h68k` |
| target | `rockchip/armv8` |
| profile | `hinlink_h68k` |
| 管理 IP | `192.168.20.1` |
| 主机名 | `OpenWrt-H68K` |
| 内网网段 | `192.168.20.0/24` |

设备清单的唯一来源是 `config/devices.json`，只含本设备一条。

### 机型说明（OPC-H68K，2022 批次，4 网口）

| 项 | 值 |
|---|---|
| 硬件 | RK3568，2×GMAC（PHY 为 **YT8531**）+ 2×RTL8125B，4 网口 |
| 存储口 | SATA（DTS 里 `sata0` 为 `okay`）；USB3 走 host1，host0 关闭 |
| WiFi | 无板载，M.2/PCIe 位由用户插卡（默认带 `kmod-mt7921e`） |
| 网口 | LAN = `eth0 eth1 eth2`，WAN = `eth3`（第二颗 2.5G；本机实测定论） |
| 2.5G 驱动 | **`kmod-r8125`**（官方 25.12 自带 9.016.01；`device/h68k` 只补 DT 的 `label`/`led-data` 两个补丁） |
| U-Boot | `hinlink-h68k-rk3568`（上游板级补丁，`BUILD_DEVICES` 指向本 profile） |
| DTS | `device/h68k/dts/rk3568-hinlink-h68k.dts`，取自实机固件反编译，安装时拷进 `target/linux/rockchip/files/...` |

适配来源与取舍：

- 设备树取自 **lee'sonaa/h68k-build 2022 版固件**运行中的 DTB（唯一在本机验证可用的版本），
  不是上游仓库那份按文档推演的 DTS；
- 与主线 DTS 的差别（GMAC 延迟、YT8531、`pcie-eth` 子节点带 `label`/`realtek,led-data`、
  第二颗 8125 的 `init-delay-ms`、LED 命名、rfkill）正是这台机器能跑的原因，详见
  [`device/h68k/README.md`](device/h68k/README.md)；
- 仍然"零自研补丁"：DTS 走 `files/`，board.d 用合并，设备定义追加，r8125 是原样引入的包；
- PCIe3 PHY errata 默认不装（实机固件没有它也能起 2.5G），需要时 `H68K_PCIE3_ERRATA=1`。

## 添加第三方包

1. 在 `scripts/fetch-packages.sh` 的 `clone_all()` 里加一行：
   ```bash
   clone_pkg <目录名> <owner/repo> <分支> [sub]
   ```
   `<目录名>` 应等于上游 Makefile 的 `PKG_NAME`；根目录无 Makefile 时按克隆目录名回退。第 4 个参数传 `sub` 表示连子模块一起浅克隆。
2. 在 `config/base.config` 的「三、第三方软件包」一节加 `CONFIG_PACKAGE_<包名>=y`。
3. 若上游包需要本地修正（hash skip、路径改写、postinst 宏等），在 `patch_vendor()` 里加断言式修正：改完必须验到，否则 `die`。
4. 本地跑 `bash scripts/doctor.sh` 做静态自检，再触发 Actions 构建；`scripts/check-packages.sh` 会校验请求的包是否真的进了 `.config`。

> `fetch-packages.sh` 最后的 `dedupe` 会自动删除 feeds 里与 `package/custom` 同名的副本。若新包声明了 `CONFLICTS` 互斥关系，可能还需要显式删掉对应的官方副本。

## 触发构建

Actions → **Build OpenWrt** → **Run workflow**：

| 输入 | 说明 |
|---|---|
| `version` | 留空自动取最新 25.12.x；也可填具体版本如 `25.12.6` |
| `publish` | 默认开，构建完成后发布到本仓库的 `v<版本>` Release |

单设备仓库不需要选设备。push 会触发 **Validate**（`scripts/doctor.sh`），几十秒跑完静态自检。

## 产物

每个构建产出一个 artifact，包含：

- `*-ext4-sysupgrade.img.gz` / `*-squashfs-sysupgrade.img.gz` —— 正常刷机用这个
- `*.manifest` —— 排查「包到底进没进去」
- `sha256sums-h68k.txt`
- `idbloader.img` / `u-boot-rockchip.bin` —— **仅用于 maskrom 救砖**，不进正常流程
- `build-timeline.txt` —— 各包编译/安装耗时排行，用来判断下一轮该缓存什么

`publish` 打开时，`v<版本>` Release 会更新：同名资产覆盖，这次没产出的旧资产删掉。标签不随产物移动 —— `GITHUB_TOKEN` 不允许把 ref 指向改动过 workflow 的 commit；产物来源 commit 写在 Release 说明里。

如果构建成功但发布失败，用 **republish** workflow 把 artifact 取回来重新发布，不必重编。

## 本地复现

```bash
bash scripts/doctor.sh                                   # 静态自检，不需要源码树
bash scripts/fetch-packages.sh openwrt                   # 克隆 42 个第三方包
bash scripts/patch-fullcone.sh openwrt patches/fullcone  # fullcone 补丁
bash scripts/install-h68k.sh openwrt device/h68k         # 安装 H68K 适配（拷贝+合并）
bash scripts/setup-device.sh openwrt h68k
bash scripts/check-packages.sh openwrt h68k
bash scripts/build.sh openwrt
bash scripts/collect-artifacts.sh openwrt h68k rockchip/armv8 out
```

## CI 说明

- **缓存**：工具链（`staging_dir/host*`、`tool*`）、host 工具 stamp、ccache 三层，key 都带源码 commit hash。ccache 上限见 `build.yml` 的 `CCACHE_MAXSIZE`。
  > **已知问题**：host 工具 stamp 这层实际没生效——构建结束时 `build_dir/host` 是空的，缓存抓不到东西，于是每轮都要重编 host 工具（约 70 分钟）。看 `build.yml` 里 `host stamp: prepared=… built=…` 那行输出即可判断。待修。
- **磁盘**（已知的容量边界）：`maximize-build-space` 从根分区空闲空间拼 LVM 建卷，默认约 22G，其中 4096M 划给了构建期基本用不到的 swap。一次全量构建约占 `build_dir 15~19G + staging 1.5G + dl 2~3G + ccache`，缓存长到 3.9G 后曾把卷写满（原仓库 run `43669471277`）。新仓库缓存从零开始，前几轮没问题；若中途报 `No space left on device`，两个旋钮：`swap-size-mb` 从 4096 降到 256（卷 +3.75G）、`CCACHE_MAXSIZE` 调小。
- **失败定位**：`scripts/build.sh` 失败后只对出错的子目录单线程重跑拿完整报错，诊断包里有 `build.log` / `retry.log` 尾部和资源快照。
- **耗时分析**：`build.sh` 在编译成功后扫 `.built`/`.prepared`/`.installed` 的 mtime，生成 `build-timeline.txt`（最后完成的 40 个包、编译墙钟、安装墙钟、完成时间轴），随产物发布。ccache 命中率到 99% 之后，瓶颈从编译转到了 install 与 Rust/Go 包，这张表就是定位它们的入口。

## 与原仓库的关系

公共部分（`scripts/`、`patches/fullcone/`、`config/base.config`、三个 workflow）派生自原仓库
`d952f27` 提交，之后做了三件事：

1. 清空第三方包，按点名清单重新引入 42 个源（含验证过的目录名、子模块与 ccache 修正），
   并恢复 dae/daed 需要的 BPF 配置；
2. fullcone 补丁与官方源基础配置保持不变；
3. H68K 适配弃用全部自研补丁，改为**实机固件的运行时设备树 + 原样引入的 r8125**，
   设备专属内容只剩 `config/h68k.config` 与 `device/h68k/`。

改公共脚本或补丁时，记得同步到另外两个设备仓库（x86 / bpi-r4）。

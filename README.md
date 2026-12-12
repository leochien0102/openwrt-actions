<h1 align="center"><img src="assets/readme/hero.webp" width="100%" alt="openwrt-actions · H28K 和 x86_64 每周固件构建"></h1>

<p align="center">
  <a href="https://github.com/leochien0102/openwrt-actions/actions/workflows/rockchip.yaml"><img src="https://github.com/leochien0102/openwrt-actions/actions/workflows/rockchip.yaml/badge.svg" alt="Build Rockchip 构建状态"></a>
  <a href="https://github.com/leochien0102/openwrt-actions/actions/workflows/x86.yaml"><img src="https://github.com/leochien0102/openwrt-actions/actions/workflows/x86.yaml/badge.svg" alt="Build x86 构建状态"></a>
  <a href="https://github.com/leochien0102/openwrt-actions/releases"><img src="https://img.shields.io/github/v/release/leochien0102/openwrt-actions?sort=date&amp;label=latest&amp;color=138678" alt="最新 Release"></a>
</p>

基于 [coolsnowwolf/lede](https://github.com/coolsnowwolf/lede) 为 **Hinlink H28K** 和 **x86_64 虚拟机（PVE）** 每周构建 OpenWrt 固件。两个目标均使用 **fw4（nftables）**，预装 Aether Proxy、SSR Plus+ 和 dnsmasq-full。

**[下载固件](https://github.com/leochien0102/openwrt-actions/releases)** · [查看构建](https://github.com/leochien0102/openwrt-actions/actions) · [本地编译](#本地编译) · [定制固件](#定制固件)

## <img src="assets/readme/download.svg" width="24" alt="下载"> 选择固件

<p align="center">
  <a href="https://github.com/leochien0102/openwrt-actions/releases?q=rockchip"><img src="assets/readme/rockchip.svg" width="49%" alt="H28K · 查看 Rockchip 固件"></a>
  <a href="https://github.com/leochien0102/openwrt-actions/releases?q=x86"><img src="assets/readme/x86.svg" width="49%" alt="x86_64 · 查看 PVE 虚拟磁盘镜像"></a>
</p>

点击设备卡片筛选 Release，选择最新的对应标签，展开 **Assets** 下载镜像。

| 设备 | Release 标签 | 默认 LAN 地址 |
| --- | --- | --- |
| H28K | `rockchip-YYYYMMDD` | `192.168.1.254` |
| x86_64 | `x86-YYYYMMDD` | `10.0.0.254` |

- **H28K 升级**：选择文件名含 `hinlink_opc-h28k`、以 `sysupgrade.img.gz` 结尾的镜像。
- **PVE 虚拟机**：选择 `.qcow2` 虚拟磁盘镜像。
- **核对软件包**：下载同一时间戳的 `.manifest` 查看包名和版本。它是清单，不是刷机镜像。

升级前请备份配置。表中地址为出厂默认值，保留配置升级时请使用原来的管理地址。

## <img src="assets/readme/run.svg" width="24" alt="运行"> 自动构建

<img src="assets/readme/pipeline.svg" width="100%" alt="拉取 LEDE 源码 → 更新 feeds → 应用补丁 → 编译并校验固件 → 发布 Release">

GitHub Actions 的计划构建时间为北京时间 **每周一 00:00**（UTC 周日 16:00）。两个目标独立发布，各保留最近 4 个 Release。

有仓库写入权限时，可打开 [Build Rockchip](https://github.com/leochien0102/openwrt-actions/actions/workflows/rockchip.yaml) 或 [Build x86](https://github.com/leochien0102/openwrt-actions/actions/workflows/x86.yaml)，点击 **Run workflow** 手动构建。成功后也会发布到 Releases。

<a name="本地编译"></a>

## <img src="assets/readme/terminal.svg" width="24" alt="终端"> 本地编译

推荐使用 Ubuntu 24.04（与 CI 一致），预留至少 50 GB 可用空间。使用 WSL2 时，请把仓库放在 Linux 文件系统中。

<details>
<summary><strong>首次使用：安装 Ubuntu 编译依赖</strong></summary>

```bash
sudo apt-get update
sudo apt-get install -y \
    ack antlr3 asciidoc autoconf automake autopoint binutils bison build-essential \
    bzip2 ccache clang cmake cpio curl device-tree-compiler flex gawk gcc-multilib g++-multilib gettext \
    genisoimage git gperf haveged help2man intltool libc6-dev-i386 libelf-dev libfuse-dev libglib2.0-dev \
    libgmp3-dev libltdl-dev libmpc-dev libmpfr-dev libncurses5-dev libncursesw5-dev libpython3-dev \
    libreadline-dev libssl-dev libtool llvm lrzsz libnsl-dev ninja-build p7zip p7zip-full patch pkgconf \
    python3 python3-pyelftools python3-setuptools qemu-utils rsync scons squashfs-tools subversion \
    swig texinfo uglifyjs upx-ucl unzip vim wget xmlto xxd zlib1g-dev
```

</details>

### 1. 准备源码和缓存

首次使用时执行一次：

```bash
git clone https://github.com/leochien0102/openwrt-actions.git
cd openwrt-actions
git clone --depth=1 https://github.com/coolsnowwolf/lede.git lede-src
mkdir -p shared/{dl,feeds,ccache}
```

### 2. 选择目标并编译

在仓库根目录运行对应命令。脚本会自动创建 `build/<target>/` 工作树和缓存链接，后续编译只需重新运行同一条命令。

| 设备 | 构建命令 |
| --- | --- |
| H28K | `bash scripts/build-rockchip.sh` |
| x86_64 | `bash scripts/build-x86.sh` |

> [!IMPORTANT]
> 两个目标共用 `shared/feeds/`，请在同一仓库中**逐个构建**。构建和初始化都会重置目标工作树及 feed 检出，长期修改请保存到 `configs/` 或 `patches/`。

只想更新上游源码和 feeds 时，在构建命令后加 `--update-only`。脚本会在应用补丁、安装 feeds 和编译之前退出。

### 3. 查看产物

将 `<target>` 替换为 `rockchip` 或 `x86`：

- `output/<target>/firmware/`：镜像和 `.manifest` 按北京时间加上 `YYMMDDhhmm-` 前缀，保留历史构建。
- `output/<target>/packages/`：目标平台和 feeds 的软件包，下一次构建时替换。

如需清理旧固件，例如只保留 H28K 最近 3 次构建，运行 `bash scripts/clean-output.sh 3 rockchip`。这不会清理 GitHub Releases。

<a name="定制固件"></a>

## <img src="assets/readme/settings.svg" width="24" alt="设置"> 定制固件

构建脚本先读取 [rockchip.config](configs/rockchip.config) 或 [x86.config](configs/x86.config)，再叠加 [common.config](configs/common.config)，最后运行 `make defconfig`。**同名选项以公共配置为准。**

| 想修改的内容 | 修改位置 |
| --- | --- |
| 两个目标共用的软件包和防火墙选项 | [common.config](configs/common.config) |
| 软件源、版本和优先级 | [feeds.conf](configs/feeds.conf) |
| 默认 LAN 地址 | [H28K 基础补丁](patches/base-files/001-change-default-ip.patch) 或 [x86 同名覆盖补丁](patches/x86/001-change-default-ip.patch) |
| 固件必须包含的软件包 | [expected-packages.txt](configs/expected-packages.txt) |

### 用 menuconfig 调整单个目标

以 H28K 为例。编译 x86_64 时，把第一行改为 `target=x86`。在菜单中保存并退出后，先导出到临时文件，再查看差异：

```bash
target=rockchip
bash scripts/init-worktree.sh "$target" &&
  (cd "build/$target" && make menuconfig && ./scripts/diffconfig.sh > config.diff) &&
  diff -u "configs/$target.config" "build/$target/config.diff"
```

`diff` 发现差异时会返回 `1`，这是正常结果。导出内容包含公共配置，只把需要的目标专属改动合并到 `configs/<target>.config`，然后重新运行构建脚本。

### 排查软件包缺失

构建脚本会在 `make defconfig` 后检查选中的包，编译后再核对镜像的 `.manifest`。如果出现 `defconfig dropped expected package(s)`，先在 `build/<target>/tmp/.config-package.in` 中查找对应包的依赖。只有确定两个目标都不再强制要求该包时，才从必装清单中移除它。

#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

SRC_DIR="$ROOT_DIR/lede-src"
BUILD_DIR="$ROOT_DIR/build"
CONFIG_DIR="$ROOT_DIR/configs"
PATCH_DIR="$ROOT_DIR/patches"
SHARED_DIR="$ROOT_DIR/shared"
OUTPUT_DIR="$ROOT_DIR/output"

msg() {
    echo -e "\n\033[1;32m==> $*\033[0m"
}

#################################
# common args
#################################
# 收集位置参数到 REST_ARGS。2026-10-26 起只编 fw4，-fw 参数已删除：传了直接报错，
# 免得旧命令以为还能编 fw3（lede 上游 2026-10-03 起默认就是 fw4）。
parse_common_args() {
    REST_ARGS=()
    while [[ $# -gt 0 ]]; do
        case "$1" in
            -fw|--fw|-fw=*|--fw=*|-fw*|--fw*)
                err "Option '$1' was removed: only fw4 (nftables) firmware is built now"
                exit 1
                ;;
            *) REST_ARGS+=("$1"); shift ;;
        esac
    done
}

# REST_ARGS 里是否出现过某个标志。位置无关——用位置判断的话，任何在它前面
# 出现的参数都会让标志失效。
has_arg() {
    local want="$1"
    shift
    local a
    for a in "$@"; do
        [[ "$a" == "$want" ]] && return 0
    done
    return 1
}

err() {
    echo -e "\n\033[1;31m[ERROR] $*\033[0m" >&2
}

#################################
# update upstream
#################################
update_source() {
    msg "Updating upstream"
    cd "$SRC_DIR"
    git pull --rebase
}

#################################
# prepare worktree (detached)
#################################
prepare_worktree() {
    local target="$1"
    WORKTREE="$BUILD_DIR/$target"

    # Resolve upstream HEAD commit in the main repo
    local upstream_branch
    upstream_branch=$(git -C "$SRC_DIR" branch --show-current)
    local upstream_commit
    upstream_commit=$(git -C "$SRC_DIR" rev-parse "origin/${upstream_branch}")

    # Create worktree only once; symlinks are created here and never touched again
    if ! git -C "$SRC_DIR" worktree list | grep -qF "$WORKTREE"; then
        msg "Creating detached worktree: $target"
        git -C "$SRC_DIR" worktree add --detach "$WORKTREE" "$upstream_commit"
        cd "$WORKTREE"
        ln -snf "$SHARED_DIR/dl"     dl
        ln -snf "$SHARED_DIR/feeds"  feeds
        ln -snf "$SHARED_DIR/ccache" .ccache
    else
        msg "Reusing existing worktree: $target"
        cd "$WORKTREE"
    fi

    # Sync tracked files to upstream HEAD.
    # --hard resets only tracked files; build_dir/staging_dir are
    # untracked so they are preserved for incremental rebuilds.
    #
    # checkout 必须带 --force：apply_patches 每次构建都会改 tracked 文件
    # （如 config_generate），上游一旦也改了同一个文件，不带 --force 就会
    # 报 "local changes would be overwritten" 直接 abort——而下面的
    # reset --hard 本来就要丢弃这些改动，这里拒绝执行纯属自相矛盾。
    msg "Resetting worktree to upstream HEAD"
    git checkout --force --detach "$upstream_commit"
    git reset --hard "$upstream_commit"

    # Remove untracked files that could confuse make, but preserve
    # build artifacts and shared symlinks (NO -x flag).
    git clean -df \
        --exclude=build_dir \
        --exclude=staging_dir \
        --exclude=dl \
        --exclude=feeds \
        --exclude=.ccache

    # Clear stale ccache lock that may be left by interrupted builds
    rm -rf .ccache/lock
}

#################################
# patches
#################################
apply_patch_dir_single() {
    local p="$1"
    local name
    name=$(basename "$p")
    echo "Applying $name"
    if ! patch -p1 --forward < "$p" >/tmp/patch_out 2>&1; then
        if grep -q "Reversed (or previously applied)" /tmp/patch_out; then
            echo "  (already applied, skipping)"
        else
            err "Failed to apply $name"
            cat /tmp/patch_out >&2
            return 1
        fi
    fi
}

apply_patch_dir() {
    local dir="$1"
    [[ -d "$dir" ]] || return 0

    local patches=( "$dir"/*.patch )
    [[ -f "${patches[0]}" ]] || return 0  # glob found nothing

    for p in "${patches[@]}"; do
        apply_patch_dir_single "$p"
    done
}

# patches/feeds/<feed>/*.patch —— 打在 feed 检出上，不是 lede 源码树。
#
# 补丁路径相对 feed 根目录，也就是 `git -C <feed> diff` 的原生输出，不需要改写。
# 应用时直接进入 shared/feeds/<feed>，不走构建树里的 feeds 符号链接：GNU patch
# 2.7 起默认拒绝穿过符号链接写入，走链接会以 "can't find file to patch" 失败。
#
# 时机由调用点保证——apply_patches 在 fetch_feeds 之后、install_feeds 之前跑。
# feeds install 只建指回检出的符号链接，所以补丁能原样进入构建。
apply_feed_patches() {
    local dir="$PATCH_DIR/feeds"
    [[ -d "$dir" ]] || return 0

    local feed_dir name feed p
    for feed_dir in "$dir"/*/; do
        [[ -d "$feed_dir" ]] || continue
        name=$(basename "$feed_dir")
        feed="$SHARED_DIR/feeds/$name"

        if [[ ! -d "$feed" ]]; then
            err "patches/feeds/$name: no matching feed checkout, skipping"
            continue
        fi

        local patches=( "$feed_dir"*.patch )
        [[ -f "${patches[0]}" ]] || continue

        msg "Patching feed: $name"
        for p in "${patches[@]}"; do
            ( cd "$feed" && apply_patch_dir_single "$p" )
        done
    done
}

apply_patches() {
    local target="$1"

    msg "Applying patches"

    apply_feed_patches

    apply_patch_dir "$PATCH_DIR/common"

    # Apply base-files patches, skipping any that are overridden by a same-named
    # patch in the target directory
    local dir="$PATCH_DIR/base-files"
    if [[ -d "$dir" ]]; then
        local patches=( "$dir"/*.patch )
        [[ -f "${patches[0]}" ]] || patches=()
        for p in "${patches[@]}"; do
            local name
            name=$(basename "$p")
            if [[ -f "$PATCH_DIR/$target/$name" ]]; then
                msg "Skipping base-files/$name (overridden by $target/$name)"
            else
                apply_patch_dir_single "$p"
            fi
        done
    fi

    apply_patch_dir "$PATCH_DIR/$target"

    # Enable TCP socket revocation and expose the running kernel config on both targets.
    python3 - <<'PY'
from pathlib import Path
p = Path('package/kernel/linux/modules/netsupport.mk')
s = p.read_text()
start = s.index('define KernelPackage/inet-diag\n')
end = s.index('\nendef', start)
block = s[start:end]
old = '\tCONFIG_INET_DIAG_DESTROY=n\n'
new = ' \\\n'.join('\tCONFIG_' + opt + '=y' for opt in ('IKCONFIG', 'IKCONFIG_PROC', 'INET_DIAG_DESTROY')) + '\n'
if new not in block:
    if block.count(old) != 1:
        raise SystemExit('Unexpected inet-diag recipe; verify kernel options before building')
    p.write_text(s[:start] + block.replace(old, new) + s[end:])
PY
}

#################################
# feeds
#################################
# 注意：shared/feeds 是所有 target 共用的单一检出，feeds.conf 决定其分支。
# 现在只有一份 configs/feeds.conf；按 target 分文件的查找仍然保留，真需要时可以加。
load_feeds_conf() {
    local target="$1"

    # 优先级：target > 通用。
    local candidates=(
        "$target.feeds.conf"
        "feeds.conf"
    )

    local c
    for c in "${candidates[@]}"; do
        if [[ -f "$CONFIG_DIR/$c" ]]; then
            cp "$CONFIG_DIR/$c" feeds.conf
            msg "Using feeds.conf: $c"
            return 0
        fi
    done

    err "No feeds.conf found in configs/ — using upstream feeds.conf.default"
}

# 丢弃 feed 检出里的本地改动。patches/feeds/ 的补丁会让检出变脏，
# 而 scripts/feeds update 在脏树上会因 git pull 拒绝覆盖而失败。每次 update
# 前复位，补丁随后由 apply_patches 重新应用——feed 检出因此始终是纯上游内容
# 加一层当次构建的补丁，不会累积。
reset_feed_worktrees() {
    local d
    for d in feeds/*/; do
        [[ -d "$d/.git" ]] || continue
        git -C "$d" checkout -- . 2>/dev/null || true
        # checkout 只还原被跟踪的文件，patch 失败时留下的 .rej/.orig 是未跟踪的
        find "$d" \( -name '*.rej' -o -name '*.orig' \) -delete 2>/dev/null || true
    done
}

fetch_feeds() {
    local target="$1"
    load_feeds_conf "$target"
    msg "Updating feeds"
    reset_feed_worktrees
    if ! ./scripts/feeds update -a; then
        msg "Feed update failed (force-pushed upstream?), resetting diverged feeds and retrying"
        for d in feeds/*/; do
            [[ -d "$d/.git" ]] || continue
            git -C "$d" fetch --all --prune 2>/dev/null
            git -C "$d" reset --hard "@{upstream}" 2>/dev/null || true
        done
        ./scripts/feeds update -a
    fi
}

install_feeds() {
    msg "Installing feeds"
    # package/feeds 是生成的链接树，不随 prepare_worktree 的 git clean 清理。
    # 统一重建链接，才能让 feeds.conf 的来源优先级也对增量构建生效；保留非链接文件。
    if [[ -d package/feeds ]]; then
        find package/feeds -type l -delete
    fi
    # feeds 的 core 判定会读取 tmp/info 中的旧文件，不能只删 tmp/.packageinfo。
    # 一并失效包扫描清单和缓存，避免已迁入 feed 的包仍被误判为 core。
    # 不动 build_dir/staging_dir，保留编译产物。
    rm -f tmp/.packageinfo tmp/info/.packageinfo-* \
        tmp/info/.files-packageinfo* tmp/info/.overrides-packageinfo*

    # 只调用一次，避免逐个 uninstall/install 触发中间态扫描，产生假缺依赖告警。
    # 优先级集中声明在 configs/feeds.conf，不全局 -f 覆盖真正的 core 包。
    ./scripts/feeds install -a

    # scripts/feeds 的补丁只在安装前发现已有包；完整链接树建好后再生成配置和校验依赖。
    make -s prepare-tmpinfo

    # 不只验收存在性，还核对实际来源，防止 feed 顺序/包目录变化后静默装错。
    local spec feed pkg link expected
    for spec in helloworld:xray-core \
        aetherproxy:aether-proxy aetherproxy:aether-xray \
        aetherproxy:chinadns-ng aetherproxy:luci-app-aether-proxy \
        luciextras:luci-app-accesscontrol-plus; do
        feed="${spec%%:*}"
        pkg="${spec#*:}"
        link="package/feeds/$feed/$pkg"
        expected="../../../feeds/$feed/$pkg"
        if [[ ! -e "$link" || ! -L "$link" ]] || [[ "$(readlink "$link")" != "$expected" ]]; then
            err "Wrong or missing feed package link: $link (expected $expected)"
            exit 1
        fi
    done
}

confirm_continue_build() {
    local name="$1"
    local timeout="${BUILD_CONFIRM_TIMEOUT:-30}"

    if [[ -n "${CI:-}" || ! -t 0 ]]; then
        msg "$name update done - continuing build"
        return 0
    fi

    local reply
    printf "\n\033[1;33m==> %s update done. Continue build? [Y/n] (auto-continue in %ss): \033[0m" "$name" "$timeout"
    if read -r -t "$timeout" reply; then
        case "$reply" in
            [Nn]|[Nn][Oo])
                msg "$name build cancelled"
                return 1
                ;;
        esac
    else
        printf "\n"
        msg "No response within ${timeout}s - continuing build"
    fi

    return 0
}

#################################
# config
#################################
load_config() {
    local target="$1"

    msg "Loading config: $target.config"
    cp "$CONFIG_DIR/$target.config" .config

    # 所有 target 共用的选项（fw4、去掉 iptables 那一套、aether-proxy 等）放在
    # common.config，追加在 <target>.config 之后；kconfig 后出现的赋值覆盖先出现的。
    local overlay="common.config"
    if [[ -f "$CONFIG_DIR/$overlay" ]]; then
        msg "Applying overlay: $overlay"
        printf '\n' >> .config
        cat "$CONFIG_DIR/$overlay" >> .config
    else
        err "configs/$overlay is missing"
        exit 1
    fi

    make defconfig
    assert_expected_packages
}

# 期望进入固件的包清单：configs/expected-packages.txt（每行一个，忽略空行与 # 注释）
expected_packages() {
    local file="$CONFIG_DIR/expected-packages.txt"
    if [[ ! -f "$file" ]]; then
        err "configs/expected-packages.txt is missing"
        exit 1
    fi
    sed -e 's/#.*//' -e 's/[[:space:]]//g' "$file" | grep -v '^$'
}

# defconfig 之后立刻检查。kconfig 对 depends 不满足的包是静默丢弃的：
# 2026-11-13 helloworld 给 luci-app-ssr-plus 加了 +coreutils-timeout（需要
# CONFIG_PACKAGE_coreutils=y），11-15/11-16 两次固件就把 ssr-plus 静默丢了，
# 构建还是"成功"。这里把静默失败变成显式报错。
assert_expected_packages() {
    local missing=() pkg
    while IFS= read -r pkg; do
        grep -qx "CONFIG_PACKAGE_${pkg}=y" .config || missing+=("$pkg")
    done < <(expected_packages)
    if (( ${#missing[@]} )); then
        err "defconfig dropped expected package(s): ${missing[*]}"
        err "kconfig discards a package when its 'depends on' is unmet; look up the symbol"
        err "in tmp/.config-package.in and enable the dependency it asks for"
        return 1
    fi
    msg "Config check: all expected packages selected"
}

# 出固件之后再核对一次：manifest 才是"实际编进镜像"的事实来源。
assert_manifest_packages() {
    local target="$1"
    local manifest
    manifest=$(ls -t "$OUTPUT_DIR/$target/firmware/"*.manifest 2>/dev/null | head -n1 || true)
    if [[ -z "$manifest" ]]; then
        err "no firmware manifest under $OUTPUT_DIR/$target/firmware"
        return 1
    fi
    local missing=() pkg
    while IFS= read -r pkg; do
        grep -q "^${pkg} " "$manifest" || missing+=("$pkg")
    done < <(expected_packages)
    if (( ${#missing[@]} )); then
        err "package(s) missing from $(basename "$manifest"): ${missing[*]}"
        return 1
    fi
    msg "Manifest check: all expected packages present in $(basename "$manifest")"
}

#################################
# download
#################################
download_sources() {
    msg "Downloading sources"
    make download -j8
}

#################################
# build
#################################
build_firmware() {
    msg "Building"
    make -j"$(nproc)" V=s
    # Never collect an image whose effective kernel config is missing or ambiguous.
    local board subtarget configs
    board=$(sed -n 's/^CONFIG_TARGET_BOARD="\(.*\)"$/\1/p' .config)
    subtarget=$(sed -n 's/^CONFIG_TARGET_SUBTARGET="\(.*\)"$/\1/p' .config)
    configs=(build_dir/target-*/linux-"${board}_${subtarget}"/linux-*/.config)
    if [[ ${#configs[@]} != 1 || ! -f ${configs[0]} ]] ||
       ! grep -qx 'CONFIG_PACKAGE_kmod-inet-diag=y' .config ||
       ! grep -qx 'CONFIG_INET_DIAG_DESTROY=y' "${configs[0]}" ||
       ! grep -qx 'CONFIG_IKCONFIG_PROC=y' "${configs[0]}" ||
       ! grep -Eqx 'CONFIG_INET_TCP_DIAG=[ym]' "${configs[0]}"; then
        echo "Missing or ambiguous TCP diag configuration for $board/$subtarget" >&2
        return 1
    fi
}

#################################
# collect output
# - firmware files -> output/<target>/firmware/<ts>-<n>  (accumulated)
# - packages       -> output/<target>/packages/             (replaced)
#################################
collect_output() {
    local target="$1"
    local out_dir="$OUTPUT_DIR/$target"
    local firmware_dir="$out_dir/firmware"
    local packages_dir="$out_dir/packages"

    local ts
    ts=$(TZ=Asia/Shanghai date +%y%m%d%H%M)

    mkdir -p "$firmware_dir" "$packages_dir"

    msg "Collecting firmware (timestamp: $ts)"
    local count=0
    while IFS= read -r -d '' f; do
        local base
        base=$(basename "$f")
        mv "$f" "$firmware_dir/${ts}-${base}"
        echo "  ${ts}-${base}"
        (( count++ )) || true
    done < <(find bin/targets -maxdepth 4 -type f \
        \( -name "*.img*" -o -name "*.bin" -o -name "*.manifest" -o -name "*.qcow2" \) \
        ! -name "Packages.manifest" \
        -print0)
    msg "Collected $count firmware file(s)"

    msg "Collecting packages"
    local target_pkgs
    target_pkgs=$(find bin/targets -maxdepth 5 -type d -name packages | head -n1)
    if [[ -n "$target_pkgs" ]]; then
        rm -rf "$packages_dir/target"
        mv "$target_pkgs" "$packages_dir/target"
    fi
    if [[ -d bin/packages ]]; then
        rm -rf "$packages_dir/feeds"
        mv bin/packages "$packages_dir/feeds"
    fi
    msg "Packages collected to $packages_dir"
}

#!/usr/bin/env bash
# Assemble flashable CM4/CM5 core and desktop images.
# Downloads, package prefetch, Python wheelhouse builds, extraction, boot
# firmware/config patching, static config overlays, and (when
# aarch64-linux-gnu-g++ is available) ARM64 package cross-compilation run
# natively on the host; the ARM64 QEMU VM runs only offline/cached pacman,
# Python venv setup, mkinitcpio, and systemd/session wiring.
set -euo pipefail

repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
build=${UCONSOLE_BUILD_DIR:-"$repo/.image-build"}
output=${UCONSOLE_IMAGE_DIR:-"$repo/images"}
image_size=${UCONSOLE_IMAGE_SIZE:-28G}
base_tag=v2026.07.04
module=${UCONSOLE_MODULE:-cm4}
case $module in cm4|cm5) ;; *) echo 'UCONSOLE_MODULE must be cm4 or cm5' >&2; exit 2 ;; esac
export UCONSOLE_MODULE="$module"
base_url="https://github.com/wdkdot/uconsole-arch/releases/download/$base_tag/uconsole-arch-$module.img.zst"
virt_url=https://dl-cdn.alpinelinux.org/alpine/latest-stable/releases/aarch64/netboot

usage() {
    cat <<'EOF'
Usage: build-desktop-images.sh [OPTIONS] [PROFILE...]

Build flashable uConsole CM4 or CM5 images (`core`, `plasma-bigscreen`, `niri-dux`).
When no PROFILE is given, builds all three profiles.

Options:
  --host-only, --stage-only
                    Run host staging (prepare_host_stage + e2fsck -fn) only;
                    do not boot QEMU or write to images/.
  --dry-run         Resolve profiles, checkpoint plan, VM sizing, parallel mode,
                    and compression mode, then print the plan and exit.
  --parallel        Build desktop profiles (plasma-bigscreen, niri-dux)
                    concurrently after the selected module's Core checkpoint is ready.
  --reuse-core      Reuse matching <module>-core.img; reject an existing stale checkpoint.
  --rebuild-base    Force rebuilding the <module>-common.img base checkpoint.
  --rebuild-core    Force rebuilding the <module>-core.img core checkpoint.
  --fast-compress   Pass -1 to zstd for faster compression.
  --no-compress     Write only raw .img files in images/ (skip .img.zst/.sha256).
  --no-raw          Write only .img.zst and .sha256 in images/ (skip raw .img).
  -h, --help        Show this help message and exit.

Environment overrides:
  UCONSOLE_BUILD_DIR         Intermediate/checkpoint dir (default: .image-build)
  UCONSOLE_IMAGE_DIR         Output image dir (default: images)
  UCONSOLE_IMAGE_SIZE        Target disk image size (default: 28G)
  UCONSOLE_MODULE            cm4 (default) or experimental cm5
  UCONSOLE_VM_CPUS           Override adaptive QEMU vCPU count
  UCONSOLE_VM_MEMORY         Override adaptive QEMU RAM in MiB
  UCONSOLE_VM_TIMEOUT        QEMU guest timeout (default: 240m)
  UCONSOLE_ZSTD_THREADS      zstd compression threads (default: 4)
  UCONSOLE_SKIP_HOST_PREFETCH  Set non-empty to skip host pacman prefetch & attach cache.img
  UCONSOLE_SKIP_HOST_WHEELS    Set non-empty to skip host wheelhouse & stage raw chirp-src
  UCONSOLE_SKIP_HOST_CROSS     Set non-empty to skip host ARM64 compilation
  UCONSOLE_PREBUILT_DIR        Verified package/wheel bundle for Core staging
  UCONSOLE_DISPOSABLE_BUILD    Set to 1 to consume checkpoints and prune package caches
  UCONSOLE_FROZEN_SYNC         Set to 1 to require preloaded repository databases
  UCONSOLE_VM_ACCEL            auto (default), tcg, or kvm on ARM64
EOF
}

host_only=0
dry_run=0
no_compress=0
no_raw=0
fast_compress=0
parallel_desktops=0
reuse_core=0
rebuild_base=0
rebuild_core=0
raw_profiles=()

while (( $# > 0 )); do
    case $1 in
        --host-only|--stage-only)
            host_only=1
            ;;
        --dry-run)
            dry_run=1
            ;;
        --no-compress)
            no_compress=1
            ;;
        --no-raw)
            no_raw=1
            ;;
        --fast-compress)
            fast_compress=1
            ;;
        --parallel)
            parallel_desktops=1
            ;;
        --reuse-core)
            reuse_core=1
            ;;
        --rebuild-base)
            rebuild_base=1
            ;;
        --rebuild-core)
            rebuild_core=1
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        --)
            shift
            raw_profiles+=("$@")
            break
            ;;
        -*)
            printf 'Unknown option: %s\n' "$1" >&2
            exit 2
            ;;
        *)
            raw_profiles+=("$1")
            ;;
    esac
    shift
done

if (( reuse_core && (rebuild_core || rebuild_base) )); then
    printf 'Cannot combine --reuse-core with a forced base/Core rebuild\n' >&2
    exit 2
fi
if (( no_raw && no_compress )); then
    printf 'Cannot disable both output formats\n' >&2
    exit 2
fi

if (( ${#raw_profiles[@]} == 0 )); then
    raw_profiles=(core plasma-bigscreen niri-dux)
fi

profiles=()
desktop_profiles=()
want_core=0
declare -A seen_profiles=()
for profile in "${raw_profiles[@]}"; do
    case $profile in
        core|plasma-bigscreen|niri-dux) ;;
        *)
            printf 'Unknown image profile: %s\n' "$profile" >&2
            exit 2
            ;;
    esac
    if [[ -n ${seen_profiles[$profile]:-} ]]; then
        continue
    fi
    seen_profiles[$profile]=1
    profiles+=("$profile")
    if [[ $profile == core ]]; then
        want_core=1
    else
        desktop_profiles+=("$profile")
    fi
done

build=$(realpath -m "$build")
output=$(realpath -m "$output")
disposable=${UCONSOLE_DISPOSABLE_BUILD:-0}
if [[ $disposable == 1 ]] && (( host_only || parallel_desktops || ${#profiles[@]} != 1 )); then
    echo "Disposable builds require exactly one profile and no --host-only/--parallel." >&2
    exit 2
fi

# Dry runs and actual builds use identical checkpoint planning.
plan_checkpoints() {
    base_key=$("$repo/scripts/images/checkpoint-key" "$repo" "$build" base "$image_size" "$base_tag")
    core_key=$("$repo/scripts/images/checkpoint-key" "$repo" "$build" core "$image_size" "$base_tag") || core_key=
    base_exists=0
    core_exists=0
    if [[ -s "$build/$module-common.img" && -s "$build/$module-common.key" &&
          $(cat "$build/$module-common.key") == "$base_key" ]]; then
        base_exists=1
    fi
    if [[ -n $core_key && -s "$build/$module-core.img" && -s "$build/$module-core.key" &&
          $(cat "$build/$module-core.key") == "$core_key" ]]; then
        core_exists=1
    fi
    if [[ ${UCONSOLE_FORCE_SYNC:-0} == 1 && ${UCONSOLE_FROZEN_SYNC:-0} != 1 &&
          -z ${UCONSOLE_SKIP_HOST_PREFETCH:-} ]]; then
        core_exists=0
    fi
    if (( reuse_core && ! core_exists )) && [[ -s "$build/$module-core.img" ]]; then
        echo 'Core checkpoint inputs or repository snapshot changed; use --rebuild-core.' >&2
        return 1
    fi
    need_core_build=0
    if (( rebuild_core || rebuild_base || ! core_exists || (want_core && ! reuse_core) )); then
        need_core_build=1
    fi
    need_base_build=0
    if (( rebuild_base || (need_core_build && ! base_exists) )); then
        need_base_build=1
    fi
}

plan_checkpoints

host_cpus=$(nproc 2>/dev/null || echo 4)
default_vm_cpus=$(( host_cpus < 4 ? host_cpus : 4 ))
if (( default_vm_cpus < 1 )); then
    default_vm_cpus=1
fi
vm_cpus=${UCONSOLE_VM_CPUS:-$default_vm_cpus}

host_mem_mb=$(awk '/^MemTotal:/ {printf "%d\n", $2 / 1024}' /proc/meminfo 2>/dev/null || echo 8192)
default_vm_mem_mb=$(( host_mem_mb / 4 ))
if (( default_vm_mem_mb < 2048 )); then
    default_vm_mem_mb=2048
elif (( default_vm_mem_mb > 4096 )); then
    default_vm_mem_mb=4096
fi
vm_mem_mb=${UCONSOLE_VM_MEMORY:-$default_vm_mem_mb}

zstd_threads=${UCONSOLE_ZSTD_THREADS:-4}

effective_parallel=0
if (( parallel_desktops && ${#desktop_profiles[@]} > 1 )) && [[ -z ${UCONSOLE_SKIP_HOST_PREFETCH:-} ]]; then
    effective_parallel=1
fi

if (( dry_run )); then
    if (( need_base_build )); then
        if (( base_exists )); then
            base_status="HIT (rebuild: --rebuild-base)"
        else
            base_status="MISS or STALE (build)"
        fi
    elif (( base_exists )); then
        if (( need_core_build )); then
            base_status="HIT (reuse)"
        else
            base_status="HIT (unused; core reused)"
        fi
    else
        base_status="MISS (unused; core reused)"
    fi

    if (( need_core_build )); then
        if (( core_exists )); then
            if (( rebuild_core )); then
                core_status="HIT (rebuild: --rebuild-core)"
            elif (( rebuild_base )); then
                core_status="HIT (rebuild: --rebuild-base)"
            elif (( want_core )); then
                core_status="HIT (rebuild: core requested)"
            else
                core_status="HIT (rebuild)"
            fi
        else
            core_status="MISS or STALE (build)"
        fi
    else
        core_status="HIT (reuse)"
    fi

    if [[ -n ${UCONSOLE_SKIP_HOST_PREFETCH:-} ]]; then
        prefetch_desc="disabled (UCONSOLE_SKIP_HOST_PREFETCH set; attach cache.img)"
    else
        prefetch_desc="enabled (host-prefetch-packages; omit cache.img)"
    fi

    if [[ -n ${UCONSOLE_SKIP_HOST_WHEELS:-} ]]; then
        wheels_desc="disabled (UCONSOLE_SKIP_HOST_WHEELS set; raw chirp-src fallback)"
    else
        wheels_desc="enabled (host-build-wheels)"
    fi

    if [[ -n ${UCONSOLE_SKIP_HOST_CROSS:-} ]]; then
        cross_desc="disabled (UCONSOLE_SKIP_HOST_CROSS set)"
    elif { { [[ $(uname -m) == aarch64 ]] && command -v g++ >/dev/null 2>&1; } || { [[ $(uname -m) == x86_64 ]] && command -v aarch64-linux-gnu-g++ >/dev/null 2>&1; }; }; then
        cross_desc="enabled (aarch64-linux-gnu-g++ detected)"
    else
        cross_desc="disabled (aarch64-linux-gnu-g++ not found)"
    fi

    if (( host_only )); then
        parallel_desc="n/a (--host-only)"
    elif (( effective_parallel )); then
        parallel_desc="enabled (concurrent desktops: ${desktop_profiles[*]})"
    elif (( parallel_desktops )) && [[ -n ${UCONSOLE_SKIP_HOST_PREFETCH:-} ]] && (( ${#desktop_profiles[@]} > 1 )); then
        parallel_desc="sequential (forced by UCONSOLE_SKIP_HOST_PREFETCH shared cache.img)"
    elif (( parallel_desktops )); then
        parallel_desc="sequential (only ${#desktop_profiles[@]} desktop profile requested)"
    else
        parallel_desc="sequential"
    fi

    if (( host_only )); then
        compress_desc="none (--host-only)"
    else
        zstd_level="default"
        if (( fast_compress )); then
            zstd_level="-1"
        fi
        if (( no_raw && no_compress )); then
            compress_desc="none (--no-raw and --no-compress)"
        elif (( no_compress )); then
            compress_desc="raw .img only (--no-compress)"
        elif (( no_raw )); then
            compress_desc="zstd ($zstd_level, -T$zstd_threads) + sha256 only (--no-raw)"
        else
            compress_desc="raw .img + zstd ($zstd_level, -T$zstd_threads) + sha256"
        fi
    fi

    dry_stage_profiles=()
    if (( host_only )); then
        if (( need_base_build )); then
            dry_stage_profiles+=(base)
        fi
        if (( need_core_build && ! want_core )); then
            dry_stage_profiles+=(core)
        fi
        dry_stage_profiles+=("${profiles[@]}")
    fi

    printf 'Dry-run plan:\n'
    printf '  Profiles:         %s\n' "${profiles[*]}"
    if (( host_only )); then
        printf '  Mode:             host-only (prepare_host_stage + e2fsck -fn; no QEMU, no images/)\n'
        printf '  Stage targets:    %s\n' "${dry_stage_profiles[*]}"
    else
        printf '  Mode:             full build\n'
    fi
    printf '  Build dir:        %s\n' "$build"
    printf '  Output dir:       %s\n' "$output"
    printf '  Image size:       %s\n' "$image_size"
    printf '  Module:           %s\n' "$module"
    printf '  %s-common.img:   %s\n' "$module" "$base_status"
    printf '  %s-core.img:     %s\n' "$module" "$core_status"
    printf '  Host prefetch:    %s\n' "$prefetch_desc"
    printf '  Host wheelhouse:  %s\n' "$wheels_desc"
    printf '  Host cross-build: %s\n' "$cross_desc"
    printf '  VM resources:     %s vCPUs (host %s), %s MiB RAM (host %s MiB), tcg=multi,tb-size=512, timeout=%s\n' \
        "$vm_cpus" "$host_cpus" "$vm_mem_mb" "$host_mem_mb" "${UCONSOLE_VM_TIMEOUT:-240m}"
    printf '  Parallel mode:    %s\n' "$parallel_desc"
    printf '  Compression:      %s\n' "$compress_desc"
    exit 0
fi

build_start=$SECONDS

mkdir -p "$build"
if (( ! host_only )); then
    mkdir -p "$output"
fi
dl="$build/downloads"
mkdir -p "$dl"
exec 9>"$build/.lock"
flock -n 9
plan_checkpoints

work_root=$(mktemp -d "$build/work.XXXXXX")
trap 'rm -rf -- "$work_root"' EXIT
payload_template="$work_root/payload-template"

# Freeze one database snapshot per build; preserve the matching snapshot
# when reusing an existing Core.
if [[ -z ${UCONSOLE_SKIP_HOST_PREFETCH:-} ]]; then
    if (( need_core_build )); then
        "$repo/scripts/images/host-prefetch-packages" "$repo" "$build" sync-only "$work_root/sync"
    fi
    export UCONSOLE_FROZEN_SYNC=1
    core_key=$("$repo/scripts/images/checkpoint-key" "$repo" "$build" core "$image_size" "$base_tag")
fi

publish_checkpoint() {
    local work_card=$1 name=$2 key=$3
    printf '%s\n' "$key" > "$work_root/$name.key"
    rm -f -- "$build/$name.key"
    mv -f "$work_card" "$build/$name.img"
    mv -f "$work_root/$name.key" "$build/$name.key"
}

log_phase() {
    local name=$1 start=$2
    local elapsed=$(( SECONDS - start ))
    local mins=$(( elapsed / 60 ))
    local secs=$(( elapsed % 60 ))
    if (( mins > 0 )); then
        printf '[timing] %s: %dm%02ds (%ds)\n' "$name" "$mins" "$secs" "$elapsed"
    else
        printf '[timing] %s: %ds\n' "$name" "$secs"
    fi
}

download() {
    local url=$1 destination=$2
    if [[ ! -s $destination ]]; then
        curl -fsSL --retry 3 --retry-delay 2 "$url" -o "$destination.part.$$"
        mv "$destination.part.$$" "$destination"
    fi
}

download_verified() {
    local url=$1 destination=$2 algo=$3 expected=$4
    download "$url" "$destination"
    printf '%s  %s\n' "$expected" "$destination" | "${algo}sum" -c -
}

prepare_payload_template() {
    rm -rf -- "$payload_template"
    mkdir -p "$payload_template/payload"
    cp "$repo/scripts/images/guest-init" "$payload_template/build-init"
    cp "$repo/scripts/images/configure-aio-boot" "$payload_template/payload/"
    cp "$repo/scripts/images/"python-wheels-py*.txt "$payload_template/payload/"
    printf '%s\n' "$module" > "$payload_template/payload/module"
    cp "$repo/scripts/images/"{provision,configure-graphical-login,install-apps,install-dux-companions,install-mepo,install-sdr,install-satdump,build-sdr-packages,niri-mimeapps.list,common-packages.txt,sdr-packages.txt,plasma-packages.txt,niri-packages.txt,niri.kdl,rotate-panel,rotate-panel.desktop} \
        "$payload_template/payload/"
    cp -a "$repo/scripts/sdr" "$repo/config/aio-v2" "$payload_template/payload/"
    cp "$repo/config/keyd-default.conf" "$repo/config/keyring/org.freedesktop.secrets.service" \
        "$payload_template/payload/"
    local steamos="$payload_template/payload/steamos"
    mkdir -p "$steamos/scripts" "$steamos/config/steamos"
    cp "$repo/scripts/"{install,refresh}-steamos-repos.sh "$steamos/scripts/"
    cp "$repo/config/steamos-aarch64-pacman.conf" "$steamos/config/"
    cp "$repo/config/steamos/"{steamos-repos.service,steamos-repos.timer} "$steamos/config/steamos/"
}

run_host_prefetch() {
    local profile=$1 stage_dir=$2
    if [[ -n ${UCONSOLE_SKIP_HOST_PREFETCH:-} ]]; then
        return 0
    fi
    if [[ ! -x $repo/scripts/images/host-prefetch-packages ]]; then
        printf 'Missing executable %s (set UCONSOLE_SKIP_HOST_PREFETCH=1 to bypass)\n' \
            "$repo/scripts/images/host-prefetch-packages" >&2
        return 1
    fi
    flock "$build/.prefetch.lock" \
        "$repo/scripts/images/host-prefetch-packages" "$repo" "$build" "$profile" "$stage_dir"
}

stage_satdump_host() (
    local rootfs=$1
    local prefix=/opt/uconsole-satdump
    local debian=https://deb.debian.org/debian/pool/main
    local tmp=""
    trap '[[ -n ${tmp:-} ]] && rm -rf -- "$tmp"' EXIT
    tmp=$(mktemp -d "$work_root/satdump.XXXXXX")
    mkdir -p "$tmp/satdump" "$tmp/debian" \
        "$rootfs$prefix/lib" "$rootfs/usr/lib/satdump/plugins" \
        "$rootfs/usr/share" "$rootfs/usr/local/bin" "$rootfs/usr/local/share/applications"

    unpack_host_deb() {
        local url=$1 file=$2 checksum=$3 destination=$4
        download_verified "$url" "$dl/$file" sha256 "$checksum"
        bsdtar -xOf "$dl/$file" 'data.tar.*' | bsdtar -xf - -C "$destination"
    }

    unpack_host_deb https://github.com/SatDump/SatDump/releases/download/1.2.2/satdump_1.2.2_arm64.deb \
        satdump_1.2.2_arm64.deb 2630490f0673c189383829e5c4c17c44e2f3c2bedb8ee8747af12586ebf6dbb9 "$tmp/satdump"
    unpack_host_deb "$debian/v/volk/libvolk2.5_2.5.2-3_arm64.deb" \
        libvolk2.5_2.5.2-3_arm64.deb abced25af817307578dc6bdde50a689292d3ce78f9976fe8c87a2c15fab614c8 "$tmp/debian"
    unpack_host_deb "$debian/h/hdf5/libhdf5-103-1_1.10.8+repack1-1_arm64.deb" \
        libhdf5-103-1_1.10.8+repack1-1_arm64.deb 7db9bcfeaeeb2a7ce5e98c55b6ff34d6efc0e3e6bffe61ad37a4eaea9d59c1b2 "$tmp/debian"
    unpack_host_deb "$debian/h/hdf5/libhdf5-hl-100_1.10.8+repack1-1_arm64.deb" \
        libhdf5-hl-100_1.10.8+repack1-1_arm64.deb 6bfe7689d619d6d8ed2c806bcf63aff463cfa2f69a82863f5ed759e6eddedd34 "$tmp/debian"
    unpack_host_deb "$debian/a/airspyhf/libairspyhf1_1.6.8-5+b1_arm64.deb" \
        libairspyhf1_1.6.8-5+b1_arm64.deb 4310feefe6fbfcb944657da551a106c5bb63286e0546deab4c4167303a28bf03 "$tmp/debian"

    cp -a "$tmp/debian/usr/lib/aarch64-linux-gnu/"*.so* "$tmp/satdump/usr/lib/"*.so "$rootfs$prefix/lib/"
    cp -a "$tmp/satdump/usr/bin" "$rootfs$prefix/"
    cp -a "$tmp/satdump/usr/share/satdump" "$rootfs/usr/share/"
    local plugin
    for plugin in "$tmp/satdump/usr/lib/satdump/plugins/"*.so; do
        case ${plugin##*/} in
            liblimesdr_sdr_support.so|libusrp_sdr_support.so) continue ;;
        esac
        install -m755 "$plugin" "$rootfs/usr/lib/satdump/plugins/"
    done
    local app
    for app in satdump satdump-ui satdump_sdr_server; do
        cat > "$rootfs/usr/local/bin/$app" <<SCRIPT
#!/bin/sh
export LD_LIBRARY_PATH=$prefix/lib\${LD_LIBRARY_PATH:+:\$LD_LIBRARY_PATH}
exec $prefix/bin/$app "\$@"
SCRIPT
        chmod 0755 "$rootfs/usr/local/bin/$app"
    done
    sed 's|^Exec=/usr/bin/satdump-ui|Exec=/usr/local/bin/satdump-ui|' \
        "$tmp/satdump/usr/share/applications/satdump.desktop" > "$rootfs/usr/local/share/applications/satdump.desktop"
)

stage_dux_host() (
    local rootfs=$1
    local releases=https://github.com/duxlabs-dev
    local tmp=""
    trap '[[ -n ${tmp:-} ]] && rm -rf -- "$tmp"' EXIT
    tmp=$(mktemp -d "$work_root/dux.XXXXXX")

    stage_companion() {
        local dux_repo=$1 version=$2 binary=$3 checksum=$4
        local archive="$binary-linux-arm64.tar.gz"
        local destination="$tmp/$dux_repo"
        mkdir -p "$destination"
        download_verified "$releases/$dux_repo/releases/download/v$version/$archive" \
            "$dl/$archive" sha256 "$checksum"
        tar -xzf "$dl/$archive" -C "$destination"
        install -Dm755 "$destination/$binary-linux-arm64" "$rootfs/usr/local/bin/$binary"
    }

    stage_companion dux-search 2.1.1 dsearch 00c9ed0f521c34f22a7a71faae404ccdb89b10ce45f745332127963565798879
    stage_companion dux-calendar 2.1.2 dcal 944bdcfe0908a16cf630d0ded199fe5640bf52497250531d9dd8f9a69f1f0abe
    stage_companion dux-files 2.1.2 dfiles bed5f7e1854770f69463979825f2fde45e6fd746896978db52099e421e059b5f
    stage_companion dux-gop 2.1.1 dgop b63d112508d642bf7fbd55a99704d310a177fe529de39c06894b941ba53aa84f

    local calendar="$tmp/dux-calendar/assets/dev.duxlabs.calendar"
    install -Dm644 "$calendar.desktop" "$rootfs/usr/local/share/applications/dev.duxlabs.calendar.desktop"
    install -Dm644 "$calendar.svg" "$rootfs/usr/local/share/icons/hicolor/scalable/apps/dev.duxlabs.calendar.svg"
    install -Dm644 "$calendar.metainfo.xml" "$rootfs/usr/local/share/metainfo/dev.duxlabs.calendar.metainfo.xml"

    download_verified \
        https://github.com/duxlabs-dev/dux-greeter/releases/download/v2.1.2/dms-greeter-linux-arm64.tar.gz \
        "$dl/dms-greeter-linux-arm64.tar.gz" sha256 \
        621262a97d7065f5451ae175f3d6682e9783b40d94022bab0eda05e41217009f
    tar -xzf "$dl/dms-greeter-linux-arm64.tar.gz" -C "$tmp" dms-greeter-linux-arm64
    install -Dm755 "$tmp/dms-greeter-linux-arm64" "$rootfs/usr/local/bin/dms-greeter"
)

stage_steamos_host() {
    local rootfs=$1
    local upstream=https://holo-packages.steamos.cloud/holo-core-aarch64-preview/mash-20251118.3
    local cache_dir="$dl/steamos"
    local repo_name suffix archive
    mkdir -p "$cache_dir/core" "$cache_dir/extra"
    for repo_name in core extra; do
        for suffix in db files; do
            archive="$cache_dir/$repo_name/steam-$repo_name.$suffix"
            # Use exactly the prefetcher's frozen DB when available.
            if [[ $suffix == db && -z ${UCONSOLE_SKIP_HOST_PREFETCH:-} ]]; then
                install -m644 "$dl/pacman-sync/steam-$repo_name.db" "$archive"
            elif [[ ! -s $archive ]]; then
                curl --fail --silent --show-error --location --retry 2 --max-time 120 \
                    "$upstream/$repo_name/os/aarch64/$repo_name.$suffix" --output "$archive.part.$$"
                tar -tf "$archive.part.$$" >/dev/null
                chmod 0644 "$archive.part.$$"
                mv "$archive.part.$$" "$archive"
            fi
        done
    done
    install -d -m 0755 "$rootfs/var/lib/steamos-repos/core" "$rootfs/var/lib/steamos-repos/extra"
    cp -a "$cache_dir/core/." "$rootfs/var/lib/steamos-repos/core/"
    cp -a "$cache_dir/extra/." "$rootfs/var/lib/steamos-repos/extra/"
    install -d -m 0755 "$rootfs/var/lib/pacman/sync"
    install -m 0644 "$cache_dir/core/steam-core.db" "$cache_dir/extra/steam-extra.db" "$rootfs/var/lib/pacman/sync/"
    install -Dm644 "$repo/config/steamos-aarch64-pacman.conf" "$rootfs/etc/pacman.d/steamos-aarch64.conf"
    install -Dm755 "$repo/scripts/refresh-steamos-repos.sh" "$rootfs/usr/local/libexec/refresh-steamos-repos"
    install -Dm644 "$repo/config/steamos/steamos-repos.service" "$rootfs/etc/systemd/system/steamos-repos.service"
    install -Dm644 "$repo/config/steamos/steamos-repos.timer" "$rootfs/etc/systemd/system/steamos-repos.timer"
}

prepare_host_stage() (
    local profile=$1 stage_img=$2
    local stage_dir=""
    trap '[[ -n ${stage_dir:-} ]] && rm -rf -- "$stage_dir"' EXIT
    stage_dir=$(mktemp -d "$work_root/stage-$profile.XXXXXX")
    local rootfs="$stage_dir/rootfs"
    rm -f -- "$stage_img"
    mkdir -p "$rootfs"

    case $profile in
        base)
            mkdir -p "$stage_dir/pre-rootfs/etc/pacman.d" "$rootfs/etc/keyd"
            cp -a "$repo/config/image/base/." "$rootfs/"
            mv "$rootfs/etc/pacman.d/mirrorlist" "$stage_dir/pre-rootfs/etc/pacman.d/mirrorlist"
            install -Dm644 "$repo/config/keyd-default.conf" "$rootfs/etc/keyd/default.conf"
            chmod 0440 "$rootfs/etc/sudoers.d/10-wheel"
            run_host_prefetch base "$stage_dir"
            ;;
        core)
            local package_dir=
            if [[ -n ${UCONSOLE_PREBUILT_DIR:-} ]]; then
                package_dir="$UCONSOLE_PREBUILT_DIR/host-packages"
                for pattern in yaml-cpp08-compat direwolf gpredict meshtasticd-bin sdrpp-git; do
                    compgen -G "$package_dir/$pattern-*.pkg.tar.zst" >/dev/null || {
                        echo "Missing prebuilt package: $pattern" >&2; return 1;
                    }
                done
                test -s "$package_dir/libglycin-warmup.so"
                test -s "$package_dir/mepo-rootfs/usr/local/bin/mepo"
            elif { { [[ $(uname -m) == aarch64 ]] && command -v g++ >/dev/null 2>&1; } || { [[ $(uname -m) == x86_64 ]] && command -v aarch64-linux-gnu-g++ >/dev/null 2>&1; }; } && [[ -z ${UCONSOLE_SKIP_HOST_CROSS:-} ]]; then
                package_dir="$build/host-packages"
                "$repo/scripts/images/host-build-packages" "$repo" "$build" "$package_dir"
            fi
            if [[ -n $package_dir ]]; then
                mkdir -p "$stage_dir/sdr-pkgs"
                cp "$package_dir/"*.pkg.tar.zst "$stage_dir/sdr-pkgs/"
                install -Dm755 "$package_dir/libglycin-warmup.so" "$rootfs/usr/local/lib/libglycin-warmup.so"
                cp -a "$package_dir/mepo-rootfs/." "$rootfs/"
            fi

            run_host_prefetch core "$stage_dir"

            local chirp_version=20261127
            if [[ -n ${UCONSOLE_PREBUILT_DIR:-} ]]; then
                for pattern in meshtastic pygpsclient yattag chirp; do
                    compgen -G "$UCONSOLE_PREBUILT_DIR/wheel-stage/pip-wheels/$pattern-*.whl" >/dev/null || {
                        echo "Missing prebuilt wheel: $pattern" >&2; return 1;
                    }
                done
                cp -a "$UCONSOLE_PREBUILT_DIR/wheel-stage/." "$stage_dir/"
            elif [[ -z ${UCONSOLE_SKIP_HOST_WHEELS:-} ]]; then
                if [[ ! -x $repo/scripts/images/host-build-wheels ]]; then
                    printf 'Missing executable %s (set UCONSOLE_SKIP_HOST_WHEELS=1 to bypass)\n' \
                        "$repo/scripts/images/host-build-wheels" >&2
                    exit 1
                fi
                "$repo/scripts/images/host-build-wheels" "$repo" "$build" "$stage_dir"
            else
                mkdir -p "$stage_dir/chirp-src"
                download_verified \
                    "https://github.com/GaryScottMartin/chirp-next-mirror/releases/download/$chirp_version/chirp-$chirp_version.tar.gz" \
                    "$dl/chirp-$chirp_version.tar.gz" sha256 8ffbb0c7ff335326ae79f075ddee803b6e9f79ad42c52411573bcef8f91d6ea3
                tar -xzf "$dl/chirp-$chirp_version.tar.gz" -C "$stage_dir/chirp-src"
                install -Dm644 "$stage_dir/chirp-src/chirp-$chirp_version/chirp/share/chirp.png" \
                    "$rootfs/usr/local/share/pixmaps/chirp.png"
                install -d "$rootfs/usr/local/share/applications"
                sed 's|^Exec=chirp|Exec=/usr/local/bin/chirp|' \
                    "$stage_dir/chirp-src/chirp-$chirp_version/chirp/share/chirp.desktop" \
                    > "$rootfs/usr/local/share/applications/chirp.desktop"
            fi

            download_verified \
                https://raw.githubusercontent.com/hackergadgets/aiov2_ctl/c21ca742775b32ecea30b334e15a2d7f003e511a/aiov2_ctl.py \
                "$dl/aiov2_ctl" sha256 b8d820b70237731940b372e7947bdc2ff877c4c16502d0df8e1a04a21eec7a73
            install -Dm755 "$dl/aiov2_ctl" "$rootfs/usr/local/bin/aiov2_ctl"

            stage_satdump_host "$rootfs"
            # Repositories and their keyrings must exist before core pacman
            # transactions, not only after the normal application overlay.
            local repo_rootfs="$stage_dir/repository-rootfs"
            stage_steamos_host "$repo_rootfs"
            "$repo/scripts/install-supplemental-repos.sh" --stage "$repo_rootfs"
            install -Dm755 "$repo/scripts/install-supplemental-repos.sh" \
                "$repo_rootfs/usr/local/libexec/install-supplemental-repos"

            cp -a "$repo/config/image/core/." "$rootfs/"
            install -Dm644 "$repo/config/aio-v2/chrony.conf" "$rootfs/etc/chrony.conf"
            install -Dm644 "$repo/config/aio-v2/gpsd" "$rootfs/etc/default/gpsd"
            install -Dm644 "$repo/config/aio-v2/60-gpio.rules" "$rootfs/etc/udev/rules.d/60-gpio.rules"
            install -d "$rootfs/etc/systemd/system" "$rootfs/etc/systemd/user" "$rootfs/usr/local/bin"
            install -m644 "$repo/config/aio-v2/"{aio-rtc-fix,bt-set-address}.service "$rootfs/etc/systemd/system/"
            install -m644 "$repo/config/aio-v2/"aio-reap.{service,timer} "$rootfs/etc/systemd/system/"
            install -Dm644 "$repo/config/aio-v2/aio-rails.conf" "$rootfs/usr/lib/tmpfiles.d/uconsole-aio.conf"
            install -m755 "$repo/scripts/sdr/"{aio-run,sdr-launch} \
                "$repo/config/aio-v2/"{aio-rtc-fix,bt-set-address,bt-sco-hci} "$rootfs/usr/local/bin/"
            cat > "$rootfs/usr/local/bin/viking" <<'SCRIPT'
#!/bin/sh
export LD_PRELOAD=/usr/local/lib/libglycin-warmup.so
exec /usr/bin/viking "$@"
SCRIPT
            chmod 0755 "$rootfs/usr/local/bin/viking"
            install -d "$rootfs/etc"
            printf 'core\n' > "$rootfs/etc/uconsole-image-profile"
            if command -v update-desktop-database >/dev/null 2>&1 && [[ -d "$rootfs/usr/local/share/applications" ]]; then
                update-desktop-database "$rootfs/usr/local/share/applications"
            fi
            ;;
        niri-dux)
            run_host_prefetch niri-dux "$stage_dir"
            stage_dux_host "$rootfs"
            cp -a "$repo/config/image/niri/." "$rootfs/"
            install -Dm644 "$repo/scripts/images/niri.kdl" "$rootfs/etc/skel/.config/niri/config.kdl"
            install -Dm644 "$repo/scripts/images/niri-mimeapps.list" "$rootfs/etc/skel/.config/mimeapps.list"
            install -Dm644 "$repo/config/keyring/org.freedesktop.secrets.service" \
                "$rootfs/etc/skel/.local/share/dbus-1/services/org.freedesktop.secrets.service"
            install -d "$rootfs/etc"
            printf 'niri-dux\n' > "$rootfs/etc/uconsole-image-profile"
            ;;
        plasma-bigscreen)
            run_host_prefetch plasma-bigscreen "$stage_dir"
            cp -a "$repo/config/image/plasma/." "$rootfs/"
            install -Dm755 "$repo/scripts/images/rotate-panel" "$rootfs/usr/local/libexec/uconsole-rotate-panel"
            install -Dm644 "$repo/scripts/images/rotate-panel.desktop" \
                "$rootfs/etc/xdg/autostart/uconsole-rotate-panel.desktop"
            install -d "$rootfs/etc"
            printf 'plasma-bigscreen\n' > "$rootfs/etc/uconsole-image-profile"
            ;;
    esac

    local stage_data_mb stage_mb
    stage_data_mb=$(du -sm "$stage_dir" | awk '{print $1}')
    stage_mb=$(( stage_data_mb + stage_data_mb / 10 + 96 ))
    truncate -s "${stage_mb}M" "$stage_img"
    mkfs.ext4 -q -F -L uconsole-stage -d "$stage_dir" "$stage_img"
)

patch_boot_config() (
    local card=$1 tmp_dir=""
    trap '[[ -n ${tmp_dir:-} ]] && rm -rf -- "$tmp_dir"' EXIT
    tmp_dir=$(mktemp -d "$work_root/config.XXXXXX")
    mcopy -o -i "$card@@1048576" ::config.txt ::cmdline.txt "$tmp_dir/" < /dev/null
    python3 "$repo/scripts/images/configure-aio-boot" "$module" "$tmp_dir"
    mcopy -o -i "$card@@1048576" "$tmp_dir/config.txt" "$tmp_dir/cmdline.txt" :: < /dev/null
)

run_guest() (
    local profile=$1 card=$2
    local run_dir=""
    trap '[[ -n ${run_dir:-} ]] && rm -rf -- "$run_dir"' EXIT
    run_dir=$(mktemp -d "$work_root/run-$profile.XXXXXX")
    cp -a "$payload_template/." "$run_dir/"

    local stage_img="$run_dir/stage-$profile.img"
    local stage_start=$SECONDS
    prepare_host_stage "$profile" "$stage_img"
    log_phase "host-stage:$profile" "$stage_start"
    if [[ $disposable == 1 ]]; then
        # Stage disk already contains these archives. Keep the frozen DBs.
        rm -rf -- "$dl/pacman-pkg" "$dl/sysroot-pkgs"
        df -h "$build"
    fi

    touch "$run_dir/payload/has-stage"
    printf '%s\n' "$profile" > "$run_dir/payload/profile"

    local -a qemu_drives=(
        -drive "file=$stage_img,if=none,id=stage,format=raw"
        -device virtio-blk-device,drive=stage
    )
    if [[ -n ${UCONSOLE_SKIP_HOST_PREFETCH:-} ]]; then
        local cache="$build/cache.img"
        if [[ ! -s $cache ]]; then
            truncate -s 8G "$cache"
            mkfs.ext4 -q -F "$cache"
        fi
        touch "$run_dir/payload/external-cache"
        qemu_drives+=(
            -drive "file=$cache,if=none,id=cache,format=raw"
            -device virtio-blk-device,drive=cache
        )
    fi
    qemu_drives+=(
        -drive "file=$build/modloop-virt,if=none,id=modules,format=raw,readonly=on"
        -device virtio-blk-device,drive=modules
        -drive "file=$card,if=none,id=card,format=raw,cache=unsafe,discard=unmap"
        -device virtio-blk-device,drive=card
    )

    cp "$build/initramfs-virt" "$run_dir/initramfs"
    (
        cd "$run_dir"
        find build-init payload -print0 | cpio --null -o -H newc
    ) >> "$run_dir/initramfs"

    local vm_start=$SECONDS
    local -a accel=(-cpu cortex-a72 -accel tcg,thread=multi,tb-size=512)
    case ${UCONSOLE_VM_ACCEL:-auto} in
        auto|kvm)
            if [[ $(uname -m) == aarch64 && -r /dev/kvm && -w /dev/kvm ]]; then
                accel=(-cpu host -accel kvm)
            elif [[ ${UCONSOLE_VM_ACCEL:-auto} == kvm ]]; then
                echo 'KVM requires accessible /dev/kvm on ARM64.' >&2; return 1
            fi ;;
        tcg) ;;
        *) echo 'Invalid UCONSOLE_VM_ACCEL' >&2; return 2 ;;
    esac
    local -a qemu_cmd=(
        timeout "${UCONSOLE_VM_TIMEOUT:-240m}" qemu-system-aarch64
        -M virt "${accel[@]}"
        -smp "$vm_cpus" -m "$vm_mem_mb"
        -display none -serial stdio -monitor none -no-reboot
        -kernel "$build/vmlinuz-virt" -initrd "$run_dir/initramfs"
        -append 'console=ttyAMA0 rdinit=/build-init loglevel=3'
        "${qemu_drives[@]}"
        -netdev user,id=net -device virtio-net-device,netdev=net
        -device virtio-rng-device
    )
    if (( effective_parallel )) && [[ $profile != base && $profile != core ]]; then
        "${qemu_cmd[@]}" < /dev/null 2>&1 \
            | tee "$build/$profile.log" \
            | sed -u "s/^/[$profile] /"
    else
        "${qemu_cmd[@]}" < /dev/null 2>&1 | tee "$build/$profile.log"
    fi
    log_phase "vm:$profile" "$vm_start"
    # A serial marker can be lost during guest shutdown. Require a durable
    # success record and a clean staging filesystem instead.
    bash "$repo/scripts/images/verify-guest-result" "$stage_img" "$profile"
)

# The upstream FAT32 partition starts at 1 MiB and spans 512 MiB.
# Clear any dirty flag inherited from the base before publishing an image.
check_boot_partition() (
    local card=$1 boot=""
    trap '[[ -n ${boot:-} ]] && rm -f -- "$boot"' EXIT
    boot=$(mktemp "$work_root/boot.XXXXXX.img")
    dd if="$card" of="$boot" bs=1M skip=1 count=512 conv=sparse status=none
    if ! fsck.fat -n "$boot"; then
        fsck.fat -a "$boot" || [[ $? == 1 ]]
        fsck.fat -n "$boot"
        dd if="$boot" of="$card" bs=1M seek=1 conv=notrunc status=none
    fi
)

package_image_output() (
    local profile=$1 card=$2
    local phase_start=$SECONDS
    local image="uconsole-$module-$profile.img"
    trap 'rm -f -- "$output/$image.part.$$" "$output/$image.zst.part.$$" "$output/$image.zst.sha256.part.$$"' EXIT

    sfdisk --verify "$card"

    if (( ! no_raw )); then
        cp --reflink=auto --sparse=always "$card" "$output/$image.part.$$"
    fi

    if (( ! no_compress )); then
        local -a zstd_args=(-q -T"$zstd_threads")
        if (( fast_compress )); then
            zstd_args+=(-1)
        fi
        zstd "${zstd_args[@]}" -c "$card" \
            | tee "$output/$image.zst.part.$$" \
            | sha256sum \
            | awk -v f="$image.zst" '{print $1 "  " f}' > "$output/$image.zst.sha256.part.$$"
    fi

    if (( ! no_raw )); then
        mv "$output/$image.part.$$" "$output/$image"
    fi
    if (( ! no_compress )); then
        mv "$output/$image.zst.part.$$" "$output/$image.zst"
        mv "$output/$image.zst.sha256.part.$$" "$output/$image.zst.sha256"
    fi
    log_phase "package:$profile" "$phase_start"
)

build_desktop_profile() {
    local profile=$1
    local phase_start=$SECONDS
    local card="$build/$module-$profile.img"
    local work_card="$work_root/$module-$profile.work.img"
    if [[ $disposable == 1 ]]; then
        mv "$build/$module-core.img" "$work_card"
    else
        cp --reflink=auto --sparse=always "$build/$module-core.img" "$work_card"
    fi
    run_guest "$profile" "$work_card"
    check_boot_partition "$work_card"
    mv "$work_card" "$card"
    log_phase "desktop:$profile" "$phase_start"
    package_image_output "$profile" "$card"
    if [[ $disposable == 1 ]]; then rm -f -- "$card"; fi
}

if (( host_only )); then
    stage_profiles=()
    if (( need_base_build )); then
        stage_profiles+=(base)
    fi
    if (( need_core_build && ! want_core )); then
        stage_profiles+=(core)
    fi
    stage_profiles+=("${profiles[@]}")

    for stage_profile in "${stage_profiles[@]}"; do
        phase_start=$SECONDS
        stage_img="$work_root/stage-$stage_profile.img"
        prepare_host_stage "$stage_profile" "$stage_img"
        e2fsck -fn "$stage_img"
        rm -f -- "$stage_img"
        log_phase "host-only:$stage_profile" "$phase_start"
    done
    log_phase "total" "$build_start"
    exit 0
fi

need_vm=0
if (( need_base_build || need_core_build || ${#desktop_profiles[@]} > 0 )); then
    need_vm=1
fi

host_prep_start=$SECONDS
if (( need_vm )); then
    download "$virt_url/vmlinuz-virt" "$build/vmlinuz-virt"
    download "$virt_url/initramfs-virt" "$build/initramfs-virt"
    download "$virt_url/modloop-virt" "$build/modloop-virt"
    prepare_payload_template
fi
if (( need_base_build )); then
    download "$base_url" "$build/$module-base-$base_tag.img.zst"
    download "$base_url.sha256" "$build/$module-base-$base_tag.img.zst.sha256"
    (cd "$build" && sha256sum -c <(awk -v f="$module-base-$base_tag.img.zst" '{print $1 "  " f}' "$module-base-$base_tag.img.zst.sha256"))
    if [[ ! -s $build/$module-base-$base_tag.img ]]; then
        zstd -d --sparse "$build/$module-base-$base_tag.img.zst" -o "$work_root/base.img"
        mv "$work_root/base.img" "$build/$module-base-$base_tag.img"
    fi
fi
log_phase "host-prep" "$host_prep_start"

if (( need_base_build )); then
    base_start=$SECONDS
    if [[ $module == cm4 ]]; then
        mkdir -p "$build/firmware"
        rm -f "$build/firmware/config.txt"
        mcopy -o -i "$build/$module-base-$base_tag.img@@1048576" ::config.txt "$build/firmware/"
        if [[ ! -s $build/firmware/bootcode.bin ]]; then
            "$repo/scripts/fix-boot-firmware.sh" --module cm4 "$build/firmware"
        fi
    fi
    if [[ $disposable == 1 ]]; then
        rm -f -- "$build/$module-base-$base_tag.img.zst"
        mv "$build/$module-base-$base_tag.img" "$work_root/$module-common.work.img"
    else
        cp --reflink=auto --sparse=always "$build/$module-base-$base_tag.img" "$work_root/$module-common.work.img"
    fi
    truncate -s "$image_size" "$work_root/$module-common.work.img"
    printf ', +\n' | sfdisk -N 2 --no-reread "$work_root/$module-common.work.img"
    if [[ $module == cm4 ]]; then
        mcopy -o -i "$work_root/$module-common.work.img@@1048576" \
            "$build/firmware/"*.elf "$build/firmware/"*.dat "$build/firmware/"*.bin ::
    fi
    run_guest base "$work_root/$module-common.work.img"
    publish_checkpoint "$work_root/$module-common.work.img" "$module-common" "$base_key"
    log_phase "base" "$base_start"
fi

if (( need_core_build )); then
    core_start=$SECONDS
    core_card="$work_root/$module-core.work.img"
    if [[ $disposable == 1 ]]; then
        mv "$build/$module-common.img" "$core_card"
    else
        cp --reflink=auto --sparse=always "$build/$module-common.img" "$core_card"
    fi
    truncate -s "$image_size" "$core_card"
    printf ', +\n' | sfdisk -N 2 --no-reread "$core_card"
    patch_boot_config "$core_card"
    run_guest core "$core_card"
    check_boot_partition "$core_card"
    publish_checkpoint "$core_card" "$module-core" "$core_key"
    log_phase "core" "$core_start"
fi

if (( want_core )); then
    package_image_output core "$build/$module-core.img"
    if [[ $disposable == 1 ]]; then rm -f -- "$build/$module-core.img"; fi
fi

if (( ${#desktop_profiles[@]} > 0 )); then
    if (( parallel_desktops && ! effective_parallel && ${#desktop_profiles[@]} > 1 )); then
        printf 'Note: --parallel disabled because UCONSOLE_SKIP_HOST_PREFETCH uses shared cache.img\n' >&2
    fi
    if (( effective_parallel )); then
        pids=()
        pid_profiles=()
        for profile in "${desktop_profiles[@]}"; do
            build_desktop_profile "$profile" &
            pids+=("$!")
            pid_profiles+=("$profile")
        done
        parallel_failed=0
        for i in "${!pids[@]}"; do
            if ! wait "${pids[$i]}"; then
                printf 'Desktop profile build failed: %s\n' "${pid_profiles[$i]}" >&2
                parallel_failed=1
            fi
        done
        if (( parallel_failed )); then
            exit 1
        fi
    else
        for profile in "${desktop_profiles[@]}"; do
            build_desktop_profile "$profile"
        done
    fi
fi

log_phase "total" "$build_start"

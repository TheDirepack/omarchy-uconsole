#!/usr/bin/env bash
# Exercise unsplit, split, checksum failure and missing-image cases.
set -euo pipefail
repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
mkdir "$work/images"
for module in cm4 cm5; do
    export UCONSOLE_MODULE="$module"
    for profile in core plasma-bigscreen niri-dux; do
        name="uconsole-$module-$profile.img.zst"
        head -c 4096 /dev/urandom | zstd -q -o "$work/images/$name"
        (cd "$work/images" && sha256sum "$name" > "$name.sha256")
    done
    bash "$repo/scripts/prepare-release-assets.sh" "$work/images" "$work/full-$module"
    (cd "$work/full-$module" && sha256sum -c ./*.img.zst.sha256)
    [[ $(find "$work/full-$module" -maxdepth 1 -name '*.img.zst' | wc -l) == 3 ]]
    RELEASE_PART_BYTES=1024 bash "$repo/scripts/prepare-release-assets.sh" "$work/images" "$work/split-$module"
    for profile in core plasma-bigscreen niri-dux; do
        name="uconsole-$module-$profile.img.zst"
        (
            cd "$work/split-$module"
            sha256sum -c "$name.parts.sha256"
            cat "$name".part-* > "$name"
            sha256sum -c "$name.sha256"
            zstd -t "$name"
        )
    done
    # A checksum for a different, intact image must not qualify Core.
    cp "$work/images/uconsole-$module-core.img.zst.sha256" "$work/original-$module.sha256"
    cp "$work/images/uconsole-$module-niri-dux.img.zst.sha256" \
        "$work/images/uconsole-$module-core.img.zst.sha256"
    if bash "$repo/scripts/prepare-release-assets.sh" "$work/images" "$work/wrong-file-$module" core; then
        echo "Checksum referencing another image accepted" >&2; exit 1
    fi
    # Even a correct digest must name the expected image.
    sed "s/core/niri-dux/" "$work/original-$module.sha256" > "$work/images/uconsole-$module-core.img.zst.sha256"
    if bash "$repo/scripts/prepare-release-assets.sh" "$work/images" "$work/wrong-name-$module" core; then
        echo "Checksum with wrong filename accepted" >&2; exit 1
    fi
    cp "$work/original-$module.sha256" "$work/images/uconsole-$module-core.img.zst.sha256"
    printf 'corrupt' >> "$work/images/uconsole-$module-core.img.zst"
    if bash "$repo/scripts/prepare-release-assets.sh" "$work/images" "$work/bad-$module"; then
        echo "Corrupt $module image accepted" >&2; exit 1
    fi
    rm "$work/images/uconsole-$module-core.img.zst"
    if bash "$repo/scripts/prepare-release-assets.sh" "$work/images" "$work/missing-$module"; then
        echo "Missing $module image accepted" >&2; exit 1
    fi
done
if UCONSOLE_MODULE=cm3 bash "$repo/scripts/prepare-release-assets.sh" "$work/images" "$work/invalid"; then
    echo "Invalid module accepted" >&2; exit 1
fi
echo "Release asset tests passed."

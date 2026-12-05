#!/usr/bin/env bash
# Stage verified release assets; GitHub requires each asset to be < 2 GiB.
set -euo pipefail
[[ $# -ge 2 ]] || { echo "Usage: $0 IMAGE_DIR ASSET_DIR [PROFILE...]" >&2; exit 2; }
module=${UCONSOLE_MODULE:-cm4}
case $module in cm4|cm5) ;; *) echo 'Invalid UCONSOLE_MODULE' >&2; exit 2 ;; esac
src=$(realpath "$1")
dest=$(realpath -m "$2")
limit=${RELEASE_PART_BYTES:-1992294400}
[[ $limit =~ ^[1-9][0-9]{0,9}$ ]] && (( limit < 2147483648 )) || {
    echo "Invalid RELEASE_PART_BYTES" >&2; exit 2;
}
shift 2
profiles=("$@")
if (( ${#profiles[@]} == 0 )); then profiles=(core plasma-bigscreen niri-dux); fi
mkdir "$dest"
for profile in "${profiles[@]}"; do
    case "$profile" in core|plasma-bigscreen|niri-dux) ;; *) exit 2 ;; esac
    name="uconsole-$module-$profile.img.zst"
    image="$src/$name"
    [[ -s $image && -s $image.sha256 ]]
    # Bind the supplied checksum to this exact image. Do not follow filenames
    # from the checksum file: a valid checksum for another file is not proof.
    expected=$(sha256sum "$image" | cut -d ' ' -f1)
    supplied=$(<"$image.sha256")
    if [[ $supplied != "$expected  $name" && $supplied != "$expected *$name" ]]; then
        printf 'Checksum or filename mismatch: %s\n' "$name" >&2
        exit 1
    fi
    # Emit normalized checksum for the exact original filename.
    printf '%s  %s\n' "$expected" "$name" > "$dest/$name.sha256"
    zstd -t "$image"
    if (( $(stat -c %s "$image") <= limit )); then
        ln "$image" "$dest/$name" || cp "$image" "$dest/$name"
    else
        split -b "$limit" -d -a 4 "$image" "$dest/$name.part-"
        (
            cd "$dest"
            sha256sum "$name".part-* > "$name.parts.sha256"
            sha256sum -c "$name.parts.sha256"
            actual=$(cat "$name".part-* | sha256sum | cut -d ' ' -f1)
            [[ $actual == "$expected" ]]
        )
    fi
done

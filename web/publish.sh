#!/bin/sh
# Copyright (C) 2026 David Dalcu. Part of super-real, AGPL-3.0 with a credit clause, see NOTICE.
# Publishes a finished build. Usage: publish.sh <staged folder> <site folder> [portrait] [data-groom]
# The files go into a new folder, and index.html, which names that folder, is replaced last. So a page never mixes two builds, nothing
# is ever half written, several builds can publish at once, and everything but index.html can be cached forever.
set -e
staged=$1 site=$2
version=$(basename "$staged") # zig names it after its content
grep -qs "$version" "$site/index.html" && exit
folder=$version-$$
mkdir -p "$site"
cp -R "$staged" "$site/$folder"
portrait=${3:-original}
download=
if [ "$portrait" = claudia ]; then
    # Fetch streams contain decoded file bytes even if HTTP compression hides the length.
    bytes=$(find "$staged" -type f ! -name groom-mobile.bin \( -name '*.bin' -o -name '*.wasm' -o -name '*.wav' -o -name '*.png' -o -name '*.jpg' -o -name '*.avif' -o -name '*.wgsl' \) \
        -exec wc -c {} \; | awk '{n += $1} END {printf "%.0f", n}')
    download=" data-download-bytes=\"$bytes\""
    # Each device downloads exactly one groom. Only the control counts differ.
    if [ -f "$staged/groom-mobile.bin" ]; then
        desktop=$(wc -c < "$staged/groom.bin")
        mobile=$(wc -c < "$staged/groom-mobile.bin")
        download="$download data-mobile-bytes=\"$((bytes - desktop + mobile))\""
    fi
fi
sed -e "s|<html lang=\"en\">|<html lang=\"en\" data-portrait=\"$portrait\"${4:+ $4}$download>|" -e "s|<base href=\"\">|<base href=\"$folder/\">|" "$staged/index.html" > "$site/.index.$$"
mv "$site/.index.$$" "$site/index.html"
# Pages that are still loading an older build keep their files for a while.
find "$site" -mindepth 1 -maxdepth 1 ! -name index.html ! -name "$folder" -mmin +2 -exec rm -r {} +

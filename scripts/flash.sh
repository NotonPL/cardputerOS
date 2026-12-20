#!/bin/bash
# Writes a Gh0st OS image to an SD card on macOS. Destroys what is on it.
#   scripts/flash.sh os/out/gh0st-release-YYYYMMDD.img.xz /dev/diskN
# Find N with `diskutil list`: the card is the external, physical disk.
set -euo pipefail

img=${1:?image .img.xz}
disk=${2:?disk, for example /dev/disk4}

if [ ! -f "$img" ]; then
    echo "image not found: $img" >&2
    exit 1
fi
case $disk in
    /dev/disk[0-9]*)
        number=${disk#/dev/disk}
        case $number in
            '' | *[!0-9]*) echo "expected a whole /dev/diskN, not a partition: $disk" >&2; exit 1 ;;
        esac
        ;;
    *) echo "expected /dev/diskN, got $disk" >&2; exit 1 ;;
esac

# Refuse a truncated or damaged archive before unmounting or writing anything.
xz -t -- "$img" || {
    echo "image archive is damaged: $img" >&2
    exit 1
}
# Releases ship a sibling SHA-256 file. Check the image if that file is present.
sums=${img%.img.xz}.sha256
if [ -f "$sums" ]; then
    name=$(basename "$img")
    expected=$(awk -v name="$name" '$2 == name || $2 == "*" name { print $1; exit }' "$sums")
    if [ -z "$expected" ]; then
        echo "no checksum for $name in $sums" >&2
        exit 1
    fi
    actual=$(shasum -a 256 "$img" | awk '{print $1}')
    if [ "$actual" != "$expected" ]; then
        echo "SHA-256 mismatch for $img" >&2
        exit 1
    fi
fi

info=$(diskutil info "$disk")
printf '%s\n' "$info" | grep -qE 'Device Location: +External|Removable Media: +Removable' || {
    echo "$disk is not an external or removable disk; refusing" >&2
    exit 1
}
printf '%s\n' "$info" | grep -E 'Device / Media Name|Disk Size'
printf 'Erase %s and write %s? Type yes: ' "$disk" "$(basename "$img")"
read -r answer
[ "$answer" = yes ] || exit 1
diskutil unmountDisk "$disk"
# pipefail and the archive preflight prevent a failed decompressor from
# being mistaken for a successful, truncated write by dd.
xz -dc -- "$img" | sudo dd of="/dev/rdisk$number" bs=4m
sync
diskutil eject "$disk"
echo "done: $img on $disk"

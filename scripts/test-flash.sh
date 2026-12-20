#!/bin/bash
# Safe, host-only tests for flash.sh. diskutil and sudo are mocked; no device
# path is opened. Run with: scripts/test-flash.sh
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin"

cat > "$tmp/bin/diskutil" <<'SH'
#!/bin/sh
case "$1" in
    info)
        case ${FLASH_DEVICE_KIND:-external} in
            external) printf 'Device Location: External\nDevice / Media Name: Test SD\nDisk Size: 1 GB\n' ;;
            internal) printf 'Device Location: Internal\nDevice / Media Name: System Disk\nDisk Size: 1 GB\n' ;;
        esac
        ;;
    unmountDisk | eject) printf '%s\n' "$1" >> "$FLASH_LOG" ;;
    *) exit 2 ;;
esac
SH
cat > "$tmp/bin/sudo" <<'SH'
#!/bin/sh
[ "$1" = dd ] || exit 2
cat > "$FLASH_TARGET"
SH
chmod +x "$tmp/bin/diskutil" "$tmp/bin/sudo"
printf 'test image payload\n' > "$tmp/payload"
xz -c "$tmp/payload" > "$tmp/test.img.xz"
(cd "$tmp" && shasum -a 256 test.img.xz > test.sha256)

run_flash() {
    local target=$1 device=$2 kind=${3:-external}
    FLASH_LOG="$tmp/$target.events" \
    FLASH_TARGET="$tmp/$target.out" \
    FLASH_DEVICE_KIND="$kind" \
    PATH="$tmp/bin:/usr/bin:/bin" \
        bash -c 'printf "yes\\n" | "$1" "$2" "$3"' _ "$root/scripts/flash.sh" "$tmp/test.img.xz" "$device"
}

run_flash valid /dev/disk4 > "$tmp/valid.log"
cmp "$tmp/payload" "$tmp/valid.out"
grep -qx unmountDisk "$tmp/valid.events"
grep -qx eject "$tmp/valid.events"

# A bad checksum is caught before the destructive unmount/write stage.
printf '0000  test.img.xz\n' > "$tmp/test.sha256"
if run_flash checksum /dev/disk4 > /dev/null 2>&1; then
    echo 'flash accepted a bad checksum' >&2
    exit 1
fi
test ! -e "$tmp/checksum.events"

# A damaged archive and a partition path are both refused before unmount.
rm -f "$tmp/test.sha256"
printf 'bad trailer' >> "$tmp/test.img.xz"
if run_flash corrupt /dev/disk4 > /dev/null 2>&1; then
    echo 'flash accepted a damaged xz archive' >&2
    exit 1
fi
test ! -e "$tmp/corrupt.events"
if run_flash partition /dev/disk4s1 > /dev/null 2>&1; then
    echo 'flash accepted a partition path' >&2
    exit 1
fi
test ! -e "$tmp/partition.events"

# An internal disk is also refused before unmount.
if run_flash internal /dev/disk4 internal > /dev/null 2>&1; then
    echo 'flash accepted an internal disk' >&2
    exit 1
fi
test ! -e "$tmp/internal.events"
echo 'flash safety checks passed'

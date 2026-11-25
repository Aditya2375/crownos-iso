#!/usr/bin/env bash
# Tests the roots that a rollback replaces: the initramfs hook crownos-recover
# marks each recovered copy, and crownos-replaced-roots deletes the replaced
# roots. It runs the real hook under busybox ash on a loop btrfs image with the
# subvolume layout of crownos-installer. snapper is a stub that deletes the
# snapshot the way snapper does.
#
#   tests/rollback-roots.sh
#
# Needs root, a loop device and the tools btrfs, busybox, mkfs.btrfs, losetup,
# findmnt (CI: the privileged archlinux container of the rollback-roots job).

set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck source=scripts/lib.sh
source "$root/scripts/lib.sh"
((EUID == 0)) || die "run it as root"
require_tools btrfs busybox mkfs.btrfs losetup findmnt mount umount

hook=$root/packaging/boot/initcpio/hooks/crownos-recover
roots_tool=$root/packaging/boot/bin/crownos-replaced-roots
work=$(mktemp -d)
image=$work/disk.img
top=$work/top
system=$work/system
stubs=$work/stubs
applets=$work/applets
failures=0
loop_device=''

export CROWNOS_ROOTS_MOUNT=$work/roots
export CROWNOS_ROLLBACK_CONF=$work/crownos-rollback.conf

unmount_everything() {
    local target
    while read -r target; do
        umount -- "$target" 2>/dev/null || true
    done < <(findmnt -rn -o TARGET | grep -F -- "$work/" | sort -r)
}

cleanup() {
    unmount_everything
    [[ -z $loop_device ]] || losetup -d "$loop_device" || true
    rm -rf -- "$work" /crownos-top
}
trap cleanup EXIT

check() {
    local description=$1
    shift
    if "$@"; then
        printf 'ok: %s\n' "$description"
    else
        printf 'FAIL: %s\n' "$description"
        failures=$((failures + 1))
    fi
}

mkdir -p "$stubs" "$applets" "$top" "$system"
busybox --install -s "$applets"
cat >"$stubs/snapper" <<'STUB'
#!/usr/bin/env bash
[[ $* == '--no-dbus -c root delete '* ]] || exit 64
number=${*: -1}
btrfs subvolume delete -- "$CROWNOS_ROOTS_MOUNT/@snapshots/$number/snapshot" >/dev/null
rm -rf -- "$CROWNOS_ROOTS_MOUNT/@snapshots/$number"
STUB
chmod +x "$stubs/snapper"
cat >"$stubs/failing-btrfs-show" <<'STUB'
#!/usr/bin/env bash
if [[ ${1:-} == subvolume && ${2:-} == show ]]; then exit 1; fi
exec "$REAL_BTRFS" "$@"
STUB
chmod +x "$stubs/failing-btrfs-show"
mkdir "$work/failing-bin"
ln -s "$stubs/failing-btrfs-show" "$work/failing-bin/btrfs"

truncate -s 1G "$image"
loop_device=$(losetup --find --show "$image")
export CROWNOS_ROOT_DEVICE=$loop_device

fresh_filesystem() {
    unmount_everything
    mkfs.btrfs -q -f "$loop_device"
    mount -t btrfs -o subvolid=5 "$loop_device" "$top"
    local name
    for name in @ @home @snapshots; do btrfs subvolume create "$top/$name" >/dev/null; done
    mkdir -p "$top/@/var/lib"
    btrfs subvolume create "$top/@/var/lib/machines" >/dev/null
    btrfs subvolume set-default "$top/@" >/dev/null
    : >"$CROWNOS_ROLLBACK_CONF"
}

default_root() { btrfs subvolume get-default "$top" | sed -n 's/.* path //p'; }

uuid_of() { btrfs subvolume show "$top/$1" | awk '$1 == "UUID:" { print $2 }'; }

boot_default_system() {
    local mounted
    while read -r mounted; do umount -- "$mounted"; done < <(findmnt -rn -o TARGET | grep -F -- "$system" | sort -r)
    mount -t btrfs "$loop_device" "$system"
}

# What snapper makes before an update: a read-only snapshot of the running root
# with the crownos-rollback key, named by the boot entry.
take_rollback_snapshot() {
    local number=$1
    mkdir -p "$top/@snapshots/$number"
    btrfs subvolume snapshot -r "$top/$(default_root)" "$top/@snapshots/$number/snapshot" >/dev/null
    cat >"$top/@snapshots/$number/info.xml" <<INFO
<?xml version="1.0"?>
<snapshot>
  <type>single</type>
  <num>$number</num>
  <description>CrownOS before update</description>
  <userdata>
    <key>crownos-rollback</key>
    <value>0.2.0</value>
  </userdata>
</snapshot>
INFO
    echo "options \"root=PARTUUID=abc rw crownos.recover=$number\"" >"$CROWNOS_ROLLBACK_CONF"
}

run_hook() {
    rm -f /run/crownos-recovered
    # shellcheck disable=SC2016
    PATH="${HOOK_PATH_PREFIX:-}$applets:$PATH" LOOP_DEVICE=$loop_device busybox ash -c '
        . "$1"
        err() { echo "$*" >&2; }
        msg() { echo "$*"; }
        resolve_device() { echo "$LOOP_DEVICE"; }
        modprobe() { :; }
        root=ignored
        crownos_recover "$2"' hook "$hook" "$1" >/dev/null
}

roll_back_to() {
    run_hook "$1"
    boot_default_system
}

roots_output() { PATH="$stubs:$PATH" "$roots_tool" "$@"; }

exists() { [[ -d $top/$1 ]]; }
is_listed() { roots_output list | grep -q "^$1"$'\t'"$2"$'\t'"$3"; }
is_not_listed() { ! roots_output list | grep -q "^$1"$'\t'; }
holds_text() { grep -qF -- "$2" "$top/$1"; }

install_two_rollbacks() {
    fresh_filesystem
    boot_default_system
    take_rollback_snapshot 1
    roll_back_to 1
    take_rollback_snapshot 3
    roll_back_to 3
}

first_rollback_leaves_a_marked_root() {
    fresh_filesystem
    boot_default_system
    take_rollback_snapshot 1
    local replaced_uuid
    replaced_uuid=$(uuid_of @)
    roll_back_to 1
    check "the first rollback makes copy 2 the default" [ "$(default_root)" = @snapshots/2/snapshot ]
    check "the hook records the snapshot it recovered from" holds_text @snapshots/2/info.xml '<value>1</value>'
    check "the hook records @ as the replaced root" holds_text @snapshots/2/info.xml '<value>@</value>'
    check "the hook records the UUID of @" holds_text @snapshots/2/info.xml "<value>$replaced_uuid</value>"
    check "the hook leaves the marker for the finish service" test -e /run/crownos-recovered
    check "list names @ as replaced" is_listed @ marked delete
    roots_output prune --keep 1
    check "keep 1 leaves the newest replaced root" exists @
    roots_output prune --keep 0
    check "keep 0 deletes @ with its empty nested subvolume" test ! -e "$top/@"
    check "keep 0 leaves @home" exists @home
    check "keep 0 leaves the snapshot of the rollback" exists @snapshots/1/snapshot
    check "keep 0 leaves the running root" exists @snapshots/2/snapshot
}

second_rollback_marks_the_copy() {
    install_two_rollbacks
    check "the second rollback makes copy 4 the default" [ "$(default_root)" = @snapshots/4/snapshot ]
    check "the hook records the copy it replaced" holds_text @snapshots/4/info.xml '<value>@snapshots/2/snapshot</value>'
    check "list names @ as replaced" is_listed @ marked delete
    check "list names the copy as replaced" is_listed @snapshots/2/snapshot marked delete
    roots_output prune --keep 1
    check "keep 1 deletes the older replaced root" test ! -e "$top/@"
    check "keep 1 leaves the newest replaced root" exists @snapshots/2/snapshot
    roots_output prune --keep 0
    check "keep 0 deletes the copy through snapper" test ! -e "$top/@snapshots/2"
    check "keep 0 leaves the rollback snapshots" exists @snapshots/3/snapshot
    check "keep 0 leaves the running root" exists @snapshots/4/snapshot
    check "keep 0 leaves the other subvolumes" exists @snapshots
}

roots_without_markers_are_found() {
    install_two_rollbacks
    sed -i '/<userdata>/,/<\/userdata>/d' "$top/@snapshots/2/info.xml" "$top/@snapshots/4/info.xml"
    check "an unmarked @ is listed" is_listed @ unmarked delete
    check "an unmarked copy is listed" is_listed @snapshots/2/snapshot unmarked delete
    roots_output prune --keep 0
    check "an unmarked @ is deleted" test ! -e "$top/@"
    check "an unmarked copy is deleted" test ! -e "$top/@snapshots/2"
}

a_root_that_is_mounted_stays() {
    install_two_rollbacks
    mkdir "$work/extra"
    mount -t btrfs -o subvol=@ "$loop_device" "$work/extra"
    check "a mounted root is refused" is_listed @ marked 'keep: it is mounted'
    roots_output prune --keep 0
    check "a mounted root is not deleted" exists @
    umount "$work/extra"
}

a_read_only_root_stays() {
    install_two_rollbacks
    btrfs property set -ts "$top/@" ro true
    check "a read-only root is refused" is_listed @ marked 'keep: it is read-only'
    roots_output prune --keep 0
    check "a read-only root is not deleted" exists @
}

a_root_with_a_foreign_nested_subvolume_stays() {
    install_two_rollbacks
    btrfs subvolume create "$top/@/foreign" >/dev/null
    check "a nested subvolume is refused" is_listed @ marked 'keep: it holds nested subvolumes'
    roots_output prune --keep 0
    check "a root with a nested subvolume is not deleted" exists @
    install_two_rollbacks
    echo data >"$top/@/var/lib/machines/image"
    check "a non-empty machines subvolume is refused" is_listed @ marked 'keep: it holds nested subvolumes'
}

a_recreated_at_is_not_the_replaced_root() {
    install_two_rollbacks
    btrfs subvolume delete "$top/@/var/lib/machines" "$top/@" >/dev/null
    btrfs subvolume create "$top/@" >/dev/null
    check "a root with another UUID is not listed" is_not_listed @
    roots_output prune --keep 0
    check "a root with another UUID is not deleted" exists @
}

snapshots_of_other_origin_stay() {
    install_two_rollbacks
    mkdir -p "$top/@snapshots/9" "$top/@snapshots/8"
    btrfs subvolume snapshot "$top/@home" "$top/@snapshots/9/snapshot" >/dev/null
    printf '<snapshot><num>9</num><description>important</description></snapshot>\n' >"$top/@snapshots/9/info.xml"
    btrfs subvolume snapshot "$top/@home" "$top/@snapshots/8/snapshot" >/dev/null
    printf '<snapshot><num>8</num><description>Recovered from snapshot 1</description><userdata><key>crownos-rollback</key><value>1</value></userdata></snapshot>\n' \
        >"$top/@snapshots/8/info.xml"
    check "a snapshot that the hook did not make is not listed" is_not_listed @snapshots/9/snapshot
    check "a snapshot with the crownos-rollback key is refused" is_listed @snapshots/8/snapshot unmarked 'keep: it is a rollback snapshot'
    echo "options \"crownos.recover=2\"" >"$CROWNOS_ROLLBACK_CONF"
    check "the snapshot of the boot entry is refused" is_listed @snapshots/2/snapshot marked 'keep: the rollback boot entry names it'
    roots_output prune --keep 0
    check "the other snapshots are not deleted" exists @snapshots/9/snapshot
    check "the rollback snapshot is not deleted" exists @snapshots/8/snapshot
    check "the snapshot of the boot entry is not deleted" exists @snapshots/2/snapshot
}

a_snapshot_that_snapper_made_stays() {
    fresh_filesystem
    boot_default_system
    take_rollback_snapshot 1
    mkdir "$top/@snapshots/5"
    btrfs subvolume snapshot "$top/@" "$top/@snapshots/5/snapshot" >/dev/null
    printf '<snapshot><num>5</num><description>snapper rollback</description></snapshot>\n' >"$top/@snapshots/5/info.xml"
    btrfs subvolume set-default "$top/@snapshots/5/snapshot" >/dev/null
    boot_default_system
    take_rollback_snapshot 6
    roll_back_to 6
    check "the hook marks the root that snapper made" holds_text @snapshots/7/info.xml '<value>@snapshots/5/snapshot</value>'
    check "a marked snapshot that the hook did not make is refused" is_listed @snapshots/5/snapshot marked 'keep: the hook did not make it'
    roots_output prune --keep 0
    check "a marked snapshot that the hook did not make is not deleted" exists @snapshots/5/snapshot
}

the_default_is_never_listed() {
    install_two_rollbacks
    check "the default root is not listed" is_not_listed "$(default_root)"
}

a_failed_marker_does_not_stop_the_rollback() {
    fresh_filesystem
    boot_default_system
    take_rollback_snapshot 1
    REAL_BTRFS=$(command -v btrfs) HOOK_PATH_PREFIX=$work/failing-bin: roll_back_to 1
    check "the rollback happens without the UUID" [ "$(default_root)" = @snapshots/2/snapshot ]
    check "the copy keeps its description" holds_text @snapshots/2/info.xml 'Recovered from snapshot 1'
    check "the copy has no UUID marker" test -z "$(grep -F crownos-replaced-uuid "$top/@snapshots/2/info.xml" || true)"
    check "the replaced root is still found" is_listed @ unmarked delete
}

first_rollback_leaves_a_marked_root
second_rollback_marks_the_copy
roots_without_markers_are_found
a_root_that_is_mounted_stays
a_read_only_root_stays
a_root_with_a_foreign_nested_subvolume_stays
a_recreated_at_is_not_the_replaced_root
snapshots_of_other_origin_stay
a_snapshot_that_snapper_made_stays
the_default_is_never_listed
a_failed_marker_does_not_stop_the_rollback

((failures == 0)) || die "$failures checks failed"
echo "every check passed"

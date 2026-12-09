#!/usr/bin/env bash
# CrownOS 0.6.0 moves a 0.5.0 system from the CachyOS repositories and the
# linux-cachyos kernel to the Arch Linux repositories and the linux kernel.
# The crownos-updated of 0.5.0 runs this script after the pacman upgrade, when
# the rollback snapshot and the rollback entry for 0.5.0 exist. Each step is
# safe to run again.

set -euo pipefail
export LC_ALL=C

legacy=linux-cachyos
esp=/efi
crownos_dir=$esp/EFI/CrownOS
refind_dir=$esp/EFI/refind
refind_conf=$refind_dir/refind.conf
refind_conf_before=$refind_dir/refind-before-arch.conf
rollback_conf=$refind_dir/crownos-rollback.conf
pacman_conf=/etc/pacman.conf
recover_drop_in=etc/systemd/system/crownos-recover-finish.service.d/50-refind-before-arch.conf
legacy_packages=(
    linux-cachyos linux-cachyos-headers linux-cachyos-nvidia-open
    nvidia-580xx-dkms nvidia-580xx-utils lib32-nvidia-580xx-utils
    cachyos-keyring cachyos-mirrorlist cachyos-v3-mirrorlist cachyos-v4-mirrorlist
)

say() { printf 'post-update: %s\n' "$*"; }

installed() { pacman -Q -- "$1" >/dev/null 2>&1; }

has_cachyos_repositories() { grep -q '^cachyos' < <(pacman-conf --repo-list); }

boots_legacy_kernel() { grep -q "vmlinuz-$legacy\$" "$refind_conf"; }

if ! installed "$legacy" && ! has_cachyos_repositories && ! boots_legacy_kernel; then
    exit 0
fi

# The rollback to 0.5.0 restores the root and the linux-cachyos pair, but not
# refind.conf on the EFI partition. A drop-in in the rollback snapshot puts
# the 0.5.0 refind.conf back when that rollback boots.
prepare_rollback() {
    local snapshot root
    [[ -e $refind_conf_before ]] || ! boots_legacy_kernel || cp -- "$refind_conf" "$refind_conf_before"
    rm -f -- "/$recover_drop_in"
    snapshot=$(grep -o 'crownos\.recover=[0-9]*' "$rollback_conf" | head -n 1 | cut -d= -f2) || true
    root=/.snapshots/$snapshot/snapshot
    if [[ -z $snapshot || ! -d $root ]] || ! grep -q "vmlinuz-$legacy\$" "$rollback_conf"; then
        say "no rollback snapshot of CrownOS 0.5.0; skipping its refind.conf restore"
        return 0
    fi
    [[ -e $root/$recover_drop_in ]] && return 0
    local written=0
    if btrfs property set -ts "$root" ro false; then
        printf '[Service]\nExecStartPost=/usr/bin/cp -- %s %s\n' "$refind_conf_before" "$refind_conf" |
            install -Dm644 /dev/stdin "$root/$recover_drop_in" && written=1
        btrfs property set -ts "$root" ro true || written=0
    fi
    ((written)) ||
        say "warning: after a rollback to 0.5.0, hold Space at start and select the rollback entry"
}

# Removes the [cachyos*] sections. Installed systems list Architecture with
# the CachyOS targets, for example x86_64 x86_64_v3.
use_arch_repositories() {
    local cleaned
    cleaned=$(awk '
        /^[[:space:]]*\[/ {
            section = $0
            sub(/^[[:space:]]*\[/, "", section)
            sub(/\].*$/, "", section)
        }
        section ~ /^cachyos/ { next }
        section == "options" && /^[[:space:]]*Architecture[[:space:]]*=/ { print "Architecture = x86_64"; next }
        { print }
    ' "$pacman_conf")
    [[ $cleaned == "$(<"$pacman_conf")" ]] && return 0
    printf '%s\n' "$cleaned" >"$pacman_conf.new"
    mv -f -- "$pacman_conf.new" "$pacman_conf"
}

# A small EFI partition, such as the 100 MiB one of Windows, cannot hold the
# old and the new pair next to the rollback pair. The old current pair is not
# needed: the rollback entry boots its own copy.
make_room_for_linux() {
    local pair=("$crownos_dir/vmlinuz-$legacy" "$crownos_dir/initramfs-$legacy.img") needed available
    [[ -e ${pair[0]} ]] || return 0
    needed=$(du -cb -- "${pair[@]}" 2>/dev/null | tail -n 1 | cut -f 1)
    available=$(df --output=avail -B1 -- "$esp" | tail -n 1 | tr -d ' ')
    if ((available < needed * 3 / 2)); then
        say "removing the old kernel from the EFI partition to make room"
        rm -f -- "${pair[@]}"
    fi
}

graphics_packages() {
    if installed linux-cachyos-nvidia-open; then
        echo nvidia-open nvidia-utils lib32-nvidia-utils
    elif installed nvidia-580xx-utils; then
        echo vulkan-nouveau lib32-vulkan-nouveau
    fi
}

install_linux() {
    local graphics
    read -ra graphics <<<"$(graphics_packages)"
    install -Dm644 /dev/stdin /etc/mkinitcpio.d/linux.preset <<EOF
ALL_kver="/boot/vmlinuz-linux"
PRESETS=('default')
default_image="$crownos_dir/initramfs-linux.img"
EOF
    make_room_for_linux
    pacman -Syu --needed --noconfirm -- linux "${graphics[@]}"
    mkinitcpio -p linux
    crownos-esp-kernel install
    [[ -s $crownos_dir/vmlinuz-linux && -s $crownos_dir/initramfs-linux.img ]] ||
        { say "the linux kernel is missing from the EFI partition"; exit 1; }
}

boot_linux() {
    sed -E "s@(/EFI/CrownOS/vmlinuz-)$legacy\$@\\1linux@; s@(/EFI/CrownOS/initramfs-)$legacy([.]img)\$@\\1linux\\2@" \
        "$refind_conf" >"$refind_conf.new"
    mv -f -- "$refind_conf.new" "$refind_conf"
}

remove_legacy_packages() {
    local package present=()
    for package in "${legacy_packages[@]}"; do
        if installed "$package"; then present+=("$package"); fi
    done
    ((${#present[@]} == 0)) || pacman -Rdd --noconfirm -- "${present[@]}"
    rm -f -- "$crownos_dir/vmlinuz-$legacy" "$crownos_dir/initramfs-$legacy.img" \
        "/etc/mkinitcpio.d/$legacy.preset.pacsave" /var/lib/pacman/sync/cachyos*
    # The NVIDIA 580 driver blacklisted Nouveau in the first initramfs.
    mkinitcpio -p linux
}

# Packages that CachyOS built with a higher version than Arch stay until Arch
# passes them. A failure here leaves a working system, so it does not fail the
# update.
prefer_arch_builds() {
    pacman -Suu --noconfirm || say "some packages still come from CachyOS; the next updates replace them"
}

prepare_rollback
use_arch_repositories
install_linux
boot_linux
remove_legacy_packages
prefer_arch_builds
say "CrownOS now uses the Arch Linux kernel and repositories"

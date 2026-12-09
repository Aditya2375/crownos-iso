# Kernel

CrownOS uses `linux`, the kernel of Arch Linux, on the live image and on
installed systems. The installer adds `nvidia-open` for NVIDIA GPUs of the
Turing generation and later. Older NVIDIA GPUs use Nouveau.

Run `pacman -Q linux` to see the installed package and `uname -r` to see the
running kernel. Restart after a kernel update.

## What the kernel must have

- **Android apps:** the binder driver. Arch builds the Rust binder in
  (`CONFIG_ANDROID_BINDER_IPC_RUST=y`) with binderfs, and Linux 7.4 keeps only
  the Rust binder. `crownos-android-setup prepare-container` makes the binder
  nodes before each container start.
- **Gaming:** `ntsync` (a module), sched-ext for `scx_loader`, and the dmem
  cgroup controller for `dmemcg-booster`.

Check the kernel configuration of a new major version before a release build:
`zgrep -E 'BINDER|NTSYNC|SCHED_CLASS_EXT|CGROUP_DMEM' /proc/config.gz`.

## Files that name the kernel

Change these together:

- `packages/system.list` and `packages/drivers.list`;
- `profile/airootfs/etc/mkinitcpio.d/linux.preset`;
- `profile/efiboot/loader/entries/01-crownos.conf`;
- the `vmlinuz-` and `initramfs-` names in `scripts/install-test.sh`;
- `packaging/boot/` (`crownos-esp-kernel` and its pacman hook);
- crownos-installer `base::KERNEL` and crownos-update `rollback/stanza.rs`.

## The move from linux-cachyos

CrownOS 0.5.0 used `linux-cachyos` and the CachyOS repositories.
`releases/0.6.0/post-update.sh` moves an installed system to `linux` and the
Arch repositories during the update to 0.6.0. It also writes a drop-in into the
0.5.0 rollback snapshot, so a rollback to 0.5.0 puts back the 0.5.0
`refind.conf`. `95-crownos-esp-kernel-cachyos.hook` keeps the
`linux-cachyos` pair on the EFI partition current until the move.

Testing builds do not have a post-update script. On a testing system that
still uses `linux-cachyos`, run the script yourself:
`sudo bash releases/0.6.0/post-update.sh`.

## Highlights

- **CrownOS now runs on Arch Linux packages only.** The kernel is `linux`, the Arch Linux kernel, and all system packages come from the Arch Linux repositories (`core`, `extra`, `multilib`) and the CrownOS repository. The CachyOS repositories and the `linux-cachyos` kernel are removed. `yay` is still installed: CrownOS now builds it from its source.
- **NVIDIA.** GeForce RTX 20 and newer GPUs (Turing and later) use the open NVIDIA driver, `nvidia-open`. Older NVIDIA GPUs (GeForce GTX 900, GTX 10 series and similar) use the open Nouveau driver, because Arch Linux no longer packages the NVIDIA 580 driver.
- **Gaming.** The installer has a Gaming option. It installs Steam, Lutris, gamescope, MangoHud and GameMode when the computer is online. A Steam Game Mode entry in the launcher restarts the session into Steam in fullscreen. Controllers work through the Steam controller rules, and CrownOS loads `ntsync` for Proton and Wine.
- **Scheduling and memory.** `scx_loader` is installed and enabled, so you can select a sched-ext CPU scheduler. `dmemcg-booster` keeps the video memory of the app in front.
- **Bitwarden.** The Bitwarden app is installed, with its extension for Chromium. `rbw` gives git a password helper, and `ssh` uses the SSH agent of the Bitwarden app when it runs.

## Update from CrownOS 0.5.0

System Updates moves your computer to the Arch Linux kernel and repositories. You do not need to run a command.

1. Connect the computer to a charger and to the Internet.
2. Open Settings, then System Updates, and install CrownOS 0.6.0. This update takes longer than usual: after the normal update, CrownOS installs the `linux` kernel and replaces packages that CachyOS built with the Arch Linux packages.
3. Restart the computer when System Updates tells you to.

After the restart, `uname -r` shows a kernel that ends in `-arch1-1`, and `/etc/pacman.conf` has no `[cachyos]` section.

If your computer has an older NVIDIA GPU, the display now uses Nouveau and games run slower. To use the NVIDIA 580 driver again, install it from the AUR: `yay -S linux-headers nvidia-580xx-dkms nvidia-580xx-utils lib32-nvidia-580xx-utils`, then restart.

Packages that you installed from the CachyOS repositories yourself, and that Arch Linux does not have, stay installed but get no more updates. Run `pacman -Qm` to see them. Remove them, or install them from the AUR with `yay`.

If the update fails, or if the computer does not start correctly after the update, hold Space while the computer starts and select **Rollback to CrownOS 0.5.0**. This puts back CrownOS 0.5.0 with the CachyOS kernel.

The update restarts the computer.

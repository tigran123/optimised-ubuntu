# Ubuntu 26.04 Public Image — v1.4

A ready-to-boot Ubuntu 26.04 LTS desktop, tuned for speed rather than for
caution. It holds no user accounts and no personal data: you create your own
account the first time it boots. It is a personal project, not an official
Ubuntu release, and is not endorsed by Canonical (Ubuntu is their trademark).

## Disclaimer — read this first

- **No warranty.** The image is provided "as is", without warranty of any kind.
  You use it entirely at your own risk, and the author accepts no liability for
  anything that results: lost data, a machine that will not boot, damaged
  hardware, security breaches or anything else.
- **Writing it erases the target disk.** Everything on the disk you write it to
  is destroyed, partitions included. Double-check which disk you choose.
- **It trades security for speed on purpose** (see
  [Different from stock Ubuntu](#different-from-stock-ubuntu)). Deciding
  whether those trade-offs suit your machine and how you use it is your
  responsibility.
- **Third-party software comes under its own licence.** That includes Google
  Chrome, the NVIDIA driver and the NordVPN client, and by using them you
  accept those licences.

## What you need

- A 64-bit PC (x86-64). Both UEFI and legacy BIOS work.
- **A disk of at least 14 GiB** (15,032,385,536 bytes), which any disk sold as
  16 GB has: an internal disk, a USB stick or a microSD card behind a USB
  adapter. The image fills the whole disk at first boot, so a bigger disk is
  simply more space, unless you
  [keep part of it for data](#keeping-part-of-the-disk-for-data).
- **Secure Boot turned off** in the firmware setup, if your machine has it.
  The image's boot loader is not signed.

## Files

| File | |
|---|---|
| `Ubuntu-26-Public-v1.4.img.xz` | the image to write to a disk, 3.8 GB compressed (14 GiB written) |
| `Ubuntu-26-Public-v1.4.vdi.xz` | the same system as a VirtualBox disk, 3.8 GB compressed, to try it in a virtual machine first ([below](#trying-it-in-virtualbox)) |
| `*.sha256` | a checksum for each |

You need only one of the two. Check the download before using it, by
comparing the hash these commands print with the one in its `.sha256` file:
- **Linux:** `sha256sum -c --ignore-missing Ubuntu-26-Public-v1.4.*.sha256`
  checks every file you downloaded and does the comparing for you;
- **macOS:** `shasum -a 256 Ubuntu-26-Public-v1.4.*.xz`;
- **Windows:** `certutil -hashfile Ubuntu-26-Public-v1.4.img.xz SHA256` (or the
  `.vdi.xz`).

## Writing the image

You don't need to decompress it first: every method below reads the `.img.xz`
as it is and decompresses it on the fly as it writes. Whichever you use, the
target is the **whole disk**, not a partition on it.

- **Linux, GNOME Disks:** select the target disk, then ⋮ → *Restore Disk
  Image…* → choose the `.img.xz` → *Start Restoring*.
- **Linux, command line:** find the disk with `lsblk` first.
  ```bash
  xzcat Ubuntu-26-Public-v1.4.img.xz | sudo dd of=/dev/sdX bs=4M conv=fsync status=progress
  ```
- **Windows and macOS:** use [balenaEtcher](https://etcher.balena.io/): *Flash from
  file* → choose the `.img.xz` → *Select target* → *Flash!*
- **Any of the three:** [Raspberry Pi Imager](https://www.raspberrypi.com/software/)
  also works. Choose *Operating System* → *Use custom* → the `.img.xz`, then
  the disk under *Storage*. If it offers to customise the OS, decline: those
  settings are for Raspberry Pi OS.
- **macOS, command line:** this needs `xz` from Homebrew (`brew install xz`).
  Find the disk with `diskutil list`; `/dev/rdiskN` is its raw node, which is
  faster than `/dev/diskN`.
  ```bash
  diskutil unmountDisk /dev/diskN
  xzcat Ubuntu-26-Public-v1.4.img.xz | sudo dd of=/dev/rdiskN bs=4m
  ```

### Keeping part of the disk for data

On a disk bigger than the image, you can set aside the end of the disk as an
exFAT partition that Windows, macOS, phones and tablets can read. The same USB
stick then boots the system and carries your files. Do this **after writing
the image and before its first boot**. The first boot grows the system up to
the next partition, or to the end of the disk if there is none.

On Linux, with `/dev/sdX` the disk you have just written (the commands come
from the `gdisk` and `exfatprogs` packages):

```bash
sudo sgdisk -e -n 4:-38G:0 -t 4:0700 -c 4:DATA /dev/sdX
sudo mkfs.exfat -L DATA /dev/sdX4
sudo eject /dev/sdX
```

- `-e` moves the backup copy of the partition table to the end of the disk.
  Writing the image leaves it at the 14 GiB mark, and until it moves, nothing
  beyond that point can be partitioned.
- `-n 4:-38G:0` makes the last 38 GiB of the disk into partition 4. The system
  gets the rest, minus 258 MiB for its boot partitions. On a 58.6 GiB stick
  (sold as 64 GB), that leaves it about 20.3 GiB. You can pick another size,
  but leave the system room to grow: it already uses about 9 GiB.
- `-t 4:0700` sets the partition type to "Microsoft basic data", the type
  Windows, macOS and Android look for. Android shows only partitions of this
  type, so a phone sees DATA and none of the system's partitions.

`lsblk /dev/sdX` should then list four partitions, the last one `exfat`. In
the running system, DATA appears in Files like any USB drive. Windows shows it
from Windows 10 version 1703 onwards. Whether a phone or tablet reads exFAT
depends on its maker, so test the ones you plan to use.

If the disk has already booted, the system fills it. Making space then means
shrinking the system's filesystem from another computer.

## Trying it in VirtualBox

The `.vdi.xz` is the same system, unbooted, as a VirtualBox disk.
1. **Decompress it first:** VirtualBox cannot read `.xz`.
   - Linux and macOS: `xz -dk Ubuntu-26-Public-v1.4.vdi.xz`
   - Windows: 7-Zip → *Extract Here*

   The `.vdi` takes about 12 GB on disk and is a 14 GiB virtual disk.
2. **Optionally, make the disk bigger before the first boot.** The system
   grows to fill it on its own, just as on a real disk. To make it 64 GiB
   (the size is in MB):
   ```bash
   VBoxManage modifymedium disk Ubuntu-26-Public-v1.4.vdi --resize 65536
   ```
   In the GUI, do the same under *File → Tools → Media*: select the disk,
   set its size and click *Apply*.
3. **Create the machine.** Choose *Machine → New* and pick Linux, Ubuntu
   (64-bit). Under *Hard Disk*, choose *Use an Existing Virtual Hard Disk
   File* and select the `.vdi`. If that option is missing, switch VirtualBox
   from *Basic* to *Expert* mode: Basic mode hides it.
4. **Give it resources.** At least 4 GB of RAM (it has no swap) and 2 or more
   CPUs. It boots both with and without *Enable EFI* (*Settings → System*);
   if you turn EFI on, leave Secure Boot off.

A second virtual machine needs its own copy, made with *File → Tools →
Media → Copy*: VirtualBox refuses to register the same disk twice.

## First boot

1. Boot from the disk you wrote, usually through the firmware's boot menu key
   (F12, F11, F8 or Esc, depending on the maker), or start the virtual
   machine.
2. The boot menu offers three entries:
   - **GUI Portable Image** (the default) is the desktop;
   - **TTY Portable Image** starts a text console without a desktop;
   - **Memory test (memtest86+)** checks the RAM.
3. On the first boot, the system grows to fill the disk on its own, stopping
   at the data partition if you made one; this takes seconds. It also generates a new machine ID and new SSH host keys.
4. The setup wizard asks for your language, keyboard, account, privacy
   settings and time zone. The computer's name is set on the account page:
   until then the machine is called `ubuntu`.

### If it does not boot

- **UEFI:** make sure Secure Boot is off.
- **An internal disk that never appears in the boot menu:** some UEFI firmware
  only boots an internal disk that has a boot entry naming it, while USB
  sticks and cards always work. In the firmware setup, add a boot entry that
  points at `\EFI\BOOT\BOOTX64.EFI` on the disk's EFI partition.
  Alternatively, switch the firmware to legacy (CSM) boot, which this image
  also supports.

## Different from stock Ubuntu

Each item below is a deliberate choice, and each can be undone. Changing the
kernel command line means editing the boot menu entry itself. `/etc/default/grub`
and `update-grub` do **not** change this menu: the entry lives on the EFI
partition. For example, to remove `mitigations=off`:

```bash
sudo sh -c "sed -i 's/ mitigations=off//' /boot/efi/boot/grub/entries/*.cfg"
```

Kernel updates through apt need no change to the menu: the entry always boots
the newest kernel installed.

### Security

| What | Why it matters | To undo |
|---|---|---|
| `mitigations=off`: CPU vulnerability mitigations (Spectre, Meltdown and the rest) are off | Faster, but a program you run could read memory it should not see. Only for a machine that runs software you trust. | Remove `mitigations=off` from the kernel command line. |
| `apparmor=0`: AppArmor is off; unprivileged user namespaces are unrestricted, `ptrace` is not limited to child processes, and `dmesg` is readable by all | Fewer layers between a compromised program and the rest of your system. | Remove `apparmor=0`; delete `/etc/sysctl.d/20-apparmor.conf`, `55-kernel-softening.conf` and `60-ptrace.conf`. |
| **An SSH server is running, and the firewall is off** | Anyone on your network can try to log in to your account with its password. | `sudo systemctl disable --now ssh.socket ssh.service`, or `sudo ufw enable` |
| **Nothing updates by itself, security updates included**: unattended-upgrades is masked and apt's daily timers are off | Fixes reach the system only when you install them: run `sudo apt update && sudo apt full-upgrade` regularly. | `sudo systemctl unmask unattended-upgrades.service`, then `sudo systemctl enable --now unattended-upgrades.service apt-daily.timer apt-daily-upgrade.timer` |

### Laptops and power

| What | Effect | To undo |
|---|---|---|
| CPU frequency governor set to *performance* | More heat, shorter battery life | `sudo systemctl disable cpugov.service` |
| `pcie_aspm=off`: PCIe power saving is off | Shorter battery life | Remove `pcie_aspm=off` from the kernel command line. |

### Turned off

- **No swap.** With 8 GB of RAM or less, add a swap file:
  ```bash
  sudo fallocate -l 8G /swapfile && sudo chmod 600 /swapfile && sudo mkswap /swapfile
  echo '/swapfile none swap sw 0 0' | sudo tee -a /etc/fstab && sudo swapon -a
  ```
- **Printing**, and finding printers on the network. To turn it back on:
  ```bash
  sudo systemctl unmask cups.service cups.socket cups.path cups-browsed.service avahi-daemon.service avahi-daemon.socket
  sudo systemctl enable --now cups.service cups-browsed.service avahi-daemon.service
  ```
- **Other masked services:**
  - mobile-broadband modems (`ModemManager`);
  - location services (`geoclue`);
  - crash reporting (`apport`);
  - the "launch on discrete GPU" menu (`switcheroo-control`).

  Turn any of them back on with `sudo systemctl unmask NAME` and then
  `sudo systemctl enable --now NAME`.
- **The NordVPN client is installed but switched off.** This project has no
  connection with NordVPN. To use it with an account of your own:
  ```bash
  sudo systemctl unmask nordvpnd.service nordvpnd.socket nordvpnd-killswitch.service
  sudo systemctl enable --now nordvpnd.socket
  sudo usermod -aG nordvpn $USER    # then log out and back in
  nordvpn login
  ```
- **No Snap and no App Center:** install software with `apt`.
- **Some kernel modules are blocked:**
  - KVM on AMD processors (QEMU, GNOME Boxes);
  - parallel and serial ports.

  Delete the matching file in `/etc/modprobe.d` and reboot.

### Defaults for new accounts

- **Bash uses vi editing keys.** To get the usual Emacs-style keys, delete
  `~/.inputrc`.
- **Every monitor runs at 100% scaling,** so text looks small on a 4K screen.
  Change it in Settings → Displays → Scale.
- **Nothing dims, blanks or suspends by itself,** on battery included, and the
  top bar shows the battery percentage. Change it in Settings → Power.
- **The terminal is Terminator in the Terminus font** (Ctrl+F9 opens it).
  There are also shell aliases in `~/.bash_aliases`, and night light turns on
  at 18:00.
- **Some keyboard shortcuts are not GNOME's:**
  - Alt+Shift switches keyboard layouts, and Super+Space does not;
  - right Alt is the Compose key;
  - Ctrl+Left and Ctrl+Right switch workspaces, so they no longer move by
    word in applications;
  - Super+Up maximizes the window and Super+Down maximizes it vertically
    (Ubuntu's tiling assistant is off);
  - Ctrl+F10 opens the web browser;
  - Ctrl+Alt+S opens Settings, Ctrl+Alt+F opens Files and Ctrl+Alt+L locks the
    screen (Super+L does not); Ctrl+Alt+O, Ctrl+Alt+H and Ctrl+Alt+Delete ask
    to log out, power off and restart.

  Change any of them in Settings → Keyboard → View and Customize Shortcuts.
  The layout keys are not there; to get GNOME's back, run:

  ```bash
  gsettings set org.gnome.desktop.input-sources xkb-options "[]"
  gsettings set org.gnome.desktop.wm.keybindings switch-input-source "['<Super>space', 'XF86Keyboard']"
  gsettings set org.gnome.desktop.wm.keybindings switch-input-source-backward "['<Shift><Super>space', '<Shift>XF86Keyboard']"
  ```
- **Preinstalled:**
  - Google Chrome is the browser (Ctrl+F10). It starts with no profile: sign
    in to it, or not, as you like;
  - the NordVPN client and its app, switched off (see [Turned off](#turned-off));
  - the NVIDIA driver (580), for the cards it supports (see
    [NVIDIA graphics cards](#nvidia-graphics-cards)).

  Anything else comes from `apt`: LibreOffice, for example, is
  `sudo apt install libreoffice`.

### NVIDIA graphics cards

The image carries NVIDIA's own driver, version 580. It drives, roughly, the
cards from the GeForce GTX 750 and the 900 series onwards, and the Quadro cards
of the same generations. It does not drive older ones (the GeForce 600 and 700
series, the GT 710 and 730, a Quadro K420), and Ubuntu 26.04 has no older
NVIDIA driver to give them.

Such a card gets the open-source `nouveau` driver instead, without your doing
anything: at each boot the image tries NVIDIA's driver once and, when that
fails, loads nouveau. NVIDIA's "not supported" message then appears once in the
log of every boot, and `systemctl --failed` lists `nvidia-persistenced.service`.
Both are the fallback at work.

On such a machine you can remove NVIDIA's driver altogether, which also frees
about 1.6 GiB:

```bash
sudo apt purge --autoremove '^nvidia-.*' '^libnvidia-.*' '^linux-modules-nvidia-.*' \
    '^linux-objects-nvidia-.*' '^linux-signatures-nvidia-.*' '^xserver-xorg-video-nvidia-.*'
```

The fallback itself is one file, `/etc/modprobe.d/nvidia-fallback.conf`. Delete
it to get the driver package's own behaviour back.

## Known limitations

- **Every copy of the image carries the same disk and filesystem IDs (UUIDs).**
  Do not connect two copies to the same machine at once, or it may mount the
  wrong one.
- **The menu titles say "Portable Image".** That is cosmetic.

## Changes in v1.4, since v1.3

- **Google Chrome is back.** v1.3 listed it as installed, but its program
  files were missing, so the image had no working web browser: its icon and
  Ctrl+F10 opened nothing. The NordVPN app was missing its files in the same
  way and is complete again.
- **Updates to the boot loader reach the boot menu.** When apt upgrades GRUB,
  the copy on the EFI partition, which is the one that boots, is now
  reinstalled as well.

## Changes in v1.3, since v1.2

- **It fits a 16 GB disk.** The image is 14 GiB instead of 24 GiB, and its
  download is less than half the size. To get there, it no longer carries
  LibreOffice, Stellarium, VirtualBox, Zoom, calibre, pandoc, NVIDIA's CUDA
  toolkit, Fortran or the Boost development files. All but Zoom are a
  `sudo apt install` away.
- **The account made at first boot gets the keyboard shortcuts** listed under
  [Defaults for new accounts](#defaults-for-new-accounts), Alt+Shift for the
  layouts and right Alt as Compose included.
- **Nothing dims, blanks or suspends by itself** (see
  [Defaults for new accounts](#defaults-for-new-accounts)).
- **The setup wizard no longer looks hung on slow disks.** On an SD card, its
  last step used to wait minutes behind a rebuild that its own keyboard page
  had started; that rebuild no longer runs while the wizard is open.

## Changes in v1.2, since v1.1

- **Older NVIDIA cards get a graphics driver.** On a card the 580 driver does
  not support, v1.1 loaded no graphics driver at all: the driver's package
  blocks nouveau, and NVIDIA's own module was loaded and thrown out again about
  once a second for as long as the machine ran. The one such machine it was
  tried on stayed at a low-resolution text console. v1.2 falls back to nouveau
  (see [NVIDIA graphics cards](#nvidia-graphics-cards)).

  If v1.1 is already on such a machine, there is no need to download a newer image:
  1. In the boot menu, select **GUI Portable Image** and press `e`.
  2. Move down with the arrow keys to the line that starts with `linux`, press
     End, and type a space followed by
     `nomodeset module_blacklist=nvidia,nvidia_drm,nvidia_modeset,nvidia_uvm`
  3. Press F10. The screen stays at a low resolution, and this first boot can
     take a few minutes. Go through the setup wizard.
  4. Open a terminal (Ctrl+F9), run the `apt purge` command from
     [NVIDIA graphics cards](#nvidia-graphics-cards), and restart.

## Changes in v1.1, since v1.0

- **LibreOffice and Stellarium are included.** In v1.0 their files were left
  out, and their icons in the app grid opened nothing.
- **VirtualBox is complete.** v1.0 lacked the sources it needs to rebuild its
  kernel modules after a kernel update, and its translations.
- **The NordVPN client has its data files.** v1.0 left out its server and
  country lists and its OpenVPN templates.
- **The NordVPN client no longer starts by itself.** Its daemon is masked
  until you turn it on (see [Turned off](#turned-off)).

# Optimised version of Ubuntu 26.04 LTS distribution
I have made the following optimisations:

* Formatted the rootfs with `-O sparse_super2` and a very sparse inode table (one inode per 256 KiB, a sixteenth of the default), which makes use of the latest versions of Linux kernel, forsaking compatibility with the ancient versions which are, imho, no longer relevant.

* No separate `/boot` partition. It only ever existed because the rootfs carried features GRUB could not read; now that both are plain `-O sparse_super2`, GRUB reads the rootfs directly and `/boot` is just a directory in `/`. A fresh disk gets three partitions — 1 MiB BIOS Boot, 256 MiB ESP, and the root filesystem. You can check this claim yourself without booting anything, using GRUB's own ext2 driver: `grub-fstest Ubuntu26-16GB.img ls '(loop0,gpt3)/boot/grub/'`.

  One machine here is the exception, and it is not about GRUB being able to *read* the kernel but about the BIOS being able to *reach* it: that BIOS cannot boot from NVMe at all, so its BIOS Boot partition, ESP and `/boot` sit on the SATA SSD (~530 MB/s) while `/` — everything the running system actually touches — lives on the NVMe (~2000 MB/s). `install.sh` supports that layout explicitly, with `--source-boot` / `--target-boot`; see below.

* Disabled printing and many other services by default (trivially re-enabled by commands like `sudo systemctl unmask cups.service cups.socket cups.path ; sudo systemctl enable --now cups`, etc.). WiFi is not one of them: `wpa_supplicant` is merely disabled, so nothing starts it at boot, but NetworkManager starts it on demand through D-Bus whenever it finds a WiFi adapter -- so on a laptop WiFi just works, and on a desktop without one it never runs. To switch WiFi off for real, mask it: `sudo systemctl mask wpa_supplicant`.

* Disabled auto-loading of kernel modules for ancient hardware, like serial port, parallel port, etc. Again, re-enabled by trivial editing of files in `/etc/modprobe.d` and remaking initrd

* Disabled AppArmor, apport, snapd, localsearch and dozens of other useless services that eat CPU cycles and/or spy on your activities under the pretense of "security and convenience".

* Disabled CPU bugfixes `mitigations=off` in the kernel -- use this only if your machine is not running untrusted code. If it does (or if it is exposed to the Internet), then remove `mitigations=off` from `/etc/default/grub` and `/etc/grub.d/09-console` files. Note that you will lose 30% performance by enabling these so-called `mitigations`.

* Enabled lots of things that Ubuntu has disabled by default (see `/etc/sysctl.d/*` files)

* Added console boot entry in menu (boots into `multi-user.target`)

* Console uses Terminus font (change the size with `dpkg-reconfigure console-setup` if necessary)

* Disabled monitor scaling by default and re-enabled bitmap fonts so that Terminus can be used in Terminator (which is the default terminal app). If you have multiple monitors of various very different resolutions, e.g. one FullHD and another 4K, there is still no benefit in scaling, as long you remember that the window will change its dimensions when moved from one monitor to another. This is natural and the solution is simple: configure that particular application for the desired monitor. In any case, if you use some application frequently, you must have an "ideal place" for it in your multi-monitor setup and must configure this specific application (its internal font sizes, etc) for that "ideal placement" anyway. Sacrificing rendering quality for the dubious benefit of auto-scaling a window to each monitor is a _stupid_ idea.

* Enabled `vi` editing mode in bash and added many useful aliases, from my experience on multiple flavours of UNIX since 1990s, i.e. 30+ years of experience of UNIX/Linux kernel development.

* Too many (thousands!) other optimisations to be described here. Not because they are unimportant, but because I didn't get around to documenting them all here. Please wait and re-read this README.md later.

To install the system use `install.sh` script like this:

```
$ ./install.sh --image Ubuntu26-Portable-16GB.img --target /dev/sda
```

The `.img` file is distributed elsewhere -- too big to upload on GitHub, plus all the standard mp3, etc issues I don't want to have to deal with.

`install.sh` is the single entry point for every flavour of deployment. Besides flashing a whole image/device, it can take a *scattered* source whose partitions live on different disks (`--source-efi` / `--source-root`, plus `--source-boot`) and write to either a whole device or individual `--target-*` partitions. Each role is independently left in place, migrated (reformatted + copied), or — with `--update` — **synced** onto its existing filesystem with `rsync --delete` (no reformat), so refreshing an already-installed clone is fast instead of a full rebuild. For example, to incrementally sync a system whose `/boot/efi` is on `sda` and whose root is on an NVMe drive onto an already-prepared disk `sdb`:

```
$ ./install.sh \
    --source-efi /dev/sda2 --source-root /dev/nvme0n1p1 \
    --target-bios-boot /dev/sdb1 --target-efi /dev/sdb2 \
    --target-root /dev/sdb3 --update
```

`/boot` inside `/` is the default, and a separate `/boot` is **explicit on both sides**: only `--source-boot` says the source has one, only `--target-boot` gives the target one. Nothing is guessed from a partition table — a `/boot` partition a disk happens to carry is left alone unless it is named. The source's own `fstab` is cross-checked against `--source-boot` as soon as the source root is mounted, before anything is copied, so neither mistake gets far.

The two sides are independent, so the same tool builds the layout, refreshes it, or undoes it. To give a machine whose BIOS cannot boot from NVMe its BIOS Boot, ESP and `/boot` on `sda` and its root on the NVMe (all four partitions must already exist — `--target-boot` names one, it never creates one):

```
$ ./install.sh --image Ubuntu26-Portable-16GB.img \
    --target-bios-boot /dev/sda1 --target-efi /dev/sda2 \
    --target-boot /dev/sda3 --target-root /dev/nvme0n1p1
```

and to clone that machine back onto an ordinary three-partition disk, folding `/boot` into the root filesystem on the way:

```
$ ./install.sh \
    --source-efi /dev/sda2 --source-boot /dev/sda3 --source-root /dev/nvme0n1p1 \
    --no-target-boot \
    --target-bios-boot /dev/sdb1 --target-efi /dev/sdb2 --target-root /dev/sdb3
```

`--no-target-boot` is the one that says "fold it in". When the source has a separate `/boot` and the target is described partition by partition, one of the two flags is **required**: converting a layout by accident is not something the script will do on a guess.

Roles are found by GPT type and filesystem label, not by partition number, so anything *else* on either disk is none of the script's business. Deploying from a machine whose NVMe carries a big data partition alongside the rootfs needs no special flags:

```
$ ./install.sh --source /dev/nvme0n1 --target /dev/sdb
```

The one case that is an error rather than a guess is a disk whose root is ambiguous — several unlabelled Linux partitions and none labelled `root`, or several *labelled* `root`: the script stops and names the candidates, since picking wrong would mean reformatting the wrong partition. Say which one it is with `--source-root` / `--target-root`, or label it (`sudo e2label /dev/sdX3 root`). `root` is the only label that scan looks for, and `--target-root-label` chooses the one `install.sh` writes — so a rootfs labelled anything else is out of the scan for good, and is named partition by partition from then on.

Fourteen complete examples from real use are in the repository. `restore-t7.sh` keeps the bootable backup of the machine it runs on up to date, on a portable disk: an `--update` of the root filesystem, then a mirror of the partition that holds the music and books. `restore-crucial.sh` does the same for a second internal SSD, with nothing to mirror, the music and books being on a disk of their own in the same machine. `init-thinkpad.sh` and `restore-thinkpad.sh` go the other way, on a laptop: the first lays out its internal SSD and installs the system from the portable disk, carrying the laptop's own network and Bluetooth settings and its screen brightness over from the system it replaces, and the second keeps it up to date while `--preserve` keeps those settings. The laptop's music and books are on the memory card in its SD slot, which each restore refreshes from the portable disk, mounted with the `nofail` that the workstation's own fstab gives them, so that the laptop still boots without the card. The laptop swaps to a partition of its own instead of the workstation's swap file (`--target-swap` with `--no-swapfile`). `init-van.sh` and `restore-van.sh` are a pair for a machine whose BIOS cannot boot from NVMe, with BIOS Boot, the ESP and `/boot` on a SATA disk and `/` on the NVMe: the first partitions both disks and installs the clone, the second keeps it up to date. `init-dragon.sh` and `restore-dragon.sh` are the same pair for a second machine of that kind, with the whole system, `/home` included, in one root filesystem that fills the NVMe. They run on that machine itself, booted from a third system, and copy from the portable disk. BIOS Boot, the ESP and `/boot` are already at the start of a SATA SSD whose last partition holds that machine's own music and books, which neither script writes, so only the NVMe is partitioned. The pair makes the clone that machine's own: its own machine-id, its own log and its own network addresses, which the first writes and the second preserves. A re-install keeps the machine-id the machine already has, read from its disk before that is erased, because licences hang on it. `init-stick.sh` makes a cut-down copy of the system on a 64 GB flash drive: with a name, a machine-id, SSH host keys and DHCP of its own, and none of the account's logins. `init-imac.sh` puts the whole system on an iMac's own USB disk, laid out like the portable disk, with a partition of its own for the music and books. The iMac's network, Bluetooth, sound and display settings and its machine-id are carried over from the system that disk held before, and the kernel options only that machine may have go into its ESP's `custom.cfg` (below). `restore-imac.sh` then keeps the iMac up to date the way `restore-t7.sh` keeps the portable disk: the iMac's USB disk is plugged into the workstation and synced from it, its music and books mirrored afterwards, while `--preserve` keeps what is the iMac's own (its network and Bluetooth settings, its sound and display settings, its machine-id and its log). `init-merged.sh` makes the same conversion for the workstation itself, onto a second internal SSD, as a trial before its main disk is converted: it refuses to start if the system keeps anything on its data partition that the three copies would leave behind, and the result is the same machine, with the same name and machine-id, booted from another disk. `init-t7.sh` then makes the portable disk a whole copy of that converted workstation: one root filesystem where it used to carry one per machine behind a shared ESP, and a fourth partition, the size of the disk it copies, for the music and books the workstation keeps on a disk of their own, so that the portable disk has them on whatever machine it boots. `mkpublic.sh` builds a `--public` image and turns it into the files that get published: the compressed image, the same system as a compressed VirtualBox disk, and a checksum for each (`./mkpublic.sh v1.3`, or with `--dry-run` after the version to see what `install.sh` would do without writing anything). It builds the image at 24 GiB, has `--purge-from purge-public.txt` take out the packages a give-away image does without, and then shrinks the root filesystem, its partition and the file to 14 GiB, which fits a 16 GB card; the first boot grows the root again to fill whatever disk it is on. The disk names in them are those machines' own, so read them rather than run them. All but `mkpublic.sh` follow one rule: a disk's data partition is never mirrored while the `install.sh` for that disk is running, because `--remap` has `install.sh` open that partition itself.

## One disk, several machines, one menu

GRUB's boot directory goes on the **ESP** — `grub-install --boot-directory=/boot/efi/boot`, for legacy BIOS and UEFI alike — so the boot menu belongs to the disk rather than to any one root filesystem. A disk can therefore carry a rootfs per machine (desktop, laptop, iMac), each holding only its platform-specific state, with `/home`, `/usr/local` and the rest bind-mounted out of a shared data partition, and all of them booting from one shared ESP:

```
/boot/efi/boot/grub/grub.cfg            the master menu, rebuilt on every install
/boot/efi/boot/grub/entries/<uuid>.cfg  one file per rootfs, named by its UUID
/boot/efi/boot/grub/custom.cfg          hand-written extras, sourced last
```

Each install writes **only its own** entry file — a `GUI` / `TTY` pair whose kernel command line is taken from that system's `/etc/default/grub`, so every machine keeps its own quirks — and then rebuilds the master over whatever entry files are present, carrying over the `timeout` and `default` already set there. Deleting an entry file retires that system from the menu; nothing else refers to it.

That command line comes from the copied system's `/etc/default/grub`, so a clone kept up to date with `--update` boots with its source's options. A machine that needs options of its own gets them from its ESP instead: every entry appends `$esp_options` to its command line, `custom.cfg` sets it, and no install rewrites `custom.cfg`. Set it only behind a test of the manufacturer the master reads from SMBIOS (below), since such options are often dangerous elsewhere. The iMac's disk carries:

```text
if regexp '^Apple' "$esp_vendor"; then
    set esp_options="libata.force=1.00:disable nouveau.config=NvClkMode=0x0a usb-storage.quirks=174c:1153:u,1561:0583:u,8564:4000:u usbcore.quirks=174c:1153:k"
fi
```

`libata.force=1.00:disable` keeps Linux off that iMac's failing internal disk, whose unreadable sectors stalled every boot by 90 seconds; on any other machine it would switch off the first SATA disk. The two `quirks` are for the USB caddy the iMac's disk sits in, which lost the disk a few minutes into a boot over UAS with link power management on: `u` puts it on `usb-storage` instead of UAS, `k` turns link power management off. `usb-storage.quirks` repeats the two entries of the command line it is appended to, because the kernel keeps only the last one.

Adding a second machine's rootfs to a disk that already boots one means keeping the shared ESP, which `--keep-efi` does: its filesystem and UUID are left alone (formatting it would drop the other systems' entries and invalidate the ESP UUID in their `fstab`s), and only the named root partition is formatted and filled:

```
$ ./install.sh --image Ubuntu26-Portable-16GB.img --keep-efi \
    --target-bios-boot /dev/sde1 --target-efi /dev/sde2 \
    --target-root /dev/sde5 --brand Laptop --target-root-label laptop
```

`--brand` is worth passing here: without it every slot on the disk is named after the disk's own model, and the menu ends up listing the same title three times. `--target-root-label` is its counterpart on the disk itself: it labels this slot's root filesystem `laptop` rather than the `root` that every slot otherwise carries, so `lsblk` tells them apart at a glance. It does not make the disk scannable — a rootfs labelled anything but `root` is not what a whole-disk scan looks for, and such a disk is addressed partition by partition either way. The summary printed before the confirmation gate names the entry being registered, the command line it will boot with, and every system already registered on that ESP that the run will keep.

### Keeping GRUB up to date

Ubuntu's GRUB packages know nothing of a boot directory on the ESP. When they are upgraded, their scripts reinstall GRUB the stock way into `/boot/grub`, and only if they find a GRUB core image there from an earlier stock install. A clone made from a stock install would then do one of two things. Either it stops at grub-pc's "previously installed to a disk that is no longer present" dialog, because the disk it remembers belongs to the machine the clone came from. Or it quietly gets a new firmware boot entry, first in the boot order, that boots Ubuntu's own menu instead of the one on the ESP. Leave those scripts out and GRUB never gets updated at all.

So `install.sh` removes those core images from the target and writes a small hook instead: `/etc/apt/esp-grub-update`, which apt runs after every package operation (`/etc/apt/apt.conf.d/90esp-grub`). A list on the ESP, `boot/grub/versions`, records which GRUB package version each platform there was installed from. When the installed package is newer, the hook runs the same `grub-install` as `install.sh` and updates the list. It never installs an older version over a newer one, since several systems may share one ESP. The hook needs nothing from `install.sh` once it is there, so a system that is managed by hand from then on keeps its GRUB current too. A disk installed before the hook existed has no list, and the hook says so after each apt run until it is adopted once. On a system that predates the hook altogether, copy the two files over first:

```
$ sudo /etc/apt/esp-grub-update --force --dry-run   # what it would do
$ sudo /etc/apt/esp-grub-update --force
```

### Being found by the firmware

`grub-install` is told `--removable`, so the UEFI payload lands on the **fallback path** `EFI/BOOT/BOOTX64.EFI`. That is the path firmware tries by itself, with nothing stored on the machine, and it is what lets one disk boot arbitrary machines — a UEFI boot entry is the opposite of that: a variable in *one* machine's firmware naming *one* disk.

Firmware is not obliged to try the fallback path for a **fixed** disk, though, and some does not. A ThinkPad P70 with a clone on its internal NVMe — ESP, root, swap, data, and no BIOS Boot partition, so no legacy path either — does nothing at all with it: the disk is simply not a boot device, no error, no menu. The same disk in the same machine boots the moment an entry exists. A T450s tries the path and boots without one. So `install.sh` writes the entry itself when the target ESP is on a fixed disk that this machine has none for:

```
$ sudo efibootmgr -c -d /dev/nvme0n1 -p 1 -L "Ubuntu 26 (NVMe)" -l '\EFI\BOOT\BOOTX64.EFI'
```

A hotplug disk gets nothing, deliberately: the removable path *is* the portable design, and an entry naming a disk that gets unplugged is clutter that also repoints this machine's `BootOrder`. `--efi-entry` writes one anyway, `--no-efi-entry` writes none, and `--efi-entry-label` names it — the default label is the distro (from the target's own `/etc/os-release`) plus the `--brand`, so `--brand NVMe` gives `Ubuntu 26 (NVMe)` in the firmware menu and in GRUB's. Naming an entry is asking for one, so `--efi-entry-label` implies `--efi-entry`.

The entry names the **ESP**, not a rootfs, so it is one per disk however many slots that disk carries: a match is recognised by the ESP's PARTUUID and the loader path, and installing a second slot behind a shared ESP finds the entry already there and leaves it alone. A run told nothing therefore never **removes, activates or reorders** anything — these variables belong to the machine, not to the disk being written — so a repartitioned disk leaves a dead entry behind for `efibootmgr -b XXXX -B` to retire by hand, which the summary points out when it sees one. And the write is the **last** step of the run, after verification and after the filesystems are unmounted, so nothing points a machine at a disk that failed its checks. What it will do is reported before the confirmation gate, with everything else:

```
  NVRAM:    CREATE    "Ubuntu 26 (NVMe)" -> /dev/nvme0n1 p1 \EFI\BOOT\BOOTX64.EFI
            this machine has no entry for that ESP; efibootmgr puts the new one first in BootOrder
```

**Asking is the exception**, and the only one. `--efi-entry` and `--efi-entry-label` name the entry this run is to write, so a match must not turn them into no-ops — a label could then never be changed, and an entry that had gone inactive or dropped out of `BootOrder` could never be rewritten, which is what a second run is for. Such a run **replaces**: every entry naming that ESP goes, and so do the ones a repartitioned ESP has orphaned. The new entry is written **first** and the old ones deleted after, so a create that fails leaves the machine the entry it had rather than none at all:

```
  NVRAM:    REPLACE   "Ubuntu 26 (NVMe)" -> /dev/nvme0n1 p1 \EFI\BOOT\BOOTX64.EFI
            Boot0003 "UEFI OS" already boots that ESP; deleted once the new entry is written
            efibootmgr puts the new one first in BootOrder
```

### Who draws the menu

The master **loads no video driver and switches no terminal**, with one exception. The menu is drawn by whatever console the firmware already provides, and that is a decision rather than an omission: for a while the master set up a graphical terminal (`gfxterm`) for the whole menu, which looked better under UEFI — until a ThinkPad T450s turned up on which it made the menu *invisible*. Not blank and broken: live, navigable, booting the right entry blind, and simply never drawn on the panel, at every video mode tried, while the same file was fine when that machine was booted BIOS-first. It displays nothing GRUB writes into the framebuffer `efi_gop` reports.

The exception is **Apple firmware**, which fails the opposite way. A Mac leaves the panel in graphics mode and never renders what GRUB writes to the EFI *text* console, so on an iMac14,2 the menu is invisible for the mirror-image reason: live, counting its timeout down, booting the default entry blind. One disk boots both machines, so neither answer is right for both — and GRUB cannot tell a framebuffer it wrote from one the screen is actually scanning out, so there is no probe to run. The master therefore asks SMBIOS who made the machine, and sets up `gfxterm` only for Apple:

```text
if insmod smbios; then
    insmod regexp
    if smbios --type 1 --get-string 4 --set esp_vendor; then
        if regexp '^Apple' "$esp_vendor"; then
            if loadfont $prefix/fonts/unicode.pf2; then
                insmod all_video
                insmod gfxterm
                set gfxmode=auto
                terminal_output gfxterm
                set gfxpayload=keep
            fi
        fi
    fi
fi
```

`$grub_platform` is not the discriminator — both of those machines are UEFI, and gating on it was tried and discarded. `regexp` rather than `=`, because the earliest Intel Macs report `Apple Computer, Inc.` and nothing promises the SMBIOS string is unpadded. `set gfxpayload=keep` is inside the branch because GRUB has set a mode there and must hand *that* to the kernel: with `gfxpayload` unset the `linux` loader asks for text mode, which under UEFI is no framebuffer at all and a blank early boot until KMS takes over. Every other machine still gets the firmware's own console mode passed straight through, which is what keeps its early boot visible.

The branch also sets `$esp_apple`, which the memory-tester entry reads to pick a video mode that firmware actually has — see *The memory tester* below. And `$esp_vendor` is left set whatever the manufacturer turns out to be, so a disk can key other per-machine choices off it from `custom.cfg`, which is sourced last but still before the menu is drawn:

```text
if regexp '^Apple' "$esp_vendor"; then set default="GUI iMac"; fi
```

### The memory tester

The menu also offers **Memory test (memtest86+)** when the source has Ubuntu's `memtest86+` package installed — a portable disk that boots on arbitrary machines is exactly where a RAM tester earns its keep, since you can plug it into a machine that will not boot at all and still test it. The image (`/boot/mt86+x64`, about 157 KB) is copied onto the ESP at `boot/grub/memtest/`, beside the menu that offers it, and the entry loads it with GRUB's own `linux` command. The same file works under UEFI and legacy BIOS alike, so there is one entry rather than the four Ubuntu's `20_memtest86+` generates — those exist only to choose between the 64- and 32-bit images, and anything that can boot one of these disks is 64-bit.

The entry asks GRUB for a 640x480 framebuffer (`set gfxpayload=640x480,keep`). It needs one at all because under UEFI there is no VGA text mode to fall back on — without a framebuffer memtest86+ prints `No graphics display found` and stops — and it needs a small one because the tester draws a fixed 640x400 panel and never scales it, so on a 2560x1440 screen it would occupy a rectangle in the middle. `keep` is the fallback for firmware with no 640x480 mode.

**Apple firmware is the exception, and gets `keep` outright.** A Mac offers exactly one video mode — GRUB's own `videoinfo` on an iMac14,2 lists `2560x1440x32` from the EFI GOP driver and nothing else — so there is no small mode to ask for, and asking for one anyway leaves the panel dark with the tester running invisibly behind it, live enough to reboot on ESC. The entry reads `$esp_apple`, which the master sets when it recognises the manufacturer, so machines that do have a 640x480 mode still get it. The cost on a Mac is that the 640x400 panel sits in the middle of a 2560x1440 screen.

The entry loads GRUB's video driver itself (`insmod all_video`) rather than relying on the menu around it, which loads none unless the firmware is Apple — see *Who draws the menu* above. That is also why the tester being visible on a machine whose menu is not proves nothing about the menu: it is booted by its own entry after its own mode set, and none of the drawing that precedes it is ever shown.

Like the menu itself, the tester belongs to the **disk**, not to a rootfs: install a second slot from a system that has no `memtest86+` and the entry stays, because the master is rebuilt from what is on the ESP rather than from what the newest source happened to carry.

`GRUB_DISABLE_MEMTEST=true` in a system's `/etc/default/grub` — Ubuntu's own switch — stops *that* system's install from putting the image on the disk. It does not remove one that is already there, for the same reason an install never touches another system's menu entry: one slot must not take a disk-wide feature away from the others. To retire the tester for the whole disk, delete it from the ESP and let the next install rebuild the menu without it:

```
$ sudo rm -rf /boot/efi/boot/grub/memtest
```

If the entry is missing and you want it, `sudo apt install memtest86+` on the source and re-run the install.

The `fstab` of such a system survives the copy: a mount whose UUID is on the disk being installed is kept (a shared `/data` partition is present exactly when the system is), and so are the bind mounts hanging off it. Mounts naming *another* machine's disk are still commented out, along with the binds that depend on them — a clone that boots elsewhere must not block on a device that is not there.

To produce an *impersonal* clone (stripped of personal data), pass `--exclude-from FILE`, which hands the file to `rsync --exclude-from`. List one path per line (see the included `exclude-personal.txt` for the kind of thing I strip — caches, histories, credentials, downloads, etc.):

```
$ ./install.sh --image Ubuntu26-Portable-16GB.img --target /dev/sda --exclude-from exclude-personal.txt
```

This works with or without `--update`. On an `--update` re-sync it additionally passes `--delete-excluded`, so any listed paths that already exist on the target are *removed* (rsync otherwise protects excluded files from deletion, which would leave stale personal data behind).

Write those paths as the **source's root filesystem** sees them, not as the running system does. rsync is handed that filesystem raw — mounted read-only, with none of its bind mounts replayed — so on a disk whose slots share one `/data`, a rule for `/home/tigran/.ssh/id_ed25519` matches nothing at all: `/home/tigran` is a bind of `/data/tigran`, and what the transfer actually carries is `/var/local/tigran-state/ssh/id_ed25519`, bound in from the root filesystem. That is a quiet way to ship a private key on a clone meant to be impersonal, so `install.sh` translates every rule through the source's own `fstab` and names the ones that cannot match, before the confirmation gate:

```
  Excludes: --exclude-from=exclude-personal.txt (listed paths purged from target via --delete-excluded)
            WARNING: 2 rule(s) strip nothing -- the source binds their data in from elsewhere:
              /home/tigran/.ssh/id_ed25519* -> /var/local/tigran-state/ssh/id_ed25519*
              /home/tigran/.config/google-chrome/ -> /var/local/tigran-state/config/google-chrome/
            64 rule(s) name paths on /data, off the root filesystem: -x never copies them,
              but a mount the target keeps still carries that data on the clone (Phase 4 says which survived)
```

Adding the translated path silences the warning for that rule; keep the home-relative one beside it and the file still works against a source with an ordinary home directory.

The second line is worth reading rather than skipping. "Off the root filesystem" means the transfer never carries that data — but it does *not* mean the clone will not have it. On a slot-per-machine disk the personal home lives on the shared `/data`, which is on the disk being installed, so `fstab` keeps both it and the `/home/tigran` bind that hangs off it (the Phase 4 report says which mounts survived): the rules cost nothing, and the booted clone reads the same home directory through the same bind. What makes a clone impersonal there is stripping the paths on the **root** filesystem — the ones the first warning is about.

Two more things the audit can say. A rule whose wildcard falls *above* its last component (`/home/*/.ssh/known_hosts*`) cannot be matched against a mount point at all, so it is listed as unchecked rather than passed silently; a trailing wildcard is fine, since the directory it lives in is spelled out. And when the source cannot be read at the point the summary is printed — a `--dry-run` against an image, which has no loop device attached — the block says `not checked` instead of nothing, because an empty audit is also what a clean file looks like.

A **swap file** is never copied. `rsync -S` would turn its gigabytes of zeros into holes on the target, and the kernel then refuses it on the next boot with `swapon: /var/swap: skipping - it appears to have holes`. So every swap file listed in the source's `/etc/fstab` **that is on the root filesystem** is excluded from the transfer and re-created on the target instead — same size, `0600 root:root`, freshly `mkswap`ed (a swap file is named by its path, so no label or UUID is carried over) — which is also much faster than shipping all those zeros over USB. If your `--exclude-from` file lists the swap file (as `exclude-personal.txt` does), it is dropped instead: no swap file is created and its `fstab` entry is commented out, so a minimal boot disk stays swapless and does not boot into a failing `swapon`. `--no-swapfile` drops every one the same way, whatever the exclude file says, for a machine that swaps to a partition of its own given with `--target-swap`; under `--update` the target's old swap file goes too.

A swap file on a **different** filesystem is left alone entirely — `/data/swap`, where `/data` is a partition of its own. rsync is handed only the root filesystem, so such a file is not in the transfer, there is nothing to exclude, and re-creating it would mean allocating those gigabytes inside the *root* filesystem, under the empty directory the target mounts `/data` over at boot: space that is then invisible, unusable and never reclaimed. The summary says so before the gate:

```
  swap:     LEAVE     file /data/swap is on /data, a filesystem of its own -- not in the transfer
```

Whether the clone then has swap at all depends on `/data` itself: if that partition is on the disk being installed, `fstab` keeps the mount and the swap entry with it; if it is not, both are commented out and the clone boots swapless. Either way the file belongs to whoever owns that filesystem, not to this run.

A **browser cache** is dropped by default. `~/.cache/google-chrome` holds nothing but `Default/Cache` (the HTTP cache), `Default/Code Cache` (compiled JavaScript) and a GPU shader cache — 948 MB in 21,539 files here, all of which Chrome rebuilds on demand. Passwords, cookies, bookmarks and extensions live in `~/.config/google-chrome`, which is copied like anything else, so nothing is lost by leaving the cache behind. It is found the same way as everything else about the source's layout — through its `fstab`, so a bound `~/.cache` is followed to the path the transfer really carries — and it is dropped with an rsync `H` (hide) rule rather than an `--exclude`, because an exclude also *protects* the receiver's copy: on an `--update` re-sync the stale cache already on the target is deleted too. `--keep-cache` copies them instead.

**A machine's own state** can be kept across an `--update` with `--preserve PATH` (repeatable). The case it was written for is a laptop running a clone of a desktop. Each re-sync used to overwrite the laptop's `/etc/netplan/*.yaml` with the desktop's static addresses. `--delete` also removed its saved Wi-Fi networks, which NetworkManager on Ubuntu stores as `/etc/netplan/90-NM-<uuid>.yaml` and which the desktop does not have. Naming a path tells the root transfer to leave the target's copy exactly as it is:

```bash
./install.sh --source-efi /dev/sdd2 --source-root /dev/sdd3 \
             --target-bios-boot /dev/sdb1 --target-efi /dev/sdb2 \
             --target-root /dev/sdb3 --update \
             --preserve /etc/netplan --preserve /etc/NetworkManager/system-connections \
             --preserve /var/lib/NetworkManager
```

How it works:

- Each path gets an rsync hide rule (the source's copy is not sent) and a protect rule (`--delete` leaves the target's alone). Both come first, so nothing in an `--exclude-from` file can override them.
- A path the target does not have yet gets no rules. The source's copy goes across, so the first sync of a new clone still has a working network.
- The summary says, for each path, whose copy the target will end up with. `verify_install()` checks that the rsync left each preserved path exactly as it found it.
- Paths are in the target's root filesystem. The summary warns about one the target binds in from elsewhere, because only the mount point would be kept.

It is not automatic, the way the hostname is. The same `--update` also refreshes clones of the *same* machine, and those should receive a changed netplan. Refused:

- `/`, `/boot` and everything under it.
- `/etc/fstab` and `/etc/default/grub`, which this run rebuilds from the source's copy, and their parents, such as `/etc`.

Do not preserve anything a package owns (`/usr`, `/var/lib/dpkg`): the kept files would no longer match the packages around them.

**A machine-id of its own** is what makes a clone a different machine rather than a backup of the same one: DHCP client identities, IPv6 addresses and some software licences derive from it. `--machine-id new` gives a fresh install one (`--machine-id ID` writes a given one, for a machine installed afresh that should keep the one it has), and it has to be `install.sh` that writes it, not a step afterwards. The initramfs carries a copy of `/etc/machine-id`, and journald files what the initramfs logs under the ID it finds there; when that is not the root filesystem's ID, the start of every boot, the kernel's first messages included, never reaches the journal on disk. So the ID is written before the initramfs is built, and the run checks that the initramfs has it. The source's journal is left out of the copy, being another machine's. Later `--update` runs keep both with `--preserve /etc/machine-id --preserve /var/log/journal`.

Always preview a run with `--dry-run` first; it prints every destructive command instead of executing it. See `./install.sh --help` for the full set of options.

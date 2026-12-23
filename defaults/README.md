# Defaults for new accounts

A "vanilla, but better than default Ubuntu" starting point for every account
created on the source system. The friend who creates their own account on the
first boot of a `--public` image gets it, and so does anyone added later. These
files are installed **once, by hand, on the source rootfs**. `install.sh` knows
nothing about them: they live in `/etc` and `/usr/share`, so every image and
clone made from the source carries them anyway.

Existing accounts do not change. `/etc/skel` is copied only when an account is
created, and these dconf values are defaults rather than locks, so any setting a
user has made still wins.

## What goes where

The tree below mirrors `/`: each file goes to the same path without the leading
`defaults/`.

| File | Gives a new account |
|---|---|
| `etc/skel/.bashrc` | the stock one with a history of 80 million commands instead of 1000, and `$ ` for a prompt |
| `etc/skel/.bash_aliases` | the aliases `ls l ll md rd j u up ups df r cls dis od m pbcopy pbpaste t sshx ipa po v`, the functions `lsb` (disks and their total size), `kr` (forget a host's ssh key) and `pdfinfo` (page sizes in mm too), and `GREP_COLORS` |
| `etc/skel/.dircolors` | the stock `ls` colours, except that directories are bold white instead of bold blue |
| `etc/skel/.inputrc` | vi editing mode in bash and every other readline program |
| `etc/skel/.config/terminator/config` | Terminator in Terminus Bold 14, full screen, with no title bar or scroll bar, 5000 lines of scrollback, and Alt+1…9 to switch tabs |
| `etc/dconf/profile/user` | puts the system database `local` underneath each user's own settings |
| `etc/dconf/db/local.d/00-optimised` | the desktop defaults: wallpaper, every monitor at 100% (Terminus is a bitmap font), blue accent, no animations, dock, night light, the battery percentage in the top bar, nothing that dims, blanks or suspends by itself, the source account's keys (Alt+Shift to switch layouts and right Alt for Compose, Super+Up/Down to maximize, Ctrl+Left/Right for workspaces, Ctrl+F9 for Terminator, Ctrl+F10 for the browser, the Ctrl+Alt launchers), no tiling assistant, and the rest (see the file) |
| `etc/systemd/user/xkb-options-default.service` | the keyboard options of `00-optimised` as the account's own setting, written once before its first session starts (see below) |
| `usr/share/backgrounds/Ravnina.jpg` | the wallpaper (3840×2160) |
| `usr/share/gnome-background-properties/optimised-ubuntu-wallpapers.xml` | lists the wallpaper in Settings → Appearance, so it can be chosen again after a change |

`.bashrc` is Ubuntu's own, which reads `~/.bash_aliases` and takes the `ls`
colours from `~/.dircolors`, with only the history size and the prompt changed.
The history size cannot go in `.bash_aliases`: bash cuts `~/.bash_history` to
`HISTFILESIZE` lines the moment that is set, so the stock 2000 would cut it in
every new shell before `.bash_aliases` was read. The file is a dpkg conffile of
the `bash` package, so an upgrade that brings a new version of it asks which to
keep: keep this one, or carry the two changes over.

The aliases need `xclip`, `tty-clock`, `binutils`, `vim` and `poppler-utils`,
which the source already has. Terminator's font comes from the `fonts-terminus-otb` package, not from
a copy in `~/.local/share/fonts`.

## Installing

Boot into the source system and update its checkout, then run:

```bash
sudo apt install fonts-terminus-otb
cd ~/u26/optimised-ubuntu/defaults
find etc usr -type f | while read -r f; do sudo install -D -m 644 "$f" "/$f"; done
sudo dconf update
sudo systemctl --global enable xkb-options-default.service
```

`dconf update` compiles `local.d/` into `/etc/dconf/db/local`, which is what
sessions actually read. Run it again after any edit to `00-optimised`.

`systemctl --global enable` links the unit into
`/etc/systemd/user/graphical-session-pre.target.wants/`, so it runs in every
account's session. It exists because the keyboard options are the one default
that does not reach an account by itself. At login `gsd-keyboard` copies the
system's XKB options (`/etc/default/keyboard`) into any account that has none
of its own, and that copy hides the dconf default. With two layouts the
system's options are never empty: `keyboard-configuration` writes
`grp_led:scroll`, and the first-boot wizard's keyboard page rewrites the file
without a toggle or a Compose key whatever it held. The unit writes the
default into the account before its first session starts, so nothing is left
to copy. It leaves alone an account whose options already differ.

To check the compiled database without a new account:

```bash
printf 'system-db:local\n' > /tmp/local-only
DCONF_PROFILE=/tmp/local-only gsettings get org.gnome.desktop.interface accent-color   # 'blue'
```

The full test is a throwaway account: `sudo adduser dtest`, log in as it, look
around, log out, then `sudo deluser --remove-home dtest`.

## Optional settings

`optional/10-personal` holds settings from the source account that suit one
person, one screen or one keyboard rather than everybody:
- text scaling and pointer size
- the gb + ru phonetic layouts
- the Evince view

The steps above do not install it. To adopt some of it, move those blocks
into `00-optimised`, or install the whole file next to it, then run
`sudo dconf update`.

## Undoing

Run `sudo systemctl --global disable xkb-options-default.service`, delete the
installed files, and also `/etc/dconf/db/local`: `dconf update` does not
remove a database whose `.d` directory has gone.

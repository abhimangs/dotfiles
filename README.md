# dotfiles

[![CI](https://github.com/abhimangs/dotfiles/actions/workflows/ci.yml/badge.svg)](https://github.com/abhimangs/dotfiles/actions/workflows/ci.yml)

Arch Linux, Debian, Ubuntu, Fedora, and NixOS dotfiles managed with [GNU Stow](https://www.gnu.org/software/stow/). Each top-level folder mirrors the path relative to its stow target so files symlink directly into place. Snap is never used: every install path goes through pacman/AUR, apt, dnf, nixpkgs, an official vendor repo, or a direct upstream download.

## Quick start (fresh install)

```bash
curl -fsSL https://abhiman.io/linux.sh | bash
```

Works on Arch Linux, Debian, Ubuntu, Fedora, and NixOS, as a normal user or as root. Every run moves any existing `~/dotfiles` to `~/dotfiles.bak` and replaces it with a fresh clone, so the checkout is always clean. On NixOS, packages go into your user profile from nixpkgs — `configuration.nix` is never edited.

`linux.sh` is deliberately tiny and is hosted by hand at `abhiman.io/linux.sh`, so it is the one file that must not need changing: it installs `git` if it is missing (with pacman, dnf or apt, so on NixOS have `git` installed first, or clone manually as below), clones, and hands off. Distro detection, privileges, prompts and every install step live in `install.sh`, which the fresh clone always brings with it.

Or clone manually:

```bash
git clone https://github.com/abhimangs/dotfiles.git ~/dotfiles
cd ~/dotfiles
bash install.sh
```

### Flags

| Flag | Effect |
|------|--------|
| `--dry-run` | Walks the menus and prints the full plan, then exits. A true no-op: nothing is installed, nothing is written and no password is asked for, because everything that changes the machine, the AUR helper bootstrap, the apt refresh and `stow` included, waits for *Proceed* and is listed in the plan instead |
| `--gui` | Forces the desktop menus on a machine detected as headless (e.g. provisioning a box before its desktop environment is up) |
| `--restore-bash` | Undoes the zsh setup (rc files, the `.bashrc` hand-off hook, and the login shell). Runs alone, skipping every menu |
| `--uninstall[=LIST]` | Unstows the configs this repo installed and moves any `.bak` back into place. `LIST` is comma-separated — any config, or a tool or app that carries one (`tmux`, `alacritty`, `neovim`) — or all of them when left out. Runs alone, prints its plan first, and defaults to *no*. **Removes no packages** — that is a separate decision it does not make for you, and the login shell stays where it is (`--restore-bash` owns that) |
| `--backups[=M]` | `list` (the default) shows every `.bak` and `.old.bak` the installer has left behind, with sizes. `prune` deletes the older `.old.bak` generation of each, keeping `.bak`. The pristine copies (`.bashrc.orig`, `settings.json.orig`) are never pruned |
| `--porcelain` | `--list` as tab-separated records instead of the human table (implies `--list`) — seven fields, `<section> <name> <probe> <where-or-type> <flags> <config-dir> <how>`: `<config-dir>` is the directory under `~/.config` the entry stows into (`nvim` for `neovim`), or `-`; `<how>` is how this machine would install it (`pacman`, `AUR`, `apt`, a vendor repo, `curl <url>` …). `doctor.sh` reads this rather than keeping its own copy of the lists |
| `--list` | Prints every config, tool and app *this machine* can install (the names the three flags below take) and exits. Installs nothing, asks nothing, and needs no terminal, so it pipes: `bash install.sh --list \| grep ori` |
| `--ascii` | Plain ASCII instead of box-drawing and Nerd Font glyphs |
| `--no-color` | No ANSI colour (`NO_COLOR` in the environment does the same) |
| `--configs=LIST` | Skip the menu and take these configs: comma-separated, `all`, or `installed` for everything already on this machine — which is what an unattended update run wants (the menu has had this as ctrl-u all along) |
| `--tools=LIST` | Same for the dep tools |
| `--apps=LIST` | Same for the applications |
| `--private` | Answers the privacy question with *private* instead of asking: the repo scaffolding and your identity are scrubbed at the end of the run |
| `--backup-mode=M` | Answers the existing-configs question. `backup` moves them to `.bak`, `delete` wipes them with no backup kept |
| `-h`, `--help` | Prints the above and exits |

Any of the three selection flags may be left out, which means "none of those": `--apps=docker` on its own installs Docker and touches no dotfile. An unknown name exits 2 with the list of real ones rather than quietly installing nothing.

**Unattended runs.** Naming a selection means nobody is at the keyboard: no menu is drawn, and neither the two single-key questions (privacy, and what happens to configs of yours that are in the way) nor the *Proceed?* confirmation is asked at all. They take the answers Enter would have given, *keep* and *backup*, and the transcript says it assumed them. `--private` and `--backup-mode=` answer them outright; `delete` is only ever reached by asking for it, never by the default. Naming what to install *is* the confirmation, so the plan prints and the run proceeds. So this is a complete, hands-off install:

```bash
curl -fsSL https://abhiman.io/linux.sh \
  | DOTFILES_CONFIGS=zsh,git DOTFILES_TOOLS=all DOTFILES_APPS=claude-code bash
```

The assignments have to sit on the `bash` side of the pipe: `VAR=x curl … | bash`
binds `VAR` to `curl`, not to the `bash` that actually reads it, and the
variable is silently unset for the whole run.

Anything else is rejected with exit 2 rather than ignored: a mistyped `--dryrun`
would otherwise have run a real install.

Each flag has an environment equivalent (`DOTFILES_DRY_RUN`, `DOTFILES_GUI`, `DOTFILES_RESTORE_BASH`, `DOTFILES_LIST`, `DOTFILES_ASCII`, `DOTFILES_NO_COLOR`, `DOTFILES_CONFIGS`, `DOTFILES_TOOLS`, `DOTFILES_APPS`, `DOTFILES_PRIVATE`, `DOTFILES_BACKUP_MODE`, `DOTFILES_UNINSTALL`, `DOTFILES_BACKUPS`, `DOTFILES_PORCELAIN`), because the bootstrap ends in `exec ./install.sh` with no arguments, so flags cannot reach it through the curl path but the environment can. The on/off ones (`DRY_RUN`, `GUI`, `RESTORE_BASH`, `LIST`, `ASCII`, `NO_COLOR`, `PRIVATE`, `PORCELAIN`, `UNINSTALL`, and `DOTFILES_NO_ZSH` in the bash hook) are on for any value except empty, `0`, `false` or `no` (any case):

```bash
curl -fsSL https://abhiman.io/linux.sh | DOTFILES_DRY_RUN=1 bash
```

Colour and glyphs are also dropped automatically where they cannot render: `TERM=dumb`/`linux`/`vt*`, a non-UTF-8 locale, or output that is not a terminal. That is what makes the installer readable over a plain SSH session or on a VT console.

Run it as your own user (`bash install.sh`) or as root, not with `sudo`; see [Running as root](#running-as-root-or-as-a-sudo-user) below.

## What's included

| Config | Stow target | Arch package | Debian/Ubuntu |
|--------|------------|---------|---------|
| `fastfetch/` | `~/.config/fastfetch/` | `fastfetch` | upstream's latest release `.deb` |
| `ghostty/` | `~/.config/ghostty/` | `ghostty` | official install script (**not on Debian 12 or older, nor Ubuntu before 24.04 or its dropped interim releases**: bookworm has GTK4 4.8, ghostty needs 4.14+, and the installer builds only for Ubuntu 24.04/26.04/26.10 and Debian trixie/forky) |
| `kitty/` | `~/.config/kitty/` | `kitty` | apt when it is 0.37+ (the config uses `cursor_trail`), else kitty's own binary installer into `~/.local/kitty.app`, linked into `~/.local/bin` with its `.desktop` files |
| `rofi/` | `~/.config/rofi/` | `rofi` | **Arch only** (Debian/Ubuntu still ship the 1.7.x X11-only build) |
| `starship/` | `~/.config/starship.toml` | `starship` | upstream's latest release binary (**pulled in automatically with zsh**, which draws its whole prompt with it) |
| `ulauncher/` | `~/.config/ulauncher/` | `ulauncher` *(AUR)* | PPA (Ubuntu) / GitHub `.deb` (Debian) |
| `bat/` | `~/.config/bat/` | `bat` *(dep)* | upstream's latest release `.deb` (installs as `bat`, not Debian's `batcat`) |
| `btop/` | `~/.config/btop/` | `btop` *(dep)* | upstream's latest release binary |
| `tmux/` | `~/.config/tmux/` | `tmux` *(dep)* | apt — needs tmux 3.1+, older builds read only `~/.tmux.conf` |
| `lazygit/` | `~/.config/lazygit/` | `lazygit` *(dep)* | upstream's latest release binary — renders diffs through `delta` when it is installed |
| `eza/` | `~/.config/eza/theme.yml` | `eza` *(dep)* | eza's own apt repo, upstream's latest (the archives' 0.18–0.21 lag it; 0.18 cannot read the theme) |
| zoxide *(dep)* | - | `zoxide` | upstream's latest release `.deb` (Debian 12's own 0.4.3 broke `zoxide init zsh` under Zinit's `zi` alias) |
| `alacritty/` | `~/.config/alacritty/` | `alacritty` *(app)* | apt / PPA — TOML, needs Alacritty 0.13+ |
| `wezterm/` | `~/.config/wezterm/` | `wezterm-git` *(app)* | Fury repo *(app)* |
| `nvim/` | `~/.config/nvim/` | `neovim` *(app)* | upstream's latest release in `/opt/nvim`, linked into `/usr/local/bin` (the archives carry 0.7–0.11) — lazy.nvim + catppuccin + lualine |
| `wallpapers/` | `~/.config/wallpapers/` | - | not a `--configs=` name; stowed with `ghostty` and `kitty` |
| `bash/` | `~/.bashrc` | `bash` | apt (plain rc, no starship or plugins; see [Going back to bash](#going-back-to-bash)) |
| `zsh/` | `~/.zshrc` | `zsh` | apt |
| `git/` | `~/.gitconfig` | `git` | apt |
| `micro/` | `~/.config/micro/` | `micro` | upstream's latest release binary |
| `fresh/` | `~/.config/fresh/` | `fresh-editor-bin` *(AUR)* | GitHub `.deb` |
| `ccstatusline/` | `~/.config/ccstatusline/` | - *(needs `bun`)* | - *(needs `bun`)* |
| `mpv/` | `~/.config/mpv/` | `mpv` | apt / dnf / nixpkgs |
| `fontconfig/` | `~/.config/fontconfig/` | `fontconfig` | apt / dnf / nixpkgs |
| `grub/` | `/boot/grub/themes/vortex/` (`/boot/grub2/…` on Fedora; copied, not stowed) | — | only when GRUB is already installed; not on NixOS. See [The GRUB theme](#the-grub-theme) |
| `proton-vpn/` | `~/scripts/pvpn/pvpn.zsh` | `proton-vpn-cli` | Proton's own repo. The flag is `--configs=protonvpn` (the folder name is not the key). Fedora 43 and newer; not Fedora 42, RHEL, or NixOS |

`ccstatusline` is the one config with no package on either distro. Claude Code
renders it by running:

```
bunx -y ccstatusline@latest 2>/dev/null || bunx -y ccstatusline
```

so every render resolves the current release and there is nothing to keep
updated. The only requirement is `bun`, and selecting `ccstatusline` ticks it
for you: in the menu, where it can be seen and undone, the same way ticking
`zsh` pulls starship and the dep tools. Without bun the config installs cleanly
and then renders nothing, which is not a failure mode worth leaving to a warning.
The fallback is not decoration: Claude Code blanks the status line for any
command that exits non-zero or prints nothing, and `@latest` does exactly that
when the registry is unreachable. Plain `bunx ccstatusline` resolves from bun's
cache, so an offline machine still renders.

Selecting **either** the `ccstatusline` config or the **Claude Code** app wires
this up automatically: the installer merges a `statusLine` block into
`~/.claude/settings.json`. That file is Claude Code's, not this repo's, so the
merge is deliberately conservative:

- only `statusLine` is written; every other key is preserved exactly
- if the same command is **already in there**, the file is not rewritten at all,
  not even to identical content, so mtime and hand-edited formatting survive
- a `statusLine` pointing at something else is left alone and reported
- a `settings.json` that does not parse is not touched at all
- `~/.claude/settings.json` is the *lowest* precedence scope Claude Code reads,
  so a managed `statusLine` would silently outrank it, that gets reported
  instead of being claimed as a success
- the result is parsed back before it replaces anything, and moved into place
  with `mv`, so an interrupt cannot truncate it
- the original is kept once as `~/.claude/settings.json.orig`
- `--backup-mode=delete` does not reach it: that mode removes what this repo
  installed, and this file was there first

## Installer features

- **One menu**: dotfiles, tools, apps and a review of what you ticked, as four tabs on one screen (see below). Any of them can be left empty, so an apps-only run never touches a dotfile
- **Dep tools tab**: bat, eza, fd, fzf, zoxide, pay-respects, lazygit, btop, tree, gh, ripgrep, delta, tmux, jq, yazi, atuin, lazydocker, ncdu (the ones `.zshrc` calls come automatically with zsh, see below)
- **App tab**: select apps to install: Brave Origin Beta/Stable, Visual Studio Code, VS Code Insiders, Neovim, Zed, Alacritty, WezTerm, Antigravity IDE\*, Claude Code CLI, Antigravity 2.0\*, Antigravity CLI, Codex CLI, Cursor CLI, Opencode CLI, Kimi Code CLI, Muse Code, Hermes Agent, Devin CLI, Grok CLI, Mistral CLI, ORI Harness, Pi CLI, Deepseek Harness\*, Orca\*, Emdash\*, T3 Code\*, Ollama, Postman CLI, Postman GUI\*, Notion CLI, Bun, uv, Vicinae\*, Notion\*, Obsidian\*, ChatGPT\*, Slack‡, Discord Canary, Bitwarden, KeePassXC, LocalSend, Wispr Flow, Syncthing, VLC, OBS Studio, PhotoCraft\*, Zoom\*, Flatpak, Docker + Compose, Tailscale, Claude Desktop (\*Arch only, ‡not on Debian. Fedora also drops WezTerm, Claude Desktop, Slack, Discord Canary, Bitwarden and LocalSend; NixOS drops those except WezTerm, plus Zed, Wispr Flow and the glibc curl CLIs. See [Fedora and NixOS](#fedora-and-nixos)). OBS Studio pulls in `v4l2loopback-dkms` (virtual camera) and `qt6-wayland` (Wayland rendering) with it on Arch, Debian and Ubuntu: both are required for it to work, not optional extras. Fedora's `obs-studio` already requires `qt6-qtwayland`, and its virtual camera is RPM Fusion's `akmod-v4l2loopback`, which the installer does not enable; on NixOS nixpkgs' OBS has Wayland built in and the virtual camera is `programs.obs-studio.enableVirtualCamera` in `configuration.nix`. Both say so instead of failing
- **Confirmation plan**: shows exactly what will be installed before proceeding, and nothing touches the machine before you say yes to it: the AUR helper, the apt refresh and `stow` are the plan's first rows, not something that already happened
- **Backup rotation**: existing configs move to `.bak`, old `.bak` rotates to `.old.bak`, and the summary lists every `.bak` the run created so nothing has to be scrolled back for
- **A sign of life**: package installs run with their output hidden, so each one gets a spinner, and its elapsed seconds once it passes three. On a pipe, a redirect, `TERM=dumb` or `--no-color` it never draws at all, so captured output stays exactly what it was
- **Private mode**: a toggle on the menu's review tab, remove the repo scaffolding *and* scrub your name, address and URLs from what stays (see below)
- **Idempotent**: safe to re-run; stow uses `-D` before re-stowing, and tools installed outside the package manager (starship, lazygit) are detected rather than reinstalled. The interactive CLIs go further: an already-installed Claude Code, Codex, Cursor, Antigravity CLI, Devin, ORI, Pi or Hermes is *updated in place* with its own `<tool> update` command, and the ones that ship no update subcommand (Opencode, Kimi Code, Muse Code, Grok, Mistral, Ollama) rerun their installer, which is what fetches the current release for them. Each one then prints how to launch it
- **Repo before AUR**: on Arch every install checks the official repos first and only falls back to the AUR helper for AUR-only packages
- **paru or yay**: whichever is already installed (and starts) is used; if neither is, and the run has something headed for the AUR, both are bootstrapped after you confirm the plan, newest release each: yay from `yay-bin` (seconds), paru from its AUR source package as its README does (a few minutes; `paru-bin` 2.1.0 cannot start on pacman 7.1). yay has no libalpm dependency, so when a pacman update stops paru the installer falls back to yay, which can rebuild it (`yay -S paru`)
- **Shell change**: switches the default shell to zsh when zsh is selected, falling back to `usermod` where `chsh` cannot authenticate
- **Reversible**: `~/.bashrc` is copied once before anything touches it, and `--restore-bash` puts it back byte for byte along with your login shell (see below)
- **Headless aware**: on a machine with no display server, GUI configs and apps are hidden (see below)
- **Retries**: a stale pacman db / apt index is refreshed and the install retried instead of failing; GitHub release lookups fall back to the release page when the API rate-limits

### The menu

One screen, four tabs (**dotfiles · tools · apps · selected**), and only one of them on screen at a time.

| key | |
|---|---|
| `←` `→` | previous / next tab (wraps; `tab` too) |
| `↑` `↓` `PgUp` `PgDn` | move |
| `f1`–`f4` | jump straight to a tab (`f4` is **selected**) |
| `space` or `enter` | tick or untick the row; the cursor stays where it is |
| `ctrl-a` | tick everything in this tab, again to untick |
| `ctrl-u` | tick every row already installed or updatable, for an update-only pass (only ticks, never unticks) |
| type | search this tab only; `esc` clears the search |
| `ctrl-d` | review everything ticked; `ctrl-d` again starts the install |
| `esc` | cancel the run |

Every row says what will happen to it. On the dotfiles tab that is the config: `linked` (ours is already in place), `yours` (a file of yours is there and will be backed up, or deleted if you choose that at the plan) or `new`. On the tools and apps tabs it is the package: `new`, `installed`, or `update` when it is installed and your package db has a newer version. Ticking `zsh` ticks starship and the tools with it, in the menu, where you can see it and untick any of them.

The apps tab is grouped under headings (browsers, editors, terminals, AI agents and so on); the cursor and the bulk keys skip them, and a search hides a group with nothing left in it. The details pane on the right wraps rather than truncates, and says how the row installs (pacman, the AUR, apt, a vendor repo or `.deb`, or the curl script it fetches, URL included), the package state, where a config lands and anything worth knowing afterwards, such as `run 'hermes setup' after`.

The **selected** tab ends with a **private mode** row: tick it to strip the repo traces at the end of the run (see [Private mode](#private-mode)). The one other question, what happens to configs of yours that are in the way, is asked at the plan, and only when there is something of yours in the way.

It is drawn by the installer rather than by fzf. fzf is a tool in the tools tab now, pulled in by zsh (the zsh config uses it for `Ctrl-F`/`Alt-C` — `Ctrl-T` is unbound and `Ctrl-E` accepts the autosuggestion), but nothing shells out to it to ask a question, which is what made the old menus slow: a tick forked a callback that re-read the item table, re-rendered the list and re-ran the preview. A redraw here starts no processes at all.

On a terminal that genuinely cannot draw it (no tty, no window size, `TERM=dumb`), the installer falls back to numbered lists, and asks the privacy question on its own once they are answered. `--ascii` and `--no-color` do *not* trigger the fallback; the menu adapts.

### Going back to bash

Selecting zsh changes your login shell and, if a session still comes up as bash,
adds a guarded block to `~/.bashrc` that hands it over to zsh. Both are undoable:

```bash
bash ~/dotfiles/install.sh --restore-bash
```

It shows what it will do and asks before doing any of it (`--dry-run` stops after
the preview). It removes the hand-off block, puts `~/.bashrc` back from the copy
taken before the first run, un-stows `~/.zshrc` and `starship.toml` restoring any
`.bak`, and sets your login shell back to bash, verifying the change by reading
`/etc/passwd` back rather than trusting `chsh`.

Through the curl bootstrap, where flags cannot be passed:

```bash
curl -fsSL https://abhiman.io/linux.sh | DOTFILES_RESTORE_BASH=1 bash
```

**The pristine copy.** The first run that touches `~/.bashrc` copies it to
`~/.bashrc.orig`, once and only once: a later run never overwrites it, so the
file you started with survives any number of re-installs. It is kept even when
you choose `delete` for existing configs, and it is *not* removed by a restore,
so restoring is repeatable. If you had no `~/.bashrc` at all, `~/.bashrc.none`
records that and a restore installs this repo's `bash/.bashrc` instead.

**Escape hatch.** If zsh is broken and you just need a bash shell:

```bash
DOTFILES_NO_ZSH=1 bash          # locally
DOTFILES_NO_ZSH=1 ssh you@host  # over SSH
```

The hand-off block also refuses to run for non-interactive shells (`scp`, `rsync`,
`ssh host cmd`) and verifies zsh actually starts before handing over, so a
half-installed zsh can no longer lock you out of a machine you reach only by SSH.

**Picking `bash` as a config** stows a plain `~/.bashrc`: aliases and sane
defaults, no starship, no zoxide, no fzf, no plugin manager, and a plain prompt
that renders on a serial console with no Nerd Font. If you pick both `bash` and
`zsh`, the hand-off block is skipped: asking for the bash config is taken as
meaning you want a working bash.

**An existing `~/.config/starship.toml` is never replaced.** The repo's is stowed
only when you do not already have one.

### Collecting the state for a bug report

```bash
bash ~/dotfiles/doctor.sh
```

Read-only: it installs nothing, changes nothing and asks nothing. It prints the
login shell against the one actually running, the `~/.bashrc` hand-off hook and
its pristine copy, which symlinks stow really made, which tools and fonts are
present, the Claude Code `statusLine` and whether `bun` can be found, and the
environment the installer keys off (headless detection, WSL, locale, `TERM`).

Paste the whole output into an issue: it is the quickest way to answer "zsh is
installed but my shell is still bash", which is the question it was written for.
It also prints `grub/grub-theme.sh status` (see below).

### Reporting a vulnerability

Do not open a public issue for a security problem. The policy is
[`.github/SECURITY.md`](.github/SECURITY.md): use the repository's **Security**
tab, then **Report a vulnerability**. That form is private. Include what you
found, how to reproduce it, and what it could do.

### The GRUB theme

The `grub` row installs the vortex theme, and only appears when GRUB is
installed and has written a `grub.cfg` (never on NixOS). All of it is
`grub/grub-theme.sh`, which also runs on its own:

```bash
bash grub/grub-theme.sh status      # what is there now (read-only)
bash grub/grub-theme.sh plan        # what install would change (read-only)
bash grub/grub-theme.sh install     # asks sudo for what needs root
bash grub/grub-theme.sh rebuild     # rebuilds grub.cfg after you change /etc/default/grub, checked like install
bash grub/grub-theme.sh uninstall   # puts back every line it changed
bash grub/grub-theme.sh verify      # checks the theme loads in GRUB (fonts, image formats)
```

The background is the red-sun landscape from `wallpapers/`, cut to 1920×1200. On a screen of any other shape, GRUB scales it to cover the screen and crops the edges (`desktop-image-scale-method: "crop"`), so it is never stretched or squashed.

What it changes, and nothing else:

- copies the theme to `/boot/grub/themes/vortex/` (`/boot/grub2/…` on Fedora). It is copied rather than stowed because GRUB reads it before anything else is mounted. An older copy of its own is updated in place. A copy you changed by hand, or someone else's theme with that name, is moved to `vortex.bak` first.
- sets `GRUB_THEME` in `/etc/default/grub`, in place, keeping the line's indentation and quoting.
- only where a theme could not be seen otherwise:
  - a console-only `GRUB_TERMINAL_OUTPUT` (Fedora's default) becomes `gfxterm`. This happens on a desktop only, never on a headless box or a serial console.
  - a hidden menu is made visible: `GRUB_TIMEOUT_STYLE=menu`, a `GRUB_TIMEOUT` of 0 becomes 5, and Fedora's `menu_auto_hide` is unset. A visible timeout is never touched.
- writes the drop-in `/etc/default/grub.d/99-vortex-theme.cfg` only when another drop-in would otherwise win over `/etc/default/grub`. Debian, Ubuntu and Arch patch `grub-mkconfig` to read those after the main file; Fedora does not.
- deals with grub-customizer leftovers. A GRUB upgrade can put back a stock `/etc/grub.d` script that one of grub-customizer's `*_proxy` scripts replaced, and every rebuild would then list those entries twice. The stock copy is `chmod -x`'d. A GRUB upgrade puts it back every time, so run `install` again after one.

**If you uninstalled grub-customizer, reinstall it before installing the theme.** Its `*_proxy` scripts stay in `/etc/grub.d` and keep building the menu, but they rename, hide and move entries through grub-customizer's own filter program, which goes with the package. Without it, every rebuild (this one, or a `grub-mkconfig` of your own) lists entries twice and loses their renames. The script checks for this, says so in the plan, and refuses to install. Reinstalling grub-customizer (from the AUR on Arch) brings the filter back, and the menu then rebuilds exactly as it is. The app itself never needs to be opened.

Every change is recorded in `/etc/default/grub.theme-undo`, and `uninstall` (or `install.sh --uninstall=grub`) puts each one back. `/etc/default/grub` comes back byte for byte, including its CRLF line endings or missing final newline.

`grub.cfg` is never rebuilt blind. The new one is built into a temp file and its menu compared with the current one. Nothing is changed, and whatever was already done is rolled back, if an entry would:

- disappear (Windows, when os-prober has been switched off since the last build);
- show up twice;
- come out different, because `grub.cfg` was edited by hand after it was built (a kernel option added to an entry) or a setting was changed and never applied.

The same goes for a password (`set superusers`, `password_pbkdf2`) written into `grub.cfg` itself, which a rebuild would drop and leave the menu open to anyone.

To apply it anyway, run `grub-theme.sh install --accept-menu-changes`. The one hand edit carried into the new `grub.cfg` is extra `--class` options on an entry, which only pick its icon. The old `grub.cfg` is kept as `grub.cfg.bak`. The same rollback happens if `grub-mkconfig` fails, if it does not load the theme, or if the run is interrupted.

The plan also warns about things it leaves alone:

- `GRUB_TERMINAL=console`, a serial console, or a drop-in that sorts after ours.
- a hand-written `grub.cfg`.
- a boot that went through another loader (systemd-boot), or a GRUB older than the `grub-mkconfig` writing its config (`grub-install` not run since an upgrade). On Arch it prints the exact `grub-install` line for the machine, read off the EFI partition GRUB booted from, with `--no-nvram` so the firmware's boot entries stay as they are. With Secure Boot on it says to reinstall the loader the way it was signed instead. Once `grub-install` has run, it says the new GRUB takes over at the next boot, rather than asking for it again.

#### Changing GRUB later

`bash grub/grub-theme.sh status` shows where things stand at any time, and `doctor.sh` prints it too. What to do in each case:

| When | Do this |
|---|---|
| You pulled a newer version of this repo | `bash grub/grub-theme.sh install`. It updates the copy in `/boot` and rebuilds `grub.cfg` with the usual checks. |
| You changed a setting in `/etc/default/grub` (timeout, kernel options, default entry) | `bash grub/grub-theme.sh rebuild`. A change that leaves the menu as it was, such as a timeout, goes straight in. Kernel options change every Linux entry, so it stops and lists them. If that is what you meant, run `bash grub/grub-theme.sh rebuild --accept-menu-changes`. Leave the `GRUB_THEME` line as it is. |
| The `grub` package was upgraded (Arch) | Run `status`. Arch does not update the boot loader itself, and `status` prints the exact `grub-install` line for the machine; run it, then reboot. If the menu is built by grub-customizer's proxies, the upgrade also switched the stock scripts back on: run `bash grub/grub-theme.sh install` before anything rebuilds `grub.cfg`, or every entry shows twice. |
| A kernel upgrade | Nothing. Arch keeps the kernel's file names, and Debian, Ubuntu and Fedora rebuild `grub.cfg` themselves. |
| You saved something in grub-customizer | It rewrites `/etc/default/grub` and `grub.cfg`, and can set a theme of its own. Run `status`, and `install` if the theme is no longer in effect. |
| You want to remove grub-customizer | Not while its proxy scripts build your menu (see above): every rebuild after that lists entries twice and loses their renames, and this script refuses to rebuild. |
| You want the theme gone | `bash grub/grub-theme.sh uninstall`. |
| The menu looks wrong after a rebuild | The previous one is `grub.cfg.bak` beside it (`/boot/grub`, or `/boot/grub2` on Fedora): `sudo cp /boot/grub/grub.cfg.bak /boot/grub/grub.cfg`. If GRUB will not start at all, pick another entry in the firmware's boot menu (rEFInd, or the distro's own), boot, and put the old file back. |

### Arch-only items

`rofi` (Arch ships 2.0 with Wayland support merged in; Debian/Ubuntu are still on 1.7.x X11-only), `ghostty` on Debian 12 and older, and on Ubuntu 22.04 and older or 24.10/25.04/25.10 (GTK4 4.14+ needed, bookworm has 4.8, and the ghostty-ubuntu installer builds only for Ubuntu 24.04, 26.04 and 26.10 and Debian trixie/forky; derivatives count as the release they are built on), `notion` (no official Linux build, only unofficial wrappers exist), `obsidian` (in Arch `extra`; on Debian/Ubuntu it ships only as a vendor `.deb`/AppImage with no apt repo), the Antigravity desktop app / IDE (Google's Debian/Ubuntu packaging is still a moving target upstream), `vicinae` (AUR only: upstream ships a release tarball and a Nix flake, no apt repo), `zoom` (a vendor `.deb` behind a download page, no apt repo), `deepseek-harness` (AUR only, `deepseek-harness-bin`; DeepSeek's plugin-based agent harness — `dsh web` opens its browser UI), `orca` (AUR only, `stably-orca-bin`; Stably's agent worktree manager), `emdash` (AUR only, `emdash-bin`; runs coding agents in parallel), `t3code` (T3 Code, AUR only, `t3code-bin`; a desktop control surface for local coding agents), `photocraft` (AUR only, `photocraft-bin`; a Photoshop alternative), `postman` (AUR only, `postman-bin`; the Postman GUI — `postman-cli` is the terminal one) and `chatgpt` (OpenAI's own installer bootstraps a signed pacman repo directly, with no apt/deb equivalent — `chatgpt-bin`, the desktop app, not the CLI) are only offered on Arch. `orca` is not a GUI entry, so unlike the rest of that list it is still offered on a headless Arch box. Picking Vicinae also enables its `vicinae.service` user unit, and starts it when there is already a session to draw on: `vicinae toggle` (the command to bind to a hotkey) is an IPC call into that daemon, so it does nothing until it runs. `antigravity-cli` is available via its official install script on Arch, Debian, Ubuntu, and Fedora. NixOS does not offer it: that installer is a glibc binary, with the other curl CLIs.

### Slack and Discord Canary, per distro

Both are AUR packages on Arch (`slack-desktop`, `discord-canary`) and both have
a real path on apt, so neither is Arch-only — but they do not have the *same*
path:

- **Discord Canary** — Arch, Debian, and Ubuntu. There is no apt repo, so the
  installer takes the `.deb` Discord publishes for the current build
  (`discord.com/api/download/canary?platform=linux&format=deb`, a 302 to the
  versioned file) and hands it to apt. Its dependencies are all stock, so
  Debian and Ubuntu both resolve it. Fedora and NixOS have no official repo
  or Nix build for it, so the name is not offered there.
- **Slack** — Arch and Ubuntu, not Debian. Slack's own apt repo
  (`packagecloud.io/slacktechnologies/slack`) is signed and still current, and
  that is what the installer adds. Debian is the exception: the `.deb` depends
  on `libappindicator3-1`, which Debian dropped after bullseye — only
  `libayatana-appindicator3-1` is left — so apt cannot resolve it on bookworm
  or trixie. Ubuntu still ships the package in universe, 24.04 included.
  Forcing it past the dependency would be the kind of worse substitute this
  installer does not fake, so on Debian the name is rejected like any other
  unavailable app.

### Fedora and NixOS

**Fedora** uses `dnf` for everything in the official repos, plus each vendor's own yum repo where that is the documented path (Brave, VS Code, Docker CE, and Proton VPN on Fedora 43 and newer). Tools with no Fedora package (`lazygit`, `lazydocker`, `starship`, `pay-respects`, `fresh`) come from the upstream release `.rpm` or binary, the same checksum-verified helpers the apt side uses. `ghostty`, `yazi`, WezTerm, and the Arch-only apps are stripped — COPR or a download page is not an official repo. Also stripped, because the vendor ships an apt repo or a one-off `.deb` and no yum repo: Claude Desktop, Slack, Discord Canary, Bitwarden, and LocalSend. `protonvpn` is offered from Fedora 43 up (Proton's `fedora-N-stable` repo has `proton-vpn-cli` 1.x there). Fedora 42's copy of that repo stops at 0.1.x, which this wrapper does not drive, so the row is absent there too.

**NixOS** installs into the user's nix profile from nixpkgs (`nix profile install nixpkgs#…`). It never edits `configuration.nix`. `bun` and `uv` come from nixpkgs. The other curl CLIs (Claude Code, Antigravity CLI, Codex, Cursor, Opencode, Kimi Code, and the rest of that set) and Zed are not offered: those installers drop glibc binaries into `~/.local/bin` (Zed unpacks into `~/.local/zed.app`), which do not start on NixOS without nix-ld, and the vendors do not publish a Nix package this installer will call official. Wispr Flow is an AppImage, which NixOS starts only with `programs.appimage` enabled in `configuration.nix`, so it is not offered either. Brave Origin, VS Code and VS Code Insiders, Docker, Flatpak, Tailscale, Ollama, and the same Arch-only set are stripped too: those belong in a NixOS module or have no official Nix build. Claude Desktop, Slack, Discord Canary, Bitwarden, and LocalSend are stripped for the same reason.

CI runs a real headless install on `fedora:42` and `nixos/nix` beside the existing Arch/Debian/Ubuntu/Omarchy jobs.

### Debian/Ubuntu-only items

`claude-desktop` comes from Anthropic's official apt repo (`downloads.claude.ai/claude-desktop/apt/stable`, amd64 + arm64) on Debian/Ubuntu: the installer adds the signing key and repo, then installs it via apt. On Arch and Omarchy it is the AUR's `claude-desktop`, which repackages that same `.deb` (checksums pinned) and, like apt's default, pulls in QEMU and OVMF for Cowork's sandbox VM.

### Where the newer tools and apps come from

**Debian and Ubuntu get upstream's latest release of the dev tools**, not the archive's: gh, delta, zoxide, fzf, fd and bat as upstream's own `.deb`; ripgrep, btop, jq, lazygit, atuin, starship and micro as upstream's release binary in `/usr/local/bin` (checksum-verified where the project publishes one); Neovim as upstream's release tree in `/opt/nvim`; eza from eza's own apt repo; fastfetch as its release `.deb`. Debian 12's archive shipped gh 2.23, fzf 0.38, Neovim 0.7.2 and btop 1.2. Every re-run compares each one with upstream's latest tag and upgrades it when it is behind; the plan says so. System pieces (bash, zsh, git, tmux, tree, VLC, flatpak, KeePassXC, OBS) stay on the distro's packages.

None of these is Arch-only: every one has a real path on Debian 12, Debian 13 and Ubuntu 24.04, so none is stripped there.

| Entry | Arch | Debian / Ubuntu |
|-------|------|-----------------|
| `jq` *(tool)* | extra | upstream's latest release binary |
| `ncdu` *(tool)* | extra | apt, same name everywhere (ncdu over dust for exactly that: dust is in neither Debian 12 nor Ubuntu 24.04) |
| `yazi` *(tool)* | extra | GitHub release `.deb`, the **musl** build: the gnu one needs glibc 2.39, which Debian 12 lacks. Its preview helpers (ffmpeg, imagemagick, …) are recommends and are not installed |
| `atuin` *(tool)* | extra | upstream's latest static musl release binary (not `setup.atuin.sh`, which edits the rc files) |
| `lazydocker` *(tool)* | extra | release tarball into `/usr/local/bin`, lazygit's route, checksum verified |
| Zed | extra | Zed's own installer into `~/.local/zed.app`, which writes no rc file |
| Pi CLI | pi.dev's installer, after `nodejs` and `npm` from extra | pi.dev's installer, after Node.js 22.19+ and npm: apt when the archive's is new enough, else nodejs.org's latest 22.x (checksum verified) into `~/.local/share/pi-node`, where Pi's own launcher looks. Debian 12 and 13 and Ubuntu 24.04 carry 18 to 20. The installer runs with no terminal, so it neither waits for a keypress nor offers to edit the rc file. `pi update` updates it |
| Ollama | Ollama's installer | Ollama's installer — on Arch too, like Tailscale: it detects the GPU, fetches the matching runtime and creates `ollama.service`, where `extra/ollama` is the CPU build. Rerunning it is its upgrade |
| uv | extra | Astral's installer with `UV_NO_MODIFY_PATH=1`; one already there (Mistral's installer pins its own) is brought up with `uv self update` |
| Bitwarden | AUR `bitwarden-bin` (extra's sat flagged out of date for months) | the `.deb` bitwarden.com links to (amd64 only upstream) |
| KeePassXC | extra | apt |
| LocalSend | AUR `localsend-bin` | GitHub release `.deb`, plus `libayatana-appindicator3-1` (its `.deb` does not depend on the tray library it links) |
| Wispr Flow | Wispr's installer (x86_64 only), on Fedora too: a signed AppImage in `~/.local/share/wispr-flow`, linked as `~/.local/bin/wispr-flow`. It is not opened for you. On Omarchy, dictation keys already set to another backend stay on it; the installer prints how to switch | the same installer. Ubuntu 23.10 and later also get an AppArmor profile, which its sandbox needs |
| Syncthing | extra | Syncthing's own apt repo, `stable-v2` — the archives carry 1.19 (Debian 12) and 1.27 (Ubuntu 24.04). It is not started for you: `systemctl --user enable --now syncthing` |

### Selecting zsh installs the whole shell

Everything in `.zshrc` is guarded by `command -v`, so a missing tool means a silently absent feature rather than an error. Selecting `zsh` therefore also installs:

- **starship**: the entire prompt is `eval "$(starship init zsh)"`
- **bat, eza, fd, fzf, zoxide, pay-respects, lazygit, yazi**: the `ls`/`ll`/`cat`/`z`/`lg`/`fuck`/`y` aliases and fzf's `Ctrl-F`/`Alt-C` integration

That list is `ZSH_TOOLS` in `install.sh`: what the rc file actually calls, not the whole tools tab. btop, gh, jq, lazydocker and the rest are fine picks on their own, but nothing in `.zshrc` reaches for them.

**atuin** is wired up when it is installed but is not pulled in by zsh: it takes `Ctrl-R` from fzf (it is initialised after fzf, so it wins; the up arrow keeps its prefix search) and it starts with an empty history — run `atuin import auto` to bring the old one in. That is a choice to make, not a side effect of picking a shell.

`y` is yazi's own wrapper: quit yazi and the shell is left in the directory it was in.

Anything already ticked is not added twice, and all of these remain selectable on their own if you are not using zsh.

### Local overrides: `~/.zshrc.local` and `~/.bashrc.local`

`~/.zshrc` and `~/.bashrc` are stow symlinks into the checkout, so anything that appends to them — nvm, rustup, conda, pyenv, deno, and about half the CLI installers in the apps tab — writes into the repo and dirties the working tree. The installer fights the ones it knows about off with opt-out flags and a pre-seeded `PATH`, but it cannot stop them all.

Both rc files source a local file last, if it exists:

```bash
~/.zshrc.local     # sourced at the end of ~/.zshrc
~/.bashrc.local    # sourced at the end of ~/.bashrc
```

Neither is tracked by the repo, and being last means anything in them wins. Move stray installer lines there, and put per-machine settings there too — a work proxy, a different `EDITOR`, an API key you would rather not commit.

### `XDG_CONFIG_HOME`

Honoured. Configs stow into `$XDG_CONFIG_HOME/<name>` when it is set, and `~/.config/<name>` when it is not, which is what the spec says unset means. The Debian/Ubuntu font downloads follow `XDG_DATA_HOME` the same way. Every path the plan prints matches wherever they actually land, and `doctor.sh` reports the same directory the installer used.

### Your git name and email

`~/.gitconfig` names nobody: whoever stows it would otherwise commit under the name in it. It includes `~/.gitconfig.local`, which holds your `user.name` and `user.email`. If the `~/.gitconfig` the installer replaces had them, they are moved there for you (before the old file is backed up or deleted); if not, the run says so. Set them with `git config --file ~/.gitconfig.local user.email you@example.com`, not `--global`: that writes through the symlink into the repo's file.

### The editor

`~/.gitconfig` deliberately sets no `core.editor`. Git resolves `GIT_EDITOR` → `core.editor` → `VISUAL` → `EDITOR` → `vi`, so a name hardcoded there outranks `$EDITOR` on every machine, including the headless ones where the installer strips every GUI app and a graphical editor can never exist.

Instead both rc files export `EDITOR` and `VISUAL` to the first of `micro`, `nvim`, `vim`, `nano`, `vi` that is actually installed. To override:

```bash
echo "export EDITOR='code --wait'" >> ~/.zshrc.local
```

### Exit status

`0` when everything asked for succeeded, `1` when anything landed in the `Failed` list. The summary prints either way. The bootstrap `exec`s the installer, so the status propagates through `curl … | bash` unchanged.

### Private mode

Privacy is its own decision, made once you have picked what to install: the **private mode** row at the foot of the menu's selected tab, whose details list exactly what it removes, or a question of its own after the numbered lists, which prints the same list before you choose. Nothing is a surprise afterwards. Choosing `private` means the machine keeps no sign of where the configs came from or whose they are.

**Deleted outright** (repo scaffolding, no value once the configs are stowed):
`menu_temp` `.git` `.github` `.gitignore` `.gitattributes` `.editorconfig` `.shellcheckrc` `tests/` `README.md` `CLAUDE.md` `AGENTS.md` `LICENSE` `linux.sh` `.claude` `.codex` `.cursor`

`.git` is the big one: it carries the remote URL, the whole commit history, and the author name and email on every commit. `linux.sh` carries the GitHub URL. `.claude`, `.codex` and `.cursor` are agent-local state — the same reason `.gitignore` groups them with `CLAUDE.md`/`AGENTS.md`. The rest go because the *shape* gives it away just as plainly: a directory holding `tests/run.sh`, an `.editorconfig` and a shellcheck config is a checkout whatever `.git` says.

**Scrubbed in place** (live configs that must keep working):

| File | What is removed |
|------|-----------------|
| `git/.gitconfig` | any `user.name`, `user.email` (none ship; this catches one written into it through the link) |
| `fastfetch/config.jsonc` | the author byline: name, GitHub handle, contact address |
| `install.sh` | any hosted bootstrap URL in its comments |

The byline and the URL are matched structurally, not by name, so the installer itself carries no identity to leak. The config folders, `install.sh` and `doctor.sh` stay: the symlinks have to keep resolving, the installer has to be re-runnable, and `doctor.sh` is what you run when something misbehaves afterwards. It names nobody and nothing remote, and it already reports the git metadata as `stripped (private mode)`.

What happens to *existing* configs is a separate question, asked at the plan and only when the plan would replace something of yours, with the paths it is about:

| Row | Effect |
|-----|--------|
| `backup` | Existing configs move to `.bak` |
| `delete` | Existing configs are wiped, no backup kept |

Both lists above are the whole of it: they are printed straight from the arrays the installer deletes and scrubs from, so what you are shown at the prompt cannot drift from what happens. Afterwards you can still re-run the installer any time with `bash ~/dotfiles/install.sh`, no clone needed. Only pulling *new changes* from GitHub needs one.

It refuses to run against anything that does not look like the checkout (no `install.sh`, or a path equal to `/` or `$HOME`).

It also checks its own work rather than trusting it. Every path is re-tested after the delete, and anything that survived (a clone made under another uid, say) is named at the end with the `rm -rf` to finish it by hand. The scrub reads `user.name`/`user.email` out of `git/.gitconfig` *before* removing them, then greps the whole folder for those values: if your name is still somewhere in there, it says so and where, instead of printing "scrubbed" over the top of it.

### Headless servers

The installer checks `DISPLAY`, `WAYLAND_DISPLAY` and the installed session files (`/usr/share/xsessions`, `/usr/share/wayland-sessions`). The systemd default target is deliberately not consulted: Ubuntu server images ship `graphical.target` with no desktop installed at all, so every such VPS looked like a workstation. With no display server it drops the GUI entries from both menus: terminal emulators (`ghostty`, `kitty`), the launchers (`rofi`, `ulauncher`), and every GUI app (browsers, editors, Vicinae, Notion, Obsidian, Claude Desktop, VLC), since none of them can run and each pulls in a large X/GTK dependency tree. What remains is the part that makes sense on a server: `zsh`, `starship`, `git`, `fastfetch`, the dep tools and the CLI agents. On NixOS the glibc curl CLIs are not among them. `protonvpn` stays too, except on NixOS and on Fedora 42 or the RHEL family, where that name is not offered.

Pass `--gui` to override the detection.

<a id="running-as-root-or-as-a-sudo-user"></a>**Running as root, or as a sudo user.** Both are supported. VPS and container images usually log you in as root, often with no `sudo` installed at all: the installer detects that and runs privileged commands directly, no password prompt.

What is *not* supported is `sudo bash install.sh`: under sudo the configs would be stowed into root's home, or into yours owned by root, depending on the sudoers policy. The installer detects that case and tells you which of the two supported ways to use instead.

One caveat on Arch: `makepkg` refuses to build as root, so no AUR helper can be bootstrapped there. Repo packages install normally and AUR-only items (ulauncher, Vicinae, Notion, Brave, VS Code, Antigravity, the Maple font) are reported as skipped. For AUR support on Arch, create a normal user with sudo rights and run the installer as that user.

**Shell change.** `chsh` authenticates through PAM and refuses on accounts with no local password (SSH-key-only login), and can exit 0 without changing anything at all. The installer therefore reads `/etc/passwd` back after each attempt, falls through to `usermod` if the entry did not change, and only reports success once the shell really is zsh; otherwise it prints the exact command to run. The change applies at the next login, or run `exec zsh` to switch the current session immediately.

**Over SSH, check your connection multiplexing first.** If your client has `ControlMaster` enabled, reconnecting reuses a master opened *before* the shell changed, so you land back in bash and it looks like nothing happened. From your local machine:

```bash
ssh -O exit <host>    # drop the persisted master, then reconnect
```

The installer prints this automatically when it detects an SSH session. Failing that, `exec zsh` switches the current session immediately.

If a session still comes up as bash despite `/etc/passwd` being correct (which happens on some cloud images), the installer also drops a guarded hook in `~/.bashrc` that hands an interactive bash over to zsh. It is skipped inside zsh and for non-interactive shells, so it cannot loop or interfere with `scp`.

Note that it changes the shell for *the user running it*. Running as root sets root's shell, which is not what you want if you then SSH in as a different account.

### apt mirrors

Cloud images often ship a regional mirror that is slow, half-synced or retired, which makes every `apt-get` fail on 404s or hash mismatches. When the index cannot be refreshed and the failure looks mirror-level, the installer adds the canonical mirror alongside the existing sources (never replacing them), and skipped if it is already configured.

The Ubuntu host is chosen by architecture: `archive.ubuntu.com` serves amd64/i386, `ports.ubuntu.com` serves arm64 and the rest, and each 404s for the other's architectures. Debian uses `deb.debian.org`.

`apt-get update` exits non-zero when *any* configured source fails, so one dead third-party repo fails the whole refresh even though the distro archive updated fine and packages still install. Rather than claiming the index is ready, the installer prints the `E:`/`W:` lines apt produced, names the file the failing source is configured in, and carries on.

Everything privileged goes through `sudo env DEBIAN_FRONTEND=noninteractive NEEDRESTART_SUSPEND=1 apt-get …`. The `env` matters: the stock sudoers policy refuses `sudo VAR=value cmd` outright ("you are not allowed to set the following environment variables"), and `NEEDRESTART_SUSPEND` keeps needrestart from opening its service-restart dialog mid-install, or bouncing sshd underneath you on a VPS.

### WSL

Ubuntu and Debian under WSL work as-is: the apt path is used, and with no display server the GUI configs and apps are hidden automatically (WSLg sets `DISPLAY`, so they reappear if you have it).

The one difference is fonts. Your terminal on WSL is a Windows program, so a font installed into the Linux filesystem has no effect: the installer detects WSL and tells you to install JetBrainsMono Nerd Font and Maple Mono on the Windows side and select them in Windows Terminal or VS Code.

### Architectures

amd64 and arm64 are fully supported on all three distros; 32-bit ARM (`armhf`/`armel`) and `i386` work for everything that publishes builds for them. Upstream projects name these inconsistently (fastfetch ships `armv7l`/`armv6l`, lazygit ships `armv6`/`32-bit`), so the installer translates Debian's architecture names to whatever each project actually publishes.

## Omarchy

The installer works on an [Omarchy](https://github.com/omacom/omarchy) machine (Arch + Hyprland). It detects the tree in `$OMARCHY_PATH`, `/usr/share/omarchy` (v4) or `~/.local/share/omarchy` (v3), whichever has a `config/` directory; that only changes what the plan says, never what is installed.

- **The plan names what it replaces.** For alacritty, btop, ghostty, kitty, lazygit and tmux, a row reads `replaces Omarchy's themed copy — Omarchy's theme switcher won't recolour it`, next to the usual backup row.
- **starship.toml.** A file byte-identical to the one Omarchy ships is treated as Omarchy's: it is backed up and replaced. Any edited one is kept, as everywhere ("keep your existing starship.toml").
- **Write-through caveat.** One line in the plan and one in the summary: `Omarchy's refresh and font commands copy over ~/.config files, so on these links they can write into ~/dotfiles or replace the link with a plain file; doctor.sh reports it.` Run `bash doctor.sh` to see which links are still ours.
- **CI.** The `omarchy` job installs `omarchy-settings` from Omarchy's signed repo into `archlinux:base` and runs the installer there as a non-root user. It does not install the full desktop. See [CI](#ci).

## CI

`.github/workflows/ci.yml` runs on every push and pull request, and weekly as a canary for upstream renames.

| Job | What it answers |
|-----|-----------------|
| `Lint (shellcheck, actionlint)` | shellcheck (errors fail; findings on touched lines are annotated) and actionlint. |
| `Offline tests, bash 5.1 / 5.2` | `tests/run.sh`: the whole installer, its TUI menu included, against stubbed package managers, on Ubuntu 22.04 (bash 5.1) and 24.04 (bash 5.2). |
| `Real install on <distro>` | The real thing, in a container, for every distro below: everything a headless box (a server, a container) is offered. Desktop apps are planned but not installed; installing them made the Arch jobs take about 55 minutes. |
| `Reminder to re-deploy linux.sh` | A warning, never a failure, when `linux.sh` changed. |

The real jobs run `.github/smoke.sh` (the same script for all of them) as a user with passwordless sudo, from a repo copy that user owns:

| Distro | `<name>` | Image |
|--------|----------|-------|
| Arch Linux | archlinux | `archlinux:base` |
| Debian 12, Debian 13 | debian-12, debian-13 | `debian:12`, `debian:13` |
| Ubuntu 24.04, Ubuntu 26.04 | ubuntu-24.04, ubuntu-26.04 | `ubuntu:24.04`, `ubuntu:26.04` |
| Fedora | fedora | `fedora:42` |
| NixOS | nixos | `nixos/nix` (ID=nixos written in; packages via nix profile) |
| Omarchy | omarchy | `archlinux:base` with `omarchy-settings` from Omarchy's repo, a user created from its `/etc/skel` |

Each one:

1. Plans every entry, GUI ones included (`--dry-run --gui --configs=all --tools=all --apps=all`); fails if it exits non-zero or any row says a package cannot be resolved.
2. Installs everything for real (`--configs=all --tools=all --apps=all --backup-mode=backup`); the container has no display, so the installer drops the GUI entries itself. Fails on a non-zero exit, a `Failed (n)` summary, an unsigned AUR install, a failed self-update or a shell error.
3. Asks the installer what it sees (`--configs=installed --tools=installed --apps=installed`) and fails with the names of anything installed but not detected. Then plans the same selection again: no row may say `install`.
4. Checks the disk: every stowed config resolves into the repo copy with no dangling link, `~/.gitconfig` and `~/.bashrc` are the repo's, and `doctor.sh` exits 0 and says `no drift`.
5. Checks that it works, not just that it landed: every executable an entry installed finds all its shared libraries (`ldd`; a curl CLI runs `--version` instead), and each config loads in the version this distro installed: a warm `zsh -i` prints nothing, `bash -i` prints no errors, `nvim --headless`, `tmux source-file`, `starship prompt`, `fastfetch`, `bat` and `git config` accept ours.
6. Runs the install a second time: it must exit 0 and print no `Installing ...` for any package.

The `omarchy` job adds: every file Omarchy seeded and our configs replace (`tmux`, `lazygit`, `btop`, `starship.toml`, `.bashrc`) is in `.bak` byte for byte; `~/.bashrc.orig` is Omarchy's; `OMARCHY_PATH` still reaches login and interactive shells; `/etc/os-release` is Omarchy's (`ID=omarchy`, `ID_LIKE=arch`) and the installer still took the Arch path; the plan printed the three Omarchy notices.

A vendor that cannot run in CI fails the build until someone decides otherwise: `.github/smoke-allow.txt` is the allow-list (a regex and a reason per line, empty today). An allowed failure still prints a warning on every run. On failure the transcripts are uploaded as the `smoke-<name>` artifact. Every run also writes, per job, a table of how each entry installs on that distro (the porcelain's `<how>` field) to the run's summary page and the `table-<name>` artifact. `.github/smoke-checks.sh` holds the assertions.

## Theme

[Catppuccin Mocha](https://github.com/catppuccin/catppuccin) throughout: ghostty, kitty, starship, bat, btop, eza, Neovim.

Fonts are installed on every run that installs a config, whatever you select: the configs reference them by name, so picking only zsh or starship used to leave a terminal with no font to render. They are skipped where they cannot do anything: no display server, WSL, or a run that skipped the config menu entirely. ghostty uses JetBrainsMono Nerd Font, kitty uses Maple Mono:

| Font | Arch | Debian/Ubuntu |
|------|------|---------------|
| JetBrainsMono Nerd Font | `ttf-jetbrains-mono-nerd` | [nerd-fonts](https://github.com/ryanoasis/nerd-fonts) release zip → `~/.local/share/fonts/JetBrainsMono/` |
| Maple Mono | `maplemono-ttf` *(AUR)* | [maple-font](https://github.com/subframe7536/maple-font) release zip → `~/.local/share/fonts/MapleMono/` |

Neither is packaged in apt, so on Debian/Ubuntu both are pulled straight from their GitHub releases (`fontconfig` is installed first if the image doesn't have it).

## Stow manually

```bash
# direct ~/.config/<name> targets (flat repo structure)
stow --target ~/.config/fastfetch  fastfetch
stow --target ~/.config/ghostty    ghostty
stow --target ~/.config/kitty      kitty
stow --target ~/.config/rofi       rofi
stow --target ~/.config/bat        bat
stow --target ~/.config/btop       btop
stow --target ~/.config/wallpapers wallpapers
stow --target ~/.config/ulauncher  ulauncher
stow --target ~/.config/eza        eza
stow --target ~/.config/nvim       nvim

# starship is a single file: stows directly into ~/.config/
stow --target ~/.config starship

# ~ target
stow --target ~ zsh
stow --target ~ git

# custom target
stow --target ~/scripts/pvpn proton-vpn
```

## Kitty config

`kitty.conf` includes `custom.conf`. Theme colors live in `current-theme.conf` (Catppuccin Mocha). `session.conf` sets the startup state.

## Zsh plugins (via Zinit)

`zsh-autosuggestions`, `fast-syntax-highlighting`, `zsh-completions`, `zsh-you-should-use`, all self-installed on first shell launch.

Optional dep tools are guarded with `command -v` so the shell starts cleanly if any are missing.

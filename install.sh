#!/usr/bin/env bash

# ── Interpreter guard ─────────────────────────────────────────────────────────
# Must stay POSIX until the re-exec below. On Debian and Ubuntu /bin/sh is dash,
# so 'sh install.sh' ignores the shebang and dies on the first array — which
# looks exactly like "the installer does not run on servers". Re-exec instead.
if [ -z "${BASH_VERSION:-}" ]; then
    exec bash "$0" "$@"
fi
# Namerefs (declare -n) need 4.3+; every supported distro ships 5.x.
if [ "${BASH_VERSINFO[0]}" -lt 4 ] || { [ "${BASH_VERSINFO[0]}" -eq 4 ] && [ "${BASH_VERSINFO[1]}" -lt 3 ]; }; then
    echo "This installer needs bash 4.3 or newer (found ${BASH_VERSION})." >&2
    exit 1
fi

# ── Arguments ─────────────────────────────────────────────────────────────────
# Parsed before distro detection, so --help answers on a machine this installer
# does not support rather than being pre-empted by the "Arch, Debian and Ubuntu
# only" exit.
#
# A case, not a list of tests. Unrecognised flags used to be ignored in silence,
# which meant `--dryrun` — or any other near miss — ran a real install, and a
# real install can delete existing configs. Anything unknown is now an error.
DRY_RUN=0
FORCE_GUI=0
RESTORE_BASH=0
UNINSTALL=0
PICK_UNINSTALL=""
BACKUPS_MODE=""
LIST_ONLY=0
OPT_PORCELAIN=0
OPT_ASCII=0
OPT_NO_COLOR=0
PICK_CONFIGS=""
PICK_TOOLS=""
PICK_APPS=""
SELECTION_FLAG_GIVEN=0
# Empty means "nobody said" — the two single-key prompts decide instead.
OPT_PRIVATE=""
OPT_BACKUP_MODE=""
# What backup_file obeys. Set here, not inherited: the run-alone modes call
# backup_file long before show_plan decides it, and a BACKUP_MODE=delete left
# in the caller's environment made --restore-bash rm -rf a real ~/.bashrc.
BACKUP_MODE="backup"
FC_CACHE_PID=""
FONT_PIDS=()

usage() {
    cat <<'USAGE'
Dotfiles installer — Arch Linux, Debian, Ubuntu, Fedora and NixOS.

  bash install.sh [options]

Options:
  --dry-run        Print the plan and exit without changing anything.
  --gui            Offer the GUI configs and apps even with no display server.
  --restore-bash   Undo the zsh setup: the rc files, the .bashrc hand-off hook
                   and the login shell. Runs alone and skips every menu.
  --uninstall[=L]  Unstow the configs this repo installed and put any .bak
                   back. L is a comma-separated list, or every config when
                   left out. Removes no packages — that is a separate
                   decision, and this does not make it for you. Runs alone.
  --backups[=M]    M is "list" (the default) to show every .bak and .old.bak
                   this installer has left in place, or "prune" to delete the
                   older .old.bak generation of each. The pristine copies
                   (.bashrc.orig, settings.json.orig) are never pruned.
  --list           Print every config, tool and app this machine can install —
                   the names --configs/--tools/--apps take — and exit. Installs
                   nothing and asks for nothing, not even a password.
  --porcelain      --list as tab-separated records for scripts instead of
                   the human table; implies --list. Format is documented in
                   list_porcelain() and is meant to stay stable.
  --ascii          Plain ASCII instead of Nerd Font glyphs.
  --no-color       No colour. NO_COLOR is honoured too.
  --configs=LIST   Skip the menu and take these configs. Comma-separated, or
                   "all", or "installed" for everything already on this machine
                   — which is what an update run wants. --tools=LIST and
                   --apps=LIST do the same for the dep tools and the
                   applications. Any of the three may be left out, which means
                   "none of those".
  --private        Answer the privacy prompt with "private": remove every sign
                   the checkout came from a repo at the end of the run.
  --backup-mode=M  Answer the existing-configs prompt. M is "backup" (move to
                   .bak) or "delete" (wipe, no backup kept).
  -h, --help       This text.

Naming a selection with --configs/--tools/--apps means nobody is at the
keyboard: no menu is drawn, and the two prompts are not asked either. They take
the same answers Enter takes — keep, and backup — unless --private or
--backup-mode= says otherwise.

Reached through the hosted bootstrap there is no argv to put a flag in, so each
one also has an environment variable:

  DOTFILES_DRY_RUN   DOTFILES_GUI     DOTFILES_RESTORE_BASH
  DOTFILES_LIST      DOTFILES_ASCII   DOTFILES_NO_COLOR
  DOTFILES_PORCELAIN
  DOTFILES_CONFIGS   DOTFILES_TOOLS   DOTFILES_APPS
  DOTFILES_PRIVATE   DOTFILES_BACKUP_MODE
  DOTFILES_UNINSTALL DOTFILES_BACKUPS

On/off variables (all but CONFIGS, TOOLS, APPS, BACKUP_MODE and BACKUPS) are on when set
to anything except empty, 0, false or no.

  curl -fsSL https://abhiman.io/linux.sh | DOTFILES_GUI=1 bash
USAGE
}

for _arg in "$@"; do
    case "$_arg" in
        --dry-run)      DRY_RUN=1 ;;
        --gui)          FORCE_GUI=1 ;;
        --restore-bash) RESTORE_BASH=1 ;;
        --uninstall)    UNINSTALL=1 ;;
        --uninstall=*)  UNINSTALL=1; PICK_UNINSTALL="${_arg#*=}" ;;
        --backups)      BACKUPS_MODE="list" ;;
        --backups=*)
            BACKUPS_MODE="${_arg#*=}"
            case "$BACKUPS_MODE" in
                list|prune) ;;
                *)  echo "Unknown --backups mode: $BACKUPS_MODE (want list or prune)" >&2
                    exit 2 ;;
            esac ;;
        --list)         LIST_ONLY=1 ;;
        # Implies --list. On its own it used to fall through to a full
        # interactive install — the near miss the error below exists for.
        --porcelain)    OPT_PORCELAIN=1; LIST_ONLY=1 ;;
        --ascii)        OPT_ASCII=1 ;;
        --no-color)     OPT_NO_COLOR=1 ;;
        --configs=*)    PICK_CONFIGS="${_arg#*=}"; SELECTION_FLAG_GIVEN=1 ;;
        --tools=*)      PICK_TOOLS="${_arg#*=}"; SELECTION_FLAG_GIVEN=1 ;;
        --apps=*)       PICK_APPS="${_arg#*=}"; SELECTION_FLAG_GIVEN=1 ;;
        --private)      OPT_PRIVATE=1 ;;
        --backup-mode=*)
            OPT_BACKUP_MODE="${_arg#*=}"
            case "$OPT_BACKUP_MODE" in
                backup|delete) ;;
                *)  echo "Unknown backup mode: $OPT_BACKUP_MODE (want backup or delete)" >&2
                    exit 2 ;;
            esac ;;
        -h|--help)      usage; exit 0 ;;
        *)
            echo "Unknown option: $_arg" >&2
            echo "" >&2
            usage >&2
            exit 2 ;;
    esac
done
unset _arg

# The environment is the only channel that survives `curl … | bash`.
# (Verified against the hosted copy, which is deployed by hand and can lag.)
# A boolean variable is on when set to anything but empty, 0, false or no (any
# case) — DOTFILES_PRIVATE=0 used to switch private mode ON.
env_on() {
    case "${!1:-}" in ""|0|[Ff][Aa][Ll][Ss][Ee]|[Nn][Oo]) return 1 ;; esac
}
env_on DOTFILES_DRY_RUN      && DRY_RUN=1
env_on DOTFILES_GUI          && FORCE_GUI=1
env_on DOTFILES_RESTORE_BASH && RESTORE_BASH=1
if env_on DOTFILES_UNINSTALL; then
    UNINSTALL=1
    case "$DOTFILES_UNINSTALL" in 1|[Tt][Rr][Uu][Ee]|[Yy][Ee][Ss]) ;; *) PICK_UNINSTALL="$DOTFILES_UNINSTALL" ;; esac
fi
if [ -n "${DOTFILES_BACKUPS:-}" ]; then
    case "$DOTFILES_BACKUPS" in
        list|prune) BACKUPS_MODE="$DOTFILES_BACKUPS" ;;
        *)  echo "Unknown DOTFILES_BACKUPS: $DOTFILES_BACKUPS (want list or prune)" >&2
            exit 2 ;;
    esac
fi
env_on DOTFILES_LIST         && LIST_ONLY=1
env_on DOTFILES_PORCELAIN    && { OPT_PORCELAIN=1; LIST_ONLY=1; }
env_on DOTFILES_ASCII        && OPT_ASCII=1
env_on DOTFILES_NO_COLOR     && OPT_NO_COLOR=1
[ -n "${DOTFILES_CONFIGS:-}" ]      && PICK_CONFIGS="$DOTFILES_CONFIGS"
[ -n "${DOTFILES_TOOLS:-}" ]        && PICK_TOOLS="$DOTFILES_TOOLS"
[ -n "${DOTFILES_APPS:-}" ]         && PICK_APPS="$DOTFILES_APPS"
env_on DOTFILES_PRIVATE      && OPT_PRIVATE=1
if [ -n "${DOTFILES_BACKUP_MODE:-}" ]; then
    case "$DOTFILES_BACKUP_MODE" in
        backup|delete) OPT_BACKUP_MODE="$DOTFILES_BACKUP_MODE" ;;
        *)  echo "Unknown DOTFILES_BACKUP_MODE: $DOTFILES_BACKUP_MODE (want backup or delete)" >&2
            exit 2 ;;
    esac
fi

# ── Nobody at the keyboard ────────────────────────────────────────────────────
# A selection given on the command line means this is an unattended run, and
# every prompt in the script has to know that. Settled here, the first point
# where PICK_* are final (flags above, their DOTFILES_* twins just above), and
# not down beside the privacy prompt where it used to live: the apt bootstrap
# runs long before that, and apt_clear_lock's "Stop it and continue?" was
# therefore still asked on a path where UNATTENDED was not yet set — on Ubuntu,
# where unattended-upgrades holds the lock on a fresh image, the documented
# `DOTFILES_CONFIGS=… curl … | bash` waited there forever.
UNATTENDED=0
{ [ -n "$PICK_CONFIGS$PICK_TOOLS$PICK_APPS" ] || [ "$SELECTION_FLAG_GIVEN" = 1 ]; } && UNATTENDED=1

# ── Distro detection ──────────────────────────────────────────────────────────
DISTRO=""
IS_UBUNTU=0
# fedora covers the RHEL family too; this is its own ID, which is what picks
# Docker's repo directory (linux/fedora vs linux/rhel).
OS_ID=""
FEDORA_VERSION=""

if [ -f /etc/arch-release ]; then
    DISTRO="arch"
else
    # Read in subshells: sourcing os-release directly dumps NAME, VERSION,
    # PRETTY_NAME and a dozen more variables into this script's namespace.
    _os_id="" _os_id_like=""
    if [ -f /etc/os-release ]; then
        _os_id="$(. /etc/os-release 2>/dev/null && printf '%s' "${ID:-}")"
        _os_id_like="$(. /etc/os-release 2>/dev/null && printf '%s' "${ID_LIKE:-}")"
    fi
    if [[ "$_os_id" == "arch" || "$_os_id_like" == *arch* ]]; then
        DISTRO="arch"
    elif [[ "$_os_id" == "ubuntu" || "$_os_id_like" == *ubuntu* ]]; then
        DISTRO="debian"; IS_UBUNTU=1
    elif [[ "$_os_id" == "debian" || "$_os_id_like" == *debian* ]]; then
        DISTRO="debian"
    elif [[ "$_os_id" == "nixos" ]]; then
        DISTRO="nix"
    elif [[ "$_os_id" =~ ^(fedora|rhel|centos|rocky|almalinux|alma)$ \
            || "$_os_id_like" == *fedora* || "$_os_id_like" == *rhel* ]]; then
        DISTRO="fedora"
    fi
    OS_ID="$_os_id"
    # Major version only. Proton's fedora-N-stable repo carries proton-vpn-cli
    # 1.x from 43 up; 42 stops at 0.1.x, which pvpn.zsh does not speak.
    if [ "$DISTRO" = fedora ] && [ "$OS_ID" = fedora ]; then
        FEDORA_VERSION="$(. /etc/os-release 2>/dev/null && printf '%s' "${VERSION_ID%%.*}")"
    fi
    unset _os_id _os_id_like
fi

if [ -z "$DISTRO" ]; then
    echo "This installer supports Arch Linux, Debian, Ubuntu, Fedora and NixOS only." >&2
    exit 1
fi

# nix profile installs land here; on NixOS it is already on PATH, a bare nix
# install in a container or a fresh login may not have it yet.
if [[ "$DISTRO" == "nix" ]]; then
    case ":$PATH:" in *":$HOME/.nix-profile/bin:"*) ;; *) PATH="$HOME/.nix-profile/bin:$PATH" ;; esac
fi

# Omarchy (Arch + Hyprland). Display and plan logic only: nothing that gets
# installed depends on it. The first tree with a config/ dir wins, so OMARCHY_PATH
# can point a test at a fake one; v4 is /usr/share/omarchy, v3 lived in $HOME.
OMARCHY_DIR=""
for _d in "${OMARCHY_PATH:-}" /usr/share/omarchy "$HOME/.local/share/omarchy"; do
    [ -n "$_d" ] && [ -d "$_d/config" ] && { OMARCHY_DIR="${_d%/}"; break; }
done
unset _d

DOTFILES_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" &>/dev/null && pwd)"
START_TS=$SECONDS

# ── Where configs live ───────────────────────────────────────────────────────
# $HOME/.config was hardcoded at fifteen call sites, which is the same
# portability rule this repo already applies to /home/<user> paths: honoured
# everywhere or honoured nowhere. XDG_CONFIG_HOME unset means ~/.config, so
# every path and every line of output below is byte-identical on a machine
# that does not set it.
XDG_CONFIG="${XDG_CONFIG_HOME:-$HOME/.config}"
XDG_DATA="${XDG_DATA_HOME:-$HOME/.local/share}"
# The display form: ~ where the path is $HOME or under it, the full path where
# it is not. A bare prefix match is not "under": with HOME=/home/abhi it made
# /home/abhik/.config read ~k/.config. Every path echoed to the user goes
# through this; sets <var> rather than printing, so it costs no fork.
home_shown() {                  # home_shown <var> <path>
    case "$2" in
        "$HOME")   printf -v "$1" '%s' \~ ;;
        "$HOME"/*) printf -v "$1" '%s/%s' \~ "${2#"$HOME"/}" ;;
        *)         printf -v "$1" '%s' "$2" ;;
    esac
}
home_shown XDG_SHOWN "$XDG_CONFIG"
# The checkout, as shown: a clone is not always ~/dotfiles, and "re-run with
# bash ~/dotfiles/install.sh" named a file that is not there.
home_shown DOTFILES_SHOWN "$DOTFILES_DIR"

# ── Headless detection ────────────────────────────────────────────────────────
# On a cloud VPS or a container there is no display server, so terminal
# emulators, the launchers and every GUI app are unusable — and pull hundreds of
# MB of X/GTK libraries to sit unused. Detect it and drop them from the menus.
# --gui forces the full desktop menus (e.g. provisioning a box before its DE).
# WSL runs a real Ubuntu/Debian userland under Windows. Package installs behave
# normally; what differs is that the terminal is a Windows program, so fonts
# have to be installed on the Windows side to have any effect.
IS_WSL=0
if [ -n "${WSL_DISTRO_NAME:-}" ] || [ -d /run/WSL ] \
   || grep -qi microsoft /proc/sys/kernel/osrelease 2>/dev/null; then
    IS_WSL=1
fi

IS_HEADLESS=0
detect_headless() {
    # A live display server is conclusive
    [ -n "${DISPLAY:-}" ]         && return 1
    [ -n "${WAYLAND_DISPLAY:-}" ] && return 1

    # Installed session files are the only other trustworthy signal.
    #
    # The systemd default target is not, and used to be checked here: Ubuntu
    # server images ship graphical.target with no desktop installed at all, so
    # every such VPS looked like a workstation — GUI configs offered, and both
    # Nerd Fonts downloaded onto a machine with nothing to render them.
    local _d
    for _d in /usr/share/xsessions /usr/share/wayland-sessions; do
        [ -d "$_d" ] && find "$_d" -name '*.desktop' -print -quit 2>/dev/null | grep -q . && return 1
    done
    return 0
}
detect_headless && IS_HEADLESS=1
[ "$FORCE_GUI" -eq 1 ] && IS_HEADLESS=0
# --uninstall and --backups walk CONFIGS/APPS_LIST, which are filtered by this
# flag at their declaration. A box provisioned with --gui and reached later over
# a bare tty left ghostty and kitty stowed, and unlisted, by a plain --uninstall.
{ [ "$UNINSTALL" -eq 1 ] || [ -n "$BACKUPS_MODE" ]; } && IS_HEADLESS=0

# Remove every listed item from the named array (headless GUI filtering)
strip_items() {
    local -n _target="$1"; shift
    local _keep=() _item _drop _skip
    for _item in "${_target[@]}"; do
        _skip=0
        for _drop in "$@"; do [[ "$_item" == "$_drop" ]] && { _skip=1; break; }; done
        [ "$_skip" -eq 0 ] && _keep+=("$_item")
    done
    _target=("${_keep[@]}")
}

GUI_CONFIGS=(ghostty kitty rofi ulauncher mpv)
GUI_APPS=(brave-beta brave-stable vscode vscode-insiders zed antigravity-ide antigravity notion obsidian claude-desktop chatgpt slack discord-canary alacritty wezterm vicinae vlc obs-studio zoom bitwarden keepassxc localsend wispr-flow emdash t3code photocraft postman)

# No fallback to a shared /tmp. Everything below writes here — the bashrc
# rewrite, downloaded keyrings that get sudo-installed into /etc — and in a
# world-writable directory those become predictable paths an attacker can
# pre-plant a symlink at. If a private temp dir cannot be made, stop.
RUN_TMPDIR="$(mktemp -d "${TMPDIR:-/tmp}/dotfiles-install_XXXXXX" 2>/dev/null)" || {
    echo "Could not create a private temporary directory — refusing to run." >&2
    exit 1
}

# Everything the run downloads goes under RUN_TMPDIR, so an interrupt mid-install
# does not leave .deb files and unpacked tarballs behind in /tmp.
_cleanup() {
    # Kill the sleep the keepalive forked before the loop itself: killing only
    # the subshell reparents a live sleep to init, where it sits for up to four
    # minutes after we are gone.
    # First, so an interrupt inside the menu leaves a terminal that still echoes.
    tui_cleanup 2>/dev/null
    if [ -n "${_SUDO_KEEPALIVE:-}" ]; then
        pkill -P "$_SUDO_KEEPALIVE" 2>/dev/null
        kill "$_SUDO_KEEPALIVE" 2>/dev/null
    fi
    if [ -n "${FC_CACHE_PID:-}" ]; then
        kill "$FC_CACHE_PID" 2>/dev/null || true
    fi
    if [ "${#FONT_PIDS[@]}" -gt 0 ]; then
        for _fpid in "${FONT_PIDS[@]}"; do
            pkill -P "$_fpid" 2>/dev/null || true
            kill "$_fpid" 2>/dev/null || true
        done
        unset _fpid
    fi
    if [ -n "${SPIN_PID:-}" ]; then
        kill "$SPIN_PID" 2>/dev/null
        SPIN_PID=""
        printf '\r\033[K'
    fi
    [ "${RUN_TMPDIR:-/tmp}" != "/tmp" ] && rm -rf "$RUN_TMPDIR"
    # wire_claude_statusline's atomic-rename tmp file lives in ~/.claude/ itself
    # (not RUN_TMPDIR above — see its own comment on why), so an interrupt
    # between mktemp and the mv/rm that consumes it — Ctrl-C while the embedded
    # python3 step runs, say — would otherwise orphan it there permanently.
    [ -n "${_CC_STATUSLINE_TMP:-}" ] && rm -f "$_CC_STATUSLINE_TMP" 2>/dev/null
    # A reset for colour that was never emitted is not a no-op: it is a stray
    # escape glued to the end of stdout. --list is meant to be captured
    # (`names=$(install.sh --list)`), so it must not pay for a safety net that
    # exists for a run interrupted mid-colour.
    [ "${LIST_ONLY:-0}" -eq 1 ] || [ "${USE_COLOR:-1}" -eq 0 ] || echo -ne "\033[0m"
}

# A trap that only cleans up does not stop anything: bash runs the handler and
# then carries on with the next command, so Ctrl-C during a wait printed the
# cleanup and went straight back to waiting. Interrupt has to exit — the EXIT
# trap then does the cleanup exactly once.
_interrupt() {
    trap - INT TERM
    echo -e "\n${C_MAIN:-}${C_BOLD:-} ${G_END:-} ${C_RED:-}${G_FAIL:-} ${C_RESET:-}Interrupted — nothing further was changed.\n"
    exit 130
}
trap _cleanup EXIT
trap _interrupt INT TERM

# ── Interactive input source ──────────────────────────────────────────────────
# Every prompt must read from the terminal, never stdin: reached through
# `curl … | bash` (the documented bootstrap path) stdin is the download stream,
# so a plain `read` silently eats script text instead of waiting for input.
# The permission test is not enough: with no controlling terminal (setsid, a
# detached session, some CI runners) /dev/tty exists and is mode 0666, so
# [ -r /dev/tty ] passes while every open fails with ENXIO. Each prompt then
# returns instantly with an empty answer and the run charges through the menus
# on garbage. Actually open it.
if { : < /dev/tty; } 2>/dev/null; then
    TTY_IN=/dev/tty
elif [ -t 0 ]; then
    TTY_IN=/dev/stdin
elif [ "$LIST_ONLY" -eq 1 ]; then
    # --list reads nothing, so it is the one mode that has no terminal to need:
    # `bash install.sh --list | grep ori` must answer, not refuse.
    TTY_IN=/dev/null
else
    echo "This installer is interactive and needs a terminal." >&2
    echo "Clone the repo and run it directly:  bash install.sh" >&2
    exit 1
fi

# ── Terminal capabilities ─────────────────────────────────────────────────────
# A server console is not a desktop terminal. The Linux VT ignores 24-bit
# colour, a non-UTF-8 locale turns every box-drawing character into garbage,
# and no server has a Nerd Font installed — which is why this UI arrives as a
# wall of tofu over SSH. Detect the cases that are actually detectable and fall
# back to plain ASCII. --ascii and --no-color force it; NO_COLOR is honoured.
USE_COLOR=1
USE_GLYPHS=1
[ "$OPT_ASCII" -eq 1 ]    && USE_GLYPHS=0
[ "$OPT_NO_COLOR" -eq 1 ] && USE_COLOR=0
[ -n "${NO_COLOR:-}" ] && USE_COLOR=0
case "${TERM:-}" in
    dumb|linux|vt*|"") USE_COLOR=0; USE_GLYPHS=0 ;;
esac
case "${LC_ALL:-${LC_CTYPE:-${LANG:-}}}" in
    *UTF-8*|*utf-8*|*UTF8*|*utf8*) : ;;
    *) USE_GLYPHS=0 ;;
esac
[ -t 1 ] || { USE_COLOR=0; USE_GLYPHS=0; }

if [ "$USE_GLYPHS" -eq 1 ]; then
    G_TOP='╭─' ; G_MID='│'  ; G_END='╰─'
    G_ARROW='❯'; G_OK='✔'   ; G_FAIL='✘'
    G_INFO='󰓅' ; G_SUM='󰄴'  ; G_RULE='─' ; G_DOT='·' ; G_PICK='●'
    # Menu-only glyphs. Every one of these is a single column wide, which the
    # menu's padding depends on — G_OK is not reused for the checkbox because
    # its ASCII form is '[ok]', four columns inside a three-column box.
    G_BTL='╭'  ; G_BTR='╮' ; G_BBL='╰' ; G_BBR='╯' ; G_BH='─' ; G_BV='│'
    G_TAB='▌'  ; G_TICK='✔'; G_ELLIPSIS='…'
    G_LEFT='←' ; G_RIGHT='→' ; G_UP='↑' ; G_DOWN='↓'
else
    G_TOP='+-' ; G_MID='|'  ; G_END='+-'
    G_ARROW='>'; G_OK='[ok]'; G_FAIL='[!]'
    G_INFO='*' ; G_SUM='='  ; G_RULE='-' ; G_DOT='.' ; G_PICK='x'
    G_BTL='+'  ; G_BTR='+' ; G_BBL='+' ; G_BBR='+' ; G_BH='-' ; G_BV='|'
    G_TAB='>'  ; G_TICK='x'; G_ELLIPSIS='~'
    G_LEFT='<' ; G_RIGHT='>' ; G_UP='^' ; G_DOWN='v'
fi

# ── Palette ───────────────────────────────────────────────────────────────────
# $'…', so these hold a real escape character rather than the four letters
# \033 waiting for an `echo -e` to expand them. Every `echo -e` here is unchanged
# by that — it passes a real escape straight through — and the menu, which
# builds a whole frame and writes it with one `printf '%s'`, would otherwise
# print the escapes as visible text.
C_MAIN=$'\033[38;2;202;169;224m'
C_ACCENT=$'\033[38;2;145;177;240m'
C_DIM=$'\033[38;2;129;122;150m'
C_GREEN=$'\033[38;2;166;209;137m'
C_YELLOW=$'\033[38;2;229;200;144m'
C_RED=$'\033[38;2;231;130;132m'
C_TEAL=$'\033[38;2;148;226;213m'
C_BOLD=$'\033[1m'
C_RESET=$'\033[0m'

if [ "$USE_COLOR" -eq 0 ]; then
    C_MAIN='' C_ACCENT='' C_DIM='' C_GREEN='' C_YELLOW='' C_RED='' C_TEAL='' C_BOLD='' C_RESET=''
fi

# ── UI helpers ────────────────────────────────────────────────────────────────
header() {
    [ "$USE_COLOR" -eq 1 ] && clear
    local _rule=""; local _i
    for ((_i = 0; _i < 54; _i++)); do _rule+="$G_RULE"; done
    echo ""
    echo -e "${C_MAIN}  ${_rule}${C_RESET}"
    echo -e "        ${C_ACCENT}${C_BOLD}${G_SUM}  D O T F I L E S${C_RESET}  ${C_DIM}${G_DOT}${C_RESET}  ${C_TEAL}${C_BOLD}I N S T A L L E R${C_RESET}"
    echo -e "${C_MAIN}  ${_rule}${C_RESET}"
    echo ""
    local _distro_label
    case "$DISTRO" in
        arch)   _distro_label="Arch Linux" ;;
        debian) [ "$IS_UBUNTU" -eq 1 ] && _distro_label="Ubuntu" || _distro_label="Debian" ;;
        fedora) [ "$OS_ID" = fedora ] && _distro_label="Fedora" || _distro_label="Fedora-family (${OS_ID:-rhel})" ;;
        nix)    _distro_label="NixOS" ;;
    esac
    [ "$IS_WSL" -eq 1 ] && _distro_label="${_distro_label} on WSL"
    echo -e "      ${C_DIM}${_distro_label}  ${G_DOT}  GNU Stow  ${G_DOT}  Catppuccin Mocha${C_RESET}"
    if [ "$IS_HEADLESS" -eq 1 ]; then
        echo ""
        echo -e "      ${C_YELLOW}headless — no display server detected${C_RESET}"
        echo -e "      ${C_DIM}GUI configs and apps hidden  ${G_DOT}  pass --gui to show them${C_RESET}"
    fi
    echo ""
}

info()    { echo -e "${C_MAIN}${C_BOLD} ${G_TOP} ${G_INFO} $1${C_RESET}"; }
# Space-joined arrays turn into one run-on the moment an entry has a space in
# it — "Claude Code CLI Codex CLI Cursor CLI" reads as one item, or six. Every
# user-facing list of names goes through here.
join_list() { local out="" x; for x in "$@"; do out+="${out:+, }$x"; done; printf '%s' "$out"; }
substep() { echo -e "${C_MAIN}${C_BOLD} ${G_MID}  ${C_DIM}${G_ARROW} ${C_RESET}$1"; }
success() { echo -e "${C_MAIN}${C_BOLD} ${G_END} ${C_GREEN}${G_OK} ${C_RESET}$1\n"; }
error()   { echo -e "${C_MAIN}${C_BOLD} ${G_END} ${C_RED}${G_FAIL} ${C_RESET}$1\n"; }

# ── A sign of life for the silent steps ──────────────────────────────────────
# Package installs run with their output discarded, so a slow mirror looks
# exactly like a hung script — "is it stuck?" is the one question this UI could
# not answer. This draws a single line in place and erases it when the step
# ends, so nothing it printed survives the run.
#
# It never starts unless USE_COLOR is on, and USE_COLOR is already tied to
# stdout being a terminal — so piped, redirected, under TERM=dumb or --no-color
# there is no spinner at all and captured output is byte-for-byte what it was.
# One writer at a time: a nested spin_start is a no-op rather than a second
# process drawing over the first.
SPIN_PID=""
spin_start() {
    [ "$USE_COLOR" -eq 1 ] || return 0
    [ -z "$SPIN_PID" ] || return 0
    # Starts on '/' rather than '|' only so the backslash is not the last
    # character: a single-quoted string ending in one is legal but reads as a
    # botched escape, to a human and to shellcheck alike.
    local frames='/-\|'
    # Sliced with ${var:i:1}, which counts characters, not bytes — safe here
    # only because USE_GLYPHS is already gated on a UTF-8 locale.
    [ "$USE_GLYPHS" -eq 1 ] && frames='⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏'
    (
        trap 'exit 0' TERM INT
        local t0=$SECONDS i=0 t f
        while :; do
            f="${frames:$(( i % ${#frames} )):1}"
            t=$(( SECONDS - t0 ))
            # The elapsed count only appears once a step is slow enough to
            # worry about, so a fast install stays a bare spinner.
            if [ "$t" -ge 3 ]; then
                printf '\r%b     %s  %ss%b' "$C_MAIN$C_BOLD" "$f" "$t" "$C_RESET"
            else
                printf '\r%b     %s%b' "$C_MAIN$C_BOLD" "$f" "$C_RESET"
            fi
            i=$(( i + 1 ))
            sleep 0.2
        done
    ) &
    SPIN_PID=$!
}

spin_stop() {
    [ -n "$SPIN_PID" ] || return 0
    kill "$SPIN_PID" 2>/dev/null
    wait "$SPIN_PID" 2>/dev/null
    SPIN_PID=""
    printf '\r\033[K'
}

# ── The menu ─────────────────────────────────────────────────────────────────
# One screen with four tabs — dotfiles, tools, apps, and what you have ticked.
# It replaces three separate fzf multi-selects, and it is drawn here rather than
# shelled out to because the shelling out was the slow part: a redraw is string
# building plus one write, with no process started after the first frame.
#
# Two rules keep the columns straight, and both were bugs first:
#   · anything that gets padded is ASCII. printf pads %s by bytes, so a cell
#     holding ● or a Nerd Font glyph comes out a different width than one that
#     does not, and every column after it steps sideways.
#   · colour wraps an already-padded plain string, never goes inside one.
TUI_ROWS=24; TUI_COLS=80
TUI_NAMEW=20; TUI_STATEW=10

# stty, not tput: tput needs a terminfo entry for $TERM and fails outright on a
# terminal it has never heard of, and a frame drawn to the wrong size wraps
# every line and scrolls the screen to pieces.
tui_size() {
    local sz=""
    sz=$(stty size <"$TTY_IN" 2>/dev/null) || sz=""
    if [[ "$sz" =~ ^([0-9]+)[[:space:]]+([0-9]+)$ ]]; then
        TUI_ROWS=${BASH_REMATCH[1]}; TUI_COLS=${BASH_REMATCH[2]}
    else
        TUI_ROWS=$(tput lines 2>/dev/null) || return 1
        TUI_COLS=$(tput cols  2>/dev/null) || return 1
    fi
    [[ "$TUI_ROWS" =~ ^[0-9]+$ ]] && [[ "$TUI_COLS" =~ ^[0-9]+$ ]] || return 1
    # tui_draw's row needs liw >= 2+3+1+NAMEW+1+STATEW+1+6 (the description
    # column's own floor) before its width math holds up; below that, descw
    # gets clamped to 6 while liw stays too small to hold it and the box
    # overflows instead of falling back to the numbered list. 60 was a round
    # number, not this number — it let 60..72 through and broke the frame.
    local _floor_cols=$(( 43 + TUI_NAMEW + TUI_STATEW ))
    (( TUI_ROWS >= 14 )) && (( TUI_COLS >= _floor_cols ))
}

# Deliberately hard to fail into the fallback: colour and glyphs are adapted
# rather than bailed on, so only a terminal that genuinely cannot show this —
# no tty, no size, or one that says outright that it cannot draw — gets the
# numbered list instead.
tui_available() {
    [ -r "$TTY_IN" ] || return 1
    case "${TERM:-}" in ''|dumb|unknown) return 1 ;; esac
    tui_size
}

# ── item table ───────────────────────────────────────────────────────────────
# Built once from the same arrays and maps the rest of the script uses, so a new
# config or app shows up here by being added there.
declare -a T_KEY=() T_NAME=() T_DESC=() T_SEC=() T_PKG=() T_TICK=() T_NOTE=()
declare -a T_STATE=() T_CELL=() T_NPAD_ON=() T_NPAD_OFF=()
# Filled in after the table is built, and sparse: T_CFG is linked/yours/new and
# T_TGT where it lands, for the rows that stow something; T_HOW is how the row
# installs; T_GRP is the apps tab's heading. All of it is worked out here, once,
# because the details pane reads it on every frame and the draw path must not
# fork — config_target used to be called from there, one subshell per redraw.
declare -a T_CFG=() T_TGT=() T_HOW=() T_GRP=()

tui_add() {                     # tui_add <key> <name> <desc> <section> <package> <note>
    T_KEY+=("$1"); T_NAME+=("$2"); T_DESC+=("$3"); T_SEC+=("$4"); T_PKG+=("$5")
    T_NOTE+=("${6:-}"); T_TICK+=(0); T_STATE+=(new)
}

# What to ask the package manager (or PATH) about, for one menu entry. The
# three callers that need it — the menu's item table, --list --porcelain, and
# the `installed` selection keyword — each had their own copy of this case,
# which is two more than a rule this small survives.
item_probe() {                  # item_probe <dotfiles|tools|apps> <key>
    case "$1" in
        dotfiles) printf '%s' "${PKG_MAP[$2]}" ;;
        tools)    dep_pkg_name "$2" ;;
        apps)
            if [[ "$(app_type_resolved "$2")" == "curl" ]]; then
                printf '%s' "${APP_BIN[$2]:-$2}"
            else
                app_pkg_name "$2"
            fi ;;
    esac
}

# Is the thing item_probe named already here? Reads the one-time snapshot, so
# scan_installed_pkgs has to have run. Three ways to be installed: a package
# the manager knows, a curl CLI in its own bin dir, or a binary put there by
# something else entirely (the starship script, the lazygit tarball). A bare
# PATH lookup is only for the first two kinds of probe: applied to a package
# name it finds zed (ZFS's daemon) for the Zed editor and podman's docker shim
# for Docker.
item_installed() {              # item_installed <probe-name>
    local p="$1" k t
    [ -n "$p" ] || return 1
    [ -n "${PKG_HAVE[$p]:-}" ] && return 0
    for k in "${!APP_BIN[@]}"; do
        [ "${APP_BIN[$k]}" = "$p" ] || continue
        app_type_into t "$k"
        [ "$t" = curl ] && curl_app_installed "$p" && return 0
    done
    [ -n "${PKG_BIN[$p]:-}" ] && command -v "${PKG_BIN[$p]}" &>/dev/null && return 0
    # NixOS puts system packages on PATH with no profile entry, so for a
    # nixpkgs attribute the PATH is the answer the package manager cannot give.
    [[ "$DISTRO" == "nix" ]] && command -v "$p" &>/dev/null
}

# Where a dotfiles entry lands. Display form — this is printed, never stowed
# to; the install loop owns the real paths. The details pane and
# --list --porcelain both read it, and they used to disagree because only the
# pane had it.
config_target() {               # config_target <key>
    case "$1" in
        zsh)       printf '~/.zshrc' ;;
        bash)      printf '~/.bashrc' ;;
        git)       printf '~/.gitconfig' ;;
        starship)  printf '%s/starship.toml' "$XDG_SHOWN" ;;
        protonvpn) printf '~/scripts/pvpn/pvpn.zsh' ;;
        grub)      printf '%s' "$(grub_theme_file)" ;;
        *)         printf '%s/%s/' "$XDG_SHOWN" "$1" ;;
    esac
}

# linked / yours / new, for anything this repo stows: every dotfiles entry, and
# the tools and apps that carry a theme. Built from the same tests the plan and
# the install loop use (is_repo_link, dir_target_conflicts, uninstall_is_ours),
# so the menu cannot promise what they will not do. "yours" outranks "linked": a
# directory holding one of our links and one real file of theirs is moved aside
# whole.
config_state() {                # config_state <key> — prints linked, yours or new
    local t; t="$(uninstall_target "$1")"
    case "$1" in
        grub)
            grub_cmd state || echo new ;;
        zsh|bash|git|starship|protonvpn)
            if [ "$1" = protonvpn ] && [ -L "$HOME/scripts/pvpn" ] && ! is_repo_link "$HOME/scripts/pvpn"; then
                echo yours
            elif is_repo_link "$t"; then echo linked
            elif [ -e "$t" ] || [ -L "$t" ]; then echo yours
            else echo new
            fi ;;
        *)  if dir_target_conflicts "$t"; then echo yours
            elif uninstall_is_ours "$1"; then echo linked
            else echo new
            fi ;;
    esac
}

# How one entry gets onto this machine, for the details pane. The mechanism,
# not the package — the pane has a line of its own for that. On Arch the sync db
# answers it (scan_sync_repos), because arch_install tries the repos before the
# AUR and that is the answer that decides; on apt it is whatever ensure_*_deb or
# app type the entry resolves to.
item_how() {                    # item_how <var> <dotfiles|tools|apps> <key> <probe>
    local _h="" _t=""
    [ "$2" = apps ] && _t="$(app_type_resolved "$3")"
    case "$3:$_t" in
        *:curl)          curl_app_source "$3"; _h="curl ${_curl_url}" ;;
        *:chatgpt)       _h="OpenAI's install script, which adds its own pacman repo" ;;
        bash:*)          _h="nothing, bash is already here" ;;
        ccstatusline:*)  _h="nothing: bunx runs it, with bun from the apps tab" ;;
        grub:*)          _h="copies the theme into GRUB's themes directory and sets GRUB_THEME" ;;
        *)
            if [[ "$DISTRO" == "arch" ]]; then
                if [ -n "${PKG_SYNC[$4]:-}" ]; then _h="pacman"; else _h="AUR"; fi
            elif [[ "$DISTRO" == "fedora" ]]; then
                case "$3:$_t" in
                    protonvpn:*)        _h="Proton's own yum repo" ;;
                    *:brave)            _h="Brave's own yum repo" ;;
                    *:vscode*)          _h="Microsoft's yum repo" ;;
                    *:docker)           _h="Docker's own yum repo" ;;
                    fresh:*|pay-respects:*) _h="the upstream release .rpm" ;;
                    # Not "updated on every run": DEB_LATEST, which does that,
                    # is apt-only, and on dnf an installed one is left as it is.
                    lazygit:*|lazydocker:*|starship:*)
                                        _h="the upstream release binary" ;;
                    *)                  _h="dnf" ;;
                esac
            elif [[ "$DISTRO" == "nix" ]]; then
                _h="nix profile (nixpkgs#$4)"
            else
                case "$3" in
                    ghostty)            _h="the ghostty-ubuntu install script" ;;
                    protonvpn)          _h="ProtonVPN's own apt repo" ;;
                    fresh|pay-respects) _h="the upstream release .deb" ;;
                    kitty)              _h="apt when it is 0.37+, else kitty's own installer" ;;
                    gh|delta|zoxide|fzf|fd|bat|fastfetch)
                                        _h="upstream's latest release .deb, updated on every run" ;;
                    lazygit|atuin|ripgrep|btop|jq|starship|micro)
                                        _h="upstream's latest release binary, updated on every run" ;;
                    neovim)             _h="upstream's latest release in /opt/nvim, updated on every run" ;;
                    eza)                _h="eza's own apt repo (upstream's latest)" ;;
                    lazydocker)         _h="the upstream release tarball" ;;
                    yazi)               _h="the upstream musl release .deb" ;;
                    localsend)          _h="the upstream release .deb" ;;
                    bitwarden)          _h="bitwarden.com's .deb" ;;
                    syncthing)          _h="Syncthing's own apt repo" ;;
                    alacritty)          _h="apt, else a PPA" ;;
                    discord-canary)     _h="Discord's own .deb" ;;
                    ulauncher) if [ "$IS_UBUNTU" -eq 1 ]; then _h="a PPA"
                               else _h="the upstream release .deb"; fi ;;
                    *) if [ "${_t:-apt}" = apt ]; then _h="apt"; else _h="the vendor's own apt repo"; fi ;;
                esac
            fi ;;
    esac
    printf -v "$1" '%s' "$_h"
}

# The heading an app sits under: its APP_GROUP when that is one of
# APP_GROUP_ORDER, Other when it is not — a missing or misspelt group is a row
# at the bottom of the tab, never a row that is not there at all.
app_group() {                   # app_group <var> <key>
    local _g=${APP_GROUP[$2]:-} _o
    for _o in "${APP_GROUP_ORDER[@]}"; do
        [ "$_o" = "$_g" ] && { printf -v "$1" '%s' "$_g"; return; }
    done
    printf -v "$1" '%s' Other
}

tui_build_items() {
    local k i
    for k in "${CONFIGS[@]}";   do tui_add "$k" "$k" "${CONFIG_DESC[$k]}" dotfiles "$(item_probe dotfiles "$k")" "${CONFIG_NOTE[$k]:-}"; done
    for k in "${DEPS_LIST[@]}"; do tui_add "$k" "$k" "${DEP_DESC[$k]}"    tools    "$(item_probe tools "$k")"    "${DEP_NOTE[$k]:-}"; done
    for k in "${APPS_LIST[@]}"; do tui_add "$k" "${APP_LABEL[$k]}" "${APP_DESC[$k]:-}" apps "$(item_probe apps "$k")" "${APP_NOTE[$k]:-}"; done
    scan_sync_repos "${T_PKG[@]}"
    for i in "${!T_KEY[@]}"; do
        k=${T_KEY[$i]}
        item_how "T_HOW[$i]" "${T_SEC[$i]}" "$k" "${T_PKG[$i]}"
        if [ "${T_SEC[$i]}" = dotfiles ]; then
            T_TGT[i]=$(config_target "$k"); T_CFG[i]=$(config_state "$k")
        elif has_side_config "$k"; then
            T_TGT[i]="${XDG_SHOWN}/$(side_config_dir "$k")/";  T_CFG[i]=$(config_state "$k")
        fi
        [ "${T_SEC[$i]}" = apps ] && app_group "T_GRP[$i]" "$k"
    done
}

# ── install state ────────────────────────────────────────────────────────────
# Split by cost. "What is installed" is a single local dump and happens before
# the first frame; "what has an update" costs ~170ms on pacman and seconds on
# `apt list --upgradable`, so it runs in the background and the rows fill in
# when it lands. The menu is usable immediately either way.
TUI_UPD_READY=""
TUI_UPD_PID=""

# One pacman -Q / dpkg-query dump of every installed package, done once and
# shared: the TUI needs "is this installed" for every row on screen, and
# show_plan plus the install loops' pre-action checks need the same thing for
# every selected item — a full package-manager query per item, at each of
# those call sites, is what this replaces. Guarded so the second caller (the
# TUI already ran it, or didn't run at all this invocation) does not re-fork
# the same query.
declare -A PKG_HAVE=()
PKG_HAVE_SCANNED=0
scan_installed_pkgs() {
    [ "$PKG_HAVE_SCANNED" -eq 1 ] && return 0
    PKG_HAVE_SCANNED=1
    local name
    case "$DISTRO" in
        arch)
            while read -r name _; do PKG_HAVE[$name]=1; done < <(pacman -Q 2>/dev/null) ;;
        debian)
            while read -r name _; do PKG_HAVE[$name]=1; done \
                < <(dpkg-query -W -f '${Package} ${Status}\n' 2>/dev/null | grep ' installed$') ;;
        fedora)
            while read -r name; do [ -n "$name" ] && PKG_HAVE[$name]=1; done \
                < <(rpm -qa --qf '%{NAME}\n' 2>/dev/null) ;;
        nix)
            while read -r name; do [ -n "$name" ] && PKG_HAVE[$name]=1; done < <(nix_profile_attrs) ;;
    esac
}

# Which of these names the Arch sync repos carry — everything else goes to the
# AUR helper, which is what the details pane and the plan's AUR-helper bootstrap
# row both need to know. One `pacman -Si` for the whole list rather than one per
# name, and read-only: it looks at the local sync db and nothing else. LC_ALL=C
# because pacman translates the "Name" it prints. A no-op on apt.
declare -A PKG_SYNC=()
scan_sync_repos() {             # scan_sync_repos <package>...
    [[ "$DISTRO" == "arch" ]] || return 0
    local name want=()
    for name in "$@"; do [ -n "$name" ] && want+=("$name"); done
    [ "${#want[@]}" -gt 0 ] || return 0
    while read -r name; do [ -n "$name" ] && PKG_SYNC[$name]=1; done \
        < <(LC_ALL=C pacman -Si "${want[@]}" 2>/dev/null | sed -n 's/^Name *: *//p')
}

tui_scan_installed() {
    scan_installed_pkgs
    local i
    for i in "${!T_KEY[@]}"; do
        if item_installed "${T_PKG[$i]}"; then
            T_STATE[$i]=installed
        else
            T_STATE[$i]=new
        fi
    done
}

tui_start_upgrade_scan() {
    local tmp; tmp=$(mktemp -p "$RUN_TMPDIR" upd_XXXXXX)
    TUI_UPD_READY="${tmp}.ready"
    # The redirect is on the whole block, not just the scan inside it: when
    # tui_cleanup kills this, bash announces the dead job from in here
    # ("Terminated  apt list --upgradable | ...") and the mv below can lose its
    # race with cleanup's rm and complain about a file that is already gone.
    # Both would land on the terminal we have just put back.
    {
        case "$DISTRO" in
            arch)   pacman -Qu 2>/dev/null | cut -d' ' -f1 > "$tmp" ;;
            debian) apt list --upgradable 2>/dev/null | cut -d/ -f1 > "$tmp" ;;
            # name.arch per line, from the metadata cache only (-C): no refresh
            # before Proceed.
            fedora) dnf -q -C check-upgrade 2>/dev/null | awk 'NF>=3{print $1}' | sed 's/\.[^.]*$//' > "$tmp" ;;
            *)      : > "$tmp" ;;
        esac
        # Renamed only once complete, so a half-written file is never read.
        mv "$tmp" "$TUI_UPD_READY"
    } 2>/dev/null &
    TUI_UPD_PID=$!
}

tui_apply_upgrades() {
    local -A upd=()
    local name i
    while read -r name; do [ -n "$name" ] && upd[$name]=1; done < "$TUI_UPD_READY"
    rm -f "$TUI_UPD_READY"
    for i in "${!T_KEY[@]}"; do
        [ "${T_STATE[$i]}" = installed ] && [ -n "${upd[${T_PKG[$i]}]:-}" ] && T_STATE[$i]=update
    done
    tui_build_cells
}

# ── cells ────────────────────────────────────────────────────────────────────
# The padded name and the state column are the same strings every redraw, so
# they are built once per state change instead of once per frame.
tui_pad() {                     # tui_pad <var> <text> <width>
    local _p_t=$2 _p_w=$3
    (( ${#_p_t} > _p_w )) && _p_t="${_p_t:0:_p_w-1}$G_ELLIPSIS"
    printf -v "$1" '%-*s' "$_p_w" "$_p_t"
}

tui_build_cells() {
    local i c s
    T_CELL=(); T_NPAD_ON=(); T_NPAD_OFF=()
    for i in "${!T_KEY[@]}"; do
        # A dotfiles row is a config, so its column says what happens to the
        # config: already ours, somebody's file about to be moved aside, or
        # nothing there yet. "fastfetch installed" said none of that. The
        # package it needs is in the details pane.
        s=${T_STATE[$i]}
        [ "${T_SEC[$i]}" = dotfiles ] && s=${T_CFG[$i]:-new}
        case "$s" in
            installed|linked) tui_pad c "$s"  $TUI_STATEW; T_CELL+=("${C_GREEN}${c}${C_RESET}")  ;;
            update|yours)     tui_pad c "$s"  $TUI_STATEW; T_CELL+=("${C_YELLOW}${c}${C_RESET}") ;;
            *)                tui_pad c 'new' $TUI_STATEW; T_CELL+=("${C_DIM}${c}${C_RESET}")    ;;
        esac
        tui_pad c "${T_NAME[$i]}" $TUI_NAMEW
        T_NPAD_ON+=("${C_GREEN}${C_BOLD}${c}${C_RESET}")
        T_NPAD_OFF+=("${c}")
    done
}

# ── view ─────────────────────────────────────────────────────────────────────
TUI_TABS=(dotfiles tools apps selected)
TUI_TAB=0; TUI_CUR=0; TUI_TOP=0; TUI_FILTER=""; TUI_TOTAL=0; TUI_NVIEW=0
# A view entry is an item index, or one of two things that are not items:
# "#<text>", a heading nothing can land on or tick, and "@private", the
# privacy toggle at the foot of the selected tab. Everything that walks the view
# to tick rows skips both; only the cursor and space know about the toggle.
declare -a TUI_VIEW=()
declare -A TUI_CNT=()

tui_build_view() {
    TUI_VIEW=(); TUI_TOTAL=0
    local sec=${TUI_TABS[$TUI_TAB]} i f=${TUI_FILTER,,} hay g head
    local -a hits=()
    for i in "${!T_KEY[@]}"; do
        if [ "$sec" = selected ]; then
            [ "${T_TICK[$i]}" = 1 ] || continue
        else
            [ "${T_SEC[$i]}" = "$sec" ] || continue
        fi
        TUI_TOTAL=$(( TUI_TOTAL + 1 ))
        if [ -n "$f" ]; then
            hay="${T_NAME[$i]} ${T_DESC[$i]}"
            [[ "${hay,,}" == *"$f"* ]] || continue
        fi
        hits+=("$i")
    done
    TUI_NVIEW=${#hits[@]}
    if [ "$sec" = apps ]; then
        # A heading for every group with a row left in it after the filter, in
        # APP_GROUP_ORDER, then Other for whatever is not in one.
        for g in "${APP_GROUP_ORDER[@]}" Other; do
            head=1
            for i in "${hits[@]}"; do
                [ "${T_GRP[$i]}" = "$g" ] || continue
                [ "$head" = 1 ] && { TUI_VIEW+=("#$g"); head=0; }
                TUI_VIEW+=("$i")
            done
        done
    else
        TUI_VIEW=("${hits[@]}")
    fi
    [ "$sec" = selected ] && TUI_VIEW+=("#privacy" "@private")
    (( TUI_CUR >= ${#TUI_VIEW[@]} )) && TUI_CUR=$(( ${#TUI_VIEW[@]} - 1 ))
    (( TUI_CUR < 0 )) && TUI_CUR=0
    tui_move 0
}

# Move the cursor by <n> rows and land on something it can act on: past a
# heading in the direction of travel, and back the other way when that runs off
# the end — PgUp onto the first heading lands on the row under it.
tui_move() {                    # tui_move <n>
    local n=${#TUI_VIEW[@]} c=$(( TUI_CUR + $1 )) d=1 guard=0
    (( n == 0 )) && { TUI_CUR=0; return; }
    (( $1 < 0 )) && d=-1
    (( c < 0 )) && c=0
    (( c >= n )) && c=$(( n - 1 ))
    while [[ ${TUI_VIEW[c]} == \#* ]] && (( guard++ < 2 * n )); do
        c=$(( c + d ))
        if (( c < 0 || c >= n )); then d=$(( -d )); c=$(( c + d )); fi
    done
    TUI_CUR=$c
}

tui_recount() {
    local i s
    # No separate [total]: the selected tab holds every ticked row by
    # definition, so it was the same number counted twice per redraw.
    for s in "${TUI_TABS[@]}"; do TUI_CNT[$s]=0; done
    for i in "${!T_KEY[@]}"; do
        [ "${T_TICK[$i]}" = 1 ] || continue
        s=${T_SEC[$i]}
        TUI_CNT[$s]=$(( ${TUI_CNT[$s]} + 1 ))
        TUI_CNT[selected]=$(( ${TUI_CNT[selected]} + 1 ))
    done
}

# ── boxes ────────────────────────────────────────────────────────────────────
tui_rep() {                     # tui_rep <var> <char> <n>
    local _r_o
    (( $3 <= 0 )) && { printf -v "$1" '%s' ""; return; }
    printf -v _r_o '%*s' "$3" ''
    [ "$2" = ' ' ] || _r_o=${_r_o// /$2}
    printf -v "$1" '%s' "$_r_o"
}

tui_box_top() {                 # tui_box_top <var> <width> <label>
    local _b_f
    if [ -n "$3" ]; then
        tui_rep _b_f "$G_BH" $(( $2 - 6 - ${#3} ))
        printf -v "$1" '%s%s%s %s%s%s %s%s%s%s' \
            "$C_DIM" "$G_BTL" "$G_BH" "$C_TEAL" "$3" "$C_DIM" "$G_BH" "$_b_f" "$G_BTR" "$C_RESET"
    else
        tui_rep _b_f "$G_BH" $(( $2 - 2 ))
        printf -v "$1" '%s%s%s%s%s' "$C_DIM" "$G_BTL" "$_b_f" "$G_BTR" "$C_RESET"
    fi
}

tui_box_bottom() {              # tui_box_bottom <var> <width>
    local _b_f; tui_rep _b_f "$G_BH" $(( $2 - 2 ))
    printf -v "$1" '%s%s%s%s%s' "$C_DIM" "$G_BBL" "$_b_f" "$G_BBR" "$C_RESET"
}

# A content row: border, space, body, padding, space, border. The body arrives
# already coloured, with its *plain* length, which is what the padding uses.
tui_box_row() {                 # tui_box_row <var> <width> <body> <plain-length>
    local _b_p="" _b_n=$(( $2 - 4 - $4 ))
    (( _b_n > 0 )) && printf -v _b_p '%*s' "$_b_n" ''
    printf -v "$1" '%s%s%s %s%s %s%s%s' \
        "$C_DIM" "$G_BV" "$C_RESET" "$3" "$_b_p" "$C_DIM" "$G_BV" "$C_RESET"
}

# ── right pane ───────────────────────────────────────────────────────────────
# Kept as plain text plus a colour so the frame can pad it by length without
# counting escape sequences. Wrapped here, at the pane's width, rather than cut
# at the frame: a pane that exists to show a description used to show
# "beta c…". A labelled line's continuation hangs under its value.
declare -a TUI_PTXT=() TUI_PCLR=() TUI_PLBL=()
TUI_PW=40
tui_pane_add() {                # tui_pane_add <text> <colour> [label width]
    local t=$1 l=${3:-0} w=$TUI_PW chunk cut ind=""
    (( l > 0 && l < w - 8 )) && printf -v ind '%*s' "$l" ''
    while (( ${#t} > w )); do
        chunk=${t:0:w+1}
        # The last space that still fits, as long as it is past the label;
        # failing that the last slash, so a URL breaks between its parts.
        cut=${chunk% *}
        if [ "$cut" != "$chunk" ] && (( ${#cut} > ${#ind} )); then chunk=$cut
        else
            chunk=${t:0:w}; cut=${chunk%/*}
            [ "$cut" != "$chunk" ] && (( ${#cut} > ${#ind} )) && chunk="$cut/"
        fi
        TUI_PTXT+=("$chunk"); TUI_PCLR+=("$2"); TUI_PLBL+=("$l")
        t=${t:${#chunk}}; t="${ind}${t# }"
    done
    TUI_PTXT+=("$t"); TUI_PCLR+=("$2"); TUI_PLBL+=("$l")
}

# The privacy toggle's own details: what private mode removes, worked out once
# when the menu opens (tui_pick) so the draw path only reads them.
TUI_PRIV_DEL=""; TUI_PRIV_SCRUB=""

tui_pane_build() {              # tui_pane_build <view entry or empty>
    local idx=${1:-} i s key
    TUI_PTXT=(); TUI_PCLR=(); TUI_PLBL=()
    if [ "$idx" = @private ]; then
        tui_pane_add "private mode" "${C_ACCENT}${C_BOLD}"
        tui_pane_add "leave no sign ${DOTFILES_SHOWN} came from a repo, or whose" "$C_DIM"
        tui_pane_add "" "$C_RESET"
        if [ "$STRIP_REPO" = 1 ]; then
            tui_pane_add "state    private, scrubbed at the end of the run" "$C_RED" 9
        else
            tui_pane_add "state    keep, a normal checkout" "$C_GREEN" 9
        fi
        tui_pane_add "deletes  ${TUI_PRIV_DEL:-nothing left to remove}" "$C_RESET" 9
        [ -n "$TUI_PRIV_SCRUB" ] && tui_pane_add "scrubs   your name, address and URLs from ${TUI_PRIV_SCRUB}" "$C_RESET" 9
        tui_pane_add "note     configs keep working and install.sh stays, so it can be re-run" "$C_DIM" 9
    elif [ -n "$idx" ]; then
        key="${T_KEY[$idx]}"
        tui_pane_add "${T_NAME[$idx]}" "${C_ACCENT}${C_BOLD}"
        [ -n "${T_DESC[$idx]}" ] && tui_pane_add "${T_DESC[$idx]}" "$C_DIM"
        tui_pane_add "" "$C_RESET"
        # The tab already says which menu a row is in, except on this one.
        [ "${TUI_TABS[$TUI_TAB]}" = selected ] && tui_pane_add "menu     ${T_SEC[$idx]}" "$C_RESET" 9
        # A curl app has no package: what the installed check looks for is
        # the binary its installer drops.
        if [[ ${T_HOW[$idx]:-} == curl* ]]; then
            tui_pane_add "binary   ${T_PKG[$idx]}" "$C_RESET" 9
        else
            tui_pane_add "package  ${T_PKG[$idx]}" "$C_RESET" 9
        fi
        case "${T_STATE[$idx]}" in
            installed) tui_pane_add "state    already installed"         "$C_GREEN"  9 ;;
            update)    tui_pane_add "state    installed, update waiting" "$C_YELLOW" 9 ;;
            *)         tui_pane_add "state    will be installed"         "$C_DIM"    9 ;;
        esac
        case "${T_CFG[$idx]:-}" in
            linked) tui_pane_add "config   linked, our symlinks are in place" "$C_GREEN" 9 ;;
            yours)
                if [ "$key" = starship ]; then
                    tui_pane_add "config   yours, kept: ours is not installed over it" "$C_YELLOW" 9
                else
                    tui_pane_add "config   yours, backed up or deleted as you choose at the plan" "$C_YELLOW" 9
                fi ;;
            new)    tui_pane_add "config   new, nothing there yet" "$C_DIM" 9 ;;
        esac
        [ -n "${T_TGT[$idx]:-}" ] && tui_pane_add "stows    ${T_TGT[$idx]}" "$C_RESET" 9
        [ -n "${T_HOW[$idx]:-}" ] && tui_pane_add "installs ${T_HOW[$idx]}" "$C_RESET" 9
        [ "$key" = zsh ] && tui_pane_add "pulls    starship + the tools .zshrc calls" "$C_RESET" 9
        [ "$key" = ccstatusline ] && tui_pane_add "pulls    bun (renders it)" "$C_RESET" 9
        [ -n "${T_NOTE[$idx]}" ] && tui_pane_add "note     ${T_NOTE[$idx]}" "$C_RESET" 9
    fi
    tui_pane_add "" "$C_RESET"
    tui_pane_add "TICKED  ${TUI_CNT[selected]}" "${C_GREEN}${C_BOLD}"
    tui_pane_add "" "$C_RESET"
    if [ "${TUI_CNT[selected]}" = 0 ]; then
        tui_pane_add "space or enter ticks a row" "$C_DIM"
        return
    fi
    for s in dotfiles tools apps; do
        [ "${TUI_CNT[$s]}" = 0 ] && continue
        tui_pane_add "${s} ${TUI_CNT[$s]}" "$C_TEAL"
        for i in "${!T_KEY[@]}"; do
            [ "${T_TICK[$i]}" = 1 ] && [ "${T_SEC[$i]}" = "$s" ] \
                && tui_pane_add "  ${G_TICK} ${T_NAME[$i]}" "$C_GREEN"
        done
    done
}

# The separator is whatever is left over, so the bar fills its box exactly and
# can never overflow it and push the border out.
tui_tab_bar() {                 # tui_tab_bar <var> <plain-length var> <inner width>
    local i t n out="" base=0 sep gap label
    local -a labels=()
    for i in "${!TUI_TABS[@]}"; do
        t=${TUI_TABS[$i]}; n=${TUI_CNT[$t]:-0}
        [ "$n" = 0 ] && n="" || n=" $n"
        labels+=("${t}${n}")
        base=$(( base + 2 + ${#t} + ${#n} ))
    done
    sep=$(( ($3 - base) / ${#TUI_TABS[@]} ))
    (( sep < 1 )) && sep=1
    (( sep > 5 )) && sep=5
    tui_rep gap ' ' "$sep"
    for i in "${!TUI_TABS[@]}"; do
        label=${labels[$i]}
        if [ "$i" = "$TUI_TAB" ]; then out+="${C_ACCENT}${C_BOLD}${G_TAB} ${label}${C_RESET}${gap}"
        else                           out+="${C_DIM}  ${label}${C_RESET}${gap}"
        fi
    done
    printf -v "$1" '%s' "$out"
    printf -v "$2" '%s' "$(( base + sep * ${#TUI_TABS[@]} ))"
}

tui_draw() {
    local lw=$(( TUI_COLS * 60 / 100 ))
    local rw=$(( TUI_COLS - lw - 1 ))
    (( rw > 46 )) && { rw=46; lw=$(( TUI_COLS - rw - 1 )); }
    # Under 100 columns the 60/40 split starves the list: at 80 the description
    # column lands on its 6-character floor and every row reads "modern…".
    # The details pane is legible at its own floor, so it gives the width up.
    (( TUI_COLS < 100 )) && rw=24 && lw=$(( TUI_COLS - rw - 1 ))
    (( rw < 24 )) && { rw=24; lw=$(( TUI_COLS - rw - 1 )); }
    local liw=$(( lw - 4 )) riw=$(( rw - 4 ))
    local descw=$(( liw - 2 - 3 - 1 - TUI_NAMEW - 1 - TUI_STATEW - 1 ))
    (( descw < 6 )) && descw=6

    local body=$(( TUI_ROWS - 10 ))
    (( body < 3 )) && body=3
    (( TUI_CUR < TUI_TOP )) && TUI_TOP=$TUI_CUR
    (( TUI_CUR >= TUI_TOP + body )) && TUI_TOP=$(( TUI_CUR - body + 1 ))
    # Scrolling up onto a group's first row brings its heading into view too.
    (( TUI_TOP > 0 && TUI_TOP == TUI_CUR )) && [[ ${TUI_VIEW[TUI_TOP-1]} == \#* ]] \
        && TUI_TOP=$(( TUI_TOP - 1 ))
    (( TUI_TOP < 0 )) && TUI_TOP=0

    tui_recount
    TUI_PW=$riw
    tui_pane_build "${TUI_VIEW[$TUI_CUR]:-}"

    local -a LFT=() RGT=()
    local t bar barlen line plain n gap sp i idx mark name cell desc tint cursor

    tui_box_top t "$lw" "search"; LFT+=("$t")
    if [ -n "$TUI_FILTER" ]; then
        plain="${TUI_FILTER}"; printf -v line '%s%s%s' "$C_RESET" "$plain" "$C_RESET"
    else
        plain="type to search this menu"; printf -v line '%s%s%s' "$C_DIM" "$plain" "$C_RESET"
    fi
    n="${TUI_NVIEW}/${TUI_TOTAL}"
    gap=$(( liw - ${#plain} - ${#n} )); (( gap < 1 )) && gap=1
    tui_rep sp ' ' "$gap"
    tui_box_row t "$lw" "${line}${sp}${C_DIM}${n}${C_RESET}" $(( ${#plain} + gap + ${#n} )); LFT+=("$t")
    tui_box_bottom t "$lw"; LFT+=("$t")

    tui_box_top t "$lw" "menus"; LFT+=("$t")
    tui_tab_bar bar barlen "$liw"
    tui_box_row t "$lw" "$bar" "$barlen"; LFT+=("$t")
    tui_box_bottom t "$lw"; LFT+=("$t")

    tui_box_top t "$lw" "${TUI_TABS[$TUI_TAB]}"; LFT+=("$t")
    for (( i = TUI_TOP; i < TUI_TOP + body; i++ )); do
        idx=${TUI_VIEW[$i]:-}
        if [ -z "$idx" ]; then
            tui_box_row t "$lw" "" 0
        elif [[ $idx == \#* ]]; then
            # A heading: ASCII, sat in the cursor's column, never a target.
            tui_box_row t "$lw" "  ${C_TEAL}${C_BOLD}${idx:1}${C_RESET}" $(( 1 + ${#idx} ))
        else
            if [ "$idx" = @private ]; then
                if [ "$STRIP_REPO" = 1 ]; then
                    mark="${C_GREEN}${C_BOLD}[${G_TICK}]${C_RESET}"; tint="$C_GREEN"
                    name="${C_GREEN}${C_BOLD}${TUI_PRIV_NAME}${C_RESET}"; cell="${C_RED}${TUI_PRIV_ON}${C_RESET}"
                else
                    mark="${C_DIM}[ ]${C_RESET}"; tint="$C_DIM"
                    name=$TUI_PRIV_NAME; cell="${C_DIM}${TUI_PRIV_OFF}${C_RESET}"
                fi
                desc="leave no sign this came from a repo"
            else
                if [ "${T_TICK[$idx]}" = 1 ]; then
                    mark="${C_GREEN}${C_BOLD}[${G_TICK}]${C_RESET}"; tint="$C_GREEN"; name=${T_NPAD_ON[$idx]}
                else
                    mark="${C_DIM}[ ]${C_RESET}"; tint="$C_DIM"; name=${T_NPAD_OFF[$idx]}
                fi
                cell=${T_CELL[$idx]}
                desc=${T_DESC[$idx]}
            fi
            (( ${#desc} > descw )) && desc="${desc:0:descw-1}$G_ELLIPSIS"
            if (( i == TUI_CUR )); then cursor="${C_ACCENT}${G_ARROW}${C_RESET} "; else cursor="  "; fi
            tui_box_row t "$lw" "${cursor}${mark} ${name} ${cell} ${tint}${desc}${C_RESET}" \
                $(( 2 + 3 + 1 + TUI_NAMEW + 1 + TUI_STATEW + 1 + ${#desc} ))
        fi
        LFT+=("$t")
    done
    tui_box_bottom t "$lw"; LFT+=("$t")

    tui_box_top t "$rw" "details"; RGT+=("$t")
    for (( i = 0; i < ${#LFT[@]} - 2; i++ )); do
        plain="${TUI_PTXT[$i]:-}"
        (( ${#plain} > riw )) && plain="${plain:0:riw-1}$G_ELLIPSIS"
        if (( ${TUI_PLBL[$i]:-0} > 0 )); then
            tui_box_row t "$rw" \
                "${C_DIM}${plain:0:${TUI_PLBL[$i]}}${C_RESET}${TUI_PCLR[$i]}${plain:${TUI_PLBL[$i]}}${C_RESET}" \
                "${#plain}"
        else
            tui_box_row t "$rw" "${TUI_PCLR[$i]:-}${plain}${C_RESET}" "${#plain}"
        fi
        RGT+=("$t")
    done
    tui_box_bottom t "$rw"; RGT+=("$t")

    # One write per frame: no flicker, nothing half-drawn.
    local frame=$'\033[H'
    for (( i = 0; i < ${#LFT[@]}; i++ )); do
        frame+="${LFT[$i]} ${RGT[$i]:-}"$'\033[K\n'
    done
    # The full key list is wider than 80 columns, and a footer that wraps puts
    # a line under the frame on every redraw. Narrower, the keys that are not
    # self-evident are kept and the arrows go.
    local foot="${G_LEFT} ${G_RIGHT} menu   ${G_UP} ${G_DOWN} move   space tick   ctrl-a all   ctrl-u installed   ctrl-d review, then install   esc cancel"
    (( ${#foot} + 2 > TUI_COLS )) && foot="space tick  ctrl-a all  ctrl-u installed  ctrl-d review  esc cancel"
    frame+="  ${C_DIM}${foot}${C_RESET}"
    frame+=$'\033[K\033[J'
    printf '%s' "$frame"
}

# ── input ────────────────────────────────────────────────────────────────────
tui_switch_tab() {              # tui_switch_tab <+1|-1|index>
    case "$1" in
        +1) TUI_TAB=$(( (TUI_TAB + 1) % ${#TUI_TABS[@]} )) ;;
        -1) TUI_TAB=$(( (TUI_TAB - 1 + ${#TUI_TABS[@]}) % ${#TUI_TABS[@]} )) ;;
        *)  TUI_TAB=$1 ;;
    esac
    TUI_FILTER=""; TUI_CUR=0; TUI_TOP=0
    tui_build_view
}

tui_tick_key() {                # tui_tick_key <key> <0|1>
    local i
    for i in "${!T_KEY[@]}"; do
        [ "${T_KEY[$i]}" = "$1" ] && { T_TICK[$i]=$2; return; }
    done
}
# Ticking zsh ticks what zsh cannot work without, in the menu, where it can be
# seen and undone — rather than silently after it closes. starship draws the
# whole prompt and ZSH_TOOLS are what its aliases call. Tools-tab rows only, so
# a ZSH_TOOLS name a strip took out of DEPS_LIST is simply not found.
tui_implied_pull() {            # tui_implied_pull <index just ticked>
    local i t
    case "${T_KEY[$1]}" in
      zsh)
        tui_tick_key starship 1
        for t in "${ZSH_TOOLS[@]}"; do
            for i in "${!T_KEY[@]}"; do
                [ "${T_SEC[$i]}" = tools ] && [ "${T_KEY[$i]}" = "$t" ] && T_TICK[$i]=1
            done
        done
        ;;
      # The statusline is rendered by `bunx`, so without bun the config installs
      # cleanly and then renders nothing at all — Claude Code blanks the line for
      # a command it cannot run. Ticking it here rather than warning later.
      ccstatusline) tui_tick_key bun 1 ;;
    esac
}

# In place: the cursor stays on the row it just toggled. It used to step down
# after every tick, so "down, space, down" landed one row further than aimed.
tui_toggle_cur() {
    local idx=${TUI_VIEW[$TUI_CUR]:-}
    case "$idx" in
        ''|\#*)   return 0 ;;
        @private) STRIP_REPO=$(( 1 - STRIP_REPO )); return 0 ;;
    esac
    if [ "${T_TICK[$idx]}" = 1 ]; then
        T_TICK[$idx]=0
    else
        T_TICK[$idx]=1
        tui_implied_pull "$idx"
    fi
    # the row just left this list
    [ "${TUI_TABS[$TUI_TAB]}" = selected ] && tui_build_view
    return 0
}

tui_toggle_all() {
    local idx all=1
    for idx in "${TUI_VIEW[@]}"; do
        [[ $idx == [0-9]* ]] || continue
        [ "${T_TICK[$idx]}" = 1 ] || { all=0; break; }
    done
    for idx in "${TUI_VIEW[@]}"; do
        [[ $idx == [0-9]* ]] || continue
        if [ "$all" = 1 ]; then T_TICK[$idx]=0
        else T_TICK[$idx]=1; tui_implied_pull "$idx"; fi
    done
    [ "${TUI_TABS[$TUI_TAB]}" = selected ] && tui_build_view
    return 0
}

# Bulk-select's other half: an update pass wants everything already on this
# machine, not everything in the tab — ctrl-a pulls in "new" rows too, which
# is exactly the point of a second key. Only ticks, never unticks, since
# there is nothing to toggle off: rows this leaves alone were never touched.
tui_tick_installed() {
    local idx st
    for idx in "${TUI_VIEW[@]}"; do
        [[ $idx == [0-9]* ]] || continue
        # A config is "installed" when our symlinks are in place, not when its
        # package is here: bash is always installed, and ticking it would stow
        # over the user's rc file.
        st=${T_STATE[$idx]}
        [ "${T_SEC[$idx]}" = dotfiles ] && { [ "${T_CFG[$idx]:-}" = linked ] && st=installed || st=new; }
        case "$st" in
            installed|update)
                [ "${T_TICK[$idx]}" = 1 ] && continue
                T_TICK[$idx]=1
                tui_implied_pull "$idx"
                ;;
        esac
    done
    [ "${TUI_TABS[$TUI_TAB]}" = selected ] && tui_build_view
    return 0
}

TUI_CONFIRMED=0
# Set by the WINCH trap. bash's read does not return for a trapped signal (it
# runs the trap and goes back to waiting), so a resize left the old frame,
# wrapped and garbled, on screen until the next key. Every read times out
# instead, and the timeout redraws when this is set: a builtin, no fork.
TUI_RESIZED=0
tui_loop() {
    local key rest rc pending=1
    tui_draw
    while true; do
        # -d '' matters: with the default delimiter, `read -n1` on a newline
        # hands back an empty string, and Enter would never arrive at all.
        IFS= read -rsn1 -d '' -t 0.2 key <"$TTY_IN"; rc=$?
        if [ "$rc" -gt 128 ]; then
            if [ "$pending" = 1 ] && [ -f "$TUI_UPD_READY" ]; then
                tui_apply_upgrades; pending=0; TUI_RESIZED=0; tui_draw
            elif [ "$TUI_RESIZED" = 1 ]; then
                TUI_RESIZED=0; tui_draw
            fi
            continue
        fi
        [ "$rc" -ne 0 ] && break
        case "$key" in
            $'\033')
                rest=""
                IFS= read -rsn2 -d '' -t 0.05 rest <"$TTY_IN"
                case "$rest" in
                    '[A') tui_move -1 ;;
                    '[B') tui_move 1 ;;
                    '[C') tui_switch_tab +1 ;;
                    '[D') tui_switch_tab -1 ;;
                    'OP') tui_switch_tab 0 ;;
                    'OQ') tui_switch_tab 1 ;;
                    'OR') tui_switch_tab 2 ;;
                    'OS') tui_switch_tab 3 ;;
                    # tui_move keeps both ends: an empty view — a filter
                    # matching nothing — must land on 0, not -1, or tui_draw
                    # indexes TUI_VIEW[-1] and prints "bad array subscript".
                    '[5') IFS= read -rsn1 -d '' -t 0.05 rest <"$TTY_IN"; tui_move -10 ;;
                    '[6') IFS= read -rsn1 -d '' -t 0.05 rest <"$TTY_IN"; tui_move 10 ;;
                    # Delete and End send ESC[3~ / ESC[4~ — neither means
                    # anything here, but the trailing ~ has to be read or it
                    # falls through to the default case below and types a
                    # literal '~' into the search filter.
                    '[3'|'[4') IFS= read -rsn1 -d '' -t 0.05 rest <"$TTY_IN" ;;
                    '[1'|'[2') IFS= read -rsn3 -d '' -t 0.05 rest <"$TTY_IN" ;;
                    '')  if [ -n "$TUI_FILTER" ]; then TUI_FILTER=""; TUI_CUR=0; tui_build_view
                         else return 1; fi ;;
                esac ;;
            # Space and Enter both toggle. Enter arrives as \r or as \n
            # depending on the terminal's icrnl and ctrl-j is \n either way, so
            # neither byte can safely mean anything else — confirm gets its own
            # key.
            ' '|$'\r'|$'\n') tui_toggle_cur ;;
            $'\004')  # ctrl-d: review first, install second
                if [ "${TUI_TABS[$TUI_TAB]}" = selected ]; then
                    TUI_CONFIRMED=1; return 0
                else
                    tui_switch_tab 3
                fi ;;
            $'\001')   tui_toggle_all ;;
            $'\025')   tui_tick_installed ;;
            $'\011')   tui_switch_tab +1 ;;
            $'\177'|$'\010') TUI_FILTER="${TUI_FILTER%?}"; TUI_CUR=0; tui_build_view ;;
            $'\003')   return 1 ;;
            [[:print:]]) TUI_FILTER+="$key"; TUI_CUR=0; tui_build_view ;;
        esac
        tui_draw
    done
    return 1
}

# Called from _cleanup as well as from tui_pick, so an interrupt in the middle
# of the menu still puts the terminal back. It must not install a trap of its
# own to do that: this script already traps EXIT and INT for the sudo keepalive
# and the temp dir, and replacing those — then clearing them on the way out —
# left the rest of the run with no cleanup at all.
TUI_ACTIVE=0
tui_cleanup() {
    [ "$TUI_ACTIVE" = 1 ] || return 0
    TUI_ACTIVE=0
    printf '\033[?25h\033[?1049l'
    [ -n "${TUI_STTY_SAVE:-}" ] && stty "$TUI_STTY_SAVE" <"$TTY_IN" 2>/dev/null
    # Nothing ever waited on the upgrade scan, so quitting with esc or ctrl-c
    # left `apt list --upgradable` running detached — seconds of pointless work
    # on a slow VPS after the installer is gone, and still able to rename its
    # file into the directory _cleanup is about to remove. The child goes first
    # for the same reason the sudo keepalive's does: kill the subshell alone and
    # apt is reparented to init and runs to completion anyway. Silent when the
    # scan has already finished, which is the usual case.
    if [ -n "$TUI_UPD_PID" ]; then
        pkill -P "$TUI_UPD_PID" 2>/dev/null
        kill "$TUI_UPD_PID" 2>/dev/null
    fi
    # After the kill, so a mv that squeezed through still loses to this rm.
    [ -n "$TUI_UPD_READY" ] && rm -f "$TUI_UPD_READY" "${TUI_UPD_READY%.ready}"
    return 0
}

# Fills SELECTED, DEPS and APPS, and STRIP_REPO from the privacy row. Returns 1
# if the run was cancelled.
tui_pick() {
    tui_build_items
    tui_scan_installed
    tui_build_cells
    tui_start_upgrade_scan
    tui_build_view

    # The privacy row. Its details list what private mode would remove from
    # this checkout — private_preview's list, minus its colours and forks.
    local _p
    tui_pad TUI_PRIV_NAME "private mode" "$TUI_NAMEW"
    tui_pad TUI_PRIV_ON   "private"      "$TUI_STATEW"
    tui_pad TUI_PRIV_OFF  "keep"         "$TUI_STATEW"
    for _p in "${PRIVATE_DELETE[@]}"; do
        { [ -e "$DOTFILES_DIR/$_p" ] || [ -L "$DOTFILES_DIR/$_p" ]; } && TUI_PRIV_DEL+="${TUI_PRIV_DEL:+ }$_p"
    done
    for _p in "${PRIVATE_SCRUB_FILES[@]}"; do
        [ -f "$DOTFILES_DIR/$_p" ] && TUI_PRIV_SCRUB+="${TUI_PRIV_SCRUB:+, }$_p"
    done

    TUI_STTY_SAVE=$(stty -g <"$TTY_IN" 2>/dev/null)
    TUI_ACTIVE=1
    # -echo so typed filter characters do not also land on screen, -icanon so a
    # keypress arrives without waiting for a newline, -ixon so ctrl-s is a key.
    stty -echo -icanon -ixon min 1 time 0 <"$TTY_IN" 2>/dev/null
    printf '\033[?1049h\033[?25l'
    trap 'TUI_ROWS=0; tui_size || true; TUI_RESIZED=1' WINCH
    tui_loop
    local rc=$?
    tui_cleanup
    trap - WINCH

    [ "$rc" -ne 0 ] || [ "$TUI_CONFIRMED" -ne 1 ] && return 1

    local i
    for i in "${!T_KEY[@]}"; do
        [ "${T_TICK[$i]}" = 1 ] || continue
        case "${T_SEC[$i]}" in
            dotfiles) SELECTED+=("${T_KEY[$i]}") ;;
            tools)    DEPS+=("${T_KEY[$i]}") ;;
            apps)     APPS+=("${T_KEY[$i]}") ;;
        esac
    done
    return 0
}

# ── Two-option picker ────────────────────────────────────────────────────────
# Both of the questions asked before the menus — privacy, and what happens to
# existing configs — are the same widget: two rows, arrows or the label's first
# letter to move, Enter to confirm. The cursor *is* the selection; there is
# nothing to toggle, which is why space is only a redraw.
# Answer lands in PICK2 as 0 or 1.
#   pick2 <label0> <desc0> <colour0> <label1> <desc1> <colour1>
PICK2=0
_pick2_draw() {
    local m0="( )" m1="( )" a0="  " a1="  "
    if [ "$1" -eq 0 ]; then
        m0="(${G_PICK})"; a0="${_P2_C0}${G_ARROW}${C_RESET} "
    else
        m1="(${G_PICK})"; a1="${_P2_C1}${G_ARROW}${C_RESET} "
    fi
    printf " ${C_MAIN}${C_BOLD}${G_MID}${C_RESET}  %b%b %-8s ${C_DIM}${G_DOT}  %-42s${C_RESET}\n" \
        "$a0" "$m0" "$_P2_L0" "$_P2_D0"
    printf " ${C_MAIN}${C_BOLD}${G_MID}${C_RESET}  %b%b %-8s ${C_DIM}${G_DOT}  %-42s${C_RESET}\n" \
        "$a1" "$m1" "$_P2_L1" "$_P2_D1"
}
pick2() {
    _P2_L0="$1" _P2_D0="$2" _P2_C0="$3"
    _P2_L1="$4" _P2_D1="$5" _P2_C1="$6"
    local key esc lc
    PICK2=0
    _pick2_draw "$PICK2"
    while true; do
        printf "\033[2A"
        IFS= read -n 1 -rs key <"$TTY_IN"
        case "$key" in
            $'\n'|$'\r'|'') _pick2_draw "$PICK2"; break ;;
            $'\033')
                IFS= read -n 2 -rs -t 0.1 esc <"$TTY_IN" || true
                case "$esc" in
                    '[A'|'[D') PICK2=0 ;;
                    '[B'|'[C') PICK2=1 ;;
                esac
                _pick2_draw "$PICK2" ;;
            *)
                # k/p and b/d are just the labels' initials — nothing to pass in.
                lc="${key,,}"
                if   [ "$lc" = "${_P2_L0:0:1}" ]; then PICK2=0
                elif [ "$lc" = "${_P2_L1:0:1}" ]; then PICK2=1
                fi
                _pick2_draw "$PICK2" ;;
        esac
    done
}

# ── Package helpers ───────────────────────────────────────────────────────────
# Some tools can land outside the package manager entirely — starship's own
# install script and the lazygit tarball drop plain binaries into /usr/local/bin,
# and ghostty may come from a vendor .deb. Map package name → binary so a
# manually-present tool is not reinstalled on every run.
declare -A PKG_BIN
PKG_BIN[starship]="starship"
PKG_BIN[lazygit]="lazygit"
PKG_BIN[ghostty]="ghostty"
# kitty's own installer (Debian/Ubuntu archives older than 0.37) is not on PATH.
PKG_BIN[kitty]="$HOME/.local/kitty.app/bin/kitty"
PKG_BIN[fastfetch]="fastfetch"
PKG_BIN[eza]="eza"
PKG_BIN[zoxide]="zoxide"
# Debian/Ubuntu ship fd as fdfind; Fedora's fd-find package ships plain fd.
PKG_BIN[fd-find]="fdfind"
[[ "$DISTRO" == "fedora" ]] && PKG_BIN[fd-find]="fd"
PKG_BIN[pay-respects-bin]="pay-respects"
PKG_BIN[pay-respects]="pay-respects"
PKG_BIN[github-cli]="gh"
PKG_BIN[ripgrep]="rg"
PKG_BIN[git-delta]="delta"
# Release tarballs on Debian/Ubuntu (install_release_bin), so dpkg never hears
# of them — the binary is the only way a re-run can tell they are there.
PKG_BIN[lazydocker]="lazydocker"
PKG_BIN[atuin]="atuin"
PKG_BIN[jq]="jq"
PKG_BIN[btop]="btop"
PKG_BIN[micro]="micro"
PKG_BIN[neovim]="nvim"
# nixpkgs names differ from the binaries (and from fc-cache).
PKG_BIN[fresh-editor]="fresh"
PKG_BIN[fontconfig]="fc-cache"
# The one app whose package is not its binary: a NixOS system-wide OBS (no
# profile entry, `obs` on PATH) read as missing and was installed again into
# the user's profile on every run.
PKG_BIN[obs-studio]="obs"

pkg_installed() {
    local pkg="$1"
    # An empty name means a lookup produced nothing; bash reports it as
    # "PKG_BIN: bad array subscript", which reads like a crash in the middle of
    # an install. Treat it as "not installed" instead.
    [ -n "$pkg" ] || return 1
    case "$DISTRO" in
        arch)   pacman -Q "$pkg" &>/dev/null && return 0 ;;
        debian) apt_pkg_installed "$pkg" && return 0 ;;
        fedora) rpm_pkg_installed "$pkg" && return 0 ;;
        nix)    nix_pkg_installed "$pkg" && return 0 ;;
    esac
    local bin="${PKG_BIN[$pkg]:-}"
    [ -n "$bin" ] && command -v "$bin" &>/dev/null
}

# Same shape as pkg_installed(), against the one-time snapshot scan_installed_pkgs
# takes instead of a fresh pacman -Q/dpkg-query — for the pre-action "is this
# already installed" checks in show_plan and the install loops, which only need
# to know the state from before this run touched anything. A check made after
# something was actually installed this run must call pkg_installed() itself,
# which still queries live.
pkg_installed_snapshot() {
    local pkg="$1"
    [ -n "$pkg" ] || return 1
    [ -n "${PKG_HAVE[$pkg]:-}" ] && return 0
    local bin="${PKG_BIN[$pkg]:-}"
    [ -n "$bin" ] && command -v "$bin" &>/dev/null && return 0
    [[ "$DISTRO" == "nix" ]] && command -v "$pkg" &>/dev/null
}

# Last pacman error, so a failure can be shown instead of just "failed" —
# the same treatment apt_install already gets from APT_LAST_ERROR.
PACMAN_LAST_ERROR=""

pacman_install() {
    # Only a lock nothing holds: pacman's own db.lck belongs to a live pacman
    # (a -Syu in another terminal), and removing it under one is how a sync
    # database gets corrupted. With one running, the install below fails with
    # pacman's own "unable to lock database", which is the truth.
    if [ -f /var/lib/pacman/db.lck ] && ! pgrep -x pacman &>/dev/null; then
        sudo rm -f /var/lib/pacman/db.lck
    fi
    PACMAN_LAST_ERROR=""
    local out
    spin_start
    out=$(sudo pacman -S --needed --noconfirm "$@" 2>&1) && { spin_stop; return 0; }
    spin_stop
    # A sync db older than the mirror resolves to package versions that have
    # since been replaced — "target not found" or a 404 mid-download. Refresh
    # the db once and retry before calling it a failure. -Syu, never a bare
    # -Sy: a refreshed db with an un-upgraded system is a partial upgrade.
    substep "${C_YELLOW}Stale package database — upgrading and retrying${C_RESET}"
    spin_start
    out=$(sudo pacman -Syu --needed --noconfirm "$@" 2>&1)
    local _rc=$?
    spin_stop
    [ "$_rc" -eq 0 ] && return 0
    PACMAN_LAST_ERROR="$out"
    return "$_rc"
}

# Whichever helper this machine ended up with — set by the AUR bootstrap in
# step 1, which prefers one that is already installed. paru and yay take the
# same flags for everything below, so nothing else has to care which it is.
AUR_HELPER=""
aur_ready() { [ -n "$AUR_HELPER" ] && command -v "$AUR_HELPER" &>/dev/null; }

# Packages this run installed with PGP verification turned off (attempt 2
# below). A transient warning during a long, scrolling install is easy to
# miss — this is what lets the final summary say so too.
AUR_SIG_SKIPPED=()

_aur_run_robust() {
    local pkg="$1"

    # No helper when the AUR bootstrap was skipped — as root, where makepkg
    # refuses to build. Fail cleanly here instead of leaking
    # "paru: command not found" from every attempt below.
    if ! aur_ready; then
        substep "${C_YELLOW}No AUR helper available — ${pkg} needs one${C_RESET}"
        return 1
    fi

    local tmplog; tmplog=$(mktemp -p "$RUN_TMPDIR" aur_XXXXXX.log)
    PACMAN_LAST_ERROR=""   # an earlier batch's error is not this package's

    # ── preflight: stale pacman lock ─────────────────────────────────────────
    if [ -f /var/lib/pacman/db.lck ] && ! pgrep -x pacman &>/dev/null; then
        substep "${C_YELLOW}Stale pacman lock — removing${C_RESET}"
        sudo rm -f /var/lib/pacman/db.lck
    fi

    local _flags=( "$AUR_HELPER" -S --needed --noconfirm --removemake --cleanafter )

    # ── attempt 1: normal install ─────────────────────────────────────────────
    # The longest silence in the whole run: a source build with its log going
    # to a file nobody is watching.
    spin_start
    "${_flags[@]}" "$pkg" >"$tmplog" 2>&1
    local _rc=$?
    spin_stop
    if [ "$_rc" -eq 0 ]; then
        rm -f "$tmplog"; return 0
    fi
    local err; err=$(<"$tmplog")

    # ── attempt 2: PGP / signature problem ───────────────────────────────────
    # Only what a signature failure prints (makepkg's "One or more PGP
    # signatures could not be verified" / "unknown public key", pacman's
    # "signature from ... is unknown trust", "(PGP signature)", key lookups).
    # A bare "key" matched any build log: wezterm-git's cargo output has
    # "Compiling xkeysym", which ended in an offer to skip verification.
    if grep -qiE 'PGP signature|unknown public key|signature from .* is (invalid|unknown trust|marginal trust)|signature is (invalid|not trusted)|required key missing|key .* could not be (looked up|imported)' <<< "$err"; then
        substep "${C_YELLOW}PGP key issue — refreshing keyring and retrying${C_RESET}"
        sudo pacman -S --needed --noconfirm archlinux-keyring &>/dev/null 2>&1 || true
        sudo pacman-key --populate archlinux &>/dev/null 2>&1 || true
        # A refreshed keyring still failing means the retry left is installing
        # with verification off entirely — a real security tradeoff, so (like
        # apt_clear_lock above) it is never assumed on an unattended run with
        # no one to ask, and asked explicitly otherwise, default-no.
        local _sig_go=0
        if [ "${UNATTENDED:-0}" -eq 1 ]; then
            substep "${C_RED}${C_BOLD}Unattended — leaving signature verification on; ${pkg} will fail${C_RESET}"
        else
            echo -ne "${C_MAIN}${C_BOLD} ${G_MID}  ${C_RED}Install ${pkg} WITHOUT verifying its PGP signature? [y/N]: ${C_RESET}"
            local _sigans; read -r _sigans <"$TTY_IN"
            [[ "$_sigans" =~ ^[Yy]$ ]] && _sig_go=1
        fi
        if [ "$_sig_go" -eq 1 ]; then
            # Loud on purpose: a one-line warning during a scrolling install
            # is easy to miss, and this is a real, ongoing security tradeoff.
            substep "${C_RED}${C_BOLD}${G_FAIL} SIGNATURE VERIFICATION SKIPPED — installing ${pkg} unverified${C_RESET}"
            if "${_flags[@]}" --mflags "--skippgpcheck" "$pkg" >"$tmplog" 2>&1; then
                AUR_SIG_SKIPPED+=("$pkg")
                rm -f "$tmplog"; return 0
            fi
            err=$(<"$tmplog")
        fi
    fi

    # ── attempt 3: file conflict ─────────────────────────────────────────────
    if grep -qiE 'exists in filesystem|file conflict|conflicting files' <<< "$err"; then
        substep "${C_YELLOW}File conflict — retrying with --overwrite${C_RESET}"
        if "${_flags[@]}" --overwrite '*' "$pkg" >"$tmplog" 2>&1; then
            rm -f "$tmplog"; return 0
        fi
        err=$(<"$tmplog")
    fi

    # ── attempt 4: corrupt cache or database ─────────────────────────────────
    if grep -qiE 'corrupted|invalid.*database|unexpected EOF|error.*opening.*database' <<< "$err"; then
        substep "${C_YELLOW}Corrupt cache/database — cleaning and force-resyncing${C_RESET}"
        sudo pacman -Sc --noconfirm &>/dev/null 2>&1 || true
        "$AUR_HELPER" -Sc --noconfirm &>/dev/null 2>&1 || true
        if "$AUR_HELPER" -Syyu --needed --noconfirm --removemake --cleanafter "$pkg" >"$tmplog" 2>&1; then
            rm -f "$tmplog"; return 0
        fi
        err=$(<"$tmplog")
    fi

    # ── attempt 5: stale AUR clone ───────────────────────────────────────────
    if grep -qiE 'git.*error|could not.*fetch|unable to.*clone|not a git repo' <<< "$err"; then
        substep "${C_YELLOW}Stale AUR clone — clearing cache and retrying${C_RESET}"
        # paru keeps clones one level deeper than yay; neither has to exist.
        rm -rf "${XDG_CACHE_HOME:-$HOME/.cache}/paru/clone/${pkg}" \
               "${XDG_CACHE_HOME:-$HOME/.cache}/yay/${pkg}"
        if "${_flags[@]}" "$pkg" >"$tmplog" 2>&1; then
            rm -f "$tmplog"; return 0
        fi
        err=$(<"$tmplog")
    fi

    # ── all attempts failed ───────────────────────────────────────────────────
    substep "${C_RED}All install attempts failed — last output:${C_RESET}"
    tail -6 "$tmplog" | while IFS= read -r _el; do substep "${C_DIM}${_el}${C_RESET}"; done
    rm -f "$tmplog"
    return 1
}

aur_install() { _aur_run_robust "$1"; }

# Official repos first, AUR only as a fallback. Repo packages are signed,
# prebuilt and install in seconds, where the AUR builds from source — and some
# names now exist in both places (pay-respects, thefuck), so asking paru blindly
# could pick the slower path. 'pacman -Si' answers "is this in a sync repo?"
# without touching the network, so an AUR-only name costs nothing here.
arch_install() {
    local pkg="$1"
    if pacman -Si "$pkg" &>/dev/null; then
        pacman_install "$pkg" && return 0
    fi
    aur_ready || return 1
    aur_install "$pkg"
}

# ── ChatGPT desktop (Arch only) ───────────────────────────────────────────────
# Not AUR: OpenAI ships its own installer that bootstraps a signed pacman repo
# (openai-chatgpt) and then runs 'pacman -Syu --needed chatgpt-bin' itself, so
# re-running it is also how the app updates later — same shape as the curl CLIs
# being their own updater. It insists on real root ('sudo bash', not a cached
# sudo -v) — it checks $EUID itself and refuses otherwise.
ensure_chatgpt_arch() {
    pkg_installed chatgpt-bin && return 0
    local tmp; tmp="$(mktemp -p "$RUN_TMPDIR" chatgpt_install_XXXXXX.sh)" || return 1
    curl --proto '=https' --tlsv1.2 -fL -o "$tmp" \
        https://persistent.oaistatic.com/codex-app-prod/linux/install-arch.sh 2>/dev/null || {
        rm -f "$tmp"; return 1
    }
    # The script verifies and trusts OpenAI's signing key, adds the
    # [openai-chatgpt] repo, then ends on pacman's own "Proceed?" — it has no
    # unattended mode, and </dev/null declines it. It installs through a
    # temporary pacman.conf, too, so the system never syncs [openai-chatgpt]'s
    # db and the next pacman -S anywhere fails "could not find database". The
    # install is therefore ours: -Syu syncs that db, then installs from the repo
    # the script has just configured and trusted.
    sudo bash "$tmp" </dev/null
    rm -f "$tmp"
    grep -qxF 'Include = /etc/pacman.d/openai-chatgpt.conf' /etc/pacman.conf \
        && sudo pacman -Syu --needed --noconfirm chatgpt-bin </dev/null
    pkg_installed chatgpt-bin
}

# ── Debian/Ubuntu (apt) package helpers ──────────────────────────────────────
# 'dpkg -s' also succeeds for purged-but-config-files packages ("deinstall ok
# config-files"), which made removed packages look installed. Check the real
# status field instead.
apt_pkg_installed() {
    local st
    st=$(dpkg-query -W -f='${db:Status-Status}' "$1" 2>/dev/null) || return 1
    [ "$st" = "installed" ]
}

# Every privileged apt-get goes through here. Two things this fixes:
#
#   'sudo DEBIAN_FRONTEND=noninteractive apt-get …' is rejected outright on a
#   stock Debian/Ubuntu sudoers policy — "sorry, you are not allowed to set the
#   following environment variables: DEBIAN_FRONTEND". sudo parses leading
#   VAR=value itself and only honours it when the rule carries SETENV, which
#   '%sudo ALL=(ALL:ALL) ALL' does not. Handing the assignment to env(1) sets it
#   inside the privileged process instead, which no policy blocks.
#
#   needrestart (Ubuntu 22.04+) hooks apt and opens a full-screen "which
#   services should be restarted?" dialog mid-install. Suspending it keeps the
#   run non-interactive and, on a VPS, avoids bouncing sshd underneath you.
#   Fresh images run unattended-upgrades at boot and hold the dpkg lock for
#   minutes. DPkg::Lock::Timeout makes apt itself block until the lock frees
#   (apt 1.9.11+, so Ubuntu 20.04 and Debian 11 onwards) instead of failing
#   immediately and leaving us to poll.
apt_get() {
    sudo env DEBIAN_FRONTEND=noninteractive \
             NEEDRESTART_SUSPEND=1 \
             apt-get -o DPkg::Lock::Timeout=600 "$@"
}

APT_LOCK_RE='could not get lock|unable to lock|another process (is )?using it|frontend lock|resource temporarily unavailable'
apt_is_lock_error() { grep -qiE "$APT_LOCK_RE" <<< "$1"; }

# Killing a package manager halfway leaves dpkg needing a repair pass, and
# every apt-get after that refuses to do anything until it is run. Self-inflicted
# by whoever force-quit the last one, but trivial to fix, so just fix it.
apt_fix_interrupted_dpkg() {
    grep -qiE 'dpkg was interrupted|run .?dpkg --configure -a' <<< "$1" || return 1
    substep "${C_YELLOW}dpkg was left half-configured — repairing${C_RESET}"
    sudo env DEBIAN_FRONTEND=noninteractive dpkg --configure -a &>/dev/null
    substep "${C_DIM}dpkg --configure -a done${C_RESET}"
    return 0
}

# Reached only when apt has already waited ten minutes. Deleting
# /var/lib/dpkg/lock* is the common advice and it is wrong: the lock belongs to
# a running process, removing the file does not release it, and doing so while
# that process writes is how a dpkg database ends up corrupt. The only real fix
# is for the holder to finish or be stopped.
APT_LOCK_HANDLED=0
apt_clear_lock() {
    [ "$APT_LOCK_HANDLED" -eq 1 ] && return 1
    local holder pid name ans
    holder=$(grep -oE 'held by process [0-9]+ \([^)]+\)' <<< "$1" | head -1)
    pid=$(grep -oE '[0-9]+' <<< "$holder" | head -1)
    name=$(sed -nE 's/.*\(([^)]+)\).*/\1/p' <<< "$holder")
    [ -n "$pid" ] && [ -d "/proc/$pid" ] || return 1
    APT_LOCK_HANDLED=1

    substep "${C_YELLOW}Still locked by ${name:-a process} (pid ${pid}) after waiting${C_RESET}"
    case "$name" in
        unattended-upgr*|apt*|packagekit*|dpkg*) ;;   # apt* covers aptd too
        *)  substep "${C_DIM}Not one of the system's own updaters — leaving it alone${C_RESET}"
            return 1 ;;
    esac
    substep "${C_DIM}This is the automatic updater. Deleting the lock file will not help:${C_RESET}"
    substep "${C_DIM}the lock is the process, not the file.${C_RESET}"
    # The same reason the Proceed prompt skips itself: on the documented
    # `DOTFILES_CONFIGS=… curl … | bash` path TTY_IN is a real terminal with no
    # one in front of it, so this waited for a keypress that never came — and it
    # sits in the apt bootstrap, which every Debian/Ubuntu run reaches. Naming
    # what to install is the consent; the updater is what is in the way of it.
    if [ "${UNATTENDED:-0}" -eq 1 ]; then
        substep "${C_DIM}Stopping it — not asked, no one at the keyboard${C_RESET}"
    else
        echo -ne "${C_MAIN}${C_BOLD} ${G_MID}  ${C_YELLOW}Stop it and continue? [Y/n]: ${C_RESET}"
        read -r ans <"$TTY_IN"
        [[ "$ans" =~ ^[Nn]$ ]] && { substep "${C_DIM}Left running${C_RESET}"; return 1; }
    fi

    sudo systemctl stop unattended-upgrades.service apt-daily.service \
        apt-daily-upgrade.service packagekit.service &>/dev/null
    for _ in 1 2 3 4 5 6 7 8 9 10; do [ -d "/proc/$pid" ] || break; sleep 2; done
    if [ -d "/proc/$pid" ]; then
        # Same signal systemctl would send; unattended-upgrades finishes the
        # package it is on and exits rather than dying mid-write.
        sudo kill -TERM "$pid" &>/dev/null
        for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do [ -d "/proc/$pid" ] || break; sleep 2; done
    fi
    if [ -d "/proc/$pid" ]; then
        substep "${C_RED}It is still running — try again in a few minutes${C_RESET}"
        return 1
    fi
    substep "${C_GREEN}Lock released${C_RESET}"
    substep "${C_DIM}To stop it coming back: sudo systemctl disable --now unattended-upgrades apt-daily.timer apt-daily-upgrade.timer${C_RESET}"
    return 0
}

APT_UPDATED=0
APT_INDEX_OK=1
# Last 'apt-get update' error, kept so the failure can explain itself
APT_UPDATE_ERROR=""
APT_SOURCES_D=/etc/apt/sources.list.d
# Sources this installer is the one that adds. Only these are ever removed
# again — anything else under sources.list.d belongs to the user and is left
# alone. PPAs are matched by their owner prefix, vendor repos by filename.
APT_OWN_PPAS='lazygit-team|zhangsongcui3371|agornostal|aslatter'
# Every vendor repo written by an ensure_*_deb function below, plus the mirror
# fallback. A stale one of these breaks apt-get update for the whole machine
# exactly as a dead PPA does — and used to do it permanently, because only PPAs
# were ever cleaned up. The fallback list was the last one still uncleanable:
# left out of here, the one file written to heal a broken index was the one file
# that could break it for good. zz-dotfiles-fallback is its pre-rename name, kept
# so a machine that ran that version can still be healed.
APT_OWN_SOURCES='gierens|vscode|claude-desktop|brave-browser-.*|wezterm|slack|docker|syncthing|zz-installer-fallback|zz-dotfiles-fallback'
APT_HEALED=0

# An earlier run may have added a source that has since stopped publishing for
# this release, or whose signing key was rotated. It breaks every apt-get
# update from then on, and the user has no reason to connect that to this
# installer — so clean up after ourselves.
apt_drop_own_dead_source() {
    local f base owner dropped=0
    # Only for a repo that answered and is dead (no Release file, 404, a key
    # that rotated). "Could not resolve" / "Connection failed" says nothing
    # about the repo — and the same filenames (docker.list, vscode.sources...)
    # are what the vendors' own docs and .debs write, so a flaky network must
    # not cost anyone a source file.
    grep -qiE 'release file|no longer has|404|NO_PUBKEY|EXPKEYSIG|not signed|expired' <<< "$APT_UPDATE_ERROR" || return 1
    for f in "$APT_SOURCES_D"/*; do
        [ -f "$f" ] || continue
        base="${f##*/}"
        if grep -qE "^(${APT_OWN_PPAS})" <<< "$base"; then
            # ppa: owner-ubuntu-name-release.list — the owner is what apt names
            # in the error, so match on that.
            owner="${base%%-ubuntu-*}"
        elif grep -qE "^(${APT_OWN_SOURCES})\.(list|sources)$" <<< "$base"; then
            # vendor repo: the filename stem is not in apt's error text, so
            # match on the repositories the file itself points at instead.
            # Host and path, not the host alone: apt names the whole URL, and
            # a dead dotnet repo (packages.microsoft.com/ubuntu/<new>/prod)
            # used to take our working vscode.list on the same host with it.
            owner=""
            local _h
            while IFS= read -r _h; do
                grep -qiF "$_h" <<< "$APT_UPDATE_ERROR" && { owner="$_h"; break; }
            done < <(grep -ohE 'https?://[^ ]+' "$f" 2>/dev/null \
                     | sed -E 's#^https?://##; s#/+$##' | sort -u)
            [ -n "$owner" ] || continue
        else
            continue
        fi
        grep -qiF "$owner" <<< "$APT_UPDATE_ERROR" || continue
        # Moved aside, not deleted: apt only reads *.list and *.sources, and
        # the file may be the user's own.
        sudo mv -f "$f" "$f.bak" || continue
        substep "${C_YELLOW}Removed a dead source from an earlier run: ${base}${C_RESET} ${C_DIM}(kept as ${base}.bak)${C_RESET}"
        dropped=1
    done
    [ "$dropped" -eq 1 ]
}

apt_update_once() {
    [ "$APT_UPDATED" -eq 1 ] && return 0
    local out
    if out=$(apt_get update -qq 2>&1); then
        APT_UPDATE_ERROR=""
        APT_UPDATED=1
        return 0
    fi
    # apt has already waited out the lock by now, so anything still holding it
    # needs dealing with rather than waiting on.
    if apt_is_lock_error "$out" && apt_clear_lock "$out"; then
        if out=$(apt_get update -qq 2>&1); then
            APT_UPDATE_ERROR=""
            APT_UPDATED=1
            return 0
        fi
    fi
    if apt_fix_interrupted_dpkg "$out"; then
        if out=$(apt_get update -qq 2>&1); then
            APT_UPDATE_ERROR=""
            APT_UPDATED=1
            return 0
        fi
    fi
    # One of ours that has gone stale? Remove it and try once more before
    # blaming the mirror — this is by far the likeliest cause of a source with
    # no Release file, and it is the only one we are entitled to fix.
    APT_UPDATE_ERROR="$out"
    if [ "$APT_HEALED" -eq 0 ] && apt_drop_own_dead_source; then
        APT_HEALED=1
        if out=$(apt_get update -qq 2>&1); then
            APT_UPDATE_ERROR=""
            APT_UPDATED=1
            return 0
        fi
    fi

    # Only a mirror-level failure justifies adding another mirror — a broken
    # third-party repo would fail this too and swapping mirrors would not help.
    if grep -qiE 'could not resolve|failed to fetch|connection failed|404 +not found|no longer has a release file|hash sum mismatch' <<< "$out"; then
        substep "${C_YELLOW}Package index unreachable — trying the canonical mirror${C_RESET}"
        if apt_add_fallback_mirror && apt_get update -qq &>/dev/null 2>&1; then
            APT_UPDATED=1
            return 0
        fi
    fi
    # Marked done either way so every later step does not retry the same
    # failing refresh, but remembered as broken so an install failure can say
    # why instead of looking like a missing package.
    APT_UPDATE_ERROR="$out"
    APT_INDEX_OK=0
    APT_UPDATED=1
    return 1
}

# apt-get update exits non-zero when *any* configured source fails — including
# some third-party repo left behind by an earlier install — while the distro
# archive refreshed perfectly well and every package still installs. Print what
# apt actually said, and name the file the failing source lives in: that is the
# difference between "apt ready" (a lie) and a message worth acting on.
APT_SOURCE_DIRS=(/etc/apt/sources.list "$APT_SOURCES_D/")
apt_index_report() {
    [ -n "$APT_UPDATE_ERROR" ] || return 0
    local line url f
    while IFS= read -r line; do
        [ -n "$line" ] && substep "${C_DIM}${line}${C_RESET}"
    done < <(printf '%s\n' "$APT_UPDATE_ERROR" | grep -E '^[EW]:' | tail -4)

    while IFS= read -r url; do
        [ -n "$url" ] || continue
        f=$(grep -rlsF -- "$url" "${APT_SOURCE_DIRS[@]}" 2>/dev/null | head -1)
        [ -n "$f" ] && { substep "${C_YELLOW}Failing source is configured in: ${f}${C_RESET}"; return 0; }
    done < <(printf '%s\n' "$APT_UPDATE_ERROR" \
        | grep -oE 'https?://[^ '\''"]+' | sed 's#/dists/.*##;s#/*$##' | sort -u)
    return 0
}

# Last apt error, so a failure can be shown instead of just "failed"
APT_LAST_ERROR=""

apt_install() {
    apt_update_once
    APT_LAST_ERROR=""   # what install_error_tail prints is this attempt's, not an earlier item's
    local out _rc
    # Started outside the substitution on purpose: a spinner forked inside it
    # would write into the pipe being captured instead of onto the terminal.
    spin_start
    out=$(apt_get install -y --no-install-recommends "$@" 2>&1); _rc=$?
    spin_stop
    [ "$_rc" -eq 0 ] && return 0
    # apt itself waits out the lock (DPkg::Lock::Timeout above). Getting here
    # means something has held it for ten minutes — on a freshly booted image
    # that is unattended-upgrades, and it needs stopping, not more waiting.
    if apt_is_lock_error "$out" && apt_clear_lock "$out"; then
        out=$(apt_get install -y --no-install-recommends "$@" 2>&1) && return 0
    fi
    if apt_fix_interrupted_dpkg "$out"; then
        out=$(apt_get install -y --no-install-recommends "$@" 2>&1) && return 0
    fi
    # Still locked and the holder would not go: nothing else here can help, and
    # the stale-index dance below would only print noise on top of it.
    if apt_is_lock_error "$out"; then
        APT_LAST_ERROR="$out"
        return 1
    fi

    # An index older than the mirror 404s on a superseded version.
    substep "${C_YELLOW}Stale package index — refreshing and retrying${C_RESET}"
    APT_UPDATED=0
    apt_update_once
    if out=$(apt_get install -y --no-install-recommends "$@" 2>&1); then
        return 0
    fi
    APT_LAST_ERROR="$out"
    [ "$APT_INDEX_OK" -eq 0 ] && substep "${C_YELLOW}Note: the package index never refreshed cleanly — see the apt errors above${C_RESET}"
    return 1
}

# The utilities repo-add steps commonly need, as the ones still missing — one
# per line, so the plan can name them before ensure_apt_deps installs them.
apt_deps_missing() {
    command -v curl &>/dev/null || echo curl
    command -v gpg  &>/dev/null || echo gnupg
    if [ "$IS_UBUNTU" -eq 1 ] && ! command -v add-apt-repository &>/dev/null; then
        echo software-properties-common
    fi
    return 0
}

ensure_apt_deps() {
    local need=()
    mapfile -t need < <(apt_deps_missing)
    if [ "${#need[@]}" -gt 0 ]; then
        apt_update_once
        apt_get install -y "${need[@]}" &>/dev/null 2>&1
    fi
}

# ── Fedora (dnf) package helpers ─────────────────────────────────────────────
# The RHEL family takes this path too; anything it lacks without EPEL fails on
# its own line rather than being guessed at.
rpm_pkg_installed() { rpm -q "$1" &>/dev/null; }

DNF_LAST_ERROR=""
DNF_REFRESHED=0
# install_weak_deps=False is dnf's --no-install-recommends.
dnf_install() {
    DNF_LAST_ERROR=""
    local out _rc
    spin_start
    out=$(sudo dnf install --assumeyes --setopt=install_weak_deps=False "$@" 2>&1); _rc=$?
    spin_stop
    [ "$_rc" -eq 0 ] && return 0
    # apt_install's stale index, in dnf's terms: refresh the metadata once per
    # run and retry before calling it a failure.
    if [ "$DNF_REFRESHED" -eq 0 ]; then
        DNF_REFRESHED=1
        substep "${C_YELLOW}Stale package metadata — refreshing and retrying${C_RESET}"
        spin_start
        out=$(sudo dnf install --assumeyes --refresh --setopt=install_weak_deps=False "$@" 2>&1); _rc=$?
        spin_stop
        [ "$_rc" -eq 0 ] && return 0
    fi
    DNF_LAST_ERROR="$out"
    return "$_rc"
}

# A vendor's .repo file, fetched unprivileged and checked before it goes into
# /etc/yum.repos.d as root — apt_install_keyring's rule: a captive portal page
# or an S3 error body must never become a repo definition. The gpgkey= line in
# it is what dnf verifies the packages against.
dnf_add_repo_file() {           # dnf_add_repo_file <url> <file-name>
    local url="$1" dest="/etc/yum.repos.d/$2" tmp
    [ -s "$dest" ] && return 0
    tmp="$(mktemp -p "$RUN_TMPDIR" repo_XXXXXX)" || return 1
    if ! curl -fsSL "$url" -o "$tmp" 2>/dev/null || ! grep -q '^baseurl=' "$tmp" || ! grep -q '^gpgkey=' "$tmp"; then
        substep "${C_YELLOW}What came back from ${url} is not a signed yum repo file${C_RESET}"
        rm -f "$tmp"; return 1
    fi
    sudo install -m644 -D "$tmp" "$dest" 2>/dev/null || { rm -f "$tmp"; return 1; }
    rm -f "$tmp"
}

# install_release_deb's twin for the projects that attach an .rpm to every
# release (fresh, pay-respects): the same verify-a-published-checksum rule,
# then dnf on the local file so its dependencies resolve.
install_release_rpm() {         # install_release_rpm <owner/repo> <asset regex>
    local url tmp f want got rc
    DNF_LAST_ERROR=""
    url=$(github_latest_asset_url "$1" "$2")
    [ -n "$url" ] || { DNF_LAST_ERROR="installer: no matching release asset was found"; return 1; }
    tmp=$(mktemp -d -p "$RUN_TMPDIR" rpm_XXXXXX); f="$tmp/${url##*/}"
    curl -fsSL "$url" -o "$f" 2>/dev/null || {
        rm -rf "$tmp"; DNF_LAST_ERROR="installer: could not download ${url%%\?*}"; return 1
    }
    want=$(curl -fsSL "${url}.sha256" 2>/dev/null | grep -oiE '[0-9a-f]{64}' | head -1)
    got=$(sha256sum "$f" 2>/dev/null | cut -d' ' -f1)
    if [ -n "$want" ] && [ "$got" != "$want" ]; then
        substep "${C_RED}Checksum mismatch on ${url##*/}${C_RESET}"
        rm -rf "$tmp"; DNF_LAST_ERROR="installer: refused ${url##*/}, its checksum does not match"; return 1
    fi
    dnf_install "$f"; rc=$?
    rm -rf "$tmp"
    return "$rc"
}

ensure_fresh_fedora() {
    rpm_pkg_installed fresh-editor && return 0
    install_release_rpm sinelaw/fresh "/fresh-editor-[0-9][^/]*\.$(uname -m)\.rpm$"
    rpm_pkg_installed fresh-editor
}

ensure_pay_respects_fedora() {
    rpm_pkg_installed pay-respects && return 0
    install_release_rpm iffse/pay-respects "/pay-respects-[0-9][^/]*\.$(uname -m)\.rpm$"
    rpm_pkg_installed pay-respects
}

# ── Brave (Fedora) ───────────────────────────────────────────────────────────
# Brave's own RPM repos carry brave-origin and brave-origin-beta beside the
# classic browser, the same names the apt repos use.
ensure_brave_fedora() {
    local channel="$1" pkg="$2" host file
    rpm_pkg_installed "$pkg" && return 0
    if [[ "$channel" == "beta" ]]; then
        host="brave-browser-rpm-beta.s3.brave.com";    file="brave-browser-beta.repo"
    else
        host="brave-browser-rpm-release.s3.brave.com"; file="brave-browser.repo"
    fi
    dnf_add_repo_file "https://${host}/${file}" "$file" || return 1
    dnf_install "$pkg"
    rpm_pkg_installed "$pkg"
}

# ── VS Code (Fedora) ─────────────────────────────────────────────────────────
# Microsoft documents this repo as a heredoc rather than a hosted .repo file.
ensure_vscode_fedora() {
    local pkg="$1"
    rpm_pkg_installed "$pkg" && return 0
    if [ ! -s /etc/yum.repos.d/vscode.repo ]; then
        sudo rpm --import https://packages.microsoft.com/keys/microsoft.asc &>/dev/null
        printf '[code]\nname=Visual Studio Code\nbaseurl=https://packages.microsoft.com/yumrepos/vscode\nenabled=1\nautorefresh=1\ntype=rpm-md\ngpgcheck=1\ngpgkey=https://packages.microsoft.com/keys/microsoft.asc\n' \
            | sudo tee /etc/yum.repos.d/vscode.repo >/dev/null
    fi
    dnf_install "$pkg"
    rpm_pkg_installed "$pkg"
}

# ── Docker Engine (Fedora) ───────────────────────────────────────────────────
# Docker's documented order: Fedora's moby-engine and podman-docker own the
# same paths, so they go first. RHEL clones take Docker's rhel directory.
ensure_docker_fedora() {
    rpm_pkg_installed docker-ce && return 0
    local pkg host=fedora
    [ "$OS_ID" = fedora ] || host=rhel
    # Repo first, as on apt: removing these before it was known to be reachable
    # left a machine with neither Docker when download.docker.com was not.
    dnf_add_repo_file "https://download.docker.com/linux/${host}/docker-ce.repo" docker-ce.repo || return 1
    for pkg in docker docker-client docker-client-latest docker-common docker-latest \
               docker-latest-logrotate docker-logrotate docker-selinux docker-engine-selinux \
               docker-engine moby-engine podman-docker; do
        rpm_pkg_installed "$pkg" && sudo dnf remove --assumeyes "$pkg" &>/dev/null
    done
    dnf_install docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
    rpm_pkg_installed docker-ce
}

# ── NixOS (nix) package helpers ──────────────────────────────────────────────
# Everything goes into the user's own profile from nixpkgs: no root, and
# nothing written to configuration.nix — that file is the owner's to edit.
NIX_FLAGS=(--extra-experimental-features 'nix-command flakes')
NIX_LAST_ERROR=""

# Every attribute in the user's profile, one per line, whichever tool made it.
# Parameter expansion, not a regex: bash's =~ quoting differs between 5.1 and
# 5.2, and a miss here reinstalls every package on the next run.
nix_profile_attrs() {
    command -v nix &>/dev/null || return 0
    local json line attr rest
    json=$(nix "${NIX_FLAGS[@]}" profile list --json 2>/dev/null) || true
    # Every occurrence, not one per line: nix prints this JSON pretty only to
    # a terminal, and captured here it is one line, so a per-line read saw
    # the first package and no other.
    #   "attrPath": "legacyPackages.x86_64-linux.fresh-editor"
    #   or "attrPath": "nixpkgs#fresh-editor", or "attrPath": null
    rest="$json"
    while [[ "$rest" == *'"attrPath"'* ]]; do
        rest="${rest#*\"attrPath\"}"
        attr="${rest#"${rest%%[![:space:]:]*}"}"
        # null (a store path, no attribute): skip it rather than read the
        # next key's name as one.
        case "$attr" in \"*) ;; *) continue ;; esac
        attr="${attr#\"}"
        attr="${attr%%\"*}"
        [ -n "$attr" ] || continue
        attr="${attr##*#}"
        printf '%s\n' "${attr##*.}"
    done
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        # nix-env -q prints name-version; strip from the first -<digit>.
        printf '%s\n' "${line%%-[0-9]*}"
    done < <(nix-env -q 2>/dev/null)
    return 0
}

nix_pkg_installed() {
    nix_profile_attrs | grep -qxF "$1" && return 0
    command -v "${PKG_BIN[$1]:-$1}" &>/dev/null
}

# `nix profile` refuses a profile nix-env made, and nix-env one that
# `nix profile` made. Follow whichever this user already has; a fresh account
# gets the new kind.
nix_profile_is_env() {
    local p
    for p in "$HOME/.nix-profile" "${XDG_STATE_HOME:-$HOME/.local/state}/nix/profile"; do
        [ -e "$p/manifest.nix" ] && return 0
    done
    return 1
}

nix_install() {                 # nix_install <attr>...
    NIX_LAST_ERROR=""
    local a want=() out="" _rc=0 _o
    for a in "$@"; do nix_pkg_installed "$a" || want+=("$a"); done
    [ "${#want[@]}" -gt 0 ] || return 0
    spin_start
    if ! nix_profile_is_env; then
        out=$(nix "${NIX_FLAGS[@]}" profile install "${want[@]/#/nixpkgs#}" </dev/null 2>&1) || _rc=$?
    else
        # The channel is called nixpkgs on a plain nix install and nixos for
        # NixOS's root; with neither downloaded, the channel URL still works.
        for a in "${want[@]}"; do
            _o=$(nix-env -iA "nixpkgs.$a" </dev/null 2>&1) \
                || _o=$(nix-env -iA "nixos.$a" </dev/null 2>&1) \
                || _o=$(nix-env -f channel:nixpkgs-unstable -iA "$a" </dev/null 2>&1) \
                || { _rc=1; out+="$_o"$'\n'; }
        done
    fi
    spin_stop
    hash -r
    [ "$_rc" -eq 0 ] && return 0
    NIX_LAST_ERROR="$out"
    return "$_rc"
}

# The distro's own package manager, for the callers that only need "install
# these names": ensure_cmd, stow, fontconfig for the fonts, the batch passes.
sys_install() {                 # sys_install <pkg>...
    case "$DISTRO" in
        arch)   pacman_install "$@" ;;
        debian) apt_install "$@" ;;
        fedora) dnf_install "$@" ;;
        nix)    nix_install "$@" ;;
    esac
}

# What fetching fonts and vendor files needs first: ensure_apt_deps on apt,
# plain curl everywhere else (gpg is apt's keyring business).
ensure_fetch_deps() {
    if [[ "$DISTRO" == "debian" ]]; then ensure_apt_deps; return; fi
    command -v curl &>/dev/null || sys_install curl
}

# Vendor installers unpack an archive with a tool no base install promises:
# unzip for the fonts and bun, zstd for ollama (its releases are .tar.zst only,
# and its installer stops dead without one). Package and binary share the name
# on every distro.
ensure_cmd() {                  # ensure_cmd <tool>
    command -v "$1" &>/dev/null && return 0
    if [[ "$DISTRO" == "arch" ]]; then arch_install "$1"; else sys_install "$1"; fi
}

# A PPA that has no build for the running release does not just fail to
# provide its package — it leaves behind a source with no Release file, and
# from then on every apt-get update on the machine exits non-zero, including
# ones that have nothing to do with this installer. So: add it, and if the
# refresh starts complaining about this PPA specifically, take it back out
# before falling through to whatever the caller's fallback is.
add_ppa() {
    local ppa="$1" owner name try
    ensure_apt_deps
    # It asks Launchpad for the PPA's signing key, and Launchpad times out
    # often enough that one try failed ulauncher on a CI run that the next
    # run passed.
    for try in 1 2 3; do
        sudo add-apt-repository -y "$ppa" &>/dev/null && break
        if [ "$try" -eq 3 ]; then
            substep "${C_YELLOW}Could not add ${ppa} — Launchpad did not answer${C_RESET}"
            return 1
        fi
        sleep 5
    done
    APT_UPDATED=0
    apt_update_once && return 0

    owner="${ppa#ppa:}"; name="${owner#*/}"; owner="${owner%%/*}"
    grep -qiE "${owner}/${name}|${owner}-ubuntu-${name}" <<< "$APT_UPDATE_ERROR" || return 1

    substep "${C_YELLOW}${ppa} has no build for this release — removing it again${C_RESET}"
    sudo rm -f "$APT_SOURCES_D/${owner}-ubuntu-${name}"-*.sources \
               "$APT_SOURCES_D/${owner}-ubuntu-${name}"-*.list
    APT_UPDATED=0
    apt_update_once
    return 1
}

# Debian's architecture names, which the release-asset patterns are written in.
# Fedora reuses those release helpers and has no dpkg to ask.
deb_arch() {
    if [[ "$DISTRO" == "debian" ]]; then dpkg --print-architecture; return; fi
    case "$(uname -m)" in
        x86_64)  echo amd64 ;;
        aarch64) echo arm64 ;;
        armv7l)  echo armhf ;;
        i?86)    echo i386 ;;
        *)       uname -m ;;
    esac
}

# ── apt mirror fallback ──────────────────────────────────────────────────────
# VPS and cloud images often ship a regional mirror that is slow, half-synced or
# retired, and then every apt-get fails with 404s or hash mismatches. When the
# index cannot be refreshed, add the canonical mirror alongside whatever is
# already configured (never replacing it).
#
# Architecture decides the Ubuntu host: archive.ubuntu.com carries amd64/i386
# and 404s for arm64, ports.ubuntu.com carries the other architectures and 404s
# for amd64 — both verified against the live indexes. Getting this wrong is
# exactly how an ARM VPS ends up unable to install anything.
APT_FALLBACK_ADDED=0
apt_add_fallback_mirror() {
    [ "$APT_FALLBACK_ADDED" -eq 1 ] && return 1
    APT_FALLBACK_ADDED=1

    # The base release's codename, not the derivative's own: Mint's is wilma
    # (Ubuntu's noble), elementary's circe, LMDE's faye (Debian's bookworm),
    # and lines naming those 404 on Ubuntu's and Debian's mirrors.
    local codename
    if [ "$IS_UBUNTU" -eq 1 ]; then
        codename="$(. /etc/os-release 2>/dev/null && printf '%s' "${UBUNTU_CODENAME:-${VERSION_CODENAME:-}}")"
    else
        codename="$(. /etc/os-release 2>/dev/null && printf '%s' "${DEBIAN_CODENAME:-${VERSION_CODENAME:-}}")"
    fi
    [ -n "$codename" ] || return 1

    # The name carries no "dotfiles": /etc outlives $HOME, so a file here is a
    # more permanent trace than the bashrc hook that dropped the word. The stem
    # is also in APT_OWN_SOURCES, so this file can be removed again — see there.
    local list="$APT_SOURCES_D/zz-installer-fallback.list"
    local host
    if [ "$IS_UBUNTU" -eq 1 ]; then
        case "$(deb_arch)" in
            amd64|i386) host="http://archive.ubuntu.com/ubuntu" ;;
            *)          host="http://ports.ubuntu.com/ubuntu-ports" ;;
        esac
        # Already on the canonical mirror? Then a duplicate cannot fix anything.
        # The // anchors the host: us.archive.ubuntu.com and the EC2 regional
        # mirrors are exactly the half-synced ones this exists to work around.
        grep -rqsF "//${host#http://}" /etc/apt/sources.list /etc/apt/sources.list.d/ && return 1
        printf 'deb %s %s main restricted universe multiverse\ndeb %s %s-updates main restricted universe multiverse\ndeb %s %s-security main restricted universe multiverse\n' \
            "$host" "$codename" "$host" "$codename" "$host" "$codename" \
            | sudo tee "$list" >/dev/null
    else
        host="http://deb.debian.org/debian"
        grep -rqs 'deb.debian.org' /etc/apt/sources.list /etc/apt/sources.list.d/ && return 1
        # main/contrib/non-free only — every Debian release has those three,
        # while non-free-firmware would error out on anything before bookworm.
        printf 'deb %s %s main contrib non-free\ndeb %s %s-updates main contrib non-free\ndeb http://security.debian.org/debian-security %s-security main contrib non-free\n' \
            "$host" "$codename" "$host" "$codename" "$codename" \
            | sudo tee "$list" >/dev/null
    fi
    substep "${C_YELLOW}Added fallback mirror: ${host}${C_RESET}"
    return 0
}

# GitHub "latest release" asset lookup — no jq dependency
# The latest release's tag from the /latest redirect: no API, so no 60/hour
# per-IP limit. Empty if GitHub does not redirect to a tag.
github_latest_tag() {           # github_latest_tag <owner/repo>
    curl -fsSLI -o /dev/null -w '%{url_effective}' "https://github.com/$1/releases/latest" 2>/dev/null \
        | sed -n 's#.*/tag/##p'
}

# The latest release's version, from its first digit on: v1.2.3 and jq-1.8.2
# both come back as plain numbers.
github_latest_version() {       # github_latest_version <owner/repo>
    github_latest_tag "$1" | sed 's/^[^0-9]*//'
}

# Is version $1 at least $2? sort -V, after dropping a Debian epoch.
version_ge() {                  # version_ge <have> <want>
    [ "$(printf '%s\n' "$2" "${1#*:}" | sort -V | head -1)" = "$2" ]
}

github_latest_asset_url() {
    local repo="$1" pattern="$2" url tag
    url=$(curl -fsSL "https://api.github.com/repos/${repo}/releases/latest" 2>/dev/null \
        | grep -oP '"browser_download_url":\s*"\K[^"]+' \
        | grep -Ei -m1 -e "$pattern")
    [ -n "$url" ] && { printf '%s\n' "$url"; return 0; }

    # The unauthenticated API allows 60 requests/hour per IP — behind shared
    # NAT, or on a second run, it returns a 403 and the lookup came back empty
    # with no explanation. The release page has no such limit: resolve the tag
    # from the /latest redirect, then read that tag's asset list.
    tag=$(github_latest_tag "$repo")
    [ -n "$tag" ] || return 1
    curl -fsSL "https://github.com/${repo}/releases/expanded_assets/${tag}" 2>/dev/null \
        | grep -oP 'href="\K[^"]+' \
        | grep -Ei -m1 -e "$pattern" | sed 's#^/#https://github.com/#'
}

# Four of the tools below have no apt package anywhere and publish a .deb per
# release instead — same download every time, so it lives here once.
# apt-get on the downloaded file rather than dpkg -i: dpkg leaves unmet deps
# behind for the next apt run to trip over, apt-get resolves them.
# The asset pattern belongs to the caller, since every project names its builds
# differently — but it has to stay $-anchored wherever it is written, or the
# matching .deb.sha256 asset wins the grep.
#
# That .deb.sha256 is also the only integrity check any of the four can get.
# Every apt repo this script adds gets a verified signing key (apt_install_keyring);
# a release .deb gets nothing, and goes into a root install unsigned. So it is
# fetched here rather than only avoided. Checked against the live releases:
# sinelaw/fresh publishes a .sha256 beside every asset, fastfetch-cli/fastfetch,
# Ulauncher/Ulauncher and iffse/pay-respects publish nothing at all — no combined
# checksums.txt anywhere either, which is why this is one URL guess and not a
# per-repo map. A 404 therefore has to stay a normal install: making it fatal
# would break three working tools for a check that cannot be performed. A
# checksum that *is* published and does not match is refused, and said out loud.
#   install_release_deb <repo> <asset-pattern> [extra apt-get args...]
install_release_deb() {
    install_deb_url "$(github_latest_asset_url "$1" "$2")" "${@:3}"
}

# The half of the above that is not GitHub-specific: fetch a .deb, check any
# published checksum, hand it to apt. Split out for the vendors that publish a
# "latest" URL instead of a release feed (Discord), so there is one download-
# and-verify path rather than a second copy of it. Anything after the URL goes
# to apt-get as-is — yazi's .deb recommends a gigabyte of preview tools.
#   install_deb_url <url> [extra apt-get args...]
install_deb_url() {
    local url=$1 tmp want got rc out
    APT_LAST_ERROR=""
    [ -n "$url" ] || { APT_LAST_ERROR="installer: no matching release asset was found"; return 1; }
    tmp=$(mktemp -p "$RUN_TMPDIR" release_XXXXXX.deb)
    curl -fsSL "$url" -o "$tmp" 2>/dev/null || {
        rm -f "$tmp"; APT_LAST_ERROR="installer: could not download ${url%%\?*}"; return 1
    }

    # The file holds "<sha256>  <filename>". Grep the hash out instead of using
    # `sha256sum -c`, which insists the file sit there under its published name
    # — this one is a mktemp. Empty $want means nothing was published.
    #
    # Only for a URL that ends in the filename. Discord's is a download
    # endpoint with a query string, so appending .sha256 asks for
    # "...format=deb.sha256" — a different request whose answer has nothing to
    # do with this file. A 200 there with 64 hex characters anywhere in it
    # would refuse a perfectly good install.
    want=""
    case "$url" in
        *\?*) ;;
        *) want=$(curl -fsSL "${url}.sha256" 2>/dev/null | grep -oiE '[0-9a-f]{64}' | head -1) ;;
    esac
    if [ -n "$want" ]; then
        # sha256sum is coreutils: Essential:yes on Debian, in base on Arch, so
        # its absence means a box that cannot apt-get either. If it is somehow
        # gone $got comes back empty and fails the compare — being handed a
        # checksum and installing anyway because we could not check it is the
        # one outcome worth refusing over.
        got=$(sha256sum "$tmp" 2>/dev/null | cut -d' ' -f1)
        if [ "$got" != "$want" ]; then
            rm -f "$tmp"
            substep "${C_RED}Checksum mismatch on ${url##*/}${C_RESET}"
            substep "${C_DIM}expected ${want} · got ${got:-nothing, sha256sum failed}${C_RESET}"
            error "Refusing to install it — that .deb would go in as root"
            APT_LAST_ERROR="installer: checksum mismatch on ${url##*/}, refused"
            return 1
        fi
    fi

    out=$(apt_get install -y "${@:2}" "$tmp" 2>&1); rc=$?
    rm -f "$tmp"
    [ "$rc" -eq 0 ] || APT_LAST_ERROR="$out"
    return "$rc"
}

# ── ghostty (Debian/Ubuntu) ───────────────────────────────────────────────────
# mkasberg/ghostty-ubuntu's installer self-detects Ubuntu (PPA) vs Debian
# Trixie/Forky (signed repo) and grabs the right .deb either way.
ensure_ghostty_deb() {
    command -v ghostty &>/dev/null && return 0
    ensure_apt_deps
    # </dev/null: without it this reads the rest of the curl|bash download
    # stream as its own stdin, the same bug every other vendor installer here
    # is run with the redirect to avoid.
    bash -c "$(curl -fsSL https://raw.githubusercontent.com/mkasberg/ghostty-ubuntu/HEAD/install.sh)" &>/dev/null 2>&1 </dev/null
    command -v ghostty &>/dev/null
}

# ── kitty (Debian/Ubuntu) ─────────────────────────────────────────────────────
# kitty.conf uses cursor_trail (0.37+); Debian 12 ships 0.26 and Ubuntu 24.04
# 0.32, which log "Ignoring unknown config key". Take the archive only when it
# is new enough, else kitty's own binary installer (~/.local/kitty.app) plus the
# documented desktop integration (sw.kovidgoyal.net/kitty/binary/).
ensure_kitty_deb() {
    apt_pkg_installed kitty && return 0
    local cand app="$HOME/.local/kitty.app"
    [ -x "$app/bin/kitty" ] && return 0
    apt_update_once
    cand=$(apt-cache policy kitty 2>/dev/null | sed -n 's/^ *Candidate: *//p')
    if [ -n "$cand" ] && [ "$cand" != "(none)" ] \
       && [ "$(printf '%s\n' 0.37 "$cand" | sort -V | head -1)" = 0.37 ]; then
        apt_install kitty
        apt_pkg_installed kitty && return 0
    fi

    ensure_cmd curl || return 1
    # Its .txz is unpacked with tar -J, and a minimal Debian has no xz until
    # some later package happens to pull xz-utils in.
    command -v xz &>/dev/null || apt_install xz-utils
    # sh -c "$(curl)" rather than `| sh`, so </dev/null does not replace the script.
    sh -c "$(curl -fsSL https://sw.kovidgoyal.net/kitty/installer.sh)" kitty-installer launch=n &>/dev/null 2>&1 </dev/null
    [ -x "$app/bin/kitty" ] || return 1
    local apps="$XDG_DATA/applications" f
    mkdir -p "$HOME/.local/bin" "$apps"
    ln -sf "$app/bin/kitty" "$app/bin/kitten" "$HOME/.local/bin/"
    for f in kitty kitty-open; do
        [ -f "$app/share/applications/$f.desktop" ] || continue
        # Unanchored, as kitty's docs do it: TryExec=kitty needs the same
        # absolute path, or a desktop without ~/.local/bin on PATH hides it.
        sed -e "s|Icon=kitty|Icon=$app/share/icons/hicolor/256x256/apps/kitty.png|g" \
            -e "s|Exec=kitty|Exec=$app/bin/kitty|g" \
            "$app/share/applications/$f.desktop" > "$apps/$f.desktop"
    done
    return 0
}

# ── alacritty (Debian/Ubuntu) ────────────────────────────────────────────────
# Debian has had it in main since bookworm, so plain apt is the whole story
# there. Ubuntu carries it in universe too, a release or so behind upstream —
# good enough to prefer, with aslatter's PPA (the upstream-suggested source,
# builds back to 18.04) only as the fallback when universe has nothing.
ensure_alacritty_deb() {
    apt_pkg_installed alacritty && return 0
    apt_install alacritty
    apt_pkg_installed alacritty && return 0

    if [ "$IS_UBUNTU" -eq 1 ]; then
        add_ppa ppa:aslatter/ppa
        apt_install alacritty
    fi
    apt_pkg_installed alacritty
}

# ── wezterm (Debian/Ubuntu) ──────────────────────────────────────────────────
# Not in apt on either distro, so the vendor Fury repo is the only path. It
# publishes two packages that conflict with each other — take the nightly one:
# the last stable release is 20240203, two and a half years old, and the same
# staleness is why wezterm-git rather than extra/wezterm is the Arch pick here.
ensure_wezterm_deb() {
    apt_pkg_installed wezterm-nightly && return 0
    ensure_apt_deps
    apt_install_keyring https://apt.fury.io/wez/gpg.key \
        /usr/share/keyrings/wezterm-fury.gpg || return 1
    # The two literal asterisks are not a glob left in by mistake — Fury serves
    # one flat pool and wants them as the distribution and component fields.
    apt_write_source_line \
        'deb [signed-by=/usr/share/keyrings/wezterm-fury.gpg] https://apt.fury.io/wez/ * *' \
        /etc/apt/sources.list.d/wezterm.list
    apt_update_once
    apt_install wezterm-nightly
    apt_pkg_installed wezterm-nightly
}

# ── fastfetch (Debian/Ubuntu) ─────────────────────────────────────────────────
ensure_fastfetch_deb() {
    local apat
    # Upstream names 32-bit ARM builds armv7l/armv6l, never Debian's
    # armhf/armel, so those need translating or nothing matches.
    case "$(deb_arch)" in
        amd64) apat='amd64|x86_64' ;;
        arm64) apat='arm64|aarch64' ;;
        armhf) apat='armv7l' ;;
        armel) apat='armv6l' ;;
        *)     apat="$(deb_arch)" ;;
    esac
    upstream_deb fastfetch fastfetch-cli/fastfetch "linux-(${apat})\.deb$"
}

# ── ulauncher (Debian/Ubuntu) ─────────────────────────────────────────────────
ensure_ulauncher_deb() {
    apt_pkg_installed ulauncher && return 0
    if [ "$IS_UBUNTU" -eq 1 ]; then
        add_ppa ppa:agornostal/ulauncher
        apt_install ulauncher
    else
        install_release_deb "Ulauncher/Ulauncher" '_all\.deb$'
    fi
    apt_pkg_installed ulauncher
}

# ── fresh (Debian/Ubuntu) ────────────────────────────────────────────────────
# No apt package anywhere — upstream publishes a .deb per release instead. The
# arch suffix is Debian's own (amd64/arm64), which is what deb_arch prints.
ensure_fresh_deb() {
    apt_pkg_installed fresh-editor && return 0
    install_release_deb "sinelaw/fresh" "_$(deb_arch)\.deb$"
    apt_pkg_installed fresh-editor
}

# ── pay-respects (Debian/Ubuntu) ─────────────────────────────────────────────
# Not in apt on any release; upstream publishes a .deb per release, named the
# way ensure_fresh_deb's pattern already expects. Replaces thefuck, which apt
# still ships as the unpatched 3.32 — it imports `imp`, gone since Python 3.12,
# so it dies on import on every supported Ubuntu.
ensure_pay_respects_deb() {
    apt_pkg_installed pay-respects && return 0
    install_release_deb "iffse/pay-respects" "_$(deb_arch)\.deb$"
    apt_pkg_installed pay-respects
}

# ── gh (Debian/Ubuntu) ───────────────────────────────────────────────────────
# In Ubuntu universe and Debian trixie, but not in bookworm. Upstream's own apt
# repo would work; the release .deb is one fewer third-party source on the
# machine, and it is named the way install_release_deb already expects.
ensure_gh_deb() {
    upstream_deb gh cli/cli "_$(deb_arch)\.deb$"
}

# ── git-delta (Debian/Ubuntu) ────────────────────────────────────────────────
# Same story as gh: Ubuntu 23.04+ and Debian trixie have it, bookworm does not.
ensure_delta_deb() {
    # Two assets end in _<arch>.deb here — git-delta_ and git-delta-musl_ —
    # and github_latest_asset_url takes the first match, which is the musl one.
    # It installs under the package name git-delta-musl, so the check below
    # then calls a good install a failure. The prefix is what separates them.
    upstream_deb git-delta dandavison/delta "git-delta_.*_$(deb_arch)\.deb$"
}

# ── One binary out of a GitHub release tarball (Debian/Ubuntu) ──────────────
# lazygit, lazydocker and atuin publish no .deb: a tarball per architecture and
# a checksum beside it. Where the checksum lives is the per-project part —
# jesseduffield ships one checksums.txt per release, atuin a .sha256 per asset —
# so both are tried, and the same verify-before-a-root-install rule as
# install_deb_url applies: a published hash that does not match is refused,
# none at all installs. The binary is found wherever the tarball keeps it
# (lazygit's is at the top, atuin's one directory down) and lands in
# /usr/local/bin, outside dpkg — which is why each caller has a PKG_BIN entry.
#   install_release_bin <repo> <asset-pattern> <binary>
install_release_bin() {
    local url tmp want got f
    url=$(github_latest_asset_url "$1" "$2")
    [ -n "$url" ] || return 1
    tmp=$(mktemp -d -p "$RUN_TMPDIR" "${3}_XXXXXX")
    curl -fsSL "$url" -o "$tmp/release" 2>/dev/null || { rm -rf "$tmp"; return 1; }
    # Each project names its checksum differently: <asset>.sha256 (starship,
    # ripgrep), <asset>.sha (micro), or one list for the release (lazygit's
    # checksums.txt, jq's sha256sum.txt).
    want=$(curl -fsSL "${url}.sha256" 2>/dev/null | grep -oiE '[0-9a-f]{64}' | head -1)
    [ -n "$want" ] || want=$(curl -fsSL "${url}.sha" 2>/dev/null | grep -oiE '[0-9a-f]{64}' | head -1)
    for f in checksums.txt sha256sum.txt; do
        [ -n "$want" ] || want=$(curl -fsSL "${url%/*}/$f" 2>/dev/null \
            | grep -F "${url##*/}" | grep -oiE '^[0-9a-f]{64}' | head -1)
    done
    got=$(sha256sum "$tmp/release" 2>/dev/null | cut -d' ' -f1)
    if [ -n "$want" ] && [ "$got" != "$want" ]; then
        substep "${C_RED}Checksum mismatch on ${url##*/}${C_RESET}"
        substep "${C_DIM}expected ${want} · got ${got:-nothing, sha256sum failed}${C_RESET}"
        error "Refusing to install it — that binary would go in as root"
        rm -rf "$tmp"; return 1
    fi
    if tar -tf "$tmp/release" &>/dev/null; then
        tar -xf "$tmp/release" -C "$tmp" 2>/dev/null
        f=$(find "$tmp" -type f -name "$3" | head -1)
    else
        f="$tmp/release"        # a bare binary: jq publishes one per arch
    fi
    [ -n "$f" ] && sudo install -m755 "$f" "/usr/local/bin/$3"
    rm -rf "$tmp"
    command -v "$3" &>/dev/null
}

# Debian/Ubuntu: upstream's latest release for the dev tools, not the
# archive's — Debian 12 shipped gh 2.23, fzf 0.38 and Neovim 0.7. Already at or
# past the latest tag: nothing to do. Behind it, which is how every re-run
# keeps them current: replaced. GitHub not answering is never a reason to
# touch something that works.
upstream_deb() {                # upstream_deb <package> <owner/repo> <asset regex>
    local have want
    want=$(github_latest_version "$2")
    if apt_pkg_installed "$1"; then
        have=$(dpkg-query -W -f '${Version}' "$1" 2>/dev/null)
        { [ -z "$want" ] || version_ge "$have" "$want"; } && return 0
        substep "${C_DIM}${1} ${have} → ${want}${C_RESET}"
    fi
    install_release_deb "$2" "$3" && apt_pkg_installed "$1"
}

upstream_bin() {                # upstream_bin <binary> <owner/repo> <asset regex>
    local have want
    want=$(github_latest_version "$2")
    have=$("$1" --version </dev/null 2>/dev/null | grep -oE '[0-9]+\.[0-9]+(\.[0-9]+)?' | head -1)
    if [ -n "$have" ]; then
        { [ -z "$want" ] || version_ge "$have" "$want"; } && return 0
        substep "${C_DIM}${1} ${have} → ${want}${C_RESET}"
    fi
    install_release_bin "$2" "$3" "$1"
}

# Rust/Go projects name builds by target triple, Debian by its own arch.
rust_arch() { case "$(deb_arch)" in amd64) echo x86_64 ;; arm64) echo aarch64 ;; *) uname -m ;; esac; }

# ── lazygit (Debian/Ubuntu) ───────────────────────────────────────────────────
ensure_lazygit_deb() {
    local apat
    case "$(deb_arch)" in
        amd64)        apat='x86_64' ;;
        arm64)        apat='arm64' ;;
        armhf|armel)  apat='armv6' ;;
        i386)         apat='32-bit' ;;
        *)            apat="$(uname -m)" ;;
    esac
    upstream_bin lazygit jesseduffield/lazygit "Linux_${apat}\.tar\.gz$"
}

# ── lazydocker (Debian/Ubuntu) ───────────────────────────────────────────────
# lazygit's sibling, same author and the same release shape, but in no apt
# archive at all — not even Debian sid — so there is no apt attempt to make.
# The \.tar anchor keeps Linux_x86 from matching Linux_x86_64's prefix.
ensure_lazydocker_deb() {
    local apat
    case "$(deb_arch)" in
        amd64) apat='x86_64' ;;
        arm64) apat='arm64' ;;
        armhf) apat='armv7' ;;
        armel) apat='armv6' ;;
        i386)  apat='x86' ;;
        *)     apat="$(uname -m)" ;;
    esac
    install_release_bin jesseduffield/lazydocker "_Linux_${apat}\.tar\.gz$" lazydocker
}

# ── atuin (Debian/Ubuntu) ────────────────────────────────────────────────────
# Debian 13 packages it; Debian 12 and Ubuntu 24.04 do not. The fallback is the
# musl tarball, which is static and so has no glibc floor to trip over. Not the
# vendor's setup.atuin.sh: that installs into ~/.atuin and appends its own init
# to the rc files, and ~/.zshrc here is a stow symlink into the checkout. The
# leading / keeps the atuin-server-* assets from matching.
ensure_atuin_deb() {
    upstream_bin atuin atuinsh/atuin "/atuin-$(rust_arch)-unknown-linux-musl\.tar\.gz$"
}

# ── yazi (Debian/Ubuntu) ─────────────────────────────────────────────────────
# In no Debian or Ubuntu archive; upstream attaches a .deb to every release.
# The musl one, not gnu: the gnu .deb Depends on libc6 >= 2.39, which Ubuntu
# 24.04 has and Debian 12 (2.36) does not, and the musl one depends on `file`
# alone. --no-install-recommends like every apt_install here — the .deb
# recommends ffmpeg, imagemagick, poppler and 7zip for its previews, which is
# most of a gigabyte on a VPS that wanted a file manager.
ensure_yazi_deb() {
    apt_pkg_installed yazi && return 0
    local a
    case "$(deb_arch)" in
        amd64) a='x86_64' ;;
        arm64) a='aarch64' ;;
        *)     return 1 ;;
    esac
    install_release_deb sxyazi/yazi "yazi-${a}-unknown-linux-musl\.deb$" --no-install-recommends
    apt_pkg_installed yazi
}

# ── starship (Debian/Ubuntu) ──────────────────────────────────────────────────
ensure_starship_deb() {
    upstream_bin starship starship/starship "/starship-$(rust_arch)-unknown-linux-musl\.tar\.gz$"
}

# ── Keyring install, checked ─────────────────────────────────────────────────
# `curl … | gpg --dearmor | sudo tee key.gpg` reports the exit status of tee,
# which succeeds whatever it was handed. A failed download therefore wrote an
# empty keyring, the caller went on to add the sources entry anyway, and every
# apt-get update from then on failed to verify that repo — with nothing
# anywhere saying the key never arrived.
#
# Fetch to a temp file, check curl, check the result is non-empty and really is
# a key, and only then install it. Returns non-zero so callers can skip writing
# a sources entry that could not possibly work.
#   apt_install_keyring <url> <dest> [--armored]
apt_install_keyring() {
    local url="$1" dest="$2" armored="${3:-}"
    local tmp; tmp="$(mktemp -p "$RUN_TMPDIR" keyring_XXXXXX)" || return 1
    # ${url%%/*} stops at the // in the scheme and prints "https:".
    local host="${url#*://}"; host="${host%%/*}"
    curl -fsSL "$url" -o "$tmp" 2>/dev/null || {
        substep "${C_YELLOW}Could not download the signing key from ${host}${C_RESET}"
        rm -f "$tmp"; return 1
    }
    [ -s "$tmp" ] || { substep "${C_YELLOW}Signing key came back empty${C_RESET}"; rm -f "$tmp"; return 1; }
    if [ "$armored" = "--armored" ]; then
        # Validate it too. This branch serves three of the five callers, and
        # without a check any 200-response body — a captive portal page, an S3
        # XML error — gets sudo-installed into the trusted keyring directory,
        # after which every apt-get update fails signature verification. That
        # is the exact failure this function exists to prevent.
        if ! gpg --show-keys --with-colons "$tmp" 2>/dev/null | grep -q '^pub'; then
            substep "${C_YELLOW}What came back from ${host} is not a PGP key${C_RESET}"
            rm -f "$tmp"; return 1
        fi
        sudo install -m644 -D "$tmp" "$dest" 2>/dev/null || { rm -f "$tmp"; return 1; }
    else
        gpg --dearmor < "$tmp" > "$tmp.gpg" 2>/dev/null || {
            substep "${C_YELLOW}Signing key is not a valid GPG key${C_RESET}"
            rm -f "$tmp" "$tmp.gpg"; return 1
        }
        [ -s "$tmp.gpg" ] || { rm -f "$tmp" "$tmp.gpg"; return 1; }
        sudo install -m644 -D "$tmp.gpg" "$dest" 2>/dev/null || { rm -f "$tmp" "$tmp.gpg"; return 1; }
    fi
    rm -f "$tmp" "$tmp.gpg"
    return 0
}

# ── One-line apt source file ─────────────────────────────────────────────────
# Every ensure_<tool>_deb below that adds a plain one-line `deb [...] ...`
# source (as opposed to Brave's DEB822 .sources file, fetched whole) wrote this
# same tee + chmod + "needs update" reset by hand — chmod inconsistently, some
# had it and some didn't, and apt reads sources.list.d as _apt, not root, so a
# source list left 600 is silently never read. Always 644.
apt_write_source_line() {
    local line="$1" dest="$2"
    echo "$line" | sudo tee "$dest" >/dev/null
    sudo chmod 644 "$dest"
    APT_UPDATED=0
}

# ── eza (Debian/Ubuntu) ───────────────────────────────────────────────────────
# The archive's eza only when it can read the Catppuccin theme.yml stowed
# beside it, which takes 0.20+: Debian 13 has 0.21, but Ubuntu 24.04's universe
# build is 0.18 and would install fine and then ignore the theme without a word.
# Debian 12 has none. Both of those take eza's own repo instead. sort -V rather
# than dpkg --compare-versions only to keep the stub dpkg dumb; eza has no epoch.
ensure_eza_deb() {
    # eza's own apt repo is upstream's latest; apt then keeps it current, and
    # re-running this upgrades an archive eza (Debian 13's 0.21) onto it.
    if [ -f /etc/apt/sources.list.d/gierens.list ] && apt_pkg_installed eza; then
        apt_install eza; return      # already on the repo: this upgrades when it has moved on
    fi
    ensure_apt_deps
    apt_install_keyring https://raw.githubusercontent.com/eza-community/eza/main/deb.asc \
        /etc/apt/keyrings/gierens.gpg || return 1
    apt_write_source_line \
        "deb [signed-by=/etc/apt/keyrings/gierens.gpg] http://deb.gierens.de stable main" \
        /etc/apt/sources.list.d/gierens.list
    apt_update_once
    apt_install eza
    apt_pkg_installed eza
}

# ── zoxide (Debian/Ubuntu) ────────────────────────────────────────────────────
# Debian 12's 0.4.3 (2020) defines zi() in `zoxide init zsh`, which Zinit's zi
# alias turns into a parse error on every shell start; 0.9+ is fine (Ubuntu
# 24.04 has 0.9.3). Older candidates take upstream's release .deb (amd64/arm64).
ensure_zoxide_deb() {
    upstream_deb zoxide ajeetdsouza/zoxide "_$(deb_arch)\.deb$"
}

ensure_fzf_deb()  { upstream_deb fzf junegunn/fzf "/fzf_.*_$(deb_arch)\.deb$"; }
# fd's and bat's own .debs ship the real names, so no fdfind/batcat shim needed.
ensure_fd_deb()   { upstream_deb fd sharkdp/fd "/fd_.*_$(deb_arch)\.deb$"; }
ensure_bat_deb()  { upstream_deb bat sharkdp/bat "/bat_.*_$(deb_arch)\.deb$"; }
ensure_ripgrep_deb() { upstream_bin rg BurntSushi/ripgrep "/ripgrep-.*-$(rust_arch)-unknown-linux-musl\.tar\.gz$"; }
ensure_btop_deb() { upstream_bin btop aristocratos/btop "/btop-$(rust_arch)-unknown-linux-musl\.tar\.gz$"; }
ensure_jq_deb()   { upstream_bin jq jqlang/jq "/jq-linux-$(deb_arch)$"; }
ensure_micro_deb() {
    case "$(deb_arch)" in
        amd64) upstream_bin micro micro-editor/micro "/micro-.*-linux64-static\.tar\.gz$" ;;
        arm64) upstream_bin micro micro-editor/micro "/micro-.*-linux-arm64\.tar\.gz$" ;;
        *)     apt_pkg_installed micro || apt_install micro ;;
    esac
}

# ── neovim (Debian/Ubuntu) ───────────────────────────────────────────────────
# Upstream's release is a whole tree (the runtime files sit beside the binary),
# so it goes to /opt/nvim with the binary linked into /usr/local/bin, which
# comes before apt's /usr/bin on PATH. No published checksum to verify against.
ensure_neovim_deb() {
    local a have want url tmp
    case "$(deb_arch)" in
        amd64) a=x86_64 ;;
        arm64) a=arm64 ;;
        *)     apt_pkg_installed neovim || apt_install neovim; return ;;
    esac
    want=$(github_latest_version neovim/neovim)
    have=$(nvim --version </dev/null 2>/dev/null | head -1 | grep -oE '[0-9]+\.[0-9]+\.[0-9]+')
    if [ -n "$have" ]; then
        { [ -z "$want" ] || version_ge "$have" "$want"; } && return 0
        substep "${C_DIM}neovim ${have} → ${want}${C_RESET}"
    fi
    url=$(github_latest_asset_url neovim/neovim "/nvim-linux-${a}\.tar\.gz$")
    [ -n "$url" ] || return 1
    tmp=$(mktemp -d -p "$RUN_TMPDIR" nvim_XXXXXX)
    if curl -fsSL "$url" -o "$tmp/nvim.tar.gz" 2>/dev/null \
       && tar -xzf "$tmp/nvim.tar.gz" -C "$tmp" 2>/dev/null && [ -x "$tmp/nvim-linux-${a}/bin/nvim" ]; then
        sudo rm -rf /opt/nvim && sudo mv "$tmp/nvim-linux-${a}" /opt/nvim \
            && sudo chown -R root:root /opt/nvim && sudo ln -sf /opt/nvim/bin/nvim /usr/local/bin/nvim
    fi
    rm -rf "$tmp"
    [ -x /usr/local/bin/nvim ]
}

# ── proton-vpn-cli (Debian/Ubuntu) ────────────────────────────────────────────
# Official ProtonVPN repo bootstrapper — same repo.protonvpn.com/debian path
# serves both Debian and Ubuntu.
ensure_protonvpn_cli_deb() {
    apt_pkg_installed proton-vpn-cli && return 0

    if ! apt_pkg_installed protonvpn-stable-release; then
        ensure_apt_deps
        local listing_url="https://repo.protonvpn.com/debian/dists/stable/main/binary-all/"
        local listing deb_name tmp
        listing=$(curl -fsSL "$listing_url" 2>/dev/null)
        # Newest, not first: the listing is oldest-first, and 1.0.3-2 carries
        # the signing key that expired in 2024 — apt then cannot verify the repo.
        deb_name=$(grep -oP "protonvpn-stable-release[^\"'>]+\.deb" <<< "$listing" | sort -uV | tail -1)
        if [ -n "$deb_name" ]; then
            tmp=$(mktemp -p "$RUN_TMPDIR" protonvpn_XXXXXX.deb)
            if curl -fsSL "${listing_url}${deb_name}" -o "$tmp" 2>/dev/null; then
                sudo env DEBIAN_FRONTEND=noninteractive dpkg -i "$tmp" &>/dev/null 2>&1
            fi
            rm -f "$tmp"
        fi
        APT_UPDATED=0
        apt_update_once
    fi

    apt_install proton-vpn-cli
    apt_pkg_installed proton-vpn-cli
}

# ── proton-vpn-cli (Fedora 43+) ───────────────────────────────────────────────
# Proton's documented bootstrap: the noarch release rpm for this Fedora
# version, which drops the signed yum repo, then proton-vpn-cli from it.
# Newest rpm in the directory, same reason as the apt side: an older
# release package can carry a key that no longer verifies.
ensure_protonvpn_cli_fedora() {
    rpm_pkg_installed proton-vpn-cli && return 0
    local ver listing rpm_name tmp base rc
    ver="${FEDORA_VERSION%%.*}"
    [[ "$ver" =~ ^[0-9]+$ ]] || return 1
    base="https://repo.protonvpn.com/fedora-${ver}-stable/protonvpn-stable-release/"
    listing=$(curl -fsSL "$base" 2>/dev/null) || {
        DNF_LAST_ERROR="installer: could not read Proton's Fedora repo"
        return 1
    }
    rpm_name=$(grep -oE 'protonvpn-stable-release-[0-9][^"<>[:space:]]+\.noarch\.rpm' <<< "$listing" | sort -uV | tail -1)
    if [ -z "$rpm_name" ]; then
        DNF_LAST_ERROR="installer: Proton's Fedora repo listed no release rpm"
        return 1
    fi
    tmp=$(mktemp -p "$RUN_TMPDIR" protonvpn_XXXXXX.rpm) || return 1
    if ! curl -fsSL "${base}${rpm_name}" -o "$tmp" 2>/dev/null; then
        rm -f "$tmp"
        DNF_LAST_ERROR="installer: could not download ${rpm_name}"
        return 1
    fi
    dnf_install "$tmp"; rc=$?
    rm -f "$tmp"
    [ "$rc" -eq 0 ] || return "$rc"
    dnf_install proton-vpn-cli
    rpm_pkg_installed proton-vpn-cli
}

# ── Brave (Debian/Ubuntu) ─────────────────────────────────────────────────────
# Confirmed official channel names: brave-origin (stable), brave-origin-beta (beta)
ensure_brave_deb() {
    local channel="$1" pkg="$2"
    apt_pkg_installed "$pkg" && return 0
    ensure_apt_deps

    local host key_url key_file sources_file
    if [[ "$channel" == "beta" ]]; then
        host="brave-browser-apt-beta.s3.brave.com"
        key_url="https://${host}/brave-browser-beta-archive-keyring.gpg"
        key_file="/usr/share/keyrings/brave-browser-beta-archive-keyring.gpg"
        sources_file="/etc/apt/sources.list.d/brave-browser-beta.sources"
    else
        host="brave-browser-apt-release.s3.brave.com"
        key_url="https://${host}/brave-browser-archive-keyring.gpg"
        key_file="/usr/share/keyrings/brave-browser-archive-keyring.gpg"
        sources_file="/etc/apt/sources.list.d/brave-browser-release.sources"
    fi

    apt_install_keyring "$key_url" "$key_file" --armored || return 1
    # Same failure apt_install_keyring guards against two lines up: a bare
    # `sudo curl -o` trusts whatever came back — a captive portal page, an S3
    # XML error — straight into sources.list.d as root. Fetch unprivileged
    # first and check it actually looks like a DEB822 sources stanza.
    local tmp; tmp="$(mktemp -p "$RUN_TMPDIR" brave_sources_XXXXXX)" || return 1
    curl -fsSL "https://${host}/brave-browser.sources" -o "$tmp" 2>/dev/null || {
        substep "${C_YELLOW}Could not download Brave's sources file${C_RESET}"
        rm -f "$tmp"; return 1
    }
    if [ ! -s "$tmp" ] || ! grep -q '^Types:' "$tmp"; then
        substep "${C_YELLOW}What came back from ${host} is not a sources file${C_RESET}"
        rm -f "$tmp"; return 1
    fi
    sudo install -m644 "$tmp" "$sources_file" 2>/dev/null || { rm -f "$tmp"; return 1; }
    rm -f "$tmp"
    APT_UPDATED=0
    apt_update_once
    apt_install "$pkg"
    apt_pkg_installed "$pkg"
}

# ── VS Code (Debian/Ubuntu) ───────────────────────────────────────────────────
# code and code-insiders ship from the same Microsoft repo under the same key,
# differing only in the package name — so one function takes it as an argument.
# The keyring guard is why: picking insiders on its own still installs the key,
# and picking both does not fetch it a second time.
ensure_vscode_deb() {
    local pkg="$1"
    apt_pkg_installed "$pkg" && return 0
    ensure_apt_deps
    # Only when no source maps this repo yet, ours or anyone's. code and
    # code-insiders share it, so picking both used to re-write the line and
    # force a second full `apt update`. And VS Code's own .deb (and its setup
    # docs) write vscode.sources signed by /usr/share/keyrings/microsoft.gpg:
    # a second entry for the same repo with our keyring is "Conflicting values
    # set for option Signed-By", which stops every apt command on the machine.
    # The same test Microsoft's postinst makes before adding its own.
    if ! grep -qsE '^[[:space:]]*(deb[[:space:]].*[[:space:]]|URIs:([[:space:]].*)?[[:space:]])https?://packages\.microsoft\.com/repos/code/?([[:space:]]|$)' \
            /etc/apt/sources.list /etc/apt/sources.list.d/*.list /etc/apt/sources.list.d/*.sources; then
        if [ ! -s /etc/apt/keyrings/packages.microsoft.gpg ]; then
            apt_install_keyring https://packages.microsoft.com/keys/microsoft.asc \
                /etc/apt/keyrings/packages.microsoft.gpg || return 1
        fi
        apt_write_source_line \
            "deb [arch=amd64,arm64,armhf signed-by=/etc/apt/keyrings/packages.microsoft.gpg] https://packages.microsoft.com/repos/code stable main" \
            /etc/apt/sources.list.d/vscode.list
        apt_update_once
    fi
    apt_install "$pkg"
    apt_pkg_installed "$pkg"
}

# ── Flatpak ───────────────────────────────────────────────────────────────────
# A freshly installed flatpak has no remotes, so 'flatpak install <app>' fails
# with "no remote refs found" — the package alone is not usable.
ensure_flathub_remote() {
    command -v flatpak &>/dev/null || return 1
    flatpak remotes 2>/dev/null | grep -q '^flathub' && return 0
    sudo flatpak remote-add --if-not-exists flathub \
        https://dl.flathub.org/repo/flathub.flatpakrepo &>/dev/null 2>&1
}

# ── Claude Desktop (Debian/Ubuntu only — no Arch package) ─────────────────────
ensure_claude_desktop_deb() {
    apt_pkg_installed claude-desktop && return 0
    ensure_apt_deps
    apt_install_keyring https://downloads.claude.ai/claude-desktop/key.asc \
        /usr/share/keyrings/claude-desktop-archive-keyring.asc --armored || return 1
    apt_write_source_line \
        "deb [arch=amd64,arm64 signed-by=/usr/share/keyrings/claude-desktop-archive-keyring.asc] https://downloads.claude.ai/claude-desktop/apt/stable stable main" \
        /etc/apt/sources.list.d/claude-desktop.list
    apt_update_once
    apt_install claude-desktop
    apt_pkg_installed claude-desktop
}

# ── Slack (Ubuntu only) ───────────────────────────────────────────────────────
# packagecloud is Slack's own repo and is still current — it carries the same
# build the AUR package repackages — so this is an apt source rather than a
# downloaded .deb, and slack upgrades with everything else afterwards. The
# suite name is packagecloud's own convention, not a jessie-era package.
#
# Debian is excluded from the app list instead of coming through here: the .deb
# depends on libappindicator3-1, which Debian dropped after bullseye (only
# libayatana-appindicator3-1 is left), so apt cannot resolve it there. Ubuntu
# still ships the package in universe, 24.04 included. Forcing it in past the
# dependency is the kind of worse substitute this installer does not fake.
ensure_slack_deb() {
    apt_pkg_installed slack-desktop && return 0
    ensure_apt_deps
    apt_install_keyring https://packagecloud.io/slacktechnologies/slack/gpgkey \
        /etc/apt/keyrings/slack.asc --armored || return 1
    apt_write_source_line \
        "deb [arch=amd64 signed-by=/etc/apt/keyrings/slack.asc] https://packagecloud.io/slacktechnologies/slack/debian/ jessie main" \
        /etc/apt/sources.list.d/slack.list
    apt_update_once
    apt_install slack-desktop
    apt_pkg_installed slack-desktop
}

# ── Discord Canary (Debian/Ubuntu) ────────────────────────────────────────────
# No apt repo at all — Discord publishes one .deb per build and this endpoint
# 302s to the current one, which is why there is no version to pin or scrape.
# Its dependencies are all stock (no appindicator), so unlike Slack it installs
# on Debian as well as Ubuntu.
ensure_discord_canary_deb() {
    apt_pkg_installed discord-canary && return 0
    install_deb_url "https://discord.com/api/download/canary?platform=linux&format=deb"
    apt_pkg_installed discord-canary
}

# ── Bitwarden (Debian/Ubuntu) ─────────────────────────────────────────────────
# No apt repo. Bitwarden's own download link 302s to the current desktop .deb
# on GitHub — which is why this is not install_release_deb: bitwarden/clients
# releases the browser extension and the CLI from the same repo, so its
# /releases/latest is rarely the desktop app. Upstream builds amd64 only.
ensure_bitwarden_deb() {
    apt_pkg_installed bitwarden && return 0
    install_deb_url "https://bitwarden.com/download/?app=desktop&platform=linux&variant=deb"
    apt_pkg_installed bitwarden
}

# ── LocalSend (Debian/Ubuntu) ─────────────────────────────────────────────────
# A .deb per release on GitHub, no apt repo. Its arch suffixes are its own
# (x86-64, arm-64), and its dependencies take either appindicator, so unlike
# Slack it resolves on Debian as well as Ubuntu.
ensure_localsend_deb() {
    # Its .deb does not depend on the tray library the binary links against
    # (libayatana-appindicator3.so.1), so on Ubuntu it installs and cannot start.
    apt_pkg_installed localsend && apt_pkg_installed libayatana-appindicator3-1 && return 0
    local a
    case "$(deb_arch)" in
        amd64) a='x86-64' ;;
        arm64) a='arm-64' ;;
        *)     return 1 ;;
    esac
    apt_pkg_installed localsend || install_release_deb localsend/localsend "linux-${a}\.deb$"
    apt_install libayatana-appindicator3-1
    apt_pkg_installed localsend && apt_pkg_installed libayatana-appindicator3-1
}

# ── Syncthing (Debian/Ubuntu) ─────────────────────────────────────────────────
# Both archives carry it, a major version behind: Debian 12 has 1.19 (2022),
# Ubuntu 24.04 1.27, while Arch is on 2.x. A daemon that syncs over the network
# is a poor thing to run years stale, so this is Syncthing's own repo on its
# stable-v2 channel. No apt pin needed: 2.x outranks every archive version.
ensure_syncthing_deb() {
    apt_pkg_installed syncthing && return 0
    ensure_apt_deps
    apt_install_keyring https://syncthing.net/release-key.txt \
        /etc/apt/keyrings/syncthing-archive-keyring.gpg || return 1
    apt_write_source_line \
        "deb [signed-by=/etc/apt/keyrings/syncthing-archive-keyring.gpg] https://apt.syncthing.net/ syncthing stable-v2" \
        /etc/apt/sources.list.d/syncthing.list
    apt_update_once
    apt_install syncthing
    apt_pkg_installed syncthing
}

# ── Docker Engine (Debian/Ubuntu) ─────────────────────────────────────────────
# docker.io and the old standalone docker-compose ship different binaries at
# the same paths docker-ce's own packages use — apt refuses to overwrite files
# it does not own, so anything on this list has to go first (Docker's own
# documented pre-install step, not a guess).
ensure_docker_deb() {
    apt_pkg_installed docker-ce && return 0
    ensure_apt_deps

    local host="debian"
    [ "$IS_UBUNTU" -eq 1 ] && host="ubuntu"
    apt_install_keyring "https://download.docker.com/linux/${host}/gpg" \
        /etc/apt/keyrings/docker.asc --armored || return 1
    local codename; codename="$(. /etc/os-release && echo "${UBUNTU_CODENAME:-$VERSION_CODENAME}")"
    apt_write_source_line \
        "deb [arch=$(deb_arch) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/${host} ${codename} stable" \
        /etc/apt/sources.list.d/docker.list
    apt_update_once

    # The distro's Docker goes only now, with Docker's own repo in place: done
    # first, an unreachable download.docker.com (the key fetch above fails
    # and returns) left the machine with neither.
    local pkg
    for pkg in docker.io docker-doc docker-compose docker-compose-v2 docker-buildx podman-docker containerd runc; do
        # apt_get, not a bare sudo apt-get: removing containerd or docker.io is
        # exactly where debconf or needrestart opens a dialog, and where the
        # dpkg lock is still held by whatever ran before us.
        apt_pkg_installed "$pkg" && apt_get remove -y "$pkg" &>/dev/null 2>&1
    done
    apt_install docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
    apt_pkg_installed docker-ce
}

# ── Docker post-install (Arch + Debian/Ubuntu) ───────────────────────────────
# nftables-only hosts without the iptable_nat/ip6table_nat kernel modules
# loaded fail dockerd's own NAT chain setup — journalctl shows "CHAIN_ADD
# failed ... chain PREROUTING". Hit on real hardware, not hypothetical: one
# modprobe + retry is the known fix.
docker_start_daemon() {
    sudo systemctl enable --now docker &>/dev/null 2>&1
    systemctl is-active --quiet docker && return 0

    if sudo journalctl -u docker.service -n 50 --no-pager 2>/dev/null \
        | grep -qiE 'CHAIN_ADD failed|iptables.*nat table'; then
        substep "${C_YELLOW}docker.service failed — missing iptable_nat/ip6table_nat kernel modules${C_RESET}"
        sudo systemctl reset-failed docker &>/dev/null 2>&1
        sudo modprobe iptable_nat ip6table_nat &>/dev/null 2>&1
        sudo systemctl start docker &>/dev/null 2>&1
        systemctl is-active --quiet docker && return 0
    fi
    return 1
}

# Group membership, bringing the service up, and WSL — which has no systemd
# running by default, so docker.service has nothing to be enabled into.
docker_postinstall() {
    # id -un, not $USER — the same reason the zsh arm asks the kernel who we
    # are: $USER is unset under cron, `docker exec` and some non-login shells,
    # and `usermod -aG docker ""` then fails. Behind `|| true` that failure went
    # nowhere, and the line under it still claimed the user had been added, on
    # exactly the boxes the rest of this script already defends against.
    local _u; _u="$(id -un)"
    if sudo usermod -aG docker "$_u" &>/dev/null; then
        substep "${C_DIM}${_u} added to the docker group — root-equivalent access on this machine, takes effect on your next login${C_RESET}"
    else
        substep "${C_YELLOW}Could not add ${_u} to the docker group${C_RESET} ${C_DIM}— docker will need sudo until you do${C_RESET}"
    fi

    if [ -d /run/systemd/system ]; then
        if docker_start_daemon; then
            substep "${C_GREEN}docker.service is active${C_RESET}"
        else
            substep "${C_YELLOW}docker.service did not start — check: sudo systemctl status docker${C_RESET}"
        fi
    elif [ "$IS_WSL" -eq 1 ]; then
        if grep -q systemd /etc/wsl.conf 2>/dev/null; then
            substep "${C_YELLOW}systemd is configured in /etc/wsl.conf but not active yet — run 'wsl --shutdown' from Windows, then reopen this terminal${C_RESET}"
        elif [ ! -e /etc/wsl.conf ]; then
            printf '[boot]\nsystemd=true\n' | sudo tee /etc/wsl.conf >/dev/null
            substep "${C_YELLOW}Enabled systemd in /etc/wsl.conf — run 'wsl --shutdown' from Windows, reopen this terminal, then re-run to start docker${C_RESET}"
        else
            substep "${C_YELLOW}Add 'systemd=true' under [boot] in /etc/wsl.conf, then 'wsl --shutdown' and reopen${C_RESET}"
        fi
    else
        substep "${C_YELLOW}No systemd here — start dockerd through your init system${C_RESET}"
    fi
}

# ── vicinae ──────────────────────────────────────────────────────────────────
# The package ships a user unit, and `vicinae toggle` is an IPC call into it —
# so a hotkey bound to the toggle does nothing at all until it is running.
#
# Enabling is safe wherever systemd's *user* instance is reachable. Starting is
# not: the server attaches a layer-shell surface to a compositor, so on a box
# being provisioned ahead of its desktop (--gui with no session yet) it is
# enabled and left for the next login rather than started into nothing.
vicinae_postinstall() {
    # Two separate facts. /run/systemd/system is "systemd is the init here";
    # `systemctl --user` additionally needs a user manager and a session bus,
    # which an SSH login to an account without lingering does not have.
    if [ ! -d /run/systemd/system ] || ! systemctl --user show-environment &>/dev/null; then
        substep "${C_YELLOW}No systemd user session${C_RESET} ${C_DIM}— start it yourself: ${C_ACCENT}vicinae server${C_RESET}"
        return
    fi
    if ! systemctl --user enable vicinae.service &>/dev/null; then
        substep "${C_YELLOW}Could not enable vicinae.service${C_RESET} ${C_DIM}— start it with: ${C_ACCENT}vicinae server${C_RESET}"
        return
    fi
    # `enable` only hooks the unit onto graphical-session.target, and that
    # target is reached by session managers with systemd integration — Plasma
    # and GNOME start it, a bare Hyprland or sway launched from a TTY never
    # does. There the unit is enabled and still dead at every login, which the
    # "is running" line below would otherwise paper over until the next reboot.
    if [ -n "${WAYLAND_DISPLAY:-}${DISPLAY:-}" ] \
        && ! systemctl --user is-active --quiet graphical-session.target; then
        substep "${C_YELLOW}This session never reaches graphical-session.target${C_RESET} ${C_DIM}— enabled, but it will not come back by itself: add ${C_ACCENT}exec-once = vicinae server${C_RESET} ${C_DIM}to your compositor config${C_RESET}"
    fi
    # Already up as the unit: enabling was the only thing missing.
    if systemctl --user is-active --quiet vicinae.service; then
        substep "${C_GREEN}vicinae.service is running${C_RESET}"
        return
    fi
    # Up, but started some other way — a compositor's exec-once line, or by
    # hand. The unit runs `vicinae server --replace`, so starting it now would
    # kill and relaunch a live launcher mid-session to gain nothing: it is
    # enabled either way, so the next login is the managed one.
    if command -v pgrep &>/dev/null && pgrep -x vicinae-server &>/dev/null; then
        substep "${C_DIM}vicinae is already running — the unit takes over at your next login${C_RESET}"
        return
    fi
    if [ -z "${WAYLAND_DISPLAY:-}${DISPLAY:-}" ]; then
        substep "${C_DIM}vicinae.service enabled — starts with your next graphical session${C_RESET}"
        return
    fi
    # Checked against reality rather than the exit status, the way every other
    # service and installer in here is: `start` returning 0 and the unit dying
    # a second later is the failure this is here to catch.
    systemctl --user start vicinae.service &>/dev/null
    if systemctl --user is-active --quiet vicinae.service; then
        substep "${C_GREEN}vicinae.service is running${C_RESET}"
    else
        substep "${C_YELLOW}vicinae.service enabled but did not start${C_RESET} ${C_DIM}— check: ${C_ACCENT}systemctl --user status vicinae${C_RESET}"
    fi
}

# ── Fonts (everything but Arch — downloaded into ~/.local/share/fonts) ─────
FONT_DIR_DEB="$XDG_DATA/fonts/JetBrainsMono"
MAPLE_FONT_DIR_DEB="$XDG_DATA/fonts/MapleMono"
SYMBOLS_FONT_DIR_DEB="$XDG_DATA/fonts/NerdFontsSymbols"

font_dir_has_ttf() {
    [ -d "$1" ] && find "$1" -name '*.ttf' -print -quit 2>/dev/null | grep -q .
}

font_installed_deb()       { font_dir_has_ttf "$FONT_DIR_DEB"; }
maple_font_installed_deb() { font_dir_has_ttf "$MAPLE_FONT_DIR_DEB"; }
symbols_font_installed_deb() { font_dir_has_ttf "$SYMBOLS_FONT_DIR_DEB"; }

# Fetch a font zip from a GitHub release and unpack its .ttf files into <dir>.
# Just the download+unzip step — callers own ensure_apt_deps/ensure_cmd unzip/
# fc-cache, since install_fonts_parallel_deb needs those done once up front,
# not once per backgrounded call. Return status mirrors whether the fetch (and
# therefore the unzip) ran at all, so install_font_zip only fc-caches on a real
# change.
font_fetch_unzip() {
    local url="$1" dir="$2"
    local tmp; tmp=$(mktemp -d -p "$RUN_TMPDIR" font_XXXXXX)
    local rc=1
    if curl -fsSL "$url" -o "$tmp/font.zip" 2>/dev/null; then
        mkdir -p "$dir"
        unzip -oq "$tmp/font.zip" -d "$dir" '*.ttf' &>/dev/null 2>&1
        rc=0
    fi
    rm -rf "$tmp"
    return "$rc"
}

# Fetch a font zip from a GitHub release into ~/.local/share/fonts/<dir>.
# fontconfig is not guaranteed on a minimal/server image — without fc-cache the
# fonts land on disk but nothing can see them, so make sure it is there first.
install_font_zip() {
    local url="$1" dir="$2"
    ensure_fetch_deps
    ensure_cmd unzip
    command -v fc-cache &>/dev/null || sys_install fontconfig
    font_fetch_unzip "$url" "$dir" && fc-cache -f "$dir" &>/dev/null 2>&1
}

ensure_nerd_font_deb() {
    font_installed_deb && return 0
    install_font_zip "https://github.com/ryanoasis/nerd-fonts/releases/latest/download/JetBrainsMono.zip" \
                     "$FONT_DIR_DEB"
    font_installed_deb
}

ensure_maple_font_deb() {
    maple_font_installed_deb && return 0
    install_font_zip "https://github.com/subframe7536/maple-font/releases/latest/download/MapleMono-TTF.zip" \
                     "$MAPLE_FONT_DIR_DEB"
    maple_font_installed_deb
}

ensure_symbols_font_deb() {
    symbols_font_installed_deb && return 0
    install_font_zip "https://github.com/ryanoasis/nerd-fonts/releases/latest/download/NerdFontsSymbolsOnly.zip" \
                     "$SYMBOLS_FONT_DIR_DEB"
    symbols_font_installed_deb
}

# Download and unpack both fonts in parallel, everywhere but Arch
install_fonts_parallel_deb() {
    ensure_fetch_deps
    ensure_cmd unzip
    command -v fc-cache &>/dev/null || sys_install fontconfig
    FONT_PIDS=()

    if ! font_installed_deb; then
        (
            font_fetch_unzip "https://github.com/ryanoasis/nerd-fonts/releases/latest/download/JetBrainsMono.zip" \
                             "$FONT_DIR_DEB"
        ) &
        FONT_PIDS+=("$!")
    fi

    if ! maple_font_installed_deb; then
        (
            font_fetch_unzip "https://github.com/subframe7536/maple-font/releases/latest/download/MapleMono-TTF.zip" \
                             "$MAPLE_FONT_DIR_DEB"
        ) &
        FONT_PIDS+=("$!")
    fi

    for pid in "${FONT_PIDS[@]}"; do
        wait "$pid" 2>/dev/null || true
    done
    FONT_PIDS=()
}

font_installed() {
    if [[ "$DISTRO" == "arch" ]]; then
        pkg_installed "$FONT_PKG"
    else
        font_installed_deb
    fi
}

install_font() {
    if [[ "$DISTRO" == "arch" ]]; then
        arch_install "$FONT_PKG"
    else
        ensure_nerd_font_deb
    fi
}

# wezterm renders its tab bar and the powerline glyphs in a config with this
# font and nothing else — so it is installed silently alongside it rather than
# offered as a choice. Not in FONT_PKG/MAPLE_FONT_PKG territory: those two go
# in on every run that installs a config, this one only follows one app.
SYMBOLS_FONT_PKG="ttf-nerd-fonts-symbols-mono"

install_symbols_font() {
    if [[ "$DISTRO" == "arch" ]]; then
        pkg_installed "$SYMBOLS_FONT_PKG" && return 0
        substep "Installing Nerd Font symbols..."
        arch_install "$SYMBOLS_FONT_PKG"
    else
        symbols_font_installed_deb && return 0
        substep "Installing Nerd Font symbols..."
        ensure_symbols_font_deb
    fi
}

maple_font_installed() {
    if [[ "$DISTRO" == "arch" ]]; then
        pkg_installed "$MAPLE_FONT_PKG"
    else
        maple_font_installed_deb
    fi
}

install_maple_font() {
    if [[ "$DISTRO" == "arch" ]]; then
        # AUR-only on Arch — pacman cannot resolve it
        arch_install "$MAPLE_FONT_PKG"
    else
        ensure_maple_font_deb
    fi
}

# ── bat/fd binary-name shims (Debian/Ubuntu ship batcat/fdfind) ──────────────
#   ensure_bin_shim <wanted-name> <debian-binary-name>
ensure_bin_shim() {
    local wanted="$1" actual="$2"
    command -v "$wanted" &>/dev/null && return 0
    command -v "$actual" &>/dev/null || return 1
    mkdir -p "$HOME/.local/bin"
    ln -sf "$(command -v "$actual")" "$HOME/.local/bin/$wanted"
}

ensure_bat_shim() { ensure_bin_shim bat batcat; }
ensure_fd_shim()  { ensure_bin_shim fd fdfind; }

# ── Fallback: hand an interactive bash session over to zsh ───────────────────
# Some machines keep starting bash after login even though /etc/passwd has been
# updated and reads back correctly — SSH sessions on cloud images are the usual
# offender. A guarded hook in .bashrc makes the switch happen regardless of why
# the passwd entry is being ignored. Idempotent, and only written once zsh has
# been confirmed to actually run.
same_shell() {
    # /bin/zsh and /usr/bin/zsh are one file on Debian/Ubuntu, where /bin is a
    # symlink to usr/bin — comparing the strings would report a shell that was
    # set correctly as still unchanged.
    [ -n "$1" ] && [ -n "$2" ] || return 1
    [ "$(readlink -f "$1" 2>/dev/null || printf '%s' "$1")" = \
      "$(readlink -f "$2" 2>/dev/null || printf '%s' "$2")" ]
}

# Login shell from the passwd database. getent is glibc's; the nixos/nix
# container has no getent and no /usr/bin, so read /etc/passwd directly.
login_shell_of() {              # login_shell_of <user>
    local name shell
    if command -v getent >/dev/null 2>&1; then
        getent passwd "$1" 2>/dev/null | cut -d: -f7
        return 0
    fi
    [ -r /etc/passwd ] || return 0
    while IFS=: read -r name _ _ _ _ _ shell _; do
        if [ "$name" = "$1" ]; then
            printf '%s\n' "$shell"
            return 0
        fi
    done < /etc/passwd
    return 0
}

# ── The pristine ~/.bashrc ───────────────────────────────────────────────────
# Written once, ever. Neither name contains "dotfiles": these live in $HOME,
# and private mode exists to remove exactly that kind of trace.
PRISTINE_BASHRC="$HOME/.bashrc.orig"
PRISTINE_ABSENT="$HOME/.bashrc.none"

# True when <path> is a stow symlink into the checkout — ours, put there by an
# earlier run. Two different rules hang off it:
#   * never write *through* one: that edits the repo itself, dirtying the
#     working tree and shipping the edit to everyone who clones it
#   * removing one is safe and is the whole idempotent re-stow — while removing
#     any *other* symlink destroys something only the user has
# A dangling link still counts as ours if it resolves under the checkout, since
# stow is about to recreate it. One that resolves nowhere at all (its parent
# directory is gone too) fails the readlink and is treated as foreign, which is
# the safe way round.
is_repo_link() {
    local p="$1" t d
    [ -L "$p" ] || return 1
    t="$(readlink -f "$p" 2>/dev/null)" || return 1
    d="$(readlink -f "$DOTFILES_DIR" 2>/dev/null || printf '%s' "$DOTFILES_DIR")"
    [ -n "$t" ] && [ -n "$d" ] && [[ "$t" == "$d"/* ]]
}

# Keep a copy of ~/.bashrc as it was before this installer ever touched it.
#
# Deliberately not gated on $BACKUP_MODE. Delete mode is a statement about the
# user's old *configs*; it is not permission to destroy the only copy of a file
# this script is about to edit, and which --restore-bash needs to put back.
snapshot_bashrc() {
    local rc="$HOME/.bashrc"
    # Write-once. A second run must never overwrite the pristine copy with one
    # that already carries our hook.
    [ -e "$PRISTINE_BASHRC" ] && return 0
    [ -e "$PRISTINE_ABSENT" ] && return 0

    # If ~/.bashrc is a stow symlink into the checkout, the file behind it is
    # the repo's, not the user's. Copying that would record the repo's own rc
    # as "the original" — permanently, because of the write-once rule above.
    # -e follows the link, so none of the tests below would notice.
    is_repo_link "$rc" && return 0

    if [ ! -e "$rc" ]; then
        # Record the absence, so a restore knows to remove what we created
        # rather than leave a file the machine never had.
        printf '%s\n' "there was no ~/.bashrc before the dotfiles installer ran" \
            > "$PRISTINE_ABSENT" 2>/dev/null || return 1
        return 0
    fi

    # A .bashrc that already carries the hook is not an original — that is
    # every machine an earlier version of this installer has run on, including
    # the author's. Snapshot it hook-free or the write-once guarantee preserves
    # the wrong thing permanently.
    #
    # bashrc_hook_range is tri-state and this has to branch on all three. A
    # binary if sends status 2 — a BEGIN marker whose END was hand-deleted —
    # down the plain-copy path, which preserves the broken block *as the
    # original*, forever. --restore-bash would then faithfully put a file back
    # that still execs zsh and report success.
    bashrc_hook_range "$rc" >/dev/null 2>&1
    case "$?" in
        0) bashrc_hook_strip_to "$rc" "$PRISTINE_BASHRC" || return 1 ;;
        1) cp -p "$rc" "$PRISTINE_BASHRC" 2>/dev/null || return 1 ;;
        *) # Malformed. Refuse rather than record something we cannot vouch for;
           # the caller reports it and nothing is written, so a later run can
           # still take a good snapshot once the file is repaired.
           return 1 ;;
    esac
    return 0
}

# The tag is stable across versions and is what detection and removal match on,
# so a block written by any past version is still found. v1 said
# "dotfiles: <tag>"; the optional group below still catches it — and dropping
# that word from v2 takes the repo's name back out of $HOME/.bashrc, which
# private mode never scrubbed.
HOOK_TAG='hand interactive bash to zsh'
HOOK_BEGIN="# >>> ${HOOK_TAG} (v2) >>>"
HOOK_END="# <<< ${HOOK_TAG} (v2) <<<"
HOOK_BEGIN_RE="^# >>> (dotfiles: )?${HOOK_TAG}"
HOOK_END_RE="^# <<< (dotfiles: )?${HOOK_TAG}"

# Prints "<first> <last>" for the hook block in a file.
#   0 found · 1 not present · 2 a begin with no matching end
bashrc_hook_range() {
    local f="$1" b e
    [ -f "$f" ] || return 1
    b="$(grep -nE "$HOOK_BEGIN_RE" "$f" 2>/dev/null | head -1 | cut -d: -f1)"
    [ -n "$b" ] || return 1
    e="$(awk -v s="$b" 'NR>=s' "$f" 2>/dev/null | grep -nE "$HOOK_END_RE" | head -1 | cut -d: -f1)"
    # Hand-edited past recognition. Refuse rather than let an open-ended range
    # delete everything from the marker to the end of the file.
    [ -n "$e" ] || return 2
    printf '%s %s' "$b" "$(( b + e - 1 ))"
}

# Copy src to dst with the hook block removed. dst may be src.
bashrc_hook_strip_to() {
    local src="$1" dst="$2" range b e tmp
    is_repo_link "$dst" && return 2
    range="$(bashrc_hook_range "$src")" || {
        [ "$?" = 2 ] && return 2
        # Nothing to strip — still produce dst.
        [ "$src" = "$dst" ] || cp -p "$src" "$dst" 2>/dev/null || return 1
        return 0
    }
    b="${range% *}"; e="${range#* }"
    tmp="$(mktemp -p "$RUN_TMPDIR" bashrc_XXXXXX)" || return 1
    awk -v b="$b" -v e="$e" 'NR<b || NR>e' "$src" > "$tmp" 2>/dev/null || return 1
    # cat rather than mv, so an existing dst keeps its inode and permissions.
    cat "$tmp" > "$dst" 2>/dev/null || { rm -f "$tmp"; return 1; }
    rm -f "$tmp"
    return 0
}

# 0 when <rc>, with our hook taken out, is not the pristine copy any more:
# lines the user added after the first run. Only reads; the temp file is ours.
bashrc_changed_since_pristine() {
    local rc="$1" tmp r
    tmp="$(mktemp -p "$RUN_TMPDIR" bashrc_cmp_XXXXXX)" || return 1
    bashrc_hook_strip_to "$rc" "$tmp" 2>/dev/null || cp "$rc" "$tmp" 2>/dev/null
    cmp -s "$tmp" "$PRISTINE_BASHRC"; r=$?
    rm -f "$tmp"
    [ "$r" -ne 0 ]
}

# The block itself, as a single source of truth for writing and previewing.
bashrc_hook_block() {
    cat <<EOF
$HOOK_BEGIN
# Interactive bash only. \`ssh host cmd\`, scp, rsync and sftp all source this
# file with no 'i' in \$- — one exec here breaks every one of them. That is
# what the old \`[ -t 1 ]\` test failed to catch, since stdout is not a tty
# there either.
case \$- in
    *i*) ;;
      *) return ;;
esac
# Escape hatch, for when you want bash and mean it (0, false and no are off):
#     DOTFILES_NO_ZSH=1 bash
# To undo permanently: delete this block, or run
#     bash ~/dotfiles/install.sh --restore-bash
# \`bash -ic 'cmd'\` is interactive too, and an exec here would drop cmd.
case "\${ZSH_VERSION:-}\${BASH_EXECUTION_STRING:-}:\${DOTFILES_NO_ZSH:-}" in
:|:0|:[Ff][Aa][Ll][Ss][Ee]|:[Nn][Oo])
    _zsh_bin=\$(command -v zsh 2>/dev/null)
    # Verified, not assumed. A zsh that is on PATH but cannot actually start
    # would otherwise end every new session instantly — on a machine you may
    # only be able to reach through one.
    if [ -n "\$_zsh_bin" ] && [ -x "\$_zsh_bin" ] && "\$_zsh_bin" -c exit >/dev/null 2>&1; then
        unset _zsh_bin
        exec zsh -l
    fi
    unset _zsh_bin
    ;;
esac
$HOOK_END
EOF
}

# Selecting the bash config is an explicit request for a working bash, so the
# hand-off hook — which exists only as a fallback for a passwd change being
# ignored — has no business firing out of it. The login shell still becomes
# zsh; that is the zsh package's job and is unaffected.
#
# Two layers, both needed. This one is the decision; ensure_zsh_autoexec's own
# repo-symlink check is the safety net, and catches the case where bash was
# stowed by an earlier run and only zsh is selected now. Ordering cannot fix
# either, because the numeric fallback menu installs in the order typed.
zsh_hook_wanted() {
    printf '%s\n' "${SELECTED[@]}" | grep -qx bash && return 1
    return 0
}

# Why the hook was or was not written, so the caller can say something true.
_HOOK_STATE=""

ensure_zsh_autoexec() {
    local rc="$HOME/.bashrc"
    _HOOK_STATE=""
    command -v zsh &>/dev/null && zsh -c 'exit 0' &>/dev/null || return 1

    # Never write through a stow symlink into the checkout.
    if is_repo_link "$rc"; then
        _HOOK_STATE="skipped-repo-link"
        return 1
    fi

    # Nor through the user's own: that edits a file in their repo. (Restore
    # still strips through one, for a hook an earlier version wrote.)
    if [ -L "$rc" ]; then
        _HOOK_STATE="skipped-user-link"
        return 1
    fi

    snapshot_bashrc || return 1

    # A block that differs from what is generated now (v1, v2 or an older
    # body) is replaced rather than stacked or kept.
    local range
    range="$(bashrc_hook_range "$rc" 2>/dev/null)"
    case "$?" in
        0)  if [ "$(sed -n "${range% *},${range#* }p" "$rc")" = "$(bashrc_hook_block)" ]; then
                _HOOK_STATE="present"
                return 0
            fi
            bashrc_hook_strip_to "$rc" "$rc" || { _HOOK_STATE="malformed"; return 1; }
            _HOOK_STATE="migrated" ;;
        2)  _HOOK_STATE="malformed"
            return 1 ;;
    esac

    # A migrated block left its separating blank line behind; don't add another.
    { [ "$_HOOK_STATE" = migrated ] || printf '\n'; bashrc_hook_block; } >> "$rc" || return 1
    [ "$_HOOK_STATE" = "migrated" ] || _HOOK_STATE="added"
    return 0
}

# ── Private: remove the repo, and any sign of who owns it ────────────────────
# Two kinds of target. Repo scaffolding is deleted outright — it has no value
# once the configs are stowed. Live configs are scrubbed instead: they have to
# keep working, they just must not carry a name, an address or a URL.
#
# tests/, .editorconfig and .shellcheckrc are on the list because stripping the
# git metadata alone left the *shape* of a checkout behind: a directory holding
# tests/run.sh and a shellcheck config is a clone whatever .git says, and the
# line printed above the prompt promises no sign that ~/dotfiles came from a
# repo. Nothing under tests/ is read at runtime, so a re-run is unaffected.
# doctor.sh deliberately stays: it carries no name, handle or URL, it is
# read-only, and it is the thing to run when the install misbehaves later — it
# already reports git metadata as "stripped (private mode)".
PRIVATE_DELETE=(menu_temp tests .git .github .gitignore .gitattributes
                .editorconfig .shellcheckrc
                README.md CLAUDE.md AGENTS.md LICENSE linux.sh
                .claude .codex .cursor)

# file → what is taken out of it
PRIVATE_SCRUB_FILES=(git/.gitconfig fastfetch/config.jsonc install.sh)
PRIVATE_SCRUB_WHAT=("any user.name and user.email"
                    "author byline (name, GitHub handle, contact address)"
                    "hosted bootstrap domain in comments")

private_preview() {
    local d="$DOTFILES_DIR" item i present=()
    for item in "${PRIVATE_DELETE[@]}"; do
        { [ -e "$d/$item" ] || [ -L "$d/$item" ]; } && present+=("$item")
    done
    if [ "${#present[@]}" -gt 0 ]; then
        echo -e "${C_MAIN}${C_BOLD} ${G_MID}    ${C_RED}delete${C_RESET} ${C_DIM}${present[*]}${C_RESET}"
    else
        echo -e "${C_MAIN}${C_BOLD} ${G_MID}    ${C_DIM}delete  nothing left to remove${C_RESET}"
    fi
    for i in "${!PRIVATE_SCRUB_FILES[@]}"; do
        [ -f "$d/${PRIVATE_SCRUB_FILES[$i]}" ] || continue
        printf "${C_MAIN}${C_BOLD} ${G_MID}    ${C_YELLOW}scrub${C_RESET}  ${C_DIM}%-24s %s${C_RESET}\n" \
            "${PRIVATE_SCRUB_FILES[$i]}" "${PRIVATE_SCRUB_WHAT[$i]}"
    done
}

# Take the identifying lines out of a config without breaking it
private_scrub() {
    local d="$DOTFILES_DIR" done_any=0

    # Remembered before it is removed, so the folder can be checked for leftovers
    # at the end — nothing about the identity is hardcoded here.
    local ident=()
    if [ -f "$d/git/.gitconfig" ]; then
        mapfile -t ident < <(sed -nE 's/^[[:space:]]*(name|email)[[:space:]]*=[[:space:]]*//p' \
            "$d/git/.gitconfig" 2>/dev/null)

        if command -v git &>/dev/null; then
            git config --file "$d/git/.gitconfig" --unset user.name  2>/dev/null
            git config --file "$d/git/.gitconfig" --unset user.email 2>/dev/null
        fi
        # Verified, not assumed: git may be missing, and a wrapper or shim can
        # exit 0 having done nothing. What matters is that the lines are gone.
        if grep -qE '^[[:space:]]*(name|email)[[:space:]]*=' "$d/git/.gitconfig" 2>/dev/null; then
            sed -i -E '/^[[:space:]]*(name|email)[[:space:]]*=/d' "$d/git/.gitconfig" 2>/dev/null
        fi
        done_any=1
    fi

    # The whole leading comment block of the fastfetch config is the byline.
    # Matched structurally rather than by name — hardcoding the name here would
    # just move the leak into this script.
    if [ -f "$d/fastfetch/config.jsonc" ]; then
        local tmp_ff="${RUN_TMPDIR}/ff.jsonc"
        if awk 'BEGIN{head=1}
                head && (/^[[:space:]]*\/\// || /^[[:space:]]*$/) {next}
                {head=0} {print}' "$d/fastfetch/config.jsonc" > "$tmp_ff" 2>/dev/null \
           && [ -s "$tmp_ff" ]; then
            cat "$tmp_ff" > "$d/fastfetch/config.jsonc"
        fi
        rm -f "$tmp_ff"
        done_any=1
    fi

    # Any hosted bootstrap URL mentioned in this script's own comments. Done
    # last: sed -i replaces the file by rename, so the running shell keeps
    # reading the original inode and cannot be corrupted mid-run.
    if [ -f "$d/install.sh" ]; then
        sed -i -E 's#(https?://)?[A-Za-z0-9._-]+/linux\.sh#the hosted bootstrap script#g' \
            "$d/install.sh" 2>/dev/null
        done_any=1
    fi

    # A privacy feature that cannot say whether it worked is not worth much.
    # Search the folder for the identity that was there a moment ago.
    local leak=() v
    for v in "${ident[@]}"; do
        [ -n "$v" ] || continue
        grep -rqiF -- "$v" "$d" 2>/dev/null && leak+=("$v")
    done
    if [ "${#leak[@]}" -gt 0 ]; then
        substep "${C_YELLOW}Still present in ${d}: ${leak[*]}${C_RESET}"
        substep "${C_DIM}Remove those by hand — everything else was scrubbed${C_RESET}"
        # Finding the user's name still in the tree and then returning success
        # is the wrong outcome for a privacy feature: the caller would print
        # "Scrubbed: name, address and URLs" directly underneath it.
        PRIVATE_LEAKED=("${leak[@]}")
        return 2
    fi
    PRIVATE_LEAKED=()

    return $(( 1 - done_any ))
}

# ── Strip every trace that ~/dotfiles came from a git repo ───────────────────
# The stowed configs are symlinks *into* ~/dotfiles, so the directory itself has
# to stay — what goes is anything identifying it as a clone: git metadata (the
# remote URL, the full commit history, the author name and email), the repo
# documentation, and linux.sh, which carries the GitHub URL. install.sh and the
# config folders are kept, so the checkout still works and can be re-run.
strip_repo_traces() {
    local d="$DOTFILES_DIR"
    # Refuse to touch anything that is not recognisably the dotfiles checkout
    [ -n "$d" ] && [ -d "$d" ] && [ -f "$d/install.sh" ] || return 1
    [ "$d" != "/" ] && [ "$d" != "$HOME" ] || return 1

    local removed=() item
    STRIP_SURVIVED=()
    PRIVATE_LEAKED=()
    for item in "${PRIVATE_DELETE[@]}"; do
        { [ -e "$d/$item" ] || [ -L "$d/$item" ]; } || continue
        rm -rf "${d:?}/${item:?}" 2>/dev/null
        if [ -e "$d/$item" ] || [ -L "$d/$item" ]; then
            # A clone made under a different uid, or a directory left without
            # write permission, cannot be unlinked through — but can be after
            # a chmod. Worth one retry before giving up on it.
            chmod -R u+rwX "${d:?}/${item:?}" 2>/dev/null || true
            rm -rf "${d:?}/${item:?}" 2>/dev/null
        fi
        # Verified, not assumed. This used to record success from rm's exit
        # status and then print "No git metadata left" regardless — the one
        # sentence in the whole run that had to be true.
        if [ -e "$d/$item" ] || [ -L "$d/$item" ]; then
            STRIP_SURVIVED+=("$item")
        else
            removed+=("$item")
        fi
    done

    if [ "${#removed[@]}" -gt 0 ]; then
        substep "Removed: ${C_DIM}${removed[*]}${C_RESET}"
    elif [ "${#STRIP_SURVIVED[@]}" -eq 0 ]; then
        substep "${C_DIM}Nothing left to remove${C_RESET}"
    fi

    private_scrub; local _scrub=$?
    case "$_scrub" in
        0) substep "Scrubbed: ${C_DIM}name, address and URLs from the remaining configs${C_RESET}" ;;
        2) STRIP_SURVIVED+=("identity still in: ${PRIVATE_LEAKED[*]}") ;;
    esac
    [ "${#STRIP_SURVIVED[@]}" -eq 0 ] || return 2
    return 0
}

# ── Stow package directly into ~/.config/<name>/ (flat repo structure) ────────
stow_config() {
    local name="$1"
    # Both branches below reach an rm -rf on $target. Every caller passes a
    # literal today, but a future one passing an empty name would aim that at
    # ~/.config itself — cheap to make impossible, expensive to discover.
    [ -n "$name" ] || return 1
    local target="$XDG_CONFIG/$name"
    local bak="${target}.bak"
    local oldbak="${target}.old.bak"

    if is_repo_link "$target"; then
        # Dir-level symlink from an old wrong stow — ours, and the stow below
        # puts it back.
        rm "$target"

    elif [ -L "$target" ]; then
        # Not ours: the user pointed ~/.config/<name> somewhere themselves.
        # `rm` here was the same silent, backup-less delete backup_file had.
        # Decided before the -d branch, because -d follows the link and would
        # judge it by contents that are not what gets moved — the link is.
        # backup_file already rotates, backs up or deletes-and-says-so, and its
        # wording is this branch's wording.
        backup_file "$target"

    elif [ -d "$target" ]; then
        # The plan's own test, not a copy of it: a hand-written find here still
        # counted the app's runtime files (micro's plug/) as the user's, so a
        # re-run backed the directory up — or, in delete mode, rm -rf'd it.
        if dir_target_conflicts "$target"; then
            if [[ "$BACKUP_MODE" == "delete" ]]; then
                rm -rf "$target"
                # The path, not the bare name: "Deleted btop" in the middle of
                # the dep-tool installs reads like the tool was removed.
                substep "Deleted ${C_ACCENT}${XDG_SHOWN}/${name}${C_RESET}"
            else
                rotate_bak "$bak" "$oldbak" "$name"
                mv "$target" "$bak"
                substep "Backed up ${C_ACCENT}${XDG_SHOWN}/${name}${C_RESET} → ${C_DIM}${name}.bak${C_RESET}"
                BACKED_UP+=("${XDG_SHOWN}/${name}.bak")
            fi
        fi
        # Only symlinks / empty dir: nothing to do — stow_to -D cleans ours
    fi

    # Explicitly create the target dir before stowing.
    # Needed when: (a) it never existed, (b) it was just moved to .bak above.
    mkdir -p "$target"
    stow_to "$target" "$name"
}

# ── Claude Code statusLine wiring ────────────────────────────────────────────
# The command Claude Code gets pointed at. `@latest` is what keeps the
# statusline current with nothing to update; the second link is what stops it
# going blank, because Claude Code blanks the line for any command that exits
# non-zero or prints nothing — and `bunx …@latest` does exactly that when the
# registry cannot be reached. Plain `bunx ccstatusline` resolves from bun's
# cache instead, so an offline machine still renders.
CCSTATUSLINE_CMD='bunx -y ccstatusline@latest 2>/dev/null || bunx -y ccstatusline'

# Point Claude Code at ccstatusline by merging one key into its settings.json.
#
# That file is Claude Code's, not this repo's: it carries the signed-in account,
# the plugin registry and the permission rules. It is the second file the
# installer edits rather than stows (after ~/.bashrc), and every rule below is
# here because a corrupted settings.json is a Claude Code that will not start:
#   * only statusLine is written — every other key is preserved exactly
#   * a statusLine already pointing at something else is left alone and said so;
#     silently replacing someone's own script is not this installer's call
#   * JSON that does not parse is not touched at all, only reported
#   * the result is parsed back before it replaces anything, and moved into
#     place with mv, so an interrupt cannot leave a truncated settings.json
#   * BACKUP_MODE=delete never reaches it — delete mode drops what this repo
#     installed, and this file was here first
wire_claude_statusline() {
    local f="$HOME/.claude/settings.json" orig="$HOME/.claude/settings.json.orig"

    # A symlink here is the user's own — nothing in this repo stows into
    # ~/.claude — usually into a dotfiles checkout of theirs. The mv below
    # replaced the link with a plain file, which quietly forked their settings
    # from the copy they actually keep. Write through it instead; .orig stays
    # beside the link, where doctor.sh looks, not inside their checkout.
    if [ -L "$f" ]; then
        f="$(readlink -f "$f")"
        [ -n "$f" ] || { substep "${C_YELLOW}~/.claude/settings.json is a symlink to nowhere${C_RESET} ${C_DIM}— left untouched${C_RESET}"; return 1; }
    fi

    # python3 -I: no cwd or PYTHON* on the import path, or a json.py in whatever
    # directory this was started from would run in place of the stdlib's.
    # No hand-rolled JSON editing. sed-ing someone's settings.json is how the
    # file ends up unparseable, which is the one outcome worth avoiding here.
    if ! command -v python3 &>/dev/null; then
        substep "${C_YELLOW}python3 not found${C_RESET} ${C_DIM}— set${C_RESET} ${C_ACCENT}statusLine.command${C_RESET} ${C_DIM}to${C_RESET} ${C_ACCENT}${CCSTATUSLINE_CMD}${C_RESET} ${C_DIM}by hand${C_RESET}"
        return 1
    fi

    mkdir -p "$HOME/.claude" 2>/dev/null || return 1

    # Deliberately NOT $RUN_TMPDIR: that lives in /tmp, which is a different
    # filesystem (often tmpfs), and mv across filesystems is copy-then-unlink —
    # interruptible halfway, which is exactly the truncated settings.json this
    # whole function exists to avoid. Same directory as the target makes the mv
    # a rename, which is atomic. The target's directory, not ~/.claude, for
    # the same reason when the file is reached through a symlink.
    local tmp; tmp=$(mktemp -p "${f%/*}" .settings.json.new_XXXXXX) || return 1
    # Not `local` — _cleanup reads this global to remove the file if we are
    # interrupted before it is consumed below. Cleared once it no longer needs
    # rescuing, further down.
    _CC_STATUSLINE_TMP="$tmp"

    # stdout carries advisory notes, the exit status carries the outcome.
    local out rc
    out=$(CC_SETTINGS="$f" CC_CMD="$CCSTATUSLINE_CMD" CC_TMP="$tmp" \
          CC_MANAGED="${CC_MANAGED_SETTINGS:-/etc/claude-code/managed-settings.json}" \
          python3 -I - <<'PY'
import json, os, sys
from collections import OrderedDict

path, cmd, tmp = os.environ["CC_SETTINGS"], os.environ["CC_CMD"], os.environ["CC_TMP"]


def load(p):
    """Parsed dict, or None if it is missing or not a JSON object."""
    try:
        with open(p, encoding="utf-8") as fh:
            d = json.load(fh, object_pairs_hook=OrderedDict)
    except Exception:
        return None
    return d if isinstance(d, dict) else None


# ~/.claude/settings.json is the *lowest* precedence scope Claude Code reads:
# managed, command line, project-local and project settings all beat it. A
# statusLine written underneath one that already exists higher up is a no-op
# that looks like success, so report it rather than claim the wiring worked.
# Only the managed file is knowable from here — project scopes depend on which
# directory Claude Code is started in.
managed = os.environ.get("CC_MANAGED", "")
if managed:
    m = load(managed)
    if m is not None and m.get("statusLine"):
        print("shadowed")

if os.path.exists(path):
    data = load(path)
    if data is None:
        sys.exit(3)                       # unparseable — do not touch it
else:
    data = OrderedDict()

existing = data.get("statusLine")
if isinstance(existing, dict):
    cur = existing.get("command", "")
    # Already in there and already right: nothing to merge, leave the file
    # alone entirely rather than rewrite it to identical content.
    if cur == cmd and existing.get("type") == "command":
        sys.exit(4)                       # not 1: an uncaught exception exits 1
    if "ccstatusline" not in cur:
        sys.exit(2)                       # somebody else's statusline — leave it
    line = existing                       # ours, but an older command: update
else:
    line = OrderedDict()
    data["statusLine"] = line

line["type"] = "command"
line["command"] = cmd
# setdefault, not assignment: if these were tuned by hand they stay tuned.
line.setdefault("padding", 0)
line.setdefault("refreshInterval", 10)    # seconds; the documented minimum is 1

with open(tmp, "w", encoding="utf-8") as fh:
    json.dump(data, fh, indent=2, ensure_ascii=False)
    fh.write("\n")

# Read it back before it is allowed to replace anything.
with open(tmp, encoding="utf-8") as fh:
    json.load(fh)
sys.exit(0)
PY
)
    rc=$?

    # Nothing below is a failure of the run — a statusLine we deliberately left
    # alone is a correct outcome. It is only not a *wiring*, and the caller
    # closes its box with a different word for each. 0 = ours is in place.
    local wired=1
    case "$rc" in
      0)
        # Keep one copy of whatever was there before the first edit. Write-once,
        # so re-running never overwrites the pristine copy with an edited one —
        # the same rule the .bashrc snapshot follows.
        [ -e "$f" ] && [ ! -e "$orig" ] && cp -p "$f" "$orig" 2>/dev/null
        # mktemp made it 0600; keep the mode the user's file had.
        [ -e "$f" ] && chmod --reference="$f" "$tmp" 2>/dev/null
        if mv "$tmp" "$f"; then
            substep "Claude Code statusline ${C_GREEN}wired up${C_RESET}"
            wired=0
        else
            rm -f "$tmp"
            substep "${C_YELLOW}Could not write ~/.claude/settings.json${C_RESET}"
        fi
        ;;
      4) rm -f "$tmp"; wired=0; substep "${C_DIM}Claude Code statusline already wired up${C_RESET}" ;;
      2) rm -f "$tmp"
         substep "${C_YELLOW}Left your existing statusLine alone${C_RESET} ${C_DIM}— it does not point at ccstatusline${C_RESET}" ;;
      3) rm -f "$tmp"
         substep "${C_YELLOW}~/.claude/settings.json is not valid JSON${C_RESET} ${C_DIM}— left untouched${C_RESET}" ;;
      *) rm -f "$tmp"
         substep "${C_YELLOW}Could not update ~/.claude/settings.json${C_RESET} ${C_DIM}— left untouched${C_RESET}" ;;
    esac

    # Said after the outcome, not instead of it: the merge itself succeeded,
    # it just will not be the statusLine that wins.
    if [[ "$out" == *shadowed* ]]; then
        substep "${C_YELLOW}A managed statusLine overrides it${C_RESET} ${C_DIM}— user settings are the lowest precedence scope${C_RESET}"
    fi
    # $tmp is gone (moved or rm'd) by every case arm above — nothing left for
    # _cleanup to rescue.
    _CC_STATUSLINE_TMP=""
    return "$wired"
}

# ── Rotate an existing .bak to .old.bak, announced ───────────────────────────
# Shared by backup_file and stow_config: before either overwrites a .bak with a
# fresh one, whatever is already there has to move to .old.bak first (dropping
# any .old.bak already there) — and stow_config used to do this silently while
# backup_file announced it, so the same rotation read as unannounced or not in
# the plan depending only on which caller happened to run it.
#   rotate_bak <bak> <oldbak> <name>
rotate_bak() {
    local bak="$1" oldbak="$2" name="$3"
    # -L as well as -e, or a .bak that is itself a backed-up broken symlink is
    # invisible here and mv overwrites it without rotating.
    if [ -e "$bak" ] || [ -L "$bak" ]; then
        { [ -e "$oldbak" ] || [ -L "$oldbak" ]; } && rm -rf "$oldbak"
        mv "$bak" "$oldbak"
        substep "Rotated ${C_DIM}${name}.bak → ${name}.old.bak${C_RESET}"
    fi
}

# ── Backup a single file or dir (for home/ and scripts/ → ~) ─────────────────
backup_file() {
    local target="$1"
    # Same reasoning as stow_config: delete mode rm -rf's this path.
    [ -n "$target" ] || return 1
    local bak="${target}.bak"
    local oldbak="${target}.old.bak"
    local name; name="$(basename "$target")"
    local shown; home_shown shown "$target"

    # Only *our* symlink is disposable — stow puts it straight back. This used
    # to be a bare `[ -L ]`, which quietly rm'd any symlink at all, in backup
    # mode too: someone keeping ~/.zshrc pointed at a sync folder lost the link
    # with no .bak and not one word said. A foreign link is the user's file as
    # far as this function is concerned, so it takes the same path as a real
    # one. Broken ones included — an unresolvable target is usually a drive
    # that is not mounted right now, and the link is the only record of where
    # they wanted it.
    if is_repo_link "$target"; then
        rm "$target"
    elif [ -e "$target" ] || [ -L "$target" ]; then
        if [[ "$BACKUP_MODE" == "delete" ]]; then
            rm -rf "$target"
            substep "Deleted ${C_ACCENT}${shown}${C_RESET}"
        else
            rotate_bak "$bak" "$oldbak" "$name"
            mv "$target" "$bak"
            substep "Backed up ${C_ACCENT}${shown}${C_RESET} → ${C_DIM}${name}.bak${C_RESET}"
            BACKED_UP+=("${shown}.bak")
        fi
    fi
}

# ── Stow to an arbitrary target dir ──────────────────────────────────────────
# Usage: stow_to <target-dir> <package-name>
stow_to() {
    local target_dir="$1"
    local name="$2"
    mkdir -p "$target_dir"
    # Un-stow first so re-runs are idempotent
    stow --target "$target_dir" --dir "$DOTFILES_DIR" -D "$name" &>/dev/null 2>&1 || true
    local out shown line
    if ! out="$(stow --target "$target_dir" --dir "$DOTFILES_DIR" "$name" 2>&1)"; then
        home_shown shown "$target_dir"
        error "Stow failed for ${C_ACCENT}${name}${C_RESET} — check for conflicts in ${shown}/"
        # stow names the file in the way; "check for conflicts" alone sent
        # people looking through the whole directory for it.
        while IFS= read -r line; do
            [ -n "$line" ] && substep "${C_DIM}${line}${C_RESET}"
        done < <(printf '%s\n' "$out" | grep -v '^All operations aborted' | sed -n '1,4p')
        return 1
    fi
    return 0
}

# ── Stow to ~ (zsh, etc.) ────────────────────────────────────────────────────
stow_home() {
    stow_to "$HOME" "$1"
}

# ── App + package mapping ─────────────────────────────────────────────────────
declare -A PKG_MAP
PKG_MAP[fastfetch]="fastfetch"
PKG_MAP[ghostty]="ghostty"
PKG_MAP[kitty]="kitty"
PKG_MAP[zsh]="zsh"
PKG_MAP[bash]="bash"
PKG_MAP[protonvpn]="proton-vpn-cli"
PKG_MAP[starship]="starship"
PKG_MAP[rofi]="rofi"
PKG_MAP[ulauncher]="ulauncher"
PKG_MAP[git]="git"
PKG_MAP[micro]="micro"
# Not a package on either distro: the statusline runs as `bunx …@latest`, so
# bun is the whole dependency. Named here because show_plan reads PKG_MAP for
# every config before it reaches the per-config case.
PKG_MAP[ccstatusline]="bun"
# AUR-only on Arch, a GitHub-release .deb on Debian/Ubuntu — and the two name
# the package differently, which every pkg_installed check here goes through.
PKG_MAP[fresh]="fresh-editor-bin"
[[ "$DISTRO" == "debian" || "$DISTRO" == "fedora" ]] && PKG_MAP[fresh]="fresh-editor"
# Same name on all four: Arch extra, Debian/Ubuntu, Fedora and nixpkgs.
PKG_MAP[mpv]="mpv"
PKG_MAP[fontconfig]="fontconfig"
# Not installed by us. The name is only so the menu probe is non-empty; the
# plan and the install loop never ask the package manager for it.
PKG_MAP[grub]="grub"

# nixpkgs attribute per entry, configs, tools and apps alike — the three
# sections never share a key. Only where the attribute is not the Arch name.
declare -A NIX_PKG=(
    [fresh]=fresh-editor [pay-respects]=pay-respects [gh]=gh [delta]=delta
    [zed]=zed-editor
)
[[ "$DISTRO" == "nix" ]] && for _k in "${!PKG_MAP[@]}"; do
    [ -n "${NIX_PKG[$_k]:-}" ] && PKG_MAP[$_k]="${NIX_PKG[$_k]}"
done
unset _k

# Fedora install-method overrides, DEB_INSTALLER's shape: absent means dnf.
# starship is in no Fedora repo; the release-binary helper the apt side uses
# is distro-neutral (upstream_bin into /usr/local/bin).
declare -A RPM_INSTALLER=(
    [starship]=ensure_starship_deb [fresh]=ensure_fresh_fedora
    [protonvpn]=ensure_protonvpn_cli_fedora
)

# Debian/Ubuntu install-method overrides, same shape as DEP_PKG_DEB/APP_TYPE_DEB:
# an entry only where a plain `apt install` will not do. Absent means apt.
declare -A DEB_INSTALLER
DEB_INSTALLER[ghostty]="ensure_ghostty_deb"
DEB_INSTALLER[kitty]="ensure_kitty_deb"
DEB_INSTALLER[fastfetch]="ensure_fastfetch_deb"
DEB_INSTALLER[fresh]="ensure_fresh_deb"
DEB_INSTALLER[protonvpn]="ensure_protonvpn_cli_deb"
DEB_INSTALLER[starship]="ensure_starship_deb"
DEB_INSTALLER[ulauncher]="ensure_ulauncher_deb"
DEB_INSTALLER[micro]="ensure_micro_deb"

# What the plan adds to an installed entry the run will still bring up to date.
deb_latest_note() {             # deb_latest_note <key>
    [[ "$DISTRO" == "debian" ]] && [ -n "${DEB_LATEST[$1]:-}" ] && printf ' — updated if upstream has a newer release'
    return 0
}

# The Debian/Ubuntu entries that track upstream's latest release (by the user's
# choice: the archive's are years behind on Debian 12 and Ubuntu 24.04). Their
# installers are also run when the entry is already there, and upgrade it only
# when upstream has moved on. Configs and dep tools; neovim is an app type.
declare -A DEB_LATEST=(
    [fastfetch]=ensure_fastfetch_deb [starship]=ensure_starship_deb [micro]=ensure_micro_deb
    [bat]=ensure_bat_deb [eza]=ensure_eza_deb [fd]=ensure_fd_deb [fzf]=ensure_fzf_deb
    [zoxide]=ensure_zoxide_deb [lazygit]=ensure_lazygit_deb [btop]=ensure_btop_deb
    [gh]=ensure_gh_deb [ripgrep]=ensure_ripgrep_deb [delta]=ensure_delta_deb
    [jq]=ensure_jq_deb [atuin]=ensure_atuin_deb
)

# Prints the last few lines of whichever package-manager error is populated —
# apt's or pacman's, whichever this run actually hit — so a failed install
# says more than its own name. Silent when neither is set, which covers every
# failure that never reached apt/pacman at all (a curl download, a stow
# conflict, ...).
install_error_tail() {
    local err="" label=""
    if [ -n "${APT_LAST_ERROR:-}" ]; then
        err="$APT_LAST_ERROR"; label="apt"
    elif [ -n "${PACMAN_LAST_ERROR:-}" ]; then
        err="$PACMAN_LAST_ERROR"; label="pacman"
    elif [ -n "${DNF_LAST_ERROR:-}" ]; then
        err="$DNF_LAST_ERROR"; label="dnf"
    elif [ -n "${NIX_LAST_ERROR:-}" ]; then
        err="$NIX_LAST_ERROR"; label="nix"
    fi
    [ -n "$err" ] || return 0
    # install_deb_url's own one-line reasons (no apt ran, or it was refused)
    # are not apt's words.
    case "$err" in "installer: "*) label="installer"; err="${err#installer: }" ;; esac
    substep "${C_DIM}${label} said:${C_RESET}"
    printf '%s\n' "$err" | tail -5 | while IFS= read -r _el; do
        substep "${C_DIM}${_el}${C_RESET}"
    done
}

# Each attempt starts with none: only the package-manager helpers reset their
# own, so a release download (upstream_bin, install_release_bin) that failed
# after an apt batch had failed was reported with apt's words about another
# package entirely.
clear_install_errors() {
    APT_LAST_ERROR=""; PACMAN_LAST_ERROR=""; DNF_LAST_ERROR=""; NIX_LAST_ERROR=""
}

# The install-or-fail preamble every config arm opened with — six near-identical
# copies of it, which is how the wording drifted apart between them. Returns
# non-zero on failure; the `continue` stays at the call site because it has to
# continue the config loop, not this function.
#   ensure_cfg_pkg <cfg> <pkg>   # pkg already resolved by PKG_MAP, per distro
ensure_cfg_pkg() {
    local cfg="$1" pkg="$2"
    # Pre-action check: was this installed before this run, per the snapshot
    # prepare_install_snapshot took — not a fresh pacman -Q/dpkg-query per config.
    if pkg_installed_snapshot "$pkg"; then
        substep "${C_ACCENT}${pkg}${C_RESET} already installed"
        if [[ "$DISTRO" == "debian" ]] && [ -n "${DEB_LATEST[$cfg]:-}" ]; then
            "${DEB_LATEST[$cfg]}" || substep "${C_YELLOW}Could not update ${cfg} — keeping the installed version${C_RESET}"
        fi
        return 0
    fi
    substep "Installing ${C_ACCENT}${pkg}${C_RESET}..."
    clear_install_errors
    case "$DISTRO" in
        # arch_install tries the official repos before the AUR — keep it that way
        arch)   arch_install "$pkg" && return 0 ;;
        # The ensure_* functions take no arguments and ignore this one; it is
        # here for the package-manager default, which is the whole point of
        # the maps being sparse.
        debian) "${DEB_INSTALLER[$cfg]:-apt_install}" "$pkg" && return 0 ;;
        fedora) "${RPM_INSTALLER[$cfg]:-dnf_install}" "$pkg" && return 0 ;;
        nix)    nix_install "$pkg" && return 0 ;;
    esac
    error "Failed to install ${C_ACCENT}${pkg}${C_RESET} — skipping ${cfg}"
    install_error_tail
    return 1
}

FONT_PKG="ttf-jetbrains-mono-nerd"
MAPLE_FONT_PKG="maplemono-ttf"   # family "Maple Mono" — the name kitty.conf asks for

# Wallpapers are only for terminal emulators, not all font-using configs
NEEDS_WALLPAPER=(ghostty kitty)
needs_wallpaper() {
    local cfg="$1" n
    for n in "${NEEDS_WALLPAPER[@]}"; do [[ "$cfg" == "$n" ]] && return 0; done
    return 1
}

# ── GRUB theme ───────────────────────────────────────────────────────────────
# All of it lives in grub/grub-theme.sh, which runs on its own as well; its
# header says what it changes and why. install.sh asks it the questions below
# and draws its --porcelain rows ("<kind>\t<head>\t<rest>") in the plan's
# colours. $DISTRO and $IS_HEADLESS are handed over so it never works them out
# differently, and nothing here reads or writes a GRUB file itself.
# Offered only when GRUB is installed and set up (`present`): this does not
# install a bootloader, and NixOS builds grub.cfg from configuration.nix.
GRUB_SCRIPT="$DOTFILES_DIR/grub/grub-theme.sh"

grub_cmd() {
    [ -f "$GRUB_SCRIPT" ] || return 1
    GRUB_THEME_DISTRO="$DISTRO" GRUB_THEME_HEADLESS="$IS_HEADLESS" bash "$GRUB_SCRIPT" "$@"
}

grub_present()    { grub_cmd present; }
grub_theme_file() { grub_cmd target; }

grub_row_fmt() {                # grub_row_fmt <kind> <head> [rest]
    local c="$C_DIM"
    case "$1" in
        add)               c="$C_GREEN" ;;
        change|remove|warn) c="$C_YELLOW" ;;
        error)             c="$C_RED" ;;
    esac
    printf '%s' "${c}$2${C_RESET}${3:+ ${C_DIM}$3${C_RESET}}"
}

# The plan's rows for the grub entry, appended to the named array.
grub_plan_rows() {              # grub_plan_rows <array>
    local -n _gp="$1"
    local k h r
    while IFS=$'\t' read -r k h r; do
        [ -n "$k" ] && _gp+=("$(grub_row_fmt "$k" "$h" "$r")")
    done < <(grub_cmd plan --porcelain)
}

# install / uninstall, rows printed as they come: a sudo prompt or a slow
# grub-mkconfig is never hidden behind a buffered block. The script's exit
# status arrives as a last "rc" row, read like the rest — no early break.
grub_run() {                    # grub_run <install|uninstall>
    local k h r rc=1
    while IFS=$'\t' read -r k h r; do
        case "$k" in
            "")  ;;
            rc)  rc="$h" ;;
            *)   substep "$(grub_row_fmt "$k" "$h" "$r")" ;;
        esac
    done < <(grub_cmd "$1" --porcelain; printf 'rc\t%s\n' "$?")
    return "$rc"
}
install_grub_theme() { grub_run install; }
remove_grub_theme()  { grub_run uninstall; }
grub_uninstall_row() { grub_cmd uninstall-row; }

# ── Configs ──────────────────────────────────────────────────────────────────
# Declared here, beside the dep tools and the apps, rather than down in step 3:
# --list prints all three and must not have to reach past the privilege prompt
# and the package installs to find one of them. Nothing here needs either —
# only $DISTRO, $IS_HEADLESS and strip_items, all settled near the top.
CONFIGS=(fastfetch ghostty kitty bash zsh protonvpn starship rofi ulauncher git micro fresh ccstatusline mpv fontconfig grub)
# Arch ships rofi 2.0 (Wayland support merged upstream); Debian/Ubuntu are
# still on the 1.7.x X11-only build, so rofi stays Arch-only. Stripped, never
# re-declared as a second literal list: a hand-maintained Debian copy silently
# drops every config added after it was written (micro and fresh both were).
[[ "$DISTRO" == "debian" ]] && strip_items CONFIGS rofi
# Ghostty needs GTK4 4.14+, and the ghostty-ubuntu installer (the only
# non-snap path) builds for a fixed set of base releases: Ubuntu 24.04, 26.04
# and 26.10 and what is built on them, Debian trixie and forky. It refuses the
# rest outright, so those are not offered: Debian before trixie (bookworm has
# GTK 4.8), Ubuntu before 24.04 and the interim releases it has dropped. By the
# base release's codename, so Mint, Pop, elementary and LMDE (whose own
# VERSION_CODENAME, faye, slipped past the Debian list) count as what they are
# built on. A list of what is refused, so a new release is offered.
if [[ "$DISTRO" == "debian" ]]; then
    if [ "$IS_UBUNTU" -eq 1 ]; then
        _gh_cn="$(. /etc/os-release 2>/dev/null && printf '%s' "${UBUNTU_CODENAME:-${VERSION_CODENAME:-}}")"
        case "$_gh_cn" in
            questing|plucky|oracular|mantic|lunar|kinetic|jammy|impish|hirsute|groovy|focal|bionic|xenial)
                strip_items CONFIGS ghostty ;;
        esac
    else
        _gh_cn="$(. /etc/os-release 2>/dev/null && printf '%s' "${DEBIAN_CODENAME:-${VERSION_CODENAME:-}}")"
        case "$_gh_cn" in
            bookworm|bullseye|buster|stretch) strip_items CONFIGS ghostty ;;
        esac
    fi
    unset _gh_cn
fi
# Fedora: no ghostty package (COPR only, which is not an official source).
# rofi stays: Fedora ships 2.0, the Wayland-capable release the config is
# written for. proton-vpn-cli 1.x (what pvpn.zsh drives) is in Proton's own
# fedora-N-stable repo from 43 up; 42's repo stops at 0.1.x, and the RHEL
# family has no such repo, so both stay without the row.
[[ "$DISTRO" == "fedora" ]] && strip_items CONFIGS ghostty
if [[ "$DISTRO" == "fedora" ]] && ! { [[ "$OS_ID" == fedora && "$FEDORA_VERSION" =~ ^[0-9]+$ && "$FEDORA_VERSION" -ge 43 ]]; }; then
    strip_items CONFIGS protonvpn
fi
# NixOS: proton-vpn-cli is not in nixpkgs. Everything else is.
[[ "$DISTRO" == "nix" ]] && strip_items CONFIGS protonvpn
# Not a GUI entry: a headless machine with GRUB still gets the theme. A machine
# without GRUB does not see the row at all, and the package is never installed.
grub_present || strip_items CONFIGS grub
[ "$IS_HEADLESS" -eq 1 ] && strip_items CONFIGS "${GUI_CONFIGS[@]}"

# ── Optional dep tools ───────────────────────────────────────────────────────
declare -A DEP_PKG
DEP_PKG[bat]="bat"
DEP_PKG[eza]="eza"
DEP_PKG[fd]="fd"
DEP_PKG[zoxide]="zoxide"
DEP_PKG[pay-respects]="pay-respects-bin"
DEP_PKG[lazygit]="lazygit"
DEP_PKG[btop]="btop"
DEP_PKG[tree]="tree"
# Arch calls it github-cli; the binary is gh either way.
DEP_PKG[gh]="github-cli"
DEP_PKG[ripgrep]="ripgrep"
# Arch calls it git-delta; the binary is delta.
DEP_PKG[delta]="git-delta"
DEP_PKG[tmux]="tmux"
# zsh/.zshrc is the only thing that uses fzf now — the menu stopped shelling out
# to it — so it is a tool like the rest rather than something every run installs.
DEP_PKG[fzf]="fzf"
DEP_PKG[jq]="jq"
DEP_PKG[yazi]="yazi"
DEP_PKG[atuin]="atuin"
DEP_PKG[lazydocker]="lazydocker"
# ncdu over dust: the same package name in Arch extra, Debian 12 and 13 and
# Ubuntu 24.04, so a plain install everywhere. dust is in neither Debian 12
# nor Ubuntu 24.04 and would need a GitHub .deb on both.
DEP_PKG[ncdu]="ncdu"
DEPS_LIST=(bat eza fd fzf zoxide pay-respects lazygit btop tree gh ripgrep delta tmux jq yazi atuin lazydocker ncdu)

# What zsh/.zshrc actually calls, and so what ticking zsh pulls in: the
# cat/ls/lg/fuck aliases, z, y, and fzf's key bindings. It used to be every
# tool, which made sense while every tool was one of those — btop, gh, jq,
# lazydocker and the rest are fine picks on their own, but nothing in the rc
# file reaches for them. atuin is left out on purpose: .zshrc wires it up when
# it is there, but it takes ctrl-r and starts with an empty history, which is
# a choice to make rather than a side effect of picking a shell. Both
# consumers skip names DEPS_LIST does not have, which a Debian or headless
# strip can make true.
ZSH_TOOLS=(bat eza fd zoxide pay-respects lazygit fzf yazi)

# Debian/Ubuntu apt package-name overrides (only where it differs from Arch)
declare -A DEP_PKG_DEB
DEP_PKG_DEB[fd]="fd"
# The AUR package is the -bin one; the .deb upstream publishes is plain.
DEP_PKG_DEB[pay-respects]="pay-respects"
DEP_PKG_DEB[gh]="gh"
DEP_PKG_DEB[delta]="git-delta"

# Fedora package-name overrides, the same sparse shape. fd-find ships the
# binary as plain fd there, unlike Debian.
declare -A DEP_PKG_FEDORA
DEP_PKG_FEDORA[fd]="fd-find"
DEP_PKG_FEDORA[pay-respects]="pay-respects"
DEP_PKG_FEDORA[gh]="gh"
DEP_PKG_FEDORA[delta]="git-delta"
# In no Fedora repo: the same distro-neutral release helpers the apt side uses,
# or upstream's .rpm. Anything not here is a dnf install.
declare -A DEP_INSTALLER_FEDORA=(
    [lazygit]=ensure_lazygit_deb [lazydocker]=ensure_lazydocker_deb
    [pay-respects]=ensure_pay_respects_fedora
)
# yazi: no Fedora package, and upstream ships a .zip rather than an .rpm.
[[ "$DISTRO" == "fedora" ]] && strip_items DEPS_LIST yazi

# Deps that also have a config to stow into ~/.config
DEP_HAS_CONFIG=(bat btop tmux lazygit eza)

# Apps that carry a config in this repo, the same idea one array up. alacritty
# and wezterm are terminals the menu offers and then leaves unthemed, which in
# a repo whose whole point is one Catppuccin Mocha everywhere is a gap you only
# notice after installing one. They stay in APPS_LIST rather than moving to
# CONFIGS the way ghostty and kitty live there: a key cannot be in two sections
# (the menu's item table is flat, and tui_tick_key stops at the first match),
# and moving them would silently break --apps=alacritty for anyone scripting
# it. Both read ~/.config/<name>/, which is what stow_config already does.
APP_HAS_CONFIG=(alacritty wezterm neovim)

# The key is the directory name for every side config but one: the app is
# `neovim` and Neovim reads ~/.config/nvim, so its repo folder is nvim/. This
# map and side_config_dir are the only place that knows — stow_config, the
# plan, --backups, --uninstall, --list --porcelain and through it doctor.sh all
# ask here, rather than six places each special-casing neovim.
declare -A SIDE_CONFIG_DIR=([neovim]=nvim)
side_config_dir() { printf '%s' "${SIDE_CONFIG_DIR[$1]:-$1}"; }

# Is <name> one of the two "also carries a config" lists, and is that config
# actually in this checkout? Private mode never removes a config folder, but a
# partial clone could.
has_side_config() {             # has_side_config <name>
    local n
    for n in "${DEP_HAS_CONFIG[@]}" "${APP_HAS_CONFIG[@]}"; do
        [ "$n" = "$1" ] && [ -d "$DOTFILES_DIR/${SIDE_CONFIG_DIR[$1]:-$1}" ] && return 0
    done
    return 1
}

dep_pkg_name() {
    local dep="$1"
    case "$DISTRO" in
        arch)   echo "${DEP_PKG[$dep]}" ;;
        debian) echo "${DEP_PKG_DEB[$dep]:-${DEP_PKG[$dep]}}" ;;
        fedora) echo "${DEP_PKG_FEDORA[$dep]:-${DEP_PKG[$dep]}}" ;;
        nix)    echo "${NIX_PKG[$dep]:-${DEP_PKG[$dep]}}" ;;
    esac
}

# ── Applications ──────────────────────────────────────────────────────────────
APPS_LIST=(brave-beta brave-stable vscode vscode-insiders neovim zed alacritty wezterm antigravity-ide claude-code antigravity antigravity-cli codex-cli cursor-cli opencode kimi-code muse hermes devin grok-cli mistral-cli ori pi-cli deepseek-harness orca emdash t3code ollama postman-cli postman notion-cli bun uv vicinae notion obsidian chatgpt claude-desktop slack discord-canary bitwarden keepassxc localsend wispr-flow syncthing vlc obs-studio photocraft zoom flatpak docker tailscale)
if [[ "$DISTRO" == "debian" ]]; then
    # Notion (no official Linux build), Obsidian (only a vendor .deb/AppImage on
    # apt, no repo), the Antigravity desktop/IDE (upstream packaging still a
    # moving target on apt), Vicinae (AUR only — upstream ships a tarball and a
    # Nix flake, no apt repo), Zoom (a vendor .deb behind a download page, no
    # apt repo — the same shape as Obsidian), DeepSeek Harness (AUR only —
    # upstream ships source, no apt repo), Orca (AUR only, stably-orca-bin —
    # no apt repo either), Emdash (AUR only, emdash-bin) and T3 Code (AUR only,
    # t3code-bin) are Arch-only for now. ChatGPT is the same shape:
    # OpenAI's own installer bootstraps a signed pacman repo directly — it
    # shells out to pacman/pacman-key/pacman-conf itself — with no apt/deb path.
    # Slack is neither: it has a working apt repo, just not one every apt
    # distro can resolve — see the strip below and ensure_slack_deb.
    # Strip, never a second literal list — see the CONFIGS note above.
    strip_items APPS_LIST notion obsidian antigravity-ide antigravity vicinae zoom deepseek-harness orca emdash t3code chatgpt photocraft postman
    # Slack splits the two: Ubuntu still has libappindicator3-1 in universe and
    # takes Slack's own apt repo, Debian dropped the library and cannot resolve
    # the package at all. The only entry that is Ubuntu-only rather than
    # apt-wide — see ensure_slack_deb.
    [ "$IS_UBUNTU" -eq 1 ] || strip_items APPS_LIST slack
fi
if [[ "$DISTRO" == "fedora" || "$DISTRO" == "nix" ]]; then
    # The apt side's Arch-only set first — none of them has an official RPM
    # repo or a nixpkgs package worth calling official either.
    strip_items APPS_LIST notion obsidian antigravity-ide antigravity vicinae zoom deepseek-harness orca emdash t3code chatgpt photocraft postman
    # Vendors with an apt repo or .deb and no RPM repo (Claude Desktop, Slack,
    # Discord Canary, Bitwarden, LocalSend), and WezTerm, which is COPR-only
    # on Fedora. NixOS has community packages for some, but not official ones.
    strip_items APPS_LIST claude-desktop slack discord-canary bitwarden localsend
    [[ "$DISTRO" == "fedora" ]] && strip_items APPS_LIST wezterm
fi
if [[ "$DISTRO" == "nix" ]]; then
    # Brave Origin and VS Code ship no Nix build of their own (nixpkgs' are
    # repackaged, VS Code's unfree); Docker, Flatpak and Tailscale are NixOS
    # modules that belong in configuration.nix, not a user profile, and
    # Ollama's script installs into /usr/local with a systemd unit NixOS
    # will not run.
    strip_items APPS_LIST brave-beta brave-stable vscode vscode-insiders docker flatpak tailscale ollama
    # Vendor curl installers drop glibc-linked binaries into ~/.local/bin.
    # Without nix-ld those cannot start on NixOS, and they are not nixpkgs
    # packages — strip them rather than faking a worse path. bun and uv stay:
    # APP_TYPE_NIX routes them to nixpkgs.
    strip_items APPS_LIST claude-code antigravity-cli codex-cli cursor-cli \
        opencode kimi-code muse hermes devin grok-cli mistral-cli ori pi-cli postman-cli notion-cli zed
    # An AppImage, which NixOS starts only with programs.appimage turned on in
    # configuration.nix.
    strip_items APPS_LIST wispr-flow
fi
# No display server → drop everything that needs one, keeping the CLI tools
[ "$IS_HEADLESS" -eq 1 ] && strip_items APPS_LIST "${GUI_APPS[@]}"

declare -A APP_LABEL APP_TYPE APP_PKG APP_BIN

APP_LABEL[brave-beta]="Brave Origin Beta"
APP_LABEL[brave-stable]="Brave Origin Stable"
APP_LABEL[vscode]="Visual Studio Code"
APP_LABEL[vscode-insiders]="VS Code Insiders"
APP_LABEL[neovim]="Neovim"
APP_LABEL[alacritty]="Alacritty"
APP_LABEL[wezterm]="WezTerm"
APP_LABEL[antigravity-ide]="Antigravity IDE"
APP_LABEL[claude-code]="Claude Code CLI"
APP_LABEL[antigravity]="Antigravity 2.0"
APP_LABEL[antigravity-cli]="Antigravity CLI"
APP_LABEL[codex-cli]="Codex CLI"
APP_LABEL[cursor-cli]="Cursor CLI"
APP_LABEL[opencode]="Opencode CLI"
APP_LABEL[kimi-code]="Kimi Code CLI"
APP_LABEL[muse]="Muse Code"
APP_LABEL[hermes]="Hermes Agent"
APP_LABEL[devin]="Devin CLI"
APP_LABEL[grok-cli]="Grok CLI"
APP_LABEL[mistral-cli]="Mistral CLI"
APP_LABEL[ori]="ORI Harness"
APP_LABEL[pi-cli]="Pi CLI"
APP_LABEL[deepseek-harness]="Deepseek Harness"
APP_LABEL[orca]="Orca"
APP_LABEL[emdash]="Emdash"
APP_LABEL[t3code]="T3 Code"
APP_LABEL[photocraft]="PhotoCraft"
APP_LABEL[postman-cli]="Postman CLI"
APP_LABEL[postman]="Postman GUI"
APP_LABEL[notion-cli]="Notion CLI"
APP_LABEL[bun]="Bun"
APP_LABEL[vicinae]="Vicinae"
APP_LABEL[notion]="Notion"
APP_LABEL[obsidian]="Obsidian"
APP_LABEL[chatgpt]="ChatGPT"
APP_LABEL[slack]="Slack"
APP_LABEL[discord-canary]="Discord Canary"
APP_LABEL[claude-desktop]="Claude Desktop"
APP_LABEL[vlc]="VLC"
APP_LABEL[obs-studio]="OBS Studio"
APP_LABEL[zoom]="Zoom"
APP_LABEL[flatpak]="Flatpak"
APP_LABEL[docker]="Docker + Compose"
APP_LABEL[tailscale]="Tailscale"
APP_LABEL[zed]="Zed"
APP_LABEL[ollama]="Ollama"
APP_LABEL[uv]="uv"
APP_LABEL[bitwarden]="Bitwarden"
APP_LABEL[keepassxc]="KeePassXC"
APP_LABEL[localsend]="LocalSend"
APP_LABEL[wispr-flow]="Wispr Flow"
APP_LABEL[syncthing]="Syncthing"

# paru and pacman both resolve through arch_install — repo first, AUR second —
# so the distinction is only about which one is expected to hit. No -Sy for
# Brave: the AUR is queried live, and a refresh without -u is a partial upgrade.
APP_TYPE[brave-beta]="paru"
APP_TYPE[brave-stable]="paru"
APP_TYPE[vscode]="paru"
APP_TYPE[vscode-insiders]="paru"
# same name in the official repos and on apt, so no *_DEB override — apt is the
# Debian/Ubuntu default in app_type_resolved
APP_TYPE[neovim]="pacman"
APP_TYPE[alacritty]="pacman"
# AUR-only: extra/wezterm is pinned to the 20240203 stable release
APP_TYPE[wezterm]="paru"
APP_TYPE[antigravity-ide]="paru"
APP_TYPE[claude-code]="curl"
APP_TYPE[antigravity]="paru"
# `agy install`, which the installer runs at the end, appends its own PATH
# block to ~/.zshrc and ~/.bashrc with no opt-out flag — and since both are
# stow symlinks by then, that lands on the tracked copy in this repo with a
# hardcoded /home/<user> path in it. It has happened once already. Check
# `git diff` on zsh/.zshrc and bash/.bashrc after running this app.
APP_TYPE[antigravity-cli]="curl"
APP_TYPE[codex-cli]="curl"
APP_TYPE[cursor-cli]="curl"
APP_TYPE[opencode]="curl"
APP_TYPE[kimi-code]="curl"
APP_TYPE[muse]="curl"
APP_TYPE[hermes]="curl"
APP_TYPE[devin]="curl"
APP_TYPE[grok-cli]="curl"
APP_TYPE[mistral-cli]="curl"
APP_TYPE[ori]="curl"
APP_TYPE[pi-cli]="curl"
APP_TYPE[tailscale]="curl"
# AUR-only, like vicinae/zoom — arch_install misses it in the repos and falls
# through to the helper
APP_TYPE[deepseek-harness]="paru"
APP_TYPE[orca]="paru"
APP_TYPE[emdash]="paru"
APP_TYPE[t3code]="paru"
APP_TYPE[photocraft]="paru"
APP_TYPE[postman-cli]="curl"
APP_TYPE[notion-cli]="curl"
APP_TYPE[postman]="paru"
APP_TYPE[bun]="curl"
APP_TYPE[vicinae]="paru"
APP_TYPE[notion]="paru"
APP_TYPE[obsidian]="pacman"
# Its own signed pacman repo, bootstrapped by OpenAI's installer script — not
# AUR, not a plain repo package, so it gets a dedicated dispatch value like
# brave/vscode/claude-desktop do on the Debian side (see ensure_chatgpt_arch).
APP_TYPE[chatgpt]="chatgpt"
# AUR-only — slack-desktop repackages the same vendor .deb that Slack's own
# apt repo serves on the Ubuntu side
APP_TYPE[slack]="paru"
# Canary is AUR-only — only the stable "discord" is in the official repos
APP_TYPE[discord-canary]="paru"
# The AUR's claude-desktop repackages the .deb from Anthropic's own apt repo
# (checksums pinned); Debian/Ubuntu take that repo directly.
APP_TYPE[claude-desktop]="paru"
APP_TYPE[vlc]="pacman"
APP_TYPE[obs-studio]="pacman"
# AUR-only, like vicinae — no zoom in the official repos
APP_TYPE[zoom]="paru"
APP_TYPE[flatpak]="pacman"
APP_TYPE[docker]="pacman"
# All five in extra. uv and zed are curl apps on Debian/Ubuntu instead, where
# no archive has them — see APP_TYPE_DEB.
APP_TYPE[zed]="pacman"
APP_TYPE[uv]="pacman"
APP_TYPE[bitwarden]="paru"
APP_TYPE[keepassxc]="pacman"
APP_TYPE[syncthing]="pacman"
# AUR-only; -bin is the prebuilt one, where plain `localsend` builds Flutter
# from source.
APP_TYPE[localsend]="paru"
# The vendor script on every distro: the AUR's wispr-flow-* are community
# repackagings, which it warns about as competing builds.
APP_TYPE[wispr-flow]="curl"
# The vendor script on Arch too, like tailscale. extra/ollama is the CPU build
# (-cuda/-rocm/-vulkan are separate packages to choose between); the script
# detects the GPU, fetches the matching runtime, creates the ollama user and
# enables ollama.service — one path, the same service, on every distro.
APP_TYPE[ollama]="curl"

APP_PKG[brave-beta]="brave-origin-beta-bin"
APP_PKG[brave-stable]="brave-origin-bin"
APP_PKG[vscode]="visual-studio-code-bin"
APP_PKG[vscode-insiders]="visual-studio-code-insiders-bin"
APP_PKG[neovim]="neovim"
APP_PKG[alacritty]="alacritty"
APP_PKG[wezterm]="wezterm-git"
APP_PKG[antigravity-ide]="antigravity-ide"
APP_PKG[antigravity]="antigravity"
APP_PKG[deepseek-harness]="deepseek-harness-bin"
APP_PKG[orca]="stably-orca-bin"
APP_PKG[emdash]="emdash-bin"
APP_PKG[t3code]="t3code-bin"
APP_PKG[photocraft]="photocraft-bin"
APP_PKG[postman]="postman-bin"
APP_PKG[vicinae]="vicinae-bin"
APP_PKG[notion]="notion-app-electron"
APP_PKG[obsidian]="obsidian"
APP_PKG[chatgpt]="chatgpt-bin"
APP_PKG[slack]="slack-desktop"
APP_PKG[discord-canary]="discord-canary"
APP_PKG[claude-desktop]="claude-desktop"
APP_PKG[vlc]="vlc"
# v4l2loopback-dkms (virtual camera) and qt6-wayland (Wayland rendering) are
# pulled in as a post-install step, same shape as docker's compose/buildx:
# app_pkg_name carries one name, and this is the anchor for the installed check.
APP_PKG[obs-studio]="obs-studio"
APP_PKG[zoom]="zoom"
APP_PKG[flatpak]="flatpak"
# docker-compose and docker-buildx are pulled in as a post-install step (see
# the "docker" branch after the install loop) — pacman needs all three in one
# transaction to resolve shared deps cleanly, and app_pkg_name only carries one
# name, so this is the anchor package used for the before/after installed check.
APP_PKG[docker]="docker"
APP_PKG[zed]="zed"
APP_PKG[uv]="uv"
# bitwarden-bin, not extra/bitwarden: the repo package sat flagged out of date at
# 2026.3.1 for months while Bitwarden shipped 2026.9.1 (the user's choice).
APP_PKG[bitwarden]="bitwarden-bin"
APP_PKG[keepassxc]="keepassxc"
APP_PKG[localsend]="localsend-bin"
APP_PKG[syncthing]="syncthing"

# Installer bin dirs, exported before running them: opencode, codex and kimi
# all append a PATH block to ~/.zshrc, which is a stow symlink into this repo —
# they would silently edit the tracked dotfile. Seeing their dir already on
# PATH (plus the opt-out flags below) makes them leave it alone.
CURL_APP_PATH="$HOME/.local/bin:$HOME/.opencode/bin:$HOME/.kimi-code/bin:$HOME/.bun/bin:$HOME/.grok/bin"

declare -A APP_CURL_ARGS APP_CURL_ENV
APP_CURL_ARGS[opencode]="--no-modify-path"
APP_CURL_ENV[kimi-code]="KIMI_NO_MODIFY_PATH=1"
APP_CURL_ENV[muse]="MUSE_NO_MODIFY_PATH=1"
# Hermes ends with an interactive setup wizard that reads /dev/tty — which our
# run has, so without this it stops mid-install to ask for API keys. Skipped;
# `hermes setup` runs it later. Its PATH block is the bun case: it only writes
# to ~/.zshrc when ~/.local/bin is missing from PATH, and CURL_APP_PATH has it.
APP_CURL_ARGS[hermes]="--skip-setup"
# bun has no opt-out flag. Two separate writes to ~/.zshrc have to be stopped:
# the PATH block (skipped once it sees its bin dir on PATH, hence CURL_APP_PATH
# above) and the completions line, written by `bun completions` — which picks
# the rc file off $SHELL and does nothing at all for a shell it cannot handle.
APP_CURL_ENV[bun]="SHELL=/bin/sh"
# Grok is the same trick for a blunter installer: it appends its PATH and
# completions block to the rc file $SHELL names, unconditionally — no flag,
# no "already on PATH" check, and it resolves the symlink first so the write
# lands on the tracked zsh/.zshrc in this repo. A $SHELL it has no block for
# is the only way out. ~/.grok/bin in CURL_APP_PATH above stops the other
# half: without it, grok and `agent` get symlinked into ~/.local/bin too.
APP_CURL_ENV[grok-cli]="SHELL=/bin/sh"
# Mistral ships a wrapper, so the rc-file writer is one level down: it
# installs uv when uv is missing, and uv's installer shotguns a PATH line
# into .profile, .bashrc, .bash_profile, .bash_login, .zshrc and .zshenv —
# ~/.zshrc among them, the stow symlink into this repo. UV_NO_MODIFY_PATH=1
# is its documented opt-out and reaches it by inheritance. ~/.local/bin in
# CURL_APP_PATH above is a second guard, but only for the default install
# dir — UV_INSTALL_DIR or XDG_BIN_HOME moves it out from under that.
APP_CURL_ENV[mistral-cli]="UV_NO_MODIFY_PATH=1"
# The same installer, asked for directly: uv on Debian/Ubuntu, where no archive
# carries it. Zed's and Ollama's need nothing here — Zed's only prints the PATH
# line it would want, and Ollama's installs into /usr/local as root.
APP_CURL_ENV[uv]="UV_NO_MODIFY_PATH=1"
# Codex's ends with "Start Codex now? [y/N]", read from /dev/tty — </dev/null
# does not reach it, so every run stopped there (every CI distro hung on it).
# CODEX_NON_INTERACTIVE is its documented "skip prompts".
APP_CURL_ENV[codex-cli]="CODEX_NON_INTERACTIVE=1"
# Antigravity's script hands over to `agy install`, which appends a PATH line to
# .bashrc, .zshrc and .profile unconditionally — through our links, into this
# repo — and the script passes it no arguments, so its --skip-path is out of
# reach. A throwaway HOME catches those writes; --dir keeps the binary in the
# real ~/.local/bin. shortcut: split on whitespace like every entry here, so a
# $HOME with a space in it breaks this one.
APP_CURL_ENV[antigravity-cli]="HOME=$RUN_TMPDIR/agy-home"
APP_CURL_ARGS[antigravity-cli]="--dir $HOME/.local/bin"
# Postman's only writes when its bin dir is off PATH, which CURL_APP_PATH
# prevents; this is its documented opt-out, in case that check ever changes.
# It also appends a "Postman CLI is installed" block to ~/.claude/CLAUDE.md and
# ~/.codex/AGENTS.md (creating them) whenever those directories exist — every
# Claude Code / Codex session's own instructions, written unasked. No opt-out
# but the two roots it reads, pointed at a directory that does not exist, which
# it skips. Never created here, so nothing is written there either.
APP_CURL_ENV[postman-cli]="POSTMAN_CLI_NO_MODIFY_PATH=1 CLAUDE_CONFIG_DIR=$RUN_TMPDIR/no-agent-config CODEX_HOME=$RUN_TMPDIR/no-agent-config"
# Its last step opens the app; the app menu does that when the user wants it.
APP_CURL_ARGS[wispr-flow]="--no-start"

# Where each curl app's installer comes from and which shell runs it. One case,
# read by the apps loop to install and by the menu's details pane to say where
# an app comes from before anything is fetched.
curl_app_source() {             # curl_app_source <app> — sets _curl_url and _shell
    _curl_url=""; _shell="bash"
    case "$1" in
        claude-code)     _curl_url="https://claude.ai/install.sh"              ; _shell=bash ;;
        antigravity-cli) _curl_url="https://antigravity.google/cli/install.sh" ; _shell=bash ;;
        codex-cli)       _curl_url="https://chatgpt.com/codex/install.sh"      ; _shell="sh" ;;
        cursor-cli)      _curl_url="https://cursor.com/install"                ; _shell=bash ;;
        opencode)        _curl_url="https://opencode.ai/install"               ; _shell=bash ;;
        kimi-code)       _curl_url="https://code.kimi.ai/kimi-code/install.sh"   ; _shell=bash ;;
        muse)            _curl_url="https://dev.meta.ai/install.sh"              ; _shell=bash ;;
        hermes)          _curl_url="https://hermes-agent.nousresearch.com/install.sh" ; _shell=bash ;;
        # ends by launching its interactive setup wizard, with no flag to skip
        # it — the apps loop's </dev/null is what stops that, and the exit
        # status it leaves behind is why the check after it looks at the binary
        # instead.
        devin)           _curl_url="https://cli.devin.ai/install.sh"                ; _shell=bash ;;
        grok-cli)        _curl_url="https://x.ai/cli/install.sh"                    ; _shell=bash ;;
        # a wrapper: it installs uv first when uv is missing, then
        # `uv tool install mistral-vibe`
        mistral-cli)     _curl_url="https://mistral.ai/vibe/install.sh"             ; _shell=bash ;;
        # No opt-out flag either, and its rc write is the codex case: the PATH
        # block (plus a /usr/local/bin symlink it would ask sudo for) is skipped
        # entirely once it sees its install dir — ~/.local/bin, its default —
        # already on PATH, which is what CURL_APP_PATH puts there.
        ori)             _curl_url="https://openrouter.ai/labs/ori/install.sh"      ; _shell=bash ;;
        # Its own `| sh`. Needs Node.js 22.19+ and npm first (ensure_pi_node),
        # and runs with no terminal (setsid, in the apps loop): with one it
        # asks for a keypress, offers to add a PATH line to the rc file, and
        # ends by starting pi.
        pi-cli)          _curl_url="https://pi.dev/install.sh"                      ; _shell="sh" ;;
        # Prefix ~/.local, so ~/.local/bin/postman (see APP_BIN); /usr/local
        # only when that is writable without sudo, i.e. as root, and then it
        # still links ~/.local/bin/postman to it.
        postman-cli)     _curl_url="https://dl-cli.pstmn.io/install/unix.sh"    ; _shell="sh" ;;
        # Drops ntn into ~/.local/bin (on PATH via CURL_APP_PATH) and only
        # *prints* PATH advice — no rc file is written, no prompt.
        notion-cli)      _curl_url="https://ntn.dev"                              ; _shell=bash ;;
        bun)             _curl_url="https://bun.com/install"                   ; _shell=bash ;;
        # Not a self-contained binary drop like the rest: it picks the distro's
        # own package manager (pacman here, the vendor apt repo there), so it
        # needs sudo — already cached — and it enables tailscaled itself. Its
        # own `| sh`, so sh.
        tailscale)       _curl_url="https://tailscale.com/install.sh"          ; _shell="sh" ;;
        # tailscale's shape again: root via the cached sudo, the binary in
        # /usr/local/bin, a unit it enables itself.
        ollama)          _curl_url="https://ollama.com/install.sh"             ; _shell="sh" ;;
        uv)              _curl_url="https://astral.sh/uv/install.sh"           ; _shell="sh" ;;
        # Unpacks into ~/.local/zed.app, links ~/.local/bin/zed and only
        # *prints* the PATH line — no rc file is written.
        zed)             _curl_url="https://zed.dev/install.sh"                ; _shell="sh" ;;
        # A signed AppImage in ~/.local/share/wispr-flow, linked as
        # ~/.local/bin/wispr-flow; no rc file is written. sudo only for an
        # AppArmor profile (Ubuntu 23.10+) and wtype/wl-clipboard on wlroots
        # desktops. On Omarchy it can ask a question: see the apps loop.
        wispr-flow)      _curl_url="https://dl.wisprflow.com/wispr-flow/linux/install.sh" ; _shell=bash ;;
    esac
}

# These CLIs install into their own bin dirs, which are not necessarily on the
# PATH of whatever shell is running this script — search them explicitly, or an
# already-installed tool looks missing and gets reinstalled every run.
curl_app_installed() {
    [ -n "$1" ] || return 1
    PATH="${CURL_APP_PATH}:$PATH" command -v "$1" &>/dev/null
}

# Pi's installer runs `npm ci` into ~/.pi/agent/install, so it needs Node.js
# 22.19+ and npm. With either missing it offers to install them, but only on a
# terminal, and the apps loop runs it with none (see setsid there), where it just
# stops. So they go in first, from where Pi's installer would take them: apt
# when the archive's candidate is new enough, else nodejs.org's latest 22.x
# into PI_NODE_DIR, the directory Pi's own launcher puts on PATH. Debian 12
# and 13 and Ubuntu 24.04 carry 18 to 20, so that is the usual path on apt.
# Arch's own nodejs is current, so pacman there; Fedora goes to nodejs.org as
# Pi's installer does.
PI_NODE_DIR="$XDG_DATA/pi-node"
PI_NODE_MIN="22.19.0"
pi_node_ready() {
    local _p="$PI_NODE_DIR/current/bin:$PATH" _v
    _v=$(PATH="$_p" node --version 2>/dev/null) || return 1
    PATH="$_p" command -v npm &>/dev/null && version_ge "${_v#v}" "$PI_NODE_MIN"
}
pi_node_apt_ok() {
    local _c
    _c=$(apt-cache policy nodejs 2>/dev/null | sed -n 's/^ *Candidate: *//p')
    [ -n "$_c" ] && [ "$_c" != "(none)" ] && version_ge "${_c%%[+~-]*}" "$PI_NODE_MIN"
}
# The plan's half: where Node.js would come from, or nothing when it is here.
pi_node_plan() {                # pi_node_plan <var>
    local _d
    pi_node_ready && { printf -v "$1" '%s' ""; return 0; }
    home_shown _d "$PI_NODE_DIR"
    case "$DISTRO" in
        arch)   printf -v "$1" '%s' "nodejs and npm from pacman first" ;;
        debian) if pi_node_apt_ok; then printf -v "$1" '%s' "nodejs and npm from apt first"
                else printf -v "$1" '%s' "Node.js 22 from nodejs.org into $_d first"; fi ;;
        *)      printf -v "$1" '%s' "Node.js 22 from nodejs.org into $_d first" ;;
    esac
}
ensure_pi_node() {
    pi_node_ready && return 0
    case "$DISTRO" in
        arch)   pacman_install nodejs npm ;;
        debian) apt_update_once; pi_node_apt_ok && apt_install nodejs npm ;;
    esac
    pi_node_ready && return 0
    local _arch _base="https://nodejs.org/dist/latest-v22.x" _tmp _file
    case "$(uname -m)" in
        x86_64|amd64)  _arch=x64 ;;
        aarch64|arm64) _arch=arm64 ;;
        armv7l|ppc64le|s390x) _arch=$(uname -m) ;;
        *) return 1 ;;
    esac
    substep "Downloading Node.js 22 from nodejs.org for Pi..."
    _tmp=$(mktemp -d -p "$RUN_TMPDIR" pinode_XXXXXX) || return 1
    # .tar.gz, not Pi's .tar.xz: the same tree, and gzip is in every base
    # install where xz is not.
    curl -fsSL "$_base/SHASUMS256.txt" -o "$_tmp/SHASUMS256.txt" || return 1
    _file=$(awk -v s="-linux-$_arch.tar.gz" 'substr($2, length($2) - length(s) + 1) == s && index($2, "node-v") == 1 { print $2; exit }' "$_tmp/SHASUMS256.txt")
    [ -n "$_file" ] || return 1
    curl -fsSL "$_base/$_file" -o "$_tmp/$_file" || return 1
    (cd "$_tmp" && awk -v f="$_file" '$2 == f' SHASUMS256.txt | sha256sum -c --status) || {
        substep "${C_YELLOW}Node.js download did not match nodejs.org's checksum${C_RESET}"
        return 1
    }
    mkdir -p "$PI_NODE_DIR" || return 1
    rm -rf "${PI_NODE_DIR:?}/${_file%.tar.gz}"
    tar -xzf "$_tmp/$_file" -C "$PI_NODE_DIR" || return 1
    ln -sfn "${_file%.tar.gz}" "$PI_NODE_DIR/current"
    rm -rf "$_tmp"
    pi_node_ready
}

# The interactive CLIs among the curl apps. Their installers are first-install
# scripts, so a re-run is the wrong tool for an existing one — the value is the
# update command it ships instead, and an empty value means it ships none and
# the installer is all there is. Being in this map is also what earns an app the
# "run it like this" line, so the keys are the ones you launch by name.
declare -A APP_UPDATE
APP_UPDATE[antigravity-cli]="agy update"
APP_UPDATE[claude-code]="claude update"
APP_UPDATE[codex-cli]="codex update"
# cursor-agent, not agent: Grok's installer puts its own `agent` in ~/.grok/bin
# (see APP_BIN), which comes first on the rc files' PATH.
APP_UPDATE[cursor-cli]="cursor-agent update"
APP_UPDATE[devin]="devin update"
APP_UPDATE[ori]="ori update"
APP_UPDATE[pi-cli]="pi update"
# Its own installer's help text is where this one is documented.
APP_UPDATE[hermes]="hermes update"
# The empty ones ship no update subcommand, so their installer is the updater —
# each of these overwrites the binary it finds and fetches the current release.
# Mistral's is the clearest case: its installer branches on an existing install
# and runs `uv tool upgrade mistral-vibe` itself. Without a key here at all they
# were the apps a re-run said "already installed" to and then did nothing about,
# forever, and the only interactive CLIs with no "run it like this" line.
APP_UPDATE[opencode]=""
APP_UPDATE[kimi-code]=""
APP_UPDATE[muse]=""
APP_UPDATE[grok-cli]=""
APP_UPDATE[mistral-cli]=""
# `ollama run <model>` is an interactive chat, and there is no `ollama update`:
# upstream's documented upgrade is running the install script again. Its hint
# line is its own (see app_open_hint) — bare `ollama` only prints usage.
APP_UPDATE[ollama]=""

app_open_hint() {
    # The one app here that is a daemon rather than something you "open": its
    # installer enables tailscaled, and the login after it is a separate step
    # nothing else would tell you about.
    if [[ "$1" == "tailscale" ]]; then
        substep "${C_DIM}Service: ${C_ACCENT}sudo systemctl enable --now tailscaled${C_RESET}${C_DIM} — the installer does this${C_RESET}"
        substep "${C_DIM}Log in:  ${C_ACCENT}sudo tailscale up${C_RESET}${C_DIM}, then ${C_ACCENT}tailscale status${C_RESET}"
        return 0
    fi
    # A daemon plus a CLI, like tailscale. The installer creates and enables
    # the unit; a model is a separate multi-gigabyte download nobody picked.
    if [[ "$1" == "ollama" ]]; then
        substep "${C_DIM}Service: ${C_ACCENT}ollama.service${C_RESET}${C_DIM} — the installer enables it; API on 127.0.0.1:11434${C_RESET}"
        substep "${C_DIM}Chat:    ${C_ACCENT}ollama run <model>${C_RESET}${C_DIM} — ollama.com/library lists them${C_RESET}"
        return 0
    fi
    [ -n "${APP_UPDATE[$1]+x}" ] || return 0
    # The name you type, also where APP_BIN is a path (muse).
    substep "${C_DIM}Run ${C_ACCENT}${APP_BIN[$1]##*/}${C_RESET}${C_DIM} in a terminal to open it${C_RESET}"
}

APP_BIN[claude-code]="claude"
# 'agy', not 'antigravity' — that name is the IDE's, and the vendor installer
# writes $TARGET_DIR/agy. Missing here, the ':-' fallbacks made the row read new
# forever, the plan always say "install", and — the one that mattered — the
# post-install check below is guarded on this being non-empty, so the single app
# whose installer ends in '|| true' was the one never verified against reality.
APP_BIN[antigravity-cli]="agy"
APP_BIN[codex-cli]="codex"
# Cursor's installer links the same binary as both `agent` and `cursor-agent`
# in ~/.local/bin. `agent` is also Grok's second name (~/.grok/bin, which is in
# CURL_APP_PATH), so with only Grok installed the probe found Grok's: the plan
# said "will update", ran Grok's `agent update`, and Cursor never went in.
APP_BIN[cursor-cli]="cursor-agent"
APP_BIN[opencode]="opencode"
APP_BIN[kimi-code]="kimi"
# A path, not a name: Debian's and Ubuntu's MusE sequencer (package muse) is
# /usr/bin/muse, which made Muse Code read as installed — the plan said "runs
# again to update" for a first install, and a failed one passed the binary
# check. Its installer writes ${MUSE_INSTALL_DIR:-~/.local/bin}/muse.
APP_BIN[muse]="$HOME/.local/bin/muse"
APP_BIN[hermes]="hermes"
APP_BIN[devin]="devin"
# ...and `agent`, a second name for the same binary, beside it in ~/.grok/bin
APP_BIN[grok-cli]="grok"
# `uv tool install mistral-vibe`, so the binary carries neither name:
# vibe (and vibe-acp beside it) in ~/.local/bin
APP_BIN[mistral-cli]="vibe"
APP_BIN[ori]="ori"
# A path, not a name, as for muse: /usr/bin/pi is Arch's cln and Debian's
# package pi (they compute digits of pi). Pi links its launcher
# (~/.pi/agent/bin/pi) into the first of ~/.local/bin, ~/bin, ... on PATH, and
# CURL_APP_PATH puts ~/.local/bin first. With that other pi installed, Pi's own
# installer refuses ("Managed install refused to replace Pi at /usr/bin/pi").
APP_BIN[pi-cli]="$HOME/.local/bin/pi"
# A path, not a name: the Postman GUI (AUR postman-bin) owns /usr/bin/postman,
# so a PATH lookup for "postman" found the GUI and called the CLI installed —
# the plan said "already installed" and the CLI never went in. The installer
# always leaves its stable link here, whichever prefix it picked.
APP_BIN[postman-cli]="$HOME/.local/bin/postman"
APP_BIN[notion-cli]="ntn"
APP_BIN[bun]="bun"
APP_BIN[tailscale]="tailscale"
# /usr/local/bin — the first of /usr/local/bin, /usr/bin, /bin on its PATH
APP_BIN[ollama]="ollama"
# ~/.local/bin, both of them: uv's installer by default, Zed's as a symlink
# into ~/.local/zed.app
APP_BIN[uv]="uv"
# A path, not a name, as for postman-cli: ZFS's event daemon is /usr/sbin/zed
# (zfs-zed), which is on Ubuntu's and Fedora's PATH and root's everywhere, so on
# a ZFS machine Zed read as installed and never went in.
APP_BIN[zed]="$HOME/.local/bin/zed"
# Not in APP_UPDATE: the app updates itself.
APP_BIN[wispr-flow]="wispr-flow"

# Debian/Ubuntu overrides — package names and install mechanism differ
declare -A APP_PKG_DEB
APP_PKG_DEB[bitwarden]="bitwarden"   # the .deb's own name; Arch takes bitwarden-bin
APP_PKG_DEB[brave-stable]="brave-origin"
APP_PKG_DEB[brave-beta]="brave-origin-beta"
APP_PKG_DEB[vscode]="code"
APP_PKG_DEB[vscode-insiders]="code-insiders"
APP_PKG_DEB[claude-desktop]="claude-desktop"
APP_PKG_DEB[wezterm]="wezterm-nightly"
APP_PKG_DEB[docker]="docker-ce"
# The AUR's is localsend-bin; the .deb upstream publishes is plain localsend.
APP_PKG_DEB[localsend]="localsend"

declare -A APP_TYPE_DEB
APP_TYPE_DEB[brave-stable]="brave"
APP_TYPE_DEB[brave-beta]="brave"
APP_TYPE_DEB[vscode]="vscode"
APP_TYPE_DEB[vscode-insiders]="vscode-insiders"
APP_TYPE_DEB[claude-code]="curl"
APP_TYPE_DEB[antigravity-cli]="curl"
APP_TYPE_DEB[codex-cli]="curl"
APP_TYPE_DEB[cursor-cli]="curl"
APP_TYPE_DEB[opencode]="curl"
APP_TYPE_DEB[kimi-code]="curl"
APP_TYPE_DEB[muse]="curl"
APP_TYPE_DEB[hermes]="curl"
APP_TYPE_DEB[devin]="curl"
APP_TYPE_DEB[grok-cli]="curl"
APP_TYPE_DEB[mistral-cli]="curl"
APP_TYPE_DEB[ori]="curl"
APP_TYPE_DEB[pi-cli]="curl"
APP_TYPE_DEB[postman-cli]="curl"
APP_TYPE_DEB[notion-cli]="curl"
APP_TYPE_DEB[bun]="curl"
APP_TYPE_DEB[alacritty]="alacritty"
APP_TYPE_DEB[neovim]="neovim"
APP_TYPE_DEB[wezterm]="wezterm"
APP_TYPE_DEB[claude-desktop]="claude-desktop"
APP_TYPE_DEB[slack]="slack"
APP_TYPE_DEB[discord-canary]="discord-canary"
APP_TYPE_DEB[docker]="docker"
APP_TYPE_DEB[tailscale]="curl"
APP_TYPE_DEB[ollama]="curl"
# No archive carries either: Astral's installer (UV_NO_MODIFY_PATH, see
# APP_CURL_ENV) and Zed's own, which unpacks into ~/.local/zed.app.
APP_TYPE_DEB[uv]="curl"
APP_TYPE_DEB[zed]="curl"
APP_TYPE_DEB[bitwarden]="bitwarden"
APP_TYPE_DEB[localsend]="localsend"
APP_TYPE_DEB[wispr-flow]="curl"
APP_TYPE_DEB[syncthing]="syncthing"
# vlc/flatpak/keepassxc fall through to the "apt" default below

# Fedora and NixOS overrides. Unlike APP_TYPE_DEB, an absent type does not
# mean the native package manager outright: a curl app stays curl (the vendor
# script is the official path on every distro), anything else is dnf / nix.
declare -A APP_PKG_FEDORA=(
    [brave-stable]=brave-origin [brave-beta]=brave-origin-beta
    [vscode]=code [vscode-insiders]=code-insiders [docker]=docker-ce
)
declare -A APP_TYPE_FEDORA=(
    [brave-stable]=brave [brave-beta]=brave
    [vscode]=vscode [vscode-insiders]=vscode [docker]=docker
    # no Fedora package; Zed's own script, as on apt
    [zed]=curl
)
# bun is what the ccstatusline config runs on, and the vendor build is a
# glibc-linked binary NixOS cannot start without nix-ld: nixpkgs' bun instead.
# uv is the same shape — Astral's installer is fine on apt/Fedora, nixpkgs on NixOS.
declare -A APP_TYPE_NIX=([bun]=nix [uv]=nix)
NIX_PKG[bun]=bun
NIX_PKG[uv]=uv
# The Arch name is the AUR's wezterm-git, which nixpkgs has no attribute for:
# nixpkgs#wezterm-git failed every NixOS install of it, and failed the batched
# `nix profile install` too, leaving every other app to install on its own.
NIX_PKG[wezterm]=wezterm

# Sets <var> rather than printing, so item_installed can ask without a fork.
app_type_into() {               # app_type_into <var> <app>
    local _t
    case "$DISTRO" in
        arch)   _t="${APP_TYPE[$2]:-}" ;;
        debian) _t="${APP_TYPE_DEB[$2]:-apt}" ;;
        fedora) _t="${APP_TYPE_FEDORA[$2]:-}"
                [ -n "$_t" ] || { [ "${APP_TYPE[$2]:-}" = curl ] && _t=curl || _t=dnf; } ;;
        nix)    _t="${APP_TYPE_NIX[$2]:-}"
                [ -n "$_t" ] || { [ "${APP_TYPE[$2]:-}" = curl ] && _t=curl || _t=nix; } ;;
    esac
    printf -v "$1" '%s' "$_t"
}

app_pkg_name() {
    local app="$1"
    case "$DISTRO" in
        arch)   echo "${APP_PKG[$app]}" ;;
        debian) echo "${APP_PKG_DEB[$app]:-${APP_PKG[$app]}}" ;;
        fedora) echo "${APP_PKG_FEDORA[$app]:-${APP_PKG[$app]:-$app}}" ;;
        nix)    echo "${NIX_PKG[$app]:-${APP_PKG[$app]:-$app}}" ;;
    esac
}

app_type_resolved() {
    local _r; app_type_into _r "$1"; echo "$_r"
}

# dep_pkg_name/app_pkg_name/app_type_resolved were each re-invoked via command
# substitution once per item at every one of show_plan, the dep-tools prescan
# and the apps loop — called once here instead, right after the selection is
# final, and read out of these from then on.
declare -A RESOLVED_DEP_PKG=() RESOLVED_APP_PKG=() RESOLVED_APP_TYPE=()
prepare_install_snapshot() {
    scan_installed_pkgs
    local _d _a _c
    for _d in "${DEPS[@]}"; do RESOLVED_DEP_PKG[$_d]="$(dep_pkg_name "$_d")"; done
    for _a in "${APPS[@]}"; do
        RESOLVED_APP_PKG[$_a]="$(app_pkg_name "$_a")"
        RESOLVED_APP_TYPE[$_a]="$(app_type_resolved "$_a")"
    done
    [[ "$DISTRO" == "arch" ]] || return 0
    # Which AUR helper this machine already has, if any — looked up, not
    # installed: that waits for Proceed, and only happens when the plan needs
    # one. Either helper does everything this script asks of one, so an
    # existing install wins over a new one; no reason to add yay on a paru
    # machine.
    # --version, not command -v: a helper built against an older libalpm is on
    # PATH and cannot start ("libalpm.so.15: cannot open shared object file"),
    # and every AUR install through it fails the same way.
    for _a in paru yay; do
        "$_a" --version &>/dev/null && { AUR_HELPER="$_a"; break; }
    done
    local _names=("$FONT_PKG" "$MAPLE_FONT_PKG" "$SYMBOLS_FONT_PKG")
    for _c in "${SELECTED[@]}"; do _names+=("${PKG_MAP[$_c]}"); done
    for _d in "${DEPS[@]}"; do _names+=("${RESOLVED_DEP_PKG[$_d]}"); done
    for _a in "${APPS[@]}"; do _names+=("${RESOLVED_APP_PKG[$_a]}"); done
    scan_sync_repos "${_names[@]}"
}

# ── Menu descriptions ─────────────────────────────────────────────────────────
# *_DESC is the menu's description column: one short phrase, nothing after it.
# Anything else worth knowing — the theme it comes with, what to run after, a
# second name it installs under — is a *_NOTE, shown in the details pane, where
# there is room for it. The column used to carry both, glued together with " · "
# and hand-counted spaces, and every one of them came out cut short.
# Declared without =(), so a second declaration elsewhere cannot empty them.
declare -A CONFIG_DESC
declare -A CONFIG_NOTE
declare -A APP_DESC
declare -A APP_NOTE
declare -A DEP_DESC
declare -A DEP_NOTE
CONFIG_DESC[fastfetch]="system info display at login"
CONFIG_DESC[ghostty]="GPU-accelerated terminal"
CONFIG_DESC[kitty]="cross-platform terminal"
CONFIG_DESC[zsh]="shell + Zinit plugins"
CONFIG_DESC[bash]="plain bash rc"
CONFIG_DESC[protonvpn]="ProtonVPN wrapper script"
CONFIG_DESC[starship]="cross-shell prompt"
CONFIG_DESC[rofi]="keyboard-driven launcher"
CONFIG_DESC[git]="git config"
CONFIG_DESC[micro]="terminal editor"
CONFIG_DESC[fresh]="terminal IDE"
CONFIG_DESC[ccstatusline]="Claude Code statusline"
CONFIG_DESC[ulauncher]="app launcher"
CONFIG_DESC[mpv]="media player"
CONFIG_DESC[fontconfig]="fontconfig preferences"
CONFIG_DESC[grub]="vortex GRUB theme"
CONFIG_NOTE[mpv]="Catppuccin-friendly defaults — hwdec, osc, yt-dlp"
CONFIG_NOTE[fontconfig]="prefers JetBrainsMono Nerd Font and Maple Mono"
CONFIG_NOTE[grub]="sets GRUB_THEME, and on a desktop gfxterm where a console would hide the theme. Fedora's menu_auto_hide is unset so the menu shows. A timeout you can already see, and the menu entries, stay as they are. Hidden when GRUB is not installed"

CONFIG_NOTE[ghostty]="set in JetBrainsMono Nerd Font, which comes with any config"
CONFIG_NOTE[kitty]="set in JetBrainsMono Nerd Font, which comes with any config"
CONFIG_NOTE[rofi]="set in JetBrainsMono Nerd Font; launch it with: rofi -show drun"
CONFIG_NOTE[bash]="aliases and sane defaults, no prompt tooling; undo with --restore-bash"
CONFIG_NOTE[micro]="Catppuccin Mocha theme"
CONFIG_NOTE[fresh]="AUR on Arch, the GitHub release .deb on Debian and Ubuntu"
CONFIG_NOTE[ccstatusline]="runs through bunx, so it is always the latest release"
CONFIG_NOTE[ulauncher]="AUR on Arch, a PPA on Ubuntu, the GitHub release .deb on Debian; autostarts"

APP_DESC[brave-beta]="chromium browser, no telemetry"
APP_DESC[brave-stable]="chromium browser, no telemetry"
APP_DESC[vscode]="the editor"
APP_DESC[vscode-insiders]="the editor"
APP_DESC[neovim]="the editor, in the terminal"
APP_DESC[alacritty]="GPU-accelerated terminal"
APP_DESC[wezterm]="GPU-accelerated terminal"
APP_DESC[antigravity-ide]="agentic IDE"
APP_DESC[antigravity]="agentic IDE"
APP_DESC[claude-code]="Anthropic's coding agent, in the terminal"
APP_DESC[antigravity-cli]="the CLI half of Antigravity"
APP_DESC[codex-cli]="OpenAI's coding agent"
APP_DESC[cursor-cli]="Cursor's coding agent in the terminal"
APP_DESC[opencode]="open-source coding agent"
APP_DESC[kimi-code]="Moonshot's coding agent"
APP_DESC[muse]="terminal agent"
APP_DESC[hermes]="Nous Research's agent"
APP_DESC[devin]="Cognition's coding agent"
APP_DESC[grok-cli]="xAI's coding agent"
APP_DESC[mistral-cli]="Mistral's coding agent"
APP_DESC[ori]="OpenRouter's CLI for projects you already have"
APP_DESC[pi-cli]="coding agent with read, bash, edit and write tools"
APP_DESC[deepseek-harness]="DeepSeek's agent harness"
APP_DESC[orca]="Stably's agent worktree manager"
APP_DESC[emdash]="run coding agents in parallel"
APP_DESC[t3code]="desktop control surface for local coding agents"
APP_DESC[photocraft]="Photoshop alternative"
APP_DESC[postman-cli]="run Postman collections from the terminal"
APP_DESC[postman]="API client with a desktop app"
APP_DESC[notion-cli]="Notion from the terminal (beta)"
APP_DESC[bun]="JavaScript runtime, bundler and package manager"
APP_DESC[vicinae]="Raycast-style launcher"
APP_DESC[notion]="notes and workspace"
APP_DESC[obsidian]="markdown knowledge base"
APP_DESC[chatgpt]="OpenAI's ChatGPT, as a desktop app"
APP_DESC[slack]="team chat"
APP_DESC[discord-canary]="voice and text chat"
APP_DESC[claude-desktop]="Claude, as a desktop app"
APP_DESC[vlc]="plays anything"
APP_DESC[obs-studio]="screen recording and streaming"
APP_DESC[zoom]="video calls"
APP_DESC[flatpak]="sandboxed app runtime"
APP_DESC[docker]="containers"
APP_DESC[tailscale]="mesh VPN"
APP_DESC[zed]="fast collaborative code editor"
APP_DESC[ollama]="run LLMs locally"
APP_DESC[uv]="Python package and project manager"
APP_DESC[bitwarden]="password manager"
APP_DESC[keepassxc]="offline password manager"
APP_DESC[localsend]="send files to devices nearby"
APP_DESC[wispr-flow]="voice dictation in any app"
APP_DESC[syncthing]="continuous file sync between devices"

APP_NOTE[brave-beta]="the beta channel"
APP_NOTE[vscode-insiders]="the nightly channel"
APP_NOTE[neovim]="a Catppuccin Mocha config: lazy.nvim, catppuccin, lualine"
APP_NOTE[alacritty]="a Catppuccin Mocha theme is stowed with it; Debian 12's 0.11 cannot read it (TOML needs 0.13+) and opens unthemed"
APP_NOTE[wezterm]="a multiplexer too; a Catppuccin theme and the Nerd Font symbols font come with it"
APP_NOTE[antigravity]="the 2.0 release"
APP_NOTE[hermes]="run 'hermes setup' after"
APP_NOTE[devin]="run 'devin setup' after"
APP_NOTE[grok-cli]="also installs as 'agent'"
APP_NOTE[mistral-cli]="run 'vibe --setup' after"
APP_NOTE[pi-cli]="brings Node.js 22.19+ and npm when missing: pacman on Arch, apt when new enough, else nodejs.org's build"
APP_NOTE[deepseek-harness]="run 'dsh web' to open it"
APP_NOTE[orca]="run 'orca' to open it"
APP_NOTE[vicinae]="bind a hotkey to: vicinae toggle"
APP_NOTE[discord-canary]="the nightly build"
# Not in APP_UPDATE: ntn is a command tool (bare `ntn` opens nothing), and that
# map is for CLIs you launch. Its script install updates with `ntn update`
# (developers.notion.com/cli/get-started/installation).
APP_NOTE[notion-cli]="run 'ntn login' after; update it with 'ntn update'"
# Upstream naming: both are `postman`. The CLI's ~/.local/bin/postman comes
# first on the rc files' PATH; the GUI's .desktop entry runs
# /opt/postman/Postman by path, so the app menu is unaffected.
APP_NOTE[postman]="open it from the app menu: with the Postman CLI installed, 'postman' in a terminal is the CLI"
# What OBS needs beside itself: v4l2loopback (the virtual camera) and Qt's
# Wayland plugin. Arch and apt name both alike. Fedora's obs-studio already
# requires qt6-qtwayland, and v4l2loopback is RPM Fusion's (akmod), which this
# installer never enables. nixpkgs' obs-studio is wrapped with qtwayland, and a
# kernel module cannot go into a nix profile: it is the NixOS option
# programs.obs-studio.enableVirtualCamera. The hint replaces a yellow "Could not
# install" that every run printed there.
case "$DISTRO" in
    fedora) OBS_EXTRA_PKGS=()
            OBS_VCAM_HINT="virtual camera: akmod-v4l2loopback from RPM Fusion" ;;
    nix)    OBS_EXTRA_PKGS=()
            OBS_VCAM_HINT="virtual camera: programs.obs-studio.enableVirtualCamera = true; in configuration.nix" ;;
    *)      OBS_EXTRA_PKGS=(v4l2loopback-dkms qt6-wayland)
            OBS_VCAM_HINT="" ;;
esac
if [ "${#OBS_EXTRA_PKGS[@]}" -gt 0 ]; then
    APP_NOTE[obs-studio]="pulls in v4l2loopback-dkms (virtual camera) and qt6-wayland"
else
    APP_NOTE[obs-studio]="$OBS_VCAM_HINT"
fi
APP_NOTE[flatpak]="adds the Flathub remote"
APP_NOTE[docker]="with compose and buildx; adds you to the docker group and starts the service"
APP_NOTE[tailscale]="log in after with: sudo tailscale up"
APP_NOTE[ollama]="sets up the GPU runtime and ollama.service; its installer reruns to update"
APP_NOTE[uv]="your rc files are left untouched"
APP_NOTE[bitwarden]="amd64 only on Debian/Ubuntu"
APP_NOTE[wispr-flow]="x86_64 only; open it from the app menu to set it up, and it updates itself"
APP_NOTE[syncthing]="not started for you; web UI on 127.0.0.1:8384"

DEP_DESC[bat]="cat with syntax highlighting"
DEP_DESC[eza]="modern ls"
DEP_DESC[fd]="fast find replacement"
DEP_DESC[fzf]="fuzzy finder"
DEP_DESC[zoxide]="smart cd"
DEP_DESC[pay-respects]="corrects the last command"
DEP_DESC[lazygit]="git TUI"
DEP_DESC[btop]="resource monitor"
DEP_DESC[tree]="directory tree listing"
DEP_DESC[gh]="GitHub CLI"
DEP_DESC[ripgrep]="fast recursive grep"
DEP_DESC[delta]="side-by-side git diffs"
DEP_DESC[tmux]="terminal multiplexer"
DEP_DESC[jq]="JSON processor"
DEP_DESC[yazi]="terminal file manager"
DEP_DESC[atuin]="searchable shell history"
DEP_DESC[lazydocker]="Docker TUI"
DEP_DESC[ncdu]="disk usage browser"

DEP_NOTE[bat]="a Catppuccin theme is stowed with it"
DEP_NOTE[eza]="the ls, ll, lt and la aliases; a Catppuccin Mocha theme is stowed with it (eza 0.20+)"
DEP_NOTE[fd]="what fzf lists files with"
DEP_NOTE[fzf]="Ctrl-F finds files and Alt-C changes directory, in zsh"
DEP_NOTE[zoxide]="the z command"
DEP_NOTE[pay-respects]="the fuck alias"
DEP_NOTE[lazygit]="the lg alias; a Catppuccin theme is stowed with it, diffs go through delta"
DEP_NOTE[btop]="a Catppuccin theme is stowed with it"
DEP_NOTE[gh]="gh auth login, then PRs and issues"
DEP_NOTE[ripgrep]="the rg command"
DEP_NOTE[delta]="pairs with lazygit"
DEP_NOTE[tmux]="a Catppuccin Mocha theme is stowed with it"
DEP_NOTE[yazi]="y opens it and leaves you where you quit"
DEP_NOTE[atuin]="takes ctrl-r from fzf, up arrow untouched; 'atuin import auto' brings old history in"
DEP_NOTE[lazydocker]="pairs with the Docker app"

# ── App groups ───────────────────────────────────────────────────────────────
# The apps tab is long enough to need headings. Every app names its group here,
# and the tab and the human --list print them in APP_GROUP_ORDER; an app with
# no entry (or a misspelt one) still shows, under a trailing "Other", rather
# than going missing. ASCII only: the menu draws these. tests/run.sh checks
# every APPS_LIST entry has a known group.
declare -A APP_GROUP
APP_GROUP_ORDER=(Browsers Editors Terminals "AI agents" "Chat & notes" Media Utilities "Dev & infra")
APP_GROUP[brave-beta]="Browsers"
APP_GROUP[brave-stable]="Browsers"
APP_GROUP[vscode]="Editors"
APP_GROUP[vscode-insiders]="Editors"
APP_GROUP[neovim]="Editors"
APP_GROUP[antigravity-ide]="Editors"
APP_GROUP[antigravity]="Editors"
APP_GROUP[alacritty]="Terminals"
APP_GROUP[wezterm]="Terminals"
APP_GROUP[claude-code]="AI agents"
APP_GROUP[antigravity-cli]="AI agents"
APP_GROUP[codex-cli]="AI agents"
APP_GROUP[cursor-cli]="AI agents"
APP_GROUP[opencode]="AI agents"
APP_GROUP[kimi-code]="AI agents"
APP_GROUP[muse]="AI agents"
APP_GROUP[hermes]="AI agents"
APP_GROUP[devin]="AI agents"
APP_GROUP[grok-cli]="AI agents"
APP_GROUP[mistral-cli]="AI agents"
APP_GROUP[ori]="AI agents"
APP_GROUP[pi-cli]="AI agents"
APP_GROUP[deepseek-harness]="AI agents"
APP_GROUP[orca]="AI agents"
APP_GROUP[emdash]="AI agents"
APP_GROUP[t3code]="AI agents"
APP_GROUP[photocraft]="Media"
APP_GROUP[notion]="Chat & notes"
APP_GROUP[obsidian]="Chat & notes"
APP_GROUP[chatgpt]="Chat & notes"
APP_GROUP[claude-desktop]="Chat & notes"
APP_GROUP[slack]="Chat & notes"
APP_GROUP[discord-canary]="Chat & notes"
APP_GROUP[zoom]="Chat & notes"
APP_GROUP[vlc]="Media"
APP_GROUP[obs-studio]="Media"
APP_GROUP[vicinae]="Utilities"
APP_GROUP[flatpak]="Utilities"
APP_GROUP[bun]="Dev & infra"
APP_GROUP[postman-cli]="Dev & infra"
APP_GROUP[postman]="Dev & infra"
APP_GROUP[notion-cli]="Chat & notes"
APP_GROUP[docker]="Dev & infra"
APP_GROUP[tailscale]="Dev & infra"
APP_GROUP[uv]="Dev & infra"
APP_GROUP[zed]="Editors"
APP_GROUP[ollama]="AI agents"
APP_GROUP[bitwarden]="Utilities"
APP_GROUP[keepassxc]="Utilities"
APP_GROUP[localsend]="Utilities"
APP_GROUP[wispr-flow]="Utilities"
APP_GROUP[syncthing]="Utilities"

# ── Does a directory-shaped config target conflict? ──────────────────────────
# True when a ~/.config/<name> target is a foreign symlink, or holds a real
# (non-symlink, non-dir) file within 3 levels — the same shape stow_config
# itself checks before it backs up or deletes. show_plan needs the same
# yes/no three times over (the main config loop, the wallpapers sub-block, the
# dep-tool config loop) purely to decide what to print, and it was written out
# three times verbatim — one more place for the plan to drift from what the
# install loop actually does.
dir_target_conflicts() {
    local target="$1" l f pkg="" d
    { [ -L "$target" ] && ! is_repo_link "$target"; } && return 0
    [ -d "$target" ] || return 1
    # A directory already holding our links is ours, and the files the app makes
    # beside them at run time (micro's plug/, lazygit's state.yml, nvim's
    # lazy-lock.json) are not a config of the user's: counting them moved the
    # whole directory to .bak on every re-run, rotating a real backup away. In
    # one, only a real file where the package has its own is in the way.
    d="$(readlink -f "$DOTFILES_DIR" 2>/dev/null || printf '%s' "$DOTFILES_DIR")"
    local -a links files
    # Read whole, not looped over a live pipe: returning out of one under CI's
    # ignored SIGPIPE prints "write error: Broken pipe".
    mapfile -t links < <(find "$target" -mindepth 1 -maxdepth 3 -type l 2>/dev/null)
    mapfile -t files < <(find "$target" -mindepth 1 -maxdepth 3 ! -type l ! -type d 2>/dev/null)
    for l in "${links[@]}"; do
        is_repo_link "$l" || continue
        pkg="$(readlink -f "$l")"; pkg="${pkg#"$d"/}"; pkg="${pkg%%/*}"
        break
    done
    for f in "${files[@]}"; do
        [ -z "$pkg" ] && return 0
        [ -e "$d/$pkg/${f#"$target"/}" ] && return 0
    done
    # Someone else's link counts the same way as a real file: kitty.conf
    # pointed at a sync folder made stow abort with "existing target is not
    # owned by stow" after a plan that said re-stow. Only where the package
    # has a path of its own: a link anywhere else does not stop stow. With no
    # link of ours to name the package, the target's name is the package's
    # (kitty, nvim, wallpapers: every caller's is).
    local base="${pkg:-${target##*/}}"
    for l in "${links[@]}"; do
        is_repo_link "$l" && continue
        { [ -e "$d/$base/${l#"$target"/}" ] || [ -L "$d/$base/${l#"$target"/}" ]; } && return 0
    done
    return 1
}

# A terse diff for the highest-stakes line in the plan: a real, non-repo
# config about to be backed up (or deleted) and overwritten. "It will be
# replaced" never says what is actually different — this does. diff -rq's own
# output is already one line per differing/added/removed file; capped anyway,
# since a config with dozens of files should not spill the rest of the plan.
plan_dir_diff() {        # plan_dir_diff <steps-array> <target-dir> <source-dir>
    local -n _pdd_steps="$1"
    local _pdd_t="$2" _pdd_s="$3" _pdd_line _pdd_n=0 _pdd_ts _pdd_ss
    { [ -e "$_pdd_t" ] || [ -L "$_pdd_t" ]; } && [ -d "$_pdd_s" ] || return 0
    # diff names both trees in full; the plan shows paths with ~ everywhere else.
    home_shown _pdd_ts "$_pdd_t"; home_shown _pdd_ss "$_pdd_s"
    while IFS= read -r _pdd_line; do
        _pdd_line="${_pdd_line//"$_pdd_t"/"$_pdd_ts"}"
        _pdd_line="${_pdd_line//"$_pdd_s"/"$_pdd_ss"}"
        _pdd_n=$(( _pdd_n + 1 ))
        if [ "$_pdd_n" -gt 4 ]; then _pdd_steps+=("${C_DIM}…${C_RESET}"); return 0; fi
        _pdd_steps+=("${C_DIM}${_pdd_line}${C_RESET}")
    # sed, not the return above, is what ends the stream: it reads diff to the
    # end and passes on only the five lines the cap looks at, so nothing is
    # left writing into a pipe this loop has stopped reading.
    done < <(diff -rq "$_pdd_t" "$_pdd_s" 2>/dev/null | sed -n '1,5p')
}

# The row for something of the user's that is in the way of a stow, worded for
# the mode this run is in, with the .old.bak rotation when there is one. It is
# also the one place that knows the plan is about to replace something of
# theirs: PLAN_REPLACES collects every path it is handed, and that list is what
# decides whether the backup/delete question is asked at all. So the question
# comes up exactly when the plan has an answer to show, and never for a run
# that replaces nothing. Five hand-written copies of this if/else lived in the
# plan before, each worded a little differently.
PLAN_REPLACES=()
PLAN_DROPS_OLDBAK=0
plan_replace_row() {    # plan_replace_row <steps-array> <path> [delete-note]
    local -n _prr="$1"
    local _p="$2" _n="${2##*/}" _s; home_shown _s "$2"
    PLAN_REPLACES+=("$_s")
    if [[ "$BACKUP_MODE" == "delete" ]]; then
        _prr+=("${C_RED}delete${C_RESET} ${C_DIM}${_s}${C_RESET}${3:-}")
    else
        if [ -e "$_p.bak" ] || [ -L "$_p.bak" ]; then
            _prr+=("${C_YELLOW}rotate${C_RESET} ${C_DIM}${_n}.bak → ${_n}.old.bak${C_RESET}")
            # This rotation, not any .old.bak lying around, is what loses one.
            { [ -e "$_p.old.bak" ] || [ -L "$_p.old.bak" ]; } && PLAN_DROPS_OLDBAK=1
        fi
        _prr+=("${C_YELLOW}backup${C_RESET} ${C_DIM}${_s} → ${_n}.bak${C_RESET}")
    fi
}

# ── Omarchy ──────────────────────────────────────────────────────────────────
# Omarchy ships its own, theme-linked copy of these and rewrites them from its
# refresh and font commands. Rows only; the install is the same everywhere.
omarchy_themed() { case "$1" in alacritty|btop|ghostty|kitty|lazygit|tmux) return 0 ;; esac; return 1; }
OMARCHY_WT_MSG="Omarchy's refresh and font commands copy over ~/.config files, so on these links they can write into ${DOTFILES_SHOWN} or replace the link with a plain file; doctor.sh reports it"

omarchy_row() {         # omarchy_row <steps-array> <key>
    [ -n "$OMARCHY_DIR" ] && omarchy_themed "$2" || return 0
    local -n _or="$1"
    dir_target_conflicts "$XDG_CONFIG/$(side_config_dir "$2")" \
        && _or+=("${C_YELLOW}replaces Omarchy's themed copy${C_RESET} ${C_DIM}— Omarchy's theme switcher won't recolour it${C_RESET}")
    return 0
}

# A starship.toml byte-identical to what Omarchy ships is Omarchy's, not the
# user's, and may be replaced. Anything else is theirs and is kept.
omarchy_stock_starship() {      # omarchy_stock_starship <file>
    local ref
    [ -n "$OMARCHY_DIR" ] && [ -f "$1" ] && [ ! -L "$1" ] || return 1
    for ref in "$OMARCHY_DIR/config/starship.toml" /etc/skel/.config/starship.toml; do
        # Compared in bash: cmp is diffutils, which a minimal Arch lacks.
        [ -f "$ref" ] && [ "$(<"$1")" = "$(<"$ref")" ] && return 0
    done
    return 1
}
starship_state() {      # ours | stock | keep | fresh — plan and loop share it
    local t="$XDG_CONFIG/starship.toml"
    if is_repo_link "$t"; then echo ours
    elif [ -e "$t" ] || [ -L "$t" ]; then
        if omarchy_stock_starship "$t"; then echo stock; else echo keep; fi
    else echo fresh; fi
}

# True when this run stows into a path Omarchy's tools rewrite.
omarchy_wt_wanted() {
    [ -n "$OMARCHY_DIR" ] || return 1
    local k
    for k in "${SELECTED[@]}" "${DEPS[@]}" "${APPS[@]}"; do
        omarchy_themed "$k" && return 0
        [ "$k" = starship ] && [ "$(starship_state)" != keep ] && return 0
    done
    return 1
}

# The rows a tool or app that also carries a config adds under itself in the
# plan. It reaches stow_config, which in delete mode rm -rf's ~/.config/<name>
# with no .bak — the plan used to say only "already installed" and then delete
# it. dir_target_conflicts, not a bare [ -d ]: that follows a symlink, and find
# -P will not descend into one, so a user's own ~/.config/<name> pointed
# elsewhere looked empty and was removed anyway. One copy, where the dep-tool
# and app sections each had their own.
plan_side_config() {    # plan_side_config <name>
    has_side_config "$1" || return 0
    local row="${C_MAIN}${C_BOLD} ${G_MID}      ${C_DIM}${G_DOT}${C_RESET}" _r d
    local steps=()
    d="$(side_config_dir "$1")"
    dir_target_conflicts "$XDG_CONFIG/$d" && plan_replace_row steps "$XDG_CONFIG/$d"
    omarchy_row steps "$1"
    steps+=("${C_GREEN}stow → ${XDG_SHOWN}/$d/${C_RESET} ${C_DIM}(theme)${C_RESET}")
    for _r in "${steps[@]}"; do echo -e "$row $_r"; done
}

# What has to be on the machine before any of the installs can run. Worked out
# for the plan, and done only after Proceed — none of it used to wait that long:
# paru was bootstrapped, apt refreshed and stow and fzf installed before the
# menu was even drawn, so esc at the menu, or a --dry-run, had already changed
# the machine.
# True when the config selection holds anything but grub, which neither stows
# nor names a font: it is copied into /boot and brings its own.
configs_beyond_grub() {         # configs_beyond_grub <config>...
    local c
    for c in "$@"; do [ "$c" = grub ] || return 0; done
    return 1
}

stow_wanted() {         # true when this run will stow anything at all
    configs_beyond_grub "${SELECTED[@]}" && return 0
    local k
    for k in "${DEPS[@]}" "${APPS[@]}"; do has_side_config "$k" && return 0; done
    return 1
}

# True when this run will hand something to an AUR helper: a package the sync
# repos do not carry (arch_install's fallback). An app already installed still
# counts — it is updated through the same path it was installed by.
aur_wanted() {
    [[ "$DISTRO" == "arch" ]] || return 1
    local k p
    local -a want=()
    for k in "${SELECTED[@]}"; do
        case "$k" in bash|ccstatusline|grub) ;; *) want+=("${PKG_MAP[$k]}") ;; esac
    done
    for k in "${DEPS[@]}"; do want+=("${RESOLVED_DEP_PKG[$k]}"); done
    # The fonts step installs these on any run with a config, where it can
    # render them — the same three conditions it tests.
    configs_beyond_grub "${SELECTED[@]}" && [ "$IS_WSL" -eq 0 ] && [ "$IS_HEADLESS" -eq 0 ] \
        && want+=("$FONT_PKG" "$MAPLE_FONT_PKG")
    for p in "${want[@]}"; do
        pkg_installed_snapshot "$p" || [ -n "${PKG_SYNC[$p]:-}" ] || return 0
    done
    for k in "${APPS[@]}"; do
        case "${RESOLVED_APP_TYPE[$k]}" in
            pacman|paru) [ -n "${PKG_SYNC[${RESOLVED_APP_PKG[$k]}]:-}" ] || return 0 ;;
        esac
        [ "$k" = wezterm ] && ! pkg_installed_snapshot "$SYMBOLS_FONT_PKG" \
            && [ -z "${PKG_SYNC[$SYMBOLS_FONT_PKG]:-}" ] && return 0
    done
    return 1
}

plan_prereqs() {
    local pre=() _r _need
    if [[ "$DISTRO" == "arch" ]]; then
        if [ -n "$AUR_HELPER" ]; then
            pre+=("${C_DIM}${AUR_HELPER} already installed${C_RESET}")
        elif aur_wanted; then
            if [ "${IS_ROOT:-0}" -eq 1 ]; then
                pre+=("${C_YELLOW}no AUR helper${C_RESET} ${C_DIM}— makepkg will not build as root, so the AUR items below will fail${C_RESET}")
            else
                pre+=("${C_YELLOW}bootstrap yay and paru${C_RESET} ${C_DIM}(base-devel and git, then yay-bin and paru from the AUR — paru builds from source, a few minutes)${C_RESET}")
            fi
        fi
    elif [[ "$DISTRO" == "fedora" ]]; then
        pre+=("${C_YELLOW}refresh dnf's metadata${C_RESET} ${C_DIM}(only if an install finds it stale)${C_RESET}")
        command -v curl &>/dev/null || pre+=("${C_YELLOW}install curl${C_RESET}")
    elif [[ "$DISTRO" == "nix" ]]; then
        pre+=("${C_DIM}packages go into your user profile from nixpkgs — configuration.nix is not touched${C_RESET}")
    else
        pre+=("${C_YELLOW}refresh the package index${C_RESET}")
        mapfile -t _need < <(apt_deps_missing)
        [ "${#_need[@]}" -gt 0 ] && \
            pre+=("${C_YELLOW}install $(join_list "${_need[@]}")${C_RESET} ${C_DIM}(what adding a vendor repo needs)${C_RESET}")
    fi
    if stow_wanted; then
        if command -v stow &>/dev/null; then pre+=("${C_DIM}stow already installed${C_RESET}")
        else pre+=("${C_YELLOW}install stow${C_RESET}")
        fi
    fi
    [ "${#pre[@]}" -gt 0 ] || return 0
    echo -e "${C_MAIN}${C_BOLD} ${G_MID}${C_RESET}"
    echo -e "${C_MAIN}${C_BOLD} ${G_MID}  ${C_ACCENT}${C_BOLD}first${C_RESET}"
    for _r in "${pre[@]}"; do
        echo -e "${C_MAIN}${C_BOLD} ${G_MID}    ${C_DIM}${G_DOT}${C_RESET} ${_r}"
    done
}

# ── Pre-install plan ──────────────────────────────────────────────────────────
# The four outcomes for one dotfile in $HOME — our symlink, present, present
# with a .bak to rotate, absent — read identically for .bashrc, .zshrc and
# .gitconfig, and each has to keep step with the install loop. Written out three
# times that was three places to remember, and a plan that disagrees with the
# loop is how someone is promised "backup" and gets a delete. Appends to the
# caller's `steps` by nameref, like strip_items. $3 is the only real difference
# left: --restore-bash keeps the original .bashrc, so deleting it is not the
# loss it is for the other two, and the bash arm passes a note saying so.
plan_home_file() {      # plan_home_file <steps-array> <path> [delete-note]
    local -n _steps="$1"
    local _file="$2" _name="${2##*/}" _note="${3:-}"
    if is_repo_link "$_file"; then
        _steps+=("${C_ACCENT}re-stow ${_name}${C_RESET} ${C_DIM}(unlink + relink)${C_RESET}")
    elif [ -e "$_file" ] || [ -L "$_file" ]; then
        # "re-stow (unlink + relink)" for *any* symlink was the plan agreeing
        # with the old bug. A link that is not ours gets backed up like a real
        # file, so say that — and name it, or the backup row reads like it is
        # about a file the user does not think they have.
        [ -L "$_file" ] && _steps+=("${C_DIM}${_name} is your own symlink, not ours${C_RESET}")
        # A short excerpt of what is actually different, for the same reason
        # plan_dir_diff exists — "it will be replaced" alone does not say what
        # changes. Only the three configs that route through this function
        # have a fixed repo source to diff against.
        local _src=""
        case "$_name" in
            .bashrc)    _src="$DOTFILES_DIR/bash/.bashrc" ;;
            .zshrc)     _src="$DOTFILES_DIR/zsh/.zshrc" ;;
            .gitconfig) _src="$DOTFILES_DIR/git/.gitconfig" ;;
        esac
        if [ -n "$_src" ] && [ -f "$_src" ]; then
            local _dl _dn=0
            while IFS= read -r _dl; do
                _dn=$(( _dn + 1 ))
                if [ "$_dn" -gt 6 ]; then _steps+=("${C_DIM}…${C_RESET}"); break; fi
                # The rows are printed with echo -e, so a PS1 line's \033[01;32m
                # — Ubuntu's stock .bashrc has several — would recolour the plan
                # instead of showing. Escape the file's backslashes first.
                _steps+=("${C_DIM}${_dl//\\/\\\\}${C_RESET}")
            # Lines 3-9 only (past the two headers; the cap plus one), for the
            # reason plan_dir_diff gives: nothing left writing after a break.
            done < <(diff -u "$_file" "$_src" 2>/dev/null | sed -n '3,9p')
        fi
        plan_replace_row "$1" "$_file" "$_note"
        _steps+=("${C_GREEN}stow ~/${_name}${C_RESET}")
    else
        _steps+=("${C_GREEN}stow ~/${_name}${C_RESET} ${C_DIM}(fresh)${C_RESET}")
    fi
}

# What happens to the configs of the user's that are in the way. Asked here, at
# the plan, and only when there is something: it used to be the second question
# of every run, before anything had been picked, so a run that installed one
# app over nothing of theirs still had to answer it. The paths come from
# plan_replace_row, so the list is the plan's own.
#
# Deleting someone's configs is never assumed — only --backup-mode=delete
# reaches it without asking, never the unattended default.
plan_ask_backup_mode() {
    local _yours; _yours="$(join_list "${PLAN_REPLACES[@]}")"
    if [ -n "$OPT_BACKUP_MODE" ] || [ "$UNATTENDED" -eq 1 ]; then
        info "Existing configs"
        substep "${C_DIM}yours, in the way: ${_yours}${C_RESET}"
        if [ -n "$OPT_BACKUP_MODE" ]; then
            substep "${C_DIM}--backup-mode=${BACKUP_MODE}${C_RESET}"
        else
            substep "${C_DIM}not asked — no one at the keyboard, so the reversible answer${C_RESET}"
        fi
        if [[ "$BACKUP_MODE" == "delete" ]]; then success "${C_RED}delete${C_RESET}"; else success "backup"; fi
        return 0
    fi
    echo -e "${C_MAIN}${C_BOLD} ${G_TOP} ${G_INFO} Existing configs  ${C_DIM}↑↓ navigate  ${G_DOT}  Enter confirm${C_RESET}"
    echo -e "${C_MAIN}${C_BOLD} ${G_MID}  ${C_DIM}yours, in the way: ${_yours}${C_RESET}"
    pick2 "backup" "move to .bak, safe and reversible" "$C_GREEN" \
          "delete" "wipe cleanly, no backup kept"      "$C_RED"
    if [ "$PICK2" -eq 1 ]; then
        BACKUP_MODE="delete"
        echo -e " ${C_MAIN}${C_BOLD}${G_END} ${C_RED}${G_OK}${C_RESET} delete\n"
    else
        BACKUP_MODE="backup"
        echo -e " ${C_MAIN}${C_BOLD}${G_END} ${C_GREEN}${G_OK}${C_RESET} backup\n"
    fi
}

show_plan() {
    # Nobody has been asked yet: until they are, the reversible answer.
    BACKUP_MODE="${OPT_BACKUP_MODE:-backup}"
    # A pass with its output thrown away first. The rows it would have printed
    # are what decide whether anything of the user's is in the way — so the
    # question below is asked exactly when the plan has a backup or delete row
    # to show, and the rows printed after it are worded for the answer.
    plan_body "$@" >/dev/null
    [ "${#PLAN_REPLACES[@]}" -gt 0 ] && plan_ask_backup_mode

    local _mode_label=""
    if [ "${#PLAN_REPLACES[@]}" -gt 0 ]; then
        [[ "$BACKUP_MODE" == "delete" ]] \
            && _mode_label=" ${C_DIM}(existing configs: ${C_RED}delete${C_DIM})" \
            || _mode_label=" ${C_DIM}(existing configs: ${C_YELLOW}backup${C_DIM})"
    fi
    echo -e "${C_MAIN}${C_BOLD} ${G_TOP} ${G_INFO} Installation plan${_mode_label}${C_RESET}"

    # Only two generations are kept, so a rotation destroys whatever is in
    # .old.bak. The rows below say "x.bak → x.old.bak" and stop there, which
    # reads like nothing is lost. On a third run something is.
    # From the silent pass's plan_replace_row rows, so it fires for a rotation
    # this run makes. Scanning every backup_bases path warned about an old
    # kitty.old.bak on a run that only replaced ~/.gitconfig.
    if [ "$PLAN_DROPS_OLDBAK" -eq 1 ] && [[ "$BACKUP_MODE" != "delete" ]]; then
        echo -e "${C_MAIN}${C_BOLD} ${G_MID}  ${C_YELLOW}${G_DOT}${C_RESET} ${C_DIM}two backups are kept — rotating discards the current .old.bak${C_RESET}"
    fi

    plan_body "$@"

    echo -e "${C_MAIN}${C_BOLD} ${G_MID}${C_RESET}"
    if [ "$DRY_RUN" -eq 1 ]; then
        echo -e "${C_MAIN}${C_BOLD} ${G_END} ${C_YELLOW}[dry run] No changes made.${C_RESET}\n"
        exit 0
    fi
    # The last prompt an unattended run had left in it. The two single-key
    # questions already answer themselves when a selection was named, but
    # this one still waited for Enter — and on the documented path
    # (`DOTFILES_CONFIGS=… curl … | bash`) TTY_IN is a real terminal, so it
    # waited for a keyboard that is not there. Naming what to install is the
    # confirmation; asking again is asking nobody.
    if [ "${UNATTENDED:-0}" -eq 1 ]; then
        echo -e "${C_MAIN}${C_BOLD} ${G_END} ${C_YELLOW}Proceeding${C_RESET} ${C_DIM}— not asked, no one at the keyboard${C_RESET}\n"
        return 0
    fi
    echo -ne "${C_MAIN}${C_BOLD} ${G_END} ${C_YELLOW}Proceed? [Y/n]: ${C_RESET}"
    read -r CONFIRM <"$TTY_IN" || CONFIRM=n    # EOF or a dead terminal is no
    [[ "$CONFIRM" =~ ^[Nn]$ ]] && echo "" && exit 0
    echo ""
}

# Every row of the plan, between its header and the Proceed prompt. Run twice by
# show_plan — the first time only to fill PLAN_REPLACES — so it prints and
# writes nothing else, and asks nothing.
plan_body() {
    local cfgs=("$@")
    local wallpaper_stowed=0
    # Every loop variable below, declared. cfg and step were missed once
    # already; _d and _a were missed the same way and leaked into the global
    # scope, where the install loop's own `for dep in "${DEPS[@]}"` and the
    # apps loop run afterwards with names close enough to be worth not
    # gambling on.
    local cfg step _d _a
    PLAN_REPLACES=()
    PLAN_DROPS_OLDBAK=0

    plan_prereqs

    for cfg in "${cfgs[@]}"; do
        local pkg="${PKG_MAP[$cfg]}"
        local steps=()
        local target

        # ccstatusline has no package on either distro — it is fetched per
        # render by `bunx …@latest`. bun arrives through the curl installer,
        # which puts it outside PATH, so curl_app_installed is what can see it.
        if [[ "$cfg" == "ccstatusline" ]]; then
            if curl_app_installed bun; then
                steps+=("${C_DIM}bun already installed${C_RESET}")
            elif printf '%s\n' "${APPS[@]}" | grep -qx bun; then
                steps+=("${C_YELLOW}install bun${C_RESET} ${C_DIM}(with the applications)${C_RESET}")
            else
                steps+=("${C_YELLOW}needs bun${C_RESET} ${C_DIM}— it will not render without it${C_RESET}")
            fi
        elif [[ "$cfg" == "grub" ]]; then
            # No package. GRUB is already there or this row would not be offered.
            # Another theme is a name change only: its GRUB_THEME line is
            # replaced and remembered, and its files are left where they are.
            grub_plan_rows steps
        elif pkg_installed_snapshot "$pkg"; then
            steps+=("${C_DIM}$pkg already installed$(deb_latest_note "$cfg")${C_RESET}")
        else
            steps+=("${C_YELLOW}install $pkg${C_RESET}")
        fi

        case "$cfg" in
          # One arm for all ten: same target shape (~/.config/<name>/), same
          # backup rules. The ones that differ do so by a line or two at the end.
          # Keep it in step with the install loop's stow_config arm: mpv and
          # fontconfig were missing here, so a real ~/.config/mpv was moved
          # aside (or rm -rf'd in delete mode) with no row in the plan.
          fastfetch|ghostty|kitty|rofi|micro|fresh|ccstatusline|ulauncher|mpv|fontconfig)
            target="$XDG_CONFIG/$cfg"
            # The symlink test comes first for the same reason it does in
            # stow_config: -d follows the link, and what gets moved aside is
            # the link, not whatever it happens to point at.
            if dir_target_conflicts "$target"; then
                plan_dir_diff steps "$target" "$DOTFILES_DIR/$cfg"
                plan_replace_row steps "$target"
                omarchy_row steps "$cfg"
                steps+=("${C_GREEN}stow → ${XDG_SHOWN}/${cfg}/${C_RESET}")
            elif [ -e "$target" ]; then
                steps+=("${C_GREEN}re-stow → ${XDG_SHOWN}/${cfg}/${C_RESET}")
            else
                steps+=("${C_GREEN}stow → ${XDG_SHOWN}/${cfg}/${C_RESET} ${C_DIM}(fresh)${C_RESET}")
            fi
            # needs_wallpaper is what the install loop branches on too, so the
            # plan cannot drift from it the way a second hardcoded list would.
            # The loop calls stow_config "wallpapers" — the same function used
            # for every other config, backup/delete conflict and all — so the
            # plan has to run the same conflict check, not just look for the
            # one filename this repo happens to ship: a user's own real
            # ~/.config/wallpapers (their own photos, none named the same)
            # used to be reported as "already in place" and then deleted or
            # backed up without a word of warning.
            if needs_wallpaper "$cfg" && [ "$wallpaper_stowed" -eq 0 ]; then
                target="$XDG_CONFIG/wallpapers"
                if dir_target_conflicts "$target"; then
                    plan_replace_row steps "$target"
                    steps+=("${C_GREEN}stow → ${XDG_SHOWN}/wallpapers/${C_RESET}")
                elif [ -e "$target" ]; then
                    steps+=("${C_DIM}wallpaper already in place${C_RESET}")
                else
                    steps+=("${C_GREEN}stow wallpapers${C_RESET} ${C_DIM}(fresh)${C_RESET}")
                fi
                wallpaper_stowed=1
            fi
            [[ "$cfg" == "rofi" ]] && steps+=("${C_DIM}launch: rofi -show drun${C_RESET}")
            # The one step that writes outside the stow targets, so the plan has
            # to name it rather than let it happen quietly.
            [[ "$cfg" == "ccstatusline" ]] && \
                steps+=("${C_GREEN}point Claude Code at it${C_RESET} ${C_DIM}(merges statusLine into ~/.claude/settings.json)${C_RESET}")
            if [[ "$cfg" == "ulauncher" ]]; then
                if [ ! -f "$XDG_CONFIG/autostart/ulauncher.desktop" ]; then
                    steps+=("${C_GREEN}enable autostart${C_RESET}")
                else
                    steps+=("${C_DIM}autostart already configured${C_RESET}")
                fi
            fi
            ;;
          bash)
            # This one line really is bash-only, so it stays out here rather
            # than becoming a flag on the helper.
            [ -e "$PRISTINE_BASHRC" ] || [ -e "$PRISTINE_ABSENT" ] \
                || steps+=("${C_YELLOW}keep a pristine copy${C_RESET} ${C_DIM}of .bashrc (once, kept for --restore-bash)${C_RESET}")
            plan_home_file steps "$HOME/.bashrc" " ${C_DIM}(pristine copy still kept)${C_RESET}"
            ;;
          zsh)
            plan_home_file steps "$HOME/.zshrc"
            # The two things the zsh step does outside its stow target, which
            # the plan used to leave out: the login shell, and the hand-off
            # block appended to ~/.bashrc. The same tests the loop makes.
            local _zls _zp
            _zls="$(login_shell_of "$(id -un)")"
            _zp="$(command -v zsh 2>/dev/null)"
            if { [ -n "$_zp" ] && ! same_shell "$_zls" "$_zp"; } \
               || { [ -z "$_zp" ] && [ "${_zls##*/}" != zsh ]; }; then
                if [ "$DISTRO" = nix ]; then
                    [ "${_zls##*/}" = zsh ] \
                        || steps+=("${C_DIM}login shell left to configuration.nix — the run says what to set${C_RESET}")
                else
                    steps+=("${C_GREEN}set login shell → zsh${C_RESET} ${C_DIM}(was ${_zls:-unknown})${C_RESET}")
                fi
            fi
            if zsh_hook_wanted && [ ! -L "$HOME/.bashrc" ] \
               && ! bashrc_hook_range "$HOME/.bashrc" >/dev/null 2>&1; then
                local _zorig=""
                [ -e "$PRISTINE_BASHRC" ] || [ -e "$PRISTINE_ABSENT" ] \
                    || _zorig=" ${C_DIM}(the current one is kept as ~/.bashrc.orig)${C_RESET}"
                steps+=("${C_GREEN}add the bash → zsh hand-off to ~/.bashrc${C_RESET}${_zorig}")
            fi
            # The hand-off hook is never written through a link of the user's.
            [ -L "$HOME/.bashrc" ] && ! is_repo_link "$HOME/.bashrc" && zsh_hook_wanted \
                && steps+=("${C_DIM}no .bashrc fallback hook — ~/.bashrc is your own symlink${C_RESET}")
            ;;
          protonvpn)
            local script="$HOME/scripts/pvpn/pvpn.zsh"
            # The directory above it, when it is a symlink someone else made.
            # The install loop moves that aside now rather than deleting it, so
            # the plan has to say so — it is a directory, not a file, and the
            # row below only ever spoke for pvpn.zsh.
            if [ -L "$HOME/scripts/pvpn" ] && ! is_repo_link "$HOME/scripts/pvpn"; then
                steps+=("${C_DIM}~/scripts/pvpn is your own symlink, not ours${C_RESET}")
                plan_replace_row steps "$HOME/scripts/pvpn"
            fi
            # Anything here that is not ours, symlink or not — backup_file
            # moves a foreign link aside now, and a plan that skipped the row
            # for one promised a backup would not happen.
            if { [ -e "$script" ] || [ -L "$script" ]; } && ! is_repo_link "$script"; then
                plan_replace_row steps "$script"
            fi
            steps+=("${C_GREEN}stow ~/scripts/pvpn/pvpn.zsh${C_RESET}")
            ;;
          starship)
            # Mirrors the three outcomes in the install loop. No backup line
            # here any more: an existing starship.toml is never moved, so
            # promising a .bak we will not take would be worse than silence.
            target="$XDG_CONFIG/starship.toml"
            case "$(starship_state)" in
              ours)  steps+=("${C_ACCENT}re-stow config${C_RESET} ${C_DIM}(unlink + relink)${C_RESET}") ;;
              stock) plan_replace_row steps "$target"
                     steps+=("${C_YELLOW}replaces Omarchy's stock starship.toml${C_RESET} ${C_DIM}— unedited, so it is treated as Omarchy's, not yours${C_RESET}")
                     steps+=("${C_GREEN}stow ${XDG_SHOWN}/starship.toml${C_RESET}") ;;
              keep)  steps+=("${C_DIM}keep your existing starship.toml — ours not installed${C_RESET}") ;;
              *)     steps+=("${C_GREEN}stow ${XDG_SHOWN}/starship.toml${C_RESET} ${C_DIM}(fresh)${C_RESET}") ;;
            esac
            ;;
          git)
            plan_home_file steps "$HOME/.gitconfig"
            ;;
        esac

        echo -e "${C_MAIN}${C_BOLD} ${G_MID}${C_RESET}"
        echo -e "${C_MAIN}${C_BOLD} ${G_MID}  ${C_ACCENT}${C_BOLD}${cfg}${C_RESET}"
        for step in "${steps[@]}"; do
            echo -e "${C_MAIN}${C_BOLD} ${G_MID}    ${C_DIM}${G_DOT}${C_RESET} ${step}"
        done
    done

    # Fonts — installed on every run, so they get their own plan entry
    echo -e "${C_MAIN}${C_BOLD} ${G_MID}${C_RESET}"
    echo -e "${C_MAIN}${C_BOLD} ${G_MID}  ${C_ACCENT}${C_BOLD}fonts${C_RESET}"
    if [ "${#cfgs[@]}" -eq 0 ]; then
        echo -e "${C_MAIN}${C_BOLD} ${G_MID}    ${C_DIM}${G_DOT}${C_RESET} ${C_DIM}skip — no configs selected, nothing asks for them${C_RESET}"
    elif ! configs_beyond_grub "${cfgs[@]}"; then
        echo -e "${C_MAIN}${C_BOLD} ${G_MID}    ${C_DIM}${G_DOT}${C_RESET} ${C_DIM}skip — the GRUB theme brings its own${C_RESET}"
    elif [ "$IS_WSL" -eq 1 ]; then
        echo -e "${C_MAIN}${C_BOLD} ${G_MID}    ${C_DIM}${G_DOT}${C_RESET} ${C_DIM}skip — WSL, install them on Windows${C_RESET}"
    elif [ "$IS_HEADLESS" -eq 1 ]; then
        echo -e "${C_MAIN}${C_BOLD} ${G_MID}    ${C_DIM}${G_DOT}${C_RESET} ${C_DIM}skip — no display server${C_RESET}"
    else
        if font_installed; then
            echo -e "${C_MAIN}${C_BOLD} ${G_MID}    ${C_DIM}${G_DOT}${C_RESET} ${C_DIM}JetBrainsMono Nerd Font already installed${C_RESET}"
        else
            echo -e "${C_MAIN}${C_BOLD} ${G_MID}    ${C_DIM}${G_DOT}${C_RESET} ${C_YELLOW}install JetBrainsMono Nerd Font${C_RESET}"
        fi
        if maple_font_installed; then
            echo -e "${C_MAIN}${C_BOLD} ${G_MID}    ${C_DIM}${G_DOT}${C_RESET} ${C_DIM}Maple Mono already installed${C_RESET}"
        else
            echo -e "${C_MAIN}${C_BOLD} ${G_MID}    ${C_DIM}${G_DOT}${C_RESET} ${C_YELLOW}install Maple Mono${C_RESET}"
        fi
    fi

    # Dep tools section
    if [ "${#DEPS[@]}" -gt 0 ]; then
        echo -e "${C_MAIN}${C_BOLD} ${G_MID}${C_RESET}"
        echo -e "${C_MAIN}${C_BOLD} ${G_MID}  ${C_ACCENT}${C_BOLD}dep tools${C_RESET}"
        for _d in "${DEPS[@]}"; do
            if pkg_installed_snapshot "${RESOLVED_DEP_PKG[$_d]}"; then
                echo -e "${C_MAIN}${C_BOLD} ${G_MID}    ${C_DIM}${G_DOT}${C_RESET} ${C_DIM}${_d} already installed$(deb_latest_note "$_d")${C_RESET}"
            else
                echo -e "${C_MAIN}${C_BOLD} ${G_MID}    ${C_DIM}${G_DOT}${C_RESET} ${C_YELLOW}install ${_d}${C_RESET}"
            fi
            plan_side_config "$_d"
        done
    fi

    # Applications section
    if [ "${#APPS[@]}" -gt 0 ]; then
        echo -e "${C_MAIN}${C_BOLD} ${G_MID}${C_RESET}"
        echo -e "${C_MAIN}${C_BOLD} ${G_MID}  ${C_ACCENT}${C_BOLD}applications${C_RESET}"
        for _a in "${APPS[@]}"; do
            local _lbl="${APP_LABEL[$_a]}"
            local _type="${RESOLVED_APP_TYPE[$_a]}"
            if [[ "$_type" == "curl" ]]; then
                local _bin="${APP_BIN[$_a]:-}"
                if curl_app_installed "$_bin"; then
                    # The package arm below already discloses "will update".
                    # This one said only "already installed" for apps that are
                    # about to have `claude update` (or a whole reinstall) run
                    # on them — the plan's one job is that there are no
                    # surprises after Proceed.
                    local _how="already installed"
                    if [ -n "${APP_UPDATE[$_a]+x}" ]; then
                        if [ -n "${APP_UPDATE[$_a]}" ]; then
                            _how="already installed — will update (${APP_UPDATE[$_a]})"
                        else
                            _how="already installed — installer runs again to update"
                        fi
                    fi
                    [ "$_a" = uv ] && _how="already installed — will update (uv self update)"
                    echo -e "${C_MAIN}${C_BOLD} ${G_MID}    ${C_DIM}${G_DOT}${C_RESET} ${C_DIM}${_lbl} ${_how}${C_RESET}"
                else
                    local _pre=""
                    [ "$_a" = pi-cli ] && pi_node_plan _pre
                    echo -e "${C_MAIN}${C_BOLD} ${G_MID}    ${C_DIM}${G_DOT}${C_RESET} ${C_YELLOW}install ${_lbl}${C_RESET} ${C_DIM}(curl${_pre:+; ${_pre}})${C_RESET}"
                fi
            else
                local _pkg="${RESOLVED_APP_PKG[$_a]}"
                if pkg_installed_snapshot "$_pkg"; then
                    echo -e "${C_MAIN}${C_BOLD} ${G_MID}    ${C_DIM}${G_DOT}${C_RESET} ${C_DIM}${_lbl} already installed — will update${C_RESET}"
                else
                    echo -e "${C_MAIN}${C_BOLD} ${G_MID}    ${C_DIM}${G_DOT}${C_RESET} ${C_YELLOW}install ${_lbl}${C_RESET}"
                fi
            fi
            plan_side_config "$_a"
        done
        # Step 5c½ fires on either trigger, so picking Claude Code alone
        # still writes to ~/.claude/settings.json. Only the ccstatusline config
        # said so, which left the apps-only path editing a file the plan never
        # named — the one thing this section exists to prevent.
        if printf '%s\n' "${APPS[@]}" | grep -qx claude-code \
           && ! printf '%s\n' "${cfgs[@]}" | grep -qx ccstatusline; then
            # The config pulls bun in; the app alone does not, and the line it
            # writes runs through bunx, so without bun it renders blank.
            local _nobun=""
            curl_app_installed bun || printf '%s\n' "${APPS[@]}" | grep -qx bun \
                || _nobun=" ${C_YELLOW}— needs bun, which is not selected: blank until it is installed${C_RESET}"
            echo -e "${C_MAIN}${C_BOLD} ${G_MID}    ${C_DIM}${G_DOT}${C_RESET} ${C_GREEN}point Claude Code at ccstatusline${C_RESET} ${C_DIM}(merges statusLine into ~/.claude/settings.json)${C_RESET}${_nobun}"
        fi
    fi

    if omarchy_wt_wanted; then
        echo -e "${C_MAIN}${C_BOLD} ${G_MID}${C_RESET}"
        echo -e "${C_MAIN}${C_BOLD} ${G_MID}  ${C_ACCENT}${C_BOLD}omarchy${C_RESET}"
        echo -e "${C_MAIN}${C_BOLD} ${G_MID}    ${C_DIM}${G_DOT}${C_RESET} ${C_YELLOW}${OMARCHY_WT_MSG}${C_RESET}"
    fi

    if [ "$STRIP_REPO" -eq 1 ]; then
        echo -e "${C_MAIN}${C_BOLD} ${G_MID}${C_RESET}"
        echo -e "${C_MAIN}${C_BOLD} ${G_MID}  ${C_ACCENT}${C_BOLD}repo traces${C_RESET}"
        private_preview
        echo -e "${C_MAIN}${C_BOLD} ${G_MID}    ${C_DIM}${G_DOT}${C_RESET} ${C_DIM}runs last; configs keep working and install.sh stays${C_RESET}"
    fi
}

# ── Restore bash ─────────────────────────────────────────────────────────────
# Undoes what selecting zsh did: the hand-off hook, the stowed rc files, and
# the login shell. Everything it needs already exists by this point in the
# script (TTY_IN, colours, same_shell, the bashrc_* helpers), and everything it
# must not trigger — the privacy and backup prompts, the menus, the install
# loop — comes after.
restore_bash() {
    local rc="$HOME/.bashrc" steps=() ans bash_path new_shell
    local current_shell target_user
    # Any error below sets this. Without it the function printed "bash
    # restored" and returned 0 after every possible failure, so
    # `install.sh --restore-bash && echo ok` always said ok.
    local _rb_failed=0
    target_user="$(id -un)"
    current_shell="$(login_shell_of "$target_user")"
    bash_path="$(command -v bash 2>/dev/null)"

    echo -e "${C_MAIN}${C_BOLD} ${G_TOP} ${G_INFO} Restore bash${C_RESET}"

    # ── survey, no writes ──
    local has_hook=0 hook_state=""
    if bashrc_hook_range "$rc" >/dev/null 2>&1; then
        has_hook=1; steps+=("${C_YELLOW}remove${C_RESET} ${C_DIM}the zsh hand-off block from ~/.bashrc${C_RESET}")
    elif [ "$?" = 2 ]; then
        hook_state="malformed"
        steps+=("${C_RED}skip${C_RESET} ${C_DIM}~/.bashrc hook block is hand-edited — left for you${C_RESET}")
    fi

    # Decide against the real file, not the symlink. `-e "$rc"` follows a stow
    # link into the checkout and reports the repo's own rc as "an existing
    # bashrc", which is how this used to unstow the bash config and then
    # immediately stow it straight back — or, with no pristine copy, unstow it
    # and leave the user with no ~/.bashrc at all while printing success.
    local bashrc_action="" stowed_bash=0 rc_keep=0
    is_repo_link "$rc" && stowed_bash=1
    if [ -e "$PRISTINE_BASHRC" ] && [ -L "$rc" ] && [ "$stowed_bash" = 0 ]; then
        # The user's own link (a sync folder, their own dotfiles repo). cp
        # writes through it and replaces the file it points at; the hook, if
        # an older version put one there, still comes out below.
        steps+=("${C_DIM}leave ~/.bashrc alone — it is your own symlink, not ours${C_RESET}")
    elif [ -e "$PRISTINE_BASHRC" ]; then
        bashrc_action="restore"
        steps+=("${C_GREEN}restore${C_RESET} ${C_DIM}~/.bashrc from the copy kept before the first run${C_RESET}")
        # Anything written to ~/.bashrc since the first run would be gone
        # with no .bak. Compared hook-free, since the hook is ours to drop.
        if [ "$stowed_bash" = 0 ] && [ -f "$rc" ] && bashrc_changed_since_pristine "$rc"; then
            rc_keep=1
            steps+=("${C_GREEN}keep${C_RESET} ${C_DIM}the current ~/.bashrc as ~/.bashrc.bak — it has changed since${C_RESET}")
        fi
    elif [ -e "$PRISTINE_ABSENT" ] || [ "$stowed_bash" = 1 ] || [ ! -e "$rc" ]; then
        bashrc_action="repo"
        if [ "$stowed_bash" = 1 ]; then
            steps+=("${C_GREEN}keep${C_RESET} ${C_DIM}the stowed bash/.bashrc — no earlier ~/.bashrc was ever saved${C_RESET}")
        else
            steps+=("${C_GREEN}install${C_RESET} ${C_DIM}bash/.bashrc — there was no ~/.bashrc to restore${C_RESET}")
        fi
    fi
    # Only worth unstowing if something else is going to take its place.
    [ "$stowed_bash" = 1 ] && [ "$bashrc_action" = "restore" ] \
        && steps+=("${C_YELLOW}unstow${C_RESET} ${C_DIM}the bash config so ~/.bashrc is a real file again${C_RESET}")

    # is_repo_link, not a bare -L. This is the undo command, so it is the last
    # place that should take a link it did not make: someone who tried this repo
    # and went back to their own ~/.zshrc symlink had it rm'd with no .bak and
    # nothing said. The starship branch below already guarded on the target;
    # this one did not, and the two sat four lines apart.
    local zsh_action=""
    if is_repo_link "$HOME/.zshrc"; then
        zsh_action="unstow"
        steps+=("${C_YELLOW}unstow${C_RESET} ${C_DIM}~/.zshrc${C_RESET}")
        { [ -e "$HOME/.zshrc.bak" ] || [ -L "$HOME/.zshrc.bak" ]; } && steps+=("${C_GREEN}restore${C_RESET} ${C_DIM}~/.zshrc.bak → ~/.zshrc${C_RESET}")
    elif [ -L "$HOME/.zshrc" ]; then
        steps+=("${C_DIM}leave ~/.zshrc alone — it is your own symlink, not ours${C_RESET}")
    fi

    # The same test, by the same name now: this was is_repo_link written out by
    # hand, which is how the two drifted apart in the first place.
    local st="$XDG_CONFIG/starship.toml" st_action=""
    if is_repo_link "$st"; then
        st_action="unstow"
        steps+=("${C_YELLOW}unstow${C_RESET} ${C_DIM}${XDG_SHOWN}/starship.toml${C_RESET}")
        { [ -e "${st}.bak" ] || [ -L "${st}.bak" ]; } && steps+=("${C_GREEN}restore${C_RESET} ${C_DIM}starship.toml.bak → starship.toml${C_RESET}")
    fi

    local shell_action=""
    if [ -z "$bash_path" ]; then
        steps+=("${C_RED}skip${C_RESET} ${C_DIM}no bash on PATH — login shell left alone${C_RESET}")
    elif [ "$DISTRO" = nix ]; then
        # configuration.nix owns it, and the install never changed it here.
        [ "${current_shell##*/}" = bash ] \
            || steps+=("${C_DIM}login shell is configuration.nix's: drop users.users.${target_user}.shell there${C_RESET}")
    elif same_shell "$current_shell" "$bash_path"; then
        steps+=("${C_DIM}login shell is already bash${C_RESET}")
    else
        shell_action="change"
        steps+=("${C_GREEN}set${C_RESET} ${C_DIM}login shell for ${target_user} back to ${bash_path}${C_RESET}")
    fi

    if [ "${#steps[@]}" -eq 0 ]; then
        substep "${C_DIM}Nothing to undo — no hook, no stowed rc, already on bash${C_RESET}"
        success "Already restored"
        return 0
    fi
    local _s
    for _s in "${steps[@]}"; do
        echo -e "${C_MAIN}${C_BOLD} ${G_MID}  ${C_DIM}${G_ARROW}${C_RESET} ${_s}"
    done
    echo -e "${C_MAIN}${C_BOLD} ${G_MID}  ${C_DIM}${G_DOT}${C_RESET} ${C_DIM}the pristine copy is kept, so this can be re-run${C_RESET}"

    if [ "$DRY_RUN" -eq 1 ]; then
        echo -e "${C_MAIN}${C_BOLD} ${G_END} ${C_DIM}dry run — nothing changed${C_RESET}\n"
        return 0
    fi
    echo -ne "${C_MAIN}${C_BOLD} ${G_END} ${C_YELLOW}Proceed? [Y/n]: ${C_RESET}"
    read -r ans <"$TTY_IN" || ans=n
    [[ "$ans" =~ ^[Nn]$ ]] && { echo ""; return 0; }
    echo ""

    # ── act ──
    # Order matters and is not negotiable: ~/.bashrc is made good BEFORE the
    # login shell moves to it. The other way round, a failure between the two
    # leaves you logging into a bash whose rc still execs a zsh that may no
    # longer be there — unrecoverable over SSH without a console.
    info "Restoring bash..."
    snapshot_bashrc >/dev/null 2>&1 || true   # first run here may be a restore

    # Unstow only when a pristine copy is going to replace it. Otherwise the
    # stowed rc *is* the best bash config on the machine and removing it would
    # be a downgrade, not a restore.
    if [ "$stowed_bash" = 1 ] && [ "$bashrc_action" = "restore" ]; then
        stow --target "$HOME" --dir "$DOTFILES_DIR" -D bash &>/dev/null 2>&1 || true
        [ -L "$rc" ] && rm -f "$rc"
        substep "Unstowed the bash config"
    fi

    # Not a bare ! -L: ensure_zsh_autoexec writes through the user's own link,
    # so the block has to come out the same way; only ours is refused.
    if [ "$has_hook" = 1 ] && [ -f "$rc" ] && ! is_repo_link "$rc"; then
        if bashrc_hook_strip_to "$rc" "$rc"; then
            substep "Removed the zsh hand-off block from ${C_ACCENT}~/.bashrc${C_RESET}"
        else
            error "Could not edit ~/.bashrc — remove the hook block by hand"
            _rb_failed=1
        fi
    elif [ "$hook_state" = "malformed" ]; then
        substep "${C_YELLOW}Left the hand-edited hook block in ~/.bashrc alone${C_RESET}"
    fi

    case "$bashrc_action" in
      restore)
        # backup, not BACKUP_MODE: the one thing a restore must not do is
        # lose the newer copy it is replacing.
        if [ "$rc_keep" = 1 ] && [ -f "$rc" ] && [ ! -L "$rc" ]; then
            BACKUP_MODE=backup backup_file "$rc"
        fi
        if cp -p "$PRISTINE_BASHRC" "$rc" 2>/dev/null; then
            substep "Restored ${C_ACCENT}~/.bashrc${C_RESET} ${C_DIM}from the pristine copy${C_RESET}"
        else
            error "Could not write ~/.bashrc"
            _rb_failed=1
        fi ;;
      repo)
        if [ "$stowed_bash" = 1 ]; then
            substep "${C_DIM}~/.bashrc already is the stowed bash config — left in place${C_RESET}"
        elif [ ! -f "$DOTFILES_DIR/bash/.bashrc" ]; then
            error "bash/.bashrc is missing from the checkout — nothing to install"
            _rb_failed=1
        else
            # Stripping the hook leaves the file the installer created to hold
            # it — one newline. stow refuses to link over a real file, so that
            # leftover has to go first or the restore ends with a 1-byte
            # ~/.bashrc and no config at all.
            if [ -e "$rc" ] && [ ! -L "$rc" ]; then
                if [ -s "$rc" ] && grep -qv '^[[:space:]]*$' "$rc" 2>/dev/null; then
                    backup_file "$rc"          # real content: keep it
                else
                    rm -f "$rc"                # only what we created; drop it
                fi
            fi
            if stow_home "bash"; then
                substep "Installed ${C_ACCENT}bash/.bashrc${C_RESET} ${C_DIM}(there was no original)${C_RESET}"
            else
                error "Could not install bash/.bashrc — ~/.bashrc may be missing"
                _rb_failed=1
            fi
        fi ;;
    esac

    if [ "$zsh_action" = "unstow" ]; then
        stow --target "$HOME" --dir "$DOTFILES_DIR" -D zsh &>/dev/null 2>&1 || true
        [ -L "$HOME/.zshrc" ] && rm -f "$HOME/.zshrc"
        substep "Unstowed ${C_ACCENT}~/.zshrc${C_RESET}"
        if { [ -e "$HOME/.zshrc.bak" ] || [ -L "$HOME/.zshrc.bak" ]; } && [ ! -e "$HOME/.zshrc" ]; then
            mv "$HOME/.zshrc.bak" "$HOME/.zshrc" && substep "Restored ${C_ACCENT}~/.zshrc${C_RESET} from .bak"
        fi
    fi

    if [ "$st_action" = "unstow" ]; then
        stow --target "$XDG_CONFIG" --dir "$DOTFILES_DIR" -D starship &>/dev/null 2>&1 || true
        [ -L "$st" ] && rm -f "$st"
        substep "Unstowed ${C_ACCENT}${XDG_SHOWN}/starship.toml${C_RESET}"
        if { [ -e "${st}.bak" ] || [ -L "${st}.bak" ]; } && [ ! -e "$st" ]; then
            mv "${st}.bak" "$st" && substep "Restored ${C_ACCENT}starship.toml${C_RESET} from .bak"
        fi
    fi

    # Login shell last, and verified by reading /etc/passwd back rather than
    # trusting chsh's exit code — chsh can exit 0 having changed nothing.
    if [ "$shell_action" = "change" ]; then
        # An empty path here would run `chsh -s "" user` and blank the field.
        if [ -z "$bash_path" ]; then
            error "No bash on PATH — leaving the login shell alone"
            _rb_failed=1
        else
            grep -qxs "$bash_path" /etc/shells \
                || echo "$bash_path" | sudo tee -a /etc/shells &>/dev/null
            sudo chsh -s "$bash_path" "$target_user" </dev/null &>/dev/null || true
            if ! same_shell "$(login_shell_of "$target_user")" "$bash_path"; then
                sudo usermod -s "$bash_path" "$target_user" </dev/null &>/dev/null || true
            fi
            new_shell="$(login_shell_of "$target_user")"
            if same_shell "$new_shell" "$bash_path"; then
                substep "${C_GREEN}Login shell for ${target_user} is now ${bash_path}${C_RESET}"
            else
                error "Login shell unchanged — still ${new_shell:-unknown}"
                substep "To fix it by hand: ${C_ACCENT}sudo usermod -s ${bash_path} ${target_user}${C_RESET}"
                _rb_failed=1
            fi
        fi
    fi

    substep "${C_DIM}Switch this session now with: ${C_ACCENT}exec bash -l${C_RESET}"
    if [ -n "${SSH_CONNECTION:-}${SSH_TTY:-}${SSH_CLIENT:-}" ]; then
        substep "${C_DIM}On SSH the new shell applies to new logins; if reconnecting still${C_RESET}"
        substep "${C_DIM}gives you zsh, your client is reusing a multiplexed connection.${C_RESET}"
    fi
    if [ "$_rb_failed" -ne 0 ]; then
        error "Restore finished with errors — see above"
        return 1
    fi
    success "bash restored"
    return 0
}

# ── Backups this installer left behind ───────────────────────────────────────
# Two generations are kept per target and nothing ever removed them, so a
# machine re-run a few times accumulates a .bak and a .old.bak for every config
# with no way to see them short of ls-ing six directories. Enumerated from the
# same arrays the installer stows from, so a new config is covered by being
# added there.
#
# The pristine copies are deliberately NOT in this list. ~/.bashrc.orig is the
# only record of the rc file before we edited it and --restore-bash needs it;
# settings.json.orig is the same promise for Claude Code. Neither is a rotation
# generation and neither is ever pruned.
backup_bases() {
    local n
    for n in "${CONFIGS[@]}"; do
        case "$n" in
            zsh)       printf '%s\n' "$HOME/.zshrc" ;;
            bash)      printf '%s\n' "$HOME/.bashrc" ;;
            git)       printf '%s\n' "$HOME/.gitconfig" ;;
            starship)  printf '%s\n' "$XDG_CONFIG/starship.toml" ;;
            protonvpn) printf '%s\n' "$HOME/scripts/pvpn" "$HOME/scripts/pvpn/pvpn.zsh" ;;
            grub)      ;;
            *)         printf '%s\n' "$XDG_CONFIG/$n" ;;
        esac
    done
    for n in "${DEP_HAS_CONFIG[@]}" "${APP_HAS_CONFIG[@]}"; do printf '%s\n' "$XDG_CONFIG/$(side_config_dir "$n")"; done
    printf '%s\n' "$XDG_CONFIG/wallpapers"
}

# du on a symlink reports the link, not the target, which is the honest answer
# here: what pruning frees is this path, not whatever it points at.
_bk_size() { du -shx "$1" 2>/dev/null | cut -f1; }

backups_report() {              # backups_report <list|prune>
    local mode="$1" base b o shown=0 pruned=0 freed _bs
    echo -e "${C_MAIN}${C_BOLD} ${G_TOP} ${G_INFO} Backups${C_RESET}"
    while IFS= read -r base; do
        for b in "${base}.bak" "${base}.old.bak"; do
            # -L as well as -e: a .bak that is itself a broken symlink is
            # invisible to -e, and it is still a file taking up a name.
            { [ -e "$b" ] || [ -L "$b" ]; } || continue
            shown=$(( shown + 1 ))
            home_shown _bs "$b"
            substep "${C_DIM}$(_bk_size "$b")${C_RESET}  ${_bs}"
        done
    done < <(backup_bases)

    if [ "$shown" -eq 0 ]; then
        substep "${C_DIM}None — nothing this installer backed up is still around${C_RESET}"
        success "Nothing to do"
        return 0
    fi

    if [ "$mode" != prune ]; then
        substep "${C_DIM}Restore one with: ${C_ACCENT}mv <path>.bak <path>${C_RESET}"
        substep "${C_DIM}Drop the older generation of each with: ${C_ACCENT}install.sh --backups=prune${C_RESET}"
        success "${shown} found"
        return 0
    fi

    # Only .old.bak. The .bak generation is the one a restore actually reaches
    # for, and deleting both on a single flag is the kind of surprise this
    # whole script is written to avoid.
    echo -e "${C_MAIN}${C_BOLD} ${G_MID}${C_RESET}"
    substep "${C_YELLOW}Prune removes only the .old.bak generation — .bak is kept${C_RESET}"
    if [ "$DRY_RUN" -eq 1 ]; then
        while IFS= read -r base; do
            o="${base}.old.bak"
            { [ -e "$o" ] || [ -L "$o" ]; } || continue
            home_shown _bs "$o"
            substep "${C_RED}would delete${C_RESET} ${C_DIM}${_bs}${C_RESET}"
        done < <(backup_bases)
        success "Dry run — nothing removed"
        return 0
    fi
    # Always asked — same reason as uninstall_run's prompt.
    echo -ne "${C_MAIN}${C_BOLD} ${G_MID}  ${C_YELLOW}Delete every .old.bak above? [y/N]: ${C_RESET}"
    local ans; read -r ans <"$TTY_IN"
    [[ "$ans" =~ ^[Yy]$ ]] || { substep "${C_DIM}Left alone${C_RESET}"; success "Nothing removed"; return 0; }
    while IFS= read -r base; do
        o="${base}.old.bak"
        { [ -e "$o" ] || [ -L "$o" ]; } || continue
        freed="$(_bk_size "$o")"
        home_shown _bs "$o"
        if rm -rf "$o"; then
            pruned=$(( pruned + 1 ))
            substep "Deleted ${C_DIM}${_bs}${C_RESET} ${C_DIM}(${freed})${C_RESET}"
        else
            substep "${C_YELLOW}Could not delete ${_bs}${C_RESET}"
        fi
    done < <(backup_bases)
    success "Pruned ${pruned}"
    return 0
}

# --configs / --tools / --apps: name what you want and no menu is drawn at all.
# Unknown names are an error rather than a silent omission — a typo in an
# unattended run would otherwise look like a successful install of nothing.
# Defined up here, above the run-alone short-circuits: --uninstall=LIST calls
# it too, and down beside the menus it did not exist yet when that ran —
# "command not found", then "Already uninstalled", for every named list.
menu_from_flags() {
    local -n _out=$1; local -n _pool=$2
    local raw=$3 what=$4 name found item have sec=$5
    [ "$raw" = "-" ] && return 0
    if [ "$raw" = "all" ]; then _out=("${_pool[@]}"); return 0; fi
    # "installed" is what an update run means: take what is already on this
    # machine and leave the rest alone. The menu has had this as ctrl-u since
    # it was written; without it here there was no way to say it unattended,
    # which is the only place an update run actually happens.
    if [ "$raw" = "installed" ]; then
        scan_installed_pkgs
        for item in "${_pool[@]}"; do
            if [ "$sec" = dotfiles ]; then   # same meaning as the menu's ctrl-u
                [ "$(config_state "$item")" = linked ] && _out+=("$item")
            else
                item_installed "$(item_probe "$sec" "$item")" && _out+=("$item")
            fi
        done
        return 0
    fi
    # read -ra, not an unquoted expansion: `--apps=*` must not glob the cwd.
    local -a names
    IFS=', ' read -ra names <<< "$raw"
    for name in "${names[@]}"; do
        # A name repeated in the list — `--configs=zsh,zsh`, or a shell that
        # expanded something twice — used to be installed twice and counted
        # twice in the summary. Accepted, taken once.
        have=0
        for item in "${_out[@]}"; do
            [ "$item" = "$name" ] && { have=1; break; }
        done
        [ "$have" -eq 1 ] && continue
        found=0
        for item in "${_pool[@]}"; do
            [ "$item" = "$name" ] && { _out+=("$name"); found=1; break; }
        done
        if [ "$found" -eq 0 ]; then
            error "Unknown ${what}: ${C_RED}${name}${C_RESET}"
            substep "${C_DIM}available: ${_pool[*]}${C_RESET}"
            exit 2
        fi
    done
}

# ── Uninstall: unstow what we stowed, put back what we moved ─────────────────
# The counterpart to the install loop, and it follows the same one rule the
# whole script is built on: is_repo_link decides what is ours. Ours is
# unstowed; anything else at the same path is left exactly where it is, said
# out loud, and never counted as removed.
#
# It removes no packages. "Uninstall the configs" and "remove bat, eza, zsh and
# thirty applications from this machine" are different decisions, and a flag
# that quietly made the second one is not something you could take back.
# --restore-bash is still the thing that moves the login shell; this leaves it
# alone, and says so when it finds zsh still set.
uninstall_target() {            # uninstall_target <cfg> — prints the path it owns
    case "$1" in
        zsh)       printf '%s' "$HOME/.zshrc" ;;
        bash)      printf '%s' "$HOME/.bashrc" ;;
        git)       printf '%s' "$HOME/.gitconfig" ;;
        starship)  printf '%s' "$XDG_CONFIG/starship.toml" ;;
        protonvpn) printf '%s' "$HOME/scripts/pvpn/pvpn.zsh" ;;
        grub)      printf '%s' "$(grub_theme_file)" ;;
        *)         printf '%s' "$XDG_CONFIG/$(side_config_dir "$1")" ;;
    esac
}

# stow package name and target dir differ per config, exactly as they do in the
# install loop. One place, so the two cannot drift.
uninstall_stow_args() {         # uninstall_stow_args <cfg> — prints "<target-dir> <pkg>"
    case "$1" in
        zsh|bash|git) printf '%s %s' "$HOME" "$1" ;;
        starship)     printf '%s %s' "$XDG_CONFIG" starship ;;
        protonvpn)    printf '%s %s' "$HOME/scripts/pvpn" proton-vpn ;;
        *)            local d; d="$(side_config_dir "$1")"
                      printf '%s %s' "$XDG_CONFIG/$d" "$d" ;;
    esac
}

# True when this config still has at least one of our symlinks in place. For a
# single-file config that is is_repo_link on the file; for a directory it is
# any entry inside pointing back into the checkout — the directory itself is
# real, stow only links the files in it.
uninstall_is_ours() {           # uninstall_is_ours <cfg>
    if [ "$1" = grub ]; then
        grub_cmd owned
        return
    fi
    local t; t="$(uninstall_target "$1")"
    is_repo_link "$t" && return 0
    [ -d "$t" ] || return 1
    local f
    while IFS= read -r f; do is_repo_link "$f" && return 0; done \
        < <(find "$t" -maxdepth 1 -type l 2>/dev/null)
    return 1
}

uninstall_run() {
    local list=() cfg t ts dir pkg bak removed=() skipped=() restored=() failed=()
    # Every config plus the tools and apps that carry one and the wallpapers
    # directory, which the install loop stows as a side effect of
    # ghostty/kitty and which nothing else would ever take back out. One pool
    # for both forms: a bare --uninstall unstowed tmux while --uninstall=tmux
    # was refused as an unknown config.
    local pool=("${CONFIGS[@]}" "${DEP_HAS_CONFIG[@]}" "${APP_HAS_CONFIG[@]}" wallpapers)
    if [ -n "$PICK_UNINSTALL" ]; then
        menu_from_flags list pool "$PICK_UNINSTALL" "config" dotfiles
    else
        list=("${pool[@]}")
    fi

    echo -e "${C_MAIN}${C_BOLD} ${G_TOP} ${G_INFO} Uninstall${C_RESET}"
    local plan=()
    for cfg in "${list[@]}"; do
        if [ "$cfg" = grub ]; then
            if uninstall_is_ours "$cfg"; then
                plan+=("$cfg")
                echo -e "${C_MAIN}${C_BOLD} ${G_MID}  ${C_YELLOW}remove${C_RESET} ${C_DIM}the GRUB theme: $(grub_uninstall_row)${C_RESET}"
            fi
            continue
        fi
        t="$(uninstall_target "$cfg")"
        bak="${t}.bak"
        home_shown ts "$t"
        if uninstall_is_ours "$cfg"; then
            plan+=("$cfg")
            echo -e "${C_MAIN}${C_BOLD} ${G_MID}  ${C_YELLOW}unstow${C_RESET} ${C_DIM}${ts}${C_RESET}"
            { [ -e "$bak" ] || [ -L "$bak" ]; } && \
                echo -e "${C_MAIN}${C_BOLD} ${G_MID}    ${C_GREEN}restore${C_RESET} ${C_DIM}${t##*/}.bak → ${t##*/}${C_RESET}"
        elif [ -e "$t" ] || [ -L "$t" ]; then
            echo -e "${C_MAIN}${C_BOLD} ${G_MID}  ${C_DIM}leave  ${ts} — not ours${C_RESET}"
        fi
    done
    if [ "${#plan[@]}" -eq 0 ]; then
        substep "${C_DIM}Nothing of ours is stowed — nothing to undo${C_RESET}"
        success "Already uninstalled"
        return 0
    fi
    echo -e "${C_MAIN}${C_BOLD} ${G_MID}${C_RESET}"
    substep "${C_DIM}Packages are left installed — this only undoes the stowing${C_RESET}"
    substep "${C_DIM}The login shell is --restore-bash's job, not this one${C_RESET}"

    if [ "$DRY_RUN" -eq 1 ]; then
        echo -e "${C_MAIN}${C_BOLD} ${G_END} ${C_YELLOW}[dry run] No changes made.${C_RESET}\n"
        return 0
    fi
    # Always asked, like --restore-bash. UNATTENDED only ever came from
    # --configs/--tools/--apps, which this mode announces it ignores — and an
    # ignored flag was still skipping the one question that defaults to no.
    echo -ne "${C_MAIN}${C_BOLD} ${G_END} ${C_YELLOW}Proceed? [y/N]: ${C_RESET}"
    local ans; read -r ans <"$TTY_IN"
    [[ "$ans" =~ ^[Yy]$ ]] || { echo ""; substep "${C_DIM}Cancelled${C_RESET}"; return 0; }
    echo ""

    info "Unstowing..."
    for cfg in "${plan[@]}"; do
        if [ "$cfg" = grub ]; then
            if remove_grub_theme; then
                removed+=("$cfg")
                substep "Removed the ${C_ACCENT}GRUB theme${C_RESET}"
            else
                failed+=("$cfg")
                substep "${C_YELLOW}Could not remove the GRUB theme${C_RESET}"
            fi
            continue
        fi
        read -r dir pkg <<< "$(uninstall_stow_args "$cfg")"
        t="$(uninstall_target "$cfg")"
        bak="${t}.bak"
        stow --target "$dir" --dir "$DOTFILES_DIR" -D "$pkg" &>/dev/null 2>&1 || true
        # stow -D leaves a link it did not recognise; ours goes either way,
        # and is_repo_link is what "ours" means here as everywhere else.
        is_repo_link "$t" && rm -f "$t"
        # An emptied directory is ours to remove — rmdir refuses if anything
        # the user put there is still inside, which is the behaviour wanted.
        [ -d "$t" ] && rmdir "$t" 2>/dev/null
        if [ -e "$t" ] || [ -L "$t" ]; then
            skipped+=("$cfg")
            home_shown ts "$t"
            if [ -d "$t" ]; then
                substep "Unstowed ${C_ACCENT}${cfg}${C_RESET} ${C_DIM}— our links are gone; only your own files remain in ${ts}, so no .bak was put back${C_RESET}"
            else
                substep "${C_YELLOW}${cfg}${C_RESET} ${C_DIM}— something is still at ${ts}, left alone${C_RESET}"
            fi
            continue
        fi
        removed+=("$cfg")
        if { [ -e "$bak" ] || [ -L "$bak" ]; }; then
            if mv "$bak" "$t"; then
                restored+=("$cfg")
                substep "Unstowed ${C_ACCENT}${cfg}${C_RESET}, restored ${C_DIM}${t##*/}.bak${C_RESET}"
            else
                failed+=("$cfg")
                substep "${C_YELLOW}Unstowed ${cfg} but could not restore its .bak${C_RESET}"
            fi
        else
            substep "Unstowed ${C_ACCENT}${cfg}${C_RESET}"
        fi
    done

    echo -e "${C_MAIN}${C_BOLD} ${G_MID}${C_RESET}"
    [ "${#removed[@]}"  -gt 0 ] && substep "Unstowed (${#removed[@]}): ${C_DIM}$(join_list "${removed[@]}")${C_RESET}"
    [ "${#restored[@]}" -gt 0 ] && substep "Restored from .bak (${#restored[@]}): ${C_DIM}$(join_list "${restored[@]}")${C_RESET}"
    [ "${#skipped[@]}"  -gt 0 ] && substep "${C_YELLOW}Unstowed, your own files left in place (${#skipped[@]}): $(join_list "${skipped[@]}")${C_RESET}"
    # A .bak that would not move is the one outcome worth a non-zero exit: the
    # config is gone and the thing meant to replace it is not there.
    if [ "${#failed[@]}" -gt 0 ]; then
        error "Could not restore: ${C_RED}$(join_list "${failed[@]}")${C_RESET}"
        return 1
    fi
    success "Uninstalled"
    return 0
}

# ── The names --configs/--tools/--apps take ──────────────────────────────────
# Printed for the machine it is printed on: the arrays are already distro- and
# headless-filtered by now, so a Debian VPS lists exactly what a Debian VPS can
# install — which the README's one static list cannot do. Only the plain names
# and labels are padded, never a description: printf pads by bytes and the
# descriptions carry Nerd Font glyphs, the same rule the menu lives by.
list_items() {
    local n
    printf '%s\n' "${C_ACCENT}Configs${C_RESET} ${C_DIM}--configs=${C_RESET}"
    for n in "${CONFIGS[@]}"; do
        printf '  %-14s %s\n' "$n" "${CONFIG_DESC[$n]:-}"
    done
    printf '\n%s\n' "${C_ACCENT}Tools${C_RESET} ${C_DIM}--tools=${C_RESET}"
    for n in "${DEPS_LIST[@]}"; do
        printf '  %-14s %s\n' "$n" "${DEP_DESC[$n]:-}"
    done
    # Under the same headings as the menu's apps tab. A heading is indented one
    # space, not two: a two-space line is a name, which is how the suite (and
    # anyone grepping this) tells the two apart.
    local g ng
    printf '\n%s\n' "${C_ACCENT}Apps${C_RESET} ${C_DIM}--apps=${C_RESET}"
    for g in "${APP_GROUP_ORDER[@]}" Other; do
        local head=1
        for n in "${APPS_LIST[@]}"; do
            app_group ng "$n"
            [ "$ng" = "$g" ] || continue
            [ "$head" = 1 ] && { printf ' %s\n' "${C_DIM}${g}${C_RESET}"; head=0; }
            printf '  %-16s %-20s %s\n' "$n" "${APP_LABEL[$n]:-}" "${APP_DESC[$n]:-}"
        done
    done
    printf '\n%s\n' "${C_DIM}${#CONFIGS[@]} configs, ${#DEPS_LIST[@]} tools, ${#APPS_LIST[@]} apps on this machine.${C_RESET}"
    printf '%s\n' "${C_DIM}\"all\" and \"installed\" are accepted in place of a list; --porcelain prints this for scripts.${C_RESET}"
}

# The same three lists, for something that is not a person. One record per
# line, tab-separated, seven fields, never coloured and never padded:
#
#   <section>  <name>  <probe>  <where-or-type>  <flags>  <config-dir>  <how>
#
#   config  kitty        kitty          ~/.config/kitty/  -            kitty  pacman
#   config  zsh          zsh            ~/.zshrc          -            -      pacman
#   tool    fd           fd-find        -                 -            -      apt
#   tool    bat          bat            ~/.config/bat/    hasconfig    bat    pacman
#   app     neovim       neovim         pacman            hasconfig    nvim   pacman
#   app     claude-code  claude         curl              interactive  -      curl <url>
#   var     CURL_APP_PATH  <value>      -                 -            -      -
#
# <probe> is what item_probe would ask about — a package name, or a binary for
# the curl CLIs. <flags> is a comma-separated set, "-" when empty.
# <config-dir> is the directory under $XDG_CONFIG_HOME the entry stows into,
# by name, "-" when it stows none there. It is the sixth field rather than a
# change to the fourth because an app's fourth is its install type, and
# because the name is not always the key: neovim's is nvim. <how> is the
# details pane's "installs" line (item_how): pacman or AUR on Arch, the
# mechanism on apt — free text with spaces, so it is the last field.
# The lists are already distro- and headless-filtered, so this describes the
# machine it runs on, which is the whole reason doctor.sh reads it rather than
# keeping its own copy.
list_porcelain() {
    local n t f c h p=() i=0
    for n in "${CONFIGS[@]}";   do p+=("$(item_probe dotfiles "$n")"); done
    for n in "${DEPS_LIST[@]}"; do p+=("$(item_probe tools "$n")"); done
    for n in "${APPS_LIST[@]}"; do p+=("$(item_probe apps "$n")"); done
    scan_sync_repos "${p[@]}"   # item_how's pacman-or-AUR answer
    for n in "${CONFIGS[@]}"; do
        t="$(config_target "$n")"
        c="-"; [[ "$t" == */ ]] && c="$n"
        item_how h dotfiles "$n" "${p[i]}"
        printf 'config\t%s\t%s\t%s\t-\t%s\t%s\n' "$n" "${p[i++]}" "$t" "$c" "$h"
    done
    for n in "${DEPS_LIST[@]}"; do
        t="-"; f="-"; c="-"
        has_side_config "$n" && { c="$(side_config_dir "$n")"; t="${XDG_SHOWN}/${c}/"; f="hasconfig"; }
        item_how h tools "$n" "${p[i]}"
        printf 'tool\t%s\t%s\t%s\t%s\t%s\t%s\n' "$n" "${p[i++]}" "$t" "$f" "$c" "$h"
    done
    for n in "${APPS_LIST[@]}"; do
        f=""; c="-"
        [ -n "${APP_UPDATE[$n]+x}" ] && f="interactive"
        has_side_config "$n" && { f="${f:+$f,}hasconfig"; c="$(side_config_dir "$n")"; }
        f="${f:--}"
        item_how h apps "$n" "${p[i]}"
        printf 'app\t%s\t%s\t%s\t%s\t%s\t%s\n' "$n" "${p[i++]}" "$(app_type_resolved "$n")" "$f" "$c" "$h"
    done
    printf 'var\tCURL_APP_PATH\t%s\t-\t-\t-\t-\n' "$CURL_APP_PATH"
}

# ─────────────────────────────────────────────────────────────────────────────
# --list answers a question about names, so it short-circuits above even the
# banner: no password prompt, no writes, nothing installed, and nothing on
# stdout but the list itself. --restore-bash needs chsh and cannot short-circuit
# this early, which is why the two sit apart.
if [ "$LIST_ONLY" -eq 1 ]; then
    if [ "$OPT_PORCELAIN" -eq 1 ]; then list_porcelain; else list_items; fi
    exit 0
fi

header

# ── Privileges ────────────────────────────────────────────────────────────────
# VPS and container images normally drop you straight into root, and plenty of
# them ship without sudo at all — 'sudo -v' died with "command not found" before
# the installer did anything. As root, run privileged commands directly. The
# passthrough goes through env so that 'sudo VAR=value cmd' (which sudo parses
# itself) keeps working unchanged at every call site.
#
# This has to run before the --restore-bash short-circuit below, not after it:
# that path needs the root shim as much as the install does. On a root image
# with no sudo, restore_bash's 'sudo chsh' and 'sudo tee /etc/shells' died with
# "command not found", the failures were swallowed by '|| true', and the readback
# reported "Login shell unchanged" — --restore-bash could not restore the login
# shell at all on exactly the images it exists for.
info "Authentication..."
if [ "$(id -u)" -eq 0 ]; then
    # Tell a real root login apart from 'sudo bash install.sh'. Under sudo,
    # $HOME is /root or the caller's home depending on the sudoers policy, so
    # the configs either land in the wrong home or land in the right one owned
    # by root. Both are wrong and neither is obvious later, so stop and explain.
    if [ -n "${SUDO_USER:-}" ]; then
        error "Do not run this through sudo."
        substep "The installer asks for sudo itself, only for the steps that need it."
        substep "Run as your own user instead:   ${C_ACCENT}bash install.sh${C_RESET}"
        substep "Or log in as root properly and run it there — both are supported."
        substep "${C_DIM}(As it stands the configs would be stowed into ${HOME}${C_RESET}"
        substep "${C_DIM} and any files created would be owned by root.)${C_RESET}"
        exit 1
    fi
    IS_ROOT=1
    sudo() { env "$@"; }
    substep "Running as root — sudo not needed"
    success "Ready"
elif [ "$DRY_RUN" -eq 1 ] || [ "$UNINSTALL" -eq 1 ] || [ -n "$BACKUPS_MODE" ]; then
    # A dry run — of the install or of --restore-bash — prints its plan and
    # exits without running a single privileged command: everything up to the
    # plan is read-only, and the bootstrap waits for Proceed. A mode whose
    # contract is "no writes" has no business asking for a root password.
    #
    # --uninstall and --backups are here for a stronger reason: everything they
    # touch is under $HOME and owned by the user already, so asking for a root
    # password to unstow a symlink would be asking for a privilege the work
    # does not need.
    IS_ROOT=0
    substep "Nothing here needs root"
    success "Ready"
elif ! command -v sudo &>/dev/null; then
    IS_ROOT=0
    error "sudo is not installed and you are not root."
    substep "Install sudo, or re-run this script as root."
    exit 1
else
    IS_ROOT=0
    substep "Enter your sudo password once — cached for the full install"
    if ! sudo -v; then
        error "Authentication failed. Exiting."
        exit 1
    fi
    success "Authenticated"

    # </dev/null matters as much as the output redirect: without it the loop
    # inherits this terminal, and the sleep it forks keeps that fd open after
    # the installer exits. Anything reading the other end — script(1), a CI
    # runner, a parent that waits for EOF — then hangs for the rest of the
    # sleep rather than finishing when we do.
    ( while true; do sudo -v; sleep 240; done ) </dev/null &>/dev/null &
    _SUDO_KEEPALIVE=$!
fi

# --restore-bash short-circuits everything below: no privacy prompt, no backup
# mode, no menus, no install loop. Privileges above it are already sorted out.
if [ "$RESTORE_BASH" -eq 1 ]; then
    if [ -n "$PICK_CONFIGS$PICK_TOOLS$PICK_APPS" ] || [ "$SELECTION_FLAG_GIVEN" = 1 ]; then
        substep "${C_DIM}--restore-bash runs alone — ignoring --configs/--tools/--apps${C_RESET}"
    fi
    restore_bash
    exit $?
fi

# Same contract as --restore-bash: they run alone, above every prompt and every
# menu. Backups first, so `--uninstall --backups=prune` reports what is there
# before the uninstall starts moving .bak files back into place.
if [ -n "$BACKUPS_MODE" ]; then
    backups_report "$BACKUPS_MODE" || exit $?
    [ "$UNINSTALL" -eq 1 ] || exit 0
    echo ""
fi

if [ "$UNINSTALL" -eq 1 ]; then
    if [ -n "$PICK_CONFIGS$PICK_TOOLS$PICK_APPS" ] || [ "$SELECTION_FLAG_GIVEN" = 1 ]; then
        substep "${C_DIM}--uninstall runs alone — ignoring --configs/--tools/--apps${C_RESET}"
    fi
    uninstall_run
    exit $?
fi

# ── Privacy, and what happens to existing configs ────────────────────────────
# Neither is asked up here any more. Both used to be the first two questions of
# every run, before anything had been picked — backup/delete even for a run
# with nothing of the user's in its way — only because the test harness fed
# keys from a file, and a `read -n 1` asked any later dropped what was typed
# ahead. The harness waits for each prompt now. Privacy is settled once the
# selection is known: a toggle on the menu's selected tab, or its own question
# after the numbered lists. Backup/delete is asked at the plan, and only when
# the plan has something of the user's to replace (plan_ask_backup_mode).
#
# On an unattended run neither is asked: --private / --backup-mode= answer
# them, and without either they take the answers Enter would have given.
# UNATTENDED is set near the top, beside the DOTFILES_* twins.
STRIP_REPO="${OPT_PRIVATE:-0}"

# "No internet" and "no curl" are different facts, and reading the second as
# the first is how a minimal Debian or Ubuntu install — neither ships curl —
# got told it had no network on a box that was online, and stopped there before
# the step that would have installed curl. The bare debian:12 and ubuntu:24.04
# images the smoke job runs are exactly that box.
net_reachable() {       # <host> [host...] — false only if a probe ran and failed
    local h probed=0
    for h in "$@"; do
        if command -v curl &>/dev/null; then
            probed=1
            curl -fsSL --connect-timeout 5 --max-time 15 "https://$h" -o /dev/null 2>/dev/null && return 0
        elif command -v wget &>/dev/null; then
            probed=1
            wget -q --timeout=15 --tries=1 -O /dev/null "https://$h" 2>/dev/null && return 0
        fi
    done
    # A minimal Debian or Ubuntu has neither — and bash's own /dev/tcp is not a
    # dependable stand-in, since some builds compile net redirections out. With
    # nothing to probe with, "cannot tell" is not "offline": carry on and let
    # the install itself produce the real error. apt is about to refresh its
    # index anyway, and it says what actually went wrong.
    [ "$probed" -eq 1 ] || return 0
    return 1
}

# ── Step 1: the menu ─────────────────────────────────────────────────────────
# Nothing before this point has changed the machine, and nothing up to the
# Proceed prompt will: the AUR helper, the apt refresh and stow all wait for the
# plan to be accepted (step 4). Esc here leaves the machine as it was.
declare -a SELECTED=() DEPS=() APPS=()

# The numbered lists this script shipped with, kept for terminals that cannot
# draw the menu — and for --configs/--tools/--apps, which skip both.
menu_numeric() {
    info "Select configs to install..."
    echo ""
    local attempts=0 valid _i _c _dd _line _disp token
    local -a tmp
    while true; do
        for _i in "${!CONFIGS[@]}"; do
            _c="${CONFIGS[$_i]}"
            printf "${C_MAIN}${C_BOLD} ${G_MID}  ${C_ACCENT}%2d ${C_DIM}${G_ARROW} ${C_RESET}%-11s ${C_DIM}${G_DOT}  %s${C_RESET}\n" "$((_i+1))" "$_c" "${CONFIG_DESC[$_c]}"
        done
        echo -e "${C_MAIN}${C_BOLD} ${G_MID}  ${C_ACCENT} a ${C_DIM}${G_ARROW} ${C_RESET}All  ${C_DIM}${G_DOT}  Enter to skip${C_RESET}"
        echo -ne "${C_MAIN}${C_BOLD} ${G_END} ${C_YELLOW}Choice (e.g. 1 4 or a, Enter=skip): ${C_RESET}"
        read -r RAW <"$TTY_IN"
        echo ""

        if [[ "$RAW" == "a" || "$RAW" == "A" ]]; then
            SELECTED=("${CONFIGS[@]}")
            break
        fi
        # Same as esc in the menu: no configs is a valid answer — tools and
        # apps are still ahead.
        [ -z "$RAW" ] && break

        valid=true
        tmp=()
        for token in $RAW; do
            if [[ "$token" =~ ^[0-9]+$ ]] && (( token >= 1 && token <= ${#CONFIGS[@]} )); then
                tmp+=("${CONFIGS[$((token-1))]}")
            else
                valid=false; break
            fi
        done

        if $valid && [ "${#tmp[@]}" -gt 0 ]; then
            SELECTED=("${tmp[@]}")
            break
        fi

        (( attempts++ ))
        if [ "$attempts" -ge 3 ]; then
            error "Too many invalid attempts. Exiting."
            exit 1
        fi
        error "Invalid input — enter numbers 1–${#CONFIGS[@]} separated by spaces, or 'a' for all"
        echo ""
    done

    info "Optional dep tools..."
    echo ""
    attempts=0
    while true; do
        for _i in "${!DEPS_LIST[@]}"; do
            _dd="${DEPS_LIST[$_i]}"
            printf "${C_MAIN}${C_BOLD} ${G_MID}  ${C_ACCENT}%2d ${C_DIM}${G_ARROW} ${C_RESET}%-9s ${C_DIM}${G_DOT}  %s${C_RESET}\n" "$((_i+1))" "$_dd" "${DEP_DESC[$_dd]}"
        done
        echo -e "${C_MAIN}${C_BOLD} ${G_MID}  ${C_ACCENT} a ${C_DIM}${G_ARROW} ${C_RESET}All  ${C_DIM}${G_DOT}  Enter to skip${C_RESET}"
        echo -ne "${C_MAIN}${C_BOLD} ${G_END} ${C_YELLOW}Choice (e.g. 1 2 or a, Enter=skip): ${C_RESET}"
        read -r DEP_RAW <"$TTY_IN"
        echo ""

        if [[ "$DEP_RAW" == "a" || "$DEP_RAW" == "A" ]]; then
            DEPS=("${DEPS_LIST[@]}")
            break
        fi
        [ -z "$DEP_RAW" ] && break

        valid=true
        tmp=()
        for token in $DEP_RAW; do
            if [[ "$token" =~ ^[0-9]+$ ]] && (( token >= 1 && token <= ${#DEPS_LIST[@]} )); then
                tmp+=("${DEPS_LIST[$((token-1))]}")
            else
                valid=false; break
            fi
        done

        if $valid && [ "${#tmp[@]}" -gt 0 ]; then
            DEPS=("${tmp[@]}")
            break
        fi

        (( attempts++ ))
        if [ "$attempts" -ge 3 ]; then
            error "Too many invalid attempts. Exiting."
            exit 1
        fi
        error "Invalid input — enter numbers 1–${#DEPS_LIST[@]} separated by spaces, or 'a' for all"
        echo ""
    done

    info "Optional applications..."
    echo ""
    local _app_i
    attempts=0
    while true; do
        _app_i=1
        for _line in "${APPS_LIST[@]}"; do
            printf "${C_MAIN}${C_BOLD} ${G_MID}  ${C_ACCENT}%2d ${C_DIM}${G_ARROW} ${C_RESET}%-22s ${C_DIM}${G_DOT}  %s${C_RESET}\n" \
                "$_app_i" "${APP_LABEL[$_line]}" "${APP_DESC[$_line]:-$(app_type_resolved "$_line")}"
            (( _app_i++ ))
        done
        echo -e "${C_MAIN}${C_BOLD} ${G_MID}  ${C_ACCENT} a ${C_DIM}${G_ARROW} ${C_RESET}All  ${C_DIM}${G_DOT}  Enter to skip${C_RESET}"
        echo -ne "${C_MAIN}${C_BOLD} ${G_END} ${C_YELLOW}Choice (e.g. 1 3 or a, Enter=skip): ${C_RESET}"
        read -r APP_RAW <"$TTY_IN"
        echo ""

        if [[ "$APP_RAW" == "a" || "$APP_RAW" == "A" ]]; then
            APPS=("${APPS_LIST[@]}")
            break
        fi
        [ -z "$APP_RAW" ] && break

        valid=true
        tmp=()
        for token in $APP_RAW; do
            if [[ "$token" =~ ^[0-9]+$ ]] && (( token >= 1 && token <= ${#APPS_LIST[@]} )); then
                tmp+=("${APPS_LIST[$((token-1))]}")
            else
                valid=false; break
            fi
        done

        if $valid && [ "${#tmp[@]}" -gt 0 ]; then
            APPS=("${tmp[@]}")
            break
        fi

        (( attempts++ ))
        if [ "$attempts" -ge 3 ]; then
            error "Too many invalid attempts. Exiting."
            exit 1
        fi
        error "Invalid input — enter numbers 1–${#APPS_LIST[@]} separated by spaces, or 'a' for all"
        echo ""
    done
}

if [ -n "$PICK_CONFIGS$PICK_TOOLS$PICK_APPS" ] || [ "$SELECTION_FLAG_GIVEN" = 1 ]; then
    info "Selection given on the command line..."
    menu_from_flags SELECTED CONFIGS   "${PICK_CONFIGS:--}" "config" dotfiles
    menu_from_flags DEPS     DEPS_LIST "${PICK_TOOLS:--}"   "tool"   tools
    menu_from_flags APPS     APPS_LIST "${PICK_APPS:--}"    "app"    apps
elif tui_available; then
    info "Choose what to install..."
    substep "${C_DIM}dotfiles, tools and apps — one screen, ${G_LEFT} ${G_RIGHT} between them${C_RESET}"
    if ! tui_pick; then
        error "Cancelled — nothing was installed."
        exit 0
    fi
else
    substep "${C_DIM}This terminal cannot draw the menu — using the numbered list${C_RESET}"
    echo ""
    menu_numeric
fi

# After every selection path, not inside one: the TUI ticks bun where it can be
# seen and undone, but --configs=ccstatusline and the numbered list have no menu
# to show it in, and a statusline with no bun renders nothing at all. Harmless
# when the TUI already ticked it — this only adds what is missing.
if printf '%s\n' "${SELECTED[@]}" | grep -qx ccstatusline \
   && ! printf '%s\n' "${APPS[@]}" | grep -qx bun; then
    APPS+=(bun)
    substep "${C_DIM}ccstatusline renders through bunx — adding bun${C_RESET}"
fi

# .zshrc ends with `eval "$(starship init zsh)"` — the entire prompt is
# starship. Picking zsh without it produced a bare "hostname#", which looks
# like the install failed. It is a hard dependency, so pull it in. The menu
# ticks it for you; this catches the paths that do not, and the case where it
# was deliberately unticked.
if printf '%s\n' "${SELECTED[@]}" | grep -qx zsh \
   && ! printf '%s\n' "${SELECTED[@]}" | grep -qx starship; then
    SELECTED+=(starship)
    substep "${C_DIM}zsh draws its prompt with starship — adding starship${C_RESET}"
fi

# Everything .zshrc reaches for is guarded by `command -v`, so without the tools
# the shell comes up looking half-installed: no ls/cat/z/lg/y aliases, no fzf
# key bindings. ZSH_TOOLS is that list, and the TUI's pull reads the same one.
# This lived twice, character for character, inside menu_numeric and
# the --configs= path — the shape that lets a rule get fixed in one copy only.
# Last of the three blocks, because it is the only one that writes DEPS and
# nothing else reads DEPS, while the block above is still adding to SELECTED:
# from here it sees every config the earlier rules put there.
# The menu is exempt rather than merely a no-op: it ticks the tools where you
# can see and untick them, and re-adding one that was deliberately unticked
# would contradict the screen that was just confirmed.
if [ "$TUI_CONFIRMED" != 1 ] && printf '%s\n' "${SELECTED[@]}" | grep -qx zsh; then
    _dep_added=()
    for _d in "${ZSH_TOOLS[@]}"; do
        # a name a Debian or headless strip took out of the tools tab
        printf '%s\n' "${DEPS_LIST[@]}" | grep -qx "$_d" || continue
        printf '%s\n' "${DEPS[@]}" | grep -qx "$_d" && continue
        DEPS+=("$_d"); _dep_added+=("$_d")
    done
    [ "${#_dep_added[@]}" -gt 0 ] \
        && substep "${C_DIM}zsh needs these for its aliases — adding ${_dep_added[*]}${C_RESET}"
    unset _d _dep_added
fi

# No configs is a normal answer: "install these apps, leave my dotfiles alone".
# The run only stops if nothing at all is picked, which is checked below.
if [ "${#SELECTED[@]}" -gt 0 ]; then
    substep "Configs: ${C_ACCENT}$(join_list "${SELECTED[@]}")${C_RESET}"
else
    substep "${C_DIM}No configs selected — nothing of yours will be touched${C_RESET}"
fi

if [ "${#DEPS[@]}" -gt 0 ]; then
    substep "Dep tools: ${C_ACCENT}$(join_list "${DEPS[@]}")${C_RESET}"
else
    substep "${C_DIM}No dep tools selected${C_RESET}"
fi

if [ "${#APPS[@]}" -gt 0 ]; then
    _app_labels=()
    for _k in "${APPS[@]}"; do _app_labels+=("${APP_LABEL[$_k]}"); done
    success "Apps: ${C_ACCENT}$(join_list "${_app_labels[@]}")${C_RESET}"
    unset _app_labels _k
else
    success "${C_DIM}No apps selected${C_RESET}"
fi

# Three empty menus in a row means the answer was "nothing" — there is no plan
# to show and no reason to ask for sudo again.
if [ "${#SELECTED[@]}" -eq 0 ] && [ "${#DEPS[@]}" -eq 0 ] && [ "${#APPS[@]}" -eq 0 ]; then
    error "Nothing selected. Exiting."
    exit 0
fi

# ── Step 2: privacy ───────────────────────────────────────────────────────────
# A decision about this machine, not about any one config — so it is its own
# question, and the exact list is printed before the choice. Asked here, once
# there is a selection to go with it: the menu already had it as the toggle at
# the foot of its selected tab, so only the numbered lists ask it now.
if [ "$UNATTENDED" -eq 1 ] || { [ -n "$OPT_PRIVATE" ] && [ "$TUI_CONFIRMED" != 1 ]; }; then
    info "Privacy"
    if [ "$STRIP_REPO" -eq 1 ]; then
        substep "${C_DIM}--private given — traces removed at the end of the run${C_RESET}"
        success "${C_RED}private${C_RESET}"
    else
        substep "${C_DIM}not asked — no one at the keyboard, and --private was not given${C_RESET}"
        success "keep"
    fi
elif [ "$TUI_CONFIRMED" = 1 ]; then
    info "Privacy"
    substep "${C_DIM}set on the selected tab${C_RESET}"
    if [ "$STRIP_REPO" -eq 1 ]; then success "${C_RED}private${C_RESET}"; else success "keep"; fi
else
    echo -e "${C_MAIN}${C_BOLD} ${G_TOP} ${G_INFO} Privacy${C_RESET}"
    echo -e "${C_MAIN}${C_BOLD} ${G_MID}  ${C_DIM}Private leaves no sign that ${DOTFILES_SHOWN} came from a repo, or whose:${C_RESET}"
    echo -e "${C_MAIN}${C_BOLD} ${G_MID}${C_RESET}"
    private_preview
    echo -e "${C_MAIN}${C_BOLD} ${G_MID}${C_RESET}"
    echo -e "${C_MAIN}${C_BOLD} ${G_MID}  ${C_DIM}Configs keep working and install.sh stays, so it can be re-run.${C_RESET}"
    echo -e "${C_MAIN}${C_BOLD} ${G_MID}${C_RESET}"
    pick2 "keep"    "leave it as a normal checkout"      "$C_GREEN" \
          "private" "remove and scrub everything above"  "$C_RED"
    STRIP_REPO=$PICK2
    if [ "$STRIP_REPO" -eq 1 ]; then
        echo -e " ${C_MAIN}${C_BOLD}${G_END} ${C_RED}${G_OK}${C_RESET} private — traces removed at the end of the run\n"
    else
        echo -e " ${C_MAIN}${C_BOLD}${G_END} ${C_GREEN}${G_OK}${C_RESET} keep\n"
    fi
fi

# ── Step 3: plan + confirm ────────────────────────────────────────────────────
# Read-only up to its Proceed prompt, and a --dry-run exits there: everything
# this run is about to do to the machine is in the plan, and none of it has
# happened yet.
prepare_install_snapshot
show_plan "${SELECTED[@]}"

# ── Step 4: what the installs need first ─────────────────────────────────────
# All of this used to run before the menu was drawn, so esc at the menu — or a
# --dry-run — had already bootstrapped paru, refreshed apt and installed stow
# and fzf. It waits for Proceed now, and each part runs only when the plan said
# it would: the AUR helpers only when something is headed for the AUR and none
# starts, stow only when something will be stowed and it is missing.
if [[ "$DISTRO" == "arch" ]]; then
    if [ -z "$AUR_HELPER" ] && [ "$IS_ROOT" -eq 0 ] && aur_wanted; then
        info "Installing an AUR helper..."
        substep "Checking internet connection..."
        # Any of the three: archlinux.org's own site is the one that goes
        # down or slows to a crawl (it failed a CI run), and the AUR and the
        # mirrors this actually needs carry on without it.
        if ! net_reachable aur.archlinux.org archlinux.org geo.mirror.pkgbuild.com; then
            error "No internet connection — the AUR helper needs it to install."
            exit 1
        fi
        substep "Installing build dependencies..."
        # pacman_install, not a bare pacman -S: a sync db older than the
        # mirrors 404s on these too, and only it refreshes and retries. A
        # failure is not fatal either, like every other way the bootstrap can
        # fail: repo packages still install, and each AUR item says why not.
        _aur_deps=1
        if ! pacman_install base-devel git; then
            error "Could not install base-devel/git — the AUR helpers cannot be built"
            install_error_tail
            _aur_deps=0
        fi

        # Both helpers, newest release each. paru from its AUR source package,
        # as its README does: paru-bin's newest (2.1.0) needs libalpm.so.15 and
        # pacman 7.1 ships .so.16, so it installs and cannot start. yay from
        # yay-bin: the same release, prebuilt by yay's CI with no libalpm.so
        # dependency, so a pacman soname bump that stops paru leaves yay
        # working — and the helper lookup falls back to it on its own.
        # Under RUN_TMPDIR: a predictable /tmp path is shared across users, and
        # the EXIT trap cleans it up if a build is interrupted.
        for _h in yay:yay-bin paru:paru; do
            [ "$_aur_deps" -eq 1 ] || break
            _pkg="${_h#*:}"; _h="${_h%%:*}"
            "$_h" --version &>/dev/null && continue
            # Any installed copy of this helper cannot start (it would have
            # passed above), conflicts with the new one, and --noconfirm
            # declines to replace it; its -debug owns the same paths too. No
            # -s: git may be installed only as its dependency, and is next.
            mapfile -t _rm < <(pacman -Qq "$_h" "$_h-bin" "$_h-debug" "$_h-bin-debug" 2>/dev/null)
            if [ "${#_rm[@]}" -gt 0 ]; then
                substep "Removing ${C_ACCENT}$(join_list "${_rm[@]}")${C_RESET} ${C_DIM}(cannot start)${C_RESET}"
                sudo pacman -Rn --noconfirm "${_rm[@]}" &>/dev/null
            fi
            substep "Cloning ${C_ACCENT}${_pkg}${C_RESET} from AUR..."
            rm -rf "$RUN_TMPDIR/$_pkg"
            if ! git clone "https://aur.archlinux.org/${_pkg}.git" "$RUN_TMPDIR/$_pkg" &>/dev/null; then
                substep "${C_YELLOW}Could not clone ${_pkg}${C_RESET}"
                continue
            fi
            if [ "$_pkg" = "$_h" ]; then
                echo -e "${C_MAIN}${C_BOLD} ${G_MID}  ${C_DIM}❯ ${C_YELLOW}Building ${_h} from source — output below (takes 2–4 min)${C_RESET}\n"
                (cd "$RUN_TMPDIR/$_pkg" && makepkg -si --noconfirm) || true
                echo ""
            else
                substep "Installing prebuilt ${_h}..."
                (cd "$RUN_TMPDIR/$_pkg" && makepkg -si --noconfirm) &>/dev/null || true
            fi
            rm -rf "$RUN_TMPDIR/$_pkg"
            if "$_h" --version &>/dev/null; then
                success "${_h} installed"
            else
                substep "${C_YELLOW}${_h} did not install, or cannot start${C_RESET}"
            fi
        done
        unset _h _pkg _rm _aur_deps

        # Not fatal: everything from the official repos still installs, and each
        # AUR item then fails on its own line ("No AUR helper available").
        for _h in paru yay; do
            "$_h" --version &>/dev/null && { AUR_HELPER="$_h"; break; }
        done
        unset _h
        [ -n "$AUR_HELPER" ] || error "No AUR helper could be built — AUR packages will be skipped"
    fi
elif [[ "$DISTRO" == "debian" ]]; then
    # Always, on apt: every vendor repo and PPA below needs a fresh index, and
    # a broken one is worth reporting before the first install trips on it.
    info "Preparing apt..."
    substep "Checking internet connection..."
    if ! net_reachable deb.debian.org archive.ubuntu.com; then
        error "No internet connection — apt requires internet to install packages."
        exit 1
    fi
    substep "Updating package index..."
    if apt_update_once; then
        ensure_apt_deps
        success "apt ready"
    else
        # Not fatal: one dead source fails the whole refresh even though every
        # other list updated and installs still work. Say so plainly here
        # instead of printing "apt ready" and letting the next step look like
        # the thing that broke.
        substep "${C_YELLOW}Package index did not refresh cleanly${C_RESET}"
        apt_index_report
        substep "${C_DIM}Continuing — installs usually still work when one source is broken${C_RESET}"
        ensure_apt_deps
        success "apt ready (index refreshed with errors)"
    fi
elif [[ "$DISTRO" == "fedora" ]]; then
    info "Preparing dnf..."
    substep "Checking internet connection..."
    if ! net_reachable download.fedoraproject.org mirrors.fedoraproject.org; then
        error "No internet connection — dnf requires internet to install packages."
        exit 1
    fi
    ensure_fetch_deps
    success "dnf ready"
elif [[ "$DISTRO" == "nix" ]]; then
    info "Preparing nix..."
    if ! command -v nix &>/dev/null; then
        error "nix is not on PATH — this installer needs the Nix package manager."
        exit 1
    fi
    ensure_fetch_deps
    success "nix ready"
fi

if stow_wanted && ! command -v stow &>/dev/null; then
    info "Installing stow..."
    _stow_ok=0
    sys_install stow && _stow_ok=1
    if [ "$_stow_ok" -eq 0 ]; then
        error "Failed to install stow — nothing can be linked into place without it."
        install_error_tail
        exit 1
    fi
    unset _stow_ok
    success "stow installed"
fi

# ── Step 5a: install dep tools ───────────────────────────────────────────────
STOWED_WALLPAPER=0
INSTALLED=()
FAILED=()
# Every .bak this run created. Each one is announced when it happens, but that
# scrolls past a hundred lines of install output, and "where did my old config
# go" is the question asked afterwards — so the summary answers it in one line.
BACKED_UP=()
# A curl CLI whose self-update failed. Not a FAILED app — the working version
# is still there — but a dim inline note during a scrolling install is easy to
# miss, and without this a run that updated five CLIs and silently failed one
# still ends on a clean-looking summary.
UPDATE_FAILED=()

# ── Step 5a0: fonts ───────────────────────────────────────────────────────────
# Both fonts are installed on every run rather than only when a terminal config
# happens to be selected: the configs reference them by name, so picking zsh or
# starship alone used to leave a terminal with no font to render. Skipped only
# where they cannot do anything — no display server, or WSL, where the terminal
# is a Windows program and the Linux filesystem is the wrong place for them.
if [ "${#SELECTED[@]}" -eq 0 ]; then
    # "Every run" is really "every run that installs a config" — the configs are
    # what name these fonts. An apps-only run has nothing to render with them.
    info "Fonts..."
    substep "${C_DIM}No configs selected — nothing names them, skipping${C_RESET}"
    success "Skipped"
elif ! configs_beyond_grub "${SELECTED[@]}"; then
    info "Fonts..."
    substep "${C_DIM}Only the GRUB theme, which brings its own — skipping${C_RESET}"
    success "Skipped"
elif [ "$IS_WSL" -eq 1 ]; then
    info "Fonts..."
    substep "${C_YELLOW}WSL — install the fonts on Windows, not here${C_RESET}"
    substep "${C_DIM}Get JetBrainsMono Nerd Font and Maple Mono, install them in${C_RESET}"
    substep "${C_DIM}Windows, then select them in Windows Terminal / VS Code.${C_RESET}"
    success "Skipped"
elif [ "$IS_HEADLESS" -eq 1 ]; then
    info "Fonts..."
    substep "${C_DIM}No display server — nothing here can render them, skipping${C_RESET}"
    success "Skipped"
else
    info "Fonts..."
    _jb_pre=0; _maple_pre=0; _fonts_changed=0
    font_installed && _jb_pre=1
    maple_font_installed && _maple_pre=1

    if [[ "$DISTRO" != "arch" ]] && [ "$_jb_pre" -eq 0 ] && [ "$_maple_pre" -eq 0 ]; then
        substep "Downloading fonts in parallel..."
        install_fonts_parallel_deb
    fi

    if [ "$_jb_pre" -eq 1 ]; then
        substep "${C_DIM}JetBrainsMono Nerd Font already installed${C_RESET}"
    elif font_installed; then
        substep "${C_ACCENT}JetBrainsMono Nerd Font${C_RESET} ${C_GREEN}installed${C_RESET}"
        _fonts_changed=1
    else
        substep "Installing ${C_ACCENT}JetBrainsMono Nerd Font${C_RESET}..."
        if install_font; then
            _fonts_changed=1
        else
            error "Failed to install JetBrainsMono — continuing"
            FAILED+=("JetBrainsMono font")
        fi
    fi

    if [ "$_maple_pre" -eq 1 ]; then
        substep "${C_DIM}Maple Mono already installed${C_RESET}"
    elif maple_font_installed; then
        substep "${C_ACCENT}Maple Mono${C_RESET} ${C_GREEN}installed${C_RESET}"
        _fonts_changed=1
    else
        substep "Installing ${C_ACCENT}Maple Mono${C_RESET}..."
        if install_maple_font; then
            _fonts_changed=1
        else
            error "Failed to install Maple Mono — continuing"
            FAILED+=("Maple Mono font")
        fi
    fi

    if [ "$_fonts_changed" -eq 1 ] && command -v fc-cache &>/dev/null; then
        substep "Rebuilding font cache in background..."
        if [ -d "$XDG_DATA/fonts" ]; then
            fc-cache -f "$XDG_DATA/fonts" &>/dev/null &
        else
            fc-cache -f &>/dev/null &
        fi
        FC_CACHE_PID=$!
    fi
    success "Fonts ready"
fi

if [ "${#DEPS[@]}" -gt 0 ]; then
    info "Installing dep tools..."

    # Pre-action check: was this installed before this run, per the snapshot
    # prepare_install_snapshot took — not a fresh pacman -Q/dpkg-query per dep.
    declare -A _dep_was_installed=()
    for _dep in "${DEPS[@]}"; do
        pkg_installed_snapshot "${RESOLVED_DEP_PKG[$_dep]}" && _dep_was_installed["$_dep"]=1
    done

    # Pre-install uninstalled native repo packages in a single batch
    if [[ "$DISTRO" == "debian" ]]; then
        _batch_apt=()
        for _dep in "${DEPS[@]}"; do
            [ -n "${DEB_LATEST[$_dep]:-}" ] && continue
            case "$_dep" in
                pay-respects|yazi|lazydocker) ;;
                *)
                    if [ -z "${_dep_was_installed[$_dep]:-}" ]; then
                        _batch_apt+=("${RESOLVED_DEP_PKG[$_dep]}")
                    fi
                    ;;
            esac
        done
        if [ "${#_batch_apt[@]}" -gt 0 ]; then
            substep "Installing native dependencies in batch..."
            apt_install "${_batch_apt[@]}" || true
        fi
        unset _batch_apt _dep
    elif [[ "$DISTRO" == "arch" ]]; then
        _batch_arch=()
        for _dep in "${DEPS[@]}"; do
            if [ -z "${_dep_was_installed[$_dep]:-}" ]; then
                case "$_dep" in
                    pay-respects) ;; # AUR only
                    *) _batch_arch+=("${RESOLVED_DEP_PKG[$_dep]}") ;;
                esac
            fi
        done
        if [ "${#_batch_arch[@]}" -gt 0 ]; then
            substep "Installing native dependencies in batch..."
            pacman_install "${_batch_arch[@]}" || true
        fi
        unset _batch_arch _dep
    elif [[ "$DISTRO" == "fedora" ]]; then
        _batch_dnf=()
        for _dep in "${DEPS[@]}"; do
            [ -n "${DEP_INSTALLER_FEDORA[$_dep]:-}" ] && continue
            [ -z "${_dep_was_installed[$_dep]:-}" ] && _batch_dnf+=("${RESOLVED_DEP_PKG[$_dep]}")
        done
        if [ "${#_batch_dnf[@]}" -gt 0 ]; then
            substep "Installing native dependencies in batch..."
            dnf_install "${_batch_dnf[@]}" || true
        fi
        unset _batch_dnf _dep
    elif [[ "$DISTRO" == "nix" ]]; then
        _batch_nix=()
        for _dep in "${DEPS[@]}"; do
            [ -z "${_dep_was_installed[$_dep]:-}" ] && _batch_nix+=("${RESOLVED_DEP_PKG[$_dep]}")
        done
        if [ "${#_batch_nix[@]}" -gt 0 ]; then
            substep "Installing native dependencies in batch..."
            nix_install "${_batch_nix[@]}" || true
        fi
        unset _batch_nix _dep
    fi

    # The counter the configs and the apps loops both print. Twelve dep tools
    # scroll past with nothing saying how many are left.
    _dep_i=0
    for dep in "${DEPS[@]}"; do
        _dep_i=$(( _dep_i + 1 ))
        _dep_n="${C_DIM}[${_dep_i}/${#DEPS[@]}]${C_RESET}"
        dep_pkg="${RESOLVED_DEP_PKG[$dep]}"
        if [ -n "${_dep_was_installed[$dep]:-}" ]; then
            substep "${_dep_n} ${C_ACCENT}${dep}${C_RESET} ${C_DIM}already installed${C_RESET}"
            if [[ "$DISTRO" == "debian" ]] && [ -n "${DEB_LATEST[$dep]:-}" ]; then
                "${DEB_LATEST[$dep]}" || substep "${C_YELLOW}Could not update ${dep} — keeping the installed version${C_RESET}"
            fi
        elif pkg_installed "$dep_pkg"; then
            substep "${_dep_n} ${C_ACCENT}${dep}${C_RESET} ${C_GREEN}installed${C_RESET}"
        else
            substep "${_dep_n} Installing ${C_ACCENT}${dep}${C_RESET}..."
            _dep_ok=1
            clear_install_errors
            case "$DISTRO" in
                arch) arch_install "$dep_pkg" || _dep_ok=0 ;;
                debian)
                    case "$dep" in
                        pay-respects) ensure_pay_respects_deb || _dep_ok=0 ;;
                        yazi)         ensure_yazi_deb         || _dep_ok=0 ;;
                        lazydocker)   ensure_lazydocker_deb   || _dep_ok=0 ;;
                        *)  if [ -n "${DEB_LATEST[$dep]:-}" ]; then "${DEB_LATEST[$dep]}" || _dep_ok=0
                            else apt_install "$dep_pkg" || _dep_ok=0; fi ;;
                    esac ;;
                fedora)
                    if [ -n "${DEP_INSTALLER_FEDORA[$dep]:-}" ]; then
                        "${DEP_INSTALLER_FEDORA[$dep]}" || _dep_ok=0
                    else
                        dnf_install "$dep_pkg" || _dep_ok=0
                    fi ;;
                nix) nix_install "$dep_pkg" || _dep_ok=0 ;;
            esac
            if [ "$_dep_ok" -eq 0 ]; then
                error "Failed to install ${dep} — skipping"
                install_error_tail
                FAILED+=("$dep")
                continue
            fi
        fi
        # Debian ships these as batcat/fdfind; the shim is what makes the
        # .zshrc aliases resolve. Not fatal on its own — the tool still works
        # under its Debian name — so warn rather than fail the dep.
        if [[ "$DISTRO" == "debian" ]]; then
            if [[ "$dep" == "bat" ]] && ! ensure_bat_shim; then
                substep "${C_YELLOW}bat installed as batcat; could not add the bat shim${C_RESET}"
            fi
            if [[ "$dep" == "fd" ]] && ! ensure_fd_shim; then
                substep "${C_YELLOW}fd installed as fdfind; could not add the fd shim${C_RESET}"
            fi
        fi

        # Stow config for deps that have one. A stow conflict here used to be
        # printed and then forgotten, leaving the tool reported as installed
        # with none of its configuration in place.
        if has_side_config "$dep" && ! stow_config "$(side_config_dir "$dep")"; then
            FAILED+=("${dep} config")
        fi

        INSTALLED+=("$dep")
    done
    success "Dep tools done"
fi

# ── Step 5b: install configs ──────────────────────────────────────────────────

_cfg_i=0
for cfg in "${SELECTED[@]}"; do
    _cfg_i=$(( _cfg_i + 1 ))
    info "${C_DIM}[${_cfg_i}/${#SELECTED[@]}]${C_RESET} Installing ${C_ACCENT}${cfg}${C_RESET}..."
    pkg="${PKG_MAP[$cfg]}"

    case "$cfg" in

      # ── grub: theme only. No package, no timeout, no menu entries.
      grub)
        if ! install_grub_theme; then
            FAILED+=("$cfg")
            continue
        fi
        ;;

      # ── fastfetch / ghostty / kitty / rofi / micro / fresh / mpv / fontconfig
      fastfetch|ghostty|kitty|rofi|micro|fresh|mpv|fontconfig)
        ensure_cfg_pkg "$cfg" "$pkg" || { FAILED+=("$cfg"); continue; }

        if ! stow_config "$cfg"; then
            FAILED+=("$cfg")
            continue
        fi

        if [ "$STOWED_WALLPAPER" -eq 0 ] && needs_wallpaper "$cfg"; then
            if [ -d "$DOTFILES_DIR/wallpapers" ]; then
                # The terminal config names this file; without it the summary
                # read clean over a background that is not there.
                stow_config "wallpapers" || FAILED+=("wallpapers")
                STOWED_WALLPAPER=1
            fi
        fi

        if [[ "$cfg" == "rofi" ]]; then
            substep "${C_DIM}Launch rofi with: ${C_ACCENT}rofi -show drun${C_RESET}"
        fi

        # micro downloads plugins itself, into ~/.config/micro/plug/ — which is
        # deliberately not in this repo, since it is runtime state rather than
        # config. Re-running is how it comes back after stow_config has moved a
        # populated ~/.config/micro aside, so this stays in the normal path.
        # Installed into a throwaway config dir and only plug/ copied across:
        # micro 2.0.13 (Ubuntu 24.04) rewrites settings.json when it installs a
        # plugin — keys re-sorted, defaults dropped — and ours is a link into
        # this repo, so the rewrite landed in the tracked file.
        if [[ "$cfg" == "micro" ]]; then
            substep "Installing micro plugins..."
            _mcfg="$(mktemp -d -p "$RUN_TMPDIR" micro_XXXXXX)"
            if [ -d "$XDG_CONFIG/micro/plug/filemanager" ] \
                || { MICRO_CONFIG_HOME="$_mcfg" micro -plugin install filemanager &>/dev/null \
                     && mkdir -p "$XDG_CONFIG/micro/plug" \
                     && { [ ! -d "$_mcfg/plug" ] || cp -a "$_mcfg/plug/." "$XDG_CONFIG/micro/plug/"; }; }; then
                substep "${C_DIM}Tree view: ${C_ACCENT}> tree${C_RESET}"
            else
                substep "${C_YELLOW}Could not install the filemanager plugin${C_RESET}"
            fi
            rm -rf "$_mcfg"; unset _mcfg
        fi
        ;;

      # ── ccstatusline ─────────────────────────────────────────────────────
      ccstatusline)
        # Nothing to install. Claude Code runs `bunx -y ccstatusline@latest`,
        # which resolves the newest release on every render — that is the whole
        # point of picking bunx over a pinned global, and it means this config
        # is a settings file plus a bun dependency and nothing else. bun is its
        # own entry in the apps tab rather than a second curl installer here.
        # The configs loop runs before the apps loop, so bun being absent here
        # is the normal case on a fresh machine, not a problem — it is queued
        # and lands a few steps down. Only say something when it is genuinely
        # not coming.
        if curl_app_installed bun; then
            substep "${C_ACCENT}bun${C_RESET} already installed"
        elif printf '%s\n' "${APPS[@]}" | grep -qx bun; then
            substep "${C_DIM}bun installs with the applications below${C_RESET}"
        else
            substep "${C_YELLOW}bun is not installed${C_RESET} ${C_DIM}— the statusline cannot render without it${C_RESET}"
        fi

        if ! stow_config "$cfg"; then
            FAILED+=("$cfg")
            continue
        fi

        # The settings file is only half of it — Claude Code still has to be
        # told to call the thing. That happens once in step 5c½, which the
        # apps loop can also reach by installing Claude Code itself.
        ;;

      # ── bash ─────────────────────────────────────────────────────────────
      bash)
        # No install step: we are running in it. PKG_MAP[bash] exists so the
        # plan and the menus can treat this like any other config.
        substep "${C_ACCENT}bash${C_RESET} already installed"
        # Before backup_file, always: in delete mode that rm -rf's ~/.bashrc
        # with no .bak, and this is the only other copy.
        # Enforced, not just asserted in a comment. In delete mode backup_file
        # rm -rf's ~/.bashrc with no .bak, so if the snapshot did not happen
        # this step is the difference between reversible and gone. Refuse the
        # config rather than take that trade on the user's behalf.
        if ! snapshot_bashrc; then
            error "Could not keep a pristine copy of ~/.bashrc — not touching it"
            substep "${C_DIM}Without that copy this change would be irreversible.${C_RESET}"
            substep "${C_DIM}Check permissions on \$HOME and re-run.${C_RESET}"
            FAILED+=(bash)
            continue
        fi
        backup_file "$HOME/.bashrc"
        if ! stow_home "bash"; then
            FAILED+=(bash)
            continue
        fi
        substep "${C_DIM}Plain rc — no starship, no plugins. Undo with ${C_ACCENT}--restore-bash${C_RESET}"
        ;;

      # ── zsh ──────────────────────────────────────────────────────────────
      zsh)
        ensure_cfg_pkg "$cfg" "$pkg" || { FAILED+=("$cfg"); continue; }

        backup_file "$HOME/.zshrc"
        if ! stow_home "zsh"; then
            FAILED+=(zsh)
            continue
        fi

        # Change default shell to zsh if still on bash/something else
        # $USER is unset under cron/docker exec/some non-login shells — ask the
        # kernel who we are instead of trusting the environment.
        target_user="$(id -un)"
        zsh_path="$(command -v zsh)"
        current_shell="$(login_shell_of "$target_user")"
        if [ -z "$zsh_path" ]; then
            # The package manager reported success but no zsh landed on PATH.
            # Without this guard the fallbacks below run 'chsh -s "" <user>',
            # which blanks the login shell entry.
            error "zsh binary not found on PATH — leaving the default shell alone"
        elif [ "$DISTRO" = nix ]; then
            # NixOS writes every declared user's shell from configuration.nix
            # at each activation, so a chsh here is undone by the next
            # nixos-rebuild. /etc/shells is generated and read-only, and the
            # profile's zsh is not in it: display managers hide an account
            # whose shell is missing from that list. Say what to set instead,
            # and let the .bashrc hand-off carry interactive shells meanwhile.
            if [ "${current_shell##*/}" = zsh ]; then
                substep "${C_DIM}Login shell for ${target_user} is already zsh${C_RESET}"
            else
                substep "${C_YELLOW}NixOS sets login shells from configuration.nix — not changed here${C_RESET}"
                substep "${C_DIM}To make zsh yours: ${C_ACCENT}users.users.${target_user}.shell = pkgs.zsh;${C_RESET} ${C_DIM}and${C_RESET} ${C_ACCENT}programs.zsh.enable = true;${C_RESET}"
            fi
            if ! zsh_hook_wanted; then
                substep "${C_DIM}bash config selected too — leaving ~/.bashrc as a working bash${C_RESET}"
            elif ensure_zsh_autoexec; then
                [ "$_HOOK_STATE" = "present" ] \
                    || substep "${C_DIM}Added a .bashrc fallback — interactive bash hands over to zsh${C_RESET}"
            elif [ "$_HOOK_STATE" = "skipped-repo-link" ]; then
                substep "${C_YELLOW}~/.bashrc is a stowed symlink — fallback hook not written${C_RESET}"
            elif [ "$_HOOK_STATE" = "skipped-user-link" ]; then
                substep "${C_YELLOW}~/.bashrc is your own symlink — fallback hook not written${C_RESET}"
            elif [ "$_HOOK_STATE" = "malformed" ]; then
                substep "${C_YELLOW}A hand-edited hook block is in ~/.bashrc — left alone${C_RESET}"
            fi
        elif same_shell "$current_shell" "$zsh_path"; then
            substep "${C_DIM}Login shell for ${target_user} is already zsh${C_RESET}"
            # The hook is otherwise only (re-)written the run the shell actually
            # changes. On an ordinary re-run it is already there and this is a
            # silent no-op ($_HOOK_STATE=present) — but if it went missing since
            # (hand-edited away, an old backup restored), this is what puts it
            # back, the same idempotent call the branch below makes.
            if ! zsh_hook_wanted; then
                :
            elif ensure_zsh_autoexec; then
                [ "$_HOOK_STATE" = "present" ] || [ "$_HOOK_STATE" = "migrated" ] \
                    || substep "${C_DIM}Restored the .bashrc fallback — it had gone missing${C_RESET}"
                [ "$_HOOK_STATE" = "migrated" ] \
                    && substep "${C_DIM}Refreshed the .bashrc fallback — it was out of date${C_RESET}"
            elif [ "$_HOOK_STATE" = "skipped-repo-link" ]; then
                substep "${C_YELLOW}~/.bashrc is a stowed symlink — fallback hook not written${C_RESET}"
            elif [ "$_HOOK_STATE" = "skipped-user-link" ]; then
                substep "${C_YELLOW}~/.bashrc is your own symlink — fallback hook not written${C_RESET}"
            elif [ "$_HOOK_STATE" = "malformed" ]; then
                substep "${C_YELLOW}A hand-edited hook block is in ~/.bashrc — left alone${C_RESET}"
            fi
        else
            substep "Changing login shell for ${C_ACCENT}${target_user}${C_RESET} to zsh..."

            # chsh refuses any shell missing from /etc/shells (-s creates the
            # file if the image does not ship one).
            grep -qxs "$zsh_path" /etc/shells \
                || echo "$zsh_path" | sudo tee -a /etc/shells &>/dev/null

            # </dev/null: chsh goes through PAM and may prompt for a password.
            # Without it the prompt reads the installer's own stdin and hangs.
            sudo chsh -s "$zsh_path" "$target_user" </dev/null &>/dev/null || true

            if ! same_shell "$(login_shell_of "$target_user")" "$zsh_path"; then
                # PAM refuses on cloud accounts with no local password
                # (SSH-key-only login). usermod writes /etc/passwd directly.
                sudo usermod -s "$zsh_path" "$target_user" </dev/null &>/dev/null || true
            fi

            # Read it back rather than trusting an exit code. chsh can exit 0
            # having changed nothing, which is exactly how the shell ends up
            # still being bash after logging out and back in.
            new_shell="$(login_shell_of "$target_user")"
            if same_shell "$new_shell" "$zsh_path"; then
                substep "${C_GREEN}Login shell for ${target_user} is now ${zsh_path}${C_RESET}"
                substep "${C_DIM}Applies at next login — or run ${C_ACCENT}exec zsh${C_DIM} to switch now${C_RESET}"
                if ! zsh_hook_wanted; then
                    substep "${C_DIM}bash config selected too — leaving ~/.bashrc as a working bash${C_RESET}"
                elif ensure_zsh_autoexec; then
                    substep "${C_DIM}Added a .bashrc fallback in case a session still starts bash${C_RESET}"
                elif [ "$_HOOK_STATE" = "skipped-repo-link" ]; then
                    substep "${C_YELLOW}~/.bashrc is a stowed symlink — fallback hook not written${C_RESET}"
                elif [ "$_HOOK_STATE" = "skipped-user-link" ]; then
                    substep "${C_YELLOW}~/.bashrc is your own symlink — fallback hook not written${C_RESET}"
                elif [ "$_HOOK_STATE" = "malformed" ]; then
                    substep "${C_YELLOW}A hand-edited hook block is in ~/.bashrc — left alone${C_RESET}"
                fi
                # An SSH client with ControlMaster keeps handing out sessions from
                # a master opened before the change, so reconnecting still lands in
                # bash and the change looks like it failed. Say so up front.
                if [ -n "${SSH_CONNECTION:-}${SSH_TTY:-}${SSH_CLIENT:-}" ]; then
                    _ssh_host="$(printf '%s' "${SSH_CONNECTION:-}" | awk '{print $3}')"
                    substep ""
                    substep "${C_YELLOW}On SSH: the new shell applies to new logins.${C_RESET}"
                    substep "${C_DIM}If reconnecting still gives you bash, your client is reusing a${C_RESET}"
                    substep "${C_DIM}multiplexed connection. Run this ${C_RESET}${C_DIM}on your local machine${C_RESET}${C_DIM}:${C_RESET}"
                    substep "  ${C_ACCENT}ssh -O exit ${_ssh_host:-<host>}${C_RESET}   ${C_DIM}then reconnect${C_RESET}"
                    substep "${C_DIM}Use whatever name you connect by — an alias from ~/.ssh/config${C_RESET}"
                    substep "${C_DIM}works too. Or switch this session now: ${C_ACCENT}exec zsh${C_RESET}"
                    unset _ssh_host
                fi
            else
                error "Login shell unchanged — still ${new_shell:-unknown}"
                if ! zsh_hook_wanted; then
                    substep "${C_DIM}bash config selected too — leaving ~/.bashrc as a working bash${C_RESET}"
                elif ensure_zsh_autoexec; then
                    substep "${C_GREEN}Added a .bashrc fallback — bash will hand over to zsh${C_RESET}"
                elif [ "$_HOOK_STATE" = "skipped-repo-link" ]; then
                    substep "${C_YELLOW}~/.bashrc is a stowed symlink — fallback hook not written${C_RESET}"
                elif [ "$_HOOK_STATE" = "skipped-user-link" ]; then
                    substep "${C_YELLOW}~/.bashrc is your own symlink — fallback hook not written${C_RESET}"
                fi
                substep "To fix it properly: ${C_ACCENT}sudo usermod -s ${zsh_path} ${target_user}${C_RESET}"
                substep "${C_DIM}This sets the shell for '${target_user}'. If you SSH in as a${C_RESET}"
                substep "${C_DIM}different account, run that command for that account instead.${C_RESET}"
            fi
        fi
        unset zsh_path current_shell target_user new_shell
        ;;

      # ── protonvpn ────────────────────────────────────────────────────────
      protonvpn)
        ensure_cfg_pkg "$cfg" "$pkg" || { FAILED+=("$cfg"); continue; }

        # Unlink stow-folded dirs from a previous run before backup — ours
        # only. A bare `rm` on any symlink here was the same silent, backup-less
        # delete backup_file and stow_config both had: someone keeping
        # ~/scripts pointed at a synced folder or another drive lost the link,
        # in backup mode, with not one word said. backup_file already rotates,
        # backs up or deletes-and-says-so, so a foreign link takes that path.
        pvpn_dir="$HOME/scripts/pvpn"
        if is_repo_link "$pvpn_dir"; then
            rm "$pvpn_dir"
        elif [ -L "$pvpn_dir" ]; then
            backup_file "$pvpn_dir"
        fi
        if is_repo_link "$HOME/scripts"; then
            rm "$HOME/scripts"
        fi
        # A foreign ~/scripts is left exactly where it points: mkdir -p follows
        # it, and moving someone's whole scripts directory aside to install one
        # VPN helper is not a reasonable reading of "install protonvpn". It can
        # still fail — a link to an unwritable or unmounted path — and stow's
        # own error for that names neither the directory nor the reason.
        if ! mkdir -p "$pvpn_dir" 2>/dev/null; then
            error "Could not create ${C_ACCENT}~/scripts/pvpn${C_RESET}"
            substep "${C_DIM}~/scripts may be a symlink to somewhere unwritable or not mounted${C_RESET}"
            FAILED+=(protonvpn)
            continue
        fi
        backup_file "$pvpn_dir/pvpn.zsh"
        # stow proton-vpn/ directly into ~/scripts/pvpn/
        if ! stow_to "$pvpn_dir" "proton-vpn"; then
            FAILED+=(protonvpn)
            continue
        fi
        unset pvpn_dir
        ;;

      # ── starship ─────────────────────────────────────────────────────────
      starship)
        ensure_cfg_pkg "$cfg" "$pkg" || { FAILED+=("$cfg"); continue; }

        # starship is a single file, not a directory — handle differently.
        #
        # An existing starship.toml is left exactly where it is. A prompt
        # config is something people tune by hand, and replacing it (or, in
        # delete mode, erasing it) to install our own is not a reasonable
        # reading of "install starship". Ours goes in only when there is
        # nothing there.
        _st="$XDG_CONFIG/starship.toml"
        # is_repo_link, not a fourth hand-written copy of it. There were three,
        # and the one in restore_bash had already drifted into deleting links
        # it did not own before anyone noticed they were meant to agree.
        _st_state="$(starship_state)"
        if [ "$_st_state" = stock ]; then
            # Omarchy's unedited default: replaced like any other config.
            backup_file "$_st"
            if ! stow --target "$XDG_CONFIG" --dir "$DOTFILES_DIR" "starship" &>/dev/null 2>&1; then
                error "Stow failed for starship — check for conflicts in ${XDG_SHOWN}/"
                FAILED+=(starship)
                continue
            fi
        elif [ "$_st_state" = ours ]; then
            # ours from an earlier run — refresh the link
            stow --target "$XDG_CONFIG" --dir "$DOTFILES_DIR" -D "starship" &>/dev/null 2>&1 || true
            if ! stow --target "$XDG_CONFIG" --dir "$DOTFILES_DIR" "starship" &>/dev/null 2>&1; then
                error "Stow failed for starship — check for conflicts in ${XDG_SHOWN}/"
                FAILED+=(starship)
                continue
            fi
        elif [ "$_st_state" = keep ]; then
            # Deliberately doing nothing is not installing: without the continue
            # this fell through to the loop tail and reported "starship
            # installed" for a file it had just decided to leave alone.
            substep "${C_DIM}Keeping your existing ${XDG_SHOWN}/starship.toml — ours not installed${C_RESET}"
            unset _st _st_state
            success "${C_ACCENT}starship${C_RESET} left as-is"
            continue
        else
            if ! stow --target "$XDG_CONFIG" --dir "$DOTFILES_DIR" "starship" &>/dev/null 2>&1; then
                error "Stow failed for starship — check for conflicts in ${XDG_SHOWN}/"
                FAILED+=(starship)
                continue
            fi
        fi
        unset _st _st_state
        ;;

      # ── git ──────────────────────────────────────────────────────────────
      git)
        ensure_cfg_pkg "$cfg" "$pkg" || { FAILED+=("$cfg"); continue; }

        # Ours names nobody and includes ~/.gitconfig.local; the identity in a
        # ~/.gitconfig of theirs is read before backup_file moves (or deletes) it.
        _gname=$(git config --file "$HOME/.gitconfig" --get user.name 2>/dev/null)
        _gmail=$(git config --file "$HOME/.gitconfig" --get user.email 2>/dev/null)
        backup_file "$HOME/.gitconfig"
        if ! stow_home "git"; then
            FAILED+=(git)
            continue
        fi
        if [ -z "$(git config --global --includes --get user.email 2>/dev/null)" ]; then
            [ -n "$_gname" ] && git config --file "$HOME/.gitconfig.local" user.name "$_gname"
            [ -n "$_gmail" ] && git config --file "$HOME/.gitconfig.local" user.email "$_gmail"
            if [ -n "$_gmail" ]; then
                substep "Your git name and email moved to ~/.gitconfig.local"
            else
                substep "${C_YELLOW}git has no identity yet: git config --file ~/.gitconfig.local user.name \"Your Name\" (and user.email)${C_RESET}"
            fi
        fi
        unset _gname _gmail
        ;;

      # ── ulauncher ────────────────────────────────────────────────────────
      ulauncher)
        ensure_cfg_pkg "$cfg" "$pkg" || { FAILED+=("$cfg"); continue; }

        if ! stow_config "ulauncher"; then
            FAILED+=(ulauncher)
            continue
        fi

        # Autostart — create desktop entry if missing
        autostart_dir="$XDG_CONFIG/autostart"
        autostart_file="$autostart_dir/ulauncher.desktop"
        mkdir -p "$autostart_dir"
        if [ ! -f "$autostart_file" ]; then
            substep "Enabling autostart..."
            cat > "$autostart_file" << 'AUTOSTART'
[Desktop Entry]
Name=Ulauncher
Comment=Application Launcher
Exec=ulauncher --hide-window
Icon=ulauncher
Terminal=false
Type=Application
X-GNOME-Autostart-enabled=true
AUTOSTART
            substep "${C_GREEN}Autostart enabled${C_RESET}"
        else
            substep "${C_DIM}Autostart already configured${C_RESET}"
        fi

        substep "${C_DIM}Toggle command: ${C_ACCENT}ulauncher-toggle${C_RESET}"
        ;;

    esac

    success "${C_ACCENT}${cfg}${C_RESET} installed"
    INSTALLED+=("$cfg")
done

# ── Step 5c: install applications ────────────────────────────────────────────
if [ "${#APPS[@]}" -gt 0 ]; then
    info "Installing applications..."

    # Pre-action check: was this installed before this run, per the snapshot
    # prepare_install_snapshot took — not a fresh pacman -Q/dpkg-query per app.
    declare -A _app_was_installed=()
    for app in "${APPS[@]}"; do
        pkg_installed_snapshot "${RESOLVED_APP_PKG[$app]}" && _app_was_installed["$app"]=1
    done

    # Batch every not-yet-installed plain pacman/apt app into one transaction
    # first, the same pre-install pass the dep tools loop above already does.
    # A curl app, an AUR one, or one needing its own repo/keyring dance
    # (brave, vscode, alacritty, wezterm, claude-desktop, docker) still
    # installs individually below — this only covers the plain case.
    _batch_apps=()
    for app in "${APPS[@]}"; do
        [ -n "${_app_was_installed[$app]:-}" ] && continue
        case "${RESOLVED_APP_TYPE[$app]}" in
            pacman|apt|dnf|nix) _batch_apps+=("${RESOLVED_APP_PKG[$app]}") ;;
        esac
    done
    if [ "${#_batch_apps[@]}" -gt 0 ]; then
        substep "Installing native applications in batch..."
        case "$DISTRO" in
            arch)   pacman_install "${_batch_apps[@]}" || true ;;
            debian) apt_install "${_batch_apps[@]}" || true ;;
            fedora) dnf_install "${_batch_apps[@]}" || true ;;
            nix)    nix_install "${_batch_apps[@]}" || true ;;
        esac
    fi
    unset _batch_apps

    _app_n=0
    for app in "${APPS[@]}"; do
        _app_n=$(( _app_n + 1 ))
        _lbl="${APP_LABEL[$app]}"
        _type="${RESOLVED_APP_TYPE[$app]}"
        clear_install_errors
        # counter only in the running output — $_lbl also feeds the summary
        substep "${C_DIM}[${_app_n}/${#APPS[@]}]${C_RESET} ${C_ACCENT}${_lbl}${C_RESET}"

        if [[ "$_type" == "curl" ]]; then
            _bin="${APP_BIN[$app]:-}"
            _have=0; curl_app_installed "$_bin" && _have=1
            if [ "$_have" -eq 1 ] && [ -z "${APP_UPDATE[$app]+x}" ]; then
                substep "${C_ACCENT}${_lbl}${C_RESET} already installed"
                # Mistral's installer drops its own pinned uv into ~/.local/bin
                # before this loop reaches uv, which then never got past that
                # version. uv's self-updater takes it to the latest.
                if [ "$app" = uv ] && PATH="${CURL_APP_PATH}:$PATH" uv self update </dev/null &>/dev/null; then
                    substep "${C_DIM}uv self update — now $(PATH="${CURL_APP_PATH}:$PATH" uv --version 2>/dev/null)${C_RESET}"
                fi
                # No-op for every app but tailscale — the rest have no
                # APP_UPDATE key, which is exactly what this branch means.
                app_open_hint "$app"
                success "${C_ACCENT}${_lbl}${C_RESET} done"
                INSTALLED+=("$_lbl")
            elif [ "$_have" -eq 1 ] && [ -n "${APP_UPDATE[$app]}" ]; then
                substep "${C_ACCENT}${_lbl}${C_RESET} already installed — updating..."
                # A failed update still leaves the working version behind, so it
                # is a warning here, not a failed app — but it still goes in the
                # summary, or a run that silently failed one update looks clean.
                read -ra _ucmd <<< "${APP_UPDATE[$app]}"
                # One retry: a vendor's update server dropping the connection
                # ("socket hang up", Cursor on a CI run) is not a failed update.
                if ! PATH="${CURL_APP_PATH}:$PATH" "${_ucmd[@]}" </dev/null \
                   && ! { sleep 3; substep "${C_DIM}Retrying the update...${C_RESET}"
                          PATH="${CURL_APP_PATH}:$PATH" "${_ucmd[@]}" </dev/null; }; then
                    substep "${C_DIM}Update failed — keeping the installed version${C_RESET}"
                    UPDATE_FAILED+=("$_lbl")
                fi
                app_open_hint "$app"
                success "${C_ACCENT}${_lbl}${C_RESET} done"
                INSTALLED+=("$_lbl")
            else
                # $_have here means an app with no update command: its installer
                # is the only updater it has, so it runs again.
                [ "$_have" -eq 1 ] && substep "${C_ACCENT}${_lbl}${C_RESET} already installed — its installer is its updater"
                substep "Downloading installer for ${C_ACCENT}${_lbl}${C_RESET}..."
                _tmpsh=$(mktemp -p "$RUN_TMPDIR" installer_XXXXXX.sh)
                curl_app_source "$app"
                # bun's installer unpacks a zip, and unzip is in neither
                # distro's base install.
                [ "$app" = bun ] && ensure_cmd unzip
                # Ollama ships .tar.zst only; its installer stops without zstd.
                [ "$app" = ollama ] && ensure_cmd zstd
                # --compressed: a CDN edge has served Antigravity's script gzip-
                # encoded unasked, which plain curl writes out undecoded. Whatever
                # comes back must still start with #! before a shell sees it; one
                # retry, then the app fails rather than running a binary blob.
                _dlok=0
                # Pi's installer stops without Node.js 22.19+ and npm (3: no
                # download, its own error below).
                [ "$app" = pi-cli ] && ! ensure_pi_node && _dlok=3
                for _try in 1 2; do
                    [ "$_dlok" -eq 3 ] && break
                    if curl -fsSL --compressed "$_curl_url" -o "$_tmpsh" 2>/dev/null; then
                        _dlok=1
                        [ "$(head -c2 "$_tmpsh")" = '#!' ] && { _dlok=2; break; }
                    fi
                    [ "$_try" -eq 1 ] && sleep 2
                done
                if [ "$_dlok" -eq 3 ]; then
                    error "${C_ACCENT}${_lbl}${C_RESET}: needs Node.js ${PI_NODE_MIN}+ and npm, and neither the package manager nor nodejs.org provided them"
                    FAILED+=("$_lbl")
                elif [ "$_dlok" -eq 1 ]; then
                    error "${C_ACCENT}${_lbl}${C_RESET}: the downloaded installer is not a shell script"
                    FAILED+=("$_lbl")
                elif [ "$_dlok" -eq 2 ]; then
                    substep "Running installer..."
                    _cenv=()  ; [ -n "${APP_CURL_ENV[$app]:-}" ]  && read -ra _cenv  <<< "${APP_CURL_ENV[$app]}"
                    _cargs=() ; [ -n "${APP_CURL_ARGS[$app]:-}" ] && read -ra _cargs <<< "${APP_CURL_ARGS[$app]}"
                    # OpenCode's script asks the rate-limited GitHub API for the
                    # latest version and gives up without it (a CI run failed on
                    # it); handed VERSION, it never asks. Only a 1.x tag: this is
                    # the OpenCode 1 installer, it exits 1 on a 2.x VERSION, and
                    # upstream says GitHub's Latest may become OpenCode 2.
                    if [ "$app" = opencode ] && _v=$(github_latest_tag anomalyco/opencode) && [[ "$_v" == v1.* ]]; then
                        _cenv+=("VERSION=${_v#v}")
                    fi
                    # A nodejs.org Node from ensure_pi_node, ahead of the rest.
                    # An array element, not APP_CURL_ENV, which splits on the
                    # spaces a WSL PATH is full of; env takes the later PATH.
                    [ "$app" = pi-cli ] && _cenv+=("PATH=$PI_NODE_DIR/current/bin:${CURL_APP_PATH}:$PATH")
                    # </dev/null: a vendor installer must never read this
                    # script's stdin — under `curl … | bash` that is the rest of
                    # the download stream, and on a terminal it is the keys the
                    # remaining prompts are waiting for.
                    # setsid for Devin: its script ends by running `devin setup`,
                    # an interactive login with no flag to skip it, which opens
                    # the terminal itself — </dev/null does not reach it, and it
                    # waits forever. With no controlling terminal it says "Login
                    # canceled" and exits 1, which the binary check below absorbs.
                    # Pi's opens /dev/tty three times: a raw-mode keypress to
                    # pick install/uninstall, a PATH line for the rc file (a
                    # write into this repo), and "Start pi now? [Y/n]", which
                    # execs pi. With no terminal it takes the default action and
                    # skips the other two.
                    _nott=(); case "$app" in devin|pi-cli) _nott=(setsid -w) ;; esac
                    # Wispr Flow's asks on /dev/tty whether to take over Omarchy's
                    # dictation keys when another backend has them; with no
                    # terminal it keeps that backend and prints how to switch.
                    # Omarchy only: elsewhere its sudo needs the terminal, where
                    # the password is cached. wtype, the package it would have
                    # used sudo for there, goes in first.
                    if [ "$app" = wispr-flow ] && command -v omarchy-dictation-use &>/dev/null; then
                        ensure_cmd wtype
                        _nott=(setsid -w)
                    fi
                    # One retry, as for updates: a vendor endpoint that drops a
                    # single request is not a failed install. Kimi's script looks
                    # its version up with one curl and no retry, and lost it on two
                    # distros of one CI run. An exit with the binary already in
                    # place (Devin's cancelled login) is not retried.
                    for _try in 1 2; do
                        "${_nott[@]}" env PATH="${CURL_APP_PATH}:$PATH" "${_cenv[@]}" "$_shell" "$_tmpsh" "${_cargs[@]}" </dev/null
                        _rc=$?
                        { [ "$_rc" -eq 0 ] || { [ -n "$_bin" ] && curl_app_installed "$_bin"; } || [ "$_try" -eq 2 ]; } && break
                        sleep 3; substep "${C_DIM}Retrying the installer...${C_RESET}"
                    done
                    # Verified against reality, the way the package path is, and
                    # the binary is the verdict rather than the exit status. An
                    # installer that swallows its own failure and exits 0 leaves
                    # nothing behind and still fails here; Devin's, which installs
                    # cleanly and *then* exits 1 because the login it launched was
                    # cancelled, is not a failed install. Only an app with no
                    # APP_BIN entry to probe has nothing but the status to go on.
                    _ok=1
                    if [ -n "$_bin" ] && ! curl_app_installed "$_bin"; then _ok=0; fi
                    if [ "$_ok" -eq 1 ] && { [ -n "$_bin" ] || [ "$_rc" -eq 0 ]; }; then
                        success "${C_ACCENT}${_lbl}${C_RESET} installed"
                        app_open_hint "$app"
                        INSTALLED+=("$_lbl")
                    elif [ "$_rc" -ne 0 ]; then
                        error "Installer exited with error for ${C_ACCENT}${_lbl}${C_RESET}"
                        FAILED+=("$_lbl")
                    else
                        error "Installer finished but ${C_ACCENT}${_bin}${C_RESET} is not on PATH"
                        FAILED+=("$_lbl")
                    fi
                else
                    error "Download failed for ${C_ACCENT}${_lbl}${C_RESET} — check network"
                    FAILED+=("$_lbl")
                fi
                rm -f "$_tmpsh"
                unset _tmpsh _curl_url _shell _cenv _cargs _rc _ok _dlok _try _v
            fi
        else
            _pkg="${RESOLVED_APP_PKG[$app]}"
            if [ -n "${_app_was_installed[$app]:-}" ]; then
                substep "${C_ACCENT}${_lbl}${C_RESET} already installed — updating..."
            elif pkg_installed "$_pkg"; then
                # Live check: the batch pass above may have just installed
                # this one, which the pre-run snapshot above knows nothing of.
                substep "${C_ACCENT}${_lbl}${C_RESET} installed"
            else
                substep "Installing ${C_ACCENT}${_lbl}${C_RESET}..."
            fi
            case "$_type" in
                pacman|paru) arch_install "$_pkg" ;;
                apt)    apt_install "$_pkg" ;;
                dnf)    dnf_install "$_pkg" ;;
                nix)    nix_install "$_pkg" ;;
                brave)
                    case "$DISTRO" in
                        fedora)
                            case "$app" in
                                brave-stable) ensure_brave_fedora stable "$_pkg" ;;
                                brave-beta)   ensure_brave_fedora beta   "$_pkg" ;;
                            esac ;;
                        *)
                            case "$app" in
                                brave-stable) ensure_brave_deb stable "$_pkg" ;;
                                brave-beta)   ensure_brave_deb beta   "$_pkg" ;;
                            esac ;;
                    esac
                    ;;
                vscode|vscode-insiders)
                    if [[ "$DISTRO" == "fedora" ]]; then ensure_vscode_fedora "$_pkg"
                    else ensure_vscode_deb "$_pkg"; fi ;;
                alacritty) ensure_alacritty_deb ;;
                neovim)
                    if [[ "$DISTRO" == "debian" ]]; then ensure_neovim_deb
                    else sys_install "$_pkg"; fi ;;
                wezterm) ensure_wezterm_deb ;;
                claude-desktop) ensure_claude_desktop_deb ;;
                chatgpt) ensure_chatgpt_arch ;;
                slack) ensure_slack_deb ;;
                discord-canary) ensure_discord_canary_deb ;;
                bitwarden) ensure_bitwarden_deb ;;
                localsend) ensure_localsend_deb ;;
                syncthing)
                    if [[ "$DISTRO" == "debian" ]]; then ensure_syncthing_deb
                    else sys_install "$_pkg"; fi ;;
                docker)
                    case "$DISTRO" in
                        fedora) ensure_docker_fedora ;;
                        debian) ensure_docker_deb ;;
                        *)      sys_install "$_pkg" ;;
                    esac ;;
            esac
            if pkg_installed "$_pkg"; then
                if [[ "$app" == "wezterm" ]]; then
                    # Silent — no menu row, no plan line: it is part of what
                    # "wezterm" means here, not a separate thing to pick. It
                    # says "Installing" itself, and only when it is missing.
                    install_symbols_font \
                        || substep "${C_YELLOW}Could not install the symbols font — glyphs may not render${C_RESET}"
                elif [[ "$app" == "flatpak" ]]; then
                    substep "Adding Flathub remote..."
                    ensure_flathub_remote \
                        || substep "${C_YELLOW}Could not add Flathub — add it manually${C_RESET}"
                elif [[ "$app" == "vicinae" ]]; then
                    vicinae_postinstall
                    substep "${C_DIM}Toggle command: ${C_ACCENT}vicinae toggle${C_RESET} ${C_DIM}— bind it to a hotkey in your compositor${C_RESET}"
                elif [[ "$app" == "obs-studio" ]]; then
                    # Both are required, not extras: without v4l2loopback-dkms
                    # the Start Virtual Camera button fails at runtime, and
                    # without qt6-wayland OBS falls back to XWayland (blurry UI,
                    # broken screen capture) on a Wayland session. Which names,
                    # per distro, is OBS_EXTRA_PKGS (empty on Fedora and NixOS,
                    # which get OBS_VCAM_HINT instead).
                    # Asked first: on a re-run "Installing …" for two packages
                    # that are already there is the summary telling a lie.
                    _obs_missing=0
                    for _obs_p in "${OBS_EXTRA_PKGS[@]}"; do
                        pkg_installed "$_obs_p" || _obs_missing=1
                    done
                    if [ "$_obs_missing" -eq 1 ]; then
                        substep "Installing ${OBS_EXTRA_PKGS[*]}..."
                        sys_install "${OBS_EXTRA_PKGS[@]}" &>/dev/null 2>&1 \
                            || substep "${C_YELLOW}Could not install ${OBS_EXTRA_PKGS[*]}${C_RESET} ${C_DIM}— OBS itself is installed; the virtual camera will not work until they are${C_RESET}"
                    fi
                    [ -z "$OBS_VCAM_HINT" ] || substep "${C_DIM}${OBS_VCAM_HINT}${C_RESET}"
                elif [[ "$app" == "docker" ]]; then
                    if [[ "$DISTRO" == "arch" ]] && ! { pkg_installed docker-compose && pkg_installed docker-buildx; }; then
                        substep "Installing docker-compose and docker-buildx..."
                        # The app is called "Docker + Compose" and the plan
                        # promises both. Losing compose silently and still
                        # reporting the app done is the label telling a lie.
                        pacman_install docker-compose docker-buildx &>/dev/null 2>&1 \
                            || substep "${C_YELLOW}Could not install docker-compose/docker-buildx${C_RESET} ${C_DIM}— docker itself is installed${C_RESET}"
                    fi
                    docker_postinstall
                elif [[ "$app" == "syncthing" ]]; then
                    # Both packages ship the user unit and neither enables it.
                    # Starting a daemon that opens a sync port is left to the
                    # person who knows which folders it should share.
                    substep "${C_DIM}Start it: ${C_ACCENT}systemctl --user enable --now syncthing${C_RESET}${C_DIM} — web UI on 127.0.0.1:8384${C_RESET}"
                    substep "${C_DIM}On a server, ${C_ACCENT}sudo loginctl enable-linger $(id -un)${C_RESET}${C_DIM} keeps it up after you log out${C_RESET}"
                fi
                # After the install, not before: stowing a theme for something
                # that failed to install leaves a config with nothing to read
                # it. Same call the configs loop and the dep tools make, so the
                # backup and delete rules are the same ones too.
                if has_side_config "$app"; then
                    _cdir="$(side_config_dir "$app")"
                    if stow_config "$_cdir"; then
                        substep "${C_DIM}Config stowed → ${XDG_SHOWN}/${_cdir}/${C_RESET}"
                    else
                        FAILED+=("${_lbl} config")
                    fi
                fi
                success "${C_ACCENT}${_lbl}${C_RESET} done"
                INSTALLED+=("$_lbl")
            else
                error "Failed to install ${C_ACCENT}${_lbl}${C_RESET}"
                install_error_tail
                FAILED+=("$_lbl")
            fi
        fi
    done
    unset app _lbl _type _pkg _bin _cdir _app_was_installed
fi

# ── Step 5c½: point Claude Code at the statusline ────────────────────────────
# Either trigger is enough, and both are the same intent: the config is the
# statusline's settings, the app is the thing that renders it. One call site
# rather than one in each loop, so picking both cannot wire it twice.
if printf '%s\n' "${SELECTED[@]}" | grep -qx ccstatusline \
   || printf '%s\n' "${APPS[@]}" | grep -qx claude-code; then
    info "Claude Code statusline..."
    # Every step closes its own box. Without this the next header opens inside
    # this one and the whole run reads as one unterminated block — but "ready"
    # is only true when ours is actually the statusLine in that file.
    _sl_ok=0; wire_claude_statusline && _sl_ok=1
    # After the apps loop, so a bun queued with it is already here. Claude
    # Code blanks the line for a command it cannot run, and says nothing.
    # Before success, which closes the box.
    curl_app_installed bun \
        || substep "${C_YELLOW}bun is not installed${C_RESET} ${C_DIM}— the statusline stays blank until it is: ${C_ACCENT}install.sh --apps=bun${C_RESET}"
    if [ "$_sl_ok" -eq 1 ]; then
        success "Statusline ready"
    else
        success "Statusline unchanged"
    fi
    unset _sl_ok
fi

# ── Step 5d: strip repo traces (private mode) ────────────────────────────────
if [ "$STRIP_REPO" -eq 1 ]; then
    info "Stripping repo traces..."
    strip_repo_traces; _strip_rc=$?
    case "$_strip_rc" in
      0)
        substep "${C_DIM}${DOTFILES_SHOWN} is now a plain folder — symlinks still resolve${C_RESET}"
        substep "${C_DIM}Re-run any time with: ${C_ACCENT}bash ${DOTFILES_SHOWN}/install.sh${C_RESET}"
        substep "${C_DIM}Only pulling new changes needs a clone — nothing else does${C_RESET}"
        # Gated on the specific fact, not on the general run having gone well.
        if [ -e "$DOTFILES_DIR/.git" ]; then
            error ".git is still there — this checkout is still identifiable"
            FAILED+=("private mode")
        else
            success "No git metadata left"
        fi
        ;;
      2)
        error "Could not remove: ${C_RED}${STRIP_SURVIVED[*]}${C_RESET}"
        substep "Remove by hand: ${C_ACCENT}rm -rf ${DOTFILES_DIR}/{${STRIP_SURVIVED[*]// /,}}${C_RESET}"
        substep "${C_DIM}Until then this checkout is still identifiable as a clone${C_RESET}"
        FAILED+=("private mode")
        ;;
      *)
        error "Refused — ${DOTFILES_DIR} does not look like the dotfiles checkout"
        FAILED+=("private mode")
        ;;
    esac
    unset _strip_rc
fi

# Ensure background font cache rebuild is completed before reporting summary
if [ -n "${FC_CACHE_PID:-}" ]; then
    wait "$FC_CACHE_PID" 2>/dev/null || true
    FC_CACHE_PID=""
fi

# ── Step 6: summary ───────────────────────────────────────────────────────────
echo -e "${C_MAIN}${C_BOLD} ${G_TOP} ${G_SUM} Summary${C_RESET}"

if [ "${#INSTALLED[@]}" -gt 0 ]; then
    echo -e "${C_MAIN}${C_BOLD} ${G_MID}  ${C_GREEN}${G_OK} ${C_RESET}Installed (${#INSTALLED[@]}): ${C_ACCENT}$(join_list "${INSTALLED[@]}")${C_RESET}"
fi
if [ "${#BACKED_UP[@]}" -gt 0 ]; then
    echo -e "${C_MAIN}${C_BOLD} ${G_MID}  ${C_YELLOW}${G_DOT} ${C_RESET}Backed up (${#BACKED_UP[@]}): ${C_DIM}$(join_list "${BACKED_UP[@]}")${C_RESET}"
fi
if [ "${#FAILED[@]}" -gt 0 ]; then
    echo -e "${C_MAIN}${C_BOLD} ${G_MID}  ${C_RED}${G_FAIL} ${C_RESET}Failed (${#FAILED[@]}):    ${C_RED}$(join_list "${FAILED[@]}")${C_RESET}"
fi
if [ "${#UPDATE_FAILED[@]}" -gt 0 ]; then
    echo -e "${C_MAIN}${C_BOLD} ${G_MID}  ${C_YELLOW}${G_DOT} ${C_RESET}Update failed, kept the installed version (${#UPDATE_FAILED[@]}): ${C_YELLOW}$(join_list "${UPDATE_FAILED[@]}")${C_RESET}"
fi
if [ "${#AUR_SIG_SKIPPED[@]}" -gt 0 ]; then
    echo -e "${C_MAIN}${C_BOLD} ${G_MID}  ${C_RED}${C_BOLD}${G_FAIL} ${C_RESET}${C_RED}${C_BOLD}Installed WITHOUT signature verification (${#AUR_SIG_SKIPPED[@]}): ${C_RESET}${C_RED}$(join_list "${AUR_SIG_SKIPPED[@]}")${C_RESET}"
fi
if [ "${#INSTALLED[@]}" -gt 0 ] && omarchy_wt_wanted; then
    echo -e "${C_MAIN}${C_BOLD} ${G_MID}  ${C_YELLOW}${G_DOT} ${C_RESET}${C_YELLOW}${OMARCHY_WT_MSG}${C_RESET}"
fi
_elapsed=$(( SECONDS - START_TS ))
echo -e "${C_MAIN}${C_BOLD} ${G_MID}  ${C_DIM}${G_DOT} ${C_RESET}${C_DIM}took $(( _elapsed / 60 ))m $(( _elapsed % 60 ))s${C_RESET}"

if [ "${#INSTALLED[@]}" -gt 0 ]; then
    echo -e "${C_MAIN}${C_BOLD} ${G_END} ${C_GREEN}${G_OK} ${C_RESET}Restart your terminal to apply changes.\n"
else
    echo -e "${C_MAIN}${C_BOLD} ${G_END} ${C_RED}${G_FAIL} ${C_RESET}Nothing was installed.\n"
fi

# Exit status reflects the summary: a partial install used to look identical to
# a clean one to anything calling this — including the curl bootstrap, which
# execs us and passes our status straight back.
[ "${#FAILED[@]}" -gt 0 ] && exit 1
exit 0

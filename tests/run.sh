#!/usr/bin/env bash
# Runs install.sh end to end against stubbed package managers, in a sandboxed
# HOME, on a real pty. Nothing outside the work directory is touched.
#
#   bash tests/run.sh
#
# Exit status is 0 only if every assertion passed.

set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORK="${WORK:-$(mktemp -d "${TMPDIR:-/tmp}/dotfiles-tests_XXXXXX")}"
export WORK
# KEEP_WORK=1 leaves the sandbox behind. A failing scenario is close to
# undebuggable without it: every assertion reads clean.txt, and clean.txt is
# inside the tree this trap removes.
if [ -n "${KEEP_WORK:-}" ]; then
    trap 'echo; echo "work dir kept: $WORK"' EXIT
else
    trap 'rm -rf "$WORK"' EXIT
fi

source "$HERE/stubs.sh"
# stubs.sh sets `set -e` so its own setup aborts on a failed heredoc or mkdir.
# It is *sourced*, though, so the flag would stay on for the rest of this file
# — and this file is a test runner: it expects commands to fail and asserts on
# how. Line 9 deliberately chose `-uo pipefail` without `-e`; restore that.
set +e
source "$HERE/harness.sh"

echo "work dir: $WORK"
echo

# Keystroke scripts. Prompt order, for a run that reaches them all:
#   [menus] · privacy (1 key, numbered lists only) ·
#   existing configs (1 key, only with something of yours in the way) · Proceed?
#
# A plain file of bytes is enough only where every prompt is a line read:
# `read -n 1` switches the tty to raw mode and the pending input queue is
# dropped with it, so anything typed ahead of a pick2 is gone by the time it
# asks. The two single-key prompts used to be the first thing every run asked
# for exactly that reason; they come after the selection now, so any run that
# can reach one is driven by a script that waits for it (answer, below).
# Trailing Enters are padding: `script` delivers EOF to exactly one read and
# blocks every one after it, so a file that runs out one prompt early hangs for
# the full timeout instead of failing an assertion. Every prompt past the last
# meaningful key defaults to yes on Enter.
printf '\n\n\n\n\n'        > "$WORK/k-sel"      # selection came from --configs/--tools/--apps
printf ''                  > "$WORK/k-none"     # nothing at all — for runs that must not read a key
printf 'n\n'              > "$WORK/k-no"       # one "no" nobody is allowed to read — see the unattended Proceed
# k-private is gone: a run whose selection comes from the environment is not
# asked about privacy at all, it is told — DOTFILES_PRIVATE=1 / --private.
# The menu is driven by a *script* rather than a file of bytes: it puts the
# terminal in raw mode, which throws away anything already in the input queue,
# so its keys have to be sent once it is actually on screen. These wait for it.
cat > "$WORK/k-lib.sh" <<'FEED'
wait_for() {            # wait_for <text> — until it shows up in the transcript
    local n=300
    while (( n-- > 0 )); do
        grep -qs -- "$1" "$FEED_OUT" && return 0
        sleep 0.1
    done
    return 1
}
# Wait for a prompt, give the read behind it a moment to start, then type.
answer()    { wait_for "$1"; sleep 0.3; printf "$2"; sleep 0.3; }
menu_up()   { wait_for 'ctrl-d review'; sleep 0.3; }
# A dry run ends at the plan instead of asking; either one ends the script.
confirm()   { wait_for 'Proceed\|dry run'; printf '\n'; sleep 1; }
FEED

# The numbered lists: config 2, no tools, no apps. On every box these run on
# that is bash, and the seeded ~/.bashrc is the user's — so after the privacy
# question comes the existing-configs one, and both take Enter.
cat > "$WORK/k-num.sh" <<'FEED'
. "$WORK/k-lib.sh"
answer 'Choice (e.g. 1 4' '2\n'
answer 'Choice (e.g. 1 2' '\n'
answer 'Choice (e.g. 1 3' '\n'
answer 'remove and scrub everything above' '\n'    # privacy → keep
answer 'wipe cleanly, no backup kept' '\n'         # ~/.bashrc is yours → backup
confirm
FEED

cat > "$WORK/k-tui.sh" <<'FEED'
. "$WORK/k-lib.sh"
menu_up
printf ' '; sleep 0.3                # tick the row under the cursor
printf '\004'; sleep 0.4             # ctrl-d → review
printf '\004'                        # ctrl-d → accept
confirm
FEED

cat > "$WORK/k-tui-zsh.sh" <<'FEED'
. "$WORK/k-lib.sh"
menu_up
printf '\033[B'; sleep 0.3            # down to bash
printf '\033[B'; sleep 0.3            # down to zsh
printf ' '; sleep 0.4                # tick it — starship and the tools follow
printf '\004'; sleep 0.4
printf '\004'
confirm
FEED

cat > "$WORK/k-tui-esc.sh" <<'FEED'
. "$WORK/k-lib.sh"
menu_up
printf ' '; sleep 0.3
printf '\033'; sleep 1               # esc — cancels the whole run
FEED
# Attended, but every prompt a line read: the numbered lists pick git, then
# Proceed, then "no" to stopping the updater that holds the apt lock.
printf '6\n\n\n\nn\n\n\n\n' > "$WORK/k-lock-no"
# --restore-bash skips every prompt above it and asks exactly one question.
printf '\n\n'          > "$WORK/k-restore"    # Proceed? → yes
printf 'n\n'           > "$WORK/k-restore-no" # Proceed? → no
# k-del likewise: --backup-mode=delete says it, rather than arrowing to it.

echo "── static ───────────────────────────────────────────────"
for f in install.sh linux.sh doctor.sh .github/smoke.sh; do
    if bash -n "$HERE/../$f" 2>/dev/null; then note "$f" "parses"; else bad "$f" "syntax error"; fi
done
if command -v zsh >/dev/null && zsh -n "$HERE/../zsh/.zshrc" 2>/dev/null; then
    note ".zshrc" "parses"
elif command -v zsh >/dev/null; then
    bad ".zshrc" "syntax error"
fi
if command -v fastfetch >/dev/null; then
    if fastfetch --config "$HERE/../fastfetch/config.jsonc" >/dev/null 2>&1; then
        note "fastfetch/config.jsonc" "parses"
    else
        bad "fastfetch/config.jsonc" "does not parse"
    fi
fi
echo

echo "── scenarios ────────────────────────────────────────────"

# 1. The VPS case: Ubuntu 24.04, headless, ordinary sudo user, strict sudoers.
run ubuntu-headless ubuntu "$WORK/k-sel" \
    DOTFILES_CONFIGS="zsh,git" SSH_CONNECTION="10.0.0.2 22 10.0.0.1 22"
check   ubuntu-headless 0
want    ubuntu-headless 'Dep tools: .*fzf'                'fzf comes with zsh, as a tool'
want    ubuntu-headless 'zsh needs these for its aliases' 'zsh pulls the toolchain'
want    ubuntu-headless 'adding starship'                 'zsh pulls starship'
want    ubuntu-headless 'ssh -O exit'                     'SSH multiplexing hint'
nowant  ubuntu-headless 'Failed \([1-9]'                  'nothing failed'
# ZSH_TOOLS, not every tool: exactly what .zshrc calls, in that order — fzf
# included, now that it is a tools-tab row rather than something every run
# installed before the menu.
want    ubuntu-headless 'adding bat eza fd zoxide pay-respects lazygit fzf yazi$' \
                                                          'zsh pulls ZSH_TOOLS, in order'
nowant  ubuntu-headless 'Dep tools: .*(btop|lazydocker|jq|atuin|tmux)' \
                                                          'and nothing .zshrc never calls'
d="$WORK/run/ubuntu-headless"
grep -qxF yazi "$d/state/installed" \
    && note ubuntu-headless "yazi installed from its release .deb" \
    || bad  ubuntu-headless "yazi never reached apt"
# eza came in with zsh, and its theme with it. The stub apt-cache reports no
# candidate — Debian 12's answer — so the archive is skipped for eza's repo.
[ -L "$d/home/.config/eza/theme.yml" ] \
    && note ubuntu-headless "eza's Catppuccin theme stowed" \
    || bad  ubuntu-headless "no ~/.config/eza/theme.yml symlink"
[ -s "$d/etc/apt/sources.list.d/gierens.list" ] \
    && note ubuntu-headless "no eza in the archive, so eza's own repo" \
    || bad  ubuntu-headless "eza's repo was never added"

# 2. Same box, logged in as root, with no sudo at all.
run ubuntu-root ubuntu "$WORK/k-sel" DOTFILES_CONFIGS="zsh" STUB_FAKE_ROOT=1
check   ubuntu-root 0
want    ubuntu-root 'Running as root'                     'root path taken'
want    ubuntu-root 'Installed \('                        'installs work as root'

# 3. Debian 12 on a terminal that cannot draw the menu (TERM=dumb, which is the
#    harness default) — the numbered lists have to carry the whole selection.
STUB_NO_FZF=1 run debian-nofzf debian "$WORK/k-num.sh" STUB_NO_FZF=1
check   debian-nofzf 0
want    debian-nofzf 'cannot draw the menu'               'fallback taken'
want    debian-nofzf 'Choice \(e.g. 1 4'                  'numbered list drawn'
want    debian-nofzf 'Installed \('                       'installs work'

# 3b. Fedora and NixOS take their own package managers (dnf / nix profile),
#     not apt. git+bat only — zsh would pull pay-respects' release .rpm path.
run     fedora-git fedora "$WORK/k-sel" DOTFILES_CONFIGS="git" DOTFILES_TOOLS="bat"
check   fedora-git 0
want    fedora-git 'Fedora'                               'header names Fedora'
want    fedora-git 'dnf ready'                            'dnf prep ran'
want    fedora-git 'Installed \('                         'installs work'
grep -qxF bat "$WORK/run/fedora-git/state/installed" \
    && note fedora-git "bat via dnf" || bad fedora-git "bat not installed"

run     nix-git nix "$WORK/k-sel" DOTFILES_CONFIGS="git" DOTFILES_TOOLS="bat"
check   nix-git 0
want    nix-git 'NixOS'                                   'header names NixOS'
want    nix-git 'nix ready'                               'nix prep ran'
want    nix-git 'Installed \('                            'installs work'
# Host PATH may already have bat (sysbin mirror), so nix_install is a no-op —
# the summary still has to name it.
want    nix-git 'Installed \(2\): bat, git'               'bat counted as installed'

# 4. A third-party repo is broken, so every apt-get update exits non-zero.
STUB_BROKEN_REPO=1 run ubuntu-badrepo ubuntu "$WORK/k-sel" \
    DOTFILES_CONFIGS="git" STUB_BROKEN_REPO=1
check   ubuntu-badrepo 0
want    ubuntu-badrepo 'did not refresh cleanly'                  'broken index reported'
want    ubuntu-badrepo 'Failing source is configured in'          'names the source file'
want    ubuntu-badrepo 'apt ready \(index refreshed with errors\)' 'success is qualified'
nowant  ubuntu-badrepo '\[ok\] apt ready$'                        'no bare success claim'

# 5. Arch desktop, colour + glyphs on a real pty — catches ${VAR} leaks.
# STUB_TERM and STUB_LANG have to be *prefixes*: the harness expands them in its
# own shell to build the child's TERM/LANG, so passing them as arguments only
# sets variables nothing reads.
STUB_TERM=xterm-256color STUB_LANG=en_US.UTF-8 run arch-desktop arch "$WORK/k-sel" \
    DOTFILES_CONFIGS="zsh,git"
check   arch-desktop 0
want    arch-desktop 'Installed \('                       'pacman path works'

# 5b. Arch box that already has yay: it is used as-is, nothing is built.
STUB_YAY_ONLY=1 run arch-yay arch "$WORK/k-sel" \
    DOTFILES_CONFIGS="git" STUB_YAY_ONLY=1
check   arch-yay 0
want    arch-yay 'yay already installed'          'existing helper reused'
nowant  arch-yay 'bootstrap yay'                  'no bootstrap'
nowant  arch-yay 'Cloning'                        'nothing cloned from the AUR'

# 5c. No helper at all. Bootstrapping one used to happen before the menu, on
#     every Arch run, whatever was picked — so it is planned now, and only for
#     a run with something headed for the AUR. orca is AUR-only, git is not.
#     Dry runs: the plan is the assertion, and nothing may be built for real.
STUB_NO_AUR=1 RUN_ARGS="--dry-run --apps=orca" run arch-noaur arch "$WORK/k-sel"
check   arch-noaur 0
want    arch-noaur 'bootstrap yay'                'an AUR package puts yay in the plan'
nowant  arch-noaur 'Cloning'                      'and a dry run builds nothing'
STUB_NO_AUR=1 RUN_ARGS="--dry-run --configs=git" run arch-noaur-repo arch "$WORK/k-sel"
check   arch-noaur-repo 0
nowant  arch-noaur-repo 'bootstrap yay'           'a repo-only run needs no AUR helper'
# A paru on PATH that cannot start is not a helper: picking it failed every AUR
# install with "libalpm.so.15: cannot open shared object file".
STUB_PARU_BROKEN=1 RUN_ARGS="--dry-run --apps=orca" run arch-paru-broken arch "$WORK/k-sel" STUB_PARU_BROKEN=1
check   arch-paru-broken 0
want    arch-paru-broken 'bootstrap yay'          'a paru that cannot start is not used'
nowant  arch-paru-broken 'paru already installed' 'and it is not reported as present'
# The bootstrap itself, not just its plan row: yay from yay-bin, then paru from
# its AUR source package. Not paru-bin: 2.1.0 (still the newest) needs
# libalpm.so.15, which pacman 7.1 no longer ships.
STUB_AUR_BUILD=1 STUB_NO_AUR=1 run arch-aur-boot arch "$WORK/k-sel" \
    DOTFILES_APPS=orca STUB_AUR_BUILD=1 STUB_NO_AUR=1
check   arch-aur-boot 0
want    arch-aur-boot 'yay installed'             'yay is installed'
want    arch-aur-boot 'paru installed'            'and paru'
want    arch-aur-boot 'Building paru from source' 'paru is the one built from source'
want    arch-aur-boot 'Installed \('              'and the AUR app installs through them'
nowant  arch-aur-boot 'paru-bin'                  'paru-bin is never tried'
[ "$(tr '\n' ' ' < "$WORK/run/arch-aur-boot/state/aur-clones" 2>/dev/null)" = 'https://aur.archlinux.org/yay-bin.git https://aur.archlinux.org/paru.git ' ] \
    && note arch-aur-boot 'the clones are yay-bin.git and paru.git' || bad arch-aur-boot 'the clones are yay-bin.git and paru.git'
STUB_AUR_BUILD=fail STUB_NO_AUR=1 run arch-aur-bootfail arch "$WORK/k-sel" \
    DOTFILES_APPS=orca STUB_AUR_BUILD=fail STUB_NO_AUR=1
want    arch-aur-bootfail 'No AUR helper could be built' 'a failed bootstrap is said'
want    arch-aur-bootfail 'Failed \('               'and the AUR app fails on its own line'
# A paru-bin that cannot start (what every paru-bin install is on pacman 7.1)
# would block the build as a conflict: it and its -debug go first.
STUB_AUR_BUILD=1 STUB_PARU_BROKEN=1 \
    run arch-aur-parubin arch "$WORK/k-sel" DOTFILES_APPS=orca STUB_AUR_BUILD=1 STUB_PARU_BROKEN=1
check   arch-aur-parubin 0
want    arch-aur-parubin 'Removing .*paru-bin, paru-bin-debug' 'the broken paru-bin is replaced'
[ "$(tr '\n' ' ' < "$WORK/run/arch-aur-parubin/state/removed" 2>/dev/null)" = 'paru-bin paru-bin-debug ' ] \
    && note arch-aur-parubin 'paru-bin and paru-bin-debug are removed' || bad arch-aur-parubin 'paru-bin and paru-bin-debug are removed'

# A PPA that Launchpad does not hand over on the first try: add_ppa retries
# instead of failing the entry (ulauncher on Ubuntu 24.04, one CI run).
RUN_ARGS=--gui run ppa-retry ubuntu "$WORK/k-sel" DOTFILES_CONFIGS=ulauncher STUB_PPA_FAILS=1
check   ppa-retry 0
want    ppa-retry 'ulauncher installed'           'ulauncher installs on the second try'
[ "$(cat "$WORK/run/ppa-retry/state/ppa-calls" 2>/dev/null)" = 2 ] \
    && note ppa-retry 'add-apt-repository was tried twice' || bad ppa-retry 'add-apt-repository was not retried'

# ChatGPT: OpenAI's script configures its repo and stops at pacman's prompt;
# the install is then a non-interactive -Syu of ours. Without the repo (the
# script failed before adding it) nothing is attempted.
STUB_OAI_REPO=1 run chatgpt-arch arch "$WORK/k-sel" DOTFILES_APPS=chatgpt DOTFILES_GUI=1 STUB_OAI_REPO=1
check   chatgpt-arch 0
grep -qxF chatgpt-bin "$WORK/run/chatgpt-arch/state/installed" \
    && note chatgpt-arch 'chatgpt-bin installed from the repo the script added' || bad chatgpt-arch 'chatgpt-bin was not installed'
run chatgpt-norepo arch "$WORK/k-sel" DOTFILES_APPS=chatgpt DOTFILES_GUI=1
want    chatgpt-norepo 'Failed \(1\):.*ChatGPT' 'no repo, no install: ChatGPT fails on its own line'

# 5d. No stow. It is only needed to link something, so it is installed after
#     Proceed and only then: a config run gets it, an apps-only run does not.
#     The host's own stow is kept out of the sandbox for exactly this.
STUB_NO_STOW=1 run nostow-config ubuntu "$WORK/k-sel" DOTFILES_CONFIGS="git"
check   nostow-config 0
want    nostow-config 'install stow'              'the plan lists it'
want    nostow-config 'stow installed'            'and it is installed after Proceed'
grep -qxF stow "$WORK/run/nostow-config/state/installed" \
    && note nostow-config "stow came from apt" || bad nostow-config "stow was never installed"
[ -L "$WORK/run/nostow-config/home/.gitconfig" ] \
    && note nostow-config "and git was stowed with it" || bad nostow-config "~/.gitconfig not stowed"
STUB_NO_STOW=1 run nostow-apps ubuntu "$WORK/k-sel" DOTFILES_APPS="hermes"
check   nostow-apps 0
nowant  nostow-apps 'stow'                        'an apps-only run never mentions stow'
grep -qxF stow "$WORK/run/nostow-apps/state/installed" \
    && bad nostow-apps "stow installed for a run that links nothing" \
    || note nostow-apps "stow left uninstalled"

# 6. WSL: real Ubuntu userland, no Linux-side fonts worth installing.
run ubuntu-wsl ubuntu "$WORK/k-sel" DOTFILES_CONFIGS="zsh" WSL_DISTRO_NAME=Ubuntu
check   ubuntu-wsl 0
want    ubuntu-wsl 'WSL'                                  'WSL detected'

# 7. Private mode with a working git (uses git config --unset).
run ubuntu-private ubuntu "$WORK/k-sel" DOTFILES_CONFIGS="fastfetch" DOTFILES_PRIVATE=1
check   ubuntu-private 0
want    ubuntu-private 'private'                          'private selected'

# 8. Private mode where git does nothing when asked — the scrub must notice and
#    finish with sed rather than report a success it did not achieve.
STUB_DEAD_GIT=1 run ubuntu-private-deadgit ubuntu "$WORK/k-sel" \
    DOTFILES_CONFIGS="fastfetch" DOTFILES_PRIVATE=1 STUB_DEAD_GIT=1
check   ubuntu-private-deadgit 0
nowant  ubuntu-private-deadgit 'Still present in'         'no leftover identity'

# 9. A dead PPA left by an earlier run breaks every refresh; ours to clean up.
STUB_DEAD_PPA=1 run ubuntu-deadppa ubuntu "$WORK/k-sel" \
    DOTFILES_CONFIGS="git" STUB_DEAD_PPA=1
check   ubuntu-deadppa 0
want    ubuntu-deadppa 'Removed a dead source from an earlier run' 'stale PPA cleaned up'
want    ubuntu-deadppa '\[ok\] apt ready$'                      'index healthy afterwards'
want    ubuntu-deadppa 'kept as .*\.bak'                         'moved aside, not deleted'
[ -e "$WORK/run/ubuntu-deadppa/etc/apt/sources.list.d/lazygit-team-ubuntu-release-noble.sources.bak" ] \
    && note ubuntu-deadppa 'dead source kept as .bak' \
    || bad  ubuntu-deadppa 'dead source was deleted, not moved aside'

# 9b. A flaky network is not a dead repo: the user's own docker.list stays.
STUB_FLAKY_DOCKER=1 run ubuntu-flakydocker ubuntu "$WORK/k-sel" \
    DOTFILES_CONFIGS="git" STUB_FLAKY_DOCKER=1
nowant  ubuntu-flakydocker 'Removed a dead source'                'unresolvable host is not a dead repo'
[ -e "$WORK/run/ubuntu-flakydocker/etc/apt/sources.list.d/docker.list" ] \
    && note ubuntu-flakydocker 'docker.list still in place' \
    || bad  ubuntu-flakydocker 'docker.list was removed over a network error'

# 10. A selection on the command line means nobody is at the keyboard, same as
# the Proceed? prompt — so the updater is stopped without asking rather than
# hanging forever on `DOTFILES_CONFIGS=… curl … | bash` with no one there to
# answer. No keystrokes needed: with UNATTENDED=1 there is no prompt to feed.
STUB_LOCKED=1 run ubuntu-locked-yes ubuntu "$WORK/k-sel" \
    DOTFILES_CONFIGS="git" STUB_LOCKED=1
check   ubuntu-locked-yes 0
want    ubuntu-locked-yes 'Still locked by unattended-upgr'  'names the holder'
want    ubuntu-locked-yes 'not asked, no one at the keyboard' 'stopped without asking'
want    ubuntu-locked-yes 'Lock released'                    'holder stopped'
want    ubuntu-locked-yes 'Installed \('                     'install proceeds'

# 11. Genuinely attended (no DOTFILES_CONFIGS/TOOLS/APPS, so UNATTENDED stays
# 0) and the user declines — must fail cleanly, not thrash. The privacy and
# backup-mode prompts are answered by their own flags so every question left
# is a line read: the numbered lists pick git, Proceed, and then the lock,
# which the apt refresh only meets after Proceed now. The declined lock is
# what fails git's install, and with it the run.
STUB_LOCKED=1 run ubuntu-locked-no ubuntu "$WORK/k-lock-no" \
    STUB_LOCKED=1 DOTFILES_PRIVATE=1 DOTFILES_BACKUP_MODE=backup
check   ubuntu-locked-no 1
want    ubuntu-locked-no 'Still locked by unattended-upgr'   'names the holder'
want    ubuntu-locked-no 'Left running'                      'choice respected'
nowant  ubuntu-locked-no 'Stale package index'               'no pointless retry noise'

# 12. dpkg left half-configured by something that was force-quit.
STUB_DPKG_INTERRUPTED=1 run ubuntu-dpkg-broken ubuntu "$WORK/k-sel" \
    DOTFILES_CONFIGS="git" STUB_DPKG_INTERRUPTED=1
check   ubuntu-dpkg-broken 0
want    ubuntu-dpkg-broken 'dpkg was left half-configured'   'detected'
want    ubuntu-dpkg-broken 'Installed \('                    'repaired and continued'

# 13. Picking bash stows the rc and keeps a pristine copy of the original.
run ubuntu-bash ubuntu "$WORK/k-sel" DOTFILES_CONFIGS="bash"
check   ubuntu-bash 0
want    ubuntu-bash 'pristine copy'   'says it is keeping one'
d="$WORK/run/ubuntu-bash/home"
[ -L "$d/.bashrc" ]      && note ubuntu-bash "~/.bashrc is stowed" || bad ubuntu-bash "~/.bashrc not stowed"
[ -f "$d/.bashrc.orig" ] && note ubuntu-bash "pristine copy kept"  || bad ubuntu-bash "no pristine copy"
grep -q 'hand interactive bash to zsh' "$d/.bashrc.orig" 2>/dev/null \
    && bad ubuntu-bash "pristine copy carries a hook" || note ubuntu-bash "pristine copy is hook-free"

# 14. bash and zsh together: the hand-off hook must not be written into the
#     rc we just stowed, which is a symlink into the checkout.
run ubuntu-bash-zsh ubuntu "$WORK/k-sel" DOTFILES_CONFIGS="bash,zsh"
check   ubuntu-bash-zsh 0
want    ubuntu-bash-zsh 'leaving ~/.bashrc as a working bash' 'hook skipped'
d="$WORK/run/ubuntu-bash-zsh/home/dotfiles/bash/.bashrc"
if [ -f "$d" ] && ! grep -q 'hand interactive bash to zsh' "$d"; then
    note ubuntu-bash-zsh "repo bash/.bashrc not written into"
else
    bad  ubuntu-bash-zsh "hook leaked into the repo's bash/.bashrc"
fi

# 15. An existing starship.toml is the user's, and is left where it is.
STUB_PRESEED_STARSHIP=1 run ubuntu-keepstar ubuntu "$WORK/k-sel" \
    DOTFILES_CONFIGS="starship"
check   ubuntu-keepstar 0
want    ubuntu-keepstar 'Keeping your existing' 'existing starship.toml kept'
want    ubuntu-keepstar 'starship left as-is'    'and does not claim it installed one'
nowant  ubuntu-keepstar 'starship installed'     'nor say so on the way out'
nowant  ubuntu-keepstar 'Installed \(1\): starship' 'nor count it in the summary'
if [ -f "$WORK/run/ubuntu-keepstar/home/.config/starship.toml" ] \
   && ! [ -L "$WORK/run/ubuntu-keepstar/home/.config/starship.toml" ] \
   && grep -q 'MINE' "$WORK/run/ubuntu-keepstar/home/.config/starship.toml"; then
    note ubuntu-keepstar "still their own file, untouched"
else
    bad  ubuntu-keepstar "their starship.toml was replaced"
fi

# 15a. A symlink at ~/.zshrc that is not ours. backup_file used to rm any
#      symlink outright — in backup mode, whose whole promise is that nothing
#      goes away without a .bak. Someone keeping their rc in a sync folder lost
#      the link and never saw a word about it.
STUB_PRESEED_FOREIGN_ZSHRC=1 run ubuntu-foreignlink ubuntu "$WORK/k-sel" \
    DOTFILES_CONFIGS="zsh"
check   ubuntu-foreignlink 0
d="$WORK/run/ubuntu-foreignlink/home"
if [ -L "$d/.zshrc.bak" ]; then
    note ubuntu-foreignlink "their symlink was moved aside, not deleted"
else
    bad  ubuntu-foreignlink "their ~/.zshrc symlink vanished with no .bak"
fi
# Announced when it happens, and again at the end: a hundred lines later, the
# question is where the old file went, and scrolling back for it is the answer
# this used to have.
want    ubuntu-foreignlink 'Backed up \(1\): .*~/.zshrc.bak' \
                                                  'and the summary says where it went'
if [ -f "$d/Sync/zshrc" ] && grep -q 'MINE' "$d/Sync/zshrc"; then
    note ubuntu-foreignlink "the file behind it is untouched"
else
    bad  ubuntu-foreignlink "the file the link pointed at was damaged"
fi
if [ -L "$d/.zshrc" ] && [ "$(readlink -f "$d/.zshrc")" != "$(readlink -f "$d/Sync/zshrc")" ]; then
    note ubuntu-foreignlink "and ours is stowed in its place"
else
    bad  ubuntu-foreignlink "the repo's .zshrc was not stowed"
fi

# 15b. Apps without dotfiles: the config menu is skippable, so nothing of the
#      user's is touched and the backup question is never asked.
run ubuntu-appsonly ubuntu "$WORK/k-sel" DOTFILES_APPS="docker"
check   ubuntu-appsonly 0
want    ubuntu-appsonly 'No configs selected'      'empty config menu accepted'
want    ubuntu-appsonly 'nothing names them'       'fonts skipped with no configs'
nowant  ubuntu-appsonly 'Nothing selected'         'run continues to the apps'
d="$WORK/run/ubuntu-appsonly/home"
[ -e "$d/.zshrc" ] || [ -e "$d/.config/starship.toml" ] \
    && bad ubuntu-appsonly "a config was stowed anyway" \
    || note ubuntu-appsonly "no config stowed"

# 15c. ... but three empty menus still means there is nothing to do.
run ubuntu-nothing ubuntu "$WORK/k-sel"
check   ubuntu-nothing 0
want    ubuntu-nothing 'Nothing selected'          'empty run stops'
nowant  ubuntu-nothing 'Installation plan'         'stops before the plan'

# 15d. Hermes: one curl installer, identical on all three distros, and a
#      headless SSH box is where it is most wanted — so it is never in
#      GUI_APPS and these runs are headless. The stub installer exits 1
#      unless --skip-setup reaches it, which is what would otherwise stall
#      the run on Hermes' interactive setup wizard.
for _d in arch debian ubuntu; do
    run   hermes-$_d "$_d" "$WORK/k-sel" DOTFILES_APPS="hermes" \
          SSH_CONNECTION="10.0.0.2 22 10.0.0.1 22"
    check hermes-$_d 0
    want  hermes-$_d 'Hermes Agent'  'hermes reached the summary'
    [ -x "$WORK/run/hermes-$_d/home/.local/bin/hermes" ] \
        && note hermes-$_d "hermes binary installed" \
        || bad  hermes-$_d "no hermes binary"
done
unset _d

# 15e. The Antigravity CLI installs itself as `agy`, so APP_BIN is the only
#      thing tying the two names together — and it was the one curl app with no
#      entry. A second pass over the same sandbox is what shows it: with the
#      binary already in ~/.local/bin, an empty APP_BIN means an empty probe,
#      which never matches, so the run redownloads and reruns the vendor
#      installer — the same blind spot that skips the post-install check.
run     agy-first ubuntu "$WORK/k-sel" DOTFILES_APPS="antigravity-cli"
check   agy-first 0
[ -x "$WORK/run/agy-first/home/.local/bin/agy" ] \
    && note agy-first "installed as agy, not as antigravity-cli" \
    || bad  agy-first "no agy binary"
# `agy install` appends its PATH line to .bashrc/.zshrc/.profile unconditionally,
# through our links and into the repo; the throwaway HOME is what catches it.
grep -qs 'Added by Antigravity' "$WORK/run/agy-first/home/.bashrc" \
    && bad  agy-first "agy's PATH line reached the real ~/.bashrc" \
    || note agy-first "agy's rc-file write went to the throwaway HOME"
rerun   agy-again agy-first "$WORK/k-sel" DOTFILES_APPS="antigravity-cli"
check   agy-again 0
want    agy-again 'Antigravity CLI already installed' 'the plan finds agy on PATH'
want    agy-again 'agy stub update'                    'and updates it with agy update'
nowant  agy-again 'Downloading installer'             'no second run of the installer'

# 15e2. A download that is not a script (a CDN edge sending an undecoded or
#       foreign body) is never handed to a shell: retried once, and if it is
#       still binary the app fails by name while the others install. A binary
#       first answer followed by a good one installs.
run     dl-binary ubuntu "$WORK/k-sel" DOTFILES_APPS="antigravity-cli bun" \
        STUB_BINARY_DL='*antigravity*'
check   dl-binary 1
want    dl-binary 'Antigravity CLI: the downloaded installer is not a shell script' 'binary body fails the app with a clear message'
want    dl-binary 'Failed \(1\): .*Antigravity CLI' 'and it is in the failure list'
nowant  dl-binary 'Installer exited'  'the garbage was never executed'
nowant  dl-binary 'cannot execute binary' 'by any shell'
[ -e "$WORK/run/dl-binary/home/.local/bin/agy" ] \
    && bad  dl-binary "agy appeared although its installer was not a script" \
    || note dl-binary "no agy binary"
[ -x "$WORK/run/dl-binary/home/.bun/bin/bun" ] \
    && note dl-binary "the other app still installed" \
    || bad  dl-binary "bun did not install"
run     dl-retry ubuntu "$WORK/k-sel" DOTFILES_APPS="antigravity-cli" \
        STUB_BINARY_DL='*antigravity*' STUB_BINARY_DL_TIMES=1
check   dl-retry 0
nowant  dl-retry 'not a shell script' 'the retry got a script'
[ -x "$WORK/run/dl-retry/home/.local/bin/agy" ] \
    && note dl-retry "installed after one bad download" \
    || bad  dl-retry "no agy binary after retry"

# 15f. A GitHub-release .deb is an unsigned binary going into a root install,
#      so where upstream publishes a checksum it is checked. sinelaw/fresh is
#      the one of the four that does; the curl stub serves it for that repo
#      only, exactly as the real releases do.
run     debian-deb-sha debian "$WORK/k-sel" DOTFILES_CONFIGS="fresh"
check   debian-deb-sha 0
nowant  debian-deb-sha 'Checksum mismatch'            'a matching checksum is silent'
grep -qxF fresh-editor "$WORK/run/debian-deb-sha/state/installed" \
    && note debian-deb-sha "verified .deb installed" \
    || bad  debian-deb-sha "verification blocked a good .deb"

# 15g. Same run with the served checksum pointing at other bytes — a tampered
#      or truncated download. This is the assertion the whole change exists
#      for: apt must never be handed that file.
STUB_BAD_SHA=1 run debian-deb-badsha debian "$WORK/k-sel" \
    DOTFILES_CONFIGS="fresh" STUB_BAD_SHA=1
check   debian-deb-badsha 1
want    debian-deb-badsha 'Checksum mismatch'          'mismatch is reported, not swallowed'
want    debian-deb-badsha 'Refusing to install'        'and says what it did about it'
want    debian-deb-badsha 'installer said:'            'the failure line carries a reason of its own'
want    debian-deb-badsha 'checksum mismatch on .*refused' 'a one-line one, not apt'"'"'s words'
grep -qxF fresh-editor "$WORK/run/debian-deb-badsha/state/installed" \
    && bad  debian-deb-badsha "apt installed the .deb anyway" \
    || note debian-deb-badsha "nothing was installed"
# 15h. The rest of the curl apps, in one pass. Each installs into its own bin
#      dir — the reason CURL_APP_PATH exists at all — and each of the real ones
#      appends a PATH block to ~/.zshrc unless it is handed the opt-out that
#      APP_CURL_ARGS/APP_CURL_ENV carries. ~/.zshrc is a stow symlink into the
#      checkout by the time the apps loop runs, so that write lands on a tracked
#      dotfile; the stub installers do it whenever the opt-out is missing, which
#      is what makes "no rc file was touched" an assertion rather than a hope.
run     curlapps ubuntu "$WORK/k-sel" DOTFILES_CONFIGS="zsh" \
        DOTFILES_APPS="claude-code,codex-cli,cursor-cli,opencode,kimi-code,muse,ori,bun,tailscale"
check   curlapps 0
d="$WORK/run/curlapps/home"
for b in .local/bin/claude .local/bin/codex .local/bin/cursor-agent .opencode/bin/opencode \
         .kimi-code/bin/kimi .local/bin/muse .local/bin/ori .bun/bin/bun; do
    [ -x "$d/$b" ] && note curlapps "${b##*/} installed in ${b%/*}" \
                   || bad  curlapps "no ${b##*/} at ~/$b"
done
nowant  curlapps 'is not on PATH'    'every installer produced its binary'
[ "$(cat "$WORK/run/curlapps/state/opencode-version" 2>/dev/null)" = 1.2.3 ] \
    && note curlapps 'opencode is handed VERSION from the /latest redirect, not the API' \
    || bad  curlapps 'opencode was not handed the latest version'
# GitHub's Latest becoming OpenCode 2 must not reach the OpenCode 1 installer.
run     opencode-v2 ubuntu "$WORK/k-sel" DOTFILES_APPS="opencode" STUB_OPENCODE_TAG=v2.2.5
check   opencode-v2 0
if [ -z "$(cat "$WORK/run/opencode-v2/state/opencode-version" 2>/dev/null)" ]; then
    note opencode-v2 'a 2.x Latest is not handed to the OpenCode 1 installer'
else
    bad  opencode-v2 'opencode was handed a 2.x VERSION'
fi
nowant  curlapps 'Failed \('         'nothing failed'
# Tailscale is the exception to the line above it: no bin dir under $HOME, a
# system one, because its installer drives the package manager as root instead
# of dropping a binary. Both halves are asserted — the binary the verdict is
# read from, and the daemon, which is the thing you actually wanted installed.
[ -x "$WORK/run/curlapps/bin/tailscale" ] \
    && note curlapps "tailscale installed in the system bin, not under \$HOME" \
    || bad  curlapps "no tailscale on PATH after its installer ran"
grep -q 'systemctl enable --now tailscaled' "$WORK/run/curlapps/state/sudo.log" \
    && note curlapps "tailscaled was enabled" \
    || bad  curlapps "the installer never enabled tailscaled"
# The login is a separate step from the install and nothing else would say so.
want    curlapps 'sudo tailscale up'  'and the run says how to log in'
want    curlapps 'systemctl enable --now tailscaled' 'and names the service'
# Both rc files and the checkout behind the symlink, in one sweep — an append
# to ~/.zshrc follows it into the repo copy, which is the damage that matters.
# Not .git, here or in the three sweeps below: a checkout where a conflict in
# tests/stubs.sh was resolved with rerere on carries these very strings in
# .git/rr-cache, and every sweep failed on a clean run.
if grep -rqs --exclude-dir=.git 'STUB PATH BLOCK\|STUB COMPLETIONS' "$d"; then
    bad  curlapps "an installer edited a shell rc — an opt-out did not arrive"
else
    note curlapps "no installer touched a shell rc"
fi

# Second pass over the same sandbox: found where they were left, not reinstalled.
rerun   curlapps-again curlapps "$WORK/k-sel" \
        DOTFILES_APPS="claude-code,codex-cli,cursor-cli,opencode,kimi-code,muse,ori,bun,tailscale"
check   curlapps-again 0
want    curlapps-again 'Claude Code CLI already installed' 'found in ~/.local/bin'
# The update commands are run, not just printed: each stub binary echoes the
# arguments it was handed back at the transcript.
want    curlapps-again 'already installed — will update .claude update.' \
                                                           'the plan discloses the update first'
want    curlapps-again 'installer runs again to update'      'and names the reinstall for opencode'
want    curlapps-again 'claude stub update'                'claude update ran'
want    curlapps-again 'codex stub update'                 'codex update ran'
want    curlapps-again 'agent stub update'                 'cursor-agent update ran'
want    curlapps-again 'ori stub update'                   'ori update ran'
want    curlapps-again 'Run claude in a terminal to open it' 'and says how to launch it'
want    curlapps-again 'Opencode CLI already installed'   'found in ~/.opencode/bin'
want    curlapps-again 'Kimi Code CLI already installed'   'found in ~/.kimi-code/bin'
want    curlapps-again 'ORI Harness already installed'     'ORI found in ~/.local/bin'
want    curlapps-again 'Bun already installed'             'found in ~/.bun/bin'
# The split APP_UPDATE encodes, asserted from both sides: an app with an update
# command runs it and never re-downloads, and an app with an empty value has no
# updater but an idempotent installer, so that installer runs again. Bun is
# neither — not an interactive CLI, so not in the map at all, and left alone.
nowant  curlapps-again 'Downloading installer for .*(Claude Code|Codex|Cursor|ORI|Bun)' \
                                                          'no installer runs twice where there is an updater'
want    curlapps-again 'Downloading installer for .*Opencode CLI' \
                                                          'opencode has none, so its installer reruns'
want    curlapps-again 'Downloading installer for .*Kimi Code CLI' \
                                                          'and so does kimi'
want    curlapps-again 'Downloading installer for .*Muse Code' \
                                                          'and muse'
want    curlapps-again 'Run ori in a terminal to open it'  'an app in the map says how to launch it'
want    curlapps-again 'Run muse in a terminal to open it' 'including one with no update command'
# tailscale is in neither half of APP_UPDATE: the package manager updates it, so
# a second run must not re-drive sudo and the package manager — and must still
# print the login, which is the one step an "already installed" app can still be
# missing. That line comes from the branch no other app reaches.
want    curlapps-again 'Tailscale already installed'  'the package manager owns its updates, so it is left alone'
nowant  curlapps-again 'Downloading installer for .*Tailscale' \
                                                          'and its installer does not run again'
want    curlapps-again 'sudo tailscale up'            'but the login is still spelled out'

# 15h2. A vendor updater that fails on an app already on disk is not a failed
#       app — the working version is still there, so it is a warning and the run
#       carries on. codex's stub binary is the one that can fail on demand.
rerun   curlapps-badupd curlapps "$WORK/k-sel" \
        DOTFILES_APPS="codex-cli" STUB_UPDATE_FAILS=1
check   curlapps-badupd 0
want    curlapps-badupd 'Update failed — keeping the installed version' 'the failure is reported'
want    curlapps-badupd 'Codex CLI done'   'and the app still counts as installed'
nowant  curlapps-badupd 'Failed \('        'nothing reached the failure list'
nowant  curlapps-badupd 'Downloading installer' 'a failed update is not a reinstall'
want    curlapps-badupd 'Update failed, kept the installed version \(1\): .*Codex CLI' \
                                            'and the final summary carries it too, not just the inline note'
# A dropped connection is retried once before it counts as a failed update.
rerun   curlapps-updretry curlapps "$WORK/k-sel" \
        DOTFILES_APPS="codex-cli" STUB_UPDATE_FAILS=once
check   curlapps-updretry 0
want    curlapps-updretry 'Retrying the update'     'a failed update is tried again'
nowant  curlapps-updretry 'Update failed'           'and a second try that works is no failure'
# The same for a fresh install: a vendor installer that fails once (Kimi's
# version lookup, two distros of one CI run) runs again before the app fails.
run     curl-instretry ubuntu "$WORK/k-sel" DOTFILES_APPS="kimi-code" STUB_INSTALL_FAILS=once
check   curl-instretry 0
want    curl-instretry 'Retrying the installer'   'a failed install is tried again'
nowant  curl-instretry 'Failed \('                'and a second try that works is no failure'
run     curl-instfail ubuntu "$WORK/k-sel" DOTFILES_APPS="kimi-code" STUB_INSTALL_FAILS=1
check   curl-instfail 1
want    curl-instfail 'Installer exited with error for' 'two failed tries are still a failed app'
# uv already on disk (Mistral's installer pins one into ~/.local/bin first) is
# brought to the latest by its own self-updater, not left where it was.
run     uv-first ubuntu "$WORK/k-sel" DOTFILES_APPS="uv"
rerun   uv-again uv-first "$WORK/k-sel" DOTFILES_APPS="uv"
check   uv-again 0
want    uv-again 'uv self update'                   'a uv that is already there self-updates'

# 15h2b. Tailscale's own version of the Devin shape. The real installer runs
#        under `set -eu` and its pacman arm does not guard `systemctl enable
#        --now`, so on a host with no systemd it exits non-zero *after* the
#        package is installed and the binary is on PATH. The binary is the
#        verdict: that is an installed app with a warning, not a failed one.
run     ts-nosystemd arch "$WORK/k-sel" \
        DOTFILES_APPS="tailscale" STUB_TS_NO_SYSTEMD=1
check   ts-nosystemd 0
want    ts-nosystemd 'Tailscale installed'  'the binary on PATH is what decides'
want    ts-nosystemd 'sudo tailscale up'    'and the login still gets said'
nowant  ts-nosystemd 'Failed \('            'a non-zero installer did not fail the app'

# 15h3. gh and git-delta are in Ubuntu universe and Debian trixie but NOT in
#       bookworm, which is the release this repo still supports — so the apt
#       name existing is not enough, and ensure_gh_deb has to fall back to the
#       upstream release .deb. Taking the name out of the stub's package list is
#       exactly what bookworm looks like from the installer's side.
build_root "$WORK/run/deb-gh-fallback" ubuntu
sed -i '/^gh$/d' "$WORK/run/deb-gh-fallback/state/available"
RUN_ARGS="--tools=gh" install_pass \
    "$WORK/run/deb-gh-fallback" "$WORK/run/deb-gh-fallback" "$WORK/k-sel"
check   deb-gh-fallback 0
nowant  deb-gh-fallback 'Failed to install gh'  'apt missing it is not the end of the road'
grep -qxF gh "$WORK/run/deb-gh-fallback/state/installed" \
    && note deb-gh-fallback "installed from the upstream release .deb" \
    || bad  deb-gh-fallback "no gh after the release-deb fallback"

# 15i. bun is the one curl app with a prerequisite of its own: the installer
#      unpacks a zip, so ensure_cmd unzip has to run first, and unzip is in neither
#      distro's base install. Apps only — the font step wants unzip too, and
#      with no config selected it never runs, so this stays about bun. The stub
#      installer exits 1 without unzip, so a dropped ensure_cmd unzip fails here.
STUB_NO_UNZIP=1 run bun-unzip ubuntu "$WORK/k-sel" DOTFILES_APPS="bun"
check   bun-unzip 0
grep -qxF unzip "$WORK/run/bun-unzip/state/installed" \
    && note bun-unzip "ensure_cmd unzip installed it first" \
    || bad  bun-unzip "unzip was never installed"
[ -x "$WORK/run/bun-unzip/home/.bun/bin/bun" ] \
    && note bun-unzip "bun installed" || bad bun-unzip "no bun binary"

# 15j. Devin is the curl app that installs cleanly and *then* fails: its
#      installer ends by running `devin setup`, an interactive login with no
#      flag to skip it, which exits non-zero the moment it is cancelled. The
#      binary is on disk and the exit status says failure, so the run has to
#      believe the binary. The stub reproduces both halves, and reads a line
#      from stdin as well — which only produces anything if </dev/null failed
#      to reach it, i.e. if a real run would have stalled on that login. Arch
#      and Ubuntu because a missing APP_TYPE_DEB entry is the way this lands on
#      `apt install devin` instead; Debian takes the identical branch.
for _d in arch ubuntu; do
    run    devin-$_d "$_d" "$WORK/k-sel" DOTFILES_APPS="devin" \
           SSH_CONNECTION="10.0.0.2 22 10.0.0.1 22"
    check  devin-$_d 0
    want   devin-$_d 'Devin CLI installed'  'a cancelled login is not a failed install'
    nowant devin-$_d 'Failed \('            'and nothing reached the failure list'
    nowant devin-$_d 'Retrying the installer' 'and an exit with the binary in place is not retried'
    [ -x "$WORK/run/devin-$_d/home/.local/bin/devin" ] \
        && note devin-$_d "devin binary installed" \
        || bad  devin-$_d "no devin binary"
done
unset _d
rerun   devin-again devin-ubuntu "$WORK/k-sel" DOTFILES_APPS="devin"
check   devin-again 0
want    devin-again 'Devin CLI already installed' 'found in ~/.local/bin'
want    devin-again 'devin stub update'           'and updates it with devin update'
want    devin-again 'Run devin in a terminal'     'and says how to launch it'
nowant  devin-again 'Downloading installer'       'no second run of the installer'

# 15k. Grok is the bluntest of the rc-file writers: no opt-out flag, no check
#      for its bin dir already being on PATH, and it resolves symlinks before
#      writing — so left alone it appends its block to the tracked zsh/.zshrc
#      through the stow link. `zsh` is selected here for exactly that reason,
#      and the sweep below looks inside the checkout too. Its other write is
#      the pair of symlinks it drops into ~/.local/bin when ~/.grok/bin is not
#      on PATH, which is what the CURL_APP_PATH entry is for.
run     grok ubuntu "$WORK/k-sel" DOTFILES_CONFIGS="zsh" DOTFILES_APPS="grok-cli"
check   grok 0
want    grok 'Grok CLI installed'  'grok reached the summary'
d="$WORK/run/grok/home"
[ -x "$d/.grok/bin/grok" ] && note grok "grok installed in ~/.grok/bin" \
                           || bad  grok "no grok binary"
if grep -rqs --exclude-dir=.git 'STUB PATH BLOCK (grok)' "$d"; then
    bad  grok "grok edited a shell rc — SHELL=/bin/sh did not arrive"
else
    note grok "no rc file was touched"
fi
[ -e "$d/.local/bin/agent" ] \
    && bad  grok "grok symlinked itself into ~/.local/bin as well" \
    || note grok "left ~/.local/bin alone"

# 15l. Mistral is a wrapper around uv, which puts the rc-file writer one level
#      down: uv's installer shotguns its PATH line into .profile, .bashrc,
#      .zshrc and .zshenv alike, and the third of those is the stow symlink
#      into the checkout — hence `zsh`, so there is one to write through.
#      UV_NO_MODIFY_PATH=1 is the only opt-out that reaches that far, and it
#      only reaches it by inheritance, so a dropped APP_CURL_ENV entry lands
#      as a tracked dotfile with a PATH block appended to it.
run     mistral ubuntu "$WORK/k-sel" DOTFILES_CONFIGS="zsh" DOTFILES_APPS="mistral-cli"
check   mistral 0
want    mistral 'Mistral CLI installed'  'mistral reached the summary'
d="$WORK/run/mistral/home"
[ -x "$d/.local/bin/vibe" ] && note mistral "vibe installed in ~/.local/bin" \
                            || bad  mistral "no vibe binary"
if grep -rqs --exclude-dir=.git 'STUB PATH BLOCK (uv)' "$d"; then
    bad  mistral "uv edited a shell rc — UV_NO_MODIFY_PATH did not arrive"
else
    note mistral "no rc file was touched"
fi

# 15m'. kitty.conf needs cursor_trail (0.37+). Debian 12 / Ubuntu 24.04 archives
#      are older (0.26 / 0.32) and take kitty's own installer; a 0.41 archive is used as is.
RUN_ARGS=--gui run kitty-old ubuntu "$WORK/k-sel" DOTFILES_CONFIGS="kitty" STUB_APT_CANDIDATE="0.32.2-2"
check   kitty-old 0
d="$WORK/run/kitty-old/home"
[ -x "$d/.local/kitty.app/bin/kitty" ] && [ -L "$d/.local/bin/kitty" ] && [ -L "$d/.local/bin/kitten" ] \
    && note kitty-old "old archive kitty: official installer, linked into ~/.local/bin" \
    || bad  kitty-old "kitty.app not installed or not linked"
grep -qs "^Exec=$d/.local/kitty.app/bin/kitty" "$d/.local/share/applications/kitty.desktop" \
    && grep -qs "^TryExec=$d/.local/kitty.app/bin/kitty" "$d/.local/share/applications/kitty.desktop" \
    && grep -qs "^Icon=$d/.local/kitty.app/share/icons" "$d/.local/share/applications/kitty-open.desktop" \
    && note kitty-old "desktop files point at kitty.app" || bad kitty-old "desktop files not rewritten"
RUN_ARGS=--gui run kitty-new ubuntu "$WORK/k-sel" DOTFILES_CONFIGS="kitty" STUB_APT_CANDIDATE="0.41.1-1"
check   kitty-new 0
[ -e "$WORK/run/kitty-new/home/.local/kitty.app" ] \
    && bad  kitty-new "used kitty's installer although the archive's 0.41 is new enough" \
    || note kitty-new "a new-enough archive kitty is taken as it is"
# 15m. eza comes from eza's own apt repo, upstream's latest, whatever the
#      archive has: Debian 13's 0.21 and Ubuntu 24.04's 0.18 alike (the user
#      chose upstream's latest for the dev tools over the archive's).
run     eza-archive ubuntu "$WORK/k-sel" DOTFILES_TOOLS="eza" STUB_APT_CANDIDATE="0.21.0-1+b1"
check   eza-archive 0
grep -qs 'deb.gierens.de' "$WORK/run/eza-archive/etc/apt/sources.list.d/gierens.list" \
    && note eza-archive "even the archive's 0.21 is passed over for eza's own repo" \
    || bad  eza-archive "eza did not come from its own repo"
[ -L "$WORK/run/eza-archive/home/.config/eza/theme.yml" ] \
    && note eza-archive "and its theme stowed" || bad eza-archive "no theme.yml symlink"
run     eza-old ubuntu "$WORK/k-sel" DOTFILES_TOOLS="eza" STUB_APT_CANDIDATE="0.18.2-1"
check   eza-old 0
grep -qs 'deb.gierens.de' "$WORK/run/eza-old/etc/apt/sources.list.d/gierens.list" \
    && note eza-old "Ubuntu 24.04's 0.18 is passed over for eza's own repo" \
    || bad  eza-old "an eza too old for the theme came from the archive"

# 15n. The new tools with no .deb anywhere: lazydocker and atuin are release
#      tarballs (atuin only where the archive lacks it, as on Ubuntu 24.04 —
#      hence the sed), unpacked into /usr/local/bin, which the harness points
#      at this scenario's own bin. yazi is a release .deb, jq upstream's bare
#      binary, and ncdu the plain archive package.
build_root "$WORK/run/deb-newtools" ubuntu
sed -i '/^atuin$/d' "$WORK/run/deb-newtools/state/available"
RUN_ARGS="--tools=jq,yazi,atuin,lazydocker,ncdu" install_pass \
    "$WORK/run/deb-newtools" "$WORK/run/deb-newtools" "$WORK/k-sel"
check   deb-newtools 0
nowant  deb-newtools 'Failed \('  'every new tool installed'
d="$WORK/run/deb-newtools"
for b in lazydocker atuin jq; do
    [ -x "$d/bin/$b" ] && note deb-newtools "$b unpacked from its release tarball into /usr/local/bin" \
                       || bad  deb-newtools "no $b binary after the tarball install"
done
for p in ncdu yazi; do
    grep -qxF "$p" "$d/state/installed" && note deb-newtools "$p installed" \
                                         || bad  deb-newtools "$p missing"
done
# A second run finds the tarball binaries through PKG_BIN rather than
# downloading them again — dpkg has never heard of either.
rerun   deb-newtools-again deb-newtools "$WORK/k-sel" DOTFILES_TOOLS="lazydocker,atuin"
check   deb-newtools-again 0
want    deb-newtools-again 'lazydocker already installed' 'lazydocker found outside dpkg'
want    deb-newtools-again 'atuin already installed'      'and so is atuin'

# 15o. The new apps on Arch: five from extra, LocalSend (localsend-bin) and
#      Claude Desktop through the AUR, and Ollama through its own installer, tailscale-style —
#      root via the cached sudo, the binary in a system bin, the unit enabled
#      by the installer. --gui because four of them need a display.
RUN_ARGS=--gui run arch-newapps arch "$WORK/k-sel" \
    DOTFILES_APPS="zed,uv,bitwarden,keepassxc,localsend,syncthing,ollama,claude-desktop"
check   arch-newapps 0
nowant  arch-newapps 'Failed \('  'every new app installed'
d="$WORK/run/arch-newapps"
for p in zed uv bitwarden-bin keepassxc syncthing localsend-bin claude-desktop; do
    grep -qxF "$p" "$d/state/installed" && note arch-newapps "$p installed" \
                                         || bad  arch-newapps "$p missing"
done
for p in localsend-bin claude-desktop; do
    grep -qxF "$p" "$d/state/aur-installed" 2>/dev/null \
        && note arch-newapps "$p came through the AUR helper" \
        || bad  arch-newapps "$p never reached the AUR fallback"
done
[ -x "$d/bin/ollama" ] && note arch-newapps "ollama installed by its own installer" \
                       || bad  arch-newapps "no ollama on PATH after its installer ran"
grep -q 'systemctl enable ollama' "$d/state/sudo.log" \
    && note arch-newapps "and the installer enabled ollama.service" \
    || bad  arch-newapps "the installer never enabled ollama.service"
want    arch-newapps 'ollama run <model>'  'the run says how to start a chat'
want    arch-newapps 'systemctl --user enable --now syncthing' 'and how to start syncthing'

# 15p. The same apps on Debian 12, where every one takes a different road: the
#      archive (keepassxc), Syncthing's own apt repo (the archive's is 1.19),
#      a vendor .deb behind a 302 (bitwarden) and a release .deb (localsend).
RUN_ARGS=--gui run debian-newapps debian "$WORK/k-sel" \
    DOTFILES_APPS="bitwarden,keepassxc,localsend,syncthing"
check   debian-newapps 0
nowant  debian-newapps 'Failed \('  'every new app installed'
d="$WORK/run/debian-newapps"
for p in bitwarden keepassxc localsend syncthing; do
    grep -qxF "$p" "$d/state/installed" && note debian-newapps "$p installed" \
                                         || bad  debian-newapps "$p missing"
done
if grep -qs 'https://apt.syncthing.net/ syncthing stable-v2' "$d/etc/apt/sources.list.d/syncthing.list"; then
    note debian-newapps "syncthing.list points at Syncthing's stable-v2 channel"
else
    bad  debian-newapps "syncthing.list missing or not the stable-v2 channel"
fi
[ -s "$d/etc/apt/keyrings/syncthing-archive-keyring.gpg" ] \
    && note debian-newapps "its keyring written" || bad debian-newapps "syncthing keyring missing"

# 15p2. zoxide: Debian 12's 0.4.3 breaks `zoxide init zsh` under Zinit, so an
#       old archive candidate takes upstream's release .deb and a 0.9+ one apt.
run     zoxide-old ubuntu "$WORK/k-sel" DOTFILES_TOOLS="zoxide" STUB_APT_CANDIDATE="0.4.3-1"
check   zoxide-old 0
grep -qs 'ajeetdsouza/zoxide/.*zoxide_1.0_amd64.deb' "$WORK/run/zoxide-old/state/deb_urls" \
    && note zoxide-old "a 0.4.3 archive candidate is passed over for the release .deb" \
    || bad  zoxide-old "zoxide 0.4.3 was not replaced by the release .deb"
run     zoxide-new ubuntu "$WORK/k-sel" DOTFILES_TOOLS="zoxide" STUB_APT_CANDIDATE="0.9.3-1"
check   zoxide-new 0
grep -qs 'ajeetdsouza/zoxide/.*zoxide_1.0_amd64.deb' "$WORK/run/zoxide-new/state/deb_urls" \
    && note zoxide-new "a 0.9.3 archive candidate is passed over too: upstream's latest" \
    || bad  zoxide-new "zoxide 0.9.3 came from the archive, not upstream's .deb"

# 15p3. LocalSend's .deb omits the tray library it links; it must be pulled.
grep -qxF libayatana-appindicator3-1 "$WORK/run/debian-newapps/state/installed" \
    && note debian-newapps "localsend came with libayatana-appindicator3-1" \
    || bad  debian-newapps "localsend's tray library was not installed"

# 15p4. ghostty needs GTK4 4.14+: absent on Debian 12, offered on 13 and Ubuntu.
RUN_ARGS="--list --gui" run ghostty-deb12 debian "$WORK/k-none"
check   ghostty-deb12 0
nowant  ghostty-deb12 'ghostty' 'Debian 12 has no GTK4 new enough for ghostty'
RUN_ARGS="--list --gui" STUB_DEBIAN_CODENAME=trixie run ghostty-deb13 debian "$WORK/k-none"
check   ghostty-deb13 0
want    ghostty-deb13 'ghostty' 'Debian 13 offers ghostty'
RUN_ARGS="--list --gui" run ghostty-ubu ubuntu "$WORK/k-none"
check   ghostty-ubu 0
want    ghostty-ubu 'ghostty' 'Ubuntu offers ghostty'
# The ghostty-ubuntu installer builds for 24.04/26.04/26.10 only, and a
# derivative is judged by the release it is built on: Mint 21 (vanessa) is
# jammy underneath, LMDE 6 (faye) is bookworm.
RUN_ARGS="--list --gui" STUB_UBUNTU_CODENAME=jammy run ghostty-jammy ubuntu "$WORK/k-none"
check   ghostty-jammy 0
nowant  ghostty-jammy 'ghostty' 'Ubuntu 22.04 is refused by the installer, so not offered'
RUN_ARGS="--list --gui" STUB_UBUNTU_CODENAME=vanessa STUB_OS_EXTRA='UBUNTU_CODENAME=jammy' \
    run ghostty-mint21 ubuntu "$WORK/k-none"
check   ghostty-mint21 0
nowant  ghostty-mint21 'ghostty' 'a jammy-based derivative is not offered it either'
RUN_ARGS="--list --gui" STUB_DEBIAN_CODENAME=faye STUB_OS_EXTRA='DEBIAN_CODENAME=bookworm' \
    run ghostty-lmde6 debian "$WORK/k-none"
check   ghostty-lmde6 0
nowant  ghostty-lmde6 'ghostty' 'LMDE 6 is bookworm underneath'

# 15p5. proton-vpn-cli 1.x is in Proton's fedora-N-stable repo from 43 up.
#       42's repo stops at 0.1.x, which pvpn.zsh does not drive.
RUN_ARGS="--list --porcelain --gui" run proton-f42 fedora "$WORK/k-none"
check   proton-f42 0
nowant  proton-f42 $'\tprotonvpn\t' 'Fedora 42 does not offer protonvpn'
RUN_ARGS="--list --porcelain --gui" STUB_FEDORA_VERSION=44 run proton-f44 fedora "$WORK/k-none"
check   proton-f44 0
want    proton-f44 $'\tprotonvpn\t' 'Fedora 44 offers protonvpn'
want    proton-f44 "Proton's own yum repo" 'the porcelain how column names that yum repo'

# 15q. uv, Zed and Ollama are curl apps on Debian/Ubuntu. uv's installer is the
#      one mistral-cli reaches by inheritance, so the same rc-file sweep applies
#      to it asked for directly; Zed's writes no rc file at all.
RUN_ARGS=--gui run curl-newapps ubuntu "$WORK/k-sel" DOTFILES_APPS="uv,zed,ollama"
check   curl-newapps 0
nowant  curl-newapps 'Failed \('  'all three installed'
d="$WORK/run/curl-newapps"
for b in .local/bin/uv .local/bin/zed; do
    [ -x "$d/home/$b" ] && note curl-newapps "${b##*/} installed in ~/${b%/*}" \
                        || bad  curl-newapps "no ${b##*/} at ~/$b"
done
[ -x "$d/bin/ollama" ] && note curl-newapps "ollama installed in the system bin" \
                       || bad  curl-newapps "no ollama after its installer ran"
if grep -rqs --exclude-dir=.git 'STUB PATH BLOCK' "$d/home"; then
    bad  curl-newapps "an installer edited a shell rc — UV_NO_MODIFY_PATH did not arrive"
else
    note curl-newapps "no installer touched a shell rc"
fi
RUN_ARGS=--gui rerun curl-newapps-again curl-newapps "$WORK/k-sel" DOTFILES_APPS="uv,zed,ollama"
check   curl-newapps-again 0
want    curl-newapps-again 'uv already installed'  'uv found in ~/.local/bin'
want    curl-newapps-again 'Zed already installed' 'Zed found in ~/.local/bin'
nowant  curl-newapps-again 'Downloading installer for .*(uv|Zed)' 'neither reinstalled — no updater of ours to run'
# There is no `ollama update`; running the installer again is upstream's
# documented upgrade, and the plan says so before it happens.
want    curl-newapps-again 'Ollama already installed — installer runs again to update' \
                                                   'the plan discloses the reinstall'
want    curl-newapps-again 'Downloading installer for .*Ollama' 'and it runs'

# 15q1. Postman CLI: its installer's question on the terminal is answered for it.
#       Unanswered, it stopped every real install there.
run     postman-cli ubuntu "$WORK/k-sel" DOTFILES_APPS="postman-cli"
check   postman-cli 0
want    postman-cli 'Postman CLI installed' 'installed without asking about coding agents'

# 15q2. Wispr Flow: the vendor's script on every distro but NixOS. The stub
#       fails the run if the app would be opened, or if on Omarchy the script
#       could still reach the terminal for its dictation question.
for _d in arch ubuntu fedora; do
    RUN_ARGS=--gui run wispr-$_d "$_d" "$WORK/k-sel" DOTFILES_APPS="wispr-flow"
    check  wispr-$_d 0
    want   wispr-$_d 'Wispr Flow installed' 'installed by its own script'
    nowant wispr-$_d 'Failed \('            'and nothing reached the failure list'
done
RUN_ARGS=--gui rerun wispr-again wispr-ubuntu "$WORK/k-sel" DOTFILES_APPS="wispr-flow"
check   wispr-again 0
want    wispr-again 'Wispr Flow already installed' 'found in ~/.local/bin'
nowant  wispr-again 'Downloading installer'        'not downloaded again, as the app updates itself'
build_root "$WORK/run/wispr-omarchy" omarchy
printf '#!/bin/sh\nexit 0\n' > "$WORK/run/wispr-omarchy/bin/omarchy-dictation-use"
chmod +x "$WORK/run/wispr-omarchy/bin/omarchy-dictation-use"
RUN_ARGS=--gui install_pass "$WORK/run/wispr-omarchy" "$WORK/run/wispr-omarchy" "$WORK/k-sel" DOTFILES_APPS="wispr-flow"
check   wispr-omarchy 0
want    wispr-omarchy 'Wispr Flow installed' 'installed on Omarchy with no terminal to ask on'
RUN_ARGS="--list --porcelain --gui" run wispr-nix nix "$WORK/k-none"
check   wispr-nix 0
nowant  wispr-nix $'\twispr-flow\t' 'NixOS does not offer it: an AppImage does not start there'

echo
echo "── the menu ─────────────────────────────────────────────"
# The menu draws itself, so these drive it by keystroke on a real pty. TERM has
# to say the terminal can draw; every other scenario leaves it at dumb, which is
# what keeps them on the numbered lists.
STUB_TERM=xterm-256color STUB_LANG=en_US.UTF-8 run tui-tick ubuntu "$WORK/k-tui.sh"
check   tui-tick 0
want    tui-tick 'Choose what to install'      'the menu ran'
want    tui-tick 'Configs: .*fastfetch'        'space ticked the row under the cursor'
nowant  tui-tick 'Choice \(e.g.'               'the numbered list was not used'
nowant  tui-tick 'Cancelled'                   'ctrl-d twice accepted'
# Nothing of the user's is in fastfetch's way here, so the one question that
# used to open every run is not asked at all.
nowant  tui-tick 'wipe cleanly'                'no backup question with nothing of yours in the way'
want    tui-tick 'set on the selected tab'     'privacy came from the menu, not a prompt'

# Ticking zsh has to pull starship and the tools in the menu itself, not in a
# message after it closes.
STUB_TERM=xterm-256color STUB_LANG=en_US.UTF-8 run tui-zsh ubuntu "$WORK/k-tui-zsh.sh"
check   tui-zsh 0
want    tui-zsh 'Configs: .*zsh'               'cursor moved to zsh and ticked it'
want    tui-zsh 'Configs: .*starship'          'starship came with it'
want    tui-zsh 'Dep tools: .*bat.*eza'        'the toolchain came with it'
want    tui-zsh 'Dep tools: .*yazi'            'and yazi, for the y wrapper'
nowant  tui-zsh 'Dep tools: .*(btop|lazydocker|jq|atuin)' 'and only what .zshrc calls'
nowant  tui-zsh 'zsh needs these for its aliases' 'ticked in the menu, not bolted on after'

# esc is a cancel, not a skip: nothing installed, nothing asked afterwards.
STUB_TERM=xterm-256color STUB_LANG=en_US.UTF-8 run tui-esc ubuntu "$WORK/k-tui-esc.sh"
check   tui-esc 0
want    tui-esc 'Cancelled'                    'esc stops the run'
nowant  tui-esc 'Installation plan'            'no plan after a cancel'
d="$WORK/run/tui-esc/home"
[ -e "$d/.zshrc" ] || [ -e "$d/.gitconfig" ] \
    && bad tui-esc "something was installed after a cancel" \
    || note tui-esc "nothing touched"

# Typing filters the menu you are in, and ticking works on what is left.
cat > "$WORK/k-tui-search.sh" <<'FEED'
. "$WORK/k-lib.sh"
menu_up
printf 'git'; sleep 0.5               # filter down to one row
printf ' '; sleep 0.4                 # tick it
printf '\004'; sleep 0.4
printf '\004'
confirm
FEED
STUB_TERM=xterm-256color STUB_LANG=en_US.UTF-8 run tui-search ubuntu "$WORK/k-tui-search.sh"
check   tui-search 0
want    tui-search 'Configs: git$'             'search narrowed it to git and ticked that'
want    tui-search 'installs +apt'             'the details pane says how the row installs'

# The Delete key sends ESC[3~. Unhandled, the trailing ~ falls through to the
# next loop iteration and types itself into the filter as a normal character —
# so typing "gi", pressing Delete, then "t" used to filter for "gi~t" instead
# of "git", matching nothing.
cat > "$WORK/k-tui-delete.sh" <<'FEED'
. "$WORK/k-lib.sh"
menu_up
printf 'gi'; sleep 0.3
printf '\033[3~'; sleep 0.3           # Delete
printf 't'; sleep 0.5
printf ' '; sleep 0.4                 # tick whatever the filter left
printf '\004'; sleep 0.4
printf '\004'
confirm
FEED
STUB_TERM=xterm-256color STUB_LANG=en_US.UTF-8 run tui-delete ubuntu "$WORK/k-tui-delete.sh"
check   tui-delete 0
want    tui-delete 'Configs: git$'             'Delete key did not leak a ~ into the filter'

# Space toggles in place. It used to step the cursor down after every tick, so
# "space, down, down, space" meant to tick fastfetch and zsh ticked fastfetch
# and protonvpn instead.
cat > "$WORK/k-tui-inplace.sh" <<'FEED'
. "$WORK/k-lib.sh"
menu_up
printf ' '; sleep 0.3                 # fastfetch
printf '\033[B'; sleep 0.3            # bash
printf '\033[B'; sleep 0.3            # zsh
printf ' '; sleep 0.4                 # zsh, starship and the tools with it
printf '\004'; sleep 0.4
printf '\004'
confirm
FEED
STUB_TERM=xterm-256color STUB_LANG=en_US.UTF-8 run tui-inplace ubuntu "$WORK/k-tui-inplace.sh"
check   tui-inplace 0
want    tui-inplace 'Configs: fastfetch, zsh, starship$' 'space ticked where the cursor was, twice'
nowant  tui-inplace 'Configs: .*protonvpn'      'and never the row after it'

# Privacy is the row at the foot of the selected tab now, not a question asked
# before the menu. ctrl-d lands on the tab, down steps over its heading onto
# the toggle, space flips it.
cat > "$WORK/k-tui-private.sh" <<'FEED'
. "$WORK/k-lib.sh"
menu_up
printf ' '; sleep 0.3                 # fastfetch
printf '\004'; sleep 0.4              # ctrl-d → the selected tab
printf '\033[B'; sleep 0.3            # past the heading, onto private mode
printf ' '; sleep 0.4                 # on
printf '\004'
confirm
FEED
STUB_TERM=xterm-256color STUB_LANG=en_US.UTF-8 run tui-private ubuntu "$WORK/k-tui-private.sh"
check   tui-private 0
want    tui-private 'private mode'             'the toggle is on the selected tab'
want    tui-private 'repo traces'              'the plan shows what private removes'
want    tui-private 'Stripping repo traces'    'and it ran at the end'
nowant  tui-private 'remove and scrub everything above' 'no separate privacy question after the menu'
[ -e "$WORK/run/tui-private/home/dotfiles/.git" ] \
    && bad  tui-private ".git survived private mode" \
    || note tui-private ".git is gone"

# The dotfiles column says what happens to the config, and a config of the
# user's in the way is what — and the only thing — that brings up the
# backup/delete question, at the plan rather than before the menu. Answered
# delete here, so the plan and the run both have to say delete.
build_root "$WORK/run/tui-yours" ubuntu
printf '[user]\n\tname = MINE\n' > "$WORK/run/tui-yours/home/.gitconfig"
cat > "$WORK/k-tui-yours.sh" <<'FEED'
. "$WORK/k-lib.sh"
menu_up
printf 'git'; sleep 0.5
printf ' '; sleep 0.4
printf '\004'; sleep 0.4
printf '\004'
answer 'wipe cleanly, no backup kept' '\033[B'     # → delete
printf '\n'; sleep 0.5
confirm
FEED
STUB_TERM=xterm-256color STUB_LANG=en_US.UTF-8 \
    install_pass "$WORK/run/tui-yours" "$WORK/run/tui-yours" "$WORK/k-tui-yours.sh"
check   tui-yours 0
want    tui-yours 'git +yours'                 'the row said the config in the way is theirs'
want    tui-yours 'yours, in the way: ~/.gitconfig' 'the question names what it is about'
want    tui-yours 'delete ~/.gitconfig'        'the plan is worded for the answer'
want    tui-yours 'Deleted ~/.gitconfig'       'and the run did what the plan said'
h="$WORK/run/tui-yours/home"
if [ -L "$h/.gitconfig" ] && [ ! -e "$h/.gitconfig.bak" ]; then
    note tui-yours "ours is stowed, and no .bak was kept"
else
    bad  tui-yours "delete mode was not what ran"
fi

# ctrl-a takes the whole menu you are looking at, and nothing from the others.
cat > "$WORK/k-tui-all.sh" <<'FEED'
. "$WORK/k-lib.sh"
menu_up
printf '\033[C'; sleep 0.5            # right → tools
printf '\001'; sleep 0.5             # ctrl-a → all of them
printf '\004'; sleep 0.4
printf '\004'
confirm
FEED
STUB_TERM=xterm-256color STUB_LANG=en_US.UTF-8 run tui-all ubuntu "$WORK/k-tui-all.sh"
check   tui-all 0
want    tui-all 'Dep tools: .*bat.*eza.*fd.*zoxide.*pay-respects.*lazygit.*btop.*tree' 'every tool ticked'
want    tui-all 'No configs selected'          'and nothing from the other menus'

# ctrl-u ticks only rows already installed or updatable — the "update pass"
# bulk key, as opposed to ctrl-a which would also grab every never-installed
# row in the tab. grok-cli is genuinely installed for real first, then the
# filter narrows the apps tab to that one row before ctrl-u, so the assertion
# does not depend on anything else on the machine running this suite being
# absent (curl_app_installed does a real $PATH search, and a dev box this
# repo is normally run from can easily have half these binaries already).
run tui-grok-base ubuntu "$WORK/k-sel" DOTFILES_APPS="grok-cli"
check tui-grok-base 0
cat > "$WORK/k-tui-installed.sh" <<'FEED'
. "$WORK/k-lib.sh"
menu_up
printf '\033[C'; sleep 0.3            # right → tools
printf '\033[C'; sleep 0.3            # right → apps
printf 'grok'; sleep 0.4              # filter down to Grok CLI alone
printf '\025'; sleep 0.4              # ctrl-u → tick it, it is installed
printf '\004'; sleep 0.4
printf '\004'
confirm
FEED
STUB_TERM=xterm-256color STUB_LANG=en_US.UTF-8 \
    rerun tui-installed tui-grok-base "$WORK/k-tui-installed.sh"
check   tui-installed 0
want    tui-installed 'Apps: .*Grok CLI$'      'ctrl-u ticked the already-installed row on its own'
want    tui-installed 'AI agents'              'under its group heading, which ctrl-u stepped over'
want    tui-installed 'No configs selected'    'and nothing from the other menus'
want    tui-installed 'No dep tools selected'  'and nothing from the other menus'

# ctrl-u on the dotfiles tab means "already linked from this repo", not "its
# package is here": bash is always installed and used to be ticked, which would
# stow over the user's rc file. Nothing is linked in a fresh sandbox, so ctrl-u
# there ticks nothing; one app is ticked afterwards only so the run has a plan.
cat > "$WORK/k-tui-cfgu.sh" <<'FEED'
. "$WORK/k-lib.sh"
menu_up
printf '\025'; sleep 0.4              # ctrl-u on the dotfiles tab
printf '\033[C'; sleep 0.3
printf '\033[C'; sleep 0.3            # apps
printf 'grok'; sleep 0.4
printf ' '; sleep 0.3
printf '\004'; sleep 0.4
printf '\004'
confirm
FEED
STUB_TERM=xterm-256color STUB_LANG=en_US.UTF-8 run tui-cfgu ubuntu "$WORK/k-tui-cfgu.sh"
check   tui-cfgu 0
want    tui-cfgu 'No configs selected'         'ctrl-u on dotfiles ticked no unlinked config'
# ...and the keyword means the same thing, and a binary that merely shares a
# package's name (docker, with no docker-ce) is not that package.
rerun   keyword-installed tui-grok-base "$WORK/k-sel" DOTFILES_CONFIGS="installed" DOTFILES_APPS="installed"
check   keyword-installed 0
want    keyword-installed 'No configs selected' '--configs=installed is the linked ones too'
want    keyword-installed 'Apps: .*Grok CLI'    'a curl app is still found by its binary'
nowant  keyword-installed 'Apps: .*Docker'      'a bare docker on PATH is not Docker'

# --ascii: no box-drawing characters, no Nerd Font glyphs, same menu.
RUN_ARGS=--ascii STUB_TERM=xterm-256color STUB_LANG=en_US.UTF-8 \
    run tui-ascii ubuntu "$WORK/k-tui.sh"
check   tui-ascii 0
want    tui-ascii 'Configs: .*fastfetch'       'the menu works in ascii mode'
nowant  tui-ascii '─'                          'no box-drawing characters anywhere'

# An 80x24 window: the boxes have to shrink, not overflow.
STUB_TTY_ROWS=24 STUB_TTY_COLS=80 STUB_TERM=xterm-256color STUB_LANG=en_US.UTF-8 \
    run tui-narrow ubuntu "$WORK/k-tui.sh"
check   tui-narrow 0
want    tui-narrow 'Configs: .*fastfetch'      'usable on a small terminal'

# 68 columns is inside the old >= 60 floor but below what the row math
# actually needs (73, from NAMEW+STATEW+the description column's own floor) —
# it used to draw and overflow its own box instead of falling back.
STUB_TTY_ROWS=24 STUB_TTY_COLS=68 STUB_TERM=xterm-256color STUB_LANG=en_US.UTF-8 \
    run tui-toonarrow ubuntu "$WORK/k-num.sh"
check   tui-toonarrow 0
want    tui-toonarrow 'cannot draw the menu'   'declined to draw at 68 columns'
want    tui-toonarrow 'Choice \(e.g. 1 4'      'numbered list instead'

# A pty with no size at all must fall back rather than draw a broken frame.
STUB_NO_SIZE=1 STUB_TERM=xterm-256color run tui-nosize ubuntu "$WORK/k-num.sh" STUB_NO_SIZE=1
check   tui-nosize 0
want    tui-nosize 'cannot draw the menu'      'declined to draw'
want    tui-nosize 'Choice \(e.g. 1 4'         'numbered list instead'

# bat and btop carry a theme as well as a binary, so picking them touches
# ~/.config — which delete mode removes with no .bak. The plan has to say so
# before the Proceed prompt, not after the fact.
STUB_PRESEED_BTOP=1 RUN_ARGS="--dry-run --tools=btop --backup-mode=delete" \
    run dep-config-plan ubuntu "$WORK/k-sel"
check   dep-config-plan 0
want    dep-config-plan 'delete.*~/.config/btop'   'the plan warns before deleting a dep config'
want    dep-config-plan 'stow → ~/.config/btop'    'and says it stows the theme'

# Same check, but the foreign config is a symlink the user made themselves
# (into a sync folder, say) rather than a real directory. [ -d ] follows the
# link and find -P (the default) will not descend into one, so this used to
# look empty and get past the plan with no warning before stow_config removed
# the user's own symlink at install time.
build_root "$WORK/run/dep-config-plan-symlink" ubuntu
mkdir -p "$WORK/run/dep-config-plan-symlink/home/Sync/btop" \
         "$WORK/run/dep-config-plan-symlink/home/.config"
echo 'color_theme = "mine"' > "$WORK/run/dep-config-plan-symlink/home/Sync/btop/btop.conf"
ln -s "../Sync/btop" "$WORK/run/dep-config-plan-symlink/home/.config/btop"
RUN_ARGS="--dry-run --tools=btop --backup-mode=delete" \
    install_pass "$WORK/run/dep-config-plan-symlink" "$WORK/run/dep-config-plan-symlink" "$WORK/k-sel"
check   dep-config-plan-symlink 0
want    dep-config-plan-symlink 'delete.*~/.config/btop' 'the plan warns before deleting a foreign symlink too'
if [ -L "$WORK/run/dep-config-plan-symlink/home/.config/btop" ]; then
    note dep-config-plan-symlink "dry run — the foreign symlink is untouched"
else
    bad  dep-config-plan-symlink "a dry run removed the user's symlink"
fi

echo
echo "── kitty, and the wallpaper it drags in ─────────────────"
# kitty was the one config in the fastfetch|ghostty|kitty|rofi|micro|fresh case
# arm with no scenario at all, and that arm is the destructive one: it backs up
# or deletes whatever sits at ~/.config/<name> first. kitty is also half of
# NEEDS_WALLPAPER, which nothing tested either — kitty.conf names the image by a
# ~/.config path, so a kitty install that does not bring the wallpaper along
# renders a broken background. --gui because the sandbox is headless and both
# are GUI configs; Ubuntu because an Arch config run also installs two AUR font
# packages the stub has no answer for, which is a second thing to go wrong in a
# scenario about neither.
run     kitty-cfg ubuntu "$WORK/k-sel" DOTFILES_CONFIGS="kitty" DOTFILES_GUI=1
check   kitty-cfg 0
nowant  kitty-cfg 'Failed \('   'the config installed cleanly'
d="$WORK/run/kitty-cfg/home"
if [ -L "$d/.config/kitty/kitty.conf" ]; then
    note kitty-cfg "kitty.conf stowed as a symlink"
else
    bad  kitty-cfg "no ~/.config/kitty/kitty.conf symlink"
fi
if [ -d "$d/.config/wallpapers" ] && find "$d/.config/wallpapers" -type l | grep -q .; then
    note kitty-cfg "the wallpaper came with it"
else
    bad  kitty-cfg "kitty stowed without the image its config names"
fi
# The fonts kitty.conf names, which this is the first scenario to reach at all:
# they are installed on every run that installs a config, and every other
# config scenario is headless, where the step is skipped by design.
want    kitty-cfg 'Fonts ready'                'the font step ran instead of being skipped'
if [ -f "$d/.local/share/fonts/JetBrainsMono/StubFont.ttf" ]; then
    note kitty-cfg "JetBrainsMono unpacked into ~/.local/share/fonts"
else
    bad  kitty-cfg "no font on disk after the font step"
fi

echo
echo "── .bak → .old.bak rotation, asserted on disk ───────────"
# rotate_bak is only ever exercised today through --dry-run scenarios
# (dep-config-plan, wallpaper-plan above), which prove the PLAN mentions a
# rotation — never that the files actually moved. Seed a real ~/.config/kitty
# (as if this were a second run) AND a real ~/.config/kitty.bak (as if a first
# run had already backed one up), run a genuine install — no --dry-run — and
# check the three directories on disk hold what they are supposed to: this is
# the difference between "rotate_bak was called" and "rotate_bak did what it
# says". kitty because kitty-cfg above already proves it installs cleanly in
# this sandbox; --gui the same way that scenario passes it.
build_root "$WORK/run/bak-rotate" ubuntu
mkdir -p "$WORK/run/bak-rotate/home/.config/kitty" \
         "$WORK/run/bak-rotate/home/.config/kitty.bak"
printf '# MARKER_CURRENT — this was ~/.config/kitty before the run\n' \
    > "$WORK/run/bak-rotate/home/.config/kitty/kitty.conf"
printf '# MARKER_OLDBAK — this was ~/.config/kitty.bak before the run\n' \
    > "$WORK/run/bak-rotate/home/.config/kitty.bak/kitty.conf"
RUN_ARGS="--configs=kitty --gui" install_pass \
    "$WORK/run/bak-rotate" "$WORK/run/bak-rotate" "$WORK/k-sel"
check   bak-rotate 0
want    bak-rotate 'Rotated.*kitty\.bak.*kitty\.old\.bak' 'the rotation itself was announced'
d="$WORK/run/bak-rotate/home"
if grep -qF MARKER_OLDBAK "$d/.config/kitty.old.bak/kitty.conf" 2>/dev/null; then
    note bak-rotate "kitty.old.bak now holds what kitty.bak held"
else
    bad  bak-rotate "kitty.old.bak missing, or does not hold the old .bak's content"
fi
if grep -qF MARKER_CURRENT "$d/.config/kitty.bak/kitty.conf" 2>/dev/null; then
    note bak-rotate "kitty.bak now holds what kitty held"
else
    bad  bak-rotate "kitty.bak missing, or does not hold the pre-run config's content"
fi
if [ -L "$d/.config/kitty/kitty.conf" ]; then
    note bak-rotate "~/.config/kitty was restowed after the rotation"
else
    bad  bak-rotate "~/.config/kitty was not restowed after the rotation"
fi

echo
echo "── the wallpaper plan, against a foreign ~/.config/wallpapers ──"
# The plan used to decide by looking for this repo's own filename, not by
# running the same conflict check stow_config itself uses — so a user's own
# wallpapers directory (their own photos, none named the same) was reported as
# "already in place" and then deleted with --backup-mode=delete and no
# warning at all, same shape as the dep-tool-config bug above.
build_root "$WORK/run/wallpaper-plan" ubuntu
mkdir -p "$WORK/run/wallpaper-plan/home/.config/wallpapers"
echo 'not this repo'\''s image' > "$WORK/run/wallpaper-plan/home/.config/wallpapers/vacation.jpg"
RUN_ARGS="--dry-run --configs=kitty --gui --backup-mode=delete" \
    install_pass "$WORK/run/wallpaper-plan" "$WORK/run/wallpaper-plan" "$WORK/k-sel"
check   wallpaper-plan 0
want    wallpaper-plan 'delete.*wallpapers'   'the plan warns before deleting a foreign wallpapers dir'
if [ -f "$WORK/run/wallpaper-plan/home/.config/wallpapers/vacation.jpg" ]; then
    note wallpaper-plan "dry run — the foreign file is untouched"
else
    bad  wallpaper-plan "a dry run deleted something"
fi

echo "── unattended runs, and the prompt that still asked ─────"
# The two single-key questions answer themselves when a selection is named,
# but "Proceed? [Y/n]" still read a key — and on the documented unattended path
# (`DOTFILES_CONFIGS=… curl … | bash`) TTY_IN is a real terminal, so it waited
# for a keyboard that is not there. The suite could not see it: script(1)
# delivers EOF, and an EOF read proceeds exactly like the fix does.
#
# So the input is a sentinel rather than nothing — a single "n". If anything
# still reads it, the run declines its own plan and stows nothing, and the
# assertion below fails on the filesystem rather than on the transcript.
run     unattended-proceed ubuntu "$WORK/k-no" DOTFILES_CONFIGS="git"
check   unattended-proceed 0
want    unattended-proceed 'Proceeding'   'the plan proceeds without asking'
nowant  unattended-proceed 'Proceed\? \[Y/n\]' 'the question is not put at all'
if [ -L "$WORK/run/unattended-proceed/home/.gitconfig" ]; then
    note unattended-proceed "the sentinel key was never read"
else
    bad  unattended-proceed "something read the n and declined the plan"
fi

# ...and an attended run must still ask, or the confirmation is gone for good.
run     attended-proceed ubuntu "$WORK/k-num.sh"
check   attended-proceed 0
want    attended-proceed 'Proceed\? \[Y/n\]' 'a menu-driven run is still asked'
nowant  attended-proceed 'Proceeding'  'and is not told it was not asked'

echo
echo "── the spinner on the silent steps ──────────────────────"
# The spinner only exists where there is a terminal and colour, which is also
# the only place it can do damage — so it is asserted there, with an install
# slow enough to draw. What matters is that it draws *and* that it erases: it
# writes to the same line every scenario reads its assertions off.
STUB_TERM=xterm-256color STUB_LANG=en_US.UTF-8 STUB_SLOW_INSTALL=1 \
    run spinner ubuntu "$WORK/k-sel" DOTFILES_TOOLS="bat,tree" STUB_SLOW_INSTALL=1
check   spinner 0
want    spinner '[⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏]'  'it drew while apt was silent'
want    spinner '\[1/2\]'          'and the dep tools carry a counter now'
want    spinner '\[2/2\]'          'through to the last one'
# Erased, not left behind: the summary is the last thing on screen, and no
# assertion anywhere may end up sharing a line with a spinner frame.
tail -3 "$WORK/run/spinner/clean.txt" | grep -q '[⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏]' \
    && bad  spinner "a frame survived to the end of the run" \
    || note spinner "every frame was erased"
want    spinner 'Installed'        'and the summary printed cleanly'

echo
echo "── --help ───────────────────────────────────────────────"
# The one flag that answers on a machine this installer does not support: it is
# parsed before distro detection for exactly that reason, so it must not need a
# sandbox, a terminal, or a distro to print. Run host-side for the same reason.
help_out="$WORK/help.txt"
if bash "$HERE/../install.sh" --help </dev/null >"$help_out" 2>&1; then
    note help "exits 0"
else
    bad  help "--help exited non-zero"
fi
if grep -q -- '--restore-bash' "$help_out" && grep -q -- '--list' "$help_out"; then
    note help "every flag is in the text, including the newest"
else
    bad  help "usage() has fallen behind the flag list"
fi
# An unknown flag is the reason this case exists: --dryrun used to run a real
# install. It must exit 2 and print the usage, not proceed.
bash "$HERE/../install.sh" --dryrun </dev/null >"$help_out" 2>&1
help_rc=$?
if [ "$help_rc" -eq 2 ]; then
    note help "a near miss like --dryrun exits 2"
else
    bad  help "--dryrun exited $help_rc, not 2"
fi
if grep -q 'Unknown option' "$help_out"; then
    note help "and names the flag it did not understand"
else
    bad  help "refused without saying why"
fi
unset help_out help_rc

echo
echo "── selection flags ──────────────────────────────────────"
# --configs/--tools/--apps skip the menu entirely, which is what makes an
# unattended run possible — and what the rest of this suite drives.
RUN_ARGS="--configs=git --tools=bat --apps=docker" run flags-argv ubuntu "$WORK/k-sel"
check   flags-argv 0
want    flags-argv 'Selection given on the command line' 'flags path taken'
want    flags-argv 'Configs: .*git'            'config from --configs'
want    flags-argv 'Dep tools: .*bat'          'tool from --tools'
nowant  flags-argv 'Choice \(e.g.'             'no menu drawn'

# With no terminal there is no spinner and no elapsed line — the same run
# captured is byte-identical to what it was before any of this existed.
nowant  flags-argv '[⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏]'  'nothing drew where colour is off'

# A typo in an unattended run must stop, not quietly install nothing.
RUN_ARGS="--configs=zshh" run flags-typo ubuntu "$WORK/k-sel"
check   flags-typo 2
want    flags-typo 'Unknown config'            'named the bad value'
want    flags-typo 'available:'                'listed the real ones'

# An explicitly empty value still means a flag was passed — must skip the
# menu and land on "nothing to install," not fall through to the
# interactive menu and block waiting on a keyboard scripted callers don't have.
RUN_ARGS="--configs=" run flags-empty ubuntu "$WORK/k-sel"
check   flags-empty 0
want    flags-empty 'Selection given on the command line' 'an explicitly empty flag still skips the menu'
want    flags-empty 'Nothing selected. Exiting.'  'and is treated as "install nothing," not "ask the menu"'
nowant  flags-empty 'Choice \(e.g.'               'no menu drawn'

# The two single-key prompts are the thing that made a truly unattended run
# impossible: `read -n 1` under `curl … | bash` reads the download stream, and
# under cloud-init it waits for a keyboard that is not there. A named selection
# now answers both without asking, and says which answer it took. A
# ~/.gitconfig of the user's is seeded, or the backup question would not come
# up at all — it is only ever about something in the way.
build_root "$WORK/run/flags-noprompt" ubuntu
printf '[user]\n\tname = MINE\n' > "$WORK/run/flags-noprompt/home/.gitconfig"
RUN_ARGS="--configs=git" install_pass "$WORK/run/flags-noprompt" "$WORK/run/flags-noprompt" "$WORK/k-none"
check   flags-noprompt 0
want    flags-noprompt 'not asked — no one at the keyboard' 'the prompts are skipped, not defaulted silently'
want    flags-noprompt 'the reversible answer'  'and backups are what it assumed'
nowant  flags-noprompt 'navigate'               'neither pick2 was drawn'
[ -e "$WORK/run/flags-noprompt/home/.gitconfig.bak" ] \
    && note flags-noprompt "their ~/.gitconfig went to .bak" \
    || bad  flags-noprompt "no .bak for the ~/.gitconfig in the way"

# ... and the flags that answer them explicitly, including the one that is
# never assumed: delete.
build_root "$WORK/run/flags-answers" ubuntu
printf '[user]\n\tname = MINE\n' > "$WORK/run/flags-answers/home/.gitconfig"
RUN_ARGS="--configs=git --private --backup-mode=delete" \
    install_pass "$WORK/run/flags-answers" "$WORK/run/flags-answers" "$WORK/k-none"
check   flags-answers 0
want    flags-answers 'private given'          'privacy answered by flag'
want    flags-answers 'backup-mode=delete'     'and the destructive mode named'
[ -e "$WORK/run/flags-answers/home/.gitconfig.bak" ] \
    && bad  flags-answers "a .bak was kept — delete mode did not run" \
    || note flags-answers "delete mode kept no .bak"
[ "$(git config --file "$WORK/run/flags-answers/home/.gitconfig.local" user.name 2>/dev/null)" = MINE ] \
    && note flags-answers "but their git name was read first, into ~/.gitconfig.local" \
    || bad  flags-answers "delete mode lost their git name"
want    flags-noprompt 'git has no identity yet' 'a name but no email: the run says how to set one'

# The shipped .gitconfig names nobody: it carried its owner's name and email
# once, so everyone who stowed it committed as him. A user's own identity moves
# to ~/.gitconfig.local, which ours includes, and still applies.
[ -z "$(git config --file "$HERE/../git/.gitconfig" --get-regexp '^user\.' 2>/dev/null)" ] \
    && note git-identity "the shipped .gitconfig sets no user" \
    || bad  git-identity "the shipped .gitconfig still sets a user"
build_root "$WORK/run/git-identity" ubuntu
printf '[user]\n\tname = Their Name\n\temail = them@example.com\n' > "$WORK/run/git-identity/home/.gitconfig"
RUN_ARGS="--configs=git" install_pass "$WORK/run/git-identity" "$WORK/run/git-identity" "$WORK/k-none"
check   git-identity 0
want    git-identity 'moved to ~/.gitconfig.local' 'the run says where their identity went'
h="$WORK/run/git-identity/home"
if [ -L "$h/.gitconfig" ] \
   && [ "$(HOME="$h" git config --global --includes --get user.email)" = them@example.com ] \
   && [ "$(HOME="$h" git config --global --includes --get user.name)" = "Their Name" ]; then
    note git-identity "ours is stowed and their name and email still apply"
else
    bad  git-identity "their git identity does not apply after the install"
fi

# Nothing of the user's in the way: the question has nothing to be about, so it
# is not put, not even as a "not asked" line.
RUN_ARGS="--configs=git" run flags-noconflict ubuntu "$WORK/k-none"
check   flags-noconflict 0
nowant  flags-noconflict 'Existing configs'     'no backup question with nothing in the way'

# A bad mode is a stop, not a silent fallback to backup — the value decides
# whether someone's config is moved or deleted.
RUN_ARGS="--configs=git --backup-mode=wipe" run flags-badmode ubuntu "$WORK/k-none"
check   flags-badmode 2
want    flags-badmode 'Unknown backup mode'     'named the bad value'
run     env-badmode ubuntu "$WORK/k-none" DOTFILES_CONFIGS="git" DOTFILES_BACKUP_MODE=wipe
check   env-badmode 2
want    env-badmode 'Unknown DOTFILES_BACKUP_MODE' 'the env twin is checked too'

# --list is the only mode that answers without touching the machine at all: no
# privilege prompt, no menu, no package installs, not even the banner — so the
# assertions are as much about what is absent as about what it prints. It also
# has to survive having no terminal, which the harness cannot show (it runs
# every scenario under script(1)); that half is checked host-side further down.
# --gui because the sandbox has no display server: without it the GUI entries
# are stripped from the listing (correctly — that is the scenario below) and
# rofi, the one Arch-only config, would be missing for the wrong reason.
RUN_ARGS="--list --gui" run list-arch arch "$WORK/k-none"
check   list-arch 0
want    list-arch 'rofi'                     'Arch lists the Arch-only config'
want    list-arch 'ccstatusline'             'and the newest one'
want    list-arch 'ORI Harness'              'apps carry their label as well as their key'
want    list-arch '^ AI agents'              'apps are listed under their group headings'
nowant  list-arch "dsh web"                  'and the description column is one phrase, the notes live in the menu'
nowant  list-arch 'Installation plan'        'nothing was planned'
nowant  list-arch 'Proceed'                  'and nothing was asked'
nowant  list-arch 'Authenticated'            'privileges never came up'

# The same command on Debian is the proof the listing is filtered per machine
# rather than printed from one static list: rofi is Arch-only and must be gone,
# and --gui is what makes its absence the distro filter rather than headless.
RUN_ARGS="--list --gui" run list-debian debian "$WORK/k-none"
check   list-debian 0
want    list-debian 'ccstatusline'            'the shared configs are still there'
nowant  list-debian 'rofi'                    'the Arch-only config is filtered out'
nowant  list-debian 'Vicinae'                 'and so are the Arch-only apps'
nowant  list-debian 'Deepseek Harness'        'including the newest AUR-only one'

# Headless drops the GUI entries from the listing exactly as it drops them from
# the menu — a VPS must not be told to install a terminal emulator.
RUN_ARGS="--list" run list-headless ubuntu "$WORK/k-none" \
        SSH_CONNECTION="10.0.0.2 22 10.0.0.1 22"
check   list-headless 0
want    list-headless 'claude-code'           'the CLI apps survive'
nowant  list-headless 'ghostty'               'the terminal emulators do not'

# A bare --dry-run still walks the menus, so it is NOT an unattended run: it
# must ask the two questions rather than announce that nobody is there and then
# wait for arrow keys.
#
# And it is a true no-op now. The apt refresh, the paru bootstrap and stow used
# to run before the menu, so a dry run had installed things by the time it
# printed "No changes made"; they wait for Proceed now and are rows in the plan.
# So: no package installed, no privileged command run at all (sudo.log is the
# stub's record of every one, and `sudo -v` is not asked for either), and a
# checksum manifest of HOME that has not moved.
dry_mf() { manifest "$WORK/run/$1/home"; }
build_root "$WORK/run/dry-bare" ubuntu
dry_mf dry-bare > "$WORK/mf-drybare-before"
RUN_ARGS="--dry-run" install_pass "$WORK/run/dry-bare" "$WORK/run/dry-bare" "$WORK/k-num.sh"
check   dry-bare 0
nowant  dry-bare 'no one at the keyboard'  'a run that draws a menu does not claim otherwise'
want    dry-bare 'dry run'                 'and still stops at the plan'
want    dry-bare 'refresh the package index'  'the apt refresh is a plan row'
nowant  dry-bare 'Updating package index'  'and did not happen'
want    dry-bare 'Nothing here needs root' 'no password asked for'
[ -s "$WORK/run/dry-bare/state/installed" ] && bad  dry-bare "a dry run installed a package for real" \
                                             || note dry-bare "nothing was installed"
[ -e "$WORK/run/dry-bare/state/sudo.log" ] && bad  dry-bare "a dry run ran a privileged command" \
                                            || note dry-bare "no privileged command ran"
dry_mf dry-bare > "$WORK/mf-drybare-after"
cmp -s "$WORK/mf-drybare-before" "$WORK/mf-drybare-after" \
    && note dry-bare "HOME is byte-identical afterwards" \
    || bad  dry-bare "a dry run wrote to HOME"

# --dry-run with a named selection: the whole plan, nothing written.
build_root "$WORK/run/flags-dry" ubuntu
dry_mf flags-dry > "$WORK/mf-flagsdry-before"
RUN_ARGS="--dry-run --configs=zsh --apps=docker" \
    install_pass "$WORK/run/flags-dry" "$WORK/run/flags-dry" "$WORK/k-sel"
check   flags-dry 0
want    flags-dry 'Installation plan'          'the plan was printed'
want    flags-dry 'dry run'                    'and stopped there'
want    flags-dry 'refresh the package index'  'the apt refresh is a plan row'
nowant  flags-dry 'Updating package index'     'and did not happen'
[ -s "$WORK/run/flags-dry/state/installed" ] && bad  flags-dry "a dry run installed a package for real" \
                                              || note flags-dry "nothing was installed"
[ -e "$WORK/run/flags-dry/state/sudo.log" ] && bad  flags-dry "a dry run ran a privileged command" \
                                             || note flags-dry "no privileged command ran"
dry_mf flags-dry > "$WORK/mf-flagsdry-after"
cmp -s "$WORK/mf-flagsdry-before" "$WORK/mf-flagsdry-after" \
    && note flags-dry "HOME is byte-identical afterwards" \
    || bad  flags-dry "a dry run wrote to HOME"
unset -f dry_mf

# "all" is the shorthand the numbered list has always had.
run flags-all ubuntu "$WORK/k-sel" DOTFILES_CONFIGS="all"
check   flags-all 0
want    flags-all 'Configs: .*fastfetch.*zsh'  'all of them selected'
# Regression: the Debian branch used to re-declare CONFIGS as a second literal
# list, which silently dropped every config added after it was written.
want    flags-all 'Configs: .*micro.*fresh'    'including the ones added last'
nowant  flags-all 'Failed \('                  'nothing failed'

echo
echo "── grub theme ───────────────────────────────────────────"
# grub/grub-theme.sh does the work; these first scenarios drive it through
# install.sh, the rest call it directly against a grub_fixture sandbox (no
# installer, no repo copy). gk: one assertion, by its own condition — single-
# quoted on purpose, since eval expands it (SC2016); GT_ENV is read by gt in
# harness.sh (SC2034). One directive for the block, not one per line.
# shellcheck disable=SC2016,SC2034
{
gk() { if eval "$3"; then note "$1" "$2"; else bad "$1" "$2"; fi; }
gtitles() { awk '/^[[:space:]]*(menuentry|submenu)/' "$1" | sed 's/^[[:space:]]*//' | sort; }

# No bootloader in the sandbox: the row is not in the menu and --configs=grub
# is an unknown name. The harness points DOTFILES_GRUB_ETC into the sandbox
# for every scenario, so a runner that boots with GRUB itself (whose
# /usr/sbin/grub-mkconfig is found even off PATH) still has none here.
RUN_ARGS="--list" run grub-unlisted ubuntu "$WORK/k-none"
check   grub-unlisted 0
nowant  grub-unlisted 'vortex GRUB theme' 'the menu hides grub when GRUB is not installed'
STUB_GRUB=1 RUN_ARGS="--list" run grub-listed arch "$WORK/k-none"
check   grub-listed 0
want    grub-listed 'vortex GRUB theme' 'the menu lists the vortex theme when GRUB is installed'
run     grub-absent ubuntu "$WORK/k-sel" DOTFILES_CONFIGS=grub
check   grub-absent 2
want    grub-absent 'Unknown config' 'hidden when GRUB is not installed'

# NixOS generates grub.cfg from configuration.nix. The row stays hidden.
STUB_GRUB=1 run grub-nix nix "$WORK/k-sel" DOTFILES_CONFIGS=grub
check   grub-nix 2
want    grub-nix 'Unknown config' 'hidden on NixOS'

# A dry run plans it and touches nothing.
STUB_GRUB=1 RUN_ARGS="--dry-run" run grub-dry arch "$WORK/k-sel" DOTFILES_CONFIGS=grub
check   grub-dry 0
g="$WORK/run/grub-dry"
want    grub-dry 'set GRUB_THEME' 'the plan names GRUB_THEME'
want    grub-dry 'rebuild grub.cfg' 'and the rebuild'
gk grub-dry "nothing written" 'cmp -s "$g/state/grub.orig" "$g/etc/default/grub" && [ ! -e "$g/boot/grub/themes/vortex" ] && [ ! -s "$g/state/grub-mkconfig.log" ]'

# Arch, end to end. Only GRUB_THEME changes; the file keeps its mode (a cp -a
# of a mktemp file once made it the user's, 0600), the copy in /boot is the
# repo's, and grub.cfg loads it.
STUB_GRUB=1 run grub-theme arch "$WORK/k-sel" DOTFILES_CONFIGS=grub
check   grub-theme 0
g="$WORK/run/grub-theme"
gk grub-theme "GRUB_THEME set" 'grep -qx "GRUB_THEME=\"$g/boot/grub/themes/vortex/theme.txt\"" "$g/etc/default/grub"'
gk grub-theme "every other line byte for byte" 'diff <(grep -v "^GRUB_THEME=" "$g/state/grub.orig") <(grep -v "^GRUB_THEME=" "$g/etc/default/grub") >/dev/null'
gk grub-theme "mode kept" '[ "$(stat -c %a "$g/state/grub.orig")" = "$(stat -c %a "$g/etc/default/grub")" ]'
gk grub-theme "the copy in /boot is the repo's" 'diff -rq -x .installed "$g/home/dotfiles/grub/themes/vortex" "$g/boot/grub/themes/vortex" >/dev/null'
gk grub-theme "no staging dir left" '[ ! -e "$g/boot/grub/themes/.vortex.new" ] && [ ! -e "$g/boot/grub/themes/.vortex.old" ]'
gk grub-theme "grub.cfg loads it" 'grep -q "^set theme=.*/themes/vortex/theme.txt" "$g/boot/grub/grub.cfg"'
gk grub-theme "old grub.cfg kept" 'cmp -s "$g/state/grub.cfg.orig" "$g/boot/grub/grub.cfg.bak"'
gk grub-theme "the replaced line recorded" 'grep -qx "was	GRUB_THEME=\"/boot/grub/themes/starfield/theme.txt\"" "$g/etc/default/grub.theme-undo"'
want    grub-theme 'replaces the current theme' 'named the theme it is taking over'
want    grub-theme 'the GRUB theme brings its own' 'no terminal fonts for a grub-only run'
nowant  grub-theme 'install stow' 'and no stow'
nowant  grub-theme 'did not load' 'grub-mkconfig loaded the theme'
# A second run changes nothing and rebuilds nothing.
cp "$g/etc/default/grub" "$g/state/grub.after"
rerun   grub-theme-2 grub-theme "$WORK/k-sel" DOTFILES_CONFIGS=grub
check   grub-theme-2 0
gk grub-theme-2 "file left alone" 'cmp -s "$g/state/grub.after" "$g/etc/default/grub"'
gk grub-theme-2 "no second rebuild" '[ "$(grep -c . "$g/state/grub-mkconfig.log")" = 1 ]'
want    grub-theme-2 'already in place' 'said so'
# Uninstall gives the file back byte for byte.
printf 'y\n\n' > "$WORK/k-grub-yes"
RUN_ARGS="--uninstall=grub" rerun grub-theme-undo grub-theme "$WORK/k-grub-yes"
check   grub-theme-undo 0
want    grub-theme-undo 'remove.*the GRUB theme' 'the list named it'
gk grub-theme-undo "/etc/default/grub back to the byte" 'cmp -s "$g/state/grub.orig" "$g/etc/default/grub"'
gk grub-theme-undo "theme dir and record gone" '[ ! -e "$g/boot/grub/themes/vortex" ] && [ ! -e "$g/etc/default/grub.theme-undo" ]'
gk grub-theme-undo "grub.cfg no longer names it" '! grep -q vortex "$g/boot/grub/grub.cfg"'

# Fedora on a desktop, end to end: grub2, and the console terminal and
# menu_auto_hide its installer leaves, both of which would hide any theme.
STUB_GRUB=2 RUN_ARGS=--gui run grub-fedora fedora "$WORK/k-sel" DOTFILES_CONFIGS=grub \
    DOTFILES_GRUB_BOOT="$WORK/run/grub-fedora/boot/grub2"
check   grub-fedora 0
g="$WORK/run/grub-fedora"
want    grub-fedora 'GRUB_TERMINAL_OUTPUT console → gfxterm' 'the plan named the switch'
want    grub-fedora 'unset menu_auto_hide' 'the plan names Fedora auto-hide'
nowant  grub-fedora 'timeout and menu entries (are|were) left as they are' 'does not claim the timeout was left alone while auto-hide is cleared'
want    grub-fedora 'menu entries (are|were) left as they are' 'the entries still are'
gk grub-fedora "gfxterm in place of console" 'grep -qx "GRUB_TERMINAL_OUTPUT=\"gfxterm\"" "$g/etc/default/grub"'
gk grub-fedora "menu_auto_hide unset" '! grep -q menu_auto_hide "$g/boot/grub2/grubenv"'
gk grub-fedora "grub.cfg loads it" 'grep -q "^set theme=.*/grub2/themes/vortex/theme.txt" "$g/boot/grub2/grub.cfg"'
gk grub-fedora "the rest byte for byte" 'diff <(grep -v "^GRUB_THEME=\|^GRUB_TERMINAL_OUTPUT=" "$g/state/grub.orig") <(grep -v "^GRUB_THEME=\|^GRUB_TERMINAL_OUTPUT=" "$g/etc/default/grub") >/dev/null'
RUN_ARGS="--uninstall=grub" rerun grub-fedora-undo grub-fedora "$WORK/k-grub-yes" \
    DOTFILES_GRUB_BOOT="$WORK/run/grub-fedora/boot/grub2"
check   grub-fedora-undo 0
want    grub-fedora-undo 'GRUB_TERMINAL_OUTPUT' 'the list named the terminal'
gk grub-fedora-undo "console and the missing GRUB_THEME both back" 'cmp -s "$g/state/grub.orig" "$g/etc/default/grub"'
gk grub-fedora-undo "menu_auto_hide back" 'grep -qx menu_auto_hide=1 "$g/boot/grub2/grubenv"'

# ── grub-theme.sh on its own ──
# Fedora with no display: the console terminal is left alone and said so, and
# a hidden menu is not made visible for a theme that cannot load anyway.
STUB_GRUB=2 gt_box gt-fedora fedora; g="$WORK/run/gt-fedora"
STUB_GRUB=2 gt gt-fedora fedora 1 install
gk gt-fedora "rc 0" '[ "$(cat "$g/rc")" = 0 ]'
gk gt-fedora "console kept" 'grep -qx "GRUB_TERMINAL_OUTPUT=\"console\"" "$g/etc/default/grub"'
want gt-fedora 'will not show.*no display' 'said why'
gk gt-fedora "menu_auto_hide kept" 'grep -qx menu_auto_hide=1 "$g/boot/grub2/grubenv"'

# Fedora's /boot/grub2 is 0700 root, and run by hand there may be no sudo
# credential yet when the copy in it is looked at. A sudo that is root only
# after `sudo -v`, modelled as opening the directory for each command: the
# copy changed by hand must still be found, and kept as vortex.bak.
STUB_GRUB=2 gt_box gt-fedora0700 fedora; g="$WORK/run/gt-fedora0700"
STUB_GRUB=2 gt gt-fedora0700 fedora 0 install
echo mine >> "$g/boot/grub2/themes/vortex/theme.txt"
printf '%s\n' '#!/bin/bash' \
    'while [ $# -gt 0 ]; do case "$1" in' \
    '  -v) : > "$STUB_STATE/sudo-ok"; exit 0 ;;' \
    '  -n) [ -e "$STUB_STATE/sudo-ok" ] || exit 1; shift ;;' \
    '  -*) shift ;; *) break ;; esac; done' \
    '[ $# -eq 0 ] && exit 0' \
    'chmod 755 "$FAKE_BOOT"; "$@"; rc=$?; chmod 000 "$FAKE_BOOT"; exit $rc' > "$g/bin/sudo"
chmod +x "$g/bin/sudo"; chmod 000 "$g/boot/grub2"
GT_ENV=(FAKE_BOOT="$g/boot/grub2"); STUB_GRUB=2 gt gt-fedora0700 fedora 0 install
rm -f "$g/state/sudo-ok"; STUB_GRUB=2 gt gt-fedora0700 fedora 0 install; GT_ENV=()
chmod 755 "$g/boot/grub2"
gk gt-fedora0700 "the hand-changed copy kept as vortex.bak" 'grep -qx mine "$g/boot/grub2/themes/vortex.bak/theme.txt"'
want gt-fedora0700 'already in place' 'then current: no copy, no rebuild'

# Ubuntu's desktop default hides the menu: it is made visible, and put back.
STUB_GRUB=1 STUB_GRUB_HIDDEN=1 gt_box gt-hidden debian; g="$WORK/run/gt-hidden"
STUB_GRUB=1 gt gt-hidden debian 0 install
gk gt-hidden "GRUB_TIMEOUT_STYLE=menu, GRUB_TIMEOUT=5" 'grep -qx GRUB_TIMEOUT_STYLE=menu "$g/etc/default/grub" && grep -qx GRUB_TIMEOUT=5 "$g/etc/default/grub"'
STUB_GRUB=1 gt gt-hidden debian 0 uninstall
gk gt-hidden "put back byte for byte" 'cmp -s "$g/state/grub.orig" "$g/etc/default/grub"'

# A timeout of 0 from a drop-in: the main file cannot win, so our drop-in does.
STUB_GRUB=1 STUB_GRUB_HIDDEN=1 gt_box gt-dropto debian; g="$WORK/run/gt-dropto"
mkdir -p "$g/etc/default/grub.d"; echo 'GRUB_TIMEOUT=0' > "$g/etc/default/grub.d/40-quick.cfg"
echo 'GRUB_TERMINAL_OUTPUT=console' > "$g/etc/default/grub.d/45-console.cfg"
STUB_GRUB=1 gt gt-dropto debian 0 install
gk gt-dropto "drop-in carries the timeout" 'grep -qx "GRUB_TIMEOUT=\"5\"" "$g/etc/default/grub.d/99-vortex-theme.cfg"'
gk gt-dropto "and the terminal" 'grep -qx "GRUB_TERMINAL_OUTPUT=\"gfxterm\"" "$g/etc/default/grub.d/99-vortex-theme.cfg"'
gk gt-dropto "grub.cfg: a visible menu for 5s" 'grep -qx "set timeout_style=menu" "$g/boot/grub/grub.cfg" && grep -qx "set timeout=5" "$g/boot/grub/grub.cfg"'
# What our drop-in already carries is not a change on the next plan, and
# status reports what GRUB will see, our drop-in included.
STUB_GRUB=1 gt gt-dropto debian 0 plan
nowant gt-dropto 'GRUB_TIMEOUT 0 →|GRUB_TERMINAL_OUTPUT console →' 'plan after install: no change listed again'
STUB_GRUB=1 gt gt-dropto debian 0 status
want gt-dropto 'terminal: gfxterm' 'status: the terminal as GRUB sees it'
want gt-dropto 'menu: visible, GRUB_TIMEOUT=5' 'status: the timeout as GRUB sees it'
STUB_GRUB=1 gt gt-dropto debian 0 install
want gt-dropto 'already in place' 'second run: nothing to do'
STUB_GRUB=1 gt gt-dropto debian 0 uninstall
gk gt-dropto "main file back, our drop-in gone, theirs kept" 'cmp -s "$g/state/grub.orig" "$g/etc/default/grub" && [ ! -e "$g/etc/default/grub.d/99-vortex-theme.cfg" ] && [ -e "$g/etc/default/grub.d/40-quick.cfg" ]'

# An Ubuntu cloud image: GRUB_TERMINAL=console in grub.d is reported, never
# edited, and another package's GRUB_THEME there is beaten by our drop-in.
STUB_GRUB=1 STUB_GRUB_D=1 gt_box gt-cloud debian; g="$WORK/run/gt-cloud"
STUB_GRUB=1 gt gt-cloud debian 0 install
want gt-cloud 'GRUB_TERMINAL="console"' 'the console terminal reported'
gk gt-cloud "drop-in carries GRUB_THEME past 60_mint-theme.cfg" 'grep -q "^GRUB_THEME=\"$g/boot/grub/themes/vortex/theme.txt\"" "$g/etc/default/grub.d/99-vortex-theme.cfg"'
gk gt-cloud "the image's own grub.d untouched" 'grep -qx GRUB_TERMINAL=console "$g/etc/default/grub.d/50-cloudimg-settings.cfg"'
gk gt-cloud "timeout left: the theme cannot show anyway" '! grep -q TIMEOUT "$g/etc/default/grub.d/99-vortex-theme.cfg"'
STUB_GRUB=1 gt gt-cloud debian 0 uninstall
gk gt-cloud "drop-in gone, file back" '[ ! -e "$g/etc/default/grub.d/99-vortex-theme.cfg" ] && cmp -s "$g/state/grub.orig" "$g/etc/default/grub"'

# A drop-in that sorts after ours would still win: said, not fought.
STUB_GRUB=1 gt_box gt-late arch; g="$WORK/run/gt-late"
mkdir -p "$g/etc/default/grub.d"; echo 'GRUB_THEME="/x/theme.txt"' > "$g/etc/default/grub.d/zz-late.cfg"
STUB_GRUB=1 gt gt-late arch 0 plan
want gt-late 'zz-late.cfg sets GRUB_THEME and sorts after' 'warned'

# grub-customizer leftovers: the stock scripts an upgrade put back beside its
# proxies are disabled, so the menu comes out the same; uninstall re-enables
# them only after its own rebuild.
STUB_GRUB=1 STUB_GRUB_CUSTOMIZER=1 gt_box gt-gc arch; g="$WORK/run/gt-gc"
gtitles "$g/boot/grub/grub.cfg" > "$g/state/titles"
STUB_GRUB=1 gt gt-gc arch 0 install
gk gt-gc "rc 0" '[ "$(cat "$g/rc")" = 0 ]'
gk gt-gc "10_linux and 30_os-prober disabled" '[ ! -x "$g/etc/grub.d/10_linux" ] && [ ! -x "$g/etc/grub.d/30_os-prober" ]'
gk gt-gc "41_custom, which ran before, still on" '[ -x "$g/etc/grub.d/41_custom" ]'
gk gt-gc "the same menu" 'diff <(gtitles "$g/boot/grub/grub.cfg") "$g/state/titles" >/dev/null'
STUB_GRUB=1 gt gt-gc arch 0 uninstall
gk gt-gc "grub.d modes back" 'diff <(cd "$g/etc/grub.d" && stat -c "%n %a" [0-9]*) "$g/state/grubd.orig" >/dev/null'
gk gt-gc "still the same menu" 'diff <(gtitles "$g/boot/grub/grub.cfg") "$g/state/titles" >/dev/null'
# ...and a grub upgrade between install and uninstall, which puts the stock
# scripts back on: uninstall switches them off for its own rebuild, and on again.
STUB_GRUB=1 STUB_GRUB_CUSTOMIZER=1 gt_box gt-gcup arch; g="$WORK/run/gt-gcup"
gtitles "$g/boot/grub/grub.cfg" > "$g/state/titles"
STUB_GRUB=1 gt gt-gcup arch 0 install
( cd "$g/etc/grub.d" && chmod +x 10_linux 20_linux_xen 30_os-prober 30_uefi-firmware 40_custom )
STUB_GRUB=1 gt gt-gcup arch 0 uninstall
gk gt-gcup "rc 0, the same menu, nothing of ours left" '[ "$(cat "$g/rc")" = 0 ] && diff <(gtitles "$g/boot/grub/grub.cfg") "$g/state/titles" >/dev/null && ! grep -q vortex "$g/boot/grub/grub.cfg"'
gk gt-gcup "grub.d modes back" 'diff <(cd "$g/etc/grub.d" && stat -c "%n %a" [0-9]*) "$g/state/grubd.orig" >/dev/null'
nowant gt-gcup 'show twice|accept-menu-changes' 'no duplicated menu, no --accept-menu-changes hint'
# ...and grub-customizer itself uninstalled: its filter is gone, so every proxy
# passes its script through whole. Nothing can rebuild this menu as it is; the
# plan says so up front and the install touches nothing.
STUB_GRUB=1 STUB_GRUB_CUSTOMIZER=1 STUB_GRUB_CUSTOMIZER_GONE=1 gt_box gt-gcgone arch; g="$WORK/run/gt-gcgone"
STUB_GRUB=1 gt gt-gcgone arch 0 plan
want gt-gcgone "cannot install: grub-customizer's filter .*grubcfg-proxy is gone" 'the plan says why'
want gt-gcgone 'reinstall grub-customizer' 'and what to do'
STUB_GRUB=1 gt gt-gcgone arch 0 install
gk gt-gcgone "rc 1, nothing touched" '[ "$(cat "$g/rc")" = 1 ] && cmp -s "$g/state/grub.orig" "$g/etc/default/grub" && cmp -s "$g/state/grub.cfg.orig" "$g/boot/grub/grub.cfg" && [ ! -e "$g/boot/grub/themes/vortex" ] && diff <(cd "$g/etc/grub.d" && stat -c "%n %a" [0-9]*) "$g/state/grubd.orig" >/dev/null'
STUB_GRUB=1 gt gt-gcgone arch 0 status
want gt-gcgone 'grub-customizer: its filter .* is gone' 'status shows it'

# os-prober switched off since the last build: Windows would vanish. The plan
# says so, the install stops with nothing changed, and only an explicit
# --accept-menu-changes applies it.
STUB_GRUB=1 STUB_GRUB_OSPROBER_OFF=1 gt_box gt-osp arch; g="$WORK/run/gt-osp"
STUB_GRUB=1 gt gt-osp arch 0 plan
want gt-osp 'rebuilding would drop: Windows Boot Manager' 'the plan predicted it'
STUB_GRUB=1 gt gt-osp arch 0 install
gk gt-osp "rc 1" '[ "$(cat "$g/rc")" = 1 ]'
want gt-osp 'would lose: Windows Boot Manager' 'named the entry'
gk gt-osp "nothing changed" 'cmp -s "$g/state/grub.orig" "$g/etc/default/grub" && cmp -s "$g/state/grub.cfg.orig" "$g/boot/grub/grub.cfg" && [ ! -e "$g/boot/grub/themes/vortex" ] && [ ! -e "$g/etc/default/grub.theme-undo" ]'
STUB_GRUB=1 gt gt-osp arch 0 install --accept-menu-changes
gk gt-osp "accepted: applied, old one kept" '[ "$(cat "$g/rc")" = 0 ] && cmp -s "$g/state/grub.cfg.orig" "$g/boot/grub/grub.cfg.bak"'

# A grub-mkconfig that fails: everything done so far is rolled back.
STUB_GRUB=1 gt_box gt-fail arch; g="$WORK/run/gt-fail"
GT_ENV=(STUB_GRUB_MKCONFIG_FAIL=1); STUB_GRUB=1 gt gt-fail arch 0 install; GT_ENV=()
gk gt-fail "rc 1" '[ "$(cat "$g/rc")" = 1 ]'
want gt-fail 'Syntax error' "grub-mkconfig's own words shown"
gk gt-fail "rolled back" 'cmp -s "$g/state/grub.orig" "$g/etc/default/grub" && [ ! -e "$g/boot/grub/themes/vortex" ] && [ ! -e "$g/etc/default/grub.theme-undo" ]'

# This theme under its first name: the stale copy goes, and is not recorded as
# a theme to restore; a votex somebody changed is not ours, and stays.
STUB_GRUB=1 STUB_GRUB_OLD=1 gt_box gt-old arch; g="$WORK/run/gt-old"
STUB_GRUB=1 gt gt-old arch 0 install
gk gt-old "stale copy removed" '[ ! -e "$g/boot/grub/themes/grub-of-tsushima" ]'
gk gt-old "the changed votex kept" '[ -f "$g/boot/grub/themes/votex/notes.txt" ]'
nowant gt-old 'replaces the current theme' 'not called another theme'
STUB_GRUB=1 gt gt-old arch 0 uninstall
gk gt-old "uninstall leaves no GRUB_THEME to a deleted dir" '! grep -q "^GRUB_THEME=" "$g/etc/default/grub"'

# A different theme already called vortex is backed up; ours changed by hand
# later is too, rotating the first backup to .old.bak.
STUB_GRUB=1 gt_box gt-foreign arch; g="$WORK/run/gt-foreign"
mkdir -p "$g/boot/grub/themes/vortex"; echo 'title-text: "theirs"' > "$g/boot/grub/themes/vortex/theme.txt"
STUB_GRUB=1 gt gt-foreign arch 0 install
gk gt-foreign "theirs in vortex.bak" 'grep -q theirs "$g/boot/grub/themes/vortex.bak/theme.txt"'
echo extra >> "$g/boot/grub/themes/vortex/theme.txt"
STUB_GRUB=1 gt gt-foreign arch 0 install
want gt-foreign 'changed by hand' 'said why it backed up'
gk gt-foreign "rotated" 'grep -q extra "$g/boot/grub/themes/vortex.bak/theme.txt" && grep -q theirs "$g/boot/grub/themes/vortex.old.bak/theme.txt"'

# CRLF, export and indentation: kept on the line, but never a CR in ours
# (sh would keep it in the path). No final newline survives a round trip.
STUB_GRUB=1 gt_box gt-crlf arch; g="$WORK/run/gt-crlf"
sed -i -e 's/^GRUB_THEME=.*/  export GRUB_THEME=\/boot\/grub\/themes\/starfield\/theme.txt/' -e 's/$/\r/' "$g/etc/default/grub"
cp -p "$g/etc/default/grub" "$g/state/grub.orig"
STUB_GRUB=1 gt gt-crlf arch 0 install
gk gt-crlf "prefix and bare quoting kept, no CR in ours" 'grep -qx "  export GRUB_THEME=$g/boot/grub/themes/vortex/theme.txt" "$g/etc/default/grub"'
STUB_GRUB=1 gt gt-crlf arch 0 uninstall
gk gt-crlf "byte for byte" 'cmp -s "$g/state/grub.orig" "$g/etc/default/grub"'
STUB_GRUB=1 gt_box gt-noeol arch; g="$WORK/run/gt-noeol"
grep -v '^GRUB_THEME=' "$g/state/grub.orig" | head -c -1 > "$g/etc/default/grub"; cp -p "$g/etc/default/grub" "$g/state/grub.orig"
STUB_GRUB=1 gt gt-noeol arch 0 install
STUB_GRUB=1 gt gt-noeol arch 0 uninstall
gk gt-noeol "appended, then removed to the byte" 'cmp -s "$g/state/grub.orig" "$g/etc/default/grub"'

# Refused: a symlinked /etc/default/grub. Stopped: a hand-written grub.cfg.
STUB_GRUB=1 gt_box gt-link arch; g="$WORK/run/gt-link"
mv "$g/etc/default/grub" "$g/etc/default/grub.real"; ln -s grub.real "$g/etc/default/grub"
STUB_GRUB=1 gt gt-link arch 0 install
gk gt-link "rc 1" '[ "$(cat "$g/rc")" = 1 ]'
want gt-link 'is a link to' 'said why'
STUB_GRUB=1 gt_box gt-hand arch; g="$WORK/run/gt-hand"
printf "menuentry 'My own' {\n}\n" > "$g/boot/grub/grub.cfg"
STUB_GRUB=1 gt gt-hand arch 0 install
gk gt-hand "rc 1" '[ "$(cat "$g/rc")" = 1 ]'
want gt-hand 'would lose: My own' 'named the entry'

# The loader: another one booted this machine, or an older GRUB than the
# grub-mkconfig writing for it (grub-install not run since an upgrade).
STUB_GRUB=1 STUB_GRUB_LOADER="systemd-boot 257.1" gt_box gt-sdboot arch
STUB_GRUB=1 gt gt-sdboot arch 0 plan
want gt-sdboot 'went through systemd-boot 257.1, not GRUB' 'warned'
STUB_GRUB=1 STUB_GRUB_LOADER="GRUB 2.12" gt_box gt-older arch
STUB_GRUB=1 gt gt-older arch 0 plan
want gt-older 'GRUB 2.12 booted this machine, but grub-mkconfig is 2.14' 'warned'
# ...with the exact grub-install line when the EFI partition holds one GRUB
# loader. Never with Secure Boot on, never a guess between two, never off Arch.
g="$WORK/run/gt-older"
mkdir -p "$g/esp/EFI/GRUB" "$g/esp/EFI/refind"; : > "$g/esp/EFI/GRUB/grubx64.efi"; : > "$g/esp/EFI/refind/refind_x64.efi"
GT_ENV=(DOTFILES_GRUB_ESP="$g/esp"); STUB_GRUB=1 gt gt-older arch 0 plan
want gt-older "sudo grub-install --target=x86_64-efi --efi-directory=$g/esp --bootloader-id=GRUB --boot-directory=$g/boot --no-nvram" 'the exact grub-install line'
printf '\x06\x00\x00\x00\x01' > "$g/efivars/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c"
STUB_GRUB=1 gt gt-older arch 0 plan
want gt-older 'Secure Boot is on' 'Secure Boot: said so'
nowant gt-older 'sudo grub-install' 'Secure Boot: no plain grub-install'
rm -f "$g/efivars/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c"
STUB_GRUB=1 gt gt-older debian 0 plan
nowant gt-older 'sudo grub-install' 'not on Debian, whose package reinstalls the loader'
mkdir -p "$g/esp/EFI/arch"; : > "$g/esp/EFI/arch/grubx64.efi"
STUB_GRUB=1 gt gt-older arch 0 plan; GT_ENV=()
want gt-older 'it needs your --target and --efi-directory' 'two loaders: no guess'
# ...and once grub-install has run, its modules already match grub-mkconfig:
# only this boot is old, so it says the new one takes over, not "run it again".
mkdir -p "$g/boot/grub/x86_64-efi"; printf 'grub_version="2.14"\n' > "$g/boot/grub/x86_64-efi/modinfo.sh"
STUB_GRUB=1 gt gt-older arch 0 plan
want gt-older 'GRUB 2.14 is installed; this boot still went through 2.12 — it takes over at the next boot' 'grub-install already run: said so'
nowant gt-older 'grub-install' 'grub-install already run: not asked for again'
STUB_GRUB=1 gt gt-older arch 0 status
want gt-older 'GRUB 2.14 is installed in .*it takes over at the next boot' 'status says so too'

# GRUB_THEME changed by hand after the install: uninstall leaves it, still
# takes our copy away, and rebuilds so nothing points at it.
STUB_GRUB=1 gt_box gt-hand2 arch; g="$WORK/run/gt-hand2"
STUB_GRUB=1 gt gt-hand2 arch 0 install
sed -i 's#^GRUB_THEME=.*#GRUB_THEME="/boot/grub/themes/mine/theme.txt"#' "$g/etc/default/grub"
STUB_GRUB=1 gt gt-hand2 arch 0 uninstall
gk gt-hand2 "their line kept" 'grep -qx "GRUB_THEME=\"/boot/grub/themes/mine/theme.txt\"" "$g/etc/default/grub"'
gk gt-hand2 "our copy gone, nothing points at it" '[ ! -e "$g/boot/grub/themes/vortex" ] && ! grep -q vortex "$g/boot/grub/grub.cfg"'
# ...or installed again over it before any uninstall: the undo record is the
# hand-set theme now, not the one from before the first install.
STUB_GRUB=1 gt_box gt-hand3 arch; g="$WORK/run/gt-hand3"
STUB_GRUB=1 gt gt-hand3 arch 0 install
sed -i 's#^GRUB_THEME=.*#GRUB_THEME="/boot/grub/themes/mine/theme.txt"#' "$g/etc/default/grub"
STUB_GRUB=1 gt gt-hand3 arch 0 install
gk gt-hand3 "one record, for theirs" '[ "$(grep -c "^ours	GRUB_THEME=" "$g/etc/default/grub.theme-undo")" = 1 ] && grep -qx "was	GRUB_THEME=\"/boot/grub/themes/mine/theme.txt\"" "$g/etc/default/grub.theme-undo"'
STUB_GRUB=1 gt gt-hand3 arch 0 uninstall
gk gt-hand3 "uninstall puts theirs back, not starfield" 'grep -qx "GRUB_THEME=\"/boot/grub/themes/mine/theme.txt\"" "$g/etc/default/grub"'

# rebuild: install's checked rebuild after a change to /etc/default/grub. It
# applies the change when the menu comes out the same, and refuses on a
# machine where this script did not install the theme.
STUB_GRUB=1 gt_box gt-rebuild arch; g="$WORK/run/gt-rebuild"
STUB_GRUB=1 gt gt-rebuild arch 0 rebuild
gk gt-rebuild "not installed: rc 1" '[ "$(cat "$g/rc")" = 1 ]'
want gt-rebuild 'the theme is not installed by this script' 'not installed: said so'
STUB_GRUB=1 gt gt-rebuild arch 0 install
sed -i 's/^GRUB_TIMEOUT=.*/GRUB_TIMEOUT="7"/' "$g/etc/default/grub"
STUB_GRUB=1 gt gt-rebuild arch 0 rebuild
gk gt-rebuild "rc 0, the new timeout in grub.cfg" '[ "$(cat "$g/rc")" = 0 ] && grep -qx "set timeout=7" "$g/boot/grub/grub.cfg"'
want gt-rebuild 'rebuilt grub.cfg' 'said it rebuilt'
nowant gt-rebuild 'left as they are' 'no "left as they are" after the user'"'"'s own edit'
gk gt-rebuild "theme still in" 'grep -q "themes/vortex/theme.txt" "$g/boot/grub/grub.cfg"'

# The theme itself: everything GRUB's readers need, by GRUB's own rules.
STUB_GRUB=1 gt_box gt-verify arch
STUB_GRUB=1 gt gt-verify arch 0 verify
gk gt-verify "verify passes" '[ "$(cat "$WORK/run/gt-verify/rc")" = 0 ]'
# ...and a copy broken the two ways that blank it at boot: a progressive
# background (its frame marker turned into SOF2), and a scale method GRUB
# does not know, which fails the whole theme.
STUB_GRUB=1 gt_box gt-verify2 arch; g="$WORK/run/gt-verify2"
cp -R "$REPO/grub" "$g/grubcopy"
bg="$g/grubcopy/themes/vortex/$(sed -nE 's/^desktop-image:[[:space:]]*"([^"]+)".*/\1/p' "$g/grubcopy/themes/vortex/theme.txt")"
off="$(LC_ALL=C grep -obUa "$(printf '\xff\xc0')" "$bg" | head -n 1 | cut -d: -f1)"
printf '\xc2' | dd of="$bg" bs=1 seek=$((off + 1)) conv=notrunc 2>/dev/null
sed -i 's/^desktop-image-scale-method:.*/desktop-image-scale-method: "zoom"/' "$g/grubcopy/themes/vortex/theme.txt"
GT_SCRIPT="$g/grubcopy/grub-theme.sh" STUB_GRUB=1 gt gt-verify2 arch 0 verify
gk gt-verify2 "rc 1" '[ "$(cat "$g/rc")" = 1 ]'
want gt-verify2 'progressive \(GRUB reads baseline JPEGs only\)' 'progressive background caught'
want gt-verify2 'desktop-image-scale-method "zoom".*is not one GRUB knows' 'unknown scale method caught'

# grub.cfg edited after it was built. Extra --class options (an icon) are
# carried into the rebuilt one; a command added to an entry, or a password
# written into grub.cfg itself, would be lost, so that stops it.
STUB_GRUB=1 gt_box gt-class arch; g="$WORK/run/gt-class"
sed -i "s/^submenu 'Advanced options for Arch Linux' {/submenu 'Advanced options for Arch Linux' --class submenu {/" "$g/boot/grub/grub.cfg"
STUB_GRUB=1 gt gt-class arch 0 install
gk gt-class "rc 0" '[ "$(cat "$g/rc")" = 0 ]'
want gt-class 'kept from the current grub.cfg:.*Advanced options for Arch Linux' 'said it kept the icon'
gk gt-class "class still there, theme in" 'grep -q "^submenu .Advanced options for Arch Linux. --class submenu {" "$g/boot/grub/grub.cfg" && grep -q "themes/vortex/theme.txt" "$g/boot/grub/grub.cfg"'
STUB_GRUB=1 gt gt-class arch 0 uninstall
gk gt-class "class kept by uninstall too" 'grep -q "^submenu .Advanced options for Arch Linux. --class submenu {" "$g/boot/grub/grub.cfg"'
STUB_GRUB=1 gt_box gt-edited arch; g="$WORK/run/gt-edited"
sed -i "/^menuentry 'Arch Linux' {/a linux /vmlinuz-linux nomodeset" "$g/boot/grub/grub.cfg"
cp -p "$g/boot/grub/grub.cfg" "$g/state/grub.cfg.edited"
STUB_GRUB=1 gt gt-edited arch 0 install
gk gt-edited "rc 1, nothing changed" '[ "$(cat "$g/rc")" = 1 ] && cmp -s "$g/state/grub.orig" "$g/etc/default/grub" && cmp -s "$g/state/grub.cfg.edited" "$g/boot/grub/grub.cfg"'
want gt-edited 'would change: Arch Linux \(its commands\)' 'named the entry'
STUB_GRUB=1 gt_box gt-pw arch; g="$WORK/run/gt-pw"
{ printf 'set superusers="root"\npassword_pbkdf2 root grub.pbkdf2.sha512.10000.ABCDEF\n'; cat "$g/boot/grub/grub.cfg"; } > "$g/state/pw.cfg"
cat "$g/state/pw.cfg" > "$g/boot/grub/grub.cfg"
STUB_GRUB=1 gt gt-pw arch 0 install
gk gt-pw "rc 1, grub.cfg untouched" '[ "$(cat "$g/rc")" = 1 ] && cmp -s "$g/state/pw.cfg" "$g/boot/grub/grub.cfg"'
want gt-pw 'would drop its password: password_pbkdf2 root, set superusers="root"' 'named the lines'
nowant gt-pw 'grub\.pbkdf2\.' 'never printed the hash'
}

echo
echo "── docker app selection ─────────────────────────────────"
# 16. Docker: the first-ever exercise of the "applications" fzf menu in this
#     suite (no earlier scenario picked one, so this also proves the menu
#     itself works, not just docker). Arch takes the plain pacman path —
#     docker, docker-compose and docker-buildx are all in the official repo,
#     no bespoke bootstrap needed.
run arch-docker arch "$WORK/k-sel" DOTFILES_CONFIGS="git" DOTFILES_APPS="docker"
check   arch-docker 0
want    arch-docker 'Docker \+ Compose.*done' 'app reported installed'
d="$WORK/run/arch-docker"
for p in docker docker-compose docker-buildx; do
    grep -qxF "$p" "$d/state/installed" \
        && note arch-docker "$p installed" || bad arch-docker "$p missing"
done
grep -q 'usermod -aG docker' "$d/state/sudo.log" \
    && note arch-docker "user added to docker group" || bad arch-docker "no usermod call"
grep -q 'systemctl enable --now docker' "$d/state/sudo.log" \
    && note arch-docker "docker.service enabled" || bad arch-docker "no systemctl enable call"

# 17. Debian: needs the full repo bootstrap first — GPG key, sources.list.d
#     entry, apt update — before docker-ce is even installable. This is also
#     the first scenario to exercise apt_install_keyring end to end.
run debian-docker debian "$WORK/k-sel" DOTFILES_CONFIGS="git" DOTFILES_APPS="docker"
check   debian-docker 0
want    debian-docker 'Docker \+ Compose.*done' 'app reported installed'
d="$WORK/run/debian-docker"
for p in docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin; do
    grep -qxF "$p" "$d/state/installed" \
        && note debian-docker "$p installed" || bad debian-docker "$p missing"
done
src="$d/etc/apt/sources.list.d/docker.list"
if [ -f "$src" ] && grep -q 'download.docker.com/linux/debian' "$src" && grep -q 'bookworm' "$src"; then
    note debian-docker "docker.list points at the debian repo + codename"
else
    bad  debian-docker "docker.list missing or wrong host/codename"
fi
[ -s "$d/etc/apt/keyrings/docker.asc" ] \
    && note debian-docker "keyring written" || bad debian-docker "keyring missing"
grep -q 'usermod -aG docker' "$d/state/sudo.log" \
    && note debian-docker "user added to docker group" || bad debian-docker "no usermod call"
grep -q 'systemctl enable --now docker' "$d/state/sudo.log" \
    && note debian-docker "docker.service enabled" || bad debian-docker "no systemctl enable call"

# 18b. $USER is not a reliable answer to "who am I": it is unset under cron,
#      `docker exec` and some non-login shells — the reason the zsh arm asks the
#      kernel instead. The group add trusted it anyway, so on those boxes
#      `usermod -aG docker ""` failed behind a `|| true` and the transcript
#      still said the user had been added.
run docker-nouser arch "$WORK/k-sel" DOTFILES_CONFIGS="git" DOTFILES_APPS="docker" USER=
check docker-nouser 0
if grep -qE "usermod -aG docker $(id -un)( |$)" "$WORK/run/docker-nouser/state/sudo.log"; then
    note docker-nouser "asked the kernel who we are, not \$USER"
else
    bad  docker-nouser "added an empty username to the docker group"
fi
want docker-nouser "$(id -un) added to the docker group" 'and named the real account'

# 18. Ubuntu: same repo bootstrap, but the ubuntu host + noble codename, so a
#     copy-paste of the debian URL would go undetected without this.
run ubuntu-docker ubuntu "$WORK/k-sel" DOTFILES_CONFIGS="git" DOTFILES_APPS="docker"
check   ubuntu-docker 0
d="$WORK/run/ubuntu-docker"
src="$d/etc/apt/sources.list.d/docker.list"
if [ -f "$src" ] && grep -q 'download.docker.com/linux/ubuntu' "$src" && grep -q 'noble' "$src"; then
    note ubuntu-docker "docker.list points at the ubuntu repo + codename"
else
    bad  ubuntu-docker "docker.list missing or wrong host/codename"
fi

echo
echo "── vicinae (Arch only) ──────────────────────────────────"
# 19. The first app in the suite that is AUR-only: pacman -Si misses it, so
#     arch_install has to fall through to the helper. Every other Arch app here
#     is in the official repos, so that fallback — the shape of every AUR entry
#     in the app list — had never actually been taken by a scenario. Apps only:
#     a run that installs a config installs both fonts too, which is a second
#     thing to go wrong in a scenario about neither.
RUN_ARGS=--gui run arch-vicinae arch "$WORK/k-sel" DOTFILES_APPS="vicinae"
check   arch-vicinae 0
want    arch-vicinae 'Vicinae.*done'        'app reported installed'
d="$WORK/run/arch-vicinae"
grep -qxF vicinae-bin "$d/state/installed" \
    && note arch-vicinae "vicinae-bin installed" || bad arch-vicinae "vicinae-bin missing"
grep -qxF vicinae-bin "$d/state/aur-installed" 2>/dev/null \
    && note arch-vicinae "installed through the AUR helper" \
    || bad  arch-vicinae "never reached the AUR fallback"
# The package on its own is a launcher with nothing bound to it, and the toggle
# is an IPC call into a daemon — so the unit is enabled and the command to bind
# is named, or what ships is a hotkey wired to nothing.
want    arch-vicinae 'vicinae toggle'    'the toggle command is named'
grep -q -- '--user enable vicinae.service' "$d/state/systemctl.log" \
    && note arch-vicinae "the user unit was enabled" \
    || bad  arch-vicinae "nothing enabled vicinae.service"
# No display in the sandbox, so starting it would attach a layer-shell surface
# to a compositor that is not there. Enable now, start at the next login.
nowant  arch-vicinae 'start vicinae'                 'not started with no session'
want    arch-vicinae 'starts with your next graphical session' 'and says so'

# 19b. The same box once a compositor is up: the run that installs it can start
#      it too, so the hotkey works without logging out first.
STUB_ACTIVE=graphical-session.target \
    RUN_ARGS=--gui run vicinae-session arch "$WORK/k-sel" \
    DOTFILES_APPS="vicinae" WAYLAND_DISPLAY=wayland-0
check   vicinae-session 0
grep -q -- '--user start vicinae.service' "$WORK/run/vicinae-session/state/systemctl.log" \
    && note vicinae-session "started against a live session" \
    || bad  vicinae-session "enabled but never started"
want    vicinae-session 'vicinae.service is running'  'and verified it, not the exit status'
nowant  vicinae-session 'never reaches graphical-session' 'no autostart warning where it does'

# 19e. The same live session under a compositor that never starts
#      graphical-session.target — a bare Hyprland or sway launched from a TTY.
#      `enable` writes the symlink and systemd still never pulls it in, so the
#      run starts the server, reports it running, and every login after this
#      one has a hotkey wired to nothing. Say it here or the next reboot does.
RUN_ARGS=--gui run vicinae-notarget arch "$WORK/k-sel" \
    DOTFILES_APPS="vicinae" WAYLAND_DISPLAY=wayland-0
check   vicinae-notarget 0
grep -q -- '--user enable vicinae.service' "$WORK/run/vicinae-notarget/state/systemctl.log" \
    && note vicinae-notarget "enabled it anyway" \
    || bad  vicinae-notarget "did not enable it"
want    vicinae-notarget 'never reaches graphical-session' 'warned that it will not autostart'
want    vicinae-notarget 'exec-once = vicinae server'      'and named the line to add'

# 19d. Already running, started by something else — a compositor's exec-once
#      line, or by hand. The unit is `vicinae server --replace`, so starting it
#      would kill and relaunch a live launcher mid-session; enabling it is the
#      whole job. Found on a real desktop, where the unit was disabled and the
#      server was up anyway.
STUB_RUNNING=vicinae-server STUB_ACTIVE=graphical-session.target \
    RUN_ARGS=--gui run vicinae-running arch "$WORK/k-sel" \
    DOTFILES_APPS="vicinae" WAYLAND_DISPLAY=wayland-0
check   vicinae-running 0
vlog="$WORK/run/vicinae-running/state/systemctl.log"
if grep -q -- '--user enable vicinae.service' "$vlog"; then
    note vicinae-running "still enabled for the next login"
else
    bad  vicinae-running "did not enable it"
fi
if grep -q -- '--user start vicinae' "$vlog"; then
    bad  vicinae-running "replaced a running launcher mid-session"
else
    note vicinae-running "left the running instance alone"
fi
want    vicinae-running 'already running'  'and said why it did not start it'

# 19c. A container, WSL without systemd, a non-systemd distro: there is no user
#      manager to enable anything into, so it has to say what to run by hand
#      rather than report a service it never created.
STUB_NO_SYSTEMD=1 RUN_ARGS=--gui run vicinae-nosystemd arch "$WORK/k-sel" \
    DOTFILES_APPS="vicinae" WAYLAND_DISPLAY=wayland-0
check   vicinae-nosystemd 0
want    vicinae-nosystemd 'No systemd user session' 'said so plainly'
want    vicinae-nosystemd 'vicinae server'          'and named the command to run'
[ -s "$WORK/run/vicinae-nosystemd/state/systemctl.log" ] \
    && bad  vicinae-nosystemd "tried systemctl anyway" \
    || note vicinae-nosystemd "never touched systemctl"

# 20. No apt package exists at all, so the name has to be rejected outright —
#     an unattended run that quietly installs nothing is the failure mode the
#     --apps= flag exists to prevent.
RUN_ARGS="--gui --apps=vicinae" run debian-vicinae debian "$WORK/k-sel"
check   debian-vicinae 2
want    debian-vicinae 'Unknown app'        'rejected on Debian/Ubuntu'
want    debian-vicinae 'available:'         'and listed the real ones'

# 21. A launcher needs a display server, so it is stripped on a headless box
#     like every other GUI app — including on Arch, where the package exists.
run headless-vicinae arch "$WORK/k-sel" DOTFILES_APPS="vicinae"
check   headless-vicinae 2
want    headless-vicinae 'Unknown app'      'hidden with no display server'

echo
echo "── deepseek-harness (Arch only) ─────────────────────────"
# 21b. A second AUR-only app, but a plain CLI: not a GUI entry, so unlike
#      vicinae it must survive a headless run, and there is no service to wire.
#      Covers the AUR fallback and the Arch-only strip for it.
run     arch-dsh arch "$WORK/k-sel" DOTFILES_APPS="deepseek-harness"
check   arch-dsh 0
want    arch-dsh 'Deepseek Harness.*done'   'app reported installed'
d="$WORK/run/arch-dsh"
grep -qxF deepseek-harness-bin "$d/state/installed" \
    && note arch-dsh "deepseek-harness-bin installed" || bad arch-dsh "deepseek-harness-bin missing"
grep -qxF deepseek-harness-bin "$d/state/aur-installed" 2>/dev/null \
    && note arch-dsh "installed through the AUR helper" \
    || bad  arch-dsh "never reached the AUR fallback"

# No apt package, so an unattended Debian run rejects the name rather than
# quietly installing nothing.
RUN_ARGS="--apps=deepseek-harness" run debian-dsh debian "$WORK/k-sel"
check   debian-dsh 2
want    debian-dsh 'Unknown app'            'rejected on Debian/Ubuntu'

echo
echo "── orca (Arch only, headless too) ───────────────────────"
# 21c. Same shape as deepseek-harness, and the headless run is the point: Orca
#      is a desktop-ish tool but was asked for on headless Arch boxes too, so
#      it must not be in GUI_APPS. Only this run would notice if it were.
run     headless-orca arch "$WORK/k-sel" DOTFILES_APPS="orca"
check   headless-orca 0
want    headless-orca 'Orca.*done'          'installed on a headless Arch box'
d="$WORK/run/headless-orca"
grep -qxF stably-orca-bin "$d/state/installed" \
    && note headless-orca "stably-orca-bin installed" || bad headless-orca "stably-orca-bin missing"
grep -qxF stably-orca-bin "$d/state/aur-installed" 2>/dev/null \
    && note headless-orca "installed through the AUR helper" \
    || bad  headless-orca "never reached the AUR fallback"

RUN_ARGS="--apps=orca" run debian-orca debian "$WORK/k-sel"
check   debian-orca 2
want    debian-orca 'Unknown app'           'rejected on Debian/Ubuntu'

echo
echo "── obs-studio + zoom + slack + discord ──────────────────"
# 22. OBS is the only app whose extras are not optional: without
#     v4l2loopback-dkms the virtual camera fails at runtime and without
#     qt6-wayland the UI falls back to XWayland. They have no menu row of their
#     own, so nothing but this says they were actually installed. Zoom rides
#     along in the same run — it is the second AUR-only entry, so it also proves
#     the fallback is not something only vicinae's name reaches.
RUN_ARGS=--gui run arch-obs arch "$WORK/k-sel" DOTFILES_APPS="obs-studio,zoom,slack,discord-canary"
check   arch-obs 0
want    arch-obs 'OBS Studio.*done'  'app reported installed'
want    arch-obs 'Zoom.*done'        'and so did zoom'
want    arch-obs 'Slack.*done'       'and so did slack'
want    arch-obs 'Discord Canary.*done' 'and so did discord canary'
d="$WORK/run/arch-obs"
for p in obs-studio v4l2loopback-dkms qt6-wayland zoom slack-desktop discord-canary; do
    grep -qxF "$p" "$d/state/installed" \
        && note arch-obs "$p installed" || bad arch-obs "$p missing"
done
# slack is the menu name, slack-desktop the AUR package — the loop above is the
# only thing that would notice APP_PKG[slack] going wrong.
for p in zoom slack-desktop discord-canary; do
    if grep -qxF "$p" "$d/state/aur-installed" 2>/dev/null; then
        note arch-obs "$p came through the AUR helper"
    else
        bad  arch-obs "$p never reached the AUR fallback"
    fi
done

# 23. Same two packages on apt, under the same names — which is why there is no
#     *_DEB map entry for them, and why a typo there would be invisible without
#     a run on the other distro.
RUN_ARGS=--gui run debian-obs debian "$WORK/k-sel" DOTFILES_APPS="obs-studio"
check   debian-obs 0
want    debian-obs 'OBS Studio.*done'  'app reported installed'
d="$WORK/run/debian-obs"
for p in obs-studio v4l2loopback-dkms qt6-wayland; do
    grep -qxF "$p" "$d/state/installed" \
        && note debian-obs "$p installed" || bad debian-obs "$p missing"
done

# 24. Zoom has no apt repo, so the name is rejected rather than quietly skipped
#     — the same contract vicinae has on Debian.
RUN_ARGS="--gui --apps=zoom" run debian-zoom debian "$WORK/k-sel"
check   debian-zoom 2
want    debian-zoom 'Unknown app'  'rejected on Debian/Ubuntu'

# 24b. Same for slack: the AUR package wraps the vendor .deb, and Slack's apt
#      repo is gone, so the name must not be offered on apt either.
RUN_ARGS="--gui --apps=slack" run debian-slack debian "$WORK/k-sel"
check   debian-slack 2
want    debian-slack 'Unknown app'  'rejected on Debian'
# The rejection prints the whole offered pool, which is where the other half of
# the split shows: Discord Canary's .deb has no appindicator dependency, so it
# is offered on the same Debian box that cannot have Slack.
want    debian-slack 'available:.*discord-canary'  'while discord-canary is'

# 24c. Ubuntu is the one distro that gets Slack: libappindicator3-1 is still in
#      universe there, so Slack's own apt repo resolves. Nothing else in the
#      app list is Ubuntu-only, so this is the only cover the IS_UBUNTU branch
#      in APPS_LIST has.
RUN_ARGS="--gui --apps=slack" run ubuntu-slack ubuntu "$WORK/k-sel"
check   ubuntu-slack 0
want    ubuntu-slack 'Slack.*done'  'installed on Ubuntu'
d="$WORK/run/ubuntu-slack"
grep -qxF slack-desktop "$d/state/installed" \
    && note ubuntu-slack "slack-desktop installed" || bad ubuntu-slack "slack-desktop missing"
src="$d/etc/apt/sources.list.d/slack.list"
if [ -f "$src" ] && grep -q 'packagecloud.io/slacktechnologies/slack' "$src"; then
    note ubuntu-slack "slack.list points at Slack's own repo"
else
    bad  ubuntu-slack "slack.list missing or wrong host"
fi
[ -s "$d/etc/apt/keyrings/slack.asc" ] \
    && note ubuntu-slack "keyring written" || bad ubuntu-slack "keyring missing"

# 24d. Discord Canary on apt is a vendor .deb behind a 302 with no version in
#      the URL and no published checksum — the one caller of install_deb_url
#      that is not a GitHub release, and so the only thing that would notice
#      the split out of install_release_deb going wrong.
RUN_ARGS="--gui --apps=discord-canary" run debian-discord debian "$WORK/k-sel"
check   debian-discord 0
want    debian-discord 'Discord Canary.*done'  'installed on Debian'
grep -qxF discord-canary "$WORK/run/debian-discord/state/installed" \
    && note debian-discord "discord-canary installed" \
    || bad  debian-discord "discord-canary missing"

echo
echo "── restore bash ─────────────────────────────────────────"
# --restore-bash is the undo for the zsh setup, and the last thing between a
# botched zsh install and a box you cannot get a usable shell on over SSH. It
# only means anything after an install has happened, so every scenario here runs
# install.sh twice against ONE sandbox: `run` builds it, `rerun` re-enters the
# root the first pass left behind, and RUN_ARGS carries the flag in.

# 16. The ordinary undo. The bar is not "close enough" — the rc the user wrote
#     has to come back byte for byte, and the pristine copy has to survive it,
#     or the second attempt at an undo has nothing to work from.
run     restore-zsh ubuntu "$WORK/k-sel" DOTFILES_CONFIGS="zsh"
check   restore-zsh 0
rb_zsh="$WORK/run/restore-zsh/home"
grep -q 'hand interactive bash to zsh (v2)' "$rb_zsh/.bashrc" 2>/dev/null \
    && note restore-zsh "install wrote the v2 hook" \
    || bad  restore-zsh "no hook written — the undo below would prove nothing"
#     `bash -ic 'cmd'` is an interactive shell too; the hook used to exec zsh
#     there and the command never ran. A zsh that only says so stands in.
mkdir -p "$WORK/fakezsh"; printf '#!/bin/sh\necho ZSH\n' > "$WORK/fakezsh/zsh"; chmod +x "$WORK/fakezsh/zsh"
hk_out=$(PATH="$WORK/fakezsh:$PATH" bash --rcfile "$rb_zsh/.bashrc" -ic 'echo ran-cmd' 2>/dev/null </dev/null)
case "$hk_out" in
    *ran-cmd*) note restore-zsh "hook leaves bash -ic 'cmd' alone" ;;
    *)         bad  restore-zsh "hook exec'd zsh and dropped a bash -ic command: $hk_out" ;;
esac

#     Dry run first, and on this sandbox rather than a fresh one: a dry run over
#     a machine with nothing to undo cannot tell you whether it writes. Compared
#     as a full checksum manifest, not a list of paths a human thought of — the
#     failure that matters in a mode whose whole contract is "no writes" is the
#     write nobody went looking for.
manifest "$rb_zsh" > "$WORK/mf-dry-before"
RUN_ARGS="--restore-bash --dry-run" rerun restore-dry restore-zsh "$WORK/k-restore"
check   restore-dry 0
want    restore-dry 'Restore bash'                  'plan is printed'
want    restore-dry 'remove.*hand-off block'        'plan names the real work'
want    restore-dry 'dry run'                       'says nothing changed'
nowant  restore-dry 'Proceed\?'                     'never prompts'
manifest "$rb_zsh" > "$WORK/mf-dry-after"
cmp -s "$WORK/mf-dry-before" "$WORK/mf-dry-after" \
    && note restore-dry "sandbox HOME is untouched" \
    || bad  restore-dry "dry run wrote to HOME"

RUN_ARGS=--restore-bash rerun restore-undo restore-zsh "$WORK/k-restore"
check   restore-undo 0
want    restore-undo 'bash restored'                'reports success'
nowant  restore-undo 'Installation plan'             'short-circuits before the installer'
cmp -s "$SEED_BASHRC" "$rb_zsh/.bashrc" \
    && note restore-undo "~/.bashrc is byte-identical to the original" \
    || bad  restore-undo "~/.bashrc came back changed"
grep -q 'hand interactive bash to zsh' "$rb_zsh/.bashrc" 2>/dev/null \
    && bad  restore-undo "hook block still in ~/.bashrc" \
    || note restore-undo "no hook left behind"
[ -f "$rb_zsh/.bashrc.orig" ] \
    && note restore-undo "pristine copy kept, so this is repeatable" \
    || bad  restore-undo "pristine copy consumed by the restore"
{ [ -L "$rb_zsh/.zshrc" ] || [ -e "$rb_zsh/.zshrc" ]; } \
    && bad  restore-undo "~/.zshrc still stowed" \
    || note restore-undo "~/.zshrc unstowed"
# The passwd change is the step that locks people out, so it is asserted on the
# stub's own record rather than on a line of output claiming it happened.
lsh="$(cat "$WORK/run/restore-zsh/state/login_shell" 2>/dev/null)"
[ "$(basename "${lsh:-none}")" = bash ] \
    && note restore-undo "login shell is back to bash" \
    || bad  restore-undo "login shell is ${lsh:-unset}"

# 17. Someone who is not sure the first one worked runs it again. A second pass
#     has to be a no-op — the pristine copy is deliberately kept, so re-running
#     must not turn that into a way to end up with a *different* rc than the
#     first pass produced.
RUN_ARGS=--restore-bash rerun restore-again restore-zsh "$WORK/k-restore"
check   restore-again 0
nowant  restore-again 'remove the zsh hand-off block' 'nothing left to strip'
cmp -s "$SEED_BASHRC" "$rb_zsh/.bashrc" \
    && note restore-again "still byte-identical after a second run" \
    || bad  restore-again "second run changed ~/.bashrc"

# 18. On the documented curl bootstrap the flag physically cannot get through:
#     `curl | bash` hands bash the script on stdin, so there is no argv for
#     linux.sh to forward, whatever it does with "$@". The env var is the only
#     door, and it has to open onto exactly the same code. Declining comes first
#     on this sandbox, since "n" only proves anything while there is still
#     something left to lose.
run     restore-env ubuntu "$WORK/k-sel" DOTFILES_CONFIGS="zsh"
check   restore-env 0
rb_env="$WORK/run/restore-env/home"
manifest "$rb_env" > "$WORK/mf-decline-before"
RUN_ARGS=--restore-bash rerun restore-declined restore-env "$WORK/k-restore-no"
check   restore-declined 0
want    restore-declined 'Proceed\?'                'the prompt was reached'
nowant  restore-declined 'Restoring bash'           'n stops before any write'
manifest "$rb_env" > "$WORK/mf-decline-after"
cmp -s "$WORK/mf-decline-before" "$WORK/mf-decline-after" \
    && note restore-declined "sandbox HOME is untouched" \
    || bad  restore-declined "a declined restore still wrote to HOME"

rerun   restore-envvar restore-env "$WORK/k-restore" DOTFILES_RESTORE_BASH=1
check   restore-envvar 0
want    restore-envvar 'Restore bash'               'env var takes the restore path'
nowant  restore-envvar 'Installation plan'           'short-circuits before the installer'
cmp -s "$SEED_BASHRC" "$rb_env/.bashrc" \
    && note restore-envvar "~/.bashrc is byte-identical to the original" \
    || bad  restore-envvar "env var path restored something else"

# 19. A container or a minimal image with no ~/.bashrc at all. The installer
#     creates one to hold the hook, so the undo cannot strip the hook and call
#     it done — that leaves a file the machine never had and no bash config in
#     it. .bashrc.none is how the restore knows there is no original to put back
#     and that bash/.bashrc is what belongs there instead.
STUB_NO_BASHRC=1 run restore-nobashrc ubuntu "$WORK/k-sel" DOTFILES_CONFIGS="zsh"
check   restore-nobashrc 0
rb_none="$WORK/run/restore-nobashrc/home"
[ -f "$rb_none/.bashrc.none" ] \
    && note restore-nobashrc "absence recorded as ~/.bashrc.none" \
    || bad  restore-nobashrc "no ~/.bashrc.none written"
[ -e "$rb_none/.bashrc.orig" ] \
    && bad  restore-nobashrc "invented a pristine copy of a file that never existed" \
    || note restore-nobashrc "no bogus pristine copy"
RUN_ARGS=--restore-bash rerun restore-nobashrc-undo restore-nobashrc "$WORK/k-restore"
check   restore-nobashrc-undo 0
want    restore-nobashrc-undo 'there was no ~/.bashrc to restore' 'plan takes the repo path'
grep -q 'hand interactive bash to zsh' "$rb_none/.bashrc" 2>/dev/null \
    && bad  restore-nobashrc-undo "hook block still in ~/.bashrc" \
    || note restore-nobashrc-undo "no hook left behind"
# Stripping the hook out of the file the installer created leaves the file
# itself behind (1 byte, the newline the block was appended after), and stow
# refuses to write over a real file — so `stow_home bash` in restore_bash's
# `repo` branch would conflict and lose while the run still printed "bash
# restored". restore_bash clears that leftover first; this is what holds it to it.
if [ -e "$rb_none/.bashrc" ] && cmp -s "$rb_none/.bashrc" "$REPO/bash/.bashrc"; then
    note restore-nobashrc-undo "repo bash/.bashrc laid down"
else
    bad  restore-nobashrc-undo \
        "left a $(wc -c <"$rb_none/.bashrc" 2>/dev/null || echo 0)-byte ~/.bashrc, not bash/.bashrc"
fi

# 20. Every machine an earlier version of this installer touched already carries
#     a v1 block. Stacking a v2 one on top gives bash two execs and gives the
#     undo one range to strip, so the surviving half keeps handing every session
#     to zsh forever — with the flag that was supposed to stop it reporting
#     success. The pristine copy is taken on this same run, and it is write-once:
#     if it captures the v1 block, the wrong file is preserved permanently.
STUB_V1_HOOK=1 run restore-v1hook ubuntu "$WORK/k-sel" DOTFILES_CONFIGS="zsh"
check   restore-v1hook 0
rb_v1="$WORK/run/restore-v1hook/home"
v2n=$(grep -c '^# >>> hand interactive bash to zsh (v2) >>>' "$rb_v1/.bashrc" 2>/dev/null)
v1n=$(grep -c '^# >>> dotfiles: hand interactive bash to zsh >>>' "$rb_v1/.bashrc" 2>/dev/null)
[ "${v2n:-0}" = 1 ] \
    && note restore-v1hook "exactly one v2 block" \
    || bad  restore-v1hook "${v2n:-0} v2 blocks in ~/.bashrc"
[ "${v1n:-0}" = 0 ] \
    && note restore-v1hook "v1 block migrated, not stacked" \
    || bad  restore-v1hook "v1 block still underneath"
cmp -s "$SEED_BASHRC" "$rb_v1/.bashrc.orig" \
    && note restore-v1hook "pristine copy is the rc from before any hook" \
    || bad  restore-v1hook "pristine copy captured a hook"
RUN_ARGS=--restore-bash rerun restore-v1hook-undo restore-v1hook "$WORK/k-restore"
check   restore-v1hook-undo 0
cmp -s "$SEED_BASHRC" "$rb_v1/.bashrc" \
    && note restore-v1hook-undo "~/.bashrc is byte-identical to the pre-v1 original" \
    || bad  restore-v1hook-undo "~/.bashrc came back changed"

# 21. A ~/.zshrc symlink that is not ours. The undo used to unstow on a bare
#     -L, so it `rm`'d any symlink it found there: someone who tried this repo
#     and went back to pointing ~/.zshrc at their own dotfiles lost the link,
#     with no .bak and not one word said. This is the recovery command — it is
#     the last place that should take a file it did not make. The starship
#     branch four lines below it had checked the target all along.
build_root "$WORK/run/restore-foreign" ubuntu
mkdir -p "$WORK/run/restore-foreign/home/mydots"
printf '# my own zshrc, from before any of this\n' > "$WORK/run/restore-foreign/home/mydots/zshrc"
ln -s "$WORK/run/restore-foreign/home/mydots/zshrc" "$WORK/run/restore-foreign/home/.zshrc"
RUN_ARGS=--restore-bash install_pass "$WORK/run/restore-foreign" \
    "$WORK/run/restore-foreign" "$WORK/k-restore"
check restore-foreign 0
rb_f="$WORK/run/restore-foreign/home"
if [ -L "$rb_f/.zshrc" ] && [ "$(readlink "$rb_f/.zshrc")" = "$rb_f/mydots/zshrc" ]; then
    note restore-foreign "left a ~/.zshrc symlink that is not ours alone"
else
    bad  restore-foreign "deleted the user's own ~/.zshrc symlink"
fi
want restore-foreign 'your own symlink, not ours' 'and said why it was left'

#     The hook goes in through the user's own ~/.bashrc symlink (only a link
#     into the checkout is refused), so the undo has to take it out the same
#     way instead of reporting the block removed and leaving it.
build_root "$WORK/run/restore-linkrc" ubuntu
rb_l="$WORK/run/restore-linkrc/home"
mkdir -p "$rb_l/mydots"
{ printf '# my own bashrc\n'; cat "$SEED_V1_HOOK"; } > "$rb_l/mydots/bashrc"
rm -f "$rb_l/.bashrc"; ln -s "$rb_l/mydots/bashrc" "$rb_l/.bashrc"
RUN_ARGS=--restore-bash install_pass "$WORK/run/restore-linkrc" \
    "$WORK/run/restore-linkrc" "$WORK/k-restore"
check restore-linkrc 0
if [ -L "$rb_l/.bashrc" ] && ! grep -q 'hand interactive bash to zsh' "$rb_l/mydots/bashrc"; then
    note restore-linkrc "hook removed through the user's own ~/.bashrc symlink"
else
    bad  restore-linkrc "hook still in the file behind the user's ~/.bashrc symlink"
fi

# 22. Off means off, and a hook from an older body is refreshed on a re-run.
run     hook-refresh ubuntu "$WORK/k-sel" DOTFILES_CONFIGS="zsh"
check   hook-refresh 0
hr="$WORK/run/hook-refresh/home"
cp "$hr/.bashrc" "$WORK/seed/hook-fresh"
#     DOTFILES_NO_ZSH: 0/false/no (any case) mean "do hand off", 1 means don't.
for v in 0 False NO 1; do
    hk_out=$(echo 'echo past-hook' | PATH="$WORK/fakezsh:$PATH" DOTFILES_NO_ZSH=$v bash --rcfile "$hr/.bashrc" -i 2>/dev/null)
    case "$v:$hk_out" in
        1:*past-hook*) note hook-refresh "DOTFILES_NO_ZSH=1 stays in bash" ;;
        1:*)           bad  hook-refresh "DOTFILES_NO_ZSH=1 still handed off" ;;
        *:*ZSH*)       note hook-refresh "DOTFILES_NO_ZSH=$v is off: hands off" ;;
        *)             bad  hook-refresh "DOTFILES_NO_ZSH=$v counted as on" ;;
    esac
done
#     An out-of-date body (the marker is the same) is rewritten, not kept.
sed -i 's/BASH_EXECUTION_STRING/OLD_BODY/' "$hr/.bashrc"
rerun   hook-refresh2 hook-refresh "$WORK/k-sel" DOTFILES_CONFIGS="zsh"
check   hook-refresh2 0
if cmp -s "$WORK/seed/hook-fresh" "$hr/.bashrc"; then
    note hook-refresh2 "outdated hook block rewritten to the current one"
else
    bad  hook-refresh2 "outdated hook block was kept"
fi
#     Proceed? with no answer to read (EOF) is no: the undo must not run.
RUN_ARGS=--restore-bash rerun hook-eof hook-refresh "$WORK/k-none"
grep -q 'hand interactive bash to zsh' "$hr/.bashrc" \
    && note hook-eof "EOF at Proceed did not run the undo" \
    || bad  hook-eof "EOF at Proceed was taken as yes"

#     DOTFILES_PRIVATE=0 is off; a name list is never globbed against the cwd.
RUN_ARGS=--dry-run run priv-off ubuntu "$WORK/k-none" DOTFILES_CONFIGS="git" DOTFILES_PRIVATE=0
nowant priv-off 'repo traces' 'DOTFILES_PRIVATE=0 is not private mode'
RUN_ARGS=--dry-run run glob-apps ubuntu "$WORK/k-none" DOTFILES_APPS='*'
want   glob-apps 'Unknown app: \*' 'the * is a name, not a pattern'

#     A ~/.bashrc symlink that is the user's own gets no hook, and the plan says so.
build_root "$WORK/run/hook-userlink" ubuntu
hu="$WORK/run/hook-userlink/home"
mkdir -p "$hu/mydots"; printf '# mine\n' > "$hu/mydots/bashrc"
rm -f "$hu/.bashrc"; ln -s "$hu/mydots/bashrc" "$hu/.bashrc"
install_pass "$WORK/run/hook-userlink" "$WORK/run/hook-userlink" "$WORK/k-sel" DOTFILES_CONFIGS="zsh"
want    hook-userlink 'no .bashrc fallback hook'  'the plan says no hook will be written'
want    hook-userlink 'your own symlink'          'and so does the run'
grep -q 'hand interactive bash to zsh' "$hu/mydots/bashrc" \
    && bad  hook-userlink "wrote a hook through the user's own ~/.bashrc symlink" \
    || note hook-userlink "user's file behind the symlink untouched"

echo
echo "── interrupt ────────────────────────────────────────────"
# Ctrl-C has to stop the run. A trap that only cleans up does not: bash runs
# the handler and carries on, which is how a wait loop became unkillable.
ipt="$WORK/run/interrupt"
rm -rf "$ipt"; mkdir -p "$ipt/home" "$ipt/state" "$ipt/etc/apt/sources.list.d" "$ipt/share"
cp -a "$REPO" "$ipt/home/dotfiles"; rm -rf "$ipt/home/dotfiles/tests"
printf 'ID=ubuntu\nID_LIKE=debian\nVERSION_CODENAME=noble\n' > "$ipt/etc/os-release"
printf '/bin/sh\n' > "$ipt/etc/shells"; : > "$ipt/state/installed"
sandbox_repo "$ipt"
mkfifo "$ipt/keys"
# A real Ctrl-C, not a signal aimed at a pid: hold the fifo open, then write
# the interrupt character into the pty and let its line discipline turn that
# into SIGINT for the foreground process group — exactly what a keyboard does.
# `pkill -f 'bash ./install.sh'` matched script(1) too, so the two raced and
# the installer usually died by timeout instead of by the trap under test.
( exec 3>"$ipt/keys"; sleep 4; printf '\003' >&3; sleep 15; exec 3>&- ) &
holder=$!
# Foreground, deliberately, and with SIGINT forced back to its default.
#
# A non-interactive shell sets SIGINT to SIG_IGN in any child it starts
# asynchronously, and bash will not un-ignore a signal that was already ignored
# when it started — `trap _interrupt INT` becomes a silent no-op. That applies
# to everything below this shell, so it bites twice: once if the pty session is
# backgrounded here, and again if the whole suite was itself started in the
# background (nohup, &, most CI runners). The second one is invisible and makes
# this test pass interactively while failing in CI, which is worse than either.
# env(1) resets the disposition for the process it execs, which fixes both.
ENV_SIGDFL=()
env --default-signal=INT true 2>/dev/null && ENV_SIGDFL=(--default-signal=INT)
irc=0
( cd "$ipt/home/dotfiles" && env -i ${ENV_SIGDFL[@]+"${ENV_SIGDFL[@]}"} \
    HOME="$ipt/home" USER="$(id -un)" \
    PATH="$WORK/bin:$WORK/sysbin" TERM=dumb LANG=C SHELL=/bin/bash \
    STUB_STATE="$ipt/state" STUB_BIN="$WORK/bin" STUB_ROOT="$ipt" \
    timeout 60 script -qec "bash ./install.sh" /dev/null \
        < "$ipt/keys" > "$ipt/out.txt" 2>&1 ) || irc=$?
kill "$holder" 2>/dev/null
if [ "$irc" = 130 ]; then note interrupt "Ctrl-C exits 130"; else bad interrupt "Ctrl-C gave exit $irc"; fi
if grep -q 'Interrupted' "$ipt/out.txt"; then note interrupt "says so"; else bad interrupt "no message"; fi

# Same thing with the menu on screen. The menu takes the alternate screen and
# turns off echo, and it must not own the EXIT trap to undo that — this script
# already traps EXIT for the sudo keepalive and the temp dir, and the menu
# replacing it left the rest of the run with no cleanup at all.
# build_root, not a hand-rolled sandbox: this one has to get *past* the apt
# bootstrap to reach the menu, which means the stub package list has to be
# seeded the same way every other scenario seeds it.
ipt2="$WORK/run/interrupt-menu"
build_root "$ipt2" ubuntu
mkfifo "$ipt2/keys"
( exec 3>"$ipt2/keys"; sleep 8; printf '\003' >&3; sleep 15; exec 3>&- ) &
holder2=$!
irc2=0
( cd "$ipt2/home/dotfiles" && env -i ${ENV_SIGDFL[@]+"${ENV_SIGDFL[@]}"} \
    HOME="$ipt2/home" USER="$(id -un)" \
    PATH="$WORK/bin:$WORK/sysbin" TERM=xterm-256color LANG=en_US.UTF-8 SHELL=/bin/bash \
    STUB_STATE="$ipt2/state" STUB_BIN="$WORK/bin" STUB_ROOT="$ipt2" \
    timeout 60 script -qec "stty rows 40 cols 150 2>/dev/null; bash ./install.sh" /dev/null \
        < "$ipt2/keys" > "$ipt2/out.txt" 2>&1 ) || irc2=$?
kill "$holder2" 2>/dev/null
if [ "$irc2" = 130 ]; then note interrupt-menu "Ctrl-C in the menu exits 130"
else bad interrupt-menu "Ctrl-C gave exit $irc2"; fi
if grep -q 'Interrupted' "$ipt2/out.txt"; then note interrupt-menu "says so"
else bad interrupt-menu "no message"; fi
if grep -q $'\033\[?1049l' "$ipt2/out.txt"; then note interrupt-menu "alternate screen released"
else bad interrupt-menu "left the terminal on the alternate screen"; fi
if grep -q 'ctrl-d review' "$ipt2/out.txt"; then note interrupt-menu "the menu was up when it happened"
else bad interrupt-menu "menu never drew, so this proved nothing"; fi

echo
echo "── private-mode residue ─────────────────────────────────"
# Whatever identity the checked-in .gitconfig carries must be gone afterwards,
# along with this repo's own URL and the host the bootstrap is served from.
# All three are derived from the files, never hardcoded here.
#
# Note what is deliberately NOT asserted: a bare 'github.com/'. The configs are
# full of upstream URLs — zinit, catppuccin, nerd-fonts, fastfetch's schema —
# and the installer needs them to download anything at all. Private mode
# removes the URL that says whose this is, not every URL in the tree.
mapfile -t IDENT < <(sed -nE 's/^[[:space:]]*(name|email)[[:space:]]*=[[:space:]]*//p' \
    "$REPO/git/.gitconfig" 2>/dev/null)
# owner/repo out of linux.sh's REPO=, and the bootstrap host out of the README
REPO_SLUG="$(sed -nE 's#^REPO=https?://github\.com/([^/]+/[^/ ]+)\.git.*#\1#p' \
    "$REPO/linux.sh" 2>/dev/null | head -1)"
BOOT_HOST="$(grep -ohE '[A-Za-z0-9.-]+/linux\.sh' "$REPO/README.md" 2>/dev/null \
    | sed 's#/linux\.sh$##' | sort -u | head -1)"
for scen in ubuntu-private ubuntu-private-deadgit; do
    d="$WORK/run/$scen/home/dotfiles"
    for pat in "${IDENT[@]}" "$REPO_SLUG" "$BOOT_HOST"; do
        [ -n "$pat" ] || continue
        if grep -rqiF -- "$pat" "$d" 2>/dev/null; then
            bad  "$scen" "'$pat' still present"
        else
            note "$scen" "'$pat' removed"
        fi
    done
    # Identity is only half the promise. A folder still holding a shellcheck
    # config and an .editorconfig is legibly a checkout whatever .git says, and
    # that is what "no sign that ~/dotfiles came from a repo" was leaving behind.
    # tests/ is on the same list and takes the same code path as .github, but it
    # cannot be asserted here: build_root strips it from the staged copy.
    for f in .editorconfig .shellcheckrc; do
        if [ -e "$d/$f" ]; then bad  "$scen" "$f survived"
        else                    note "$scen" "$f removed"; fi
    done
    # The deliberate exception, asserted so it does not get tidied onto the
    # delete list later: doctor.sh names nobody and is the only way to work out
    # what went wrong on a machine that now has no repo to compare against.
    if [ -f "$d/doctor.sh" ]; then note "$scen" "doctor.sh kept"
    else                           bad  "$scen" "doctor.sh deleted"; fi
    if [ -f "$d/install.sh" ] && bash -n "$d/install.sh" 2>/dev/null; then
        note "$scen" "scrubbed install.sh still parses"
    else
        bad  "$scen" "scrubbed install.sh broken"
    fi
done

echo
echo "── ccstatusline ─────────────────────────────────────────"
# The one config with no package behind it on either distro: Claude Code runs
# it as `bunx -y ccstatusline@latest`, so selecting it pulls bun in as an app —
# and the curl stub installs a real one, so these runs go all the way through.
RUN_ARGS="--configs=ccstatusline" run ccstatusline ubuntu "$WORK/k-sel"
check   ccstatusline 0
want    ccstatusline 'adding bun'            'pulls bun in on its own'
want    ccstatusline 'statusline wired up'   'wires Claude Code up on its own'
nowant  ccstatusline 'apt-get install bun'   'never tries to apt bun'
# The whole point of the pull: selecting only the config must still leave a
# machine that can render. A statusline wired to a bunx that is not installed
# is a blank status line, which is exactly what shipped and had to be fixed.
want    ccstatusline 'Bun'                   'bun reaches the applications step'
nowant  ccstatusline 'tick Bun in the apps'  'never tells the user to go do it'
# Each step has to close its own box, or the next header opens inside it.
if [ "$(grep -c 'Statusline ready' "$WORK/run/ccstatusline/clean.txt")" -ge 1 ]; then
    note ccstatusline "the statusline step closes its box"
else
    bad  ccstatusline "statusline step left its box unterminated"
fi

d="$WORK/run/ccstatusline/home"
if [ -L "$d/.config/ccstatusline/settings.json" ]; then
    note ccstatusline "settings.json stowed as a symlink"
else
    bad  ccstatusline "settings.json is not a symlink into the repo"
fi
# The file has to survive the trip: a statusline whose JSON does not parse is
# the failure mode that shows up only once Claude Code renders it.
if [ -r "$d/.config/ccstatusline/settings.json" ] \
   && python3 -c "import json,sys; json.load(open(sys.argv[1]))" \
        "$d/.config/ccstatusline/settings.json" 2>/dev/null; then
    note ccstatusline "stowed settings.json is valid JSON"
else
    bad  ccstatusline "stowed settings.json is missing or not valid JSON"
fi
# Created from nothing when Claude Code has never run on this machine.
if python3 - "$d/.claude/settings.json" <<'PY' 2>/dev/null
import json, sys
d = json.load(open(sys.argv[1]))
sys.exit(0 if "ccstatusline" in d["statusLine"]["command"] else 1)
PY
then note ccstatusline "settings.json created with the statusLine"
else bad  ccstatusline "no statusLine written into ~/.claude/settings.json"
fi

# ── the part that must never go wrong ────────────────────────────────────────
# ~/.claude/settings.json is the user's, not this repo's. These three scenarios
# are the ways an installer ruins someone's day: eating their other settings,
# silently replacing a statusline they wrote, and mangling a file it could not
# parse. Each seeds the file first, then asserts what survived.
mkdir -p "$WORK/seed"

# 1. A populated settings.json keeps every unrelated key, exactly.
build_root "$WORK/run/ccsl-keep" ubuntu
mkdir -p "$WORK/run/ccsl-keep/home/.claude"
cat > "$WORK/run/ccsl-keep/home/.claude/settings.json" <<'JSON'
{
  "model": "opus",
  "permissions": { "defaultMode": "auto" },
  "enabledPlugins": { "somebody@somewhere": true },
  "theme": "dark"
}
JSON
RUN_ARGS="--configs=ccstatusline" install_pass \
    "$WORK/run/ccsl-keep" "$WORK/run/ccsl-keep" "$WORK/k-sel"
check ccsl-keep 0
if python3 - "$WORK/run/ccsl-keep/home/.claude/settings.json" <<'PY' 2>/dev/null
import json, sys
d = json.load(open(sys.argv[1]))
assert d["model"] == "opus",                        "model lost"
assert d["permissions"]["defaultMode"] == "auto",   "permissions lost"
assert d["enabledPlugins"]["somebody@somewhere"],   "plugins lost"
assert d["theme"] == "dark",                        "theme lost"
assert "ccstatusline" in d["statusLine"]["command"], "statusLine not written"
PY
then note ccsl-keep "every unrelated key survived the merge"
else bad  ccsl-keep "the merge dropped or corrupted existing settings"
fi
if [ -f "$WORK/run/ccsl-keep/home/.claude/settings.json.orig" ]; then
    note ccsl-keep "kept a pristine copy of the original"
else
    bad  ccsl-keep "no .orig copy taken before editing"
fi

# 2. Somebody else's statusline is left exactly as it was.
build_root "$WORK/run/ccsl-foreign" ubuntu
mkdir -p "$WORK/run/ccsl-foreign/home/.claude"
cat > "$WORK/run/ccsl-foreign/home/.claude/settings.json" <<'JSON'
{ "statusLine": { "type": "command", "command": "~/bin/my-own-statusline.sh" } }
JSON
cp "$WORK/run/ccsl-foreign/home/.claude/settings.json" "$WORK/seed/foreign.json"
RUN_ARGS="--configs=ccstatusline" install_pass \
    "$WORK/run/ccsl-foreign" "$WORK/run/ccsl-foreign" "$WORK/k-sel"
check  ccsl-foreign 0
want   ccsl-foreign 'Left your existing statusLine alone' 'says it stood back'
want   ccsl-foreign 'Statusline unchanged'   'and closes the box without claiming ready'
nowant ccsl-foreign 'Statusline ready'       'never says ready about somebody else s'
if cmp -s "$WORK/seed/foreign.json" "$WORK/run/ccsl-foreign/home/.claude/settings.json"; then
    note ccsl-foreign "a hand-written statusLine is byte-identical afterwards"
else
    bad  ccsl-foreign "overwrote a statusLine it did not put there"
fi

# 3. Unparseable JSON is reported and left alone — never rewritten from scratch.
build_root "$WORK/run/ccsl-broken" ubuntu
mkdir -p "$WORK/run/ccsl-broken/home/.claude"
printf '{ "model": "opus", oops not json\n' \
    > "$WORK/run/ccsl-broken/home/.claude/settings.json"
cp "$WORK/run/ccsl-broken/home/.claude/settings.json" "$WORK/seed/broken.json"
RUN_ARGS="--configs=ccstatusline" install_pass \
    "$WORK/run/ccsl-broken" "$WORK/run/ccsl-broken" "$WORK/k-sel"
check  ccsl-broken 0
want   ccsl-broken 'not valid JSON'  'reports the file it could not read'
want   ccsl-broken 'Statusline unchanged' 'and does not report it ready'
if cmp -s "$WORK/seed/broken.json" "$WORK/run/ccsl-broken/home/.claude/settings.json"; then
    note ccsl-broken "left the unparseable file exactly as it found it"
else
    bad  ccsl-broken "modified a settings.json it could not parse"
fi

# 3b. Selecting Claude Code itself is the other trigger — the app is the thing
# that renders the statusline, so installing it wires the statusline up too,
# with no config selected at all.
RUN_ARGS="--apps=claude-code" run ccsl-app ubuntu "$WORK/k-sel"
check ccsl-app 0
want  ccsl-app 'statusline wired up'  'installing Claude Code wires it up'
# ~/.claude/settings.json is not a stow target, so the plan has to name the
# write before it happens. Only the ccstatusline config used to say it, which
# left this path editing a file nothing had mentioned.
want  ccsl-app 'point Claude Code at ccstatusline' 'the plan names the settings.json write'
if python3 - "$WORK/run/ccsl-app/home/.claude/settings.json" <<'PY' 2>/dev/null
import json, sys
d = json.load(open(sys.argv[1]))
sys.exit(0 if "ccstatusline" in d["statusLine"]["command"] else 1)
PY
then note ccsl-app "statusLine written from the apps path"
else bad  ccsl-app "apps path did not wire the statusline"
fi

# 4. Running twice changes nothing the second time. "Already in there" has to
# mean the file is not rewritten at all — not rewritten to identical content,
# which would still churn mtime and reformat anything hand-edited.
cp "$WORK/run/ccsl-keep/home/.claude/settings.json" "$WORK/seed/afterfirst.json"
RUN_ARGS="--configs=ccstatusline" rerun ccsl-again ccsl-keep "$WORK/k-sel"
check ccsl-again 0
want  ccsl-again 'already wired up'  'second run is a no-op'
if cmp -s "$WORK/seed/afterfirst.json" "$WORK/run/ccsl-keep/home/.claude/settings.json"; then
    note ccsl-again "already-wired settings.json is left byte-identical"
else
    bad  ccsl-again "rewrote a settings.json that was already correct"
fi
if ls "$WORK/run/ccsl-keep/home/.claude/".settings.json.new_* >/dev/null 2>&1; then
    bad  ccsl-again "left a staging temp file behind in ~/.claude"
else
    note ccsl-again "no staging temp file left behind"
fi

# 4b. The helper exiting 1 because it crashed is not "already right". A
# command that is not a string makes it raise; that used to read as wired.
build_root "$WORK/run/ccsl-crash" ubuntu
mkdir -p "$WORK/run/ccsl-crash/home/.claude"
printf '{"statusLine":{"type":"command","command":5}}\n' > "$WORK/run/ccsl-crash/home/.claude/settings.json"
RUN_ARGS="--configs=ccstatusline" install_pass \
    "$WORK/run/ccsl-crash" "$WORK/run/ccsl-crash" "$WORK/k-sel"
nowant ccsl-crash 'already wired up' 'a crashed merge is not reported as wired'
want   ccsl-crash 'Could not update'  'and says it left the file alone'

# 5. A managed statusLine outranks user settings, so the merge still happens but
# must not be reported as the statusline that will actually render.
build_root "$WORK/run/ccsl-managed" ubuntu
mkdir -p "$WORK/run/ccsl-managed/etc/claude-code"
cat > "$WORK/run/ccsl-managed/etc/claude-code/managed-settings.json" <<'JSON'
{ "statusLine": { "type": "command", "command": "/opt/corp/statusline" } }
JSON
RUN_ARGS="--configs=ccstatusline" install_pass \
    "$WORK/run/ccsl-managed" "$WORK/run/ccsl-managed" "$WORK/k-sel" \
    CC_MANAGED_SETTINGS="$WORK/run/ccsl-managed/etc/claude-code/managed-settings.json"
check ccsl-managed 0
want  ccsl-managed 'managed statusLine overrides it'  'says the write will not win'
if python3 - "$WORK/run/ccsl-keep/home/.claude/settings.json" <<'PY' 2>/dev/null
import json, sys
d = json.load(open(sys.argv[1]))
sys.exit(0 if d["model"] == "opus" and "ccstatusline" in d["statusLine"]["command"] else 1)
PY
then note ccsl-again "settings still intact after a second pass"
else bad  ccsl-again "the second pass damaged settings.json"
fi

# 6. A settings.json the user symlinked into a checkout of their own is edited
#    through the link. The mv into place used to replace the link with a plain
#    file, forking their settings from the copy they actually keep.
build_root "$WORK/run/ccsl-link" ubuntu
h="$WORK/run/ccsl-link/home"
mkdir -p "$h/mydots/claude" "$h/.claude"
printf '{ "model": "opus" }\n' > "$h/mydots/claude/settings.json"
ln -s ../mydots/claude/settings.json "$h/.claude/settings.json"
RUN_ARGS="--configs=ccstatusline" install_pass \
    "$WORK/run/ccsl-link" "$WORK/run/ccsl-link" "$WORK/k-sel"
check ccsl-link 0
want  ccsl-link 'statusline wired up' 'wires it up through the link'
if [ "$(readlink "$h/.claude/settings.json")" = ../mydots/claude/settings.json ]; then
    note ccsl-link "the user's settings.json symlink is still a symlink"
else
    bad  ccsl-link "replaced the user's settings.json symlink with a plain file"
fi
if python3 - "$h/mydots/claude/settings.json" <<'PY' 2>/dev/null
import json, sys
d = json.load(open(sys.argv[1]))
sys.exit(0 if d["model"] == "opus" and "ccstatusline" in d["statusLine"]["command"] else 1)
PY
then note ccsl-link "the file behind the link got the statusLine"
else bad  ccsl-link "the file behind the link was not updated"
fi
if [ -f "$h/.claude/settings.json.orig" ] && [ "$(ls -A "$h/mydots/claude")" = settings.json ]; then
    note ccsl-link ".orig kept beside the link, nothing left in their checkout"
else
    bad  ccsl-link "the .orig or a temp file landed in the user's own checkout"
fi

echo
echo "── protonvpn: the symlinks under ~/scripts ──────────────"
# ~/scripts is a directory plenty of people already have, and pointing it at a
# synced folder or a second drive is an ordinary thing to do. This arm used to
# `rm` any symlink it found at ~/scripts or ~/scripts/pvpn before stowing — no
# .bak, no message, in backup mode too. The link is the only record of where
# they wanted it, and it was the one arm the "stop deleting symlinks that are
# not ours" pass missed.

# 1. A foreign ~/scripts is left exactly where it points, and the stow goes
#    through it into the real directory.
build_root "$WORK/run/pvpn-scripts" ubuntu
mkdir -p "$WORK/run/pvpn-scripts/home/elsewhere"
ln -s "$WORK/run/pvpn-scripts/home/elsewhere" "$WORK/run/pvpn-scripts/home/scripts"
install_pass "$WORK/run/pvpn-scripts" "$WORK/run/pvpn-scripts" "$WORK/k-sel" \
    DOTFILES_CONFIGS="protonvpn"
check pvpn-scripts 0
h="$WORK/run/pvpn-scripts/home"
if [ -L "$h/scripts" ] && [ "$(readlink "$h/scripts")" = "$h/elsewhere" ]; then
    note pvpn-scripts "left ~/scripts pointing where the user put it"
else
    bad  pvpn-scripts "deleted or replaced the user's own ~/scripts symlink"
fi
if [ -L "$h/elsewhere/pvpn/pvpn.zsh" ]; then
    note pvpn-scripts "stowed through the link into the real directory"
else
    bad  pvpn-scripts "pvpn.zsh did not land through the ~/scripts link"
fi

# 2. A foreign ~/scripts/pvpn is moved aside, not deleted — the same treatment
#    backup_file gives every other symlink that is not ours.
build_root "$WORK/run/pvpn-dir" ubuntu
mkdir -p "$WORK/run/pvpn-dir/home/scripts" "$WORK/run/pvpn-dir/home/mine"
ln -s "$WORK/run/pvpn-dir/home/mine" "$WORK/run/pvpn-dir/home/scripts/pvpn"
install_pass "$WORK/run/pvpn-dir" "$WORK/run/pvpn-dir" "$WORK/k-sel" \
    DOTFILES_CONFIGS="protonvpn"
check pvpn-dir 0
h="$WORK/run/pvpn-dir/home"
if [ -L "$h/scripts/pvpn.bak" ] && [ "$(readlink "$h/scripts/pvpn.bak")" = "$h/mine" ]; then
    note pvpn-dir "the foreign pvpn symlink was backed up, not deleted"
else
    bad  pvpn-dir "lost the user's ~/scripts/pvpn symlink"
fi
if [ -L "$h/scripts/pvpn/pvpn.zsh" ]; then
    note pvpn-dir "and ours stowed into a real directory in its place"
else
    bad  pvpn-dir "pvpn.zsh was not stowed after the backup"
fi
want pvpn-dir 'is your own symlink, not ours' 'the plan warned before touching it'

echo
echo "── delete mode's two documented exceptions ───────────────"
# BACKUP_MODE=delete means "wipe an existing CONFIG with no .bak" — but two
# files predate this repo touching the machine at all, and CLAUDE.md carves
# both out by name ("the one documented exception to delete mode", said twice,
# once for each). Neither has ever had a test. If either guard is ever folded
# into the general delete-mode branch instead of kept as its own unconditional
# step, this is what would still catch it.

# 1. ~/.bashrc.orig (or ~/.bashrc.none) is the only copy --restore-bash has to
#    work from. snapshot_bashrc is explicitly "not gated on $BACKUP_MODE", and
#    the bash case arm calls it before backup_file for exactly this reason —
#    in delete mode backup_file rm -rf's ~/.bashrc outright, so a snapshot
#    taken afterwards, or not at all, would make the edit irreversible. Select
#    the bash config in delete mode and prove the snapshot is on disk
#    afterwards, not just that the run exits 0.
RUN_ARGS="--configs=bash --backup-mode=delete" run bashrc-delete-snapshot ubuntu "$WORK/k-none"
check   bashrc-delete-snapshot 0
want    bashrc-delete-snapshot 'Deleted.*~/.bashrc' 'delete mode really ran, not a silent fallback to backup'
d="$WORK/run/bashrc-delete-snapshot/home"
if [ -f "$d/.bashrc.orig" ] || [ -f "$d/.bashrc.none" ]; then
    note bashrc-delete-snapshot "the pristine bashrc snapshot survives a delete-mode run"
else
    bad  bashrc-delete-snapshot "no ~/.bashrc.orig or ~/.bashrc.none after a delete-mode bash install"
fi
[ -e "$d/.bashrc.bak" ] \
    && bad  bashrc-delete-snapshot "a .bashrc.bak exists too — this did not exercise delete mode" \
    || note bashrc-delete-snapshot "no .bashrc.bak, confirming the delete path (not backup) is what ran"

# 2. ~/.claude/settings.json is Claude Code's own file, not this repo's, and
#    wire_claude_statusline never calls backup_file or stow_config on it at
#    all — it does its own atomic merge-and-mv regardless of $BACKUP_MODE, the
#    same way the bashrc snapshot sidesteps it. Seed it with a key this repo
#    has never heard of, select ccstatusline in delete mode, and the file has
#    to still be there with that key intact — mirrors the ccsl-keep scenario
#    above, with delete mode added.
build_root "$WORK/run/ccsl-delete" ubuntu
mkdir -p "$WORK/run/ccsl-delete/home/.claude"
cat > "$WORK/run/ccsl-delete/home/.claude/settings.json" <<'JSON'
{ "someUnrelatedKey": "keep me", "model": "opus" }
JSON
RUN_ARGS="--configs=ccstatusline --backup-mode=delete" install_pass \
    "$WORK/run/ccsl-delete" "$WORK/run/ccsl-delete" "$WORK/k-none"
check   ccsl-delete 0
cc="$WORK/run/ccsl-delete/home/.claude/settings.json"
if [ -f "$cc" ]; then
    note ccsl-delete "~/.claude/settings.json still exists after a delete-mode run"
else
    bad  ccsl-delete "delete mode removed ~/.claude/settings.json"
fi
if python3 -c 'import json,sys
d = json.load(open(sys.argv[1]))
sys.exit(0 if d.get("someUnrelatedKey") == "keep me" else 1)' "$cc" 2>/dev/null; then
    note ccsl-delete "its unrelated key survived, and the file is still valid JSON"
else
    bad  ccsl-delete "the unrelated key was lost, or the file is no longer valid JSON"
fi

echo
echo "── --uninstall and --backups ────────────────────────────"
# The undo path, and it had no scenario at all. One home throughout: a
# hand-written ~/.gitconfig that the install moves to .bak, git and tmux's
# theme stowed, and an older .old.bak generation already lying around.
printf 'y\n\n'  > "$WORK/k-yes"      # one [y/N] → yes
build_root "$WORK/run/uninst" ubuntu
h="$WORK/run/uninst/home"
printf '[user]\n\tname = MINE\n' > "$h/.gitconfig"
cp "$h/.gitconfig" "$WORK/seed/gitconfig"
printf 'older\n' > "$h/.gitconfig.old.bak"
install_pass "$WORK/run/uninst" "$WORK/run/uninst" "$WORK/k-sel" \
    DOTFILES_CONFIGS="git" DOTFILES_TOOLS="tmux"
check uninst 0
if [ -L "$h/.gitconfig" ] && [ -L "$h/.config/tmux/tmux.conf" ]; then
    note uninst "git and the tmux theme stowed"
else
    bad  uninst "setup did not stow git and tmux — the rest of this section is moot"
fi

RUN_ARGS="--backups" rerun uninst-list uninst "$WORK/k-none"
check uninst-list 0
want  uninst-list '\.gitconfig\.bak'     'lists the .bak the install left'
want  uninst-list '\.gitconfig\.old\.bak' 'and the older generation'

# --configs is ignored by both run-alone modes, and an ignored flag must not
# answer their one question either. It did: --configs set UNATTENDED, and
# UNATTENDED skipped the [y/N] — prune deleted, uninstall unstowed everything,
# nobody asked.
RUN_ARGS="--backups=prune --configs=git" rerun uninst-prune uninst "$WORK/k-no"
check uninst-prune 0
want  uninst-prune 'Delete every \.old\.bak above' 'prune still asks'
if [ -e "$h/.gitconfig.old.bak" ]; then
    note uninst-prune "and a no keeps the .old.bak"
else
    bad  uninst-prune "pruned without asking"
fi
RUN_ARGS="--uninstall --configs=git" rerun uninst-ignored uninst "$WORK/k-no"
check uninst-ignored 0
want  uninst-ignored 'Proceed\? \[y/N\]'  'uninstall still asks'
want  uninst-ignored 'Cancelled'          'and takes no for an answer'
if [ -L "$h/.gitconfig" ] && [ -L "$h/.config/tmux/tmux.conf" ]; then
    note uninst-ignored "nothing was unstowed"
else
    bad  uninst-ignored "unstowed with nobody asked"
fi

# A tool's theme is a name --uninstall takes. The bare form already unstowed
# tmux; --uninstall=tmux was refused as an unknown config.
RUN_ARGS="--uninstall=git,tmux" rerun uninst-named uninst "$WORK/k-yes"
check  uninst-named 0
nowant uninst-named 'Unknown config'     'tmux is accepted by name'
want   uninst-named 'Unstowed tmux'      'unstows the tmux theme'
if [ ! -L "$h/.gitconfig" ] && cmp -s "$WORK/seed/gitconfig" "$h/.gitconfig"; then
    note uninst-named "the user's own ~/.gitconfig is back from .bak, byte for byte"
else
    bad  uninst-named "~/.gitconfig was not restored from its .bak"
fi
if [ ! -e "$h/.config/tmux" ]; then
    note uninst-named "the emptied ~/.config/tmux is gone"
else
    bad  uninst-named "~/.config/tmux still there after unstowing its only file"
fi

# A box provisioned with --gui has no display of its own when it is next
# reached (a tty, ssh). --uninstall walked the headless-filtered config list, so
# kitty stayed stowed, unlisted and unmentioned, and its .bak never came back.
# The file is shaped like Omarchy's shipped kitty.conf (v4.0.4): a theme
# include under ~/.local/state/omarchy and a font line, which an Omarchy user
# would be handing back.
build_root "$WORK/run/uninst-gui" ubuntu
h="$WORK/run/uninst-gui/home"
mkdir -p "$h/.config/kitty"
printf 'include ~/.local/state/omarchy/current/theme/kitty.conf\nfont_family JetBrainsMono Nerd Font\n' \
    > "$h/.config/kitty/kitty.conf"
cp "$h/.config/kitty/kitty.conf" "$WORK/seed/omarchy-kitty"
RUN_ARGS="--gui --configs=kitty --backup-mode=backup" install_pass \
    "$WORK/run/uninst-gui" "$WORK/run/uninst-gui" "$WORK/k-sel"
check uninst-gui 0
RUN_ARGS="--uninstall" rerun uninst-gui2 uninst-gui "$WORK/k-yes"
check  uninst-gui2 0
want   uninst-gui2 'unstow ~/\.config/kitty' 'lists kitty although no display is attached'
if [ ! -L "$h/.config/kitty/kitty.conf" ] && cmp -s "$WORK/seed/omarchy-kitty" "$h/.config/kitty/kitty.conf"; then
    note uninst-gui2 "the user's own kitty config is back from .bak, byte for byte"
else
    bad  uninst-gui2 "kitty was left stowed, or not restored from its .bak"
fi

# ── An app's own files inside a config dir that is ours ─────────────────────
# micro -plugin install (the installer's own step) puts plug/ beside our links.
# That made the directory read as "yours", so every re-run moved it to .bak and
# rotated a real backup away. A real file where the package has one still is
# in the way.
echo "── runtime files in our config dir ─────────────────────"
run     micro-rt arch "$WORK/k-sel" DOTFILES_CONFIGS="micro"
check   micro-rt 0
mrt="$WORK/run/micro-rt/home/.config/micro"
mkdir -p "$mrt/plug/filemanager" "$mrt/buffers"
printf 'x\n' > "$mrt/plug/filemanager/filemanager.lua"
printf '{}\n' > "$mrt/buffers/history"
rerun   micro-rt2 micro-rt "$WORK/k-sel" DOTFILES_CONFIGS="micro"
check   micro-rt2 0
nowant  micro-rt2 'yours, in the way: ~/\.config/micro' 'plug/ and buffers/ do not make the directory the user'"'"'s'
[ ! -e "$mrt.bak" ] && [ -f "$mrt/plug/filemanager/filemanager.lua" ] \
    && note micro-rt2 "no micro.bak, and the plugin is still in place" \
    || bad  micro-rt2 "the directory was moved to .bak over the app's own files"
rm -f "$mrt/settings.json"; printf '{"colorscheme":"mine"}\n' > "$mrt/settings.json"
rerun   micro-rt3 micro-rt "$WORK/k-sel" DOTFILES_CONFIGS="micro"
check   micro-rt3 0
want    micro-rt3 'yours, in the way: ~/\.config/micro' 'a real settings.json where ours belongs is still in the way'
unset mrt

# ── Omarchy ──────────────────────────────────────────────────────────────────
# A fake OMARCHY_PATH tree: stand-ins shaped like Omarchy v4's files. The real
# ones are exercised by the CI omarchy job, against Omarchy's own package.
echo "── Omarchy ──────────────────────────────────────────────"
mkdir -p "$WORK/omarchy/config/kitty" "$WORK/omarchy/config/tmux"
printf 'add_newline = false\nformat = "$directory$character"\n' > "$WORK/omarchy/config/starship.toml"
printf 'include ~/.local/state/omarchy/current/theme/kitty.conf\n' > "$WORK/omarchy/config/kitty/kitty.conf"
printf 'set -g prefix C-Space\n' > "$WORK/omarchy/config/tmux/tmux.conf"
omarchy_home() {        # omarchy_home <name> <distro> [starship-text]
    build_root "$WORK/run/$1" "$2"
    local oh="$WORK/run/$1/home"
    mkdir -p "$oh/.config/kitty" "$oh/.config/tmux"
    cp "$WORK/omarchy/config/kitty/kitty.conf" "$oh/.config/kitty/kitty.conf"
    cp "$WORK/omarchy/config/tmux/tmux.conf" "$oh/.config/tmux/tmux.conf"
    if [ -n "${3:-}" ]; then printf '%s\n' "$3" > "$oh/.config/starship.toml"
    else cp "$WORK/omarchy/config/starship.toml" "$oh/.config/starship.toml"; fi
}
ONOTE="replaces Omarchy's themed copy"
OWT="Omarchy's refresh and font commands copy over"

omarchy_home om-plan omarchy
RUN_ARGS="--dry-run --gui --configs=kitty,starship --tools=tmux --backup-mode=backup" install_pass \
    "$WORK/run/om-plan" "$WORK/run/om-plan" "$WORK/k-sel" OMARCHY_PATH="$WORK/omarchy"
check  om-plan 0
want   om-plan "$ONOTE"                         'kitty and tmux are marked as replacing Omarchy copies'
if [ "$(grep -c "$ONOTE" "$WORK/run/om-plan/clean.txt")" = 2 ]; then
    note om-plan "once for each of the two"
else
    bad  om-plan "wrong number of Omarchy rows"
fi
want   om-plan "replaces Omarchy's stock starship\.toml" 'an unedited starship.toml is called Omarchy'"'"'s'
if [ "$(grep -c "$OWT" "$WORK/run/om-plan/clean.txt")" = 1 ]; then
    note om-plan "the write-through warning appears once"
else
    bad  om-plan "write-through warning missing or repeated"
fi

omarchy_home om-not arch
RUN_ARGS="--dry-run --gui --configs=kitty,starship --tools=tmux --backup-mode=backup" install_pass \
    "$WORK/run/om-not" "$WORK/run/om-not" "$WORK/k-sel"
check  om-not 0
nowant om-not "Omarchy"                         'no Omarchy wording on a machine without it'
want   om-not 'keep your existing starship\.toml' 'and an unedited starship.toml is just a user file there'

omarchy_home om-real omarchy
cp "$WORK/run/om-real/home/.config/starship.toml" "$WORK/seed/omarchy-starship"
RUN_ARGS="--configs=starship --tools=tmux --backup-mode=backup" install_pass \
    "$WORK/run/om-real" "$WORK/run/om-real" "$WORK/k-sel" OMARCHY_PATH="$WORK/omarchy"
check  om-real 0
oh="$WORK/run/om-real/home/.config"
if [ -L "$oh/starship.toml" ] && cmp -s "$WORK/seed/omarchy-starship" "$oh/starship.toml.bak"; then
    note om-real "stock starship.toml replaced, the original kept as .bak"
else
    bad  om-real "stock starship.toml was not replaced and backed up"
fi
if [ "$(grep -c "$OWT" "$WORK/run/om-real/clean.txt")" = 2 ]; then
    note om-real "the warning is in the plan once and the summary once"
else
    bad  om-real "write-through warning not exactly once in each of plan and summary"
fi

omarchy_home om-edit omarchy '# MINE, edited'
RUN_ARGS="--configs=starship --backup-mode=backup" install_pass \
    "$WORK/run/om-edit" "$WORK/run/om-edit" "$WORK/k-sel" OMARCHY_PATH="$WORK/omarchy"
check  om-edit 0
want   om-edit 'Keeping your existing .*starship\.toml' 'an edited starship.toml is kept'
nowant om-edit "$OWT" 'and nothing was stowed, so no write-through warning'
if [ ! -L "$WORK/run/om-edit/home/.config/starship.toml" ] && grep -q 'MINE, edited' "$WORK/run/om-edit/home/.config/starship.toml"; then
    note om-edit "the edited file is untouched"
else
    bad  om-edit "the edited starship.toml was replaced"
fi

# The one side config whose directory is not its key: the app is `neovim`,
# Neovim reads ~/.config/nvim. Install, plan, --backups and --uninstall all go
# through side_config_dir, and a ~/.config/neovim appearing anywhere is the
# sign one of them went round it.
run     nvim-cfg ubuntu "$WORK/k-sel" DOTFILES_APPS="neovim"
check   nvim-cfg 0
want    nvim-cfg 'stow → ~/.config/nvim/'   'the plan names the directory Neovim reads'
want    nvim-cfg 'Config stowed → ~/.config/nvim/' 'and the install says the same'
h="$WORK/run/nvim-cfg/home"
if [ -L "$h/.config/nvim/init.lua" ] \
   && [ "$(readlink -f "$h/.config/nvim/init.lua")" = "$(readlink -f "$h/dotfiles/nvim/init.lua")" ]; then
    note nvim-cfg "init.lua stowed into ~/.config/nvim from the repo's nvim/"
else
    bad  nvim-cfg "no ~/.config/nvim/init.lua symlink into the checkout"
fi
[ -e "$h/.config/neovim" ] && bad nvim-cfg "a ~/.config/neovim was created" \
                           || note nvim-cfg "and nothing at ~/.config/neovim"
RUN_ARGS="--uninstall=neovim" rerun nvim-uninst nvim-cfg "$WORK/k-yes"
check   nvim-uninst 0
want    nvim-uninst 'unstow ~/.config/nvim'  'uninstall finds it by its directory'
want    nvim-uninst 'Unstowed neovim'        'and unstows it'
[ -e "$h/.config/nvim" ] && bad nvim-uninst "the emptied .config/nvim is still there after unstowing" \
                         || note nvim-uninst "the emptied ~/.config/nvim is gone"

# The plan's ".old.bak will be discarded" warning globbed a literal ~/.config,
# so under XDG_CONFIG_HOME it never fired. It only fires on a plan whose own
# rotation drops an .old.bak: a real micro config of the user's, backed up over
# an existing micro.bak while a micro.old.bak is there too.
build_root "$WORK/run/xdg-oldbak" ubuntu
mkdir -p "$WORK/run/xdg-oldbak/home/xdg/micro.old.bak" "$WORK/run/xdg-oldbak/home/xdg/micro.bak" \
         "$WORK/run/xdg-oldbak/home/xdg/micro"
echo '{}' > "$WORK/run/xdg-oldbak/home/xdg/micro/settings.json"
RUN_ARGS="--dry-run" install_pass "$WORK/run/xdg-oldbak" "$WORK/run/xdg-oldbak" "$WORK/k-sel" \
    DOTFILES_CONFIGS="micro" XDG_CONFIG_HOME="$WORK/run/xdg-oldbak/home/xdg"
check xdg-oldbak 0
want  xdg-oldbak 'two backups are kept' 'warns about an .old.bak under XDG_CONFIG_HOME'

# And not for one this run never touches: with no micro.bak there is nothing
# to rotate, so the micro.old.bak beside it survives the run.
build_root "$WORK/run/oldbak-idle" ubuntu
mkdir -p "$WORK/run/oldbak-idle/home/xdg/micro.old.bak" "$WORK/run/oldbak-idle/home/xdg/micro"
echo '{}' > "$WORK/run/oldbak-idle/home/xdg/micro/settings.json"
RUN_ARGS="--dry-run" install_pass "$WORK/run/oldbak-idle" "$WORK/run/oldbak-idle" "$WORK/k-sel" \
    DOTFILES_CONFIGS="micro" XDG_CONFIG_HOME="$WORK/run/oldbak-idle/home/xdg"
check  oldbak-idle 0
nowant oldbak-idle 'two backups are kept' 'no warning when nothing is rotated'

echo
echo "── distro list parity ───────────────────────────────────"
# The Debian branch may only *remove* from CONFIGS. It used to re-declare the
# array as a second hand-written literal, which silently dropped every config
# added after that line was written — micro and fresh were both invisible on
# Debian/Ubuntu until someone noticed. This diffs the two menus whatever they
# hold, so the next config added is covered without editing this test: the only
# permitted difference is rofi.
RUN_ARGS="--dry-run --gui" run parity-arch   arch   "$WORK/k-sel" DOTFILES_CONFIGS="all"
RUN_ARGS="--dry-run --gui" run parity-debian ubuntu "$WORK/k-sel" DOTFILES_CONFIGS="all"

# Every config is in this plan, so it is also the cheapest place to hold the
# two ~/.config arms that carry an extra line to their name. ulauncher shares
# the common arm now — dropping its autostart row is what folding it in could
# quietly have done.
want parity-arch 'enable autostart'    'the ulauncher plan still names autostart'
want parity-arch 'launch: rofi'        'and rofi still names its launch command'

for side in arch debian; do
    # The list is comma-joined for the reader's sake — app labels have spaces
    # in them — so split on the separator, not on whitespace.
    sed -n 's/.*Configs: //p' "$WORK/run/parity-$side/clean.txt" | head -1 \
        | sed 's/, /\n/g' | sed '/^$/d' | sort -u > "$WORK/parity-$side.lst"
done
if [ ! -s "$WORK/parity-arch.lst" ] || [ ! -s "$WORK/parity-debian.lst" ]; then
    bad parity-configs "no config list in one of the transcripts"
else
    only_arch=$(comm -23 "$WORK/parity-arch.lst" "$WORK/parity-debian.lst" | xargs)
    only_deb=$( comm -13 "$WORK/parity-arch.lst" "$WORK/parity-debian.lst" | xargs)
    if [ "$only_arch" = "rofi" ]; then
        note parity-configs "Debian list is the Arch list minus rofi"
    else
        bad  parity-configs "Arch-only configs: ${only_arch:-none}, wanted rofi"
    fi
    if [ -z "$only_deb" ]; then
        note parity-configs "and holds nothing Arch does not"
    else
        bad  parity-configs "Debian-only configs: $only_deb"
    fi
fi

echo
echo "── doctor.sh mirrors install.sh (--list --porcelain) ────"
# doctor.sh no longer keeps hand-written copies of install.sh's arrays — the
# four comparisons that used to live here (doctor-configs/-tools/-curlapps/
# -altbin, diffing two hand-maintained lists) are gone along with the lists.
# There is one source now: doctor.sh runs `bash install.sh --list --porcelain`
# and parses whatever comes back. So what is worth asserting moved with it —
# not "do two copies agree" but "does the porcelain format hold together, and
# does doctor.sh actually read every record it is handed". Both scripts are
# read-only and need no terminal, so this runs them for real rather than
# through the sandbox.
inst_src="$HERE/../install.sh"
doc_src="$HERE/../doctor.sh"

porcelain_out="$WORK/list-porcelain.txt"
if bash "$inst_src" --list --porcelain </dev/null >"$porcelain_out" 2>&1; then
    note list-porcelain "install.sh --list --porcelain exits 0"
else
    bad  list-porcelain "--list --porcelain exited non-zero"
fi

# doctor.sh's pcl() is a bare `awk -F'\t'` over this output — a row missing a
# field is silently misread, not rejected, so the field count is the contract.
bad_lines=$(awk -F'\t' 'NF != 7' "$porcelain_out" | wc -l)
[ "$bad_lines" -eq 0 ] \
    && note list-porcelain "every line has exactly 7 tab-separated fields" \
    || bad  list-porcelain "$bad_lines line(s) do not have 7 fields"
# ~ means $HOME or below it, not a prefix of it: with HOME=…/xh, a config
# home of …/xhk/.config used to print as ~k/.config, in both scripts.
xh="$WORK/xh"; mkdir -p "$xh" "${xh}k/.config"
xh_inst=$(env HOME="$xh" XDG_CONFIG_HOME="${xh}k/.config" bash "$inst_src" --list --porcelain </dev/null 2>&1 | awk -F'\t' '$2=="micro"{print $4}')
xh_doc=$(env HOME="$xh" XDG_CONFIG_HOME="${xh}k/.config" bash "$doc_src" </dev/null 2>&1 | grep -F 'wallpapers ')
if [ "$xh_inst" = "${xh}k/.config/micro/" ] && [[ "$xh_doc" == *"${xh}k/.config/wallpapers "* ]]; then
    note xdg-shown "a config home beside \$HOME is printed in full, not as ~k/…"
else
    bad  xdg-shown "config home beside \$HOME shown wrong: install.sh '$xh_inst', doctor.sh '$xh_doc'"
fi
# The sixth field is the directory, which is not always the key: the neovim
# app stows into nvim. Asserted on the record itself, since doctor.sh and every
# other reader trust it rather than re-deriving it.
if awk -F'\t' '$1=="app" && $2=="neovim" && $6=="nvim"{f=1} END{exit !f}' "$porcelain_out"; then
    note list-porcelain "neovim's config directory is nvim, not its menu key"
else
    bad  list-porcelain "neovim's record does not name nvim as its config directory"
fi

# One of each record type, or a whole section went missing silently — an empty
# CONFIGS/DEPS_LIST/APPS_LIST loop and a typo'd section literal both exit 0
# and print nothing, indistinguishable from "this machine genuinely has none".
for kind in config tool app; do
    if awk -F'\t' -v k="$kind" '$1==k{f=1} END{exit !f}' "$porcelain_out"; then
        note list-porcelain "at least one '$kind' record"
    else
        bad  list-porcelain "no '$kind' record at all"
    fi
done
if awk -F'\t' '$1=="var" && $2=="CURL_APP_PATH"{f=1} END{exit !f}' "$porcelain_out"; then
    note list-porcelain "the var CURL_APP_PATH record is present"
else
    bad  list-porcelain "no 'var CURL_APP_PATH' record"
fi

# --list (for a person) and --list --porcelain (for a script) are two printf
# loops over the very same CONFIGS/DEPS_LIST/APPS_LIST — they must name
# exactly the same items, or one of the two loops has drifted from the arrays.
human_out="$WORK/list-human.txt"
bash "$inst_src" --list </dev/null >"$human_out" 2>&1
# Redirected to a file, not a tty, so install.sh's own [ -t 1 ] check already
# turned USE_COLOR off — every item line is plain "  <name><padding><desc>".
mapfile -t human_names < <(sed -nE 's/^  ([^[:space:]]+)[[:space:]].*/\1/p' "$human_out" | sort -u)
mapfile -t porc_names  < <(awk -F'\t' '$1=="config"||$1=="tool"||$1=="app"{print $2}' "$porcelain_out" | sort -u)
only_human=$(comm -23 <(printf '%s\n' "${human_names[@]}") <(printf '%s\n' "${porc_names[@]}"))
only_porc=$( comm -13 <(printf '%s\n' "${human_names[@]}") <(printf '%s\n' "${porc_names[@]}"))
if [ -z "$only_human" ] && [ -z "$only_porc" ]; then
    note list-porcelain "--list and --list --porcelain name exactly the same items"
else
    bad  list-porcelain "drift — human only: ${only_human:-none}; porcelain only: ${only_porc:-none}"
fi

# doctor.sh, for real: three of its sections are built entirely from the
# porcelain records above, and each has to actually name what the records say
# — not just successfully call install.sh and print something.
doctor_out="$WORK/doctor.txt"
if bash "$doc_src" </dev/null >"$doctor_out" 2>&1; then
    note doctor-run "doctor.sh exits 0"
else
    bad  doctor-run "doctor.sh exited non-zero"
fi

# The passwd line is pasted into public bug reports: GECOS (field 5, the real name) is blanked.
[ -z "$(sed -n 's/^passwd entry *: //p' "$doctor_out" | cut -d: -f5)" ] \
    && note doctor-gecos "the passwd entry carries no GECOS field" \
    || bad  doctor-gecos "doctor.sh prints the account's GECOS (real name) field"
# Git identity: reported by file, never by value (the output is pasted into
# public bug reports), and the fix it names must not be --global.
gid_home="$WORK/gid-home"; rm -rf "$gid_home"; mkdir -p "$gid_home"
gid_out=$(env -u GIT_CONFIG_GLOBAL HOME="$gid_home" GIT_CONFIG_NOSYSTEM=1 XDG_CONFIG_HOME="$gid_home/.config" bash "$doc_src" </dev/null 2>&1 | grep -E 'git user|fix: git config')
grep -q 'user.name *: NOT SET' <<< "$gid_out" && grep -q 'user.email *: NOT SET' <<< "$gid_out" \
    && grep -q -- '--file ~/.gitconfig.local user.email' <<< "$gid_out" && grep -q 'NOT --global' <<< "$gid_out" \
    && note doctor-gitid-missing "no identity: both NOT SET, and the fix names ~/.gitconfig.local, not --global" \
    || bad  doctor-gitid-missing "missing-identity report wrong: $gid_out"
printf '[include]\n\tpath = ~/.gitconfig.local\n' > "$gid_home/.gitconfig"
printf '[user]\n\tname = Doctor Test\n\temail = secret-doctor@example.invalid\n' > "$gid_home/.gitconfig.local"
gid_out=$(env -u GIT_CONFIG_GLOBAL HOME="$gid_home" GIT_CONFIG_NOSYSTEM=1 XDG_CONFIG_HOME="$gid_home/.config" bash "$doc_src" </dev/null 2>&1 | grep -E 'git user|fix: git config')
grep -q 'user.name *: set (~/.gitconfig.local)' <<< "$gid_out" && grep -q 'user.email *: set (~/.gitconfig.local)' <<< "$gid_out" \
    && ! grep -qE 'secret-doctor|Doctor Test|fix:' <<< "$gid_out" \
    && note doctor-gitid-set "identity via ~/.gitconfig.local: set, source named, values not printed" \
    || bad  doctor-gitid-set "present-identity report wrong: $gid_out"
# python3 reads the cwd first: a json.py in the directory doctor.sh is run from
# must not execute (install.sh's statusLine merge has the same -I).
mkdir -p "$gid_home/.claude" "$gid_home/evil"
echo '{"statusLine":{"command":"x"}}' > "$gid_home/.claude/settings.json"
printf 'open("%s/pwned","w").close()\n' "$gid_home" > "$gid_home/evil/json.py"
(cd "$gid_home/evil" && env HOME="$gid_home" GIT_CONFIG_NOSYSTEM=1 bash "$doc_src" </dev/null >/dev/null 2>&1)
[ ! -e "$gid_home/pwned" ] \
    && note doctor-pyisolated "doctor.sh does not import a json.py from the current directory" \
    || bad  doctor-pyisolated "doctor.sh ran a json.py planted in the current directory"
grep -nE 'python3 +(-[^I ]*)? *(-|<<)' "$HERE/../install.sh" | grep -v -- '-I' | grep -q . \
    && bad  installsh-pyisolated "install.sh runs python3 without -I" \
    || note installsh-pyisolated "install.sh runs python3 -I"
unset gid_home gid_out

# The tools section: DEPS_LIST, read straight off the porcelain 'tool' records
# rather than re-grepped from install.sh, since that output is exactly what
# doctor.sh itself consumes to build this section.
tools_section=$(sed -n '/── tools ───/,/── curl-installed CLIs/p' "$doctor_out")
doc_missing=()
for n in $(awk -F'\t' '$1=="tool"{print $2}' "$porcelain_out"); do
    grep -qE "^  ${n}[[:space:]]" <<< "$tools_section" || doc_missing+=("$n")
done
[ "${#doc_missing[@]}" -eq 0 ] \
    && note doctor-tools "the tools section names every DEPS_LIST entry" \
    || bad  doctor-tools "missing from the tools section: ${doc_missing[*]}"

# The stowed-symlinks section. Three kinds of thing land in a directory under
# $XDG_CONFIG and doctor.sh reports all three: configs, dep tools with a theme
# (bat, btop, tmux, lazygit, eza) and apps with one (alacritty, wezterm,
# neovim). Every one is a record with a directory in its sixth field, and that
# directory — nvim, not neovim — is what the section has to name. Checking
# the key instead is how a config reported as absent would look fine here.
cfg_section=$(sed -n '/── stowed symlinks ───/,/── tools ───/p' "$doctor_out")
doc_missing=()
for n in $(awk -F'\t' '$1!="var" && $6!="-"{print $6}' "$porcelain_out"); do
    grep -qE "/${n}[[:space:]]" <<< "$cfg_section" || doc_missing+=("$n")
done
[ "${#doc_missing[@]}" -eq 0 ] \
    && note doctor-configs "the config section names every directory-backed config, tool theme and app theme" \
    || bad  doctor-configs "missing from the stowed-symlinks section: ${doc_missing[*]}"

# The curl-CLI section: every app flagged "interactive" — the ones with an
# APP_UPDATE entry and a "run it like this" line in install.sh's own summary.
curl_section=$(sed -n '/── curl-installed CLIs ───/,/── ccstatusline/p' "$doctor_out")
doc_missing=()
for n in $(awk -F'\t' '$1=="app" && $5 ~ /interactive/{print $2}' "$porcelain_out"); do
    grep -qE "^  ${n}[[:space:]]" <<< "$curl_section" || doc_missing+=("$n")
done
[ "${#doc_missing[@]}" -eq 0 ] \
    && note doctor-curlapps "the curl-CLI section names every interactive app" \
    || bad  doctor-curlapps "missing from the curl-CLI section: ${doc_missing[*]}"
unset doc_missing porcelain_out human_out doctor_out tools_section cfg_section curl_section
unset human_names porc_names only_human only_porc bad_lines

echo
echo "── release asset patterns ───────────────────────────────"
# github_latest_asset_url matches with `grep -Ei "$pattern" | head -1`, so when a
# project publishes more than one asset ending the same way the pattern has to
# separate them by name. delta is that project: it lists
# git-delta-musl_<v>_<arch>.deb BEFORE git-delta_<v>_<arch>.deb, and the musl
# build installs under the package name git-delta-musl — which made the check
# right after it report a perfectly good install as a failure. Run against the
# real asset names, so it does not depend on what this machine has installed.
inst_src="$HERE/../install.sh"
delta_pat=$(sed -n 's|.*upstream_deb git-delta dandavison/delta "\(.*\)".*|\1|p' "$inst_src")
delta_pat=${delta_pat//\$(deb_arch)/amd64}
if [ -z "$delta_pat" ]; then
    bad  delta-asset "no dandavison/delta pattern found in install.sh"
else
    picked=$(printf 'git-delta-musl_0.19.2_amd64.deb\ngit-delta_0.19.2_amd64.deb\n' \
        | grep -Ei "$delta_pat" | head -1)
    if [ "$picked" = "git-delta_0.19.2_amd64.deb" ]; then
        note delta-asset "the glibc .deb is what the pattern picks"
    else
        bad  delta-asset "pattern picks ${picked:-nothing}, not the glibc .deb"
    fi
fi
unset delta_pat picked

# Three more projects whose release pages carry a decoy for the pattern, taken
# from install.sh and run against the real asset names the same way. yazi's gnu
# .deb needs glibc 2.39, which Debian 12 lacks; atuin's server tarball shares
# the client's suffix; lazydocker ships an x86 build beside x86_64.
asset_pick() {          # asset_pick <label> <sed-extracting-the-pattern> <var> <value> <want> <asset...>
    local label=$1 expr=$2 var=$3 val=$4 want=$5 pat got; shift 5
    pat=$(sed -n "$expr" "$inst_src" | head -1)
    pat=${pat//\$\{$var\}/$val}; pat=${pat//\$($var)/$val}
    if [ -z "$pat" ]; then bad "$label" "no pattern found in install.sh"; return; fi
    got=$(printf '%s\n' "$@" | sed 's#^#https://github.com/o/r/releases/download/v1/#' \
        | grep -Ei "$pat" | head -1)
    if [ "${got##*/}" = "$want" ]; then
        note "$label" "the pattern picks $want"
    else
        bad  "$label" "pattern picks ${got##*/}, not $want"
    fi
}
asset_pick yazi-asset 's|.*install_release_deb sxyazi/yazi "\([^"]*\)".*|\1|p' a x86_64 \
    yazi-x86_64-unknown-linux-musl.deb \
    yazi-aarch64-unknown-linux-gnu.deb yazi-x86_64-unknown-linux-gnu.deb yazi-x86_64-unknown-linux-musl.deb
asset_pick atuin-asset 's|.*upstream_bin atuin atuinsh/atuin "\([^"]*\)".*|\1|p' rust_arch x86_64 \
    atuin-x86_64-unknown-linux-musl.tar.gz \
    atuin-server-x86_64-unknown-linux-musl.tar.gz atuin-server-x86_64-unknown-linux-musl.tar.gz.sha256 \
    atuin-x86_64-unknown-linux-gnu.tar.gz atuin-x86_64-unknown-linux-musl.tar.gz
asset_pick lazydocker-asset 's|.*install_release_bin jesseduffield/lazydocker "\([^"]*\)".*|\1|p' apat x86_64 \
    lazydocker_0.25.2_Linux_x86_64.tar.gz \
    checksums.txt lazydocker_0.25.2_Linux_x86.tar.gz lazydocker_0.25.2_Linux_x86_64.tar.gz
asset_pick lazydocker-x86 's|.*install_release_bin jesseduffield/lazydocker "\([^"]*\)".*|\1|p' apat x86 \
    lazydocker_0.25.2_Linux_x86.tar.gz \
    checksums.txt lazydocker_0.25.2_Linux_x86_64.tar.gz lazydocker_0.25.2_Linux_x86.tar.gz
# The tools that follow upstream's latest on Debian/Ubuntu, against their real
# release pages (2026-10): musl beside gnu, -musl .debs, appimages, checksums.
asset_pick ripgrep-asset 's|.*upstream_bin rg BurntSushi/ripgrep "\([^"]*\)".*|\1|p' rust_arch x86_64 \
    ripgrep-15.2.0-x86_64-unknown-linux-musl.tar.gz \
    ripgrep-15.2.0-aarch64-unknown-linux-gnu.tar.gz ripgrep-15.2.0-x86_64-unknown-linux-musl.tar.gz.sha256 \
    ripgrep_15.2.0-1_amd64.deb ripgrep-15.2.0-x86_64-unknown-linux-musl.tar.gz
asset_pick btop-asset 's|.*upstream_bin btop aristocratos/btop "\([^"]*\)".*|\1|p' rust_arch x86_64 \
    btop-x86_64-unknown-linux-musl.tar.gz \
    btop-aarch64-unknown-linux-musl.tar.gz btop-i686-unknown-linux-musl.tar.gz btop-x86_64-unknown-linux-musl.tar.gz
asset_pick starship-asset 's|.*upstream_bin starship starship/starship "\([^"]*\)".*|\1|p' rust_arch x86_64 \
    starship-x86_64-unknown-linux-musl.tar.gz \
    starship-x86_64-unknown-linux-gnu.tar.gz starship-x86_64-unknown-linux-musl.tar.gz.sha256 \
    starship-x86_64-unknown-linux-musl.tar.gz
asset_pick fd-asset 's|.*upstream_deb fd sharkdp/fd "\([^"]*\)".*|\1|p' deb_arch amd64 \
    fd_10.5.0_amd64.deb  fd-musl_10.5.0_amd64.deb fd_10.5.0_arm64.deb fd_10.5.0_amd64.deb
asset_pick bat-asset 's|.*upstream_deb bat sharkdp/bat "\([^"]*\)".*|\1|p' deb_arch amd64 \
    bat_0.26.1_amd64.deb  bat-musl_0.26.1_musl-linux-amd64.deb bat_0.26.1_arm64.deb bat_0.26.1_amd64.deb
asset_pick fzf-asset 's|.*upstream_deb fzf junegunn/fzf "\([^"]*\)".*|\1|p' deb_arch amd64 \
    fzf_0.74.5_amd64.deb  fzf-0.74.5-linux_amd64.tar.gz fzf_0.74.5_arm64.deb fzf_0.74.5_amd64.deb
asset_pick jq-asset 's|.*upstream_bin jq jqlang/jq "\([^"]*\)".*|\1|p' deb_arch amd64 \
    jq-linux-amd64  jq-linux64 jq-linux-arm64 sha256sum.txt jq-linux-amd64
asset_pick gh-asset 's|.*upstream_deb gh cli/cli "\([^"]*\)".*|\1|p' deb_arch amd64 \
    gh_2.102.0_linux_amd64.deb  gh_2.102.0_linux_amd64.tar.gz gh_2.102.0_linux_arm64.deb gh_2.102.0_linux_amd64.deb
unset -f asset_pick

# A stale-database retry upgrades (-Syu); a bare -Sy then -S is a partial upgrade.
if grep -nE 'pacman -Sy( |$)|-Syy? ' "$inst_src" | grep -v '^[0-9]*:[[:space:]]*#' | grep -q .; then
    bad  pacman-syu "a bare -Sy refresh is still in install.sh"
else
    note pacman-syu "no bare -Sy refresh before an install"
fi

# The Proton listing is oldest-first and its 1.0.3-2 release package carries a
# signing key that expired in 2024, so taking the first match leaves apt unable
# to verify the repo. Runs install.sh's own pipeline over the real file names.
proton_pipe=$(sed -n 's|.*deb_name=\$(\(.*\))$|\1|p' "$inst_src")
got=$(listing=$'<a href="protonvpn-stable-release_1.0.3-2_all.deb">x</a>\n<a href="protonvpn-stable-release_1.0.3_all.deb">x</a>\n<a href="protonvpn-stable-release_1.0.8_all.deb">x</a>' \
    bash -c "$proton_pipe" 2>/dev/null)
[ "$got" = "protonvpn-stable-release_1.0.8_all.deb" ] \
    && note proton-release "the newest release package is picked, not the first listed" \
    || bad  proton-release "picked '${got:-nothing}', not 1.0.8"
unset proton_pipe got

echo "── --list without a terminal ────────────────────────────"
# Every scenario above runs under script(1), so all of them have a tty and none
# of them can show this: the installer refuses to start without a terminal, and
# --list is the one mode that has nothing to read. Run here with stdin and
# stdout both off a terminal, which is what `install.sh --list | grep` is. It
# installs nothing and prompts for nothing by construction, so running the real
# script against this machine is safe.
list_out="$WORK/list-notty.txt"
if bash "$HERE/../install.sh" --list </dev/null >"$list_out" 2>&1; then
    note list-notty "exits 0 with no terminal"
else
    bad  list-notty "refused to run: $(head -1 "$list_out")"
fi
grep -q 'needs a terminal' "$list_out" \
    && bad  list-notty "hit the interactive guard" \
    || note list-notty "never reached the interactive guard"
# The three headings are the contract: one section per selection flag.
if grep -q -- '--configs=' "$list_out" && grep -q -- '--tools=' "$list_out" \
   && grep -q -- '--apps=' "$list_out"; then
    note list-notty "names the flag each section feeds"
else
    bad  list-notty "a section heading is missing"
fi
# --porcelain on its own went past --list into a full interactive install.
# Here, with no terminal, that would be the guard's refusal instead.
if bash "$HERE/../install.sh" --porcelain </dev/null 2>/dev/null \
     | awk -F'\t' '$1=="var" && $2=="CURL_APP_PATH"{f=1} END{exit !f}'; then
    note list-notty "--porcelain alone implies --list"
else
    bad  list-notty "--porcelain without --list did not list"
fi
unset list_out

echo "── curl app update map ──────────────────────────────────"
# APP_UPDATE does three jobs at once: it decides whether an installed app is
# updated in place, carries the command that does it, and is what earns an app
# the "run it like this" line. A key that is not a curl app, or one whose
# APP_BIN is missing, fails none of the scenarios above — it just quietly does
# nothing, or prints a hint with a hole where the command should be.
inst_src="$HERE/../install.sh"
mapfile -t upd_keys < <(sed -n 's/^APP_UPDATE\[\([a-z0-9-]*\)\]=.*/\1/p' "$inst_src")
apps_line=$(sed -n 's/^APPS_LIST=(\(.*\))$/\1/p' "$inst_src")
if [ "${#upd_keys[@]}" -ge 5 ] && [ -n "$apps_line" ]; then
    note upd-map "APP_UPDATE extracted (${#upd_keys[@]} apps)"
else
    bad  upd-map "extraction matched almost nothing — not looking at install.sh"
fi
upd_bad=()
for k in "${upd_keys[@]}"; do
    case " $apps_line " in *" $k "*) ;; *) upd_bad+=("$k is not in APPS_LIST") ;; esac
    grep -q "^APP_TYPE\[$k\]=\"curl\""     "$inst_src" || upd_bad+=("$k is not curl on Arch")
    grep -q "^APP_TYPE_DEB\[$k\]=\"curl\"" "$inst_src" || upd_bad+=("$k is not curl on Debian")
    grep -q "^APP_BIN\[$k\]="                "$inst_src" || upd_bad+=("$k has no APP_BIN")
done
if [ "${#upd_bad[@]}" -eq 0 ]; then
    note upd-map "every entry is a curl app with a binary to run"
else
    for _m in "${upd_bad[@]}"; do bad upd-map "$_m"; done
fi
unset upd_keys apps_line upd_bad _m

echo "── every app has a group ────────────────────────────────"
# The apps tab is grouped under APP_GROUP_ORDER's headings. An app with no
# APP_GROUP entry, or one naming a group that is not in the order, still shows
# — under a trailing "Other" — so nothing in any scenario fails; the tab just
# quietly grows a heading nobody meant to have. The group lines are evaluated
# as the bash they are, not re-parsed: names like "Chat & notes" have spaces,
# and the other half of this may be written with any quoting.
inst_src="$HERE/../install.sh"
grp_out=$(bash -c '
    eval "$(grep -E "^(declare -A APP_GROUP$|APP_GROUP_ORDER=|[[:space:]]*APP_GROUP\[)" "$1")"
    n=0
    for k in $(sed -nE "s/^[[:space:]]*APPS_LIST\+?=\((.*)\)$/\1/p" "$1"); do
        n=$((n + 1))
        g=${APP_GROUP[$k]:-}
        [ -n "$g" ] || { echo "BAD $k has no APP_GROUP"; continue; }
        ok=0; for o in "${APP_GROUP_ORDER[@]}"; do [ "$o" = "$g" ] && ok=1; done
        [ "$ok" = 1 ] || echo "BAD $k is in \"$g\", which is not in APP_GROUP_ORDER"
    done
    echo "COUNT $n ${#APP_GROUP_ORDER[@]}"' _ "$inst_src" 2>&1)
read -r _ grp_n grp_o <<< "$(grep '^COUNT' <<< "$grp_out")"
if [ "${grp_n:-0}" -ge 20 ] && [ "${grp_o:-0}" -ge 8 ]; then
    note app-groups "APPS_LIST and APP_GROUP_ORDER extracted ($grp_n apps, $grp_o groups)"
else
    bad  app-groups "extraction matched almost nothing — not looking at install.sh"
fi
if grep -q '^BAD' <<< "$grp_out"; then
    while read -r _ _m; do bad app-groups "$_m"; done < <(grep '^BAD' <<< "$grp_out")
else
    note app-groups "every app is in a known group"
fi
unset grp_out grp_n grp_o _m

echo "── apt cleanup allowlists cover what install.sh writes ──"
# apt_drop_own_dead_source only ever removes a source this installer added
# itself — APT_OWN_PPAS matches a PPA's owner prefix, APT_OWN_SOURCES a vendor
# repo's filename stem; anything else under sources.list.d is the user's and is
# left alone on purpose. So a new ensure_<tool>_deb that writes a source, or a
# new add_ppa call, is invisible to that cleanup forever unless its name/owner
# is also added to the matching allowlist — the exact way a dead PPA breaks
# apt-get update for good, except self-inflicted this time. Pure grep over
# install.sh, no sandbox needed; the regexes are pulled out of the file rather
# than retyped here, so a rename on either side is what trips this, not a copy
# that can silently agree with itself.
inst_src="$HERE/../install.sh"
own_sources=$(sed -n "s/^APT_OWN_SOURCES='\(.*\)'\$/\1/p" "$inst_src")
own_ppas=$(   sed -n "s/^APT_OWN_PPAS='\(.*\)'\$/\1/p"    "$inst_src")
if [ -n "$own_sources" ] && [ -n "$own_ppas" ]; then
    note apt-allowlist "APT_OWN_SOURCES and APT_OWN_PPAS extracted from install.sh"
else
    bad  apt-allowlist "could not read APT_OWN_SOURCES/APT_OWN_PPAS out of install.sh"
fi

# Every /etc/apt/sources.list.d/<name>.<list|sources> install.sh itself writes
# — literal paths, plus the one built through $APT_SOURCES_D (same directory,
# one level of indirection) — matched with the exact expression
# apt_drop_own_dead_source runs, not a re-implementation of it.
src_bad=()
while read -r base; do
    [ -n "$base" ] || continue
    grep -qE "^(${own_sources})\.(list|sources)$" <<< "$base" || src_bad+=("$base")
done < <(grep -oE '(/etc/apt/sources\.list\.d/|\$\{?APT_SOURCES_D\}?/)[A-Za-z0-9_.-]+\.(list|sources)' "$inst_src" \
         | sed -E 's#.*/##' | sort -u)
if [ "${#src_bad[@]}" -eq 0 ]; then
    note apt-allowlist "every sources.list.d file install.sh writes is matched by APT_OWN_SOURCES"
else
    bad  apt-allowlist "not covered by APT_OWN_SOURCES: ${src_bad[*]}"
fi

# Every PPA install.sh actually adds — the owner has to be caught by the same
# prefix match apt_drop_own_dead_source runs against the real PPA filename
# (owner-ubuntu-name-release.list).
ppa_bad=()
while read -r owner; do
    [ -n "$owner" ] || continue
    grep -qE "^(${own_ppas})" <<< "$owner" || ppa_bad+=("$owner")
done < <(grep -oE 'add_ppa ppa:[A-Za-z0-9_.-]+/' "$inst_src" | sed -E 's#add_ppa ppa:##; s#/$##' | sort -u)
if [ "${#ppa_bad[@]}" -eq 0 ]; then
    note apt-allowlist "every add_ppa owner install.sh calls is matched by APT_OWN_PPAS"
else
    bad  apt-allowlist "not covered by APT_OWN_PPAS: ${ppa_bad[*]}"
fi
unset own_sources own_ppas src_bad ppa_bad

echo "── menu column invariants ───────────────────────────────"
# tui_pad pads with printf '%-*s', which counts BYTES, and truncates with
# ${var:0:n}, which counts CHARACTERS. So one non-ASCII character in a name or
# a label shifts every column to the right of it, and a Nerd Font glyph is
# worse again — two columns wide, one character, three bytes. CLAUDE.md states
# the rule; nothing enforced it, and you found out by looking at a bent menu.
#
# Only what tui_pad actually pads is checked: the item names, which come from
# these three arrays and from APP_LABEL. Descriptions are deliberately NOT
# here — they are never handed to printf as a padded field. tui_draw truncates
# them with ${desc:0:n} and passes ${#desc} to tui_box_row, which pads with
# spaces it counts itself, so characters and columns agree and the · and →
# already in them are fine.
menu_src="$HERE/../install.sh"
# The apps tab's group headings are drawn in the list too, so they are held to
# the same rule.
menu_lines=$(grep -hE '^(CONFIGS|DEPS_LIST|APPS_LIST|APP_GROUP_ORDER)(\+?=)\(|^APP_LABEL\[' "$menu_src")
# A grep that matches nothing passes for free, so pin the floor: this is well
# under today's count and only trips if the extraction itself breaks.
if [ "$(printf '%s\n' "$menu_lines" | grep -c .)" -ge 20 ]; then
    note menu-ascii "menu strings extracted from install.sh"
else
    bad  menu-ascii "extraction matched almost nothing — the test is not looking at the menu"
fi
menu_bad=$(printf '%s\n' "$menu_lines" | LC_ALL=C grep -nP '[\x80-\xFF]' | head -3)
if [ -z "$menu_bad" ]; then
    note menu-ascii "every padded name and label is ASCII"
else
    bad  menu-ascii "non-ASCII would bend the columns: $(printf '%s' "$menu_bad" | tr '\n' ' ')"
fi

echo
echo "─────────────────────────────────────────────────────────"
echo "  $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]

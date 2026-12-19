#!/usr/bin/env bash
# Builds the stub PATH the scenarios run against. Nothing here may touch the
# real system: no stub ever executes a privileged command for real, and the
# few that wrap a real binary refuse to write outside the sandbox.
#
# Sourced by harness.sh — not run directly.
set -euo pipefail

BIN="$WORK/bin"
TPL="$WORK/tpl"
rm -rf "$BIN" "$TPL"; mkdir -p "$BIN" "$TPL"

w()  { cat > "$BIN/$1"; chmod +x "$BIN/$1"; }
# Templates are not on PATH. A package-manager stub copies one in when it
# "installs" that package, so `command -v fzf` is false until it is installed.
wt() { cat > "$TPL/$1"; chmod +x "$TPL/$1"; }

# ── sudo: a stock Debian/Ubuntu sudoers policy ───────────────────────────────
# env_reset without SETENV, so a leading VAR=value is refused outright. This is
# the failure that broke every apt install on a real VPS; keeping it here means
# a regression to `sudo VAR=value cmd` fails the suite instead of shipping.
w sudo <<'EOF'
#!/usr/bin/env bash
while [ $# -gt 0 ]; do
    case "$1" in
        -v|-n|-k|-E|-H) shift ;;
        -u) shift 2 ;;
        -*) shift ;;
        *) break ;;
    esac
done
[ $# -eq 0 ] && exit 0
for a in "$@"; do
    case "$a" in
        [A-Za-z_]*=*)
            echo "sudo: sorry, you are not allowed to set the following environment variables: ${a%%=*}" >&2
            exit 1 ;;
        *) break ;;
    esac
done
echo "sudo $*" >> "${STUB_STATE:?}/sudo.log"
case "$1" in
    chown) exit 0 ;;    # to root: nothing a sandbox user can do, and nothing to check
    mv|ln)
        # the destination, the last argument, only ever inside the sandbox
        case "${!#}" in "${STUB_ROOT:?}"/*) exec "$@" ;; *) exit 0 ;; esac ;;
    rm)
        # only ever inside the scenario sandbox
        for a in "$@"; do
            case "$a" in
                -*|rm) ;;
                "${STUB_ROOT:?}"/*) ;;
                *) exit 0 ;;
            esac
        done
        exec "$@" ;;
    kill) exec "$@" ;;
    env|apt-get|apt|apt-cache|dpkg|dpkg-query|pacman|paru|pacman-key|dnf|rpm|nix|nix-env|systemctl|\
    add-apt-repository|chsh|usermod|flatpak|update-alternatives|tee|install)
        exec "$@" ;;
    *)  # never run anything else with pretend privileges
        exit 0 ;;
esac
EOF

# ── apt-get ──────────────────────────────────────────────────────────────────
w apt-get <<'EOF'
#!/usr/bin/env bash
st="${STUB_STATE:?}"
# Finding the subcommand means skipping options — including the value of the
# ones that take a separate argument. -o is the reason this is not a one-liner:
# real code calls `apt-get -o DPkg::Lock::Timeout=600 install …`, and the value
# does not start with a dash, so a naive scan reads it as the subcommand and
# every install silently becomes a no-op that still exits 0.
sub=""
skip=0
for a in "$@"; do
    if [ "$skip" = 1 ]; then skip=0; continue; fi
    case "$a" in
        -o|--option|-c|--config-file|-t|--target-release) skip=1 ;;
        -*) ;;
        *)  sub="$a"; break ;;
    esac
done

if [ "$sub" = "install" ]; then
    # Long enough for the spinner to draw a frame or two. Every other scenario
    # finishes an install in milliseconds, which is exactly when a spinner
    # prints nothing at all and its scenario proves nothing.
    [ "${STUB_SLOW_INSTALL:-0}" = 1 ] && sleep 1
    [ "${DEBIAN_FRONTEND:-}" = "noninteractive" ] \
        || echo "STUBFAIL: apt-get install ran without DEBIAN_FRONTEND" >&2
    [ "${NEEDRESTART_SUSPEND:-}" = "1" ] \
        || echo "STUBFAIL: apt-get install ran without NEEDRESTART_SUSPEND" >&2
fi

lockpid=$(cat "$st/lockpid" 2>/dev/null || true)
if [ -n "$lockpid" ] && [ -d "/proc/$lockpid" ]; then
    echo "E: Could not get lock /var/lib/dpkg/lock. It is held by process $lockpid (unattended-upgr)" >&2
    echo "E: Unable to lock the administration directory (/var/lib/dpkg/), is another process using it?" >&2
    exit 100
fi
if [ -f "$st/dpkg-interrupted" ]; then
    echo "E: dpkg was interrupted, you must manually run 'sudo dpkg --configure -a' to correct the problem." >&2
    exit 100
fi

case "$sub" in
  update)
      dead=$(ls "${STUB_APT_SRCD:-/nonexistent}"/lazygit-team-*.sources 2>/dev/null | head -1)
      if [ -n "$dead" ]; then
          echo "E: The repository 'https://ppa.launchpadcontent.net/lazygit-team/release/ubuntu noble Release' does not have a Release file." >&2
          exit 100
      fi
      if [ "${STUB_FLAKY_DOCKER:-0}" = "1" ] && [ -e "${STUB_APT_SRCD:-/nonexistent}/docker.list" ]; then
          echo "W: Failed to fetch https://download.docker.com/linux/ubuntu/dists/noble/InRelease  Could not resolve 'download.docker.com'" >&2
          echo "E: Some index files failed to download. They have been ignored, or old ones used instead." >&2
          exit 100
      fi
      if [ "${STUB_BROKEN_REPO:-0}" = "1" ]; then
          cat >&2 <<'ERR'
Err:5 https://apt.example.com/repo stable InRelease
  403  Forbidden [IP: 10.0.0.1 443]
W: Failed to fetch https://apt.example.com/repo/dists/stable/InRelease  403  Forbidden
E: Some index files failed to download. They have been ignored, or old ones used instead.
ERR
          exit 100
      fi
      exit 0 ;;
  install)
      rc=0
      optval=0
      for a in "$@"; do
          # Same trap as the subcommand scan above: the value of -o is not
          # dash-prefixed, so without this it is read as a package name and the
          # install fails with "Unable to locate package DPkg::Lock::Timeout=600".
          if [ "$optval" = 1 ]; then optval=0; continue; fi
          case "$a" in
              -o|--option|-c|--config-file|-t|--target-release) optval=1; continue ;;
          esac
          case "$a" in -*|install) continue ;; esac
          # A downloaded vendor .deb. The path is a mktemp name, so the package
          # it holds is whatever the curl stub last fetched.
          case "$a" in *.deb)
              [ -s "$st/deb_pkg" ] || continue
              p=$(cat "$st/deb_pkg")
              grep -qxF "$p" "$st/installed" 2>/dev/null || echo "$p" >> "$st/installed"
              continue ;;
          esac
          if grep -qxF "$a" "$st/available" 2>/dev/null; then
              grep -qxF "$a" "$st/installed" 2>/dev/null || echo "$a" >> "$st/installed"
              b="$a"
              case "$a" in fd-find) b=fdfind ;; esac
              [ "$b" = fzf ] && [ "${STUB_NO_FZF:-0}" = 1 ] && continue
              if [ ! -e "$STUB_BIN/$b" ]; then
                  if [ -x "${STUB_TPL:-}/$b" ]; then cp "$STUB_TPL/$b" "$STUB_BIN/$b"
                  else printf '#!/bin/sh\necho "%s stub"\n' "$b" > "$STUB_BIN/$b"; fi
                  chmod +x "$STUB_BIN/$b"
              fi
          else
              echo "E: Unable to locate package $a" >&2
              rc=100
          fi
      done
      exit $rc ;;
  *) exit 0 ;;
esac
EOF

w dpkg-query <<'EOF'
#!/usr/bin/env bash
st="${STUB_STATE:?}"
# Two shapes are in real use: `-f='<fmt>' <pkg>` (one combined token, then a
# package name — apt_pkg_installed's single-package check) and `-f '<fmt>'`
# (format as its own token, no package after — scan_installed_pkgs' bulk
# dump). Telling them apart is exactly what real dpkg-query does: a plain
# non-option argument left over after -f/-W is the package to query; none
# means "every installed package".
pkg=""; fmt_next=0
for a in "$@"; do
    if [ "$fmt_next" = 1 ]; then fmt_next=0; continue; fi
    case "$a" in
        -f) fmt_next=1 ;;
        -f=*|--showformat=*|-W|--show) ;;
        -*) ;;
        *) pkg="$a" ;;
    esac
done
if [ -n "$pkg" ]; then
    grep -qxF "$pkg" "$st/installed" 2>/dev/null || exit 1
    echo -n installed
else
    while read -r p; do
        [ -n "$p" ] && printf '%s install ok installed\n' "$p"
    done < "$st/installed" 2>/dev/null
fi
EOF

w dpkg <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
    --print-architecture) echo "${STUB_ARCH:-amd64}" ;;
    --configure) rm -f "${STUB_STATE:?}/dpkg-interrupted"; exit 0 ;;
    -s) exit 1 ;;
    -i) exit 0 ;;
    *) exit 0 ;;
esac
EOF

# Only `policy`, and only its Candidate line, which is all ensure_eza_deb reads
# to decide whether the archive's eza is new enough. Unset means what a
# Debian 12 box says for eza: nothing to install.
w apt-cache <<'EOF'
#!/bin/sh
[ "${1:-}" = policy ] && [ -n "${STUB_APT_CANDIDATE:-}" ] && {
    printf '%s:\n  Installed: (none)\n  Candidate: %s\n' "${2:-}" "$STUB_APT_CANDIDATE"; }
exit 0
EOF
# STUB_PPA_FAILS=n: the first n calls fail, as when Launchpad times out.
w add-apt-repository <<'EOF'
#!/bin/sh
n=$(cat "$STUB_STATE/ppa-calls" 2>/dev/null || echo 0); n=$((n+1)); echo "$n" > "$STUB_STATE/ppa-calls"
[ "$n" -le "${STUB_PPA_FAILS:-0}" ] && exit 1
exit 0
EOF
# Logged, not merely swallowed: `systemctl --user enable …` runs unprivileged,
# so sudo.log — where every other service call in this suite is asserted — never
# sees it, and the user-unit branches would have been untestable.
#
# It also has to remember what it was told to start. A stub that answers 0 to
# everything makes `is-active` true for a unit nobody started, which is the one
# question the callers actually ask — and it silently turned "did we start it?"
# into "did we call systemctl at all?".
w systemctl <<'EOF'
#!/bin/sh
st="${STUB_STATE:?}"
echo "systemctl $*" >> "$st/systemctl.log"

verb=""; unit=""; now=0
for a in "$@"; do
    case "$a" in
        --now) now=1 ;;
        -*) ;;
        *)  if [ -z "$verb" ]; then verb="$a"
            elif [ -z "$unit" ]; then unit="$a"
            fi ;;
    esac
done
unit="${unit%.service}"

case "$verb" in
    start|restart)  [ -n "$unit" ] && echo "$unit" >> "$st/active" ;;
    enable)         [ "$now" = 1 ] && [ -n "$unit" ] && echo "$unit" >> "$st/active" ;;
    is-active)      grep -qxF "$unit" "$st/active" 2>/dev/null || exit 3 ;;
esac
exit 0
EOF

# Only the -x form install.sh uses, answered from a file a scenario writes.
# The stub PATH mirrors /usr/bin, so without this the *host's* process list
# decides which branch runs — and on a machine where vicinae is running, it
# does not take the branch the assertion is about.
w pgrep <<'EOF'
#!/bin/sh
st="${STUB_STATE:?}"
pat=""
for a in "$@"; do
    case "$a" in -*) ;; *) pat="$a" ;; esac
done
grep -qxF "$pat" "$st/processes" 2>/dev/null || exit 1
echo 4242
EOF
w pacman-key           <<< '#!/bin/sh
exit 0'
w fc-cache             <<< '#!/bin/sh
exit 0'
w fc-list              <<< '#!/bin/sh
exit 0'
w flatpak              <<< '#!/bin/sh
exit 0'
# Real unzip drops the archive's .ttf files into -d <dir>, and the check right
# after every font install looks for exactly that. As a flat no-op this made
# both Debian/Ubuntu font installs report failure — invisible until a scenario
# ran --gui, because a headless run skips fonts entirely and every config
# scenario in the suite was headless. Only the -d/'*.ttf' shape is honoured;
# every other call stays the no-op it was (ensure_cmd unzip/bun only probe for it).
w unzip <<'EOF'
#!/usr/bin/env bash
dir=""; want_ttf=0
while [ $# -gt 0 ]; do
    case "$1" in
        -d) dir="$2"; shift 2 ;;
        '*.ttf') want_ttf=1; shift ;;
        *) shift ;;
    esac
done
if [ -n "$dir" ] && [ "$want_ttf" -eq 1 ]; then
    mkdir -p "$dir" && : > "$dir/StubFont.ttf"
fi
exit 0
EOF
w gpg <<'EOF'
#!/usr/bin/env bash
case "$*" in
    *--show-keys*)
        f="${!#}"
        [ -s "$f" ] && echo "pub:-:::::::::::::::::"
        exit 0 ;;
    *--dearmor*) cat; exit 0 ;;
    *) cat > /dev/null; exit 0 ;;
esac
EOF
# Real enough to be worth asserting against: links a package's top-level
# entries into the target and -D removes links that point back into it. A bare
# `exit 0` meant no scenario ever produced a symlink, so nothing about stowing,
# backing up or restoring could actually be tested.
w stow <<'EOF'
#!/usr/bin/env bash
target=""; dir="."; del=0; pkgs=()
while [ $# -gt 0 ]; do
    case "$1" in
        --target)   target="$2"; shift 2 ;;
        --target=*) target="${1#*=}"; shift ;;
        --dir)      dir="$2"; shift 2 ;;
        --dir=*)    dir="${1#*=}"; shift ;;
        -D|--delete) del=1; shift ;;
        -R|--restow) del=0; shift ;;
        -*) shift ;;
        *)  pkgs+=("$1"); shift ;;
    esac
done
[ -n "$target" ] || target="$(dirname "$dir")"
rc=0
for p in "${pkgs[@]}"; do
    src="$dir/$p"
    [ -d "$src" ] || { rc=1; continue; }
    srcr="$(readlink -f "$src")"
    mkdir -p "$target"
    shopt -s nullglob dotglob
    for f in "$src"/*; do
        b="$(basename "$f")"
        t="$target/$b"
        if [ "$del" = 1 ]; then
            if [ -L "$t" ]; then
                case "$(readlink -f "$t" 2>/dev/null)" in
                    "$srcr"/*) rm -f "$t" ;;
                esac
            fi
        else
            # A real file in the way is a conflict, exactly as stow reports.
            if [ -e "$t" ] && [ ! -L "$t" ]; then rc=1; continue; fi
            rm -f "$t"
            ln -s "$f" "$t"
        fi
    done
    shopt -u nullglob dotglob
done
exit $rc
EOF
# The same stub, as the thing a package manager installs — so a scenario that
# starts with no stow (STUB_NO_STOW) gets a working one back from apt/pacman.
cp "$BIN/stow" "$TPL/stow"

# ── Arch side ────────────────────────────────────────────────────────────────
w pacman <<'EOF'
#!/usr/bin/env bash
st="${STUB_STATE:?}"
# paru and yay are copies of this file. Names listed in state/aur-only are
# visible to them and invisible to pacman — which is the whole shape of
# arch_install (official repos first, AUR helper second) and the only way the
# suite can tell the two paths apart: without it every AUR package installs
# through the repo branch and the fallback is never taken.
have() {
    grep -qxF "$1" "$st/available" 2>/dev/null || return 1
    [ "${0##*/}" = pacman ] && grep -qxF "$1" "$st/aur-only" 2>/dev/null && return 1
    return 0
}
case "${1:-}" in
  -Q)
      if [ -n "${2:-}" ]; then
          grep -qxF "$2" "$st/installed" 2>/dev/null
      else
          # Bulk dump, no package named — scan_installed_pkgs' one-time
          # snapshot reads this the way real `pacman -Q` output looks:
          # "name version" per installed package.
          while read -r p; do
              [ -n "$p" ] && echo "$p 1.0-1"
          done < "$st/installed" 2>/dev/null
      fi ;;
  # Every name it is handed, as real pacman does: an info block for each one a
  # sync repo carries (the "Name :" line is all install.sh reads), non-zero if
  # any is missing. arch_install asks about one name for the exit status;
  # scan_sync_repos asks about the whole menu at once and reads the names.
  -Si)
      shift; rc=0
      for a in "$@"; do
          if have "$a"; then printf 'Name            : %s\n' "$a"; else rc=1; fi
      done
      exit $rc ;;
  -Qq)
      shift; rc=0
      for a in "$@"; do grep -qxF "$a" "$st/installed" 2>/dev/null && echo "$a" || rc=1; done
      exit $rc ;;
  -R*)
      shift
      for a in "$@"; do
          case "$a" in -*) continue ;; esac
          echo "$a" >> "$st/removed"
          grep -vxF "$a" "$st/installed" > "$st/installed.new" 2>/dev/null
          mv "$st/installed.new" "$st/installed"
      done ;;
  -S|-Sy|-Syu|-Syyu)
      rc=0
      for a in "$@"; do
          case "$a" in -*) continue ;; esac
          if have "$a"; then
              grep -qxF "$a" "$st/installed" 2>/dev/null || echo "$a" >> "$st/installed"
              # Only paru/yay can see an aur-only name, so reaching here with
              # one is proof the helper did it and not the repo branch.
              grep -qxF "$a" "$st/aur-only" 2>/dev/null && echo "$a" >> "$st/aur-installed"
              if [ ! -e "$STUB_BIN/$a" ]; then
                  if [ -x "${STUB_TPL:-}/$a" ]; then cp "$STUB_TPL/$a" "$STUB_BIN/$a"
                  else printf '#!/bin/sh\necho "%s stub"\n' "$a" > "$STUB_BIN/$a"; fi
                  chmod +x "$STUB_BIN/$a"
              fi
              [ "$a" = fzf ] && [ "${STUB_NO_FZF:-0}" = 1 ] && rm -f "$STUB_BIN/$a"
          else
              echo "error: target not found: $a" >&2; rc=1
          fi
      done
      exit $rc ;;
  *) exit 0 ;;
esac
EOF
cp "$BIN/pacman" "$BIN/paru"
# yay takes the same flags; scenarios that want a yay-only box delete paru.
cp "$BIN/pacman" "$BIN/yay"

# ── dnf / rpm (Fedora) ───────────────────────────────────────────────────────
# Same available/installed ledger as pacman: a name in state/available can be
# installed; rpm -q and dnf install both read it.
w rpm <<'EOF'
#!/usr/bin/env bash
st="${STUB_STATE:?}"
case "${1:-}" in
  -q) grep -qxF "${2:-}" "$st/installed" 2>/dev/null ;;
  -qa)
      if [ "${2:-}" = "--qf" ]; then
          while read -r p; do [ -n "$p" ] && echo "$p"; done < "$st/installed" 2>/dev/null
      fi ;;
  *) exit 0 ;;
esac
EOF
w dnf <<'EOF'
#!/usr/bin/env bash
st="${STUB_STATE:?}"
# Skip options until the verb.
verb=""
args=()
for a in "$@"; do
    if [ -z "$verb" ]; then
        case "$a" in
            -*|--) ;;
            *) verb="$a" ;;
        esac
        continue
    fi
    case "$a" in -*) ;; *) args+=("$a") ;; esac
done
case "$verb" in
  install)
      rc=0
      for a in "${args[@]}"; do
          # A local .rpm path: treat the basename stem as the package.
          case "$a" in
              /*|*.rpm)
                  base="${a##*/}"; base="${base%%-[0-9]*}"
                  grep -qxF "$base" "$st/installed" 2>/dev/null || echo "$base" >> "$st/installed"
                  continue ;;
          esac
          if grep -qxF "$a" "$st/available" 2>/dev/null; then
              grep -qxF "$a" "$st/installed" 2>/dev/null || echo "$a" >> "$st/installed"
              if [ ! -e "$STUB_BIN/$a" ]; then
                  if [ -x "${STUB_TPL:-}/$a" ]; then cp "$STUB_TPL/$a" "$STUB_BIN/$a"
                  else printf '#!/bin/sh\necho "%s stub"\n' "$a" > "$STUB_BIN/$a"; fi
                  chmod +x "$STUB_BIN/$a"
              fi
          else
              echo "No match for argument: $a" >&2; rc=1
          fi
      done
      exit $rc ;;
  remove)
      for a in "${args[@]}"; do
          grep -vxF "$a" "$st/installed" > "$st/installed.new" 2>/dev/null
          mv "$st/installed.new" "$st/installed"
      done ;;
  check-upgrade) exit 0 ;;
  *) exit 0 ;;
esac
EOF

# ── nix / nix-env (NixOS) ────────────────────────────────────────────────────
w nix <<'EOF'
#!/usr/bin/env bash
st="${STUB_STATE:?}"
# profile list --json → empty attrs; profile install nixpkgs#foo
if [ "${1:-}" = "--extra-experimental-features" ]; then shift 2; fi
case "${1:-}" in
  profile)
      case "${2:-}" in
        list) echo '{"elements":[]}' ;;
        install)
            shift 2
            for a in "$@"; do
                attr="${a#nixpkgs#}"
                grep -qxF "$attr" "$st/available" 2>/dev/null || {
                    echo "error: attribute '$attr' missing" >&2; exit 1; }
                grep -qxF "$attr" "$st/installed" 2>/dev/null || echo "$attr" >> "$st/installed"
                if [ ! -e "$STUB_BIN/$attr" ]; then
                    if [ -x "${STUB_TPL:-}/$attr" ]; then cp "$STUB_TPL/$attr" "$STUB_BIN/$attr"
                    else printf '#!/bin/sh\necho "%s stub"\n' "$attr" > "$STUB_BIN/$attr"; fi
                    chmod +x "$STUB_BIN/$attr"
                fi
            done ;;
      esac ;;
  *) exit 0 ;;
esac
EOF
w nix-env <<'EOF'
#!/usr/bin/env bash
st="${STUB_STATE:?}"
case "${1:-}" in
  -q) while read -r p; do [ -n "$p" ] && echo "$p-1.0"; done < "$st/installed" 2>/dev/null ;;
  -iA|-f) exit 0 ;;
  *) exit 0 ;;
esac
EOF

# ── curl ─────────────────────────────────────────────────────────────────────
# Connectivity probes succeed; vendor install scripts are synthesised so the
# tool they claim to install actually appears; downloads to a file produce one.
w curl <<'EOF'
#!/usr/bin/env bash
url=""; out=""; next_out=0
for a in "$@"; do
    if [ "$next_out" = 1 ]; then out="$a"; next_out=0; continue; fi
    case "$a" in
        -o|--output) next_out=1 ;;
        -*o) case "$a" in -*[!-]o) next_out=1 ;; esac ;;
        http*) url="$a" ;;
    esac
done
case "$url" in
    *deb.debian.org|*archive.ubuntu.com|*download.fedoraproject.org|*mirrors.fedoraproject.org)
        exit 0 ;;
esac
# The /latest redirect github_latest_tag reads (a -w write-out,
# printed whatever -o says), for the one repo whose
# installer is handed a version from it. STUB_OPENCODE_TAG
# makes it an OpenCode 2 tag, which upstream says it may be.
case "$url" in
    https://github.com/anomalyco/opencode/releases/latest)
        printf 'https://github.com/anomalyco/opencode/releases/tag/%s' "${STUB_OPENCODE_TAG:-v1.2.3}"; exit 0 ;;
esac
if [ -n "$out" ]; then
    # STUB_BINARY_DL=<url glob> [STUB_BINARY_DL_TIMES=n]: serve NUL-laden bytes
    # (a CDN handing back a body that is not the script) for the first n
    # downloads of a matching URL, every download when n is unset.
    if [ -n "${STUB_BINARY_DL:-}" ]; then
        case "$url" in $STUB_BINARY_DL)
            n=$(cat "${STUB_STATE:?}/bin_dl" 2>/dev/null || echo 0)
            if [ -z "${STUB_BINARY_DL_TIMES:-}" ] || [ "$n" -lt "$STUB_BINARY_DL_TIMES" ]; then
                echo $((n + 1)) > "$STUB_STATE/bin_dl"
                printf '\x1f\x8b\x08\x00\x00garbage\x00\x01\x02' > "$out"; exit 0
            fi ;;
        esac
    fi
    # Keyring/signing-key fetches need real (non-empty) bytes — apt_install_keyring
    # rejects an empty download before gpg ever sees it. .deb files and font zips
    # stay empty stand-ins; every vendor *installer script* is served for real,
    # because the applications loop runs them and an empty file is a no-op that
    # exits 0 — which is indistinguishable from a working install, and is what
    # let every one of these apps go untested.
    #
    # Each one drops its binary where the real installer puts it (which is why
    # CURL_APP_PATH exists) and appends a PATH block to ~/.zshrc unless it was
    # handed its opt-out. That write is the point: ~/.zshrc is a stow symlink
    # into the checkout, so a real installer doing it edits a tracked dotfile,
    # and a scenario asserting the rc file is clean is the only thing that can
    # prove APP_CURL_ARGS/APP_CURL_ENV/CURL_APP_PATH reached the installer.
    case "$url" in
        */gpg|*/gpgkey|*.asc|*/release-key.txt) printf -- '-----BEGIN PGP PUBLIC KEY BLOCK-----\nSTUBKEY\n-----END PGP PUBLIC KEY BLOCK-----\n' > "$out" ;;
        *.deb)
            : > "$out"
            # Vendor .deb: the -o path is a mktemp name that says nothing, but the
            # URL is the real <pkg>_<ver>_<arch>.deb. Hand the name to the apt stub,
            # which only sees the temp file. Two projects do not name theirs that
            # way (yazi-x86_64-unknown-linux-musl.deb, LocalSend-1.0-linux-x86-64.deb),
            # and for them the package is the one their control file really says.
            b=${url##*/}
            case "$url" in
                */sxyazi/yazi/*)          p=yazi ;;
                */localsend/localsend/*)  p=localsend ;;
                */fastfetch-cli/fastfetch/*) p=fastfetch ;;
                *)                        p=${b%%_*} ;;
            esac
            printf '%s\n' "$p" > "${STUB_STATE:?}/deb_pkg"
            printf '%s\n' "$url" >> "${STUB_STATE:?}/deb_urls"
            # ... and hash whatever was just written, so the .sha256 served
            # below is by construction the right one for this file. A literal
            # constant here would be the hash of an empty file, and would go
            # stale the day this branch writes anything into it.
            sha256sum "$out" | cut -d' ' -f1 > "${STUB_STATE:?}/deb_sha" ;;
        *discord.com/api/download*)
            : > "$out"
            # The real curl follows a 302 to discord-canary-<ver>.deb; here the
            # endpoint is all there is, so the package name comes from that.
            case "$url" in
                *canary*) printf 'discord-canary\n' ;;
                *)        printf 'discord\n' ;;
            esac > "${STUB_STATE:?}/deb_pkg"
            sha256sum "$out" | cut -d' ' -f1 > "${STUB_STATE:?}/deb_sha" ;;
        *bitwarden.com/download*)
            # Discord's shape: a download link that 302s to the versioned .deb,
            # so the package name comes from the endpoint, not the URL's tail.
            : > "$out"
            printf 'bitwarden\n' > "${STUB_STATE:?}/deb_pkg" ;;
        */releases/download/*.tar.gz)
            # A GitHub release tarball holding one binary, named after the repo
            # (lazygit, lazydocker, atuin), one directory down — atuin's real
            # layout, and the harder of the two for the caller to find.
            n=${url#*github.com/*/}; n=${n%%/*}
            t=$(mktemp -d -p "${STUB_STATE:?}")
            case "$n" in
                neovim)
                    # A whole tree, as upstream ships it: the binary needs its
                    # runtime files beside it.
                    d="${url##*/}"; d="${d%.tar.gz}"
                    mkdir -p "$t/$d/bin" "$t/$d/share/nvim/runtime"
                    printf '#!/bin/sh\necho "NVIM v9.9.9"\n' > "$t/$d/bin/nvim"
                    chmod +x "$t/$d/bin/nvim"
                    tar -czf "$out" -C "$t" "$d" ;;
                *)
                    [ "$n" = ripgrep ] && n=rg
                    mkdir -p "$t/$n-release"
                    printf '#!/bin/sh\necho "%s stub $*"\n' "$n" > "$t/$n-release/$n"
                    chmod +x "$t/$n-release/$n"
                    tar -czf "$out" -C "$t" "$n-release" ;;
            esac
            rm -rf "$t" ;;
        */releases/download/*/jq-linux-*)
            # jq publishes the bare binary, no archive around it.
            printf '#!/bin/sh\necho "jq stub $*"\n' > "$out" ;;
        *nousresearch.com*)
            # The one vendor installer served for real, because Hermes is the
            # one with an argument that matters: without --skip-setup it ends
            # in an interactive wizard that would stop the run dead. Refusing
            # here is what makes a dropped flag a test failure.
            cat > "$out" <<'HERMES_SH'
#!/bin/sh
case " $* " in
    *" --skip-setup "*) ;;
    *) echo "STUBFAIL: hermes installer would open its setup wizard" >&2; exit 1 ;;
esac
mkdir -p "$HOME/.local/bin"
printf '#!/bin/sh\necho hermes stub\n' > "$HOME/.local/bin/hermes"
chmod +x "$HOME/.local/bin/hermes"
HERMES_SH
            ;;
        *cli.devin.ai/*)
            # Served for real because Devin's installer is the one that ends by
            # launching an interactive login and then exits non-zero when it is
            # cancelled — the binary is on disk, the status says failure. This
            # reproduces both halves: it exits 1 after a clean install, and it
            # checks what it was handed on stdin — the wizard reads it, so a run
            # that does not redirect it would stall against the real installer.
            cat > "$out" <<'DEVIN_SH'
#!/bin/sh
mkdir -p "$HOME/.local/bin"
printf '#!/bin/sh\necho devin stub "$@"\n' > "$HOME/.local/bin/devin"
chmod +x "$HOME/.local/bin/devin"
[ "$(readlink /proc/self/fd/0 2>/dev/null)" = /dev/null ] \
    || echo "STUBFAIL: devin installer was handed the run's own stdin" >&2
echo "Error: Login canceled" >&2
exit 1
DEVIN_SH
            ;;
        *antigravity*)
            # Served for real too, because the name is the whole point: this
            # installer writes `agy`, nothing resembling the app key, so a run
            # that never produces the binary is exactly what a missing APP_BIN
            # entry looks like from the outside.
            cat > "$out" <<'AGY_SH'
#!/bin/sh
# --dir as the real one takes it; install.sh passes it with a throwaway HOME,
# so HOME must not decide where the binary lands. The PATH line the real
# `agy install` appends goes to $HOME/.bashrc, i.e. into that throwaway.
dir="$HOME/.local/bin"
[ "${1:-}" = --dir ] && dir="$2"
mkdir -p "$dir" "$HOME"
printf '#!/bin/sh\necho agy stub "$@"\n' > "$dir/agy"
chmod +x "$dir/agy"
printf '# Added by Antigravity CLI installer\nexport PATH="%s:$PATH"\n' "$dir" >> "$HOME/.bashrc"
AGY_SH
            ;;
        *claude.ai/install.sh)
            cat > "$out" <<'CLAUDE_SH'
#!/bin/sh
mkdir -p "$HOME/.local/bin"
printf '#!/bin/sh\necho claude stub "$@"\n' > "$HOME/.local/bin/claude"
chmod +x "$HOME/.local/bin/claude"
CLAUDE_SH
            ;;
        *chatgpt.com/codex/*)
            # No opt-out flag of its own: the only thing stopping the PATH block
            # is codex seeing ~/.local/bin already on PATH, i.e. CURL_APP_PATH.
            cat > "$out" <<'CODEX_SH'
#!/bin/sh
case ":$PATH:" in
    *":$HOME/.local/bin:"*) ;;
    *) echo '# STUB PATH BLOCK (codex)' >> "$HOME/.zshrc" ;;
esac
mkdir -p "$HOME/.local/bin"
cat > "$HOME/.local/bin/codex" <<'CODEX_BIN'
#!/bin/sh
echo "codex stub $*"
if [ "$1" = update ]; then
    case "${STUB_UPDATE_FAILS:-0}" in
        1) exit 1 ;;
        once) [ -e "$STUB_STATE/upd-failed" ] || { : > "$STUB_STATE/upd-failed"; exit 1; } ;;
    esac
fi
exit 0
CODEX_BIN
chmod +x "$HOME/.local/bin/codex"
CODEX_SH
            ;;
        *cursor.com/install)
            cat > "$out" <<'CURSOR_SH'
#!/bin/sh
case ":$PATH:" in
    *":$HOME/.local/bin:"*) ;;
    *) echo '# STUB PATH BLOCK (cursor)' >> "$HOME/.zshrc" ;;
esac
mkdir -p "$HOME/.local/bin"
printf '#!/bin/sh\necho agent stub "$@"\n' > "$HOME/.local/bin/agent"
chmod +x "$HOME/.local/bin/agent"
ln -sf agent "$HOME/.local/bin/cursor-agent"
CURSOR_SH
            ;;
        *opencode.ai/install)
            cat > "$out" <<'OPENCODE_SH'
#!/bin/sh
case " $* " in
    *" --no-modify-path "*) ;;
    *) echo '# STUB PATH BLOCK (opencode)' >> "$HOME/.zshrc" ;;
esac
echo "${VERSION:-}" > "$STUB_STATE/opencode-version"
# The real one is the OpenCode 1 installer and refuses a 2.x VERSION.
case "${VERSION:-}" in 2.*) exit 1 ;; esac
mkdir -p "$HOME/.opencode/bin"
printf '#!/bin/sh\necho opencode stub\n' > "$HOME/.opencode/bin/opencode"
chmod +x "$HOME/.opencode/bin/opencode"
OPENCODE_SH
            ;;
        *code.kimi.ai/*)
            cat > "$out" <<'KIMI_SH'
#!/bin/sh
# STUB_INSTALL_FAILS=1|once: the version lookup fails before anything is installed.
case "${STUB_INSTALL_FAILS:-0}" in
    1) exit 1 ;;
    once) [ -e "$STUB_STATE/inst-failed" ] || { : > "$STUB_STATE/inst-failed"; exit 1; } ;;
esac
[ "${KIMI_NO_MODIFY_PATH:-}" = 1 ] || echo '# STUB PATH BLOCK (kimi)' >> "$HOME/.zshrc"
mkdir -p "$HOME/.kimi-code/bin"
printf '#!/bin/sh\necho kimi stub\n' > "$HOME/.kimi-code/bin/kimi"
chmod +x "$HOME/.kimi-code/bin/kimi"
KIMI_SH
            ;;
        *dev.meta.ai/*)
            cat > "$out" <<'MUSE_SH'
#!/bin/sh
[ "${MUSE_NO_MODIFY_PATH:-}" = 1 ] || echo '# STUB PATH BLOCK (muse)' >> "$HOME/.zshrc"
mkdir -p "$HOME/.local/bin"
printf '#!/bin/sh\necho muse stub\n' > "$HOME/.local/bin/muse"
chmod +x "$HOME/.local/bin/muse"
MUSE_SH
            ;;
        *x.ai/cli/*)
            # Grok writes its PATH block to the rc file $SHELL names with no
            # guard at all — not a flag, not an "already on PATH" check — so
            # SHELL=/bin/sh is the only thing standing between it and the
            # tracked zsh/.zshrc it reaches through the stow symlink. Second
            # write, second guard: it symlinks grok and `agent` into whatever
            # PATH dir it can find unless its own bin dir is already there.
            cat > "$out" <<'GROK_SH'
#!/bin/sh
# The real installer only symlinks into a candidate that already exists and
# is writable, and a grok-only sandbox has no ~/.local/bin yet — so make one,
# or the branch this is here to catch cannot be taken at all.
mkdir -p "$HOME/.grok/bin" "$HOME/.local/bin"
printf '#!/bin/sh\necho grok stub\n' > "$HOME/.grok/bin/grok"
cp "$HOME/.grok/bin/grok" "$HOME/.grok/bin/agent"
chmod +x "$HOME/.grok/bin/grok" "$HOME/.grok/bin/agent"
case "${SHELL##*/}" in
    zsh|bash) echo '# STUB PATH BLOCK (grok)' >> "$HOME/.${SHELL##*/}rc" ;;
esac
case ":$PATH:" in
    *":$HOME/.grok/bin:"*) ;;
    *) ln -sf "$HOME/.grok/bin/grok"  "$HOME/.local/bin/grok"
       ln -sf "$HOME/.grok/bin/agent" "$HOME/.local/bin/agent" ;;
esac
GROK_SH
            ;;
        *mistral.ai/vibe/*)
            # Mistral is a wrapper, so the rc-file writer is one level down:
            # it installs uv when uv is missing, and uv's installer appends its
            # PATH line to .profile, .bashrc, .zshrc and .zshenv alike — the
            # third of those being the stow symlink into the checkout. Only
            # UV_NO_MODIFY_PATH=1 stops it, and it gets there by inheritance
            # through the wrapper's `sh "$installer"`, which is the whole thing
            # this is here to catch. Written flat rather than as two nested
            # installers, since inheritance is the only step between them.
            cat > "$out" <<'VIBE_SH'
#!/usr/bin/env bash
mkdir -p "$HOME/.local/bin"
if [ -z "${UV_NO_MODIFY_PATH:-}" ]; then
    for rc in .profile .bashrc .zshrc .zshenv; do
        echo '# STUB PATH BLOCK (uv)' >> "$HOME/$rc"
    done
fi
printf '#!/bin/sh\necho uv stub\n'   > "$HOME/.local/bin/uv"
printf '#!/bin/sh\necho vibe stub\n' > "$HOME/.local/bin/vibe"
cp "$HOME/.local/bin/vibe" "$HOME/.local/bin/vibe-acp"
chmod +x "$HOME/.local/bin/uv" "$HOME/.local/bin/vibe" "$HOME/.local/bin/vibe-acp"
VIBE_SH
            ;;
        *openrouter.ai/labs/ori/*)
            # ori has no opt-out flag: it writes its PATH block to the rc file
            # $SHELL names — and asks sudo for a /usr/local/bin symlink — unless
            # its install dir (~/.local/bin by default) is already on the PATH it
            # inherited, i.e. unless CURL_APP_PATH put it there. Same shape as
            # codex, and the only thing between it and the tracked zsh/.zshrc.
            cat > "$out" <<'ORI_SH'
#!/bin/sh
case ":$PATH:" in
    *":$HOME/.local/bin:"*) ;;
    *) echo '# STUB PATH BLOCK (ori)' >> "$HOME/.zshrc" ;;
esac
mkdir -p "$HOME/.local/bin"
printf '#!/bin/sh\necho ori stub "$@"\n' > "$HOME/.local/bin/ori"
chmod +x "$HOME/.local/bin/ori"
ORI_SH
            ;;
        *tailscale.com/install.sh)
            # The odd one out among the curl apps: it installs nothing itself,
            # it drives the distro package manager as root and then enables
            # tailscaled — so the binary lands in a system bin, not under
            # $HOME, and there is no rc file in the story at all. Modelled with
            # both halves of the real script's `set -eu`: the pacman arm does
            # not guard `systemctl enable --now`, so a host with no systemd
            # exits non-zero *after* a perfect install. That is the Devin shape
            # again, and the reason the binary is the verdict.
            cat > "$out" <<'TS_SH'
#!/bin/sh
[ "$(readlink /proc/self/fd/0 2>/dev/null)" = /dev/null ] \
    || echo "STUBFAIL: tailscale installer was handed the run's own stdin" >&2
sudo true || { echo "STUBFAIL: tailscale installer could not reach sudo" >&2; exit 1; }
printf '#!/bin/sh\necho tailscale stub "$@"\n' > "${STUB_BIN:?}/tailscale"
chmod +x "${STUB_BIN}/tailscale"
sudo systemctl enable --now tailscaled
[ "${STUB_TS_NO_SYSTEMD:-0}" = 1 ] && { echo "systemctl: no systemd" >&2; exit 1; }
echo "Installation complete! Log in to start using Tailscale by running:"
echo "sudo tailscale up"
TS_SH
            ;;
        *ollama.com/install.sh)
            # Tailscale's shape: root through sudo, the binary in a system bin,
            # a unit it creates and enables itself. The real one also refuses
            # to start without zstd — its releases are .tar.zst — so this does
            # too, which is what makes a dropped ensure_cmd zstd visible.
            cat > "$out" <<'OLLAMA_SH'
#!/bin/sh
[ "$(readlink /proc/self/fd/0 2>/dev/null)" = /dev/null ] \
    || echo "STUBFAIL: ollama installer was handed the run's own stdin" >&2
command -v zstd >/dev/null 2>&1 \
    || { echo "ERROR: This version requires zstd for extraction." >&2; exit 1; }
sudo true || { echo "STUBFAIL: ollama installer could not reach sudo" >&2; exit 1; }
printf '#!/bin/sh\necho ollama stub "$@"\n' > "${STUB_BIN:?}/ollama"
chmod +x "${STUB_BIN}/ollama"
sudo systemctl enable ollama
echo ">>> Install complete. Run \"ollama\" from the command line."
OLLAMA_SH
            ;;
        *astral.sh/uv/install.sh)
            # The installer mistral-cli reaches by inheritance, asked for
            # directly: without UV_NO_MODIFY_PATH=1 it appends its PATH line to
            # every rc file it can find, ~/.zshrc — the stow symlink — included.
            cat > "$out" <<'UV_SH'
#!/bin/sh
if [ -z "${UV_NO_MODIFY_PATH:-}" ]; then
    for rc in .profile .bashrc .zshrc .zshenv; do
        echo '# STUB PATH BLOCK (uv)' >> "$HOME/$rc"
    done
fi
mkdir -p "$HOME/.local/bin"
printf '#!/bin/sh\necho uv stub "$@"\n' > "$HOME/.local/bin/uv"
chmod +x "$HOME/.local/bin/uv"
UV_SH
            ;;
        *zed.dev/install.sh)
            # Unpacks into ~/.local/zed.app and links ~/.local/bin/zed; it only
            # prints the PATH line it would like, which is the part worth
            # asserting stays true.
            cat > "$out" <<'ZED_SH'
#!/bin/sh
mkdir -p "$HOME/.local/zed.app/bin" "$HOME/.local/bin"
printf '#!/bin/sh\necho zed stub "$@"\n' > "$HOME/.local/zed.app/bin/zed"
chmod +x "$HOME/.local/zed.app/bin/zed"
ln -sf "$HOME/.local/zed.app/bin/zed" "$HOME/.local/bin/zed"
ZED_SH
            ;;
        *dl-cli.pstmn.io/*)
            # Asks on /dev/tty about coding agents unless told to skip it, and
            # the real one then waits there forever.
            cat > "$out" <<'POSTMAN_SH'
#!/bin/sh
case ",${POSTMAN_CLI_SKIP:-}," in
    *,agent-discovery-hints,*) ;;
    *) echo "STUBFAIL: Postman's installer would ask about coding agents" >&2 ;;
esac
[ "${POSTMAN_CLI_NO_MODIFY_PATH:-}" = 1 ] || echo '# STUB PATH BLOCK (postman)' >> "$HOME/.zshrc"
mkdir -p "$HOME/.local/bin"
printf '#!/bin/sh\necho postman stub "$@"\n' > "$HOME/.local/bin/postman"
chmod +x "$HOME/.local/bin/postman"
POSTMAN_SH
            ;;
        *dl.wisprflow.com/*)
            # Two things the real one does that a run must prevent: it opens the
            # app unless told --no-start, and on Omarchy it asks on /dev/tty,
            # which </dev/null does not reach.
            cat > "$out" <<'WISPR_SH'
#!/usr/bin/env bash
case " $* " in *" --no-start "*) ;; *) echo "STUBFAIL: Wispr Flow's installer would open the app" >&2 ;; esac
if command -v omarchy-dictation-use >/dev/null 2>&1 && { : < /dev/tty; } 2>/dev/null; then
    echo "STUBFAIL: Wispr Flow's installer could ask on the terminal" >&2
fi
mkdir -p "$HOME/.local/share/wispr-flow" "$HOME/.local/bin"
printf '#!/bin/sh\necho wispr-flow stub "$@"\n' > "$HOME/.local/share/wispr-flow/WisprFlow.AppImage"
chmod +x "$HOME/.local/share/wispr-flow/WisprFlow.AppImage"
ln -sfn "$HOME/.local/share/wispr-flow/WisprFlow.AppImage" "$HOME/.local/bin/wispr-flow"
WISPR_SH
            ;;
        *bun.com/install)
            # Three contracts in one installer: it unpacks a zip, so ensure_cmd unzip
            # has to have run; its PATH block is guarded by ~/.bun/bin being on
            # PATH (CURL_APP_PATH); and `bun completions` writes to the rc file of
            # whatever $SHELL names, which is what SHELL=/bin/sh is for — a shell
            # it has no completions to write.
            cat > "$out" <<'BUN_SH'
#!/bin/sh
command -v unzip >/dev/null 2>&1 \
    || { echo "STUBFAIL: bun installer ran without unzip" >&2; exit 1; }
case ":$PATH:" in
    *":$HOME/.bun/bin:"*) ;;
    *) echo '# STUB PATH BLOCK (bun)' >> "$HOME/.zshrc" ;;
esac
case "${SHELL##*/}" in
    zsh|bash) echo '# STUB COMPLETIONS (bun)' >> "$HOME/.${SHELL##*/}rc" ;;
esac
mkdir -p "$HOME/.bun/bin"
printf '#!/bin/sh\necho bun stub\n' > "$HOME/.bun/bin/bun"
chmod +x "$HOME/.bun/bin/bun"
BUN_SH
            ;;
        *) : > "$out" ;;
    esac
    exit 0
fi
# The per-asset checksum install_release_deb looks for, served only for
# sinelaw/fresh — that is the split upstream really has, and fastfetch,
# Ulauncher and pay-respects publishing none is what keeps the "no checksum, go
# ahead and install" path under test in every other Debian scenario. Their
# .sha256 falls through to the 404 at the bottom of this file, like a real one.
# STUB_BAD_SHA serves a well-formed hash of something else, which is what a
# tampered or truncated .deb looks like from here.
case "$url" in
    *sinelaw/fresh/*.deb.sha256)
        if [ "${STUB_BAD_SHA:-0}" = 1 ]; then
            h=0000000000000000000000000000000000000000000000000000000000000000
        else
            h=$(cat "${STUB_STATE:?}/deb_sha" 2>/dev/null)
        fi
        b=${url##*/}
        printf '%s  %s\n' "$h" "${b%.sha256}"
        exit 0 ;;
esac
# github_latest_asset_url's first probe. One asset, named the way a release
# actually names one, so the caller's arch/extension pattern has to match.
case "$url" in
    *api.github.com/repos/*/releases/latest)
        repo=${url#*api.github.com/repos/}; repo=${repo%/releases/latest}
        case "$repo" in
            sinelaw/fresh)    pkg=fresh-editor ;;
            cli/cli)          pkg=gh ;;
            dandavison/delta) pkg=git-delta ;;
            *)             pkg=${repo#*/} ;;
        esac
        # Projects that do not name assets <pkg>_<ver>_<arch>.deb, served
        # the way their real release pages list them, decoys first: yazi's gnu
        # .deb needs a newer glibc than Debian 12 has, atuin's server shares
        # the client's suffix, and lazydocker ships an x86 beside its x86_64.
        dl="https://github.com/$repo/releases/download/v1.0"
        case "$repo" in
            sxyazi/yazi)
                printf '"browser_download_url": "%s/%s"\n' \
                    "$dl" yazi-x86_64-unknown-linux-gnu.deb "$dl" yazi-x86_64-unknown-linux-musl.deb \
                    "$dl" yazi-aarch64-unknown-linux-musl.deb
                exit 0 ;;
            localsend/localsend)
                printf '"browser_download_url": "%s/%s"\n' \
                    "$dl" LocalSend-1.0-linux-arm-64.deb "$dl" LocalSend-1.0-linux-x86-64.deb
                exit 0 ;;
            atuinsh/atuin)
                printf '"browser_download_url": "%s/%s"\n' \
                    "$dl" atuin-server-x86_64-unknown-linux-musl.tar.gz \
                    "$dl" atuin-x86_64-unknown-linux-gnu.tar.gz \
                    "$dl" atuin-x86_64-unknown-linux-musl.tar.gz \
                    "$dl" atuin-aarch64-unknown-linux-musl.tar.gz
                exit 0 ;;
            starship/starship|aristocratos/btop)
                for a in aarch64 x86_64; do
                    printf '"browser_download_url": "%s/%s-%s-unknown-linux-musl.tar.gz"\n' "$dl" "${repo#*/}" "$a"
                done
                exit 0 ;;
            BurntSushi/ripgrep)
                for a in aarch64 x86_64; do
                    printf '"browser_download_url": "%s/ripgrep-1.0-%s-unknown-linux-musl.tar.gz"\n' "$dl" "$a"
                done
                exit 0 ;;
            micro-editor/micro)
                printf '"browser_download_url": "%s/%s"\n' "$dl" micro-1.0-linux-arm64.tar.gz "$dl" micro-1.0-linux64-static.tar.gz
                exit 0 ;;
            neovim/neovim)
                printf '"browser_download_url": "%s/%s"\n' "$dl" nvim-linux-arm64.tar.gz "$dl" nvim-linux-x86_64.tar.gz
                exit 0 ;;
            jqlang/jq)
                printf '"browser_download_url": "%s/%s"\n' "$dl" jq-linux-arm64 "$dl" jq-linux-amd64 "$dl" sha256sum.txt
                exit 0 ;;
            fastfetch-cli/fastfetch)
                printf '"browser_download_url": "%s/%s"\n' "$dl" fastfetch-linux-aarch64.deb "$dl" fastfetch-linux-amd64.deb
                exit 0 ;;
            jesseduffield/lazygit|jesseduffield/lazydocker)
                printf '"browser_download_url": "%s/%s"\n' "$dl" checksums.txt
                for a in arm64 x86 x86_64; do
                    printf '"browser_download_url": "%s/%s_1.0_Linux_%s.tar.gz"\n' "$dl" "${repo#*/}" "$a"
                done
                exit 0 ;;
        esac
        # delta really does publish two assets whose names both end in
        # _<arch>.deb, with the musl one listed first — which is what makes
        # "first match wins" pick the wrong package. Served in that order.
        [ "$repo" = dandavison/delta ] && \
            printf '"browser_download_url": "https://github.com/%s/releases/download/v1.0/git-delta-musl_1.0_%s.deb"\n' \
                "$repo" "${STUB_ARCH:-amd64}"
        printf '"browser_download_url": "https://github.com/%s/releases/download/v1.0/%s_1.0_%s.deb"\n' \
            "$repo" "$pkg" "${STUB_ARCH:-amd64}"
        exit 0 ;;
esac
# kitty's own installer: unpacks ~/.local/kitty.app, with the two .desktop files
# the documented desktop integration copies and rewrites.
case "$url" in
    *sw.kovidgoyal.net/kitty/installer.sh)
        cat <<'KITTY'
#!/bin/sh
a="$HOME/.local/kitty.app"
mkdir -p "$a/bin" "$a/share/applications"
for t in kitty kitten; do printf '#!/bin/sh\necho kitty stub\n' > "$a/bin/$t"; chmod +x "$a/bin/$t"; done
for d in kitty kitty-open; do printf 'TryExec=kitty\nIcon=kitty\nExec=kitty %%U\n' > "$a/share/applications/$d.desktop"; done
KITTY
        exit 0 ;;
esac
case "$url" in
    *starship.rs/install.sh) tool=starship ;;
    *opencode.ai/install)    tool=opencode ;;
    *code.kimi.ai*)          tool=kimi ;;
    *antigravity*)           tool=agy ;;
    *)                       tool="" ;;
esac
if [ -n "$tool" ]; then
    printf '#!/bin/sh\nmkdir -p "$HOME/.local/bin"\nprintf "#!/bin/sh\\necho %s stub\\n" > "$HOME/.local/bin/%s"\nchmod +x "$HOME/.local/bin/%s"\n' "$tool" "$tool" "$tool"
    exit 0
fi
exit 1
EOF

# ── shell / account plumbing ─────────────────────────────────────────────────
w chsh <<'EOF'
#!/usr/bin/env bash
sh=""
while [ $# -gt 0 ]; do
    case "$1" in -s) sh="$2"; shift 2 ;; *) shift ;; esac
done
[ -n "$sh" ] || { echo "chsh: no shell given" >&2; exit 1; }
echo "$sh" > "${STUB_STATE:?}/login_shell"
EOF
w usermod <<'EOF'
#!/usr/bin/env bash
while [ $# -gt 0 ]; do
    case "$1" in -s) echo "$2" > "${STUB_STATE:?}/login_shell"; shift 2 ;; *) shift ;; esac
done
EOF
w getent <<'EOF'
#!/usr/bin/env bash
[ "${1:-}" = passwd ] || exit 1
sh=$(cat "${STUB_STATE:?}/login_shell" 2>/dev/null || echo /bin/bash)
echo "${2:-$USER}:x:1000:1000::${HOME}:${sh}"
EOF

# ── id: lets a scenario pretend to be a root login ───────────────────────────
w id <<'EOF'
#!/usr/bin/env bash
if [ "${STUB_FAKE_ROOT:-0}" = 1 ]; then
    case "${1:-}" in
        -u)  echo 0 ;;
        -un) echo root ;;
        *)   echo "uid=0(root) gid=0(root) groups=0(root)" ;;
    esac
    exit 0
fi
exec /usr/bin/id "$@"
EOF

# The root path replaces sudo with env, bypassing the sudo stub entirely, so
# these have to refuse system paths on their own.
for c in tee mkdir chmod install; do
    real="$(command -v "$c")"
    cat > "$BIN/$c" <<EOF
#!/usr/bin/env bash
for a in "\$@"; do
    case "\$a" in /etc/*|/usr/*|/var/*|/opt/*) cat > /dev/null 2>/dev/null; exit 0 ;; esac
done
exec "$real" "\$@"
EOF
    chmod +x "$BIN/$c"
done

# ── templates ────────────────────────────────────────────────────────────────
# fzf picks whatever the scenario asked for, per invocation (configs, deps, apps)
wt fzf <<'EOF'
#!/usr/bin/env bash
st="${STUB_STATE:?}"
n=$(( $(cat "$st/fzf_calls" 2>/dev/null || echo 0) + 1 ))
echo "$n" > "$st/fzf_calls"
var="STUB_FZF_PICK$n"
pick="${!var:-}"
while IFS= read -r line; do
    key="${line%%[[:space:]]*}"
    for p in $pick; do
        [ "$key" = "$p" ] && { printf '%s\n' "$line"; break; }
    done
done
EOF
# git "installed" by a package manager has to be the real thing: the bootstrap
# clones with it moments later.
wt git <<'EOF'
#!/bin/sh
exec /usr/bin/git "$@"
EOF

# ── GRUB, for grub/grub-theme.sh ─────────────────────────────────────────────
# Templates, not on PATH: a scenario with a fake GRUB (STUB_GRUB, see
# grub_fixture in harness.sh) copies in the one its distro ships. Like the real
# grub-mkconfig, the stub sources /etc/default/grub (and, where the real one
# does, grub.d/*.cfg after it), runs every executable /etc/grub.d script
# between "### BEGIN/END" lines, and writes a theme only when gfxterm is an
# output terminal and GRUB_THEME names a file, saying "Found theme:" on stderr.
# STUB_GRUB_MKCONFIG_FAIL makes it fail the way a syntax error would.
wt grub-mkconfig <<'EOF'
#!/bin/sh
if [ "${1:-}" = --version ]; then echo "grub-mkconfig (GRUB) ${STUB_GRUB_VERSION:-2.14}"; exit 0; fi
echo "$*" >> "${STUB_STATE:?}/grub-mkconfig.log"
if [ -n "${STUB_GRUB_MKCONFIG_FAIL:-}" ]; then
    echo "/etc/default/grub: 3: Syntax error: end of file unexpected" >&2
    exit 1
fi
ETC="${DOTFILES_GRUB_ETC:?}" GRUBD="${DOTFILES_GRUB_D:?}"
GRUB_THEME="" GRUB_TERMINAL="" GRUB_TERMINAL_OUTPUT="" GRUB_TIMEOUT_STYLE="" GRUB_TIMEOUT=""
set -a
. "$ETC" 2>/dev/null
for dropin in "$ETC.d"/*.cfg; do              # DROPINS: like ${sysconfdir}/default/grub.d/*.cfg
    [ -e "$dropin" ] && . "$dropin" 2>/dev/null  # DROPINS
done                                          # DROPINS
set +a
[ -n "$GRUB_TERMINAL" ] && GRUB_TERMINAL_OUTPUT="$GRUB_TERMINAL"
out="" prev=""
for a in "$@"; do [ "$prev" = -o ] && out="$a"; prev="$a"; done
echo "Generating grub configuration file ..." >&2
{
    printf '#\n# DO NOT EDIT THIS FILE\n#\n# It is automatically generated by grub-mkconfig using templates\n# from %s and settings from %s\n#\n\n' "$GRUBD" "$ETC"
    echo "### BEGIN $GRUBD/00_header ###"
    case " ${GRUB_TERMINAL_OUTPUT:-gfxterm} " in
        *" gfxterm "*)
            if [ -n "$GRUB_THEME" ] && [ -f "$GRUB_THEME" ]; then
                echo "Found theme: $GRUB_THEME" >&2
                for f in "$(dirname "$GRUB_THEME")"/*.pf2; do
                    [ -f "$f" ] && echo "loadfont (\$root)$f"
                done
                echo "set theme=(\$root)$GRUB_THEME"
            fi ;;
    esac
    echo "set timeout_style=${GRUB_TIMEOUT_STYLE:-menu}"
    echo "set timeout=${GRUB_TIMEOUT}"
    echo "### END $GRUBD/00_header ###"
    for s in "$GRUBD"/[0-9]*; do
        [ -f "$s" ] && [ -x "$s" ] || continue
        printf '\n### BEGIN %s ###\n' "$s"
        "$s"
        echo "### END $s ###"
    done
} > "$out.new" || exit 1
cat "$out.new" > "$out"
rm -f "$out.new"
echo "done" >&2
EOF
# Fedora's grub2 2.12 reads /etc/default/grub alone.
sed -e 's/grub-mkconfig (GRUB)/grub2-mkconfig (GRUB)/' -e '/# DROPINS/d' \
    "$TPL/grub-mkconfig" > "$TPL/grub2-mkconfig"
chmod +x "$TPL/grub2-mkconfig"
# grubenv as name=value lines; the real one pads to 1024 bytes, nothing here reads that.
wt grub2-editenv <<'EOF'
#!/bin/sh
f="$1"; shift
echo "$f $*" >> "${STUB_STATE:?}/grub-editenv.log"
case "$1" in
    list)  grep -v '^#' "$f" ;;
    unset) grep -v "^$2=" "$f" > "$f.tmp"; cat "$f.tmp" > "$f"; rm -f "$f.tmp" ;;
    set)   grep -v "^${2%%=*}=" "$f" > "$f.tmp"; echo "$2" >> "$f.tmp"; cat "$f.tmp" > "$f"; rm -f "$f.tmp" ;;
esac
EOF


# ── a system bin mirror without fzf, stow, the AUR helpers, unzip or tailscale
# so "fzf is not installed yet" is actually true inside a scenario — and so a
# host that happens to have stow, paru, yay or unzip cannot leak one into a
# sandbox that is meant to be without it (the stub PATH provides its own).
# tailscale is here for the same reason and one more: it is the only curl app
# whose installer puts the binary in a *system* bin, so an author who has it on
# the machine would see "already installed" and never run the install path at
# all — passing here and testing something else on CI. ollama is the second
# such curl app. eza, lazydocker and atuin are PKG_BIN entries, which a host
# binary satisfies the same way: with any of them installed, ensure_eza_deb's
# version check and the release-tarball path were skipped on this laptop and
# run on CI.
SYS="$WORK/sysbin"
rm -rf "$SYS"; mkdir -p "$SYS"
# Every binary install.sh's PKG_BIN / APP_BIN maps probe for is left out, read
# from install.sh itself so a new entry cannot be forgotten here: a host copy
# would otherwise answer "already installed" and skip the path under test.
# GRUB's tools: a host that has GRUB would otherwise offer
# the theme row in every scenario, and os-prober and grub-editenv would make
# its plan depend on the host. The scenarios that want them copy in the stubs.
HIDE=" fzf stow paru yay unzip tailscale ollama grub-mkconfig grub2-mkconfig grub-editenv grub2-editenv os-prober $(sed -nE 's/^(PKG_BIN|APP_BIN)\[[^]]*\]="([^"]+)".*/\2/p' "$HERE/../install.sh" | tr '\n' ' ') "
for f in /usr/bin/*; do
    b="${f##*/}"
    case "$HIDE" in *" $b "*) continue ;; esac
    ln -sf "$f" "$SYS/$b"
done

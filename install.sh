#!/usr/bin/env bash
#
# install.sh — install or update dbtool on this machine.
#
# Safe to re-run: the script, the example configs and the systemd units are
# refreshed, while an existing dbtool.yml / dbtool.env is never touched.
#
#   sudo ./install.sh                 # install or update
#   sudo ./install.sh --systemd       # ...and install + enable the nightly timer
#   PREFIX=/opt/dbtool BIN=/usr/local/bin/dbtool CONF=/etc/dbtool ./install.sh
#
set -Eeuo pipefail

PREFIX="${PREFIX:-/opt/dbtool}"
BIN="${BIN:-/usr/local/bin/dbtool}"
CONF="${CONF:-/etc/dbtool}"
SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WITH_SYSTEMD=false
WITH_MCP=false
while (( $# )); do
    case "$1" in
        --systemd) WITH_SYSTEMD=true ;;
        --mcp)     WITH_MCP=true ;;
        -h|--help) sed -n '2,16p' "$0"; exit 0 ;;
        *) echo "unknown option: $1 (see -h)" >&2; exit 2 ;;
    esac
    shift
done

say() { printf '\033[36m==>\033[0m %s\n' "$*"; }
die() { printf '\033[31mERROR\033[0m %s\n' "$*" >&2; exit 1; }

[[ -f "$SRC/dbtool.sh" ]] || die "run this from a dbtool checkout (no dbtool.sh next to install.sh)"
[[ -f "$SRC/mcp_server.py" ]] || die "mcp_server.py is missing next to install.sh — refusing an incomplete install"
bash -n "$SRC/dbtool.sh" || die "dbtool.sh does not parse — refusing to install it"

OLD=""
[[ -x "$PREFIX/dbtool.sh" ]] && OLD="$("$PREFIX/dbtool.sh" --version 2>/dev/null || true)"
NEW="$(sed -n 's/^readonly DBTOOL_VERSION="\([^"]*\)".*/\1/p' "$SRC/dbtool.sh" | head -1)"

install -d -m 0755 "$PREFIX" "$CONF"
install -m 0755 "$SRC/dbtool.sh" "$PREFIX/dbtool.sh"
install -m 0644 "$SRC/mcp_server.py" "$PREFIX/mcp_server.py"     # `dbtool mcp` serves it; self-update refreshes it
ln -sfn "$PREFIX/dbtool.sh" "$BIN"

# templates are always refreshed; real config and secrets never are
install -m 0644 "$SRC/dbtool.example.yml"  "$CONF/dbtool.example.yml"
install -m 0644 "$SRC/dbtool.example.json" "$CONF/dbtool.example.json"
install -m 0600 "$SRC/dbtool.env.example"  "$CONF/dbtool.env.example"

FRESH=false
if [[ ! -f "$CONF/dbtool.yml" ]]; then
    install -m 0640 "$SRC/dbtool.example.yml" "$CONF/dbtool.yml"; FRESH=true
fi
if [[ ! -f "$CONF/dbtool.env" ]]; then
    install -m 0600 "$SRC/dbtool.env.example" "$CONF/dbtool.env"; FRESH=true
fi

if $WITH_SYSTEMD; then
    install -m 0644 "$SRC/systemd/dbtool-backup.service" /etc/systemd/system/dbtool-backup.service
    install -m 0644 "$SRC/systemd/dbtool-backup.timer"   /etc/systemd/system/dbtool-backup.timer
    systemctl daemon-reload
    systemctl enable --now dbtool-backup.timer
    say "systemd timer enabled — check: systemctl list-timers dbtool-backup.timer"
    say "ReadWritePaths in the unit must match defaults.backup_dir in your config"
fi

# --mcp: the MCP unit and the account it runs as. Opt-in; nothing here changes an existing file's
# owner, group or mode. Read access for the account is granted with an ACL, which adds that one
# account and is printed below. The unit is installed but never enabled.
if $WITH_MCP; then
    [[ $EUID -eq 0 ]] || die "--mcp needs sudo: it creates the dbtool account and installs its unit"
    install -m 0644 "$SRC/systemd/dbtool-mcp.service" /etc/systemd/system/dbtool-mcp.service
    if ! id dbtool >/dev/null 2>&1; then
        useradd --system --user-group --no-create-home --shell /usr/sbin/nologin --comment "dbtool MCP" dbtool
        say "created service account dbtool (no login shell, no home directory)"
    fi
    cfg=""
    for f in "$CONF/dbtool.yml" "$CONF/dbtool.yaml" "$CONF/dbtool.json"; do
        [[ -f $f ]] && { cfg="$f"; break; }
    done
    if [[ -z $cfg ]]; then
        say "no config yet ($CONF/dbtool.yml or dbtool.json): create it, then re-run: sudo ./install.sh --mcp"
    else
        command -v setfacl >/dev/null || die "--mcp needs setfacl (package acl) to grant read access without changing owners or modes"
        setfacl -m u:dbtool:x "$CONF" || die "cannot give dbtool access to $CONF"
        say "dbtool may enter $CONF (ACL, traverse only): $(stat -c '%U:%G %a' "$CONF")"
        for f in "$cfg" "$CONF/dbtool.env"; do
            [[ -f $f ]] || continue
            setfacl -m u:dbtool:r "$f" || die "cannot give dbtool read access to $f"
            say "dbtool may READ $f (ACL added; owner, group and mode unchanged: $(stat -c '%U:%G %a' "$f"))"
        done
        # the unit reads the config the operator uses, whatever its name
        install -d -m 0755 /etc/systemd/system/dbtool-mcp.service.d
        printf '[Service]\nEnvironment=DBTOOL_CONFIG=%s\n' "$cfg" >/etc/systemd/system/dbtool-mcp.service.d/10-install.conf
    fi
    systemctl daemon-reload
    say "MCP unit installed as dbtool but NOT enabled. Still needed: mcp.enabled and the key; read access to backup_dir for dbtool (e.g. setfacl -R -m u:dbtool:rX /backup/db); then: systemctl enable --now dbtool-mcp"
fi

if [[ -n $OLD && $OLD != "$NEW" ]]; then say "updated dbtool v$OLD -> v$NEW"
elif [[ -n $OLD ]];                then say "reinstalled dbtool v$NEW"
else                                    say "installed dbtool v$NEW"; fi

if $FRESH; then
    say "edit $CONF/dbtool.yml and $CONF/dbtool.env, then run:  dbtool test --deep"
else
    say "config left untouched. Verify with:  dbtool test --deep"
fi

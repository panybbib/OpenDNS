#!/bin/sh
#
# OpenWrt AdGuard Home aDNS.txt updater.
# Downloads the generated list from panybbib/OpenDNS and installs it as
# /etc/aDNS.txt. Run "install" once to enable a weekly cron job.
#
set -eu

TARGET="/etc/aDNS.txt"
INSTALL_PATH="/usr/bin/update-adns"
CRONTAB="/etc/crontabs/root"
CRON_TAG="# adns-weekly-update"
PRIMARY_URL="https://raw.githubusercontent.com/panybbib/OpenDNS/main/AdGuardHome/aDNS.txt"
MIRROR_URL="https://cdn.jsdelivr.net/gh/panybbib/OpenDNS@main/AdGuardHome/aDNS.txt"

if [ "$#" -eq 0 ]; then
    set -- update
fi

log() {
    echo "[update-adns] $*"
    if command -v logger >/dev/null 2>&1; then
        logger -t update-adns "$*"
    fi
}

die() {
    log "ERROR: $*"
    exit 1
}

require_root() {
    [ "$(id -u)" = "0" ] || die "please run this script as root"
}

fetch_once() {
    url="$1"
    output="$2"
    rm -f "$output"

    if command -v curl >/dev/null 2>&1; then
        if ! curl -fL --connect-timeout 15 --max-time 300 --retry 2 --retry-delay 2 \
            -o "$output" "$url"; then
            rm -f "$output"
            return 1
        fi
    elif command -v wget >/dev/null 2>&1; then
        if ! wget -q -T 300 -O "$output" "$url"; then
            rm -f "$output"
            return 1
        fi
    else
        die "neither curl nor wget is installed; install wget or curl"
    fi

    [ -s "$output" ]
}

validate_file() {
    file="$1"
    [ -s "$file" ] || return 1

    # Require the two fixed local upstreams and at least 10,000 domestic DoQ
    # rules. Reject unexpected lines before replacing the live configuration.
    awk '
        NR == 1 {
            if ($0 != "127.0.0.1:6053") bad = 1
            next
        }
        NR == 2 {
            if ($0 != "[::1]:6053") bad = 1
            next
        }
        {
            if ($0 !~ /^\[\/[a-z0-9.-]+\/\]quic:\/\/dns[.]alidns[.]com$/) {
                bad = 1
            }
            rules++
        }
        END {
            if (NR < 10002 || rules < 10000 || bad) exit 1
        }
    ' "$file"
}

do_update() {
    tmp="/etc/.aDNS.txt.download.$$"
    trap 'rm -f "$tmp"' EXIT HUP INT TERM
    umask 077

    log "downloading latest aDNS.txt ..."
    if ! fetch_once "$PRIMARY_URL" "$tmp"; then
        log "primary source failed; trying jsDelivr mirror ..."
        if ! fetch_once "$MIRROR_URL" "$tmp"; then
            die "download failed from both GitHub and jsDelivr"
        fi
    fi

    if ! validate_file "$tmp"; then
        die "downloaded file failed validation; existing $TARGET was not changed"
    fi

    if [ -f "$TARGET" ] && cmp -s "$tmp" "$TARGET"; then
        log "already up to date; no replacement needed"
        rm -f "$tmp"
        trap - EXIT HUP INT TERM
        return 0
    fi

    chmod 0644 "$tmp"
    mv -f "$tmp" "$TARGET"
    trap - EXIT HUP INT TERM
    log "updated $TARGET successfully"
}

install_cron() {
    require_root

    [ -f "$0" ] || die "cannot locate the updater script: $0"
    mkdir -p /usr/bin /etc/crontabs
    cp "$0" "$INSTALL_PATH"
    chmod 0755 "$INSTALL_PATH"

    cron_tmp="$CRONTAB.tmp.$$"
    if [ -f "$CRONTAB" ]; then
        awk -v tag="$CRON_TAG" 'index($0, tag) == 0 { print }' "$CRONTAB" > "$cron_tmp"
    else
        : > "$cron_tmp"
    fi

    # Runs every Monday at 03:23, using the router's local timezone.
    printf '23 3 * * 1 %s update >/dev/null 2>&1 %s\n' "$INSTALL_PATH" "$CRON_TAG" >> "$cron_tmp"
    chmod 0600 "$cron_tmp"
    mv -f "$cron_tmp" "$CRONTAB"

    if [ -x /etc/init.d/cron ]; then
        /etc/init.d/cron enable
        /etc/init.d/cron restart
    else
        die "OpenWrt cron init script not found; enable the cron service"
    fi

    log "weekly cron job installed: every Monday at 03:23 (router local time)"
    log "updater installed at $INSTALL_PATH"

    # Keep the cron job configured even if this initial download temporarily fails.
    "$INSTALL_PATH" update
}

uninstall_cron() {
    require_root

    if [ -f "$CRONTAB" ]; then
        cron_tmp="$CRONTAB.tmp.$$"
        awk -v tag="$CRON_TAG" 'index($0, tag) == 0 { print }' "$CRONTAB" > "$cron_tmp"
        chmod 0600 "$cron_tmp"
        mv -f "$cron_tmp" "$CRONTAB"
    fi

    rm -f "$INSTALL_PATH"
    if [ -x /etc/init.d/cron ]; then
        /etc/init.d/cron restart
    fi

    # Keep /etc/aDNS.txt so AdGuard Home can continue using the existing file.
    log "weekly updater removed; $TARGET was kept"
}

show_status() {
    if [ -x "$INSTALL_PATH" ] && [ -f "$CRONTAB" ] &&
        grep -q "$CRON_TAG" "$CRONTAB"; then
        log "weekly update is installed (Monday 03:23, router local time)"
    else
        log "weekly update is not installed"
    fi
    if [ -f "$TARGET" ]; then
        log "$TARGET exists ($(wc -l < "$TARGET" | tr -d ' ') lines)"
    else
        log "$TARGET does not exist"
    fi
}

case "$1" in
    install)
        install_cron
        ;;
    update)
        require_root
        do_update
        ;;
    uninstall)
        uninstall_cron
        ;;
    status)
        show_status
        ;;
    *)
        echo "Usage: $0 {install|update|uninstall|status}" >&2
        exit 2
        ;;
esac

#!/bin/sh
#--------------------------------------------
# jc://proxy/ - host setup for the security logging (P1), Debian/Ubuntu
#--------------------------------------------
# - group "seclog" (GID 1500): read access to the logs for the seclog container
# - log directory of the proxy (access.json) and /var/log/seclog/host
# - fail2ban with the jails from fail2ban/jail.d/seclog.local (log only: banaction = dummy)
# - logrotate for the proxy logs
# - timer that exports the fail2ban status for the dashboard (seclog-f2b-status), with heartbeat
# - timer seclog-proxy-heartbeat: life signal of the proxy in access.json every 60 min
# - P2: journal export for seclog (sshd, sudo, kernel FW-WATCH, heartbeat) -> host-journal.jsonl
# - P2: FW-WATCH nftables table (log only) for connections to unexpected ports
# - P2: /var/log/seclog/apps for app security logs (one dir per app, see concept doc 07)
#
# usage: sudo ./install.sh [PROXY_DIR] [PROXY_CONTAINER]
#        defaults: /projects/prod/proxy proxy
# idempotent: run again after changing files in host/debian/
#--------------------------------------------
set -eu

PROXY_DIR="${1:-/projects/prod/proxy}"
PROXY_CONTAINER="${2:-proxy}"
SECLOG_GID=1500
HERE="$(cd "$(dirname "$0")" && pwd)"

step() { printf '\n==> %s\n' "$*"; }

[ "$(id -u)" -eq 0 ] || { echo "run as root (sudo $0)" >&2; exit 1; }
[ -d "$PROXY_DIR" ] || { echo "proxy directory not found: $PROXY_DIR" >&2; exit 1; }

step "group seclog (GID $SECLOG_GID)"
if getent group seclog >/dev/null; then
  echo "exists: $(getent group seclog)"
else
  groupadd -g "$SECLOG_GID" seclog
fi

step "log directory $PROXY_DIR/log (root:seclog, 2750)"
mkdir -p "$PROXY_DIR/log"
chgrp seclog "$PROXY_DIR/log"
chmod 2750 "$PROXY_DIR/log"
# fail2ban refuses to start a jail whose log file does not exist yet
[ -e "$PROXY_DIR/log/access.json" ] || install -m 0640 -o root -g seclog /dev/null "$PROXY_DIR/log/access.json"

step "/var/log/seclog/{host,apps} (root:seclog, 2750)"
mkdir -p /var/log/seclog/host /var/log/seclog/apps
chown root:seclog /var/log/seclog /var/log/seclog/host /var/log/seclog/apps
chmod 2750 /var/log/seclog /var/log/seclog/host /var/log/seclog/apps

step "packages: fail2ban python3-systemd nftables curl"
if ! dpkg -s fail2ban python3-systemd nftables curl >/dev/null 2>&1; then
  # a broken foreign repository (e.g. an outdated PPA) makes "apt-get update" fail - that must not
  # stop the installation; only a failed install of the packages below does
  if ! apt-get update -q; then
    echo "WARNING: apt-get update reported errors (see above) - trying to install with the available lists"
  fi
  if ! apt-get install -y -q fail2ban python3-systemd nftables curl; then
    echo "ERROR: could not install fail2ban python3-systemd nftables curl - fix the apt sources above and run again" >&2
    exit 1
  fi
else
  echo "already installed"
fi
# nftables.service loads /etc/nftables.conf, which starts with "flush ruleset" and would delete
# docker's rules - FW-WATCH is loaded by its own unit instead. Never enable nftables.service here.
if systemctl is-enabled nftables.service >/dev/null 2>&1; then
  echo "WARNING: nftables.service is enabled - check that /etc/nftables.conf does not flush docker's rules"
fi

step "fail2ban filters, jails, ignorecommand"
install -m 0644 "$HERE/fail2ban/filter.d/nginx-sec-auth.conf" /etc/fail2ban/filter.d/
install -m 0644 "$HERE/fail2ban/filter.d/nginx-sec-scan.conf" /etc/fail2ban/filter.d/
install -m 0755 "$HERE/fail2ban/is-own-wan-ip.sh" /etc/fail2ban/is-own-wan-ip.sh
jail=/etc/fail2ban/jail.d/seclog.local
new="$(mktemp)"
sed "s#/projects/prod/proxy#$PROXY_DIR#g" "$HERE/fail2ban/jail.d/seclog.local" > "$new"
if [ -e "$jail" ] && ! cmp -s "$new" "$jail"; then
  # keep local edits (e.g. the switch from dummy to DOCKER-USER)
  echo "$jail differs from the repo version - NOT overwritten, new version: $jail.repo"
  install -m 0644 "$new" "$jail.repo"
else
  install -m 0644 "$new" "$jail"
fi
rm -f "$new"
[ -e /etc/default/seclog ] || cat > /etc/default/seclog <<'CONF'
# DynDNS name resolving to the own WAN ip (used by /etc/fail2ban/is-own-wan-ip.sh)
SECLOG_WAN_HOST=nextcloud.jean-claude.de
CONF

step "logrotate /etc/logrotate.d/proxy-seclog and seclog"
install -m 0644 "$HERE/logrotate.d/seclog" /etc/logrotate.d/seclog
sed -e "s#/projects/prod/proxy#$PROXY_DIR#g" -e "s#USR1 proxy #USR1 $PROXY_CONTAINER #" \
  "$HERE/logrotate.d/proxy-seclog" > /etc/logrotate.d/proxy-seclog
chmod 0644 /etc/logrotate.d/proxy-seclog

step "fail2ban status export (timer every minute), journal export, FW-WATCH"
install -m 0755 "$HERE/sbin/seclog-f2b-status" /usr/local/sbin/seclog-f2b-status
install -d -m 0755 /etc/seclog
install -m 0644 "$HERE/nftables/seclog-fw-watch.nft" /etc/seclog/seclog-fw-watch.nft
install -m 0644 "$HERE/systemd/seclog-f2b-status.service" "$HERE/systemd/seclog-f2b-status.timer" \
  "$HERE/systemd/seclog-journal.service" "$HERE/systemd/seclog-fw-watch.service" \
  "$HERE/systemd/seclog-proxy-heartbeat.service" "$HERE/systemd/seclog-proxy-heartbeat.timer" /etc/systemd/system/
systemctl daemon-reload

step "start / reload fail2ban"
systemctl enable --now fail2ban
fail2ban-client reload
systemctl enable --now seclog-f2b-status.timer
systemctl start seclog-f2b-status.service
# no full journal dump on the very first start: begin at the end of the journal
if [ ! -s /var/lib/seclog/journal.cursor ]; then
  install -d -m 0700 /var/lib/seclog
  journalctl -n 0 --show-cursor | awk -F'cursor: ' '/cursor:/{print $2}' > /var/lib/seclog/journal.cursor
fi
systemctl enable seclog-journal.service
systemctl restart seclog-journal.service
systemctl enable seclog-fw-watch.service
systemctl restart seclog-fw-watch.service
# the first heartbeat needs the proxy with the new 00-default.conf / nginx.conf (./create && ./start)
systemctl enable --now seclog-proxy-heartbeat.timer
systemctl start seclog-proxy-heartbeat.service || echo "WARNING: proxy heartbeat failed - is the proxy running with the current config? (./create && ./start)"

step "status"
fail2ban-client status
ls -l /var/log/seclog/host/
nft list chain inet seclog pre | grep -c FW-WATCH | xargs -I{} echo "FW-WATCH rules loaded: {}"
systemctl --no-pager --lines=0 status seclog-journal.service | head -3

cat <<INFO

Done. Next steps:
  - proxy: ./create && ./start (writes $PROXY_DIR/log/access.json)
  - check the filters: $HERE/test-filters.sh $PROXY_DIR/log/access.json
  - first week: banaction = dummy (log only). Check daily: fail2ban-client status nginx-sec-auth
    (or the fail2ban tab of the dashboard's Security view)
  - then switch to DOCKER-USER in $jail (see the comment there), fail2ban-client reload
  - P2 check: tail -2 /var/log/seclog/host/host-journal.jsonl  (a heartbeat every minute)
  - proxy heartbeat: grep seclog-heartbeat $PROXY_DIR/log/access.json | tail -1  (one line every 60 min)
INFO

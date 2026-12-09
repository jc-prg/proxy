#!/bin/sh
#--------------------------------------------
# jc://proxy/ - host setup for the security logging (P1), Debian/Ubuntu
#--------------------------------------------
# - group "seclog" (GID 1500): read access to the logs for the seclog container
# - log directory of the proxy (access.json) and /var/log/seclog/host
# - fail2ban with the jails from fail2ban/jail.d/seclog.local (log only: banaction = dummy)
# - logrotate for the proxy logs
# - timer that exports the fail2ban status for the dashboard (seclog-f2b-status)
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

step "/var/log/seclog/host (root:seclog, 2750)"
mkdir -p /var/log/seclog/host
chown root:seclog /var/log/seclog /var/log/seclog/host
chmod 2750 /var/log/seclog /var/log/seclog/host

step "packages: fail2ban python3-systemd"
if ! dpkg -s fail2ban python3-systemd >/dev/null 2>&1; then
  apt-get update -q
  apt-get install -y -q fail2ban python3-systemd
else
  echo "already installed"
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

step "logrotate /etc/logrotate.d/proxy-seclog"
sed -e "s#/projects/prod/proxy#$PROXY_DIR#g" -e "s#USR1 proxy #USR1 $PROXY_CONTAINER #" \
  "$HERE/logrotate.d/proxy-seclog" > /etc/logrotate.d/proxy-seclog
chmod 0644 /etc/logrotate.d/proxy-seclog

step "fail2ban status export (timer every minute)"
install -m 0755 "$HERE/sbin/seclog-f2b-status" /usr/local/sbin/seclog-f2b-status
install -m 0644 "$HERE/systemd/seclog-f2b-status.service" "$HERE/systemd/seclog-f2b-status.timer" /etc/systemd/system/
systemctl daemon-reload

step "start / reload fail2ban"
systemctl enable --now fail2ban
fail2ban-client reload
systemctl enable --now seclog-f2b-status.timer
systemctl start seclog-f2b-status.service

step "status"
fail2ban-client status
ls -l /var/log/seclog/host/

cat <<INFO

Done. Next steps:
  - proxy: ./create && ./start (writes $PROXY_DIR/log/access.json)
  - check the filters: $HERE/test-filters.sh $PROXY_DIR/log/access.json
  - first week: banaction = dummy (log only). Check daily: fail2ban-client status nginx-sec-auth
    (or the fail2ban tab of the dashboard's Security view)
  - then switch to DOCKER-USER in $jail (see the comment there), fail2ban-client reload
INFO

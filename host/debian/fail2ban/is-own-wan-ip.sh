#!/bin/sh
# /etc/fail2ban/is-own-wan-ip.sh - exit 0 (= ignore) if $1 is our current public ip
# The WAN ip changes (DynDNS), so it cannot be put into ignoreip.
# Set SECLOG_WAN_HOST in /etc/default/seclog to a DynDNS name pointing to this connection.
[ -r /etc/default/seclog ] && . /etc/default/seclog
wan=$(getent ahostsv4 "${SECLOG_WAN_HOST:-nextcloud.jean-claude.de}" | awk 'NR==1{print $1}')
[ -n "$wan" ] && [ "$1" = "$wan" ]

#!/bin/sh
set -eu
umask 077
password=$(cat /run/linea/ari)
case "$password" in
  ''|*[!0-9a-f]*) exit 1 ;;
esac
[ "${#password}" = 64 ] || exit 1
cat > /etc/asterisk/ari.conf <<CONFIG
[general]
enabled=yes
[linea]
type=user
read_only=yes
password=$password
CONFIG
unset password
exec /usr/sbin/asterisk -f -g

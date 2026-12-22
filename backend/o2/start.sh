#!/bin/sh
# Render the O2 PJSIP config, then drop to the asterisk user. The settings come from the
# environment or, when the file is mounted, from a root-only env file that is parsed,
# never sourced. Nothing secret is printed.
set -eu
umask 077
file=${O2_ENV_FILE:-/run/secrets/o2.env}
keys="O2_DOMAIN O2_SERVER O2_USER O2_AUTH_USER O2_PASSWORD O2_PROXY O2_TRANSPORT O2_LOCAL_PORT O2_EXPIRATION LINEA_PHONE_PASSWORD LINEA_LAN_PERMIT LINEA_LAN_PORT"

if [ -e "$file" ]; then
  for key in $keys; do eval "$key="; done
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in ''|'#'*) continue ;; esac
    key=${line%%=*}
    value=${line#*=}
    case " $keys " in *" $key "*) eval "$key=\$value" ;; *) echo "Unknown key $key" >&2; exit 1 ;; esac
  done < "$file"
fi
for key in $keys; do
  eval "value=\${$key:-}"
  case "$value" in *[[:cntrl:]]*) echo "Invalid control character in $key" >&2; exit 1 ;; esac
  eval "$key=\$value"
done
: "${O2_TRANSPORT:=udp}" "${O2_LOCAL_PORT:=5070}" "${O2_EXPIRATION:=120}" "${LINEA_LAN_PORT:=5080}"

endpoint() { printf '%s' "$1" | grep -Eq '^[A-Za-z0-9.-]{1,253}(:[0-9]{1,5})?$'; }
endpoint "$O2_DOMAIN" || { echo "O2_DOMAIN must be host or host:port" >&2; exit 1; }
[ -z "$O2_SERVER" ] && O2_SERVER=$O2_DOMAIN
endpoint "$O2_SERVER" || { echo "O2_SERVER must be host or host:port" >&2; exit 1; }
[ -z "$O2_PROXY" ] || endpoint "$O2_PROXY" || { echo "O2_PROXY must be host or host:port" >&2; exit 1; }
printf '%s' "$O2_USER" | grep -Eq '^[A-Za-z0-9+_.-]{1,128}$' || { echo "Invalid O2_USER" >&2; exit 1; }
[ -z "$O2_AUTH_USER" ] && O2_AUTH_USER=$O2_USER
printf '%s' "$O2_AUTH_USER" | grep -Eq '^[A-Za-z0-9+_.@-]{1,128}$' || { echo "Invalid O2_AUTH_USER" >&2; exit 1; }
[ -n "$O2_PASSWORD" ] || { echo "O2_PASSWORD is empty" >&2; exit 1; }
case "$O2_TRANSPORT" in udp|tcp) ;; *) echo "O2_TRANSPORT must be udp or tcp" >&2; exit 1 ;; esac
printf '%s' "$O2_LOCAL_PORT" | grep -Eq '^[0-9]{4,5}$' || { echo "Invalid O2_LOCAL_PORT" >&2; exit 1; }
printf '%s' "$O2_EXPIRATION" | grep -Eq '^[0-9]{2,5}$' || { echo "Invalid O2_EXPIRATION" >&2; exit 1; }

server=0
if [ -n "$LINEA_PHONE_PASSWORD" ]; then
  [ "${#LINEA_PHONE_PASSWORD}" -ge 24 ] || { echo "LINEA_PHONE_PASSWORD needs at least 24 characters" >&2; exit 1; }
  # Comma-separated subnets allowed to use the iPhone account: home LAN and router VPN.
  permits=
  [ -n "$LINEA_LAN_PERMIT" ] || { echo "LINEA_LAN_PERMIT needs at least one subnet, for example 192.168.1.0/24" >&2; exit 1; }
  for cidr in $(printf '%s' "$LINEA_LAN_PERMIT" | tr ',' ' '); do
    printf '%s' "$cidr" | grep -Eq '^([0-9]{1,3}\.){3}[0-9]{1,3}/[0-9]{1,2}$' \
      || { echo "LINEA_LAN_PERMIT: $cidr is not a subnet like 192.168.1.0/24" >&2; exit 1; }
    prefix=${cidr#*/}
    [ "$prefix" -ge 8 ] && [ "$prefix" -le 32 ] || { echo "LINEA_LAN_PERMIT: $cidr must use a prefix from /8 to /32" >&2; exit 1; }
    for octet in $(printf '%s' "${cidr%/*}" | tr '.' ' '); do
      [ "$octet" -le 255 ] || { echo "LINEA_LAN_PERMIT: $cidr is not a valid address" >&2; exit 1; }
    done
    permits="${permits}permit=$cidr
contact_permit=$cidr
"
  done
  printf '%s' "$LINEA_LAN_PORT" | grep -Eq '^[0-9]{4,5}$' || { echo "Invalid LINEA_LAN_PORT" >&2; exit 1; }
  [ "$LINEA_LAN_PORT" != "$O2_LOCAL_PORT" ] || { echo "LINEA_LAN_PORT must differ from O2_LOCAL_PORT" >&2; exit 1; }
  server=1
fi

# Escape characters that the Asterisk config parser treats specially.
escape() { printf '%s' "$1" | sed 's/\\/\\\\/g; s/;/\\;/g'; }
password=$(escape "$O2_PASSWORD")
proxy=
[ -n "$O2_PROXY" ] && proxy="outbound_proxy=sip:$O2_PROXY\\;lr"
# Calls to O2 use the domain in the request URI and go through the proxy or the registrar.
route=$proxy
[ -z "$route" ] && [ "$O2_SERVER" != "$O2_DOMAIN" ] && route="outbound_proxy=sip:$O2_SERVER\\;lr"

conf=/etc/asterisk/pjsip.conf
cat > "$conf" <<CONFIG
[global]
type=global
user_agent=Linea
endpoint_identifier_order=ip,username

[transport-o2]
type=transport
protocol=$O2_TRANSPORT
bind=0.0.0.0:$O2_LOCAL_PORT

[o2-auth]
type=auth
auth_type=userpass
username=$O2_AUTH_USER
password=$password

[o2]
type=registration
transport=transport-o2
outbound_auth=o2-auth
server_uri=sip:$O2_SERVER
client_uri=sip:$O2_USER@$O2_DOMAIN
contact_user=$O2_USER
expiration=$O2_EXPIRATION
retry_interval=60
forbidden_retry_interval=600
fatal_retry_interval=600
max_retries=1000
auth_rejection_permanent=no
line=yes
endpoint=o2
$proxy

[o2]
type=aor
contact=sip:$O2_DOMAIN

[o2]
type=endpoint
transport=transport-o2
context=from-o2
disallow=all
allow=alaw,ulaw
outbound_auth=o2-auth
aors=o2
from_user=$O2_USER
from_domain=${O2_DOMAIN%%:*}
; from_domain takes a host only: a port there produces an invalid From header.
direct_media=no
rtp_symmetric=yes
force_rport=yes
rewrite_contact=yes
$route
CONFIG

if [ "$server" = 1 ]; then
  phone=$(escape "$LINEA_PHONE_PASSWORD")
  cat >> "$conf" <<CONFIG

; Internal account for the Linea iPhone app. Home network only.
[transport-lan]
type=transport
protocol=udp
bind=0.0.0.0:$LINEA_LAN_PORT

[linea-iphone-auth]
type=auth
auth_type=userpass
username=linea-iphone
password=$phone

[linea-iphone]
type=aor
max_contacts=1
remove_existing=yes
maximum_expiration=300
; A closed app stops answering OPTIONS and its contact is discarded.
qualify_frequency=10
qualify_timeout=2

[linea-iphone]
type=endpoint
transport=transport-lan
context=from-linea
message_context=linea-push
disallow=all
; Opus uses about a sixth of the audio data of G.711 on mobile networks.
allow=opus,alaw,ulaw
auth=linea-iphone-auth
aors=linea-iphone
; The app does not support re-INVITE, so no session timer refreshes.
timers=no
direct_media=no
rtp_symmetric=yes
force_rport=yes
rewrite_contact=yes
deny=0.0.0.0/0.0.0.0
contact_deny=0.0.0.0/0.0.0.0
$permits
CONFIG
  unset phone
fi
# Push service: the key shared with it comes from LINEA_PUSH_KEY or from a mounted file.
push_key=
if [ -n "${LINEA_PUSH_URL:-}" ]; then
  printf '%s' "$LINEA_PUSH_URL" | grep -Eq '^http://127\.0\.0\.1:[0-9]{2,5}$' || { echo "LINEA_PUSH_URL must be a loopback address" >&2; exit 1; }
  push_key=${LINEA_PUSH_KEY:-}
  [ -n "$push_key" ] || push_key=$(cat "${LINEA_KEY_FILE:-/run/linea/key}")
  printf '%s' "$push_key" | grep -Eq '^[0-9a-f]{64}$' || { echo "Invalid push service key" >&2; exit 1; }
fi
printf '[globals]\nLINEA_SERVER=%s\nLINEA_PUSH_URL=%s\nLINEA_PUSH_KEY=%s\n' "$server" "${LINEA_PUSH_URL:-}" "$push_key" > /etc/asterisk/linea_mode.conf
unset O2_PASSWORD LINEA_PHONE_PASSWORD LINEA_PUSH_KEY password push_key value
chgrp asterisk "$conf" /etc/asterisk/linea_mode.conf
chmod 0640 "$conf" /etc/asterisk/linea_mode.conf

# Asterisk does not remove its O2 binding on shutdown. A stale binding makes O2
# deliver every call twice, so unregister our own Contact before stopping.
console() { su -s /bin/sh asterisk -c "/usr/sbin/asterisk -rx '$1'" >/dev/null 2>&1 || true; }
stop() {
  trap '' TERM INT
  console 'pjsip send unregister o2'
  sleep 2
  console 'core stop now'
}
/usr/sbin/asterisk -f -U asterisk -G asterisk &
child=$!
trap stop TERM INT
status=0
wait "$child" || status=$?
# A trapped signal interrupts wait: collect the real exit status afterwards.
if kill -0 "$child" 2>/dev/null; then status=0; wait "$child" || status=$?; fi
exit "$status"

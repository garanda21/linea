# Línea Server

Two containers for a computer that is always on at home:

| Container | Job |
| --- | --- |
| `linea-asterisk` | Asterisk. Registers the O2 line and gives the iPhone an internal account. |
| `linea-push` | Swift and Vapor. Asks Apple to wake the iPhone when a call arrives and the app is closed. |

Keep both on your LAN or VPN. **Do not forward router ports to them**: signaling and audio are not encrypted.

## Install

You need Docker Compose, the SIP settings of your line and, to ring with the app closed, an APNs key from the Apple Developer team that signs your build of the app.

1. Create a folder with `compose.dockhand.yaml` saved as `compose.yaml`, and `dockhand.env.example` saved as `.env`. In Dockhand, Portainer or similar, paste both into a new stack.
2. Fill in `.env`. It holds passwords: protect it with `chmod 600` where you can, and treat its backups as secret. Put a value that contains `$` or `#` in single quotes. More O2 settings are listed in `o2/o2.env.example`.
3. Copy your APNs key to `/opt/linea/apns.p8` on the host, then run `chown 10001` and `chmod 400` on it. See [Ringing with the app closed](#ringing-with-the-app-closed).
4. Run `docker compose up -d`. `linea-asterisk` turns `healthy` once the operator accepts the registration.
5. In the app, create a «Servidor Línea» account with `HOST-IP:5080` and the value of `LINEA_PHONE_PASSWORD`. The log shows `Linea: push token stored`.

Without an Apple key, delete the `push` service and the notification lines of `.env`. Calls then arrive only while the app is open.

The host needs free UDP ports 5070, 5080 and 10000–10100, and loopback port 19090. Never run two copies at once: the operator would deliver every call twice.

### Building the images yourself

```sh
docker build -t garanda21/linea-asterisk:1.2.0 ./o2
docker build -t garanda21/linea-push:1.2.0 .
```

The second one compiles Swift and takes several minutes. Add `--platform linux/amd64` to build on a Mac for an Intel host, and copy the result with `docker save IMAGE | gzip | ssh HOST 'gunzip | docker load'`.

## O2 trunk

This section and the next ones explain each part and how to run it without the published images.

`compose.o2.yaml` runs only Asterisk, on the host network, to register the O2 line from home. It does not use Vapor or ARI, opens no HTTP port and needs no router port forwarding. Without the `LINEA_*` keys, incoming calls are only logged and never answered; with them, server mode is on.

1. On the Mac, build the image and send it to the host: `docker build --platform linux/amd64 -t linea-o2:server ./o2` and `docker save linea-o2:server | gzip | ssh HOST 'gunzip | docker load'`. Building on the host also works; the image is small.
2. On the host, create a folder with `compose.o2.yaml` renamed to `compose.yaml` and an `.env` file containing `LINEA_O2_IMAGE=linea-o2:server`.
3. Copy `o2/o2.env.example` to `secrets/o2.env`, fill in the Zoiper values and protect it with `chmod 600`. The file is parsed, never executed: write literal values, not expressions such as `$(...)`.
4. Start it with `docker compose up -d`. The container turns `healthy` once O2 accepts the registration.
5. Call the landline from a mobile and look for `Linea: incoming INVITE from O2` in `docker compose logs`.
6. To remove it: `docker compose down`. Before stopping, the container unregisters only its own Contact from O2.

If the container is killed abruptly, O2 can deliver every call twice until the old binding expires. Asterisk keeps the copy ringing and sends a single call to the iPhone.

Use `-u asterisk` with `docker exec`: the container has no capabilities, so root cannot open the console. The local SIP port is 5070 and audio uses UDP 10000–10100; both must be free on the host.

### Server mode

With `LINEA_PHONE_PASSWORD` and `LINEA_LAN_PERMIT` in the settings file, Asterisk adds the internal account `linea-iphone` on UDP port `LINEA_LAN_PORT` (5080 by default). The account exists only in Asterisk; O2 does not know it. It requires the password, at least 24 characters long (`openssl rand -hex 16`), and an address inside `LINEA_LAN_PERMIT`, a comma-separated list of subnets such as the home LAN and the router VPN: `192.168.1.0/24,10.6.0.0/24`. Prefixes from /8 to /32 are accepted. Asterisk checks both the source address and the one the iPhone announces. Anything outside gets a 401 and logs `Not match Endpoint ACL`.

- Incoming calls: Asterisk rings the iPhone for 30 seconds and answers O2 only if the iPhone answers. If the iPhone is not registered, the call rings and is never answered.
- Outgoing calls: only Spanish 9-digit numbers starting with 6, 7, 8 or 9, also with `+34` or `0034`. 803–807, 905–907 and any other number are rejected. There are no emergency calls.
- `Linea:` log lines carry no phone numbers. Asterisk's own warnings, such as a registration failure, may show the O2 user.

In the app, create a «Servidor Línea» account with the address `HOST-IP:5080` and that password, select it and turn on «Recibir llamadas». The carrier account can stay saved, but do not use both at once.

Audio between the iPhone and Asterisk uses Opus, with G.711 as fallback; O2 always gets A-law. Asterisk orders the iPhone audio in a jitter buffer and fills missing packets. Keep `bridge_softmix` as the only bridge module: `bridge_simple` sends broken RTP timestamps to O2 when the jitter buffer fills a gap.

To test without an external call, simulate an incoming one from the console. Nothing is sent to O2. With `Echo` you hear your own voice after answering, which checks audio both ways. Hang up from the iPhone to finish.

```sh
docker exec -u asterisk linea-asterisk asterisk -rx 'channel originate Local/s@from-o2 application Echo'
```

To check only that it rings, use `application Wait 20`: answering gives 20 seconds of silence.

### Ringing with the app closed

`compose.push.yaml` adds the Vapor server next to Asterisk. When a call arrives and the app is closed, Asterisk plays ringing to O2 and asks Vapor for a VoIP push. The iPhone rings, registers with Asterisk and then receives the call. If the iPhone does not register within about 45 seconds, the call keeps ringing unanswered.

- The push carries only a random identifier. The caller number reaches the iPhone over SIP, never through Apple.
- The iPhone sends its push token to Asterisk in an authenticated SIP `MESSAGE`; Vapor stores it in the `device` volume. Turning off «Recibir llamadas» or changing account removes it.
- Vapor listens only on the host loopback and requires a key shared with Asterisk: `LINEA_PUSH_KEY`, or one generated on first start with `compose.push.yaml`. It needs outbound HTTPS to Apple.
- The VPN subnet must not overlap a Docker network on the host. If it does, replies never reach the iPhone: it rings without a number and the call drops. Check with `ip route get VPN-CLIENT-IP`, which must go through the router.
- The iPhone must reach Asterisk to take the call: home Wi‑Fi or VPN. Elsewhere it rings but the call ends with an error, because iOS requires every VoIP push to show a call.

1. The key must belong to the Apple Developer team that signs your build of the app. In the Apple Developer portal, create a key with Apple Push Notifications service (APNs) for sandbox and production. Copy the `.p8` file to `secrets/apns.p8` on the host, then run `chown 10001 secrets/apns.p8` and `chmod 400 secrets/apns.p8`.
2. Copy the server image to the host: `docker build --platform linux/amd64 -t linea-server:push .`, then `docker save` and `docker load` as above. Copy `compose.push.yaml` too.
3. Add these lines to `.env`:

   ```sh
   COMPOSE_FILE=compose.yaml:compose.push.yaml
   APNS_KEY_ID=ABCDE12345
   APNS_TEAM_ID=ABCDE12345
   APNS_TOPIC=com.example.linea.voip
   ```

4. Run `docker compose up -d` and open the app once. The log shows `Linea: push token stored`.

To go back, remove the `COMPOSE_FILE` line and run `docker compose up -d --remove-orphans`.

## Development

With Swift 6.4, run `swift test` and `swift run LineaServer serve --hostname 127.0.0.1`.

`GET /healthz` returns 200 while Vapor responds. `GET /readyz` checks a read-only connection to the Asterisk REST Interface (ARI), used only by the lab below: 200 and `connected`, or 503 and `unconfigured` or `unavailable`. Set `ARI_URL`, `ARI_USERNAME` and `ARI_PASSWORD_FILE` together; a partial configuration stops the server. Never expose ARI to the Internet.

### Lab

`compose.yaml` with `compose.lab.yaml` starts Vapor and an isolated Asterisk without SIP trunks or operator data:

```sh
docker compose -f compose.yaml -f compose.lab.yaml up -d --build
curl -i http://127.0.0.1:8080/readyz
docker compose -f compose.yaml -f compose.lab.yaml down --volumes
```

`./check-lab.sh` runs the integration test in a temporary project on port 19882 (change it with `LINEA_PORT`): it checks the connection, stops its own Asterisk, checks that Vapor survives and starts Asterisk again.

# Línea

Use your home landline from your iPhone. Línea is a SIP app for iOS and an optional server for your home that rings the iPhone even with the app closed.

<img src="ios/Previews/Default.png" width="96" alt="Línea icon">

| Folder | What it is |
| --- | --- |
| [ios](ios/README.md) | SwiftUI app with CallKit, PushKit and its own SIP client |
| [backend](backend/README.md) | Asterisk and a Swift push service, in two Docker containers |
| [docs](docs/status.md) | What is tested and what is not |

## Two ways to use it

| | App only | App and home server |
| --- | --- | --- |
| Outgoing calls | Yes | Yes |
| Incoming calls | With the app open | With the app closed too |
| Needs | SIP settings of your line | Also an always-on Docker host, and a VPN away from home |

There is no App Store version: you build the app with your own Apple account. Apple only accepts notifications sent with a key from the team that signed the app, so ringing with the app closed needs a paid Apple Developer account and your own APNs key.

## Before you start

- **Do not use it for emergency calls.** The server does not route them.
- **Keep it off the Internet.** Signaling and audio are not encrypted. Use your LAN or a VPN, and never forward router ports.
- It is tested only with O2 Spain. The server accepts only Spanish 9-digit numbers and blocks premium ones; change `backend/o2/extensions.conf` for other countries.
- The app is in Spanish.
- This project is not affiliated with O2, Telefónica or Apple. Check that your operator allows SIP clients of your own.

## License

The code in this repository is available under the [MIT License](LICENSE).

The `linea-asterisk` image also contains [Asterisk](https://www.asterisk.org) (GPL version 2) and other packages from [Alpine Linux](https://pkgs.alpinelinux.org), unmodified and under their own licenses. Alpine publishes their source and build recipes in [aports](https://gitlab.alpinelinux.org/alpine/aports). The `linea-push` image is based on the official Swift image for Ubuntu. Asterisk is a trademark of Sangoma Technologies.

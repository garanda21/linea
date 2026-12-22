# Línea for iPhone

SwiftUI app for iOS 27 with CallKit and its own small SIP client. The interface is in Spanish.

## Build

1. Create `ios/Local.xcconfig`, which Git ignores, with your own values:

   ```
   LINEA_BUNDLE_ID = com.yourname.linea
   DEVELOPMENT_TEAM = ABCDE12345
   ```

2. Open `Linea.xcodeproj` in Xcode 27 and run the `Linea` scheme. After changing `project.yml`, regenerate the project with `xcodegen generate`.

Push Notifications need a paid Apple Developer account. To build without one, remove `aps-environment` from `project.yml` and regenerate; the app then receives calls only while it is open.

## Accounts

- **Operator account:** the iPhone registers directly with your operator. Copy the domain, user, password and outbound proxy from a working SIP client. «Comprobar registro» sends a query without registering the iPhone; it does not prove that calls work. Incoming calls need the app open.
- **«Servidor Línea»:** the iPhone registers with [your own server](../backend/README.md), which holds the line. Works with the app closed.

Only the selected account receives calls, and only with «Recibir llamadas» on. Do not use both kinds at once for the same line. Accounts are stored in the local keychain and never synced. Recents stay on the device, without audio.

## Receiving calls with the app closed

Available only with a «Servidor Línea» account and the push service described in `backend/README.md`. The app registers for VoIP pushes at launch and sends its token to the home server. A push rings through CallKit at once; the app then registers with the server and the caller number appears when the SIP call arrives. Answering earlier is fine: the call connects as soon as it does.

Signing needs an explicit App ID with Push Notifications; a wildcard profile is not enough. VoIP pushes do not reach the simulator.

## Audio on poor networks

- A «Servidor Línea» account offers Opus (narrowband, 16 kbit/s) before G.711. Carrier accounts only offer G.711.
- Incoming audio goes through a jitter buffer that waits between 40 and 300 ms, depending on how late packets arrive. Short gaps are filled with a fading repetition of the voice. Gaps longer than about 100 ms are silent.
- The console line `[Linea] RTP` shows `lost`, `late`, `skipped`, `wait` and `dry` (times the player ran out of audio).

## Limits

- Not for emergency calls.
- IPv4 over UDP or TCP. No TLS or SRTP: use a trusted network or a VPN.
- One call at a time. No DTMF during a call, ICE, STUN, DNS SRV, re-INVITE or full retransmission handling.
- Other operators may fail with NAT, asymmetric media, redirects or different policies.

The tests use made-up data and a loopback UDP server. They do not cover the operator, audio devices or real CallKit behavior.

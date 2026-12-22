# Status

Tested with one O2 Spain landline, one iPhone and one Intel Docker host, on the home LAN and over the router's VPN.

## Works

- Incoming and outgoing calls with audio both ways, over Wi-Fi and over mobile data with the VPN.
- Ringing with the app closed and the iPhone locked, with the caller number.
- Caller cancel, hang-up from each end and the echo test.
- Opus, jitter buffers and loss concealment on the iPhone leg.

## Not verified

- Calls longer than 10 minutes. One call was still up at 5:06, just after the first O2 session refresh was due.
- ARM hosts, other operators and other iPhone models.

## Known behavior

- "Desconocido" is expected when the operator sends no caller number. The log shows it: `Linea: caller digits 0 of 9 asserted 0`.
- Asterisk waits 45 seconds for the iPhone to register, and Apple retries the push for 30 seconds.
- For about 12 seconds after iOS kills an open app without notice, a call can miss the push. After a restart, the iPhone must be unlocked once.
- The server account is mirrored in the keychain with after-first-unlock access, so a locked iPhone can take a call. Operator credentials keep requiring an unlocked iPhone.
- Seen once and not reproduced: the caller hung up and the iPhone kept ringing until the 30-second limit.

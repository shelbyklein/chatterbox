# Chatterbox Relay

The relay runs on your Mac. Keep it awake and connect the phone to the same private IPv4 network. Both the Mac and the phone need the updated app. No external relay service, router change or hosting account is needed.

## Choose when to switch

An existing production pairing continues working on Wi-Fi and Tailscale until you choose **Pair securely**. If you need to connect while away, keep that pairing for now. New QR pairings work locally. The relay runs on the same Mac as the direct endpoint, so it cannot restore access when the Mac is offline or the network itself is unreachable.

1. On Mac, open **Settings → iPhone**, enable phone connections and click **Pair a device**.
2. On an already paired iPhone, open **Chatterbox → ⋯ → Settings → Pair securely**. On a new phone, go straight to **Scan pairing code**.
3. Scan the QR code in Chatterbox. Allow camera and Local Network access if prompted. The paste option accepts the same private invitation. Each invitation works once and expires in ten minutes. Canceling it or generating another one invalidates the previous invitation.
4. Check **Last connection** in phone Settings. Turn on **Use local relay only** to try the forwarding path. Turn it off or relaunch the app to prefer a direct connection again.

An upgrade must use the Mac already paired with this phone. Once the replacement credential authenticates, the Mac retires the previous token and transfers its push registration. The app keeps the current chats, drafts and queue. The phone can still receive notifications. The notification extension cannot download rich media using an encrypted pairing because the private device identity stays in the app. The same QR code cannot pair both production and Dev.

To revoke access, remove the device in Mac Settings. **Unpair** on the phone deletes its local identity and cached data, including messages queued offline. If a pairing is interrupted, remove any unused entry on the Mac before trying a new code. If the Mac changes network addresses while the phone is offline and none of the known addresses work, pair again. Client certificates last one year.

## How connections work

| Endpoint | Production | Dev | Scope |
|---|---|---|---|
| Companion API | 47321 | 47421 | Production also accepts existing legacy credentials. Dev uses loopback only. |
| Direct TLS | 47322 | 47422 | Loopback and private IPv4 addresses |
| Relay | 47323 | 47423 | Loopback and private IPv4 addresses |
| Reverse connection | 47324 | 47424 | Loopback only |

The signed helper runs as two processes. The background service passes configuration through separate private pipes. The gateway makes eight outbound TLS connections to the relay. Both processes verify the other process’s ephemeral P-256 key. Each forwarded connection has a five-minute lifetime. The relay can see connection metadata including timing, addresses and volume. It has no phone credentials, authority key or chat database.

The QR invitation pins the Mac’s public key. The phone generates its own private key and exchanges its public key for a client certificate over TLS 1.3. For upgrades, the app proves knowledge of the old pairing with a challenge bound to this invitation. Only the Mac gateway and phone terminate the inner TLS session. Each subsequent request needs a client certificate bound to the phone token. The gateway forwards it over loopback with a second, per-launch credential. The API requires gateway authentication for every QR-paired token. Ordinary HTTP cannot use these tokens. The existing retry and mutation controls still apply.

The Mac and phone keep credentials in their respective Keychains. Production and Dev have distinct identities and invitation formats. New enrollments in the Release and Dev builds require an invitation. The older production API stays available for already paired clients during migration. It has the original transport limitations.

## Local verification

Build with the local Go 1.25 or newer toolchain and cached Swift packages. The helper uses the Go standard library. On the install scripts, `CHATTERBOX_LOCAL_ONLY=1` keeps package resolution and signing local and skips phone registration.

- `scripts/test-local-relay.sh` covers QR generation, expiry, one-time use, upgrade proofs, TLS, access controls and an intact 55 MB transfer.
- `scripts/test-mobile-relay.sh` uses the production phone code in a Duo simulator with isolated fixture ports and disposable credentials. It exercises a new pairing, manual routing, automatic fallback, restore, unpair and legacy upgrade.
- `scripts/test-mobile-idempotency.sh` covers token separation, old-token retirement, revocation and safe retries.

## Before any internet trial

The reverse connection is deliberately local. A separate host would require independent gateway and relay credentials, remote endpoint configuration, traffic limits, monitoring, cellular and network-transition tests, and another security review. No public relay or external provisioning is included.

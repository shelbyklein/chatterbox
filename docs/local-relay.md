# Chatterbox Relay

Keep the Mac awake with Chatterbox running. By default the direct and relay routes stay on your private network. Both editions can use a dedicated internet relay after the Mac is configured. Pair at home before testing away from Wi-Fi.

## Choose when to switch

An existing secure pairing needs only one connection to the configured Mac on home Wi-Fi to learn the internet route. Skip pairing if you already use a secure connection. Older pairings continue to work on Wi-Fi and Tailscale until you choose **Pair securely**. New QR pairings start locally. Neither relay can restore access when the Mac is offline.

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

## Internet relay

### Switch between the MacBook and Mac Studio

Each Mac has a separate gateway key, relay identity and pair of listeners. Both can use the same public IPv4 address. The Studio’s LaunchAgent selects the Studio listeners. Only the corresponding paired device can authenticate to a Mac. Leave the original MacBook and Dev service configurations in place.

1. On home Wi-Fi, open **⋯ → Switch Mac** and select the Studio. If it is already paired, keep that pairing. Wait for the Studio’s thread list to refresh.
2. Open **Settings** and check the selected Mac. Turn on **Use internet relay only**. Confirm that **Last connection** shows **Internet relay**, then switch the toggle off.
3. Test again over cellular. The Studio can serve its own chats while the MacBook sleeps.

The authenticated address list uses `internet@<IPv4>` for the original service and `internet-studio@<IPv4>` for the Studio. The app maps those labels to fixed ports for its edition. Older clients ignore the Studio route and continue to use the LAN. Keep the server IP in the phone build’s per-address ATS configuration.

### Check an individual Mac

Use the same edition of Chatterbox on both devices. An existing secure pairing carries over. After the first secure connection on your home network, open Settings on the phone. Both relay switches are normally off. Turn on **Use internet relay only** to verify the server from home, then switch it back off. On cellular the app tries the internet route first. On Wi-Fi the app tries the local network and can fall back to the internet route. **Last connection** shows the route that answered.

The Mac gives the phone the server address over the authenticated addresses request. It never comes from a QR code. No router port forwarding or DNS record is required. The public relay can see endpoint addresses, timing and traffic volume. Only the Mac and the paired phone handle the inner TLS session. The Mac requires the phone certificate on internet connections, verifies the token and disallows enrollment there.

### Update the existing Studio

Build the signed production bundle on the build Mac. Stage it on the Studio under `build/DerivedData/Build/Products/Release` alongside the install and restart scripts. Use `scripts/install.sh --studio-host --update OLD_DAEMON_SHA256` with the digest of the installed service recorded before staging, then `scripts/restart-service.sh`. The update validates both signatures, keeps a rollback ZIP, and swaps just the bundle. It leaves the enrolled devices, LaunchAgent, workspace and Dev app in place. The one-time import path is only for a fresh Studio.

### Server setup

Each Mac service writes its public P-256 point to `InternetGateway.pub` in its own data directory. Its private key stays on the Mac and is distinct from the pairing authority. Use a dedicated Debian server with SSH keys and a default-deny firewall. Allow SSH for administration and open only the two TCP ports for each installed edition. Keep the Mac API and local relay ports private.

| Edition | Unit and executable name | Mac data directory under Application Support | PhonePort | MacPort |
|---|---|---|---|---|
| Production | `chatterbox-relay` | Chatterbox | 443 | 47326 |
| Studio production | `chatterbox-relay-studio` | Chatterbox on the Studio | 47327 | 47328 |
| Dev | `chatterbox-relay-dev` | Chatterbox Dev | 47425 | 47426 |

Use separate keys and configurations for every Mac and edition on a shared server. The Studio Dev port pair 47427 and 47428 is reserved and stays closed unless provisioned separately. The production unit grants its dynamic user permission to bind the low port. Below, substitute the matching name for `<unit>`.

1. Build the Linux executable from `relay/` using the build lock, local toolchain, `GOOS=linux GOARCH=amd64 CGO_ENABLED=0` and `go build -trimpath -buildvcs=false`. Copy the executable over SSH to `/usr/local/libexec/<unit>` and check its digest.
2. On the server create `/etc/<unit>`. Run the executable once with `--new-relay-key /etc/<unit>/relay.key`. Save its stdout as `relay.pub`. Transfer only the public point to the Mac. The systemd unit loads the private file as a credential.
3. In that directory place a readable `config.json` with fields `Bind` (the server public IPv4), `PhonePort`, `MacPort` and `Gateway` (the Mac public point in base64). Install the unit from `deploy/relay`, reload systemd and enable and start `<unit>.service`.
4. On the Mac write `InternetRelay.json` atomically in the matching Mac data directory with fields `host` (server public IPv4) and `peer` (server public point in base64). This file contains no private keys. The Mac service checks it every four seconds. Keep it out of source control. The process maintains eight outbound TLS connections, checks the remote key, and replenishes assigned connections. The relay checks its idle connections every 20 seconds.
5. Build and install the phone app from that Mac after configuring the server. The build adds an App Transport Security exception for that one IPv4 address so iOS permits the paired Mac’s private certificate authority. The relay client still requires pinned TLS 1.3 and the phone’s client certificate. No pairing material goes into the build. Rebuild the phone app after changing or removing the IP. Reconnect on home Wi-Fi once to update the stored route.
6. Verify that systemd reports the unit active, eight authenticated connections remain after a heartbeat, unpaired connections are rejected, and a paired phone reaches the Mac over cellular. The last check requires a physical phone. Resource limits and connection rate limits are not a monthly billing cap. Check DigitalOcean transfer usage.

For an isolated hosted test, `TestHostedRelay` accepts a trial host, public peer point and coordination filename in the three CHATTERBOX_TRIAL variables in `relay/live_test.go`. Set `CHATTERBOX_TRIAL_FLAVOR=production` to test the production ports and TLS name. The default is Dev. Only authorize the temporary public point on an unused instance before it serves real traffic. Replace it with the real gateway pin and restart that unit before connecting the Mac.

Remove the Mac configuration to return to local operation. Refresh the phone on Wi-Fi to clear the saved remote route. Stop and disable the server unit to close the listeners. The server continues to incur charges while it exists, including when powered off. Destroying it is a separate, destructive action.

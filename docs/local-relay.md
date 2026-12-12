# Chatterbox Relay in Dev

This build runs on one Mac and a phone on the same private IPv4 network.
Both server processes run on the Mac. No DNS changes, public endpoints,
hosting accounts, VPN clients, router changes or external relay services are needed.

## Pair a phone

1. In Chatterbox Dev on the Mac, open Settings → iPhone. Enable phone connections and choose **Pair a device**.
2. In Chatterbox Dev on the phone, choose **Scan pairing code**. Allow camera and Local Network access when prompted. The paste option accepts the same invitation.
3. Open the phone’s Chatterbox tab → ⋯ → Settings. The last successful connection should show **Direct**. Switch on **Use local relay only** to test the forwarding path. Turning it off restores automatic selection. A relaunch also resets this test switch.
4. On the Mac, remove a device to revoke its companion token. On the phone, use **Unpair** to delete the local identity and caches. To pair again, generate a new code.

Keep the invitation private. It expires after ten minutes, can be canceled, and can be redeemed only once. Generating another invalidates the previous one. If the Mac gets a different LAN address while the phone is offline and none of the saved addresses work, pair again. The previous Dev six-digit pairing cannot connect to the encrypted endpoints. An old Dev phone entry may still appear on the Mac and can be removed there. The earlier offline queue stays separate on the device.

## Local architecture

- Only the Dev configuration embeds the signed Go helper. The Dev daemon starts it in two roles and closes their control pipes on shutdown. It checks the processes and local addresses every four seconds. The helpers get their configuration over anonymous pipes. No private key is passed on the command line or written to a config file.
- The direct TLS gateway listens on port 47422. The separate relay listens on 47423. Both bind loopback and specific private IPv4 addresses. The relay's reverse listener on 47424 and the Dev API on 47421 are loopback only. The private API also requires a random per-launch gateway header.
- The gateway makes eight outbound TLS connections to the relay. The two processes authenticate each other with ephemeral P-256 public keys pinned by the daemon. On assignment the relay copies bytes in both directions and the gateway replenishes the pool. Each forwarded connection has a five-minute lifetime. The relay can see endpoint addresses, timing, volume and TLS handshake metadata. It has no chat store, pairing authority or phone credential.
- The phone authenticates the Mac using the public key in the invitation. Both direct and forwarded traffic use the same inner TLS 1.3 connection to the Mac gateway. Only enrollment can proceed without a client certificate. The Mac signs the phone’s public key and binds the certificate to a hash of the newly minted token. Subsequent requests require both the corresponding private key and the active companion token. Removing the token prevents further API use. Device certificates expire after a year and require pairing again.
- The Mac signing key and phone credentials live in their own Dev Keychains. The Mac gateway decrypts the inner connection and forwards requests to the loopback API on that same Mac. The relay itself sees only the encrypted session. The existing mutation IDs and running-service checks remain in use during fallback.
- Dev has no push extension, App Group or widget. This experiment makes no change to production notification delivery. The relay has no store-and-forward mode. The Mac must be awake.

## Verify locally

Run `scripts/test-local-relay.sh` for the Go transport, authentication, 55 MB transfer and QR tests. Run `scripts/test-mobile-relay.sh` for the native Duo simulator pairing, route switch, relaunch, automatic fallback when the direct port is unavailable and unpair against an isolated fixture. The latter uses temporary credentials and substitutes fixture ports on loopback for the two destinations. No physical device or live chat is involved.

The Mac Dev build requires a local Go 1.25 or newer toolchain. It uses only the standard library. The optional `CHATTERBOX_LOCAL_ONLY=1` setting on the Dev install scripts uses cached Swift packages and existing signing profiles.

## Before any internet trial

The current reverse link deliberately uses loopback. A separate machine would need independently provisioned relay and gateway identities, a configurable remote endpoint, public-facing traffic limits and monitoring, network transition tests, and another security review. Check large transfers, reconnects and revocation on cellular before considering any migration. No public deployment is part of this build.

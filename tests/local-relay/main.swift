import Foundation
import CryptoKit
import CoreImage
import Vision

let hash = PairingUpgrade.hash("an-existing-device")
let proof = PairingUpgrade.proof(hash: hash, secret: "one-use-challenge")
precondition(PairingUpgrade.matches(proof, hash: hash, secret: "one-use-challenge"))
precondition(!PairingUpgrade.matches(proof, hash: hash, secret: "second-challenge"))
precondition(!PairingUpgrade.matches(proof, hash: PairingUpgrade.hash("another-mac"), secret: "one-use-challenge"))
precondition(Flavor.dev.relayKeychain != Flavor.real.relayKeychain)
precondition(Set([Flavor.real.securePhonePort, Flavor.real.localRelayPort, Flavor.real.relayIngressPort, Flavor.dev.securePhonePort, Flavor.dev.localRelayPort, Flavor.dev.relayIngressPort]).count == 6)
print("PASS pairing upgrade proof bound to previous pairing and one invitation, separate production identities")
let now = Date()
let mac = P256.Signing.PrivateKey().publicKey
let hosts = ["192.168.3.4", "10.0.0.4"]
var codes = RelayInvitations()
codes.issue(at: now)
let original = codes.current(hosts: hosts, authority: mac, at: now)!
let invite = try DevInvitation(original.code)
precondition((try? DevInvitation(original.code.replacingOccurrences(of: "CBPAIR1", with: "CBDEV1"))) == nil)
precondition(invite.authority == mac.x963Representation && invite.addresses == hosts)
precondition(codes.current(hosts: hosts, authority: mac, at: now.addingTimeInterval(599))?.code == original.code)
precondition(codes.current(hosts: hosts, authority: mac, at: original.expires) == nil)
precondition(!codes.redeem(invite.secret, at: original.expires))
codes.issue(at: now)
let replacement = try DevInvitation(codes.current(hosts: hosts, authority: mac)!.code)
precondition(!codes.redeem(invite.secret))
precondition(!codes.redeem("123456"))
precondition(codes.redeem(replacement.secret))
precondition(!codes.redeem(replacement.secret))
codes.issue()
let cancelled = try DevInvitation(codes.current(hosts: hosts, authority: mac)!.code)
codes.cancel()
precondition(!codes.redeem(cancelled.secret))
for host in ["100.70.3.4", "127.0.0.1", "172.32.0.1", "192.168.7.055", "10.01.2.3", "10.0.0.5:443", "203.0.113.4", "test.invalid"] {
    precondition((try? DevInvitation(original.code.replacingOccurrences(of: hosts[0], with: host))) == nil)
}
let image = invitationImage(original.code)!
let request = VNDetectBarcodesRequest()
request.symbologies = [.qr]
try VNImageRequestHandler(cgImage: image).perform([request])
precondition(request.results?.first?.payloadStringValue == original.code)
print("PASS QR round trip, local addresses only, expiry, rotation, cancellation and one-time redemption")

precondition(InternetRelay.host("internet@45.55.22.33") == "45.55.22.33")
let studioRoute = InternetRelay.route(host: "45.55.22.33", studio: true)
precondition(InternetRelay.endpoint(studioRoute)?.host == "45.55.22.33")
precondition(InternetRelay.endpoint(studioRoute)?.port == Flavor.current.studioInternetPhonePort)
precondition(InternetRelay.endpoint("internet@45.55.22.33")?.port == 443)
precondition(Set([Flavor.real, Flavor.dev].flatMap { [$0.internetPhonePort, $0.internetGatewayPort, $0.studioInternetPhonePort, $0.studioInternetGatewayPort] }).count == 8)
precondition((try? DevInvitation(original.code.replacingOccurrences(of: hosts[0], with: studioRoute))) == nil)
for invalid in ["localhost", "127.0.0.1", "0.0.0.0", "192.168.1.11", "100.70.1.1", "169.254.169.254", "45.55.22.33:443", "45.55.22.33/foo", "45.55.22.033", "230.0.0.1"] {
    precondition(InternetRelay.host("internet-studio@" + invalid) == nil)
    precondition(InternetRelay.host("internet@" + invalid) == nil)
}
precondition((try? DevInvitation(original.code.replacingOccurrences(of: hosts[0], with: "internet@45.55.22.33"))) == nil)
print("PASS internet routes are separate from invitations and private networks")

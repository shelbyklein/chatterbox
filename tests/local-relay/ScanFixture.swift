import Foundation
import Vision

// The simulator has no camera. Round-trip the disposable invitation on the
// Mac, where Vision can decode a QR rendered by the actual pairing view helper.
@main
struct ScanFixture {
    static func main() throws {
        guard let code = readLine(), let image = invitationImage(code) else { exit(1) }
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        try VNImageRequestHandler(cgImage: image).perform([request])
        guard let decoded = request.results?.first?.payloadStringValue, decoded == code else { exit(1) }
        print(decoded) // captured by the test runner, never logged
    }
}

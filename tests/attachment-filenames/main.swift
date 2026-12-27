import AppKit
import ImageIO
import UniformTypeIdentifiers

struct TestFailure: Error, CustomStringConvertible { let description: String }
func check(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
    if try !condition() { throw TestFailure(description: message) }
}

let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["CHATTERBOX_DATA_DIR"]!)
let originals = root.appendingPathComponent("Originals", isDirectory: true)
try FileManager.default.createDirectory(at: originals, withIntermediateDirectories: true)

func image(_ name: String, type: UTType, width: Int = 32) throws -> URL {
    let url = originals.appendingPathComponent(name)
    let context = CGContext(data: nil, width: width, height: 24, bitsPerComponent: 8,
                            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.setFillColor(CGColor(red: 0.8, green: 0.2, blue: 0.1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: 24))
    let destination = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, nil)
    try check(CGImageDestinationFinalize(destination), "write source image")
    return url
}

#if !BASELINE
func dropped(_ provider: NSItemProvider) throws -> Attachment {
    let lock = NSLock()
    var result: Result<Attachment, Error>?
    let accepted = Attachments.importDrop(provider) { value in
        lock.lock(); result = value; lock.unlock()
    }
    try check(accepted, "drop was rejected")
    let deadline = Date().addingTimeInterval(10)
    while Date() < deadline {
        lock.lock(); let value = result; lock.unlock()
        if let value { return try value.get() }
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
    }
    throw TestFailure(description: "provider callback timed out")
}

func promisedFile(_ url: URL, name: String?, type: UTType) -> NSItemProvider {
    let provider = NSItemProvider()
    provider.suggestedName = name
    provider.registerFileRepresentation(forTypeIdentifier: type.identifier, fileOptions: [], visibility: .all) { completion in
        completion(url, false, nil)
        return nil
    }
    return provider
}
#endif

do {
    let jpg = try image("Team photo.JPG", type: .jpeg)
    let jpgBytes = try Data(contentsOf: jpg)
    let attachedJPG = try Attachments.importFile(jpg)
    try check(attachedJPG.name == "Team photo.JPG", "JPEG name changed: \(attachedJPG.name)")
    try check(attachedJPG.url.lastPathComponent == attachedJPG.name, "JPEG storage name changed")
    try check(Data(contentsOf: attachedJPG.url) == jpgBytes, "native JPEG bytes changed")

    let png = try image("Proof v1.2.png", type: .png)
    let pngBytes = try Data(contentsOf: png)
    let namedImage = try Attachments.importImageData(pngBytes, name: "Proof v1.2.png")
    try check(namedImage.name == "Proof v1.2.png", "named image extension duplicated: \(namedImage.name)")
    let dottedStem = try Attachments.importImageData(pngBytes, name: "Proof v1.2")
    try check(dottedStem.name == "Proof v1.2.png", "dotted stem lost")
    let pasted = try Attachments.importImageData(pngBytes)
    try check(pasted.name == "Pasted image.png", "unnamed clipboard image regressed")
    let reserved = try Attachments.importImageData(pngBytes, name: "Proof: final.png")
    try check(reserved.name == "Proof: final.png", "display name was sanitized")
    try check(reserved.url.lastPathComponent == "Proof_ final.png", "storage path was not sanitized")

    let tiff = try image("Scan.v3.tif", type: .tiff)
    let tiffBytes = try Data(contentsOf: tiff)
    let scan = try Attachments.importFile(tiff)
    try check(scan.name == "Scan.v3.tif" && scan.mediaType == "image/tiff", "TIFF name or format changed")
    try check(Data(contentsOf: scan.url) == tiffBytes, "TIFF recompressed")
    let large = try image("Wide proof.jpg", type: .jpeg, width: 3000)
    let imported = try Attachments.importFile(large)
    try check(imported.name == "Wide proof.jpg", "import changed extension")
    try check(Data(contentsOf: imported.url) == Data(contentsOf: large), "large JPEG resized")

    #if !BASELINE
    let finder = try dropped(NSItemProvider(object: jpg as NSURL))
    try check(finder.name == "Team photo.JPG", "Finder drop changed name: \(finder.name)")
    let pdf = originals.appendingPathComponent("Magazine proof.pdf")
    let pdfBytes = Data("%PDF-1.7 filename fixture".utf8)
    try pdfBytes.write(to: pdf)
    let promised = try dropped(promisedFile(pdf, name: "Magazine proof.pdf", type: .pdf))
    try check(promised.name == "Magazine proof.pdf", "promised file extension duplicated: \(promised.name)")
    let illustrator = originals.appendingPathComponent("Ribbon artwork.ai")
    let artworkBytes = Data("%!PS-Adobe-3.0 Illustrator source fixture".utf8)
    try artworkBytes.write(to: illustrator)
    let artwork = try dropped(promisedFile(illustrator, name: "Ribbon artwork.ai",
                                          type: UTType(filenameExtension: "ai")!))
    try check(artwork.name == "Ribbon artwork.ai" && artwork.kind != .image,
              "design file was renamed or flattened")
    try check(Data(contentsOf: artwork.url) == artworkBytes, "design source bytes changed")
    let extensionless = try dropped(promisedFile(pdf, name: "Magazine proof", type: .pdf))
    try check(extensionless.name == "Magazine proof.pdf", "missing extension was not added")
    let fallback = try dropped(promisedFile(pdf, name: nil, type: .pdf))
    try check(fallback.name == "Magazine proof.pdf", "representation filename lost: \(fallback.name)")
    let rawImage = NSItemProvider()
    rawImage.suggestedName = "Screenshot final.png"
    rawImage.registerDataRepresentation(forTypeIdentifier: UTType.png.identifier, visibility: .all) { completion in
        completion(pngBytes, nil)
        return nil
    }
    let droppedImage = try dropped(rawImage)
    try check(droppedImage.name == "Screenshot final.png", "image-data drop changed name: \(droppedImage.name)")
    try check(Data(contentsOf: droppedImage.url) == pngBytes, "image-data drop changed bytes")
    try FileManager.default.removeItem(at: pdf)
    try check(Data(contentsOf: promised.url) == pdfBytes, "promised copy expired with provider URL")
    let restored = try JSONDecoder().decode(Attachment.self, from: JSONEncoder().encode(droppedImage))
    try check(restored.name == "Screenshot final.png", "saved message lost filename")
    print("Finder: \(finder.name); promised: \(promised.name); design: \(artwork.name); image data: \(droppedImage.name)")
    #endif

    #if !BASELINE
    // A large, noisy screenshot with transparency must survive both kinds of import.
    let big = originals.appendingPathComponent("Busy screenshot.png")
    do {
        let width = 3000, height = 2000
        // Per-pixel noise (PNG can't compress it), fully transparent down the left 400 px.
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        var seed: UInt64 = 42
        for y in 0..<height {
            for x in 400..<width {
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                let i = (y * width + x) * 4
                pixels[i] = UInt8(truncatingIfNeeded: seed >> 24)
                pixels[i + 1] = UInt8(truncatingIfNeeded: seed >> 32)
                pixels[i + 2] = UInt8(truncatingIfNeeded: seed >> 40)
                pixels[i + 3] = 255
            }
        }
        let context = CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let destination = CGImageDestinationCreateWithURL(big as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        try check(CGImageDestinationFinalize(destination), "write busy screenshot")
    }
    let original = try Data(contentsOf: big)
    let mac = try Attachments.importFile(big)
    let phone = try Attachments.importUploadData(original, name: "Screenshot")
    try check(original.count > 12_000_000, "fixture should exceed inline limit")
    for file in [mac, phone] {
        try check(file.mediaType == "image/png" && Data(contentsOf: file.url) == original, "PNG bytes changed")
    }
    let video = Data([0, 1, 2, 3])
    let clip = try Attachments.importUploadData(video, name: "Video.mov")
    try check(Data(contentsOf: clip.url) == video, "video changed")
    // Any other type from the phone arrives as it was sent, under its own name.
    for (name, bytes, kind) in [
        ("Contract.pdf", Data("%PDF-1.7 phone fixture".utf8), Attachment.Kind.pdf),
        ("Brief.docx", Data([0x50, 0x4B, 3, 4, 0, 1, 2]), .document),
        ("Budget.xlsx", Data([0x50, 0x4B, 3, 4, 0, 1, 2]), .other),
        ("Assets.zip", Data([0x50, 0x4B, 3, 4, 0, 1, 2]), .other),
        ("notes.txt", Data("Plain notes".utf8), .text),
        ("Logo.svg", Data("<svg xmlns='http://www.w3.org/2000/svg'/>".utf8), .text),
        ("Artwork.ai", Data("%PDF-1.6 Illustrator".utf8), .other),
        ("backup.zzfixture", Data([0, 9, 8, 7, 255, 0]), .other),
        ("README", Data("No extension".utf8), .text),
        ("empty.dat", Data(), .other),
    ] {
        let sent = try Attachments.importUploadData(bytes, name: name)
        try check(sent.name == name && sent.url.lastPathComponent == name, "\(name) was renamed: \(sent.name)")
        try check(Data(contentsOf: sent.url) == bytes, "\(name) changed")
        try check(sent.kind != .image && (bytes.isEmpty || kind == .other || sent.kind == kind), "\(name) came in as \(sent.kind)")
        let blocks = Attachments.claudeContent(for: UserMessage(text: "", attachments: [sent]))
        try check(blocks.last?["text"]?.string?.contains(sent.path) == true, "\(name): the agent isn't given its path")
    }
    let photo = try Attachments.importUploadData(pngBytes, name: "Photo")
    try check(photo.kind == .image && photo.name == "Photo.png", "a phone photo stopped being a picture")
    let dotted = try Attachments.importUploadData(pngBytes, name: "Proof v1.2")
    try check(dotted.kind == .image && dotted.name == "Proof v1.2.png", "a dotted picture name was taken for a file type")
    print("Phone uploads: any type kept as sent; pictures still pictures.")
    let usage = Attachments.usage([mac, phone, clip])
    try check(usage.bytes == 2 * original.count + video.count && !usage.isOver, "incorrect prompt total")
    try check(!PromptUpload(bytes: 55_000_000).isOver && PromptUpload(bytes: 55_000_001).isOver, "limit boundary")
    try check(Attachments.usage([mac, phone, mac, phone]).isOver, "combined limit ignored")
    let mixed = UserMessage(text: "Read all", attachments: [mac, namedImage, scan])
    for target in [Attachments.ImageTarget.claude, .gemini, .bedrock] {
        let prepared = Attachments.prepared(mixed, for: target)
        try check(prepared.attachments.map(\.kind) == [.other, .image, .other], "inline policy for \(target)")
        try check(prepared.attachments.map(\.path) == mixed.attachments.map(\.path), "paths changed")
        try check(Attachments.inlineImage(prepared.attachments[1])?.data == pngBytes, "inline PNG changed")
        let blocks = Attachments.claudeContent(for: prepared)
        try check(blocks.last?["text"]?.string?.contains(mac.path) == true, "file path lost")
    }
    try check(Attachments.prepared(mixed, for: .codex).attachments.map(\.kind) == [.image, .image, .other], "Codex routing")
    try check(mac.kind == .image && mixed.attachments[0] == mac, "provider routing modified the original")
    print("Verified originals, inline and path delivery, 55 MB threshold, and combined file sizes.")
    #endif

    try check(Data(contentsOf: jpg) == jpgBytes && Data(contentsOf: png) == pngBytes
              && Data(contentsOf: tiff) == tiffBytes, "original files changed")
    print("PASS: original filenames survive URL, promised-file and image-data drops; extensions, original formats, storage safety and source bytes verified.")
} catch {
    fputs("FAIL: \(error)\n", stderr)
    exit(1)
}

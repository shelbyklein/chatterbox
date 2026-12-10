import Foundation

// HostFrameReader: frames split anywhere across chunks come out whole and in order, and one
// huge line arriving in small chunks reads in linear time. A 120 MB Gemini prompt once took
// the host many minutes when every chunk rescanned and copied the whole line so far.

func check(_ condition: Bool, _ message: String) {
    if !condition { fputs("FAIL: \(message)\n", stderr); exit(1) }
}

// 1. Every split point: headers, `line` frames with raw bytes, blank lines between.
var stream = Data()
stream.append(HostWire.frame(["op": "hello", "n": 1]))
stream.append(HostWire.frame(["op": "line", "id": "a"], raw: Data("raw bytes {not json}".utf8)))
stream.append(Data("\n".utf8))
stream.append(HostWire.frame(["op": "exit", "id": "a", "code": 0]))
for chunk in [1, 2, 3, 7, 16, stream.count] {
    var reader = HostFrameReader()
    var frames: [HostFrameReader.Frame] = []
    var offset = 0
    while offset < stream.count {
        let end = min(offset + chunk, stream.count)
        frames += reader.feed(stream.subdata(in: offset..<end))
        offset = end
    }
    check(frames.map { $0.header["op"]?.string ?? "?" } == ["hello", "line", "exit"], "chunk \(chunk): ops \(frames.map { $0.header["op"]?.string ?? "?" })")
    check(frames[1].raw == Data("raw bytes {not json}".utf8), "chunk \(chunk): raw line")
    check(frames[0].header["n"]?.int == 1 && frames[2].header["code"]?.int == 0, "chunk \(chunk): header fields")
}

// 2. A sliced Data (non-zero startIndex) as input.
var reader = HostFrameReader()
let padded = Data("xx".utf8) + HostWire.frame(["op": "sliced"])
check(reader.feed(padded[2...]).first?.header["op"]?.string == "sliced", "sliced input")

// 3. One 64 MB line in 16 KB chunks, then a frame after it. Quadratic took minutes here.
let big = String(repeating: "A", count: 64 * 1024 * 1024)
let bigFrame = HostWire.frame(["op": "write", "id": "g", "data": .string(big)]) + HostWire.frame(["op": "after"])
var bigReader = HostFrameReader()
var got: [HostFrameReader.Frame] = []
let started = Date()
var offset = 0
while offset < bigFrame.count {
    let end = min(offset + 16 * 1024, bigFrame.count)
    got += bigReader.feed(bigFrame.subdata(in: offset..<end))
    offset = end
}
let seconds = Date().timeIntervalSince(started)
check(got.count == 2 && got[0].header["data"]?.string?.count == big.count && got[1].header["op"]?.string == "after", "big line frames")
check(seconds < 5, "64 MB line in 16 KB chunks took \(String(format: "%.1f", seconds)) s")
print("PASS: frames whole across every split; 64 MB line in 16 KB chunks read in \(String(format: "%.2f", seconds)) s")

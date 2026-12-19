// Runs the app's real Imaging.restore on public faded photos and writes before/after strips.
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct Photo: Decodable { let title: String; let thumb: String?; let url: String }

let photos = try JSONDecoder().decode([Photo].self, from: Data(contentsOf: URL(fileURLWithPath: "photos.json")))
let out = URL(fileURLWithPath: "out", isDirectory: true)
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func fetch(_ s: String) -> Data? {
    guard let url = URL(string: s) else { return nil }
    var req = URLRequest(url: url, timeoutInterval: 60)
    req.setValue("AppProbe/1.0 (github hgsldswk-alt)", forHTTPHeaderField: "User-Agent")
    for attempt in 0..<4 {
        let sem = DispatchSemaphore(value: 0); var got: Data?
        URLSession.shared.dataTask(with: req) { d, r, _ in
            if (r as? HTTPURLResponse)?.statusCode == 200 { got = d }
            sem.signal()
        }.resume()
        sem.wait()
        if let got { return got }
        Thread.sleep(forTimeInterval: Double(2 + attempt * 3))
    }
    return nil
}

func save(_ image: CIImage, _ name: String) {
    let url = out.appendingPathComponent(name)
    try? Imaging.context.writeJPEGRepresentation(of: image, to: url, colorSpace: Imaging.sRGB,
        options: [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): 0.85])
}

var n = 0
for (i, p) in photos.enumerated() {
    guard let data = fetch(p.thumb ?? p.url) ?? fetch(p.url),
          let raw = CIImage(data: data, options: [.applyOrientationProperty: true]) else {
        print("#\(i) MISS \(p.title)"); continue
    }
    let src = Imaging.reduced(Imaging.zero(raw), limit: 900)
    let a = Imaging.restore(src, strength: 0.7)
    let b = Imaging.restore2(src, strength: 0.7)
    let w = src.extent.width, gap: CGFloat = 12
    let strip = src
        .composited(over: CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: w * 3 + gap * 2, height: src.extent.height)))
    let canvas = b.transformed(by: CGAffineTransform(translationX: (w + gap) * 2, y: 0))
        .composited(over: a.transformed(by: CGAffineTransform(translationX: w + gap, y: 0)).composited(over: strip))
    let tone = Imaging.tone(Imaging.samples(src))
    print("#\(i) OK mono=\(tone.monochrome) low=\(tone.low.map { String(format: "%.2f", $0) }) high=\(tone.high.map { String(format: "%.2f", $0) }) \(p.title)")
    save(canvas, String(format: "fade-%02d.jpg", i))
    n += 1
}
print("SUMMARY \(n)/\(photos.count) rendered")

import AppKit
import BaruchScreen

private func cpu() -> Double {
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
        + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
}

private func slide(_ number: Int) -> CGImage {
    let context = CGContext(
        data: nil, width: 1920, height: 1080, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(.white)
    context.fill(CGRect(x: 0, y: 0, width: 1920, height: 1080))
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    for line in 0..<12 {
        NSAttributedString(string: "Slide \(number), point \(line): revenue, hiring and delivery for team \(number * 31 + line)",
                           attributes: [.font: NSFont.systemFont(ofSize: 36), .foregroundColor: NSColor.black])
            .draw(at: CGPoint(x: 120, y: 980 - line * 75))
    }
    return context.makeImage()!
}

/// CPU time of this process only; capturing also costs the system's own processes.
func bench() async throws {
    let start = ContinuousClock.now
    await TextReader().warmUp()
    print("loading the text models: \(ContinuousClock.now - start)")

    let slides = (0..<10).map(slide)
    func measure(_ name: String, _ count: Int, _ body: () async throws -> Void) async rethrows {
        let before = cpu(), began = ContinuousClock.now
        try await body()
        let wall = (ContinuousClock.now - began) / count
        print("\(name): \(((cpu() - before) / Double(count) * 1000).formatted(.number.precision(.fractionLength(1)))) ms CPU, "
            + "\(wall.formatted(.units(allowed: [.milliseconds], fractionalPart: .show(length: 1)))) elapsed")
    }
    var detector = ChangeDetector()
    _ = detector.observe(slides[0], at: 0)
    _ = detector.observe(slides[0], at: 0.6)
    detector.keep()
    await measure("check, nothing changed", 200) {
        for i in 1...200 { _ = detector.observe(slides[0], at: Double(i) * 2.5) }
    }
    try await measure("reading text", 10) { for slide in slides { _ = try await TextReader().read(slide) } }
    let selector = FrameSelector()
    await measure("whole job for a new slide (2 checks, text, JPEG)", 10) {
        for (i, slide) in slides.enumerated() {
            _ = await selector.process(slide, title: "", at: Double(i) * 10)
            _ = await selector.process(slide, title: "", at: Double(i) * 10 + 0.6)
        }
    }
}

import AppKit
import ImageIO
import Testing
@testable import BaruchScreen

private let revenue = Scene(title: "Quarterly revenue", bullets: ["Sales grew in March", "Costs stayed flat"])
private let hiring = Scene(title: "Hiring plan", bullets: ["Two engineers in Berlin", "One designer"])

@Suite struct FrameSelectorTests {
    @Test func stillSlideIsKeptOnce() async throws {
        let kept = await play(for: 60) { _ in revenue.image() }
        #expect(kept.count == 1)
        let frame = try #require(kept.first?.frame)
        #expect(frame.text.contains("Quarterly revenue"))
        #expect(frame.text.contains("Sales grew in March"))
        #expect(!frame.hasUnreadText)
    }

    @Test func movingCursorIsIgnored() async {
        let kept = await play(for: 90) { time in
            var scene = revenue
            scene.cursor = CGPoint(x: 100 + (time * 97).truncatingRemainder(dividingBy: 1000),
                                   y: 100 + (time * 61).truncatingRemainder(dividingBy: 500))
            return scene.image()
        }
        #expect(kept.count == 1)
    }

    @Test func movingWebcamIsIgnored() async {
        let kept = await play(for: 120) { time in
            var scene = revenue
            scene.webcam = Int(time * 10)
            return scene.image()
        }
        #expect(kept.count == 1)
    }

    @Test func webcamThatPausesIsIgnored() async {
        let kept = await play(for: 180) { time in
            var scene = revenue
            // Moves for five seconds, then holds for four.
            let cycle = (time / 9).rounded(.down), part = time - cycle * 9
            scene.webcam = Int(cycle) * 100 + Int(min(part, 5) * 10)
            return scene.image()
        }
        #expect(kept.count == 1)
    }

    @Test func speakerHighlightIsIgnored() async {
        let kept = await play(for: 120) { time in
            var scene = revenue
            scene.webcam = 1
            scene.ring = Int(time / 13) % 2 == 1
            return scene.image()
        }
        #expect(kept.count == 1)
    }

    @Test func newSlideIsKeptQuicklyBesideAWebcam() async throws {
        let kept = await play(for: 60) { time in
            var scene = time < 30 ? revenue : hiring
            scene.webcam = Int(time * 10)
            return scene.image()
        }
        #expect(kept.count == 2)
        let second = try #require(kept.last)
        #expect(second.at - 30 < 4)
        #expect(second.frame.text.contains("Hiring plan"))
    }

    @Test func quickRunOfSlidesIsKept() async {
        let slides = ["Alpha roadmap", "Budget review", "Customer stories", "Delivery dates", "Error rates", "Finance"]
        let kept = await play(for: 30) { time in
            Scene(title: slides[min(5, Int(time / 5))], bullets: ["Item \(Int(time / 5))"]).image()
        }
        #expect(kept.count == 6)
    }

    @Test func addedBulletIsKept() async throws {
        let kept = await play(for: 40) { time in
            var scene = revenue
            if time > 20 { scene.bullets.append("Margin is 42 percent") }
            return scene.image()
        }
        #expect(kept.count == 2)
        #expect(try #require(kept.last).frame.text.contains("Margin is 42 percent"))
    }

    @Test(arguments: [0.5, 1.5, 3.0]) func fadeKeepsOnlyTheFinishedSlide(length: Double) async throws {
        let kept = await play(for: 40) { time in
            Scene.blend(revenue, hiring, min(1, max(0, (time - 20) / length)))
        }
        #expect(kept.count == 2)
        let text = try #require(kept.last).frame.text
        #expect(text.contains("Hiring plan"))
        #expect(!text.contains("Quarterly"))
    }

    @Test func pictureWithoutTextIsKeptOnceStill() async throws {
        let kept = await play(for: 60) { time in
            var scene = Scene(title: "Photos")
            scene.photo = time < 20 ? 1 : 2
            return scene.image()
        }
        #expect(kept.count == 2)
        #expect(try #require(kept.last).at - 20 < 12)
    }

    @Test func resizingTheSameSlideIsIgnored() async {
        let kept = await play(for: 60) { time in
            var scene = revenue
            if time > 20 { scene.size = CGSize(width: 1500, height: 720) }
            return scene.image()
        }
        #expect(kept.count == 1)
    }

    @Test func hebrewSlidesAreKeptByTheirPicture() async throws {
        let first = Scene(title: "סקירת הכנסות רבעונית", bullets: ["המכירות גדלו במרץ"])
        let kept = await play(for: 60) { time in
            var scene = first
            if time > 20 { scene.bullets.append("העלויות נשארו יציבות השנה") }
            if time > 40 { scene = Scene(title: "תוכנית גיוס עובדים", bullets: ["שני מהנדסים בברלין"]) }
            return scene.image()
        }
        #expect(kept.count == 3)
        if !TextReader.readsHebrew {
            #expect(kept.allSatisfy { $0.frame.hasUnreadText })
            #expect(kept.allSatisfy { !$0.frame.text.contains { $0.unicodeScalars.first!.value > 0x024F } })
        }
    }

    @Test(arguments: 0..<8) func hebrewBulletIsKeptAtAnyHeight(line: Int) async {
        let kept = await play(for: 30) { time in
            var scene = Scene(title: "סקירת הכנסות", bullets: Array(repeating: "", count: line))
            if time > 15 { scene.bullets.append("העלויות נשארו יציבות") }
            return scene.image()
        }
        #expect(kept.count == 2)
    }

    @Test func mixedSlideKeepsTheEnglish() async throws {
        let kept = await play(for: 10) { _ in
            Scene(title: "Revenue הכנסות 2026", bullets: ["Sales grew in March"]).image()
        }
        let frame = try #require(kept.first?.frame)
        #expect(frame.text.contains("Sales grew in March"))
        #expect(frame.text.contains("Revenue"))
        if !TextReader.readsHebrew { #expect(frame.hasUnreadText) }
    }

    @Test func webcamsAloneAreIgnored() async {
        let kept = await play(for: 120) { time in
            Scene(webcam: Int(time * 10), webcamBox: CGRect(x: 100, y: 60, width: 1080, height: 600)).image()
        }
        #expect(kept.isEmpty)
    }

    @Test func slowReadingDoesNotHoldUpSlides() async {
        let stuck = TextReader { _ in
            Thread.sleep(forTimeInterval: 3)
            return TextReading()
        }
        let selector = FrameSelector(textTimeout: 0.1, reader: stuck)
        let kept = await play(for: 40, selector) { time in (time < 20 ? revenue : hiring).image() }
        #expect(kept.count == 2)
        #expect(kept.allSatisfy { $0.frame.hasUnreadText && $0.frame.text.isEmpty })
    }

    @Test func jpegIsSmallAndStillReadable() async throws {
        let large = Scene(title: "Quarterly revenue", bullets: ["Sales grew in March"],
                          size: CGSize(width: 2560, height: 1440)).image()
        let picture = try #require(FrameSelector.jpeg(large, longEdge: 1280))
        #expect(picture.width == 1280 && picture.height == 720)
        let source = try #require(CGImageSourceCreateWithData(picture.data as CFData, nil))
        let decoded = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(try await TextReader().read(decoded).text.contains("Sales grew in March"))
    }

    @Test func wordsTolerateOneMisreadLetterButNotNumbers() {
        #expect(FrameSelector.sameWord("revenue", "revemue"))
        #expect(FrameSelector.sameWord("revenue", "revenu"))
        #expect(!FrameSelector.sameWord("revenue", "review"))
        #expect(!FrameSelector.sameWord("12345", "12346"))
    }
}

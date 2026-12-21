import Testing
@testable import BaruchVoices

struct VoiceGroupsTests {
    /// A voice: a direction, with a little noise per clip.
    private func clip(_ axis: Int, noise: Float = 0.2, seed: Int) -> [Float] {
        var v = [Float](repeating: 0, count: 8)
        v[axis] = 1
        v[(axis + 1 + seed % 3) % 8] += noise
        return v
    }

    @Test func clipsOfOneVoiceShareAGroupAndANewVoiceStartsAnother() {
        var groups = VoiceGroups()
        let a = (0..<4).map { groups.add(clip(0, seed: $0), seconds: 3) }
        let b = (0..<4).map { groups.add(clip(4, seed: $0), seconds: 3) }
        #expect(Set(a).count == 1)
        #expect(Set(b).count == 1)
        #expect(a[0] != b[0])
    }

    @Test func shortClipsGetNoVoice() {
        var groups = VoiceGroups()
        #expect(groups.add(clip(0, seed: 0), seconds: 0.5) == nil)
        #expect(groups.voices.isEmpty)
    }

    @Test func voicesThatTurnOutAlikeAreMergedAndTheOlderIdStays() {
        var groups = VoiceGroups(settings: .init(joinAt: 0.9, mergeAt: 0.8))
        let first = groups.add([1, 0, 0], seconds: 3)!
        let second = groups.add([0.8, 0.6, 0], seconds: 3)!  // cosine 0.8: too far to join, near enough to merge
        #expect(groups.voices.count == 1)
        #expect(groups.current(second) == first)
    }

    @Test func emptyOrBrokenEmbeddingsAreIgnored() {
        var groups = VoiceGroups()
        #expect(groups.add([], seconds: 3) == nil)
        #expect(groups.add([.nan, 1], seconds: 3) == nil)
    }
}

import Foundation

/// Sorts clips of the other side's audio into voices, one clip at a time, as the call goes.
///
/// Each clip is described by a speaker embedding (a list of numbers that is close for clips of the same voice). A clip
/// joins the voice it is most like, when it is like it enough; otherwise, if long enough, it starts a new voice. Short clips say too
/// little about the voice, so they get none, and the caller decides (for example, the voice of the line before).
public struct VoiceGroups: Sendable {
    public struct Settings: Sendable {
        /// How alike (cosine similarity) a clip must be to a voice to join it.
        public var joinAt: Float
        /// The same for a clip long enough to start a voice: it says more about the voice, so it must be more alike.
        /// Otherwise a second person with a somewhat similar voice disappears into the first.
        public var joinLongAt: Float
        /// Clips shorter than this, in seconds, get no voice.
        public var shortest: Double
        /// A clip needs this many seconds to start a new voice. A shorter one that is like no voice gets none: odd
        /// short clips would otherwise each become a person.
        public var starts: Double
        /// Two voices this alike are taken to be one person, and are merged.
        public var mergeAt: Float
        /// At most this many voices; past it, a clip joins the closest one.
        public var most: Int

        public init(joinAt: Float = 0.5, joinLongAt: Float = 0.65, shortest: Double = 1.0, starts: Double = 4.0, mergeAt: Float = 0.8, most: Int = 12) {
            self.joinAt = joinAt
            self.joinLongAt = max(joinAt, joinLongAt)
            self.shortest = shortest
            self.starts = starts
            self.mergeAt = mergeAt
            self.most = most
        }
    }

    public struct Voice: Sendable {
        public let id: Int
        /// Sum of the embeddings that joined, weighted by length; its direction is the voice.
        var sum: [Float]
        public internal(set) var seconds: Double
        /// The voice as one unit-length embedding.
        public var direction: [Float] { VoiceGroups.normalized(sum) }
    }

    public var settings: Settings
    public private(set) var voices: [Voice] = []
    /// Voices merged into another: old id -> the id it now is.
    private var mergedInto: [Int: Int] = [:]
    private var nextID = 1

    public init(settings: Settings = .init()) { self.settings = settings }

    /// The voice of a clip, or nil when it is too short to tell.
    public mutating func add(_ embedding: [Float], seconds: Double) -> Int? {
        guard seconds >= settings.shortest, !embedding.isEmpty, embedding.allSatisfy(\.isFinite) else { return nil }
        let unit = Self.normalized(embedding)
        let scores = voices.map { Self.cosine(unit, Self.normalized($0.sum)) }
        let best = scores.indices.max { scores[$0] < scores[$1] }
        let isLong = seconds >= settings.starts
        let index: Int
        if let best, scores[best] >= (isLong ? settings.joinLongAt : settings.joinAt) || (voices.count >= settings.most && isLong) {
            index = best
            let weight = Float(min(seconds, 10))
            for i in voices[index].sum.indices { voices[index].sum[i] += unit[i] * weight }
            voices[index].seconds += seconds
        } else {
            guard isLong else { return nil }
            voices.append(Voice(id: nextID, sum: unit.map { $0 * Float(min(seconds, 10)) }, seconds: seconds))
            nextID += 1
            index = voices.count - 1
        }
        let id = voices[index].id
        mergeAlike()
        return current(id)
    }

    /// The id a voice has now, after any merges.
    public func current(_ id: Int) -> Int {
        var id = id
        while let next = mergedInto[id] { id = next }
        return id
    }

    private mutating func mergeAlike() {
        var merged = true
        while merged {
            merged = false
            search: for a in voices.indices {
                for b in voices.indices where b > a {
                    if Self.cosine(Self.normalized(voices[a].sum), Self.normalized(voices[b].sum)) >= settings.mergeAt {
                        // The older voice keeps its id, so labels already shown stay put.
                        for i in voices[a].sum.indices { voices[a].sum[i] += voices[b].sum[i] }
                        voices[a].seconds += voices[b].seconds
                        mergedInto[voices[b].id] = voices[a].id
                        voices.remove(at: b)
                        merged = true
                        break search
                    }
                }
            }
        }
    }

    static func normalized(_ v: [Float]) -> [Float] {
        let length = v.reduce(0) { $0 + $1 * $1 }.squareRoot()
        return length > 0 ? v.map { $0 / length } : v
    }

    /// How alike two voices or embeddings are, from -1 to 1. Inputs needn't be unit length.
    public static func similarity(_ a: [Float], _ b: [Float]) -> Float {
        cosine(normalized(a), normalized(b))
    }

    static func cosine(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count else { return -1 }
        return zip(a, b).reduce(0) { $0 + $1.0 * $1.1 }
    }
}

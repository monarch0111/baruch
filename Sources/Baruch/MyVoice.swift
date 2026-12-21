import BaruchVoices
import Foundation

/// The user's own voice, so people in the room with them can be told apart even when they talk more than the user.
/// It is a short list of numbers learned from the microphone over the calls. No audio is kept, and it stays on this Mac.
struct MyVoice: Codable, Equatable {
    var voice: [Float]
    var calls: Int

    /// How like the stored voice a voice must be to be learned from. Other people measured up to 0.79.
    static let isSurelyUser: Float = 0.85

    static let file = URL.applicationSupportDirectory.appending(path: "Baruch/my-voice.json")

    static func load(from file: URL = file) -> MyVoice? {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(MyVoice.self, from: $0) }
    }

    func save(to file: URL = file) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    /// What is known after a call in which the microphone heard these voices. The first time, only a call that was
    /// clearly the user's (a minute of speech, four fifths of it one voice) counts; later, only a voice like the stored one.
    static func learned(from voices: [SpeakerLabels.VoiceFacts], known: MyVoice?) -> MyVoice? {
        if let known {
            let like = voices.filter { $0.seconds >= 30 }
                .max { VoiceGroups.similarity($0.direction, known.voice) < VoiceGroups.similarity($1.direction, known.voice) }
            guard let like, VoiceGroups.similarity(like.direction, known.voice) >= isSurelyUser else { return known }
            let weight = Float(min(known.calls, 9))
            let mixed = zip(known.voice, like.direction).map { $0 * weight + $1 }
            let length = mixed.reduce(0) { $0 + $1 * $1 }.squareRoot()
            guard length > 0 else { return known }
            return MyVoice(voice: mixed.map { $0 / length }, calls: known.calls + 1)
        }
        let total = voices.reduce(0) { $0 + $1.seconds }
        guard let most = voices.max(by: { $0.seconds < $1.seconds }), most.seconds >= 60, most.seconds >= 0.8 * total else { return nil }
        return MyVoice(voice: most.direction, calls: 1)
    }
}

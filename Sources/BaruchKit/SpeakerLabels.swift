import BaruchNotes
import BaruchVoices
import Foundation

/// Works out what each line is shown as, from three clues: voices (on both sides), the names Meet and Zoom show on the
/// tile of whoever is talking, and names said aloud. A wrong name is worse than none, so every rule leans towards
/// leaving a line as plain "Me" or "Them".
///
/// Two kinds of room are handled:
/// - People in the room with the user are heard on the microphone. The user is the microphone voice that matches the
///   user's stored voice (`MyVoice`, learned from a call in which they were alone); another microphone voice that is clearly someone else, and not
///   the other side heard from the speakers, is a person in the room. Their lines get a name ("Speaker 4" until one is
///   said), and the notes are told they aren't the user's words.
/// - A meeting room on the other side joins as one tile, so its name belongs to the room, not to each voice heard while
///   it is outlined. Such lines are shown as "Dana · Board Room", or "Speaker 3 · Board Room".
///
/// With only the microphone, everyone is on the user's side, so "Me" can't be what is left over: it takes a voice that is
/// surely like the stored one. Every other line gets a name, which is `TranscriptLine.someone` when its voice says nothing.
struct SpeakerLabels {
    enum Side: Hashable { case me, them }
    /// One voice on one side.
    struct Key: Hashable { var side: Side; var voice: Int }

    struct LineFacts {
        var id: UUID
        var side: Side
        var voice: Int?
        /// Names read off the meeting window during the line, with how often each was seen.
        var seen: [String: Int] = [:]
    }

    struct VoiceFacts {
        var id: Int
        var direction: [Float]
        var seconds: Double

        init(id: Int, direction: [Float], seconds: Double) {
            self.id = id
            self.direction = direction
            self.seconds = seconds
        }

        init(_ voice: VoiceGroups.Voice) { self.init(id: voice.id, direction: voice.direction, seconds: voice.seconds) }
    }

    var lines: [LineFacts]
    var them: [VoiceFacts] = []
    var mine: [VoiceFacts] = []
    /// The user's voice, learned from earlier calls.
    var myVoice: [Float]?
    /// Names said aloud, per voice.
    var spoken: [Key: String] = [:]
    /// The numbers voices already have.
    var numbers: [Key: Int] = [:]
    /// Only the microphone is heard.
    var microphoneOnly = false

    // How alike voices are (cosine of CAM++ embeddings, summed over a call): the same person measured 0.97 or more, and
    // people sharing a microphone 0.32 to 0.79 (AMI meetings, Tests/bench/room.py).
    /// The microphone voice most like the stored voice is the user, if it is at least this like it.
    static let isUser: Float = 0.5
    /// Voices less alike than this are two people.
    static let isOther: Float = 0.6
    /// Seconds a voice needs before it counts as another person. One person alone never had a second voice this long.
    static let personSeconds = 20.0
    /// A microphone voice this like one of the other side's is them, heard from the speakers.
    static let isEcho: Float = 0.65

    /// The microphone voice that is the user. Nil until the user's voice was learned: the voice heard most is often
    /// someone else.
    var userVoice: Int? {
        guard let myVoice,
              let match = mine.max(by: { similarity($0.direction, myVoice) < similarity($1.direction, myVoice) }),
              similarity(match.direction, myVoice) >= (microphoneOnly ? Self.isOther : Self.isUser) else { return nil }
        return match.id
    }

    /// Microphone voices of other people in the room with the user.
    var roomVoices: Set<Int> {
        guard let myVoice else { return [] }
        guard let user = mine.first(where: { $0.id == userVoice }) else {
            // Without the other side, the user may just not have spoken yet.
            guard microphoneOnly else { return [] }
            return Set(mine.filter { $0.seconds >= Self.personSeconds && similarity($0.direction, myVoice) < Self.isUser }.map(\.id))
        }
        return Set(mine.filter { voice in
            voice.id != user.id && voice.seconds >= Self.personSeconds
                && similarity(voice.direction, user.direction) < Self.isOther
                && similarity(voice.direction, myVoice) < Self.isOther
                && !them.contains { similarity(voice.direction, $0.direction) >= Self.isEcho }
        }.map(\.id))
    }

    /// Microphone voices that get a number or a name. With only the microphone, that is every voice but the user's once there
    /// are two. Without a stored voice one of them is the user.
    private var namedVoices: Set<Int> {
        guard microphoneOnly else { return roomVoices }
        let voices = Set(lines.compactMap(\.voice))
        return voices.count > 1 ? voices.filter { $0 != userVoice } : roomVoices
    }

    /// The tile name each of the other side's voices clearly had.
    var tileNames: [Int: String] {
        var seenByVoice: [Int: [String: Int]] = [:]
        for line in lines where line.side == .them {
            guard let voice = line.voice, !line.seen.isEmpty else { continue }
            seenByVoice[voice, default: [:]].merge(line.seen, uniquingKeysWith: +)
        }
        return seenByVoice.compactMapValues(Self.clearName)
    }

    /// Tile names that stand for a room with several people in it: named like a room, or shown for voices that are
    /// clearly two people (unlike voices, or different names said aloud). One person's voice split in two keeps a
    /// plain name.
    var rooms: Set<String> {
        let tiles = tileNames
        var found = Set(tiles.values.filter(Self.looksLikeRoom))
        let byName = Dictionary(grouping: tiles.keys, by: { tiles[$0]! })
        for (name, voices) in byName where voices.count > 1 && !found.contains(name) {
            let facts = them.filter { voices.contains($0.id) }
            let unlike = facts.contains { a in
                facts.contains { b in
                    a.id < b.id && a.seconds >= Self.personSeconds && b.seconds >= Self.personSeconds
                        && similarity(a.direction, b.direction) < Self.isOther
                }
            }
            let saidNames = Set(voices.compactMap { spoken[Key(side: .them, voice: $0)].map(SpeakerNamer.fold) })
            if unlike || saidNames.count > 1 { found.insert(name) }
        }
        return found
    }

    /// Voices worth naming from what was said: people in the room, and the other side's voices with no name on screen
    /// (or only a room's), that spoke at least twice.
    var unnamed: Set<Key> {
        let tiles = tileNames, rooms = rooms
        var count: [Key: Int] = [:]
        for line in lines {
            guard let voice = line.voice else { continue }
            count[Key(side: line.side, voice: voice), default: 0] += 1
        }
        let room = namedVoices
        return Set(count.keys.filter { key in
            guard (count[key] ?? 0) >= 2, spoken[key] == nil else { return false }
            switch key.side {
            case .me: return room.contains(key.voice)
            case .them: return tiles[key.voice].map(rooms.contains) ?? true
            }
        })
    }

    /// A number for every voice, in the order they were first heard, also for those with a name: it stays theirs if the
    /// name is withdrawn, and nobody else gets it when they are named. "Me" is 1.
    var allNumbers: [Key: Int] {
        let room = namedVoices
        var all = numbers
        for line in lines {
            guard let voice = line.voice, line.side == .them || room.contains(voice) else { continue }
            let key = Key(side: line.side, voice: voice)
            if all[key] == nil { all[key] = (all.values.max() ?? 1) + 1 }
        }
        return all
    }

    /// What each line is shown as. Lines missing from the result are plain "Me" or "Them", or with only the microphone "Me". On the user's side only
    /// people in the room get a name, which is just the person: the views add that they are in the room.
    var names: [UUID: String] {
        let tiles = tileNames, rooms = rooms, room = namedVoices, user = userVoice
        let manyThem = Set(lines.filter { $0.side == .them }.compactMap(\.voice)).count > 1
        let all = allNumbers
        func numbered(_ key: Key) -> String { String(localized: "Speaker \(all[key] ?? 0)") }
        var shown: [UUID: String] = [:]
        for line in lines {
            let key = line.voice.map { Key(side: line.side, voice: $0) }
            let said = key.flatMap { spoken[$0] }
            if line.side == .me {
                if let key, room.contains(key.voice) { shown[line.id] = said ?? numbered(key) }
                else if microphoneOnly, user == nil || line.voice != user { shown[line.id] = TranscriptLine.someone }
                continue
            }
            let own = Self.clearName(line.seen)
            let voiceTile = line.voice.flatMap { tiles[$0] }.flatMap { line.seen.isEmpty || line.seen[$0] != nil ? $0 : nil }
            // What the screen showed during the line itself beats what its voice is called; a voice name the line's
            // own sightings don't back up is left out, since two people can sound alike.
            if let own, !rooms.contains(own) {
                shown[line.id] = own
            } else if let place = own ?? voiceTile.flatMap({ rooms.contains($0) ? $0 : nil }) {
                let person = said ?? key.map(numbered)
                shown[line.id] = person.map { "\($0) · \(place)" } ?? place
            } else if let voiceTile {
                shown[line.id] = voiceTile
            } else if !line.seen.isEmpty {
                continue
            } else if let said {
                shown[line.id] = said
            } else if manyThem, let key {
                shown[line.id] = numbered(key)
            }
        }
        return shown
    }

    /// The top name when it is clear: seen twice or more, and four times in five.
    static func clearName(_ seen: [String: Int]) -> String? {
        let total = seen.values.reduce(0, +)
        guard let top = seen.max(by: { $0.value < $1.value }), top.value >= 2, Double(top.value) >= 0.8 * Double(total) else { return nil }
        return top.key
    }

    /// Names that meeting-room devices usually get.
    static func looksLikeRoom(_ name: String) -> Bool {
        let words = Set(SpeakerNamer.words(name))
        return !words.isDisjoint(with: ["room", "rooms", "conference", "boardroom", "huddle", "auditorium", "lounge",
                                        "חדר", "ישיבות"])
    }

    private func similarity(_ a: [Float], _ b: [Float]) -> Float { VoiceGroups.similarity(a, b) }
}

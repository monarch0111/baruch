import FluidAudio
import Foundation
import Synchronization

/// Turns a clip of speech (16 kHz mono) into a speaker embedding. Runs on the Mac; nothing leaves it.
public protocol VoiceModel: Sendable {
    /// Empty when the clip is too short for the model.
    func embedding(of samples: [Float]) async throws -> [Float]
}

public enum VoiceModelKind: String, Sendable, CaseIterable {
    /// CAM++ (3D-Speaker), 192 numbers, takes clips of any length.
    case campPlus = "campplus"
    /// WeSpeaker ResNet34 from the pyannote pipeline, 256 numbers, sees 10 second windows.
    case weSpeaker = "wespeaker"
}

/// Loads a voice model, downloading it from Hugging Face (FluidInference) the first time.
public enum VoiceModels {
    private static let folder = Mutex(URL.applicationSupportDirectory.appending(path: "FluidAudio/Models"))
    static var modelFolder: URL { folder.withLock { $0 } }

    /// Where the models are kept, one folder each. A host sets this once, before any call; the default is FluidAudio's.
    public static func configure(modelFolder: URL) { folder.withLock { $0 = modelFolder } }

    public static func load(_ kind: VoiceModelKind = .campPlus) async throws -> any VoiceModel {
        switch kind {
        case .campPlus: try await CampPlusVoice.load(from: modelFolder)
        case .weSpeaker: try await WeSpeakerVoice.load(from: modelFolder)
        }
    }
}

struct CampPlusVoice: VoiceModel {
    let embedder: CampPlusEmbedder

    /// FluidAudio's own download always goes to its default folder.
    static func load(from models: URL) async throws -> CampPlusVoice {
        let folder = models.appending(path: Repo.campPlus.folderName)
        if !CampPlusModels.modelsExist(at: folder) { try await ModelHub.download(.campPlus, to: models) }
        return CampPlusVoice(embedder: CampPlusEmbedder(models: try CampPlusModels.load(from: folder)))
    }

    func embedding(of samples: [Float]) async throws -> [Float] {
        // The model takes about 0.3 to 60 seconds; the middle 30 seconds of a longer clip say enough.
        guard samples.count >= 8_000 else { return [] }
        let most = 30 * 16_000
        let clip = samples.count > most ? Array(samples[(samples.count - most) / 2 ..< (samples.count + most) / 2]) : samples
        return try await embedder.embed(audio: clip)
    }
}

actor WeSpeakerVoice: VoiceModel {
    private let manager: DiarizerManager

    private init(manager: DiarizerManager) { self.manager = manager }

    static func load(from models: URL) async throws -> WeSpeakerVoice {
        let models = try await DiarizerModels.downloadIfNeeded(to: models.appending(path: Repo.diarizer.folderName))
        let manager = DiarizerManager()
        manager.initialize(models: models)
        return WeSpeakerVoice(manager: manager)
    }

    func embedding(of samples: [Float]) async throws -> [Float] {
        // The model sees 10 seconds at a time: take the middle of a longer clip.
        let window = 160_000
        let clip = samples.count > window ? Array(samples[(samples.count - window) / 2 ..< (samples.count + window) / 2]) : samples
        return try manager.extractSpeakerEmbedding(from: clip)
    }
}

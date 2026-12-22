import Foundation
import Testing
@testable import BaruchVoices

struct VoiceModelsTests {
    @Test func folderIsFluidAudiosUntilAHostSetsIt() {
        let usual = URL.applicationSupportDirectory.appending(path: "FluidAudio/Models")
        #expect(VoiceModels.modelFolder == usual)
        defer { VoiceModels.configure(modelFolder: usual) }
        VoiceModels.configure(modelFolder: URL(filePath: "/some where/voices"))
        #expect(VoiceModels.modelFolder.path == "/some where/voices")
    }
}

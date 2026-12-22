import ScreenCaptureKit
import Testing
@testable import BaruchKit

struct CaptureOutputTests {
    @Test func meetingAudioDoesNotSubscribeToScreenFrames() {
        #expect(CallCapture.outputs(useMicrophone: true) == [.audio, .microphone])
        #expect(CallCapture.outputs(useMicrophone: false) == [.audio])
    }
}

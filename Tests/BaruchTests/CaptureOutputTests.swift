import ScreenCaptureKit
import Testing
@testable import Baruch

struct CaptureOutputTests {
    @Test func meetingAudioDoesNotSubscribeToScreenFrames() {
        #expect(CallCapture.outputs(useMicrophone: true) == [.audio, .microphone])
        #expect(CallCapture.outputs(useMicrophone: false) == [.audio])
    }
}

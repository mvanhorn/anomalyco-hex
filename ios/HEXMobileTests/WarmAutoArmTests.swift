import Foundation
import XCTest
@testable import HEX

private final class StubAutoWarmCapture: ActiveAudioCapture {
    let url: URL
    var isRecording = true
    var currentTime: TimeInterval = 1.0
    init(url: URL) { self.url = url }
    func normalizedPowerLevel() -> Float { 0.4 }
    func stop() { isRecording = false }
}

@MainActor
private final class StubAutoWarmAudio: AudioManaging {
    var isKeepaliveRunning = false
    var isRecordPermissionGranted = true
    var activeCaptureAppliesWhileDictating = false
    var onSystemEvent: ((AudioSystemEvent) -> Void)?
    var onUnexpectedCaptureEnd: ((URL, Bool) -> Void)?

    var permissionRequests = 0
    var keepaliveStarts = 0
    var keepaliveShouldThrow = false
    var captureAppliesWhileDictating = false

    func requestPermission() async -> Bool {
        permissionRequests += 1
        return isRecordPermissionGranted
    }

    func startKeepalive() throws {
        keepaliveStarts += 1
        if keepaliveShouldThrow {
            isKeepaliveRunning = false
            throw CocoaError(.coderInvalidValue)
        }
        isKeepaliveRunning = true
    }

    func stopKeepalive() {
        isKeepaliveRunning = false
    }

    func deactivateSession() {
        isKeepaliveRunning = false
        activeCaptureAppliesWhileDictating = false
    }

    func beginCapture(at url: URL, maxDuration: TimeInterval, microphone: MicrophoneChoice) throws -> any ActiveAudioCapture {
        isKeepaliveRunning = false
        activeCaptureAppliesWhileDictating = captureAppliesWhileDictating
        return StubAutoWarmCapture(url: url)
    }
}

private actor StubAutoWarmTranscriber: LocalTranscribing {
    nonisolated let engine: DictationEngine = .appleSpeech
    let languageName = "English"
    func prepare(progressHandler: @escaping @Sendable (ModelPreparationProgress) -> Void) async throws {}
    func transcribe(_ audioURL: URL) async throws -> String { "hello" }
}

@MainActor
final class WarmAutoArmTests: XCTestCase {
    private var suite = ""
    private var defaults: UserDefaults!

    override func setUp() async throws {
        suite = "hex.autowarm.tests.\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
    }

    private func settle() async throws {
        for _ in 0..<8 {
            await Task.yield()
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    func testHasExplicitWarmDurationIgnoresDefaultsAndHandedToHexFallback() {
        let bridge = KeyboardBridge(defaults: defaults)
        XCTAssertFalse(bridge.hasExplicitWarmDuration)
        XCTAssertEqual(bridge.defaultWarmDuration(osMajorVersion: 25), .fifteenMinutes)
        XCTAssertFalse(bridge.hasExplicitWarmDuration, "iOS < 26 unstored default is not explicit")

        bridge.noteKeyboardOpenedHex()
        XCTAssertEqual(bridge.defaultWarmDuration(osMajorVersion: 26), .fifteenMinutes)
        XCTAssertFalse(bridge.hasExplicitWarmDuration, "handedToHex fallback is not an explicit choice")

        bridge.warmDuration = .off
        XCTAssertFalse(bridge.hasExplicitWarmDuration)

        bridge.warmDuration = .fifteenMinutes
        XCTAssertTrue(bridge.hasExplicitWarmDuration)
    }

    func testForegroundAutoWarmRequiresExplicitChoiceAndGrantedPermission() async throws {
        let bridge = KeyboardBridge(defaults: defaults)
        let audio = StubAutoWarmAudio()
        let transcriber = StubAutoWarmTranscriber()
        let controller = DictationController(
            audio: audio,
            keyboardBridge: bridge,
            transcriber: transcriber,
            transcriberFactory: { transcriber },
            now: { 10_000 },
            autoPrepareOnInit: false
        )
        controller.prepareModel()
        try await settle()

        // Default Off (or unstored handedToHex fallback) never auto-warms.
        bridge.noteKeyboardOpenedHex()
        controller.appBecameActive()
        XCTAssertFalse(controller.warmSession.isWarm)
        XCTAssertEqual(audio.keepaliveStarts, 0)
        XCTAssertEqual(audio.permissionRequests, 0)

        // Explicit choice with ungranted mic permission never prompts or fails loudly.
        bridge.warmDuration = .fifteenMinutes
        audio.isRecordPermissionGranted = false
        controller.appBecameActive()
        XCTAssertFalse(controller.warmSession.isWarm)
        XCTAssertEqual(audio.permissionRequests, 0)
        XCTAssertEqual(controller.phase, .ready)

        // Explicit choice + already granted permission arms immediately without prompting.
        audio.isRecordPermissionGranted = true
        controller.appBecameActive()
        XCTAssertTrue(controller.warmSession.isWarm)
        XCTAssertTrue(audio.isKeepaliveRunning)
        XCTAssertEqual(audio.keepaliveStarts, 1)
        XCTAssertEqual(audio.permissionRequests, 0)
    }

    func testAutomaticWarmFailureIsSilentAndDoesNotLoop() async throws {
        let bridge = KeyboardBridge(defaults: defaults)
        let audio = StubAutoWarmAudio()
        audio.keepaliveShouldThrow = true
        let transcriber = StubAutoWarmTranscriber()
        let controller = DictationController(
            audio: audio,
            keyboardBridge: bridge,
            transcriber: transcriber,
            transcriberFactory: { transcriber },
            now: { 10_000 },
            autoPrepareOnInit: false
        )
        controller.setWarmDuration(.fifteenMinutes)
        controller.prepareModel()
        try await settle()

        controller.appBecameActive()
        XCTAssertFalse(controller.warmSession.isWarm)
        XCTAssertEqual(controller.phase, .ready, "must not surface a launch error banner")
        XCTAssertFalse(controller.wantsAutomaticWarmSession, "must clear retry intent on failure")
        XCTAssertEqual(audio.keepaliveStarts, 1)

        controller.completePendingAutomaticWarmIfReady()
        XCTAssertEqual(audio.keepaliveStarts, 1, "must not retry in a loop")
    }

    func testEndWarmSessionSuppressesAutoWarmUntilNextForegroundReturn() async throws {
        let bridge = KeyboardBridge(defaults: defaults)
        let audio = StubAutoWarmAudio()
        let transcriber = StubAutoWarmTranscriber()
        let controller = DictationController(
            audio: audio,
            keyboardBridge: bridge,
            transcriber: transcriber,
            transcriberFactory: { transcriber },
            now: { 10_000 },
            autoPrepareOnInit: false
        )
        controller.setWarmDuration(.fifteenMinutes)
        controller.prepareModel()
        try await settle()

        controller.appBecameActive()
        XCTAssertTrue(controller.warmSession.isWarm)

        controller.endWarmSession()
        XCTAssertFalse(controller.warmSession.isWarm)

        // Still in foreground: another active tick does not override Turn off.
        controller.appBecameActive()
        XCTAssertFalse(controller.warmSession.isWarm)

        // Leaving and returning to Hex re-arms the explicit warm choice.
        controller.appMovedToBackground()
        controller.appBecameActive()
        XCTAssertTrue(controller.warmSession.isWarm)
    }

    func testInAppDictationCarriesOverWarmSessionOnlyWhenExplicitlyChosen() async throws {
        let bridge = KeyboardBridge(defaults: defaults)
        let audio = StubAutoWarmAudio()
        audio.captureAppliesWhileDictating = true
        let transcriber = StubAutoWarmTranscriber()
        let controller = DictationController(
            audio: audio,
            keyboardBridge: bridge,
            transcriber: transcriber,
            transcriberFactory: { transcriber },
            now: { 10_000 },
            autoPrepareOnInit: false
        )
        controller.prepareModel()
        try await settle()

        // Without explicit choice, in-app dictation ends cold.
        controller.startRecording()
        try await settle()
        XCTAssertEqual(bridge.snapshot().appDucksOtherAudio, true)
        controller.finishRecording()
        try await settle()
        XCTAssertFalse(controller.warmSession.isWarm)
        XCTAssertNil(bridge.snapshot().appDucksOtherAudio)

        // With explicit 15m choice, in-app dictation carries over into the warm window.
        bridge.warmDuration = .fifteenMinutes
        controller.refreshWarmDuration()
        controller.startRecording()
        try await settle()
        XCTAssertTrue(controller.warmSession.isWarm)
        controller.finishRecording()
        try await settle()
        XCTAssertTrue(controller.warmSession.isWarm)
        XCTAssertTrue(audio.isKeepaliveRunning)
    }
}

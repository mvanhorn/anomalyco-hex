import AVFAudio
import XCTest
@testable import HEX

private final class DuckerAudioSession: AudioSessionControlling {
    enum Call: Equatable {
        case category(AVAudioSession.Category, AVAudioSession.Mode, AVAudioSession.CategoryOptions)
        case active(Bool, AVAudioSession.SetActiveOptions)
    }

    var calls: [Call] = []
    var isOtherAudioPlaying = true
    var category: AVAudioSession.Category = .soloAmbient
    var mode: AVAudioSession.Mode = .default
    var categoryOptions: AVAudioSession.CategoryOptions = []
    var microphones: [Microphone] = []
    var currentInputs: [Microphone] = []
    var categoryErrors: [Error?] = []
    var activationErrors: [Error?] = []
    var deactivationError: Error?

    func setCategory(
        _ category: AVAudioSession.Category,
        mode: AVAudioSession.Mode,
        options: AVAudioSession.CategoryOptions
    ) throws {
        calls.append(.category(category, mode, options))
        if !categoryErrors.isEmpty, let error = categoryErrors.removeFirst() {
            throw error
        }
        self.category = category
        self.mode = mode
        self.categoryOptions = options
    }

    func prefer(_ microphone: Microphone?) throws {}

    func setActive(_ active: Bool, options: AVAudioSession.SetActiveOptions) throws {
        calls.append(.active(active, options))
        if active {
            if !activationErrors.isEmpty, let error = activationErrors.removeFirst() {
                throw error
            }
        } else if let error = deactivationError {
            throw error
        }
    }
}

final class BackgroundAudioDuckerTests: XCTestCase {
    func testVoicePromptDuckingAndRestore() {
        let session = DuckerAudioSession()
        let ducker = BackgroundAudioDucker()

        XCTAssertEqual(ducker.beginDucking(ownerID: 1, jobID: "j1", ifEnabled: true, session: session), .ducked)
        XCTAssertTrue(ducker.isDucking)
        XCTAssertEqual(session.calls, [
            .category(.playback, .voicePrompt, [.mixWithOthers, .duckOthers, .interruptSpokenAudioAndMixWithOthers]),
            .active(true, []),
        ])
        XCTAssertEqual(ducker.beginDucking(ownerID: 1, jobID: "j1", ifEnabled: true, session: session), .alreadyDucked)

        XCTAssertEqual(ducker.endDucking(ownerID: 2, jobID: "j1", session: session), .ignoredWrongOwner)
        XCTAssertEqual(ducker.endDucking(ownerID: 1, jobID: "other", session: session), .ignoredWrongOwner)
        XCTAssertTrue(ducker.isDucking)

        XCTAssertEqual(ducker.endDucking(ownerID: 1, jobID: "j1", session: session), .restored)
        XCTAssertFalse(ducker.isDucking)
        XCTAssertEqual(session.calls.last, .active(false, .notifyOthersOnDeactivation))
    }

    func testFallsBackToDefaultModeWhenVoicePromptSetCategoryOrActivateFails() {
        let err = NSError(domain: NSOSStatusErrorDomain, code: -50)

        let catSession = DuckerAudioSession()
        catSession.categoryErrors = [err, nil]
        let catDucker = BackgroundAudioDucker()
        XCTAssertEqual(catDucker.beginDucking(ownerID: 1, jobID: "j1", ifEnabled: true, session: catSession), .ducked)
        XCTAssertEqual(catSession.calls, [
            .category(.playback, .voicePrompt, [.mixWithOthers, .duckOthers, .interruptSpokenAudioAndMixWithOthers]),
            .category(.playback, .default, [.mixWithOthers, .duckOthers]),
            .active(true, []),
        ])

        let actSession = DuckerAudioSession()
        actSession.activationErrors = [err, nil]
        let actDucker = BackgroundAudioDucker()
        XCTAssertEqual(actDucker.beginDucking(ownerID: 1, jobID: "j2", ifEnabled: true, session: actSession), .ducked)
        XCTAssertEqual(actSession.calls, [
            .category(.playback, .voicePrompt, [.mixWithOthers, .duckOthers, .interruptSpokenAudioAndMixWithOthers]),
            .active(true, []),
            .category(.playback, .default, [.mixWithOthers, .duckOthers]),
            .active(true, []),
        ])
    }

    func testSkipsWhenDisabledOrNoOtherAudio() {
        let session = DuckerAudioSession()
        let ducker = BackgroundAudioDucker()

        XCTAssertEqual(ducker.beginDucking(ownerID: 1, jobID: "j1", ifEnabled: false, session: session), .skippedDisabled)
        XCTAssertTrue(session.calls.isEmpty)

        session.isOtherAudioPlaying = false
        XCTAssertEqual(ducker.beginDucking(ownerID: 1, jobID: "j1", ifEnabled: true, session: session), .skippedNoOtherAudio)
        XCTAssertTrue(session.calls.isEmpty)
    }

    func testRestorePendingRetriesWithoutClobberingNewOwner() {
        let session = DuckerAudioSession()
        let ducker = BackgroundAudioDucker()

        XCTAssertEqual(ducker.beginDucking(ownerID: 1, jobID: "j1", ifEnabled: true, session: session), .ducked)
        session.deactivationError = NSError(domain: NSOSStatusErrorDomain, code: 560_030_580)
        XCTAssertEqual(
            ducker.endDucking(ownerID: 1, jobID: "j1", session: session),
            .failed(domain: NSOSStatusErrorDomain, code: 560_030_580)
        )
        XCTAssertTrue(ducker.isRestorePending)

        session.deactivationError = nil
        XCTAssertEqual(ducker.retryPendingRestore(session: session), .restored)
        XCTAssertFalse(ducker.isRestorePending)
        XCTAssertEqual(ducker.retryPendingRestore(session: session), .notDucked)

        XCTAssertEqual(ducker.beginDucking(ownerID: 2, jobID: "j2", ifEnabled: true, session: session), .ducked)
        XCTAssertEqual(ducker.retryPendingRestore(session: session), .notDucked)
        XCTAssertTrue(ducker.isDucking)
    }
}

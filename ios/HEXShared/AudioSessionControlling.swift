import AVFAudio

/// The `AVAudioSession` calls Hex makes, so tests can check how it records and lets go.
protocol AudioSessionControlling: AnyObject {
    var isOtherAudioPlaying: Bool { get }
    var category: AVAudioSession.Category { get }
    var mode: AVAudioSession.Mode { get }
    var categoryOptions: AVAudioSession.CategoryOptions { get }
    /// The inputs the current category offers.
    var microphones: [Microphone] { get }
    /// The inputs currently active on the audio route.
    var currentInputs: [Microphone] { get }
    /// Whether the active Bluetooth input port has full-bandwidth high-quality recording enabled
    /// (`bluetoothMicrophoneExtension?.highQualityRecording.isEnabled` on iOS 26+); nil when no
    /// Bluetooth microphone extension applies.
    var isBluetoothHighQualityRecordingEnabled: Bool? { get }
    func setCategory(
        _ category: AVAudioSession.Category,
        mode: AVAudioSession.Mode,
        options: AVAudioSession.CategoryOptions
    ) throws
    /// Records from `microphone`, or from iOS's choice for nil.
    func prefer(_ microphone: Microphone?) throws
    func setActive(_ active: Bool, options: AVAudioSession.SetActiveOptions) throws
    func setAllowHapticsAndSystemSoundsDuringRecording(_ inValue: Bool) throws
    func setPrefersNoInterruptionsFromSystemAlerts(_ inValue: Bool) throws
}

extension AudioSessionControlling {
    var isBluetoothHighQualityRecordingEnabled: Bool? { nil }
    func setAllowHapticsAndSystemSoundsDuringRecording(_ inValue: Bool) throws {}
    func setPrefersNoInterruptionsFromSystemAlerts(_ inValue: Bool) throws {}
}

extension AVAudioSession: AudioSessionControlling {
    var microphones: [Microphone] {
        (availableInputs ?? []).map(Microphone.init)
    }

    var currentInputs: [Microphone] {
        currentRoute.inputs.map(Microphone.init)
    }

    var isBluetoothHighQualityRecordingEnabled: Bool? {
        guard #available(iOS 26.0, *) else { return nil }
        return currentRoute.inputs.first { $0.bluetoothMicrophoneExtension != nil }?
            .bluetoothMicrophoneExtension?.highQualityRecording.isEnabled
    }

    func prefer(_ microphone: Microphone?) throws {
        try setPreferredInput(microphone.flatMap { wanted in
            availableInputs?.first { $0.uid == wanted.uid }
        })
    }
}

/// WebKit owns the recording session and does not notify players when it deactivates.
/// Keep the pulse mixable if audio still plays, so unducking creates no fresh interruption.
/// Resuming a paused player remains that player's decision.
nonisolated enum InterruptedAudio {
    static func restoreAfterWebCapture(_ session: AudioSessionControlling, playingAtStart: Bool) throws {
        guard playingAtStart else { return }
        let options: AVAudioSession.CategoryOptions = session.isOtherAudioPlaying ? [.mixWithOthers] : []
        try session.setCategory(.playback, mode: .default, options: options)
        do {
            try session.setActive(true, options: [])
        } catch {
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            throw error
        }
        try session.setActive(false, options: .notifyOthersOnDeactivation)
    }
}

/// Ducks other apps' audio from the foreground `HEXKeyboard` process while `HEXMobile` records
/// in the background over a warm `.playAndRecord` + `.mixWithOthers` session.
///
/// iOS refuses background category/option transitions (`cannotInterruptOthers`, 560557684) and
/// deactivating/reactivating a background recording session risks killing the warm session.
/// Running a mixable `.playback` ducking assertion in foreground `HEXKeyboard` coexists with
/// `HEXMobile`'s mixable `.playAndRecord` session without ever mutating or tearing it down.
/// Never used during cold WebKit `getUserMedia` capture, and never used for `Pause media`
/// (a non-mixable keyboard session would interrupt `HEXMobile`'s own background recorder).
nonisolated final class BackgroundAudioDucker {
    enum Outcome: Equatable {
        case ducked
        case alreadyDucked
        case skippedDisabled
        case skippedNoOtherAudio
        case restored
        case notDucked
        case ignoredWrongOwner
        case failed(domain: String, code: Int)
    }

    private enum State: Equatable {
        case inactive
        case ducking(ownerID: Int, jobID: String)
        case restorePending(ownerID: Int)
    }

    private var state: State = .inactive

    var isDucking: Bool {
        if case .ducking = state { return true }
        return false
    }

    var isRestorePending: Bool {
        if case .restorePending = state { return true }
        return false
    }

    /// Activates `.playback` in `.voicePrompt` mode with `.duckOthers` and
    /// `.interruptSpokenAudioAndMixWithOthers` (intended for CarPlay attenuation and
    /// pausing/auto-resuming `.spokenAudio` podcasts while ducking music over A2DP stereo).
    /// If either `setCategory` or `setActive(true)` fails under `.voicePrompt`, falls back to
    /// `.default` + `[.mixWithOthers, .duckOthers]` and activates once more.
    private func activateDuckingSession(_ session: AudioSessionControlling) throws {
        do {
            try session.setCategory(
                .playback,
                mode: .voicePrompt,
                options: [.mixWithOthers, .duckOthers, .interruptSpokenAudioAndMixWithOthers]
            )
            try session.setActive(true, options: [])
        } catch {
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers, .duckOthers])
            try session.setActive(true, options: [])
        }
        try? session.setAllowHapticsAndSystemSoundsDuringRecording(true)
    }

    @discardableResult
    func beginDucking(
        ownerID: Int,
        jobID: String,
        ifEnabled enabled: Bool,
        session: AudioSessionControlling
    ) -> Outcome {
        switch state {
        case .ducking(let currentOwner, let currentJob):
            if currentOwner == ownerID && currentJob == jobID {
                return .alreadyDucked
            }
            if enabled {
                state = .ducking(ownerID: ownerID, jobID: jobID)
                return .ducked
            }
            return endDucking(ownerID: nil, session: session)
        case .restorePending:
            if enabled {
                do {
                    try activateDuckingSession(session)
                    state = .ducking(ownerID: ownerID, jobID: jobID)
                    return .ducked
                } catch {
                    let ns = error as NSError
                    return .failed(domain: ns.domain, code: ns.code)
                }
            }
            return endDucking(ownerID: nil, session: session)
        case .inactive:
            guard enabled else { return .skippedDisabled }
            guard session.isOtherAudioPlaying else { return .skippedNoOtherAudio }
            do {
                try activateDuckingSession(session)
                state = .ducking(ownerID: ownerID, jobID: jobID)
                return .ducked
            } catch {
                let ns = error as NSError
                return .failed(domain: ns.domain, code: ns.code)
            }
        }
    }

    /// Pass `ownerID: nil` for process-wide defensive cleanup (e.g. before local WebKit capture
    /// or loss of Full Access). Otherwise only releases when `ownerID` (and optional `jobID`)
    /// matches the current holder.
    @discardableResult
    func endDucking(
        ownerID: Int?,
        jobID: String? = nil,
        session: AudioSessionControlling
    ) -> Outcome {
        let owningController: Int
        switch state {
        case .inactive:
            return .notDucked
        case .ducking(let currentOwner, let currentJob):
            if let ownerID {
                guard ownerID == currentOwner, jobID == nil || jobID == currentJob else {
                    return .ignoredWrongOwner
                }
            }
            owningController = currentOwner
        case .restorePending(let currentOwner):
            if let ownerID, ownerID != currentOwner {
                return .ignoredWrongOwner
            }
            owningController = currentOwner
        }

        do {
            try session.setActive(false, options: .notifyOthersOnDeactivation)
            state = .inactive
            return .restored
        } catch {
            state = .restorePending(ownerID: owningController)
            let ns = error as NSError
            return .failed(domain: ns.domain, code: ns.code)
        }
    }

    /// Retries deactivation only while in `.restorePending`, so deferred poll/hide retries
    /// can never unduck a newer active `.ducking` owner.
    @discardableResult
    func retryPendingRestore(session: AudioSessionControlling) -> Outcome {
        guard case .restorePending = state else { return .notDucked }
        return endDucking(ownerID: nil, session: session)
    }
}

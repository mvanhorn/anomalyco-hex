import UIKit

@MainActor
extension KeyboardViewController {
    /// Cap retries per recording job if `AVAudioSession.setActive(true)` keeps failing on a
    /// broken route, while still recovering immediately on transient activation failures.
    private static let maxWarmDuckActivationFailuresPerJob = 4
    /// Process-wide per-job failure and in-flight counts so hiding, retiring, or replacing the
    /// keyboard cannot bypass the retry cap or overlap an in-flight activation for the same job.
    private static var warmDuckAttempts: (jobID: String, failures: Int, inFlight: Int)?

    /// Cross-controller guard: if this or an earlier keyboard instance already sent `.stop` or
    /// `.cancel` for `jobID`, never activate or hold ducking while waiting for Hex to acknowledge.
    private func isJobEndedByBridgeCommand(_ jobID: String) -> Bool {
        guard let command = bridge.latestCommand(), command.jobID == jobID else { return false }
        return command.kind == .stop || command.kind == .cancel
    }

    private func beginTrackedWarmDucking(jobID: String) {
        warmDuckAttemptToken &+= 1
        let token = warmDuckAttemptToken
        activeWarmDuckJobID = jobID
        let previous = Self.warmDuckAttempts?.jobID == jobID ? Self.warmDuckAttempts : nil
        Self.warmDuckAttempts = (
            jobID: jobID,
            failures: previous?.failures ?? 0,
            inFlight: (previous?.inFlight ?? 0) + 1
        )
        KeyboardLocalDictation.beginWarmDucking(ownerID: keyboardID, jobID: jobID) { [weak self] outcome in
            // Always settle the shared per-job attempt counters even if the initiating controller
            // was hidden, retired, or deallocated before the audio queue finished.
            if var tracked = KeyboardViewController.warmDuckAttempts, tracked.jobID == jobID {
                tracked.inFlight = max(0, tracked.inFlight - 1)
                switch outcome {
                case .failed:
                    tracked.failures += 1
                    KeyboardViewController.warmDuckAttempts = tracked
                case .ducked, .alreadyDucked:
                    tracked.failures = 0
                    KeyboardViewController.warmDuckAttempts = tracked.inFlight > 0 ? tracked : nil
                case .skippedDisabled, .skippedNoOtherAudio, .restored, .notDucked, .ignoredWrongOwner:
                    KeyboardViewController.warmDuckAttempts = (tracked.failures > 0 || tracked.inFlight > 0) ? tracked : nil
                }
            }
            guard let self, self.warmDuckAttemptToken == token else { return }
            switch outcome {
            case .failed, .skippedDisabled:
                if self.activeWarmDuckJobID == jobID {
                    self.activeWarmDuckJobID = nil
                }
            case .ducked, .alreadyDucked, .skippedNoOtherAudio, .restored, .notDucked, .ignoredWrongOwner:
                break
            }
        }
    }

    private func canAttemptWarmDucking(for jobID: String) -> Bool {
        guard let tracked = Self.warmDuckAttempts, tracked.jobID == jobID else { return true }
        return tracked.inFlight == 0 && tracked.failures < Self.maxWarmDuckActivationFailuresPerJob
    }

    /// Synchronizes foreground keyboard `.duckOthers` audio ducking against `HEXMobile`'s live
    /// warm recording state. Waits for `state == .recording` before activating so foreground
    /// `AVAudioSession.setActive(true)` never races with background `stopKeepalive()` ->
    /// `AVAudioRecorder.record()`, skips ducking whenever `HEXMobile` itself already applied
    /// `While dictating` (`appDucksOtherAudio == true`), retries transient activation failures,
    /// and attaches ducking when returning from Hex while `HEXMobile` records in the background.
    func syncWarmDucking(effectiveAppSnapshot: KeyboardSnapshot, now: TimeInterval) {
        if let duckJobID = activeWarmDuckJobID {
            let pendingStartMatches = viewModel.pendingCommand?.kind == .start && viewModel.pendingCommand?.jobID == duckJobID
            let activeWarmMatches = (effectiveAppSnapshot.state == .starting || effectiveAppSnapshot.state == .recording)
                && effectiveAppSnapshot.jobID == duckJobID
            let appHandlesDucking = effectiveAppSnapshot.appDucksOtherAudio == true
            if !isShown || localDictation.isActive || appHandlesDucking || isJobEndedByBridgeCommand(duckJobID)
                || (!pendingStartMatches && !activeWarmMatches) {
                endWarmDuckingIfRequested()
            }
            return
        }

        if let pending = pendingWarmDuck {
            if !isShown || localDictation.isActive || isJobEndedByBridgeCommand(pending.jobID)
                || effectiveAppSnapshot.appDucksOtherAudio == true {
                pendingWarmDuck = nil
                KeyboardLocalDictation.retryWarmDuckRestoreIfNeeded()
                return
            }
            if effectiveAppSnapshot.state == .recording, effectiveAppSnapshot.jobID == pending.jobID {
                if WhileDictatingAudioSettings().behavior == .lowerAudio {
                    pendingWarmDuck = nil
                    if canAttemptWarmDucking(for: pending.jobID) {
                        beginTrackedWarmDucking(jobID: pending.jobID)
                    }
                } else {
                    pendingWarmDuck = nil
                    KeyboardLocalDictation.retryWarmDuckRestoreIfNeeded()
                }
                return
            }
            let stillPendingStart = viewModel.pendingCommand?.kind == .start && viewModel.pendingCommand?.jobID == pending.jobID
            let appStartingJob = effectiveAppSnapshot.state == .starting && effectiveAppSnapshot.jobID == pending.jobID
            if !stillPendingStart && !appStartingJob {
                pendingWarmDuck = nil
            } else if now - pending.sentAt > KeyboardLaunchRequest.handoffWindow {
                pendingWarmDuck = nil
            } else {
                return
            }
        }

        if isShown,
           !localDictation.isActive,
           effectiveAppSnapshot.appDucksOtherAudio != true,
           WhileDictatingAudioSettings().behavior == .lowerAudio,
           effectiveAppSnapshot.state == .recording,
           let liveJobID = effectiveAppSnapshot.jobID,
           !liveJobID.isEmpty,
           !isJobEndedByBridgeCommand(liveJobID),
           canAttemptWarmDucking(for: liveJobID) {
            beginTrackedWarmDucking(jobID: liveJobID)
            return
        }

        KeyboardLocalDictation.retryWarmDuckRestoreIfNeeded()
    }

    func endWarmDuckingIfRequested() {
        pendingWarmDuck = nil
        warmDuckAttemptToken &+= 1
        guard let duckJobID = activeWarmDuckJobID else { return }
        activeWarmDuckJobID = nil
        KeyboardLocalDictation.endWarmDucking(ownerID: keyboardID, jobID: duckJobID)
    }
}

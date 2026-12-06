import Foundation

extension DictationController {
    /// Keep mic warm's default follows the keyboard (`KeyboardBridge.warmDuration`): read again
    /// as Hex comes back and as the keyboard opens it. Where it becomes Off, an idle warm
    /// session ends.
    func refreshWarmDuration() {
        guard !OnboardingFixture.isSnapshot else { return }
        let current = keyboardBridge.warmDuration
        guard current != warmDuration else { return }
        warmDuration = current
        if current == .off, keyboardSessionEnabled, phase == .ready {
            endWarmSession()
        }
    }

    /// Arms the warm session when Hex opens or returns to the foreground, strictly for users who
    /// explicitly stored a non-Off Keep mic warm duration and already granted microphone access.
    /// Never prompts for permission, never runs under snapshot fixtures, and respects an explicit
    /// Turn off (`suppressedAutomaticWarmUntilForeground`) until the next background return.
    func reconcileAutomaticWarmSessionOnForeground() {
        guard !OnboardingFixture.isSnapshot else { return }
        guard keyboardBridge.hasExplicitWarmDuration else {
            wantsAutomaticWarmSession = false
            return
        }
        guard !suppressedAutomaticWarmUntilForeground, !isInBackground, !warmSession.isWarm else {
            return
        }
        guard audio.isRecordPermissionGranted else {
            wantsAutomaticWarmSession = false
            return
        }
        wantsAutomaticWarmSession = true
        guard phase == .ready, pendingHandoff == nil else { return }
        requestWarmSession(automatic: true)
    }

    /// Completes an opportunistic foreground warm once launch model preparation finishes.
    func completePendingAutomaticWarmIfReady() {
        guard wantsAutomaticWarmSession else { return }
        guard !OnboardingFixture.isSnapshot,
              keyboardBridge.hasExplicitWarmDuration,
              !suppressedAutomaticWarmUntilForeground,
              !isInBackground,
              !warmSession.isWarm,
              phase == .ready,
              pendingHandoff == nil,
              audio.isRecordPermissionGranted else {
            if !keyboardBridge.hasExplicitWarmDuration || suppressedAutomaticWarmUntilForeground || !audio.isRecordPermissionGranted {
                wantsAutomaticWarmSession = false
            }
            return
        }
        requestWarmSession(automatic: true)
    }

    /// Always visible: users can choose seamless keyboard audio with the orange mic indicator.
    var showsKeepMicWarm: Bool { true }
}

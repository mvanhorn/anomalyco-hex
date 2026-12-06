import Foundation

/// Desktop's RecordingAudioBehavior labels. Foreground HEXMobile captures apply all choices
/// directly; during background warm keyboard dictation, Lower audio is asserted by foreground
/// HEXKeyboard (`BackgroundAudioDucker`) while HEXMobile keeps its mixable warm session invariant.
/// Cold in-keyboard WebKit capture never asserts ducking.
nonisolated enum WhileDictatingAudioBehavior: String, CaseIterable, Sendable {
    case doNothing = "do-nothing"
    case lowerAudio = "lower-audio"
    case pauseMedia = "pause-media"

    var label: String {
        switch self {
        case .doNothing: String(localized: "Do nothing")
        case .lowerAudio: String(localized: "Lower audio")
        case .pauseMedia: String(localized: "Pause media")
        }
    }
}

/// Labs › Dictation › While dictating. Reading an absent or unknown value writes nothing.
nonisolated struct WhileDictatingAudioSettings {
    static let behaviorKey = "experiments.whileDictating"
    static let launchArgument = "--experiment-while-dictating"
    private let defaults: UserDefaults?

    init(defaults: UserDefaults? = KeyboardBridge.sharedDefaults) {
        self.defaults = defaults
    }

    var behavior: WhileDictatingAudioBehavior {
        get {
            defaults?.string(forKey: Self.behaviorKey)
                .flatMap(WhileDictatingAudioBehavior.init(rawValue:)) ?? .doNothing
        }
        nonmutating set { defaults?.set(newValue.rawValue, forKey: Self.behaviorKey) }
    }

    func applyLaunchArguments(_ arguments: [String] = ProcessInfo.processInfo.arguments) {
        guard let index = arguments.firstIndex(of: Self.launchArgument),
              arguments.indices.contains(index + 1),
              let value = WhileDictatingAudioBehavior(rawValue: arguments[index + 1]) else { return }
        behavior = value
    }
}

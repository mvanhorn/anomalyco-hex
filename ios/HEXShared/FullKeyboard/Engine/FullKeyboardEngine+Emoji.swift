import Foundation

/// An emoji picked from the strip (`KeyboardSuggestion.Kind.emoji`).
@MainActor
extension FullKeyboardEngine {
    /// Types `suggestion`'s emoji with its own space, as any suggestion: in place of the word
    /// being typed ("smile" → 😊, `FullKeyboardView.withTypedWordEmoji`), after a finished word
    /// ("pizza " / "Lol. " → "pizza 🍕 "), or right after a dictation ("Lol" → "Lol 😂 ").
    /// Explicit `emojiInsertion` modes verify the source word is still at the cursor so stale
    /// queued taps are swallowed instead of corrupting newly typed text. A word it took the
    /// place of comes back as an autocorrection's does (`offeringRevert`). Learn how I type
    /// learns nothing from it, neither a typing fix nor the taps (`TypingJournal`, `AdaptiveTouch`).
    func acceptEmoji(_ suggestion: KeyboardSuggestion) {
        let deletedToken: String?
        switch suggestion.emojiInsertion {
        case .replaceWord(let source):
            guard let token = AutocorrectEngine.currentToken(in: stripBefore),
                  EmojiText.fold(token) == source else { return }
            deletedToken = token
        case .appendAfterWord(let source):
            guard EmojiSuggester.finishedWord(before: stripBefore) == source else { return }
            if spacePending { typeHeldSpace(before: suggestion) }
            deletedToken = nil
        case .appendAfterDictation(let fallbackLeadingSpace):
            deletedToken = nil
            let liveBefore = typingContext ?? textBefore
            let needsLeadingSpace = liveBefore.flatMap(\.last).map { !$0.isWhitespace } ?? fallbackLeadingSpace
            if needsLeadingSpace {
                typingLog?.edit("insert", [
                    TypingLogField("inserted", .string(" ")),
                    TypingLogField("src", .string("dictation_emoji_space")),
                ])
                rememberTypingContext(before: typingContext, inserted: " ")
                withOwnEdit { target.insertText(" ") }
            }
        case nil:
            if spacePending { typeHeldSpace(before: suggestion) }
            deletedToken = AutocorrectEngine.currentToken(in: typingContext)
        }

        typingLog?.edit("suggestion", [
            TypingLogField("slot", suggestions.firstIndex(of: suggestion).map { .int($0) } ?? .null),
            TypingLogField("text", .string(suggestion.displayText)),
            TypingLogField("deleted", .string(deletedToken ?? "")),
            TypingLogField("inserted", .string(suggestion.replacement + " ")),
            TypingLogField("candidates", TypingLogger.candidates(suggestions)),
        ])
        journal?.didFinish(word: nil)
        adaptiveTouch?.forget()
        if let deletedToken {
            rememberShadowDelete(before: typingContext, count: deletedToken.count)
            withOwnEdit {
                for _ in 0..<deletedToken.count {
                    target.deleteBackward()
                }
            }
        }
        insertPicked(suggestion.replacement)
        if let deletedToken {
            recordCorrection(original: deletedToken, corrected: suggestion.replacement, ending: " ", changes: [])
        }
    }
}

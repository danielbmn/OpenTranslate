import Foundation

/// Which pane is listened to (Whisper) vs shown as translation output.
enum ConversationDirection: Equatable {
    /// Listen to top / source language; translate to bottom / target.
    case listeningDown
    /// Listen to bottom / target language; translate to top / source.
    case listeningUp
}

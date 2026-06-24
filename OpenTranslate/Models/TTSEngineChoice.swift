import Foundation

enum TTSEngineChoice: String, CaseIterable, Identifiable {
    private static let storageKey = "ttsEngineChoice"

    case system
    case neural

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .system: return "Apple premium voice"
        case .neural: return "Neural Voice"
        }
    }

    static var stored: TTSEngineChoice {
        guard let raw = UserDefaults.standard.string(forKey: storageKey),
              let choice = TTSEngineChoice(rawValue: raw) else {
            return .system
        }
        return choice
    }

    func store() {
        UserDefaults.standard.set(rawValue, forKey: Self.storageKey)
    }
}

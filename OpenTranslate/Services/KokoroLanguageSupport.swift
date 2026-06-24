import Foundation
import KokoroSwift

enum KokoroLanguageSupport {
    struct Profile: Equatable {
        let voiceStyleKey: String
        let kokoroLanguage: Language
    }

    static func profile(for language: TargetLanguage) -> Profile? {
        switch language {
        case .english:
            return Profile(voiceStyleKey: "af_alloy.npy", kokoroLanguage: .enUS)
        case .spanish:
            return Profile(voiceStyleKey: "ef_dora.npy", kokoroLanguage: .es)
        case .french:
            return Profile(voiceStyleKey: "ff_siwis.npy", kokoroLanguage: .fr)
        case .italian:
            return Profile(voiceStyleKey: "if_sara.npy", kokoroLanguage: .it)
        case .portuguese:
            return Profile(voiceStyleKey: "pf_dora.npy", kokoroLanguage: .pt)
        case .japanese:
            return Profile(voiceStyleKey: "jf_alpha.npy", kokoroLanguage: .ja)
        case .chinese:
            return Profile(voiceStyleKey: "zf_xiaobei.npy", kokoroLanguage: .zh)
        case .german, .korean:
            return nil
        }
    }

    static func supportsNeuralVoice(_ language: TargetLanguage) -> Bool {
        profile(for: language) != nil
    }
}

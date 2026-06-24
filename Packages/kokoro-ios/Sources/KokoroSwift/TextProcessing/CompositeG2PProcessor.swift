//
//  KokoroSwift
//
import Foundation
import MLXUtilsLibrary

/// Routes G2P to Misaki for English and eSpeak NG for all other Kokoro languages.
final class CompositeG2PProcessor: G2PProcessor {
  private var misaki: MisakiG2PProcessor?
  private var espeak: eSpeakNGG2PProcessor?
  private var activeProcessor: G2PProcessor?

  init() throws {
#if canImport(MisakiSwift)
    misaki = MisakiG2PProcessor()
#endif
#if canImport(eSpeakNGLib)
    espeak = eSpeakNGG2PProcessor()
#endif
    guard misaki != nil || espeak != nil else {
      throw G2PFactory.G2PError.noSuchEngine
    }
  }

  func setLanguage(_ language: Language) throws {
    switch language {
    case .enUS, .enGB:
      guard let misaki else { throw G2PProcessorError.unsupportedLanguage }
      try misaki.setLanguage(language)
      activeProcessor = misaki
    case .none:
      activeProcessor = nil
    default:
      guard let espeak else { throw G2PProcessorError.unsupportedLanguage }
      try espeak.setLanguage(language)
      activeProcessor = espeak
    }
  }

  func process(input: String) throws -> (String, [MToken]?) {
    guard let activeProcessor else {
      throw G2PProcessorError.processorNotInitialized
    }
    return try activeProcessor.process(input: input)
  }
}

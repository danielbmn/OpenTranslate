//
//  Kokoro-tts-lib
//
import Foundation

/// Supported languages for text-to-speech synthesis.
/// This enum defines the available language variants that can be used with the Kokoro TTS engine.
public enum Language: String, CaseIterable {
  /// No language specified or language-independent processing.
  case none = ""
  /// US English (American English).
  case enUS = "en-us"
  /// GB English (British English).
  case enGB = "en-gb"
  /// Spanish.
  case es = "es"
  /// French.
  case fr = "fr-fr"
  /// Hindi.
  case hi = "hi"
  /// Italian.
  case it = "it"
  /// Brazilian Portuguese.
  case pt = "pt-br"
  /// Japanese.
  case ja = "ja"
  /// Mandarin Chinese.
  case zh = "zh"
}

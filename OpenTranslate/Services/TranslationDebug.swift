import Foundation

/// Verbose console tracing for Apple Translation session lifecycle (filter Xcode console with `TranslationDBG`).
enum TranslationDebug {
    static let prefix = "[TranslationDBG]"

    static func log(_ message: String, function: String = #function) {
        print("\(prefix) \(function) — \(message)")
    }

    static func logState(
        _ context: String,
        direction: String,
        recording: Bool,
        rebindInFlight: Bool,
        pairSource: String,
        pairTarget: String,
        pairKey: String,
        attachedKey: String?,
        preparedKey: String?,
        isReady: Bool,
        isPreparing: Bool,
        needsProbe: Bool,
        hasConfig: Bool,
        hasContinuation: Bool,
        pendingPass: Bool,
        passRunning: Bool,
        executing: Bool,
        epoch: Int,
        reconcileGen: Int,
        hostActive: Bool,
        sameLanguage: Bool,
        confirmedChars: Int,
        liveChars: Int,
        snapshotChars: Int,
        lastSnapshotChars: Int,
        snapshotPreview: String,
        error: String?
    ) {
        print("""
        \(prefix) ── state @ \(context) ──
          direction=\(direction) recording=\(recording) rebind=\(rebindInFlight)
          pair=\(pairSource)->\(pairTarget) key=\(pairKey)
          attached=\(attachedKey ?? "nil") prepared=\(preparedKey ?? "nil")
          ready=\(isReady) preparing=\(isPreparing) needsProbe=\(needsProbe)
          config=\(hasConfig) continuation=\(hasContinuation) pendingPass=\(pendingPass)
          passRunning=\(passRunning) executing=\(executing) epoch=\(epoch) reconcileGen=\(reconcileGen)
          hostActive=\(hostActive) sameLang=\(sameLanguage)
          confirmed=\(confirmedChars)ch live=\(liveChars)ch snap=\(snapshotChars)ch lastSnap=\(lastSnapshotChars)ch
          snapPreview="\(snapshotPreview)"
          error=\(error ?? "nil")
        """)
    }
}

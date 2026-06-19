import AVFoundation

enum AudioRouteHelper {
    static var isHeadphonesConnected: Bool {
        AVAudioSession.sharedInstance().currentRoute.outputs.contains { output in
            switch output.portType {
            case .headphones, .bluetoothA2DP, .bluetoothHFP, .bluetoothLE, .airPlay, .carAudio:
                return true
            default:
                return false
            }
        }
    }
}

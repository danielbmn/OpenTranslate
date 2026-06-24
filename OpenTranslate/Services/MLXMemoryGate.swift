import MLX

enum MLXMemoryGate {
    private static let whisperMemoryLimit = 500 * 1024 * 1024
    private static let whisperCacheLimit = 50 * 1024 * 1024

    private static var savedMemoryLimit: Int?
    private static var savedCacheLimit: Int?
    private static var kokoroResident = false

    /// KokoroTestApp never overrides MLX limits at launch — use device defaults for Kokoro.
    static func configureAtLaunch() { }

    /// Mark Kokoro weights as resident so recording does not clamp MLX and evict them.
    static func setKokoroResident(_ resident: Bool) {
        kokoroResident = resident
    }

    static var isKokoroResident: Bool { kokoroResident }

    /// Tighten MLX GPU budget only while Whisper uses the GPU fallback path.
    /// Skipped while Kokoro is resident (ANE Whisper + GPU Kokoro is the intended split).
    static func apply(whisperActive: Bool) {
        if kokoroResident { return }

        if savedMemoryLimit == nil {
            savedMemoryLimit = GPU.memoryLimit
            savedCacheLimit = GPU.cacheLimit
        }

        if whisperActive {
            GPU.set(cacheLimit: whisperCacheLimit)
            GPU.set(memoryLimit: whisperMemoryLimit)
        } else if let savedMemoryLimit, let savedCacheLimit {
            GPU.set(memoryLimit: savedMemoryLimit)
            GPU.set(cacheLimit: savedCacheLimit)
            GPU.clearCache()
        }
    }

    /// Drop transient MLX allocations without evicting loaded model weights.
    static func softMemoryPressure() {
        GPU.clearCache()
    }

    /// Drop cached tensors before Kokoro; keep MLX device-default memory limits (TestApp-aligned).
    static func prepareForKokoro() {
        softMemoryPressure()
    }
}

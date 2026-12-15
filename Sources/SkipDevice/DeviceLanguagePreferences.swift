// Copyright 2025-2026 Skip
#if !SKIP_BRIDGE
import Foundation

/// Provides the device's ordered language preferences across Apple and Android platforms.
public final class DeviceLanguagePreferences {
    private init() {
    }

    /// BCP-47 language tags ordered from most to least preferred.
    public static var current: [String] {
        Locale.preferredLanguages
    }
}
#endif

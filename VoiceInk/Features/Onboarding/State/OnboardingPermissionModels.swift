import SwiftUI

enum OnboardingStage: String, CaseIterable {
    case permissions
    case microphone
    case model
    case api
    case experience
    case contextAwareness
    case trust

    var systemImage: String {
        switch self {
        case .permissions:
            return "lock.shield"
        case .microphone:
            return "mic"
        case .model:
            return "captions.bubble"
        case .api:
            return "checkmark.seal"
        case .experience:
            return "square.grid.2x2.fill"
        case .contextAwareness:
            return "slider.horizontal.3"
        case .trust:
            return "lock.shield"
        }
    }

    var title: String {
        switch self {
        case .permissions:
            return String(localized: "Allow Permissions")
        case .microphone:
            return String(localized: "Choose Microphone")
        case .model:
            return String(localized: "Configure Transcription Model")
        case .api:
            return String(localized: "Verify API Key")
        case .experience:
            return String(localized: "Experience Yap")
        case .contextAwareness:
            return String(localized: "Yap is Context-Aware")
        case .trust:
            return String(localized: "Privacy Starts Here")
        }
    }

    var subtitle: String {
        switch self {
        case .permissions:
            return String(localized: "Allow Microphone and Accessibility to continue. Screen Recording is optional for dictation.", table: "PermissionCopy")
        case .microphone:
            return String(localized: "Pick the microphone Yap should use for recordings.")
        case .model:
            return String(localized: "Run OpenAI's Whisper model on this Mac, use your own OpenRouter or other provider key, or Yap Cloud if you'd rather not get a key.")
        case .api:
            return String(
                localized:
                    "Yap uses LLMs to enhance transcripts and perform AI actions. Set up an API key before continuing."
            )
        case .experience:
            return String(localized: "Try a few short samples and see how Yap works before you start.")
        case .contextAwareness:
            return String(
                localized: "Yap can select the right mode from the app you are using and the rules you configure.")
        case .trust:
            return String(localized: "Yap saves history on this Mac. Cloud processing sends audio or text to your chosen services.", table: "PrivacyCopy")
        }
    }
}

enum OnboardingPermissionKind: String, CaseIterable, Identifiable {
    case microphone
    case accessibility
    case screenRecording

    var id: String { rawValue }

    static var required: [OnboardingPermissionKind] {
        [.microphone, .accessibility]
    }

    var isRequired: Bool {
        Self.required.contains(self)
    }

    var descriptor: OnboardingPermissionDescriptor {
        switch self {
        case .microphone:
            return OnboardingPermissionDescriptor(
                title: String(localized: "Microphone"),
                subtitle: String(localized: "Yap uses your microphone to capture your voice.")
            )

        case .accessibility:
            return OnboardingPermissionDescriptor(
                title: ControlPermission.settingsName,
                subtitle: String(localized: "Yap uses Accessibility to type transcriptions directly into any app.")
            )

        case .screenRecording:
            return OnboardingPermissionDescriptor(
                title: String(localized: "Screen Recording (optional)", table: "PermissionCopy"),
                subtitle: String(
                    localized: "Used for screen context and meeting audio from other apps. You can allow it later in Settings.", table: "PermissionCopy")
            )
        }
    }
}

struct OnboardingPermissionDescriptor {
    let title: String
    let subtitle: String
}

enum OnboardingPermissionStatus: Equatable {
    case granted
    case needsAccess
    /// Granted for chosen apps only, which isn't enough (macOS 27.3 and later).
    case limited
    case denied
    case restricted
    case unknown

    var isGranted: Bool {
        self == .granted
    }

    var requiresSettings: Bool {
        self == .denied || self == .restricted || self == .limited
    }

    var label: String {
        switch self {
        case .granted:
            return String(localized: "Granted")
        case .needsAccess:
            return String(localized: "Needs access")
        case .limited:
            return String(localized: "Limited")
        case .denied:
            return String(localized: "Denied")
        case .restricted:
            return String(localized: "Restricted")
        case .unknown:
            return String(localized: "Unknown")
        }
    }

    var color: Color {
        switch self {
        case .granted:
            return AppTheme.Text.secondary
        case .needsAccess:
            return AppTheme.Text.secondary
        case .denied, .restricted, .limited:
            return AppTheme.Status.error
        case .unknown:
            return AppTheme.Text.secondary
        }
    }
}

enum PrivacySettingsPane {
    case microphone
    case accessibility
    case screenRecording

    var urlString: String {
        switch self {
        case .microphone:
            return "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
        case .accessibility:
            return "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        case .screenRecording:
            return "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        }
    }

    func open() {
        guard let url = URL(string: urlString) else { return }
        NSWorkspace.shared.open(url)
    }
}

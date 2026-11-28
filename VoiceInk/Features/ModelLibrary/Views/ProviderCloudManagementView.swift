import AppKit
import SwiftUI

struct CloudProviderManagementView: View {
    let selectedProviderID: String?
    let onSelectProvider: (ProviderDescriptor) -> Void

    private var providerDescriptors: [ProviderDescriptor] {
        let enhancementProviders: [AIProvider] = [
            .openAI,
            .openRouter,
            .anthropic,
            .gemini,
            .groq,
            .mistral,
            .cerebras,
        ]

        var descriptors = enhancementProviders.map { aiProvider in
            ProviderDescriptor(
                displayName: aiProvider.rawValue,
                providerKey: aiProvider.rawValue,
                aiProvider: aiProvider,
                cloudProvider: matchingCloudProvider(for: aiProvider)
            )
        }

        // Yap Cloud has no key to paste: its row (YapCloudProviderRow) opens its own page.
        for cloudProvider in CloudProviderRegistry.allProviders where cloudProvider.modelProvider != .yapCloud {
            let alreadyIncluded = descriptors.contains {
                $0.providerKey.caseInsensitiveCompare(cloudProvider.providerKey) == .orderedSame
            }
            guard !alreadyIncluded else { continue }

            descriptors.append(
                ProviderDescriptor(
                    displayName: cloudProvider.providerKey,
                    providerKey: cloudProvider.providerKey,
                    aiProvider: nil,
                    cloudProvider: cloudProvider
                )
            )
        }

        let preferredOrder = [
            "Groq", "Cerebras", "Gemini", "OpenAI", "OpenRouter", "Anthropic", "Mistral",
            "Deepgram", "ElevenLabs", "Soniox", "Speechmatics", "AssemblyAI", "xAI", "Cartesia", "Zoom Scribe",
        ]

        return descriptors.sorted { first, second in
            let firstIndex = preferredOrder.firstIndex(of: first.displayName) ?? Int.max
            let secondIndex = preferredOrder.firstIndex(of: second.displayName) ?? Int.max
            if firstIndex != secondIndex { return firstIndex < secondIndex }
            return first.displayName < second.displayName
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.x3) {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.x1) {
                Text("Cloud Providers")
                    .font(AppTheme.font(.headline, .semibold))
                Text("Cloud providers process audio and text under their own privacy policies.")
                    .foregroundStyle(.secondary)
                    .font(AppTheme.font(.caption))
            }

            YapCloudProviderRow()

            ForEach(providerDescriptors) { descriptor in
                ProviderListRow(
                    descriptor: descriptor,
                    isSelected: selectedProviderID == descriptor.id,
                    onSelect: {
                        onSelectProvider(descriptor)
                    }
                )
            }
        }
    }

    private func matchingCloudProvider(for aiProvider: AIProvider) -> (any CloudProvider)? {
        CloudProviderRegistry.allProviders.first {
            $0.providerKey.caseInsensitiveCompare(aiProvider.rawValue) == .orderedSame
        }
    }
}

struct ProviderDescriptor: Identifiable {
    let displayName: String
    let providerKey: String
    let aiProvider: AIProvider?
    let cloudProvider: (any CloudProvider)?

    var id: String { providerKey }

    var transcriptionModels: [CloudModel] {
        cloudProvider?.models ?? []
    }

    var hasTranscription: Bool {
        !transcriptionModels.isEmpty || cloudProvider?.modelProvider == .openRouter
    }

    var hasEnhancement: Bool {
        aiProvider != nil
    }

    var brandAssetName: String? {
        switch providerKey.lowercased() {
        case "openai":
            return "provider-openai"
        case "openrouter":
            return "provider-openrouter"
        case "anthropic":
            return "provider-anthropic"
        case "gemini":
            return "provider-gemini"
        case "groq":
            return "provider-groq"
        case "mistral":
            return "provider-mistral"
        case "cerebras":
            return "provider-cerebras"
        case "deepgram":
            return "provider-deepgram"
        case "elevenlabs":
            return "provider-elevenlabs"
        case "soniox":
            return "provider-soniox"
        case "speechmatics":
            return "provider-speechmatics"
        case "assemblyai":
            return "provider-assemblyai"
        case "xai":
            return "provider-xai"
        case "cartesia":
            return "provider-cartesia"
        case "zoom scribe":
            return "provider-zoomscribe"
        default:
            return nil
        }
    }

    var apiConsoleURL: URL? {
        switch providerKey.lowercased() {
        case "groq":
            return URL(string: "https://console.groq.com/keys")
        case "cerebras":
            return URL(string: "https://cloud.cerebras.ai/platform")
        case "gemini":
            return URL(string: "https://aistudio.google.com/app/apikey")
        case "openai":
            return URL(string: "https://platform.openai.com/api-keys")
        case "openrouter":
            return URL(string: "https://openrouter.ai/keys")
        case "anthropic":
            return URL(string: "https://console.anthropic.com/settings/keys")
        case "mistral":
            return URL(string: "https://console.mistral.ai/api-keys/")
        case "deepgram":
            return URL(string: "https://console.deepgram.com/project/keys")
        case "elevenlabs":
            return URL(string: "https://elevenlabs.io/app/settings/api-keys")
        case "soniox":
            return URL(string: "https://console.soniox.com/api-keys")
        case "speechmatics":
            return URL(string: "https://console.speechmatics.com/")
        case "assemblyai":
            return URL(string: "https://www.assemblyai.com/dashboard/signup")
        case "xai":
            return URL(string: "https://console.x.ai/")
        case "cartesia":
            return URL(string: "https://play.cartesia.ai/keys")
        case "zoom scribe":
            return URL(string: "https://zoom.ai/")
        default:
            return nil
        }
    }
}

private struct ProviderListRow: View {
    @EnvironmentObject private var aiService: AIService
    @EnvironmentObject private var transcriptionModelManager: TranscriptionModelManager

    let descriptor: ProviderDescriptor
    let isSelected: Bool
    let onSelect: () -> Void

    private var isConfigured: Bool {
        APIKeyManager.shared.hasAPIKey(forProvider: descriptor.providerKey)
    }

    private var statusText: LocalizedStringKey {
        isConfigured ? "Connected" : "Not connected"
    }

    private var statusColor: Color {
        isConfigured ? AppTheme.Status.positive : .secondary
    }

    private var iconName: String {
        if descriptor.hasTranscription && descriptor.hasEnhancement { return "rectangle.2.swap" }
        if descriptor.hasTranscription { return "captions.bubble.fill" }
        return "sparkles"
    }

    private var capabilitySummary: String {
        var parts: [String] = []

        let transcriptionCount = descriptor.transcriptionModels.count
        if descriptor.hasTranscription {
            parts.append(
                transcriptionCount == 0
                    ? String(localized: "Transcription")
                    : transcriptionModelCountText(transcriptionCount)
            )
        }

        if let provider = descriptor.aiProvider {
            let enhancementCount = aiService.availableModels(for: provider).count
            parts.append(enhancementModelCountText(enhancementCount))
        }

        return parts.joined(separator: " · ")
    }

    private func transcriptionModelCountText(_ count: Int) -> String {
        String.localizedStringWithFormat(
            NSLocalizedString(
                "%lld Transcription models", comment: "Number of transcription models available for a provider."),
            Int64(count)
        )
    }

    private func enhancementModelCountText(_ count: Int) -> String {
        String.localizedStringWithFormat(
            NSLocalizedString(
                "%lld Enhancement models", comment: "Number of enhancement models available for a provider."),
            Int64(count)
        )
    }

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: AppTheme.Spacing.x3) {
                ProviderBrandIcon(
                    descriptor: descriptor,
                    fallbackSystemImage: iconName,
                    isSelected: isSelected,
                    size: 28,
                    iconSize: 15
                )

                VStack(alignment: .leading, spacing: AppTheme.Spacing.x1) {
                    Text(descriptor.displayName)
                        .font(AppTheme.font(.body, .semibold))
                        .foregroundStyle(.primary)

                    Text(capabilitySummary)
                        .font(AppTheme.font(.caption))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                ProviderStatusBadge(title: statusText, color: statusColor)

                Image(yapIcon: "chevron.right")
                    .font(AppTheme.font(.footnote, .semibold))
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
            .padding(AppTheme.Spacing.x4)
        }
        .buttonStyle(.plain)
        .background(ProviderSurface(isActive: isSelected, cornerRadius: AppTheme.Radius.control))
    }

}

/// Yap Cloud in the provider list, next to the others. It has an account instead of a key, so the row opens the
/// Yap Cloud page (sign in, add funds, charges, devices) instead of the key panel. No balance here: it shows on
/// that page and in low-balance prompts only.
private struct YapCloudProviderRow: View {
    @ObservedObject private var cloud = YapCloud.shared

    private var descriptor: ProviderDescriptor {
        ProviderDescriptor(
            displayName: "Yap Cloud",
            providerKey: YapCloud.providerName,
            aiProvider: .yapCloud,
            cloudProvider: CloudProviderRegistry.allProviders.first { $0.modelProvider == .yapCloud }
        )
    }

    var body: some View {
        Button {
            MainWindowNavigation.shared.navigate(to: .account)
        } label: {
            HStack(spacing: AppTheme.Spacing.x3) {
                ProviderBrandIcon(
                    descriptor: descriptor, fallbackSystemImage: "cloud.fill", isSelected: false, size: 28, iconSize: 15)

                VStack(alignment: .leading, spacing: AppTheme.Spacing.x1) {
                    Text(verbatim: "Yap Cloud")
                        .font(AppTheme.font(.body, .semibold))
                        .foregroundStyle(.primary)
                    Text("Transcription and enhancement with no API key; pay as you go")
                        .font(AppTheme.font(.caption))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                ProviderStatusBadge(
                    title: cloud.isSignedIn ? "Connected" : "Not connected",
                    color: cloud.isSignedIn ? AppTheme.Status.positive : .secondary)

                Image(yapIcon: "chevron.right")
                    .font(AppTheme.font(.footnote, .semibold))
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
            .padding(AppTheme.Spacing.x4)
        }
        .buttonStyle(.plain)
        .background(ProviderSurface(isActive: false, cornerRadius: AppTheme.Radius.control))
        .accessibilityHint("Opens the Yap Cloud page")
    }
}

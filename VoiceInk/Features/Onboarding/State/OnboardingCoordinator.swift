import SwiftUI

@MainActor
final class OnboardingCoordinator: ObservableObject {
    @Published var storedStage: String {
        didSet {
            defaults.set(storedStage, forKey: OnboardingStorageKeys.stage)
        }
    }

    @Published var storedActivePermission: String {
        didSet {
            defaults.set(storedActivePermission, forKey: OnboardingStorageKeys.activePermission)
        }
    }

    @Published var hasRequestedScreenRecording: Bool {
        didSet {
            defaults.set(hasRequestedScreenRecording, forKey: OnboardingStorageKeys.requestedScreenRecording)
        }
    }

    @Published var experienceStepIndex: Int {
        didSet {
            defaults.set(experienceStepIndex, forKey: OnboardingStorageKeys.experienceIndex)
        }
    }

    @Published var storedOnboardingAIProvider: String {
        didSet {
            defaults.set(storedOnboardingAIProvider, forKey: OnboardingStorageKeys.aiProvider)
        }
    }

    @Published var storedTranscriptionSetupKind: String {
        didSet {
            defaults.set(storedTranscriptionSetupKind, forKey: OnboardingStorageKeys.transcriptionSetupKind)
        }
    }

    @Published var storedOnboardingTranscriptionProvider: String {
        didSet {
            defaults.set(storedOnboardingTranscriptionProvider, forKey: OnboardingStorageKeys.transcriptionProvider)
        }
    }

    @Published var hasSkippedAPISetup: Bool {
        didSet {
            defaults.set(hasSkippedAPISetup, forKey: OnboardingStorageKeys.skippedAPISetup)
        }
    }

    @Published var hasSkippedTranscriptionSetup: Bool {
        didSet {
            defaults.set(hasSkippedTranscriptionSetup, forKey: OnboardingStorageKeys.skippedTranscriptionSetup)
        }
    }

    /// The one-key OpenRouter preset was applied on the model step; it covers the AI key step too.
    @Published var usedRecommendedSetup: Bool {
        didSet {
            defaults.set(usedRecommendedSetup, forKey: OnboardingStorageKeys.usedRecommendedSetup)
        }
    }

    /// Settings were restored from Yap Cloud on the first screen and cover provider and modes, so the model,
    /// AI key and practice steps are skipped. Permission steps still run.
    @Published var restoredFromCloud: Bool {
        didSet {
            defaults.set(restoredFromCloud, forKey: OnboardingStorageKeys.restoredFromCloud)
        }
    }

    /// The providers the restored config relies on (`YapConfig.providerNames`), to check their keys.
    @Published var restoreProviderNames: [String] {
        didSet {
            defaults.set(restoreProviderNames, forKey: OnboardingStorageKeys.restoreProviderNames)
        }
    }

    /// After a restore: the first provider the config relies on whose key this Mac doesn't have yet, and that the
    /// AI key step can take. Yap Cloud needs no key once signed in; providers without keys never count.
    var restoreProviderMissingKey: AIProvider? {
        guard restoredFromCloud else { return nil }
        return restoreProviderNames.lazy.compactMap(AIProvider.init(configName:)).first { provider in
            provider != .yapCloud && provider.requiresAPIKey
                && !APIKeyManager.shared.hasAPIKey(forProvider: provider.rawValue)
                && onboardingProviderOptions.contains(provider)
        }
    }

    @Published var permissionStatuses: [OnboardingPermissionKind: OnboardingPermissionStatus] = [:]
    @Published var isSelectedTranscriptionProviderVerified = false
    @Published var isSelectedAPIProviderVerified = false
    @Published var isShowingSkipAPISetupWarning = false
    @Published var isShowingSkipTranscriptionSetupWarning = false
    @Published var hasExperienceModeShortcut = false
    @Published var isExperienceModeInstalled = false
    @Published var experienceTextByKind: [OnboardingExperienceKind: String] = [:]
    @Published var isExperienceInIntroPhase = true
    @Published var clearedExperienceShortcutActions: Set<ShortcutAction> = []

    let defaults: UserDefaults
    var refreshTask: Task<Void, Never>?
    lazy var flow = OnboardingFlowController(coordinator: self)
    lazy var permissions = OnboardingPermissionController(coordinator: self)

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.storedStage = defaults.string(forKey: OnboardingStorageKeys.stage) ?? OnboardingStage.permissions.rawValue
        self.storedActivePermission =
            defaults.string(forKey: OnboardingStorageKeys.activePermission)
            ?? OnboardingPermissionKind.microphone.rawValue
        self.hasRequestedScreenRecording = defaults.bool(forKey: OnboardingStorageKeys.requestedScreenRecording)
        self.experienceStepIndex = defaults.integer(forKey: OnboardingStorageKeys.experienceIndex)
        self.storedOnboardingAIProvider =
            defaults.string(forKey: OnboardingStorageKeys.aiProvider) ?? AIProvider.groq.rawValue
        // New users start on Yap Cloud (signup credit, no key to create); someone who already stored an
        // OpenRouter key starts on the Recommended own-key setup that uses it.
        self.storedTranscriptionSetupKind =
            defaults.string(forKey: OnboardingStorageKeys.transcriptionSetupKind)
            ?? (APIKeyManager.shared.hasAPIKey(forProvider: AIProvider.openRouter.rawValue)
                ? OnboardingTranscriptionSetupKind.recommended
                : OnboardingTranscriptionSetupKind.yapCloud).rawValue
        self.storedOnboardingTranscriptionProvider =
            defaults.string(
                forKey: OnboardingStorageKeys.transcriptionProvider
            ) ?? ""
        self.hasSkippedAPISetup = defaults.bool(forKey: OnboardingStorageKeys.skippedAPISetup)
        self.hasSkippedTranscriptionSetup = defaults.bool(forKey: OnboardingStorageKeys.skippedTranscriptionSetup)
        self.usedRecommendedSetup = defaults.bool(forKey: OnboardingStorageKeys.usedRecommendedSetup)
        self.restoredFromCloud = defaults.bool(forKey: OnboardingStorageKeys.restoredFromCloud)
        self.restoreProviderNames = defaults.stringArray(forKey: OnboardingStorageKeys.restoreProviderNames) ?? []
    }

    deinit {
        refreshTask?.cancel()
    }

    var stage: OnboardingStage {
        // The license step was removed; users who stopped there resume at the last remaining step.
        if storedStage == "license" {
            return .trust
        }

        if let stage = OnboardingStage(rawValue: storedStage) {
            return stage
        }

        if storedStage == "starterMode" || storedStage == "shortcut" {
            return .experience
        }

        return storedStage == "parakeet" ? .model : .permissions
    }

    var activePermission: OnboardingPermissionKind {
        OnboardingPermissionKind(rawValue: storedActivePermission) ?? .microphone
    }

    var requiredPermissionsGranted: Bool {
        OnboardingPermissionKind.required.allSatisfy { permissions.status(for: $0).isGranted }
    }

    var hasSelectedOnboardingMicrophone: Bool {
        defaults.audioInputModeRawValue == AudioInputMode.custom.rawValue && defaults.selectedAudioDeviceUID != nil
    }

    var currentStepNumber: Int {
        if stage == .experience {
            return experienceStepNumber(for: normalizedExperienceStepIndex)
        }

        if stage == .contextAwareness {
            return contextAwarenessStepNumber
        }

        if stage == .trust {
            return setupStepCount + activeExperienceSteps.count + contextAwarenessStepCount + 1
        }

        switch stage {
        case .permissions: return 1
        case .microphone: return 2
        default: return setupStepCount  // model, and api which continues the model choice
        }
    }

    var totalStepCount: Int {
        setupStepCount + activeExperienceSteps.count + contextAwarenessStepCount + 1
    }

    var experienceStep: OnboardingExperienceStep {
        if activeExperienceSteps.indices.contains(normalizedExperienceStepIndex) {
            return activeExperienceSteps[normalizedExperienceStepIndex]
        }

        return OnboardingExperienceCatalog.steps[0]
    }

    var experienceModeTemplate: StarterModeTemplate {
        StarterModeCatalog.templates.first { $0.kind == experienceStep.starterModeKind }
            ?? StarterModeCatalog.templates[0]
    }

    var normalizedExperienceStepIndex: Int {
        min(max(experienceStepIndex, 0), max(activeExperienceSteps.count - 1, 0))
    }

    var isLastExperienceStep: Bool {
        normalizedExperienceStepIndex == activeExperienceSteps.count - 1
    }

    var experienceShortcutAction: ShortcutAction {
        experienceStep.shortcutAction(modeTemplate: experienceModeTemplate)
    }

    var shouldSkipCurrentExperienceIntro: Bool {
        experienceStep.shouldSkipShortcutIntro(
            hasConfiguredShortcut: ShortcutStore.shortcut(for: experienceShortcutAction) != nil
        )
    }

    var shouldShowContextAwarenessAfterCurrentExperience: Bool {
        guard experienceStep.showsContextAwarenessAfterCompletion else { return false }
        let nextIndex = normalizedExperienceStepIndex + 1
        return activeExperienceSteps.indices.contains(nextIndex) || isLastExperienceStep
    }

    var shouldShowContextAwarenessBeforeCurrentExperience: Bool {
        let previousIndex = normalizedExperienceStepIndex - 1
        guard activeExperienceSteps.indices.contains(previousIndex) else {
            return false
        }

        return activeExperienceSteps[previousIndex].showsContextAwarenessAfterCompletion
    }

    var isShowingExperienceIntroPhase: Bool {
        isExperienceInIntroPhase && !shouldSkipCurrentExperienceIntro
    }

    var currentExperienceText: Binding<String> {
        Binding(
            get: { [weak self] in
                guard let self else { return "" }
                return experienceTextByKind[experienceStep.kind] ?? experienceStep.initialFieldText
            },
            set: { [weak self] newValue in
                guard let self else { return }
                var updatedText = experienceTextByKind
                updatedText[experienceStep.kind] = newValue
                experienceTextByKind = updatedText
            }
        )
    }

    var isCurrentExperienceComplete: Bool {
        if !experienceStep.requiresTextChangeForCompletion {
            return true
        }

        let text = experienceTextByKind[experienceStep.kind] ?? ""
        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let initialText = experienceStep.initialFieldText.trimmingCharacters(in: .whitespacesAndNewlines)

        if !initialText.isEmpty {
            return !trimmedText.isEmpty && trimmedText != initialText
        }

        return !trimmedText.isEmpty
    }

    var onboardingProviderOptions: [AIProvider] {
        let preferredOrder: [AIProvider] = [
            .groq,
            .cerebras,
            .gemini,
            .openAI,
            .openRouter,
            .anthropic,
            .mistral,
        ]

        let supportedProviders = AIProvider.allCases.filter { provider in
            provider.supportsEnhancement && provider.requiresAPIKey && provider != .custom && provider != .yapCloud
        }

        return supportedProviders.sorted { first, second in
            let firstIndex = preferredOrder.firstIndex(of: first) ?? Int.max
            let secondIndex = preferredOrder.firstIndex(of: second) ?? Int.max

            if firstIndex != secondIndex {
                return firstIndex < secondIndex
            }

            return first.rawValue < second.rawValue
        }
    }

    var transcriptionSetupKind: OnboardingTranscriptionSetupKind {
        OnboardingTranscriptionSetupKind(rawValue: storedTranscriptionSetupKind) ?? .recommended
    }

    var onboardingTranscriptionProviderOptions: [any CloudProvider] {
        let preferredOrder = [
            "AssemblyAI", "Cartesia", "Deepgram", "ElevenLabs", "Soniox",
            "Speechmatics", "xAI", "Mistral", "Groq", "Gemini", "Zoom Scribe",
        ]

        return CloudProviderRegistry.allProviders.filter { $0.modelProvider != .yapCloud }.sorted { first, second in
            let firstIndex = preferredOrder.firstIndex(of: first.providerKey) ?? Int.max
            let secondIndex = preferredOrder.firstIndex(of: second.providerKey) ?? Int.max
            if firstIndex != secondIndex { return firstIndex < secondIndex }
            return first.providerKey < second.providerKey
        }
    }

    var selectedOnboardingTranscriptionProvider: (any CloudProvider)? {
        if let storedProvider = onboardingTranscriptionProviderOptions.first(where: {
            $0.providerKey.caseInsensitiveCompare(storedOnboardingTranscriptionProvider) == .orderedSame
        }) {
            return storedProvider
        }

        return recommendedOnboardingTranscriptionProvider ?? onboardingTranscriptionProviderOptions.first
    }

    var selectedOnboardingTranscriptionModel: (any TranscriptionModel)? {
        switch transcriptionSetupKind {
        case .recommended:
            return CloudProviderRegistry.provider(for: .openRouter)?.models
                .first { $0.name == RecommendedSetup.transcriptionModel }
        case .yapCloud:
            let models = YapCloudProvider().models
            return models.first { $0.name == RecommendedSetup.transcriptionModel } ?? models.first
        case .local:
            return requiredTranscriptionModel
        case .cloud:
            guard let provider = selectedOnboardingTranscriptionProvider else { return nil }
            return selectedTranscriptionModel(for: provider)
        }
    }

    var selectedOnboardingTranscriptionModelName: String? {
        if transcriptionSetupKind == .recommended { return RecommendedSetup.transcriptionSelectionKey }
        return selectedOnboardingTranscriptionModel?.selectionKey
    }

    var selectedOnboardingTranscriptionUsesRealtime: Bool {
        guard let model = selectedOnboardingTranscriptionModel else { return true }
        return TranscriptionRealtimeSupport.isEnabled(for: model)
    }

    var selectedOnboardingTranscriptionLanguage: String {
        guard let model = selectedOnboardingTranscriptionModel else { return "auto" }
        return TranscriptionLanguageSupport.validLanguageOrFallback("auto", for: model)
    }

    var recommendedOnboardingTranscriptionProvider: (any CloudProvider)? {
        onboardingTranscriptionProviderOptions.first {
            $0.providerKey.caseInsensitiveCompare("AssemblyAI") == .orderedSame
        }
    }

    var activeExperienceSteps: [OnboardingExperienceStep] {
        if hasSkippedAPISetup && !isSelectedAPIProviderVerified {
            return OnboardingExperienceCatalog.steps.filter { !$0.requiresVerifiedAPIProvider }
        }

        return OnboardingExperienceCatalog.steps
    }

    private var contextAwarenessInsertionIndices: [Int] {
        activeExperienceSteps.indices.compactMap { index in
            guard activeExperienceSteps[index].showsContextAwarenessAfterCompletion else {
                return nil
            }

            return index + 1
        }
    }

    private var contextAwarenessStepCount: Int {
        contextAwarenessInsertionIndices.count
    }

    /// Steps before the practice screens: permissions, microphone, model. The API key screen continues the model
    /// choice under the same number, and the microphone step isn't counted when it will be skipped (one input),
    /// so the total stays the same whichever tab is picked.
    /// ponytail: device count read live; plugging a mic in mid-onboarding changes the total once.
    private var setupStepCount: Int {
        AudioDeviceManager.shared.availableDevices.count == 1 ? 2 : 3
    }

    private var contextAwarenessStepNumber: Int {
        guard let insertionIndex = contextAwarenessInsertionIndices.first else {
            return setupStepCount + activeExperienceSteps.count + 1
        }

        return setupStepCount + insertionIndex + 1
    }

    private func experienceStepNumber(for index: Int) -> Int {
        let priorContextScreens = contextAwarenessInsertionIndices.filter { $0 <= index }.count
        return setupStepCount + index + priorContextScreens + 1
    }

    var selectedOnboardingProvider: AIProvider {
        // Yap Cloud is only reachable through its own setup kind, not the API key step's list.
        if let storedProvider = AIProvider(rawValue: storedOnboardingAIProvider),
            storedProvider == .yapCloud || onboardingProviderOptions.contains(storedProvider)
        {
            return storedProvider
        }

        if onboardingProviderOptions.contains(.groq) {
            return .groq
        }

        return onboardingProviderOptions.first ?? .groq
    }

    /// docs/local-models.md: the best local model for Chinese–English speech per MB and per GB of memory.
    var requiredTranscriptionModel: WhisperModel? {
        TranscriptionModelRegistry.models
            .compactMap { $0 as? WhisperModel }
            .first { $0.name == "ggml-large-v3-turbo-q5_0" }
    }

    func selectedOnboardingTranscriptionProviderKeyBinding() -> Binding<String> {
        Binding(
            get: { [weak self] in
                self?.selectedOnboardingTranscriptionProvider?.providerKey ?? ""
            },
            set: { [weak self] providerKey in
                self?.flow.selectOnboardingTranscriptionProvider(providerKey)
            }
        )
    }

    func selectedTranscriptionModel(for provider: any CloudProvider) -> CloudModel? {
        provider.models.first(where: \.supportsStreaming) ?? provider.models.first
    }

    func selectedOnboardingProviderBinding(aiService: AIService) -> Binding<AIProvider> {
        Binding(
            get: { [weak self] in
                self?.selectedOnboardingProvider ?? .groq
            },
            set: { [weak self] provider in
                self?.flow.selectOnboardingProvider(provider, aiService: aiService)
            }
        )
    }

    func isTranscriptionModelDownloaded(using modelManager: WhisperModelManager) -> Bool {
        guard let requiredTranscriptionModel else { return false }
        return modelManager.availableModels.contains { $0.name == requiredTranscriptionModel.name }
    }

    func isTranscriptionSetupReady(isTranscriptionModelDownloaded: Bool) -> Bool {
        switch transcriptionSetupKind {
        case .recommended:
            return APIKeyManager.shared.hasAPIKey(forProvider: AIProvider.openRouter.rawValue)
        case .yapCloud:
            // A $0 balance would make the first practice dictation fail with 402.
            return YapCloud.shared.token != nil && selectedOnboardingTranscriptionModel != nil
                && (YapCloud.shared.balanceMicros ?? 0) > 0
        case .local:
            return isTranscriptionModelDownloaded
        case .cloud:
            guard selectedOnboardingTranscriptionModel != nil else { return false }
            return isSelectedTranscriptionProviderVerified
        }
    }

    /// Also true once transcription setup was skipped, so the trust step stays reachable;
    /// the flow never routes a skipped setup into the experience steps.
    func isReadyForExperience(isTranscriptionSetupReady: Bool) -> Bool {
        guard requiredPermissionsGranted && hasSelectedOnboardingMicrophone else { return false }
        if hasSkippedTranscriptionSetup || restoredFromCloud { return true }
        return isTranscriptionSetupReady
            && (usedRecommendedSetup || isSelectedAPIProviderVerified || hasSkippedAPISetup)
    }

    func isCurrentExperienceReady(isTranscriptionSetupReady: Bool) -> Bool {
        isReadyForExperience(isTranscriptionSetupReady: isTranscriptionSetupReady) && isExperienceModeInstalled
            && hasExperienceModeShortcut
    }

}

enum OnboardingStorageKeys {
    static let stage = "onboardingStage"
    static let activePermission = "onboardingActivePermission"
    static let requestedScreenRecording = "onboardingRequestedScreenRecording"
    static let experienceIndex = "onboardingExperienceIndex"
    static let aiProvider = "onboardingAIProvider"
    static let transcriptionSetupKind = "onboardingTranscriptionSetupKind"
    static let transcriptionProvider = "onboardingTranscriptionProvider"
    static let skippedAPISetup = "onboardingSkippedAPISetup"
    static let skippedTranscriptionSetup = "onboardingSkippedTranscriptionSetup"
    static let usedRecommendedSetup = "onboardingUsedRecommendedSetup"
    static let restoredFromCloud = "onboardingRestoredFromCloud"
    static let restoreProviderNames = "onboardingRestoreProviderNames"

    static let onboardingKeys = [
        stage,
        activePermission,
        requestedScreenRecording,
        aiProvider,
        transcriptionSetupKind,
        transcriptionProvider,
        skippedAPISetup,
        skippedTranscriptionSetup,
        usedRecommendedSetup,
        restoredFromCloud,
        restoreProviderNames,
        experienceIndex,
        "onboardingStarterModeIndex",
    ]
}

enum OnboardingTranscriptionSetupKind: String, CaseIterable, Identifiable {
    case recommended
    case yapCloud
    case cloud
    case local

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .recommended:
            return "Your OpenRouter Key"
        case .yapCloud:
            return "Yap Cloud"
        case .local:
            return "Local"
        case .cloud:
            return "Your API Key"
        }
    }
}

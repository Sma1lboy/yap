import SwiftUI

struct OnboardingPermissionsScreen: View {
    let contentMaxWidth: CGFloat
    let isComplete: Bool
    let activePermission: OnboardingPermissionKind
    let hasRequestedScreenRecording: Bool
    let stepNumber: (OnboardingPermissionKind) -> Int
    let status: (OnboardingPermissionKind) -> OnboardingPermissionStatus
    let isLocked: (OnboardingPermissionKind) -> Bool
    let actionTitle: (OnboardingPermissionKind) -> String
    let onSelect: (OnboardingPermissionKind) -> Void
    let onAction: (OnboardingPermissionKind) -> Void
    let onQuit: () -> Void
    let onRecheck: () -> Void
    let onContinue: () -> Void
    let isRestoredFromCloud: Bool
    let onRestoreFromCloud: () -> Void

    var body: some View {
        OnboardingStepScreen(
            stage: .permissions,
            contentMaxWidth: contentMaxWidth
        ) {
            VStack(spacing: AppTheme.Spacing.x4) {
                permissionList
                OnboardingCloudRestoreHint(isRestored: isRestoredFromCloud, onRestore: onRestoreFromCloud)
            }
        } bottomBar: {
            OnboardingBottomBar(
                leadingTitle: "Recheck",
                primaryTitle: "Continue",
                isPrimaryEnabled: isComplete,
                onLeading: onRecheck,
                onPrimary: onContinue,
                isPrimaryDefaultAction: true
            )
        }
    }

    private var permissionList: some View {
        VStack(spacing: AppTheme.Spacing.x3) {
            ForEach(OnboardingPermissionKind.allCases) { permission in
                PermissionStepRow(
                    stepNumber: stepNumber(permission),
                    descriptor: permission.descriptor,
                    status: status(permission),
                    isActive: !isComplete && activePermission == permission,
                    isLocked: isLocked(permission),
                    showsRestartHint: permission == .screenRecording && hasRequestedScreenRecording
                        && !status(.screenRecording).isGranted,
                    guidance: permission == .accessibility ? ControlPermission.statusNote : nil,
                    help: permission == .accessibility ? ControlPermission.setupHelp : nil,
                    actionTitle: actionTitle(permission),
                    onSelect: {
                        guard !isLocked(permission) else { return }
                        onSelect(permission)
                    },
                    onAction: {
                        onAction(permission)
                    },
                    onQuit: onQuit
                )
            }
        }
    }
}

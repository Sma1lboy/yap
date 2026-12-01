import SwiftUI

struct PermissionStepRow: View {
    let stepNumber: Int
    let descriptor: OnboardingPermissionDescriptor
    let status: OnboardingPermissionStatus
    let isActive: Bool
    let isLocked: Bool
    let showsRestartHint: Bool
    var guidance: String? = nil
    var help: ControlPermission.SetupHelp? = nil
    let actionTitle: String
    let onSelect: () -> Void
    let onAction: () -> Void
    let onQuit: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.x3) {
            HStack(alignment: .center, spacing: AppTheme.Spacing.x4) {
                stepNumberView

                VStack(alignment: .leading, spacing: AppTheme.Spacing.x1) {
                    HStack(spacing: AppTheme.Spacing.x2) {
                        Text(LocalizedStringKey(descriptor.title))
                            .font(AppTheme.font(.callout, .semibold))
                            .foregroundColor(AppTheme.Text.primary)

                        if let help {
                            PermissionHelpButton(help: help)
                        }
                    }

                    Text(LocalizedStringKey(descriptor.subtitle))
                        .font(AppTheme.font(.footnote))
                        .foregroundColor(AppTheme.Text.muted)
                        .fixedSize(horizontal: false, vertical: true)

                    if isLocked {
                        Text("Finish earlier permissions first", tableName: "PermissionCopy")
                            .font(AppTheme.font(.caption))
                            .foregroundColor(AppTheme.Text.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Spacer(minLength: 10)

                if status.isGranted || isLocked {
                    statusBadge
                } else {
                    actionButton
                }
            }

            if isActive && !isLocked && !status.isGranted, let guidance {
                Text(guidance)
                    .font(AppTheme.font(.footnote))
                    .foregroundColor(status == .limited ? AppTheme.Status.error : AppTheme.Text.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, AppTheme.Spacing.x12)
            }

            if !isLocked && showsRestartHint {
                restartHint
                    .padding(.leading, AppTheme.Spacing.x12)
            }
        }
        .padding(AppTheme.Spacing.x4)
        .background(
            AppMaterialCardBackground(
                isSelected: isActive && !isLocked,
                cornerRadius: AppTheme.Radius.control
            )
        )
        .opacity(isLocked ? 0.55 : 1)
        .contentShape(RoundedRectangle(cornerRadius: AppTheme.Radius.control, style: .continuous))
        .onTapGesture {
            guard !isLocked else { return }
            onSelect()
        }
    }

    private var stepNumberView: some View {
        ZStack {
            RoundedRectangle(cornerRadius: AppTheme.Radius.control, style: .continuous)
                .fill(status.isGranted ? AppTheme.Selection.fill : AppTheme.Surface.controlActive)

            if status.isGranted {
                Image(yapIcon: "checkmark")
                    .font(AppTheme.font(.footnote, .semibold))
                    .foregroundColor(AppTheme.Text.primary)
            } else {
                Text("\(stepNumber)")
                    .font(AppTheme.font(.footnote, .semibold))
                    .foregroundColor(isActive && !isLocked ? AppTheme.Text.primary : AppTheme.Text.muted)
            }
        }
        .frame(width: 30, height: 30)
    }

    private var actionButton: some View {
        Button(action: onAction) {
            Text(LocalizedStringKey(actionTitle))
                .font(AppTheme.font(.footnote, .semibold))
                .foregroundColor(AppTheme.Action.primaryForeground)
                .frame(minWidth: 94)
                .padding(.horizontal, AppTheme.Spacing.x3)
                .padding(.vertical, AppTheme.Spacing.x2)
                .background(
                    RoundedRectangle(cornerRadius: AppTheme.Radius.control, style: .continuous)
                        .fill(AppTheme.Action.primaryFill)
                )
        }
        .buttonStyle(.plain)
    }

    private var statusBadge: some View {
        Text(isLocked ? String(localized: "Waiting", table: "PermissionCopy") : status.label)
            .font(AppTheme.font(.footnote, .semibold))
            .foregroundColor(isLocked ? AppTheme.Text.muted : statusTone)
            .padding(.horizontal, AppTheme.Spacing.x3)
            .padding(.vertical, AppTheme.Spacing.x2)
            .background(isLocked ? AppTheme.Surface.subtle : statusTone.opacity(0.12))
            .clipShape(Capsule())
    }

    private var statusTone: Color {
        switch status {
        case .denied, .restricted, .limited:
            return AppTheme.Status.error
        default:
            return AppTheme.Text.secondary
        }
    }

    private var restartHint: some View {
        HStack(spacing: AppTheme.Spacing.x2) {
            Text("If macOS asks you to restart, quit Yap and open it again. You can also continue without Screen Recording.", tableName: "PermissionCopy")
                .font(AppTheme.font(.footnote))
                .foregroundColor(AppTheme.Text.muted)
                .fixedSize(horizontal: false, vertical: true)

            Button {
                onQuit()
            } label: {
                Text("Quit Yap", tableName: "PermissionCopy")
            }
            .font(AppTheme.font(.footnote, .semibold))
            .buttonStyle(.plain)
            .foregroundColor(AppTheme.Action.secondaryForeground)
        }
    }
}

/// An info button that shows how to grant a permission in System Settings.
private struct PermissionHelpButton: View {
    let help: ControlPermission.SetupHelp
    @State private var isShowingHelp = false

    var body: some View {
        Button {
            isShowingHelp.toggle()
        } label: {
            Image(yapIcon: "info.circle")
                .font(AppTheme.font(.body))
                .foregroundColor(AppTheme.Text.muted)
        }
        .buttonStyle(.plain)
        .help(help.title)
        .accessibilityLabel(help.title)
        .popover(isPresented: $isShowingHelp, arrowEdge: .bottom) {
            PermissionHelpContent(help: help)
        }
    }
}

private struct PermissionHelpContent: View {
    let help: ControlPermission.SetupHelp

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.x3) {
            Text(help.title)
                .font(AppTheme.font(.body, .semibold))

            ForEach(Array(help.steps.enumerated()), id: \.offset) { index, step in
                HStack(alignment: .firstTextBaseline, spacing: AppTheme.Spacing.x2) {
                    Text(verbatim: "\(index + 1).")
                        .font(AppTheme.font(.footnote, .semibold))
                        .monospacedDigit()
                    Text(step)
                        .font(AppTheme.font(.footnote))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if let fix = help.chosenAppsFix {
                Text(fix)
                    .font(AppTheme.font(.footnote))
                    .foregroundColor(AppTheme.Status.error)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            Text(help.note)
                .font(AppTheme.font(.caption))
                .foregroundColor(AppTheme.Text.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(AppTheme.Spacing.x4)
        .frame(width: 320, alignment: .leading)
    }
}

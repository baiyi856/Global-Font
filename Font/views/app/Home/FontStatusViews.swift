import SwiftUI

struct FontActivationCard: View {
    @ObservedObject var model: FontAppModel

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: statusIcon)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(statusColor)
                    .frame(width: 42, height: 42)
                    .background(iconBackground, in: RoundedRectangle(cornerRadius: 11, style: .continuous))

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(model.statusTitle)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(FontTheme.ink)
                        Circle().fill(statusColor).frame(width: 5, height: 5)
                    }
                    Text(model.deviceSummary)
                        .font(.caption2)
                        .foregroundStyle(FontTheme.secondaryInk)
                        .lineLimit(2)
                }

                Spacer(minLength: 8)

                if model.activationState == .failed {
                    Button("重试", action: model.activate)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(FontTheme.accent)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(FontTheme.accentSoft, in: Capsule())
                        .buttonStyle(PressButtonStyle())
                }
            }

            if model.activationState == .activating {
                VStack(spacing: 7) {
                    HStack(spacing: 8) {
                        Text(model.operationDetail)
                            .lineLimit(1)
                        Spacer()
                        Text("\(model.progressPercent)%")
                            .monospacedDigit()
                            .foregroundStyle(FontTheme.ink)
                    }
                    .font(.caption2)
                    .foregroundStyle(FontTheme.secondaryInk)

                    ProgressView(value: model.visibleProgress)
                        .tint(FontTheme.accent)
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(14)
        .background(FontTheme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(FontTheme.border, lineWidth: 1) }
        .animation(.easeInOut(duration: 0.2), value: model.activationState)
        .animation(.linear(duration: 0.12), value: model.progress)
    }

    private var statusColor: Color {
        switch model.activationState {
        case .ready: return FontTheme.success
        case .unsupported, .failed: return FontTheme.danger
        default: return FontTheme.accent
        }
    }

    private var iconBackground: Color {
        model.activationState == .ready ? FontTheme.successSoft : FontTheme.accentSoft
    }

    private var statusIcon: String {
        switch model.activationState {
        case .ready: return "checkmark.shield"
        case .unsupported, .failed: return "exclamationmark.triangle"
        case .activating, .checking: return "ellipsis"
        case .idle: return "shield"
        }
    }
}

struct FontOperationOverlay: View {
    @ObservedObject var model: FontAppModel

    var body: some View {
        ZStack {
            Color.black.opacity(0.28).ignoresSafeArea()
            VStack(spacing: 12) {
                Text(model.operationTitle)
                    .font(.headline)
                    .foregroundStyle(FontTheme.ink)
                Text(model.operationDetail)
                    .font(.caption)
                    .foregroundStyle(FontTheme.secondaryInk)
                    .multilineTextAlignment(.center)
                ProgressView(value: model.progress)
                    .tint(FontTheme.accent)
                Text("\(model.progressPercent)%")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(FontTheme.secondaryInk)
            }
            .padding(22)
            .frame(maxWidth: 310)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
    }
}

struct FontImportOverlay: View {

    var body: some View {
        ZStack {
            Color.black.opacity(0.18).ignoresSafeArea()
            HStack(spacing: 12) {
                ProgressView().tint(FontTheme.accent)
                Text("正在导入字体…")
                    .font(.subheadline.weight(.semibold))
            }
            .foregroundStyle(FontTheme.ink)
            .padding(.horizontal, 20)
            .frame(height: 58)
            .background(.regularMaterial, in: Capsule())
        }
    }
}

private extension FontAppModel {
    var visibleProgress: Double { min(max(progress, 0), 1) }
    var progressPercent: Int { Int((visibleProgress * 100).rounded()) }
}

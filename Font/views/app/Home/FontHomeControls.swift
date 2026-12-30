import SwiftUI

struct FontHomeHeader: View {
    let importAction: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text("全局字体")
                    .font(.system(size: 29, weight: .semibold, design: .rounded))
                    .foregroundStyle(FontTheme.ink)
                Text("应用字体注销生效，失败多尝试几次\n建议：不要频繁更换字体")
                    .font(.caption)
                    .foregroundStyle(FontTheme.secondaryInk)
                Text("公众号：「白衣的美化」")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(FontTheme.accent)
                Text("本 App 完全免费，如为付费购买请立即申请退款谨防受骗")
                    .font(.caption2)
                    .foregroundStyle(FontTheme.accent.opacity(0.85))
            }
            Spacer()
            Button(action: importAction) {
                Image(systemName: "plus")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(FontTheme.ink)
                    .frame(width: 42, height: 42)
                    .background(FontTheme.surface, in: Circle())
                    .overlay { Circle().stroke(FontTheme.border, lineWidth: 1) }
            }
            .buttonStyle(PressButtonStyle())
            .accessibilityLabel("导入字体文件")
        }
        .padding(.bottom, 16)
    }
}

struct FontActionDock: View {
    let isBusy: Bool
    let hasSelection: Bool
    let apply: () -> Void
    let restore: () -> Void
    let respring: () -> Void
    let about: () -> Void

    var body: some View {
        if #available(iOS 26.0, *) {
            actions(spacing: 2)
                .padding(6)
                .frame(maxWidth: 480)
                .glassEffect(.regular, in: Capsule())
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
        } else {
            actions(spacing: 6)
                .padding(.horizontal, 10)
                .padding(.top, 9)
                .padding(.bottom, 8)
                .background(.ultraThinMaterial)
                .overlay(alignment: .top) { Rectangle().fill(FontTheme.border).frame(height: 1) }
        }
    }

    private func actions(spacing: CGFloat) -> some View {
        HStack(spacing: spacing) {
            DockAction(
                title: "注销设备",
                systemImage: "arrow.clockwise",
                isProminent: false,
                isEnabled: !isBusy,
                action: respring
            )
            DockAction(
                title: "应用字体",
                systemImage: "textformat",
                isProminent: true,
                isEnabled: hasSelection && !isBusy,
                action: apply
            )
            DockAction(
                title: "还原字体",
                systemImage: "arrow.uturn.backward",
                isProminent: false,
                isEnabled: !isBusy,
                action: restore
            )
            DockAction(
                title: "关于",
                systemImage: "info.circle",
                isProminent: false,
                isEnabled: true,
                action: about
            )
        }
    }
}

private struct DockAction: View {
    let title: String
    let systemImage: String
    let isProminent: Bool
    let isEnabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            if #available(iOS 26.0, *) {
                label(iconHeight: 21)
                    .frame(height: 56)
                    .background {
                        if isProminent { Capsule().fill(FontTheme.ink) }
                    }
                    .contentShape(Rectangle())
            } else {
                let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
                label(iconHeight: nil)
                    .frame(height: 58)
                    .background(isProminent ? FontTheme.ink : FontTheme.surface, in: shape)
                    .overlay {
                        if !isProminent { shape.stroke(FontTheme.border, lineWidth: 1) }
                    }
            }
        }
        .buttonStyle(PressButtonStyle())
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.42)
    }

    private func label(iconHeight: CGFloat?) -> some View {
        VStack(spacing: 5) {
            Image(systemName: systemImage)
                .font(.system(size: 17, weight: .semibold))
                .frame(height: iconHeight)
            Text(title)
                .font(.system(size: 10.5, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .foregroundStyle(isProminent ? FontTheme.surface : FontTheme.ink)
        .frame(maxWidth: .infinity)
    }
}

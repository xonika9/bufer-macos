import SwiftUI

private struct IconButtonHighlight: View {
    let isHovering: Bool
    let isPressed: Bool

    var body: some View {
        RoundedRectangle(cornerRadius: 7)
            .fill(tint)
    }

    private var tint: Color {
        if isPressed {
            return AppTheme.pressedTint
        }
        return isHovering ? AppTheme.hoverTint : .clear
    }
}

struct QuietIconButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        StyleBody(configuration: configuration)
    }

    private struct StyleBody: View {
        let configuration: ButtonStyleConfiguration

        @Environment(\.isEnabled) private var isEnabled
        @State private var isHovering = false

        var body: some View {
            configuration.label
                .foregroundStyle(foregroundColor)
                .background {
                    IconButtonHighlight(
                        isHovering: isEnabled && isHovering,
                        isPressed: isEnabled && configuration.isPressed
                    )
                }
                .pointerStyle(isEnabled ? .link : nil)
                .onHover { isHovering = $0 }
        }

        private var foregroundColor: Color {
            guard isEnabled else {
                return AppTheme.textFaint.opacity(0.45)
            }
            return isHovering || configuration.isPressed
                ? AppTheme.text
                : AppTheme.textSoft
        }
    }
}

struct PopoverSecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        StyleBody(configuration: configuration)
    }

    private struct StyleBody: View {
        let configuration: ButtonStyleConfiguration

        @Environment(\.isEnabled) private var isEnabled
        @State private var isHovering = false

        var body: some View {
            configuration.label
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(
                    PopoverSecondaryButtonStyle.foreground(isEnabled: isEnabled)
                )
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(
                    PopoverSecondaryButtonStyle.background(
                        isEnabled: isEnabled,
                        isHovering: isHovering,
                        isPressed: configuration.isPressed
                    ),
                    in: RoundedRectangle(cornerRadius: 7)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 7)
                        .stroke(
                            PopoverSecondaryButtonStyle.border(isEnabled: isEnabled),
                            lineWidth: 1
                        )
                }
                .pointerStyle(isEnabled ? .link : nil)
                .onHover { isHovering = $0 }
        }
    }

    static func foreground(isEnabled: Bool) -> Color {
        isEnabled ? AppTheme.text : AppTheme.textFaint
    }

    static func background(
        isEnabled: Bool,
        isHovering: Bool,
        isPressed: Bool
    ) -> Color {
        guard isEnabled else { return AppTheme.surface }
        return isHovering || isPressed ? AppTheme.surface : AppTheme.raised
    }

    static func border(isEnabled: Bool) -> Color {
        isEnabled ? AppTheme.lineStrong : AppTheme.line
    }
}

struct QuietQuitButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        StyleBody(configuration: configuration)
    }

    private struct StyleBody: View {
        let configuration: ButtonStyleConfiguration

        @State private var isHovering = false

        var body: some View {
            configuration.label
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(
                    isHovering || configuration.isPressed
                        ? AppTheme.danger
                        : AppTheme.textSoft
                )
                .padding(.horizontal, 8)
                .frame(height: 26)
                .background {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(
                            configuration.isPressed
                                ? AppTheme.dangerSoft
                                : (isHovering ? AppTheme.dangerSoft.opacity(0.65) : .clear)
                        )
                }
                .pointerStyle(.link)
                .onHover { isHovering = $0 }
        }
    }
}

import SwiftUI

struct ModernCardModifier: ViewModifier {
    var cornerRadius: CGFloat = 14

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            content
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .glassEffect(.regular, in: shape)
        } else {
            fallbackCard(content, shape: shape)
        }
        #else
        fallbackCard(content, shape: shape)
        #endif
    }

    private func fallbackCard(_ content: Content, shape: RoundedRectangle) -> some View {
        content
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.ultraThinMaterial, in: shape)
            .overlay(
                shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
            )
    }
}

struct ModernIconButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        let base = configuration.label
            .font(.system(size: 12, weight: .medium))
            .frame(width: 26, height: 26)
            .contentShape(Circle())
            .opacity(configuration.isPressed ? 0.65 : 1.0)
            .scaleEffect(configuration.isPressed ? 0.94 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)

        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            base.glassEffect(.regular.interactive(), in: Circle())
        } else {
            fallbackIcon(base)
        }
        #else
        fallbackIcon(base)
        #endif
    }

    private func fallbackIcon<V: View>(_ base: V) -> some View {
        base
            .background(Color.primary.opacity(0.07), in: Circle())
            .overlay(Circle().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
    }
}

struct ModernPillStyle: ViewModifier {
    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            content
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .glassEffect(.regular, in: Capsule())
        } else {
            fallbackPill(content)
        }
        #else
        fallbackPill(content)
        #endif
    }

    private func fallbackPill(_ content: Content) -> some View {
        content
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.primary.opacity(0.06), in: Capsule())
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
    }
}

struct HoverRowModifier: ViewModifier {
    @State private var isHovered = false

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isHovered ? Color.primary.opacity(0.06) : Color.clear)
            )
            .onHover { hovering in
                withAnimation(.easeInOut(duration: 0.12)) {
                    isHovered = hovering
                }
            }
    }
}

extension View {
    func modernCard(cornerRadius: CGFloat = 14) -> some View {
        modifier(ModernCardModifier(cornerRadius: cornerRadius))
    }

    func modernPill() -> some View {
        modifier(ModernPillStyle())
    }

    func hoverRow() -> some View {
        modifier(HoverRowModifier())
    }
}

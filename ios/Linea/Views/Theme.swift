import SwiftUI

enum Theme {
    static let accent = Color(red: 0.05, green: 0.62, blue: 0.60)

    static let palettes: [[Color]] = [
        [Color(red: 0.05, green: 0.66, blue: 0.62), Color(red: 0.30, green: 0.86, blue: 0.80)],
        [Color(red: 0.36, green: 0.42, blue: 0.98), Color(red: 0.62, green: 0.48, blue: 0.98)],
        [Color(red: 1.00, green: 0.48, blue: 0.40), Color(red: 1.00, green: 0.72, blue: 0.30)],
        [Color(red: 0.20, green: 0.54, blue: 0.98), Color(red: 0.36, green: 0.80, blue: 1.00)],
        [Color(red: 0.98, green: 0.36, blue: 0.62), Color(red: 0.98, green: 0.58, blue: 0.80)],
        [Color(red: 0.98, green: 0.66, blue: 0.16), Color(red: 0.98, green: 0.46, blue: 0.20)],
    ]

    static func gradient(_ index: Int) -> LinearGradient {
        LinearGradient(colors: palettes[abs(index) % palettes.count], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    static func color(_ index: Int) -> Color { palettes[abs(index) % palettes.count][0] }

    /// Stable palette index for any text, so the same account or number keeps its color.
    static func index(for text: String) -> Int {
        text.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
    }
}

extension Account {
    var colorIndex: Int { Theme.index(for: id.uuidString) }

    /// Second line under the account name in cards.
    var subtitle: String { kind == .server ? "Servidor Línea · \(domain)" : domain }

    /// Server accounts show a server symbol instead of initials.
    var symbol: String? { kind == .server ? "server.rack" : nil }

    var initials: String {
        let words = name.split(whereSeparator: \.isWhitespace).prefix(2)
        let letters = words.compactMap(\.first).map(String.init).joined()
        return letters.isEmpty ? "?" : letters.uppercased()
    }
}

extension CallRecord.Kind {
    var color: Color {
        switch self {
        case .incoming: .green
        case .outgoing, .unanswered: Theme.accent
        case .missed: .red
        case .declined, .failed: .orange
        }
    }
}

/// Round gradient badge with initials or an SF Symbol.
struct Avatar: View {
    var text: String?
    var symbol: String?
    let colorIndex: Int
    var size: CGFloat = 56

    var body: some View {
        Group {
            if let symbol {
                Image(systemName: symbol).font(.system(size: size * 0.4, weight: .semibold))
            } else {
                Text(text ?? "?").font(.system(size: size * 0.38, weight: .bold, design: .rounded))
                    .minimumScaleFactor(0.5)
            }
        }
        .foregroundStyle(.white)
        .frame(width: size, height: size)
        .background(Theme.gradient(colorIndex), in: .circle)
        .overlay(Circle().strokeBorder(.white.opacity(0.35), lineWidth: 2))
        .shadow(color: Theme.color(colorIndex).opacity(0.35), radius: size * 0.12, y: size * 0.06)
        .accessibilityHidden(true)
    }
}

struct Pill: View {
    let text: String
    let symbol: String
    let color: Color

    var body: some View {
        Label(text, systemImage: symbol)
            .font(.caption.weight(.semibold))
            .lineLimit(1)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .foregroundStyle(color)
            .background(color.opacity(0.14), in: .capsule)
    }
}

struct SectionCard<Content: View>: View {
    let title: String
    let symbol: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(title, systemImage: symbol).font(.headline)
            content
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular, in: .rect(cornerRadius: 26))
    }
}

/// Soft colored wash behind the main screens.
struct AmbientBackground: View {
    var colorIndex: Int?

    var body: some View {
        ZStack {
            Color(.systemGroupedBackground)
            Group {
                if let colorIndex {
                    Theme.gradient(colorIndex).opacity(0.24)
                } else {
                    LinearGradient(colors: [Theme.accent.opacity(0.22), .indigo.opacity(0.08)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                }
            }
            .mask(LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .center))
        }
        .ignoresSafeArea()
    }
}

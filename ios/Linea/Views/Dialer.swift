import SwiftUI

struct Dialer: View {
    @Bindable var phone: Phone

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                if let line = phone.lines.current { lineCard(line) }
                display
                keypad
            }
            .padding()
            .frame(maxWidth: .infinity)
            .containerRelativeFrame(.vertical) { size, _ in max(640, size) }
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(AmbientBackground(colorIndex: phone.lines.current?.colorIndex))
    }

    private func lineCard(_ line: Account) -> some View {
        Menu {
            ForEach(phone.lines.accounts) { item in
                Button { phone.select(item) } label: {
                    if item.id == line.id {
                        Label(item.name, systemImage: "checkmark")
                    } else {
                        Text(item.name)
                    }
                }
            }
        } label: {
            HStack(spacing: 12) {
                Avatar(text: line.initials, symbol: line.symbol, colorIndex: line.colorIndex, size: 44)
                VStack(alignment: .leading, spacing: 4) {
                    Text(line.name).font(.headline).foregroundStyle(.primary).lineLimit(1)
                    RegistrationPill(result: phone.results[line.id],
                                     checking: phone.probe.account == line || phone.listeningAccount == line.id)
                }
                Spacer(minLength: 0)
                if phone.lines.accounts.count > 1 {
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.footnote.bold())
                        .foregroundStyle(.secondary)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassEffect(.regular.tint(Theme.color(line.colorIndex).opacity(0.08)).interactive(), in: .rect(cornerRadius: 24))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Cuenta: \(line.name)")
        .accessibilityHint("Cambia la cuenta con la que llamas")
    }

    private var display: some View {
        Text(phone.number.isEmpty ? "Marca un número" : phone.number)
            .font(phone.number.isEmpty ? .title2 : .system(size: 40, weight: .semibold, design: .rounded))
            .foregroundStyle(phone.number.isEmpty ? .secondary : .primary)
            .contentTransition(.numericText())
            .animation(.snappy(duration: 0.15), value: phone.number)
            .minimumScaleFactor(0.45).lineLimit(1)
            .frame(maxWidth: .infinity, minHeight: 60)
            .contentShape(.rect)
            .contextMenu {
                Button("Pegar", systemImage: "doc.on.clipboard", action: paste)
                if !phone.number.isEmpty {
                    Button("Copiar", systemImage: "doc.on.doc") {
                        UIPasteboard.general.string = phone.number
                    }
                    Button("Borrar todo", systemImage: "delete.backward", role: .destructive) {
                        phone.number = ""
                    }
                }
            }
            .accessibilityLabel(phone.number.isEmpty ? "Marca un número" : phone.number.map(String.init).joined(separator: " "))
    }

    private var keypad: some View {
        GlassEffectContainer(spacing: 16) {
            Grid(horizontalSpacing: 22, verticalSpacing: 14) {
                ForEach(0..<4) { row in
                    GridRow {
                        ForEach(0..<3) { column in
                            key(row * 3 + column)
                        }
                    }
                }
                GridRow {
                    Button("Prefijo internacional", systemImage: "plus") { phone.number = "+" }
                        .disabled(!phone.number.isEmpty)
                    Button { phone.call() } label: {
                        Image(systemName: "phone.fill").font(.title)
                            .frame(width: 66, height: 66)
                    }
                    .buttonStyle(.glassProminent).buttonBorderShape(.circle).tint(.green)
                    .accessibilityLabel("Llamar")
                    .disabled(!Account.dialable(phone.number))
                    Button("Borrar", systemImage: "delete.backward") {
                        if !phone.number.isEmpty { phone.number.removeLast() }
                    }
                    .disabled(phone.number.isEmpty)
                    .contextMenu { Button("Borrar todo") { phone.number = "" } }
                }
                .labelStyle(.iconOnly).font(.title2).buttonStyle(.glass).buttonBorderShape(.circle).controlSize(.large)
            }
        }
    }

    private func paste() {
        guard let items = UIPasteboard.general.strings, items.count == 1,
              let item = items.first, let number = Account.pastedNumber(item) else {
            phone.error = "Copia un solo número de teléfono sin extensiones ni texto adicional."
            return
        }
        phone.number = number
    }

    private func key(_ index: Int) -> some View {
        let digit = String(Array("123456789*0#")[index])
        let hint = ["", "ABC", "DEF", "GHI", "JKL", "MNO", "PQRS", "TUV", "WXYZ", "", "+", ""][index]
        return Button {
            if phone.number.count < 32 { phone.number += digit }
        } label: {
            VStack(spacing: 0) {
                Text(digit).font(.system(size: 32, weight: .medium, design: .rounded))
                if !hint.isEmpty {
                    Text(hint).font(.caption2.bold()).tracking(1).foregroundStyle(.secondary)
                }
            }
            .frame(width: 78, height: 78)
            .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .sensoryFeedback(.selection, trigger: phone.number) { old, new in new.count > old.count }
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .accessibilityLabel(digit)
    }
}

struct Conversation: View {
    let phone: Phone

    private var incoming: Bool { phone.caller != nil && phone.connected == nil }
    private var colorIndex: Int { phone.lines.current?.colorIndex ?? 0 }
    private var remote: String { phone.caller ?? phone.number }

    var body: some View {
        VStack(spacing: 24) {
            Spacer()
            VStack(spacing: 14) {
                Pulse(active: phone.connected == nil, color: Theme.color(colorIndex)) {
                    Avatar(symbol: incoming ? "phone.arrow.down.left.fill" : "person.fill",
                           colorIndex: Theme.index(for: remote), size: 112)
                }
                Text(remote)
                    .font(.system(size: 36, weight: .bold, design: .rounded))
                    .minimumScaleFactor(0.5).lineLimit(1)
                Group {
                    if let date = phone.connected {
                        Label { Text(date, style: .timer).monospacedDigit() } icon: { Image(systemName: "waveform") }
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.green)
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .background(.green.opacity(0.14), in: .capsule)
                    } else {
                        Text(phone.status).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                if let line = phone.lines.current {
                    Label(line.name, systemImage: "simcard.fill")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            GlassEffectContainer(spacing: 28) {
                VStack(spacing: 28) {
                    if !incoming {
                        HStack(spacing: 28) {
                            control(phone.muted ? "Activar micro" : "Silenciar",
                                    symbol: phone.muted ? "mic.slash.fill" : "mic.fill",
                                    on: phone.muted) { phone.toggleMute() }
                            control("Altavoz", symbol: phone.speaker ? "speaker.wave.3.fill" : "speaker.fill",
                                    on: phone.speaker) { phone.toggleSpeaker() }
                        }
                        .disabled(phone.connected == nil)
                    }
                    HStack(spacing: 56) {
                        round(incoming ? "Rechazar" : "Colgar", symbol: "phone.down.fill", tint: .red) { phone.end() }
                        if incoming {
                            round("Contestar", symbol: "phone.fill", tint: .green) { phone.answer() }
                        }
                    }
                }
            }
            Spacer().frame(height: 24)
        }
        .padding()
        .frame(maxWidth: .infinity)
        .background(AmbientBackground(colorIndex: colorIndex))
    }

    private func control(_ title: String, symbol: String, on: Bool, action: @escaping () -> Void) -> some View {
        VStack(spacing: 8) {
            Button(action: action) {
                Image(systemName: symbol).font(.title2)
                    .frame(width: 72, height: 72)
                    .foregroundStyle(on ? Color.black : Color.primary)
            }
            .buttonStyle(.plain)
            .glassEffect(on ? .regular.tint(.white).interactive() : .regular.interactive(), in: .circle)
            .accessibilityLabel(title)
            .accessibilityAddTraits(on ? .isSelected : [])
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func round(_ title: String, symbol: String, tint: Color, action: @escaping () -> Void) -> some View {
        VStack(spacing: 8) {
            Button(action: action) {
                Image(systemName: symbol).font(.title)
                    .frame(width: 76, height: 76)
            }
            .buttonStyle(.glassProminent).buttonBorderShape(.circle).tint(tint)
            .accessibilityLabel(title)
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// Soft expanding rings while a call is ringing or connecting.
private struct Pulse<Content: View>: View {
    let active: Bool
    let color: Color
    @ViewBuilder var content: Content
    @State private var expand = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        content
            .background {
                if active && !reduceMotion {
                    ZStack {
                        ForEach(0..<2) { ring in
                            Circle()
                                .stroke(color.opacity(0.35), lineWidth: 2)
                                .scaleEffect(expand ? 1.9 : 1)
                                .opacity(expand ? 0 : 1)
                                .animation(.easeOut(duration: 1.8).repeatForever(autoreverses: false).delay(Double(ring) * 0.9),
                                           value: expand)
                        }
                    }
                }
            }
            .onAppear { expand = true }
    }
}

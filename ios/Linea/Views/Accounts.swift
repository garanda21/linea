import SwiftUI

struct Accounts: View {
    @Bindable var phone: Phone
    let edit: (Account) -> Void
    let remove: (Account) -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    receivingCard
                    ForEach(phone.lines.accounts) { line in
                        AccountCard(
                            account: line,
                            selected: phone.lines.selected == line.id,
                            result: phone.results[line.id],
                            checking: phone.probe.account == line || phone.listeningAccount == line.id,
                            select: { phone.select(line) },
                            edit: { edit(line) },
                            remove: { remove(line) }
                        )
                    }
                    if phone.lines.accounts.isEmpty {
                        VStack(spacing: 12) {
                            Avatar(symbol: "person.crop.circle.badge.plus", colorIndex: 0, size: 60)
                            Text("Sin cuentas").font(.headline)
                            Button("Añadir cuenta", systemImage: "plus") { edit(Account()) }
                                .buttonStyle(.glassProminent)
                        }
                        .padding(24)
                        .frame(maxWidth: .infinity)
                        .glassEffect(.regular, in: .rect(cornerRadius: 28))
                    }
                }
                .padding()
            }
            .background(AmbientBackground())
            .navigationTitle("Cuentas")
            .toolbar {
                Button("Añadir cuenta", systemImage: "plus") { edit(Account()) }
            }
        }
    }

    private var receivingCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: $phone.receiving) {
                Label("Recibir llamadas", systemImage: "phone.arrow.down.left.fill").font(.headline)
            }
            Text(phone.lines.current?.kind == .server
                 ? (phone.wakes
                    ? "El servidor de casa pasa las llamadas de tu línea a este iPhone, también con Línea cerrada. Necesitas estar en casa o conectado a la VPN."
                    : "Solo en la cuenta seleccionada mientras Línea esté abierta. El servidor de casa pasa las llamadas de tu línea a este iPhone.")
                 : "Solo en la cuenta seleccionada mientras Línea esté abierta. Puede afectar a otros teléfonos que usen la misma línea.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding(18)
        .glassEffect(.regular.tint(Theme.accent.opacity(0.08)), in: .rect(cornerRadius: 26))
    }
}

private struct AccountCard: View {
    let account: Account
    let selected: Bool
    let result: RegistrationResult?
    let checking: Bool
    let select: () -> Void
    let edit: () -> Void
    let remove: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            Button(action: select) {
                HStack(spacing: 14) {
                    Avatar(text: account.initials, symbol: account.symbol, colorIndex: account.colorIndex, size: 56)
                        .overlay(alignment: .bottomTrailing) {
                            if selected {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.title3)
                                    .foregroundStyle(.white, Theme.accent)
                                    .background(Circle().fill(.background).padding(2))
                                    .offset(x: 4, y: 4)
                            }
                        }
                    VStack(alignment: .leading, spacing: 6) {
                        Text(account.name).font(.title3.bold()).lineLimit(1)
                        Text(account.subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                        RegistrationPill(result: result, checking: checking)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityHint("Selecciona esta cuenta para llamar")
            Menu("Más", systemImage: "ellipsis") {
                Button("Editar", systemImage: "pencil", action: edit)
                Button("Eliminar", systemImage: "trash", role: .destructive, action: remove)
            }
            .labelStyle(.iconOnly)
            .font(.title3)
            .frame(minWidth: 44, minHeight: 44)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular.tint(Theme.color(account.colorIndex).opacity(selected ? 0.14 : 0.05)),
                     in: .rect(cornerRadius: 28))
        .overlay {
            if selected {
                RoundedRectangle(cornerRadius: 28).strokeBorder(Theme.color(account.colorIndex).opacity(0.45), lineWidth: 1.5)
            }
        }
        .contextMenu {
            Button("Editar", systemImage: "pencil", action: edit)
            Button("Eliminar", systemImage: "trash", role: .destructive, action: remove)
        }
    }
}

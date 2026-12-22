import SwiftUI

@main
struct LineaApp: App {
    @Environment(\.scenePhase) private var phase
    // Created at launch, also in the background: a VoIP push needs its delegate right away.
    private let phone = Phone()

    var body: some Scene {
        WindowGroup {
            Home(phone: phone)
                .task { await phone.load() }
                .onChange(of: phase, initial: true) {
                    switch phase {
                    case .active: phone.activate()
                    case .background: phone.background()
                    default: break
                    }
                }
        }
    }
}

struct Home: View {
    @Bindable var phone: Phone
    @State private var draft: Account?
    @State private var removal: Account?
    @State private var tab = 0

    var body: some View {
        Group {
            if !phone.ready {
                ZStack {
                    AmbientBackground()
                    if phone.loading {
                        ProgressView().controlSize(.large)
                    } else {
                        Button("Volver a abrir el llavero", systemImage: "key.fill") { Task { await phone.load() } }
                            .buttonStyle(.glassProminent).controlSize(.large)
                    }
                }
            } else if phone.lines.accounts.isEmpty && phone.records.isEmpty {
                Welcome { draft = Account() }
            } else if phone.active {
                Conversation(phone: phone)
            } else {
                TabView(selection: $tab) {
                    Tab("Teclado", systemImage: "circle.grid.3x3.fill", value: 0) {
                        if phone.lines.current != nil {
                            Dialer(phone: phone)
                        } else {
                            Welcome { draft = Account() }
                        }
                    }
                    Tab("Recientes", systemImage: "clock.fill", value: 1) {
                        Recents(phone: phone) { record in
                            Task {
                                var lines = phone.lines
                                lines.selected = record.accountID
                                guard await phone.store(lines) else {
                                    phone.error = "No se pudo seleccionar la cuenta."
                                    return
                                }
                                phone.number = record.number
                                tab = 0
                            }
                        }
                    }
                    Tab("Cuentas", systemImage: "person.crop.circle.fill", value: 2) {
                        Accounts(phone: phone, edit: { draft = $0 }, remove: { removal = $0 })
                    }
                }.disabled(phone.saving)
            }
        }
        .tint(Theme.accent)
        .sheet(item: $draft) { Editor(account: $0, phone: phone) }
        .confirmationDialog("¿Eliminar esta cuenta?", isPresented: Binding(
            get: { removal != nil }, set: { if !$0 { removal = nil } }
        ), titleVisibility: .visible, presenting: removal) { line in
            Button("Eliminar \(line.name)", role: .destructive) { phone.remove(line) }
        }
        .alert("Línea", isPresented: Binding(get: { phone.error != nil }, set: {
            if !$0 { phone.error = nil }
        })) {} message: { Text(phone.error ?? "") }
    }
}

/// First-run card shown when there is no account yet.
private struct Welcome: View {
    let add: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                HStack(spacing: -14) {
                    Avatar(symbol: "phone.fill", colorIndex: 0, size: 60)
                    Avatar(symbol: "waveform", colorIndex: 1, size: 60)
                    Avatar(symbol: "antenna.radiowaves.left.and.right", colorIndex: 3, size: 60)
                }
                Text("Tu línea en el iPhone").font(.title2.bold())
                Text("Añade los datos SIP de tu operador para hacer tu primera llamada.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button("Añadir cuenta", systemImage: "plus", action: add)
                    .buttonStyle(.glassProminent).controlSize(.large)
            }
            .padding(28)
            .frame(maxWidth: .infinity)
            .glassEffect(.regular, in: .rect(cornerRadius: 28))
            .padding()
            .containerRelativeFrame(.vertical) { size, _ in size }
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(AmbientBackground())
    }
}

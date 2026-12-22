import SwiftUI

struct Editor: View {
    @State var account: Account
    let phone: Phone
    @Environment(\.dismiss) private var dismiss
    @State private var failed = false

    @State private var probe = RegistrationProbe()
    @State private var draftResult: RegistrationResult?

    private var result: RegistrationResult? {
        phone.lines.accounts.contains(account) ? phone.results[account.id] : draftResult
    }

    private func check() {
        if phone.receiving, phone.lines.current == account {
            phone.refresh()
            return
        }
        probe.start(account) { value in
            if phone.lines.accounts.contains(account) {
                phone.results[account.id] = value
            } else {
                draftResult = value
            }
        }
    }

    /// Switching kind resets the fields that the other kind does not use.
    private var kind: Binding<Account.Kind> {
        Binding(get: { account.kind }, set: { value in
            guard value != account.kind else { return }
            account.kind = value
            account.password = ""
            if value == .server {
                account.user = Account.serverUser
                account.domain = ""
                account.server = ""
                account.auth = ""
                account.caller = ""
                account.useProxy = false
                account.proxy = ""
                account.tcp = false
                if account.name.isEmpty { account.name = "Servidor Línea" }
            } else {
                account.user = ""
                account.domain = ""
                if account.name == "Servidor Línea" { account.name = "" }
            }
        })
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(spacing: 10) {
                        Avatar(text: account.initials, symbol: account.symbol, colorIndex: account.colorIndex, size: 84)
                        Text(account.name.isEmpty ? "Nueva cuenta" : account.name)
                            .font(.title2.bold()).lineLimit(1)
                        if !account.domain.isEmpty {
                            Text(account.domain).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                }
                Section {
                    Picker("Tipo de cuenta", selection: kind) {
                        Text("Operador").tag(Account.Kind.carrier)
                        Text("Servidor Línea").tag(Account.Kind.server)
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(.init())
                } footer: {
                    Text(account.kind == .server
                         ? "El iPhone se registra en tu servidor de casa y el servidor mantiene la línea del operador."
                         : "El iPhone se registra directamente en tu operador.")
                }
                if account.kind == .server {
                    Section {
                        TextField("Nombre de la cuenta", text: $account.name)
                        TextField("Servidor (IP:puerto)", text: $account.domain)
                            .keyboardType(.URL)
                        SecureField("Contraseña del iPhone", text: $account.password)
                            .textContentType(.password)
                    } header: {
                        Text("Servidor Línea")
                    } footer: {
                        Text("Usa la dirección del servidor en tu red, por ejemplo 192.168.1.10:5080, y la contraseña LINEA_PHONE_PASSWORD de su configuración. El usuario es \(Account.serverUser). Solo funciona dentro de tu red; el audio viaja sin cifrar.")
                    }
                } else {
                    Section("Identidad") {
                        TextField("Nombre de la cuenta", text: $account.name)
                        TextField("Usuario SIP", text: $account.user)
                        SecureField("Contraseña", text: $account.password)
                            .textContentType(.password)
                        TextField("Nombre visible (opcional)", text: $account.caller)
                    }
                    Section {
                        TextField("Dominio", text: $account.domain)
                        TextField("Servidor de registro (opcional)", text: $account.server)
                        Picker("Transporte", selection: $account.tcp) {
                            Text("UDP").tag(false)
                            Text("TCP").tag(true)
                        }
                    } header: {
                        Text("Conexión")
                    } footer: {
                        Text("Usa host o host:puerto, sin sip://. Si dejas el servidor vacío, se usará el dominio. La señalización y el audio viajan sin cifrar. Usa una red de confianza.")
                    }
                    Section {
                        TextField("Usuario de autenticación (opcional)", text: $account.auth)
                        Toggle("Usar proxy de salida", isOn: $account.useProxy)
                        if account.useProxy {
                            TextField("Outbound proxy", text: $account.proxy)
                        }
                    } header: {
                        Text("Opciones avanzadas")
                    }
                }
                Section("Estado SIP") {
                    if probe.account != nil || phone.probe.account == account || (phone.listeningAccount == account.id && phone.lines.current == account) {
                        ProgressView("Consultando el servidor…")
                    } else {
                        RegistrationBadge(result: result, detailed: true)
                        Button("Comprobar registro", systemImage: "arrow.clockwise", action: check)
                            .disabled(!account.valid)
                    }
                }
                if !account.valid {
                    Text(account.kind == .server
                         ? "Indica nombre, la dirección del servidor y su contraseña. Los puertos admitidos van del 1 al 65535."
                         : "Indica nombre, usuario, contraseña, dominio y, si está activado, un proxy válido. Los puertos admitidos van del 1 al 65535.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .scrollContentBackground(.hidden)
            .background(AmbientBackground(colorIndex: account.colorIndex))
            .onChange(of: account) { probe.cancel(); draftResult = nil }
            .onDisappear { probe.cancel() }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .navigationTitle("Cuenta SIP")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar", systemImage: "xmark") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Guardar", systemImage: "checkmark") {
                        Task {
                            var updated = phone.lines
                            updated.save(account)
                            if await phone.store(updated) {
                                if let draftResult, !phone.receiving || updated.current != account { phone.results[account.id] = draftResult }
                                dismiss()
                            } else { failed = true }
                        }
                    }
                    .disabled(!account.valid || phone.saving || probe.account != nil)
                }
            }
            .interactiveDismissDisabled(phone.saving)
            .alert("No se pudo guardar en el llavero", isPresented: $failed) {}
        }
    }
}

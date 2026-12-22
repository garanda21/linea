import SwiftUI

struct RegistrationResult {
    enum Outcome: Equatable {
        case available, registered, online(Date), failed(String)
    }

    let outcome: Outcome
    var date = Date()

    func isRecent(at now: Date) -> Bool {
        if case .online(let until) = outcome { return now < until }
        return (0..<60).contains(now.timeIntervalSince(date))
    }

    var title: String {
        switch outcome {
        case .online: "En línea"
        case .available: "Servidor disponible"
        case .registered: "Registro aceptado"
        case .failed: "Error de registro"
        }
    }
}

struct RegistrationBadge: View {
    let result: RegistrationResult?
    var checking = false
    var detailed = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 5)) { context in
            if checking {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Comprobando…")
                }
            } else if let result {
                let fresh = result.isRecent(at: context.date)
                let failed = if case .failed = result.outcome { true } else { false }
                HStack(spacing: 8) {
                    Image(systemName: fresh ? (failed ? "exclamationmark.circle.fill" : "checkmark.circle.fill") : "clock")
                        .foregroundStyle(fresh ? (failed ? Color.red : Color.green) : Color.secondary)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 5) {
                            Text(fresh ? result.title : "Última consulta")
                            Text(result.date, style: .time).foregroundStyle(.secondary)
                        }
                        if detailed {
                            if !fresh { Text(result.title).foregroundStyle(.secondary) }
                            switch result.outcome {
                            case .online:
                                Text("Puedes recibir llamadas mientras Línea esté abierta.").foregroundStyle(.secondary)
                            case .available:
                                Text("El servidor respondió. La cuenta se registra al llamar.")
                                    .foregroundStyle(.secondary)
                            case .registered:
                                Text("El servidor aceptó el registro al marcar.")
                                    .foregroundStyle(.secondary)
                            case .failed(let reason):
                                Text(reason).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .accessibilityElement(children: .combine)
            } else {
                Label("Sin comprobar", systemImage: "circle.dotted").foregroundStyle(.secondary)
            }
        }
        .font(detailed ? .callout : .caption)
    }
}

/// Compact capsule version of the registration state, for cards.
struct RegistrationPill: View {
    let result: RegistrationResult?
    var checking = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 5)) { context in
            if checking {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text("Comprobando…")
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(.secondary.opacity(0.12), in: .capsule)
            } else if let result {
                let fresh = result.isRecent(at: context.date)
                let failed = if case .failed = result.outcome { true } else { false }
                if fresh {
                    Pill(text: result.title, symbol: failed ? "exclamationmark.circle.fill" : "checkmark.circle.fill",
                         color: failed ? .red : .green)
                } else {
                    Pill(text: "Consultado \(result.date.formatted(date: .omitted, time: .shortened))",
                         symbol: "clock", color: .secondary)
                }
            } else {
                Pill(text: "Sin comprobar", symbol: "circle.dotted", color: .secondary)
            }
        }
    }
}

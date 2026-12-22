import Foundation
import Observation

@MainActor @Observable
final class RegistrationProbe {
    private(set) var account: Account?
    private var session: Session?
    private var timeout: Task<Void, Never>?

    func cancel() {
        timeout?.cancel()
        timeout = nil
        session?.close()
        session = nil
        account = nil
    }

    func start(_ line: Account, completion: @escaping (RegistrationResult) -> Void) {
        cancel()
        account = line
        let finish: (RegistrationResult.Outcome) -> Void = { [weak self] outcome in
            guard let self, self.account == line else { return }
            self.cancel()
            completion(RegistrationResult(outcome: outcome))
        }
        do {
            session = try Session(line, "") { event in
                switch event {
                case .registered: finish(.available)
                case .ended(let reason): finish(.failed(reason ?? "No se pudo consultar el servidor."))
                default: break
                }
            }
            session?.run()
            timeout = Task {
                try? await Task.sleep(for: .seconds(15))
                if !Task.isCancelled {
                    finish(.failed("Sin respuesta. Comprueba la red y el proxy de salida."))
                }
            }
        } catch { finish(.failed("No se pudo abrir la conexión.")) }
    }
}

struct ForegroundCheck {
    private var pending = true

    mutating func enteredBackground() { pending = true }

    mutating func activate() -> Bool {
        guard pending else { return false }
        pending = false
        return true
    }
}

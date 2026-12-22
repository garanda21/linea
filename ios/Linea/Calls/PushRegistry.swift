import Foundation
import PushKit

/// Receives VoIP pushes from the home server and the token it needs to send them.
@MainActor
final class PushRegistry: NSObject, @preconcurrency PKPushRegistryDelegate {
    private let registry = PKPushRegistry(queue: .main)
    var updated: () -> Void = {}
    /// Must report a call to CallKit before returning, or iOS terminates the app.
    var incoming: (UUID) -> Void = { _ in }

    var token: String? {
        registry.pushToken(for: .voIP).map { $0.map { String(format: "%02x", $0) }.joined() }
    }

    func start() {
        registry.delegate = self
        registry.desiredPushTypes = [.voIP]
    }

    func pushRegistry(_ registry: PKPushRegistry, didUpdate pushCredentials: PKPushCredentials, for type: PKPushType) {
        updated()
    }

    func pushRegistry(_ registry: PKPushRegistry, didInvalidatePushTokenFor type: PKPushType) {}

    func pushRegistry(_ registry: PKPushRegistry, didReceiveIncomingVoIPPushWith payload: PKPushPayload,
                      metadata: PKVoIPPushMetadata, withCompletionHandler completion: @escaping () -> Void) {
        print("[Linea] VoIP push mustReport=\(metadata.mustReport)")
        // Not required while the app is open, during a call, or when the push is late.
        if metadata.mustReport { incoming(Self.call(payload.dictionaryPayload)) }
        completion()
    }

    static func call(_ payload: [AnyHashable: Any]) -> UUID {
        (payload["call"] as? String).flatMap(UUID.init) ?? UUID()
    }
}

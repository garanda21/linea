import Foundation
import Vapor

@main
enum Server {
    static func main() async throws {
        let app = try await Application.make(.detect())
        do {
            let environment = ProcessInfo.processInfo.environment
            let config = try ARIConfig.load(environment)
            if let push = try PushConfig.load(environment) { pushRoutes(app, push) }
            app.http.client.configuration.redirectConfiguration = .disallow
            app.get("healthz") { _ in ["status": "ok"] }
            app.get("readyz") { request async throws -> Response in
                guard let config else { return try readiness(.unconfigured) }
                var headers = HTTPHeaders()
                headers.basicAuthorization = BasicAuthorization(username: config.username, password: config.password)
                do {
                    let response = try await request.client.get(config.endpoint, headers: headers) {
                        $0.timeout = .seconds(3)
                    }
                    guard response.status == .ok, let body = response.body,
                          ARIConfig.validInfo(Data(buffer: body)) else { return try readiness(.unavailable) }
                    return try readiness(.connected)
                } catch {
                    return try readiness(.unavailable)
                }
            }
            try await app.execute()
        } catch {
            try? await app.asyncShutdown()
            // Rethrowing from main would crash with a long backtrace that hides the reason.
            FileHandle.standardError.write(Data("\(error)\n".utf8))
            exit(1)
        }
        try await app.asyncShutdown()
    }

    enum State: String { case unconfigured, unavailable, connected }

    static func readiness(_ state: State) throws -> Response {
        let result = Response(status: state == .connected ? .ok : .serviceUnavailable)
        try result.content.encode(["asterisk": state.rawValue])
        return result
    }
}

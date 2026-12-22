import Foundation
import Testing
@testable import LineaServer

@Test func configuration() throws {
    #expect(try ARIConfig.load([:]) == nil)
    #expect(throws: ARIConfig.ConfigurationError.self) { try ARIConfig.load(["ARI_URL": "http://pbx"]) }
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    try "fixture\n".write(to: file, atomically: true, encoding: .utf8)
    var env = ["ARI_URL": "http://pbx:8088/", "ARI_USERNAME": "linea", "ARI_PASSWORD_FILE": file.path]
    let config = try #require(try ARIConfig.load(env))
    #expect(config.endpoint.string == "http://pbx:8088/ari/asterisk/info")
    #expect(config.password == "fixture")
    env["ARI_URL"] = "https://user:pass@pbx"
    #expect(throws: ARIConfig.ConfigurationError.self) { try ARIConfig.load(env) }
}

@Test func asteriskInfo() {
    #expect(ARIConfig.validInfo(Data(#"{"system":{"version":"22"}}"#.utf8)))
    #expect(!ARIConfig.validInfo(Data("{}".utf8)))
}

@Test func readiness() throws {
    #expect(try Server.readiness(.unconfigured).status.code == 503)
    #expect(try Server.readiness(.unavailable).status.code == 503)
    #expect(try Server.readiness(.connected).status.code == 200)
}

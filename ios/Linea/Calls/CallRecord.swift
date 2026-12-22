import Foundation

struct CallRecord: Identifiable, Codable {
    enum Kind: String, Codable {
        case incoming, outgoing, missed, declined, unanswered, failed

        var label: String {
            switch self {
            case .incoming: "Entrante"
            case .outgoing: "Saliente"
            case .missed: "Perdida"
            case .declined: "Rechazada"
            case .unanswered: "Saliente sin respuesta"
            case .failed: "Saliente fallida"
            }
        }

        var icon: String {
            switch self {
            case .incoming: "phone.arrow.down.left.fill"
            case .missed: "phone.arrow.down.left.fill"
            case .declined: "phone.down.fill"
            default: "phone.arrow.up.right.fill"
            }
        }
    }

    let id: UUID
    let accountID: UUID
    let accountName: String
    let number: String
    let date: Date
    let seconds: Int?
    let kind: Kind

    init(id: UUID, account: Account, number: String, date: Date, connected: Date?,
         incoming: Bool, declined: Bool, failed: Bool, end: Date = Date()) {
        self.id = id
        accountID = account.id
        accountName = account.name
        self.number = number
        self.date = date
        seconds = connected.map { max(0, Int(end.timeIntervalSince($0))) }
        if connected != nil { kind = incoming ? .incoming : .outgoing }
        else if incoming { kind = declined ? .declined : .missed }
        else { kind = failed ? .failed : .unanswered }
    }
}

struct CallArchive {
    let directory: URL
    private var file: URL { directory.appending(path: "calls.json") }

    func read() throws -> [CallRecord] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        return try JSONDecoder().decode([CallRecord].self, from: Data(contentsOf: file))
    }

    func save(_ records: [CallRecord]) throws {
        var folder = directory
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var attributes = URLResourceValues()
        attributes.isExcludedFromBackup = true
        try folder.setResourceValues(attributes)
        try JSONEncoder().encode(records).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}

import Foundation

struct RecentApplicationExit: Equatable {
    let application: StoredApplication
    let time: Date
}

struct ApplicationExitHistory {
    static let limit = 10
    static let lifetime: TimeInterval = 10 * 60

    private(set) var entries: [RecentApplicationExit] = []

    mutating func record(_ application: StoredApplication, now: Date) {
        entries = Array(([RecentApplicationExit(application: application, time: now)] +
            current(at: now).filter { $0.application.id != application.id }).prefix(Self.limit))
    }

    func current(at now: Date) -> [RecentApplicationExit] {
        entries.filter { now.timeIntervalSince($0.time) < Self.lifetime }
    }
}

enum ApplicationPresence: Int, CaseIterable {
    case recentlyExited, previousForeground, running, inactive

    var title: String {
        switch self {
        case .recentlyExited: "刚退出"
        case .previousForeground: "刚才在用"
        case .running: "运行中"
        case .inactive: "未运行"
        }
    }
}

struct ApplicationActivity: Equatable {
    struct Row: Identifiable, Equatable {
        let application: StoredApplication
        let presence: ApplicationPresence
        let exitedAt: Date?
        var id: String { application.id }
    }

    var running: [StoredApplication] = []
    var recent: [RecentApplicationExit] = []
    var foregroundID: String?

    func rows(configured: [StoredApplication]) -> [Row] {
        let runningByID = Dictionary(running.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let recentByID = Dictionary(recent.map { ($0.application.id, $0) }, uniquingKeysWith: { first, _ in first })
        let records = Dictionary((configured + running + recent.map(\.application)).map { ($0.id, $0) },
                                 uniquingKeysWith: { first, _ in first })
        return records.values.map { app in
            let exit = recentByID[app.id]
            if runningByID[app.id] != nil {
                return Row(application: app, presence: app.id == foregroundID ? .previousForeground : .running,
                           exitedAt: nil)
            }
            return Row(application: app, presence: exit == nil ? .inactive : .recentlyExited, exitedAt: exit?.time)
        }.sorted { lhs, rhs in
            if lhs.presence != rhs.presence { return lhs.presence.rawValue < rhs.presence.rawValue }
            if let left = lhs.exitedAt, let right = rhs.exitedAt, left != right { return left > right }
            let order = lhs.application.name.localizedStandardCompare(rhs.application.name)
            return order == .orderedSame ? lhs.id < rhs.id : order == .orderedAscending
        }
    }
}

enum UpdateState: Equatable, Sendable {
    case preparing
    case idle
    case checking
    case upToDate
    case available(version: String)
    case failed(String)
}

@MainActor
protocol UpdateChecking: AnyObject {
    var canCheckForUpdates: Bool { get }
    func checkForUpdates()
}

enum UpdateReport: Equatable, Sendable {
    case availabilityChanged(Bool)
    case foundUpdate(version: String)
    case noUpdateFound
    case cancelledByUser
    case failed(message: String)
    case updateCycleFinished
}

import Foundation
import Observation

@Observable
@MainActor
final class UpdateViewModel {
    private(set) var state: UpdateState = .idle

    let installedVersion: String
    let canonicalVersion: String

    private(set) var isAvailable = false
    private var mechanismCanCheck = false

    @ObservationIgnored
    private weak var checker: (any UpdateChecking)?

    init(
        installedVersion: String = AppMetadata.displayVersion,
        canonicalVersion: String = AppMetadata.canonicalVersion
    ) {
        self.installedVersion = installedVersion
        self.canonicalVersion = canonicalVersion
    }

    func attach(_ checker: any UpdateChecking) {
        self.checker = checker
        isAvailable = true
        mechanismCanCheck = checker.canCheckForUpdates
        state = .idle
    }

    func beginPreparing() { state = .preparing }

    func startupFailed() {
        checker = nil
        isAvailable = false
        mechanismCanCheck = false
        state = .failed(appLocalized(
            "update.error.preparation",
            fallback: "Couldn't prepare updates. Restart the app."
        ))
    }

    var canCheck: Bool {
        guard checker != nil, isAvailable else {
            return false
        }
        return state != .checking && state != .preparing && mechanismCanCheck
    }

    var installedVersionDescription: String {
        if installedVersion == canonicalVersion {
            return String(
                format: appLocalized("update.installed.version", fallback: "Version %@ is installed"),
                installedVersion
            )
        }
        return String(
            format: appLocalized(
                "update.installed.versionWithBuild",
                fallback: "Version %@ (%@) is installed"
            ),
            installedVersion,
            canonicalVersion
        )
    }

    func checkForUpdates() {
        guard let checker, canCheck else {
            if checker == nil && state == .idle {
                state = .failed(appLocalized(
                    "update.error.unavailable",
                    fallback: "Updates aren't available in this build."
                ))
            }
            return
        }

        guard checker.canCheckForUpdates else {
            if mechanismCanCheck {
                mechanismCanCheck = false
            }
            return
        }

        state = .checking
        checker.checkForUpdates()
    }

    func handle(_ report: UpdateReport) {
        switch report {
        case let .availabilityChanged(available):
            if mechanismCanCheck != available {
                mechanismCanCheck = available
            }
        case let .foundUpdate(version):
            state = .available(version: version)
        case .noUpdateFound:
            state = .upToDate
        case .cancelledByUser:
            state = .idle
        case let .failed(message):
            state = .failed(message)
        case .updateCycleFinished:
            if state == .checking {
                state = .idle
            }
        }
    }
}

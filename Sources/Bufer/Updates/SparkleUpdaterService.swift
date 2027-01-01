import AppKit
import Foundation
import Sparkle

@MainActor
final class SparkleUpdaterService: UpdateChecking {
    private let controller: SPUStandardUpdaterController
    private let bridge: SparkleDelegateBridge
    private let report: (UpdateReport) -> Void
    private var availabilityObservation: NSKeyValueObservation?
    private var started = false

    init(report: @escaping (UpdateReport) -> Void) {
        self.report = report
        bridge = SparkleDelegateBridge(report: report)
        controller = SPUStandardUpdaterController(
            startingUpdater: false,
            updaterDelegate: bridge,
            userDriverDelegate: bridge
        )
    }

    func start() throws {
        guard !started else { return }
        try controller.updater.start()
        started = true
        availabilityObservation = controller.updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] _, _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self?.reportCurrentAvailability()
                }
            } else {
                Task { @MainActor [weak self] in
                    self?.reportCurrentAvailability()
                }
            }
        }
    }

    private func reportCurrentAvailability() {
        report(.availabilityChanged(controller.updater.canCheckForUpdates))
    }

    var canCheckForUpdates: Bool {
        controller.updater.canCheckForUpdates
    }

    func checkForUpdates() {
        // A menu-bar application has no window to show the update panel over,
        // so it has to come forward on its own.
        NSApplication.shared.activate()
        controller.updater.checkForUpdates()
    }
}

@MainActor
private final class SparkleDelegateBridge: NSObject, SPUUpdaterDelegate,
    SPUStandardUserDriverDelegate
{
    private let report: (UpdateReport) -> Void

    init(report: @escaping (UpdateReport) -> Void) {
        self.report = report
        super.init()
    }

    nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        report(.foundUpdate(version: item.displayVersionString))
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater) {
        report(.noUpdateFound)
    }

    func updater(
        _ updater: SPUUpdater,
        didFinishUpdateCycleFor updateCheck: SPUUpdateCheck,
        error: (any Error)?
    ) {
        guard let error = error as NSError? else {
            report(.updateCycleFinished)
            return
        }
        report(UpdateErrorMapping.report(forError: error))
    }

    func updater(_ updater: SPUUpdater, didAbortWithError error: any Error) {
        report(UpdateErrorMapping.report(forError: error as NSError))
    }
}

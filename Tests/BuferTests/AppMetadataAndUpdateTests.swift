import Foundation
import Sparkle
import XCTest
@testable import Bufer

final class AppMetadataTests: XCTestCase {
    func testMenuHeaderContainsNameVersionAndDistinctBuild() {
        let cases: [(version: String, build: String, expected: String)] = [
            ("1.2", "7", "Bufer 1.2 (7)"),
            ("1.0", "1.0-beta", "Bufer 1.0 (1.0-beta)")
        ]
        for testCase in cases {
            XCTAssertEqual(
                AppMetadata.menuHeader(info: [
                    "CFBundleShortVersionString": testCase.version,
                    "CFBundleVersion": testCase.build
                ]),
                testCase.expected
            )
        }
    }

    func testMenuHeaderDoesNotRepeatMatchingCalendarVersion() {
        let info: [String: Any] = [
            "CFBundleShortVersionString": "26.12.19.1",
            "CFBundleVersion": "26.12.19.1"
        ]
        XCTAssertEqual(AppMetadata.displayVersion(info: info), "26.12.19.1")
        XCTAssertEqual(AppMetadata.canonicalVersion(info: info), "26.12.19.1")
        XCTAssertEqual(AppMetadata.menuHeader(info: info), "Bufer 26.12.19.1")
    }

    func testMissingMetadataFallsBackToPlaceholder() {
        XCTAssertEqual(AppMetadata.displayVersion(info: [:]), "—")
        XCTAssertEqual(AppMetadata.canonicalVersion(info: [:]), "—")
        XCTAssertEqual(AppMetadata.menuHeader(info: [:]), "Bufer —")
    }
}

final class UpdateErrorMappingTests: XCTestCase {
    private let genericFailure = UpdateReport.failed(
        message: "Couldn't check for updates. Try again later."
    )
    private let connectivityFailure = UpdateReport.failed(
        message: "Couldn't download the update. Check your connection."
    )
    private let readDataFailure = UpdateReport.failed(
        message: "Couldn't read the update information."
    )
    private let authenticityFailure = UpdateReport.failed(
        message: "Couldn't verify the update's authenticity."
    )

    private func sparkleReport(_ code: Int) -> UpdateReport {
        UpdateErrorMapping.report(forErrorCode: code, domain: SUSparkleErrorDomain)
    }

    func testAbsenceOfUpdateAndUserCancellation() {
        let noUpdateCode = Int(SUError.noUpdateError.rawValue)
        XCTAssertEqual(sparkleReport(noUpdateCode), .noUpdateFound)
        XCTAssertEqual(
            UpdateErrorMapping.report(forError: NSError(domain: SUSparkleErrorDomain, code: noUpdateCode)),
            .noUpdateFound
        )

        let canceledCode = Int(SUError.installationCanceledError.rawValue)
        let authorizeLaterCode = Int(SUError.installationAuthorizeLaterError.rawValue)
        XCTAssertEqual(sparkleReport(canceledCode), .cancelledByUser)
        XCTAssertEqual(sparkleReport(authorizeLaterCode), .cancelledByUser)
    }

    func testSpecialCodesOutsideSparkleDomainAreGenericFailuresWithoutLeakingDetails() {
        for code in [
            Int(SUError.noUpdateError.rawValue),
            Int(SUError.installationCanceledError.rawValue)
        ] {
            let rawDetail = "Raw system failure detail \(code)"
            let strayError = NSError(
                domain: "NSPOSIXErrorDomain",
                code: code,
                userInfo: [NSLocalizedDescriptionKey: rawDetail]
            )
            let report = UpdateErrorMapping.report(forError: strayError)
            XCTAssertEqual(report, genericFailure)
            guard case let .failed(message) = report else {
                return XCTFail("Expected failure report")
            }
            XCTAssertFalse(message.contains(rawDetail))
            XCTAssertFalse(message.contains("\(code)"))
        }
    }

    func testRunningFromDiskImageAndTranslocatedAreExplained() {
        guard case let .failed(diskMessage) = sparkleReport(
            Int(SUError.runningFromDiskImageError.rawValue)
        ) else {
            return XCTFail("Expected disk image failure")
        }
        XCTAssertTrue(diskMessage.contains("Applications"))

        guard case let .failed(translocatedMessage) = sparkleReport(
            Int(SUError.runningTranslocated.rawValue)
        ) else {
            return XCTFail("Expected translocated failure")
        }
        XCTAssertTrue(translocatedMessage.contains("Applications"))
    }

    func testAuthenticityDownloadInsecureFeedAndReadDataMapping() {
        XCTAssertEqual(
            sparkleReport(Int(SUError.signatureError.rawValue)),
            authenticityFailure
        )
        XCTAssertEqual(
            sparkleReport(Int(SUError.downloadError.rawValue)),
            connectivityFailure
        )
        XCTAssertEqual(
            sparkleReport(Int(SUError.insecureFeedURLError.rawValue)),
            .failed(message: "The update feed URL must use HTTPS.")
        )
        XCTAssertEqual(
            sparkleReport(Int(SUError.appcastParseError.rawValue)),
            readDataFailure
        )
        XCTAssertEqual(
            sparkleReport(Int(SUError.appcastError.rawValue)),
            readDataFailure
        )
        XCTAssertEqual(
            sparkleReport(Int(SUError.resumeAppcastError.rawValue)),
            readDataFailure
        )
        XCTAssertEqual(
            sparkleReport(Int(SUError.temporaryDirectoryError.rawValue)),
            connectivityFailure
        )
        XCTAssertEqual(sparkleReport(4005), .failed(message: "Couldn't install the update."))
        XCTAssertEqual(sparkleReport(99_999), genericFailure)
    }

    func testNoFailureMessageLeaksTechnicalDetails() {
        for code in [0, 1, 3, 1000, 1003, 1005, 2000, 3002, 4005, 5000, 12_345] {
            guard case let .failed(message) = sparkleReport(code) else {
                continue
            }
            XCTAssertFalse(message.contains("\(code)"))
            XCTAssertFalse(message.lowercased().contains("error"))
        }
    }

    func testConnectivityURLErrorsMapToDownloadGuidance() {
        let syntheticURL = "https://updates.example.invalid/feed/appcast.xml?secret=1"
        for code in [
            NSURLErrorNotConnectedToInternet,
            NSURLErrorTimedOut,
            NSURLErrorCannotFindHost,
            NSURLErrorCannotConnectToHost,
            NSURLErrorNetworkConnectionLost,
            NSURLErrorDNSLookupFailed
        ] {
            let systemDescription = "Synthetic failure \(code) for \(syntheticURL)"
            let error = NSError(
                domain: NSURLErrorDomain,
                code: code,
                userInfo: [
                    NSLocalizedDescriptionKey: systemDescription,
                    NSURLErrorFailingURLErrorKey: URL(string: syntheticURL)!
                ]
            )
            let report = UpdateErrorMapping.report(forError: error)
            XCTAssertEqual(report, connectivityFailure)
            XCTAssertEqual(
                UpdateErrorMapping.report(forErrorCode: code, domain: NSURLErrorDomain),
                connectivityFailure
            )
            guard case let .failed(message) = report else {
                return XCTFail("Expected connectivity failure")
            }
            XCTAssertFalse(message.contains(syntheticURL))
            XCTAssertFalse(message.contains(systemDescription))
            XCTAssertFalse(message.contains("\(code)"))
        }

        for code in [
            NSURLErrorBadURL,
            NSURLErrorCancelled,
            NSURLErrorBadServerResponse,
            NSURLErrorCannotParseResponse
        ] {
            let error = NSError(domain: NSURLErrorDomain, code: code)
            XCTAssertEqual(UpdateErrorMapping.report(forError: error), genericFailure)
        }
    }

    func testTLSCertificateErrorsMapToAuthenticityWarning() {
        let syntheticURL = "https://updates.example.invalid/feed/appcast.xml?token=secret"
        let tlsCodes = [
            NSURLErrorSecureConnectionFailed,
            NSURLErrorServerCertificateUntrusted,
            NSURLErrorServerCertificateHasBadDate,
            NSURLErrorServerCertificateNotYetValid,
            NSURLErrorServerCertificateHasUnknownRoot,
            NSURLErrorClientCertificateRejected,
            NSURLErrorClientCertificateRequired
        ]

        for tlsCode in tlsCodes {
            let tlsError = NSError(
                domain: NSURLErrorDomain,
                code: tlsCode,
                userInfo: [
                    NSLocalizedDescriptionKey: "TLS failure \(tlsCode) for \(syntheticURL)",
                    NSURLErrorFailingURLErrorKey: URL(string: syntheticURL)!
                ]
            )

            let directReport = UpdateErrorMapping.report(forError: tlsError)
            XCTAssertEqual(directReport, authenticityFailure)
            XCTAssertEqual(
                UpdateErrorMapping.report(forErrorCode: tlsCode, domain: NSURLErrorDomain),
                authenticityFailure
            )

            for sparkleCode in [
                Int(SUError.downloadError.rawValue),
                Int(SUError.appcastError.rawValue),
                Int(SUError.resumeAppcastError.rawValue),
                Int(SUError.appcastParseError.rawValue)
            ] {
                let wrapped = NSError(
                    domain: SUSparkleErrorDomain,
                    code: sparkleCode,
                    userInfo: [
                        NSLocalizedDescriptionKey: "Outer Sparkle error \(syntheticURL)",
                        NSUnderlyingErrorKey: tlsError
                    ]
                )
                let report = UpdateErrorMapping.report(forError: wrapped)
                XCTAssertEqual(report, authenticityFailure)
                guard case let .failed(message) = report else {
                    return XCTFail("Expected authenticity failure")
                }
                XCTAssertFalse(message.contains(syntheticURL))
                XCTAssertFalse(message.contains("TLS failure"))
                XCTAssertFalse(message.contains("\(tlsCode)"))
            }
        }

        let deepTLS = NSError(domain: NSURLErrorDomain, code: NSURLErrorServerCertificateUntrusted)
        let intermediateConnectivity = NSError(
            domain: NSURLErrorDomain,
            code: NSURLErrorCannotConnectToHost,
            userInfo: [NSUnderlyingErrorKey: deepTLS]
        )
        let deepWrapped = NSError(
            domain: SUSparkleErrorDomain,
            code: Int(SUError.downloadError.rawValue),
            userInfo: [NSUnderlyingErrorKey: intermediateConnectivity]
        )
        XCTAssertEqual(UpdateErrorMapping.report(forError: deepWrapped), authenticityFailure)

        let multipleWrapped = NSError(
            domain: SUSparkleErrorDomain,
            code: Int(SUError.appcastError.rawValue),
            userInfo: [
                NSMultipleUnderlyingErrorsKey: [
                    NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut),
                    deepTLS
                ]
            ]
        )
        XCTAssertEqual(UpdateErrorMapping.report(forError: multipleWrapped), authenticityFailure)

        let wrongDomain = NSError(
            domain: "NSPOSIXErrorDomain",
            code: NSURLErrorServerCertificateUntrusted
        )
        XCTAssertEqual(UpdateErrorMapping.report(forError: wrongDomain), genericFailure)
    }

    func testNestedConnectivityErrorsInsideSparkleFeedAndDownloadErrors() {
        let syntheticURL = "https://updates.example.invalid/appcast.xml"
        for urlCode in [NSURLErrorNotConnectedToInternet, NSURLErrorTimedOut] {
            let underlying = NSError(
                domain: NSURLErrorDomain,
                code: urlCode,
                userInfo: [
                    NSLocalizedDescriptionKey: "Raw transport failure \(urlCode)",
                    NSURLErrorFailingURLErrorKey: URL(string: syntheticURL)!
                ]
            )
            for sparkleCode in [
                Int(SUError.appcastError.rawValue),
                Int(SUError.resumeAppcastError.rawValue),
                Int(SUError.downloadError.rawValue)
            ] {
                let wrapped = NSError(
                    domain: SUSparkleErrorDomain,
                    code: sparkleCode,
                    userInfo: [
                        NSLocalizedDescriptionKey: "Outer description \(syntheticURL)",
                        NSUnderlyingErrorKey: underlying
                    ]
                )
                let report = UpdateErrorMapping.report(forError: wrapped)
                XCTAssertEqual(report, connectivityFailure)
                guard case let .failed(message) = report else {
                    return XCTFail("Expected connectivity failure")
                }
                XCTAssertFalse(message.contains(syntheticURL))
                XCTAssertFalse(message.contains("Raw transport failure"))
                XCTAssertFalse(message.contains("Outer description"))
            }
        }
    }

    func testConnectivityErrorInsideMultipleUnderlyingErrorsMapsToDownloadGuidance() {
        let connectivity = NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)
        let benign = NSError(domain: NSURLErrorDomain, code: NSURLErrorBadServerResponse)

        for sparkleCode in [
            Int(SUError.appcastError.rawValue),
            Int(SUError.resumeAppcastError.rawValue),
            Int(SUError.appcastParseError.rawValue),
            Int(SUError.downloadError.rawValue)
        ] {
            let wrapped = NSError(
                domain: SUSparkleErrorDomain,
                code: sparkleCode,
                userInfo: [NSMultipleUnderlyingErrorsKey: [benign, connectivity]]
            )
            XCTAssertEqual(UpdateErrorMapping.report(forError: wrapped), connectivityFailure)
        }
    }

    func testSparkleAuthenticitySiblingWinsOverConnectivityError() {
        let connectivity = NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet)
        let sparkleAuth = NSError(
            domain: SUSparkleErrorDomain,
            code: Int(SUError.signatureError.rawValue)
        )

        for sparkleCode in [
            Int(SUError.appcastError.rawValue),
            Int(SUError.resumeAppcastError.rawValue),
            Int(SUError.appcastParseError.rawValue),
            Int(SUError.downloadError.rawValue)
        ] {
            let wrapped = NSError(
                domain: SUSparkleErrorDomain,
                code: sparkleCode,
                userInfo: [NSMultipleUnderlyingErrorsKey: [connectivity, sparkleAuth]]
            )
            XCTAssertEqual(UpdateErrorMapping.report(forError: wrapped), authenticityFailure)
        }

        let nestedAuth = NSError(
            domain: NSURLErrorDomain,
            code: NSURLErrorCannotParseResponse,
            userInfo: [NSUnderlyingErrorKey: sparkleAuth]
        )
        let nestedWrapped = NSError(
            domain: SUSparkleErrorDomain,
            code: Int(SUError.appcastError.rawValue),
            userInfo: [NSMultipleUnderlyingErrorsKey: [connectivity, nestedAuth]]
        )
        XCTAssertEqual(UpdateErrorMapping.report(forError: nestedWrapped), authenticityFailure)

        let unrelatedAuthCode = NSError(
            domain: "NSPOSIXErrorDomain",
            code: Int(SUError.signatureError.rawValue)
        )
        let unrelatedWrapped = NSError(
            domain: SUSparkleErrorDomain,
            code: Int(SUError.appcastError.rawValue),
            userInfo: [NSMultipleUnderlyingErrorsKey: [connectivity, unrelatedAuthCode]]
        )
        XCTAssertEqual(UpdateErrorMapping.report(forError: unrelatedWrapped), connectivityFailure)
    }

    func testUnderlyingErrorTraversalRespectsDepthVisitedAndCycleBounds() {
        func chain(depth: Int, leaf: NSError) -> NSError {
            var current = leaf
            for index in 1..<depth {
                current = NSError(
                    domain: NSURLErrorDomain,
                    code: NSURLErrorBadServerResponse,
                    userInfo: [
                        NSLocalizedDescriptionKey: "Wrapper \(index)",
                        NSUnderlyingErrorKey: current
                    ]
                )
            }
            return current
        }

        let connectivity = NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)
        let appcastAtDepth8 = NSError(
            domain: SUSparkleErrorDomain,
            code: Int(SUError.appcastError.rawValue),
            userInfo: [NSUnderlyingErrorKey: chain(depth: 8, leaf: connectivity)]
        )
        XCTAssertEqual(UpdateErrorMapping.report(forError: appcastAtDepth8), connectivityFailure)

        let appcastAtDepth9 = NSError(
            domain: SUSparkleErrorDomain,
            code: Int(SUError.appcastError.rawValue),
            userInfo: [NSUnderlyingErrorKey: chain(depth: 9, leaf: connectivity)]
        )
        XCTAssertEqual(UpdateErrorMapping.report(forError: appcastAtDepth9), readDataFailure)

        let benign31 = (0..<31).map { _ in
            NSError(domain: NSURLErrorDomain, code: NSURLErrorBadServerResponse)
        }
        let atVisitedLimit = NSError(
            domain: SUSparkleErrorDomain,
            code: Int(SUError.appcastError.rawValue),
            userInfo: [NSMultipleUnderlyingErrorsKey: benign31 + [connectivity]]
        )
        XCTAssertEqual(UpdateErrorMapping.report(forError: atVisitedLimit), connectivityFailure)

        let beyondVisitedLimit = NSError(
            domain: SUSparkleErrorDomain,
            code: Int(SUError.appcastError.rawValue),
            userInfo: [
                NSMultipleUnderlyingErrorsKey: benign31 + [
                    NSError(domain: NSURLErrorDomain, code: NSURLErrorBadServerResponse),
                    connectivity
                ]
            ]
        )
        XCTAssertEqual(UpdateErrorMapping.report(forError: beyondVisitedLimit), readDataFailure)

        let cycleA = CyclicError(domain: NSURLErrorDomain, code: NSURLErrorBadServerResponse, userInfo: nil)
        let cycleB = CyclicError(domain: NSURLErrorDomain, code: NSURLErrorBadServerResponse, userInfo: nil)
        defer {
            cycleA.dynamicUserInfo.removeAll()
            cycleB.dynamicUserInfo.removeAll()
        }
        cycleA.dynamicUserInfo = [NSUnderlyingErrorKey: cycleB]
        cycleB.dynamicUserInfo = [NSUnderlyingErrorKey: cycleA]

        let pureCycle = NSError(
            domain: SUSparkleErrorDomain,
            code: Int(SUError.appcastError.rawValue),
            userInfo: [NSUnderlyingErrorKey: cycleA]
        )
        XCTAssertEqual(UpdateErrorMapping.report(forError: pureCycle), readDataFailure)

        let cycleThenConnectivity = NSError(
            domain: SUSparkleErrorDomain,
            code: Int(SUError.appcastError.rawValue),
            userInfo: [NSMultipleUnderlyingErrorsKey: [cycleA, connectivity]]
        )
        XCTAssertEqual(UpdateErrorMapping.report(forError: cycleThenConnectivity), connectivityFailure)

        let sparkleAuth = NSError(
            domain: SUSparkleErrorDomain,
            code: Int(SUError.signatureError.rawValue)
        )
        let cycleWithAuthSibling = NSError(
            domain: SUSparkleErrorDomain,
            code: Int(SUError.appcastError.rawValue),
            userInfo: [NSMultipleUnderlyingErrorsKey: [connectivity, cycleA, sparkleAuth]]
        )
        XCTAssertEqual(UpdateErrorMapping.report(forError: cycleWithAuthSibling), authenticityFailure)
    }
}

private final class CyclicError: NSError, @unchecked Sendable {
    var dynamicUserInfo: [String: Any] = [:]
    override var userInfo: [String: Any] { dynamicUserInfo }
}

@MainActor
final class UpdateViewModelTests: XCTestCase {
    func testCheckMovesToCheckingAndAsksMechanismOnce() {
        let checker = TestUpdateChecker()
        let model = makeModel(checker: checker)

        model.checkForUpdates()
        XCTAssertEqual(model.state, .checking)
        XCTAssertEqual(checker.checkCount, 1)
        XCTAssertFalse(model.canCheck)

        model.checkForUpdates()
        XCTAssertEqual(checker.checkCount, 1)
    }

    func testFoundVersionIsShownAndAnotherCheckBecomesPossible() {
        let checker = TestUpdateChecker()
        let model = makeModel(checker: checker)
        model.checkForUpdates()
        model.handle(.foundUpdate(version: "26.12.18.1"))
        XCTAssertEqual(model.state, .available(version: "26.12.18.1"))
        XCTAssertTrue(model.canCheck)
    }

    func testAbsenceOfUpdateCancellationAndFailureStates() {
        let checker = TestUpdateChecker()
        let model = makeModel(checker: checker)
        model.checkForUpdates()
        model.handle(.noUpdateFound)
        XCTAssertEqual(model.state, .upToDate)

        model.checkForUpdates()
        model.handle(.cancelledByUser)
        XCTAssertEqual(model.state, .idle)

        model.checkForUpdates()
        model.handle(.failed(message: "Failure message"))
        XCTAssertEqual(model.state, .failed("Failure message"))
        XCTAssertTrue(model.canCheck)

        model.checkForUpdates()
        XCTAssertEqual(checker.checkCount, 4)
    }

    func testCheckRefusedWhileMechanismIsBusy() {
        let checker = TestUpdateChecker()
        checker.canCheckForUpdates = false
        let model = makeModel(checker: checker)
        model.checkForUpdates()
        XCTAssertEqual(checker.checkCount, 0)
        XCTAssertEqual(model.state, .idle)
    }

    func testCheckSyncsLiveUnavailabilityBeforeEnteringCheckingAndRecovers() {
        let checker = TestUpdateChecker()
        let model = makeModel(checker: checker)
        XCTAssertTrue(model.canCheck)
        XCTAssertEqual(model.state, .idle)

        checker.canCheckForUpdates = false
        model.checkForUpdates()
        XCTAssertEqual(model.state, .idle)
        XCTAssertFalse(model.canCheck)
        XCTAssertEqual(checker.checkCount, 0)

        model.checkForUpdates()
        XCTAssertEqual(model.state, .idle)
        XCTAssertEqual(checker.checkCount, 0)

        checker.canCheckForUpdates = true
        model.handle(.availabilityChanged(true))
        XCTAssertTrue(model.canCheck)

        model.checkForUpdates()
        XCTAssertEqual(model.state, .checking)
        XCTAssertEqual(checker.checkCount, 1)

        model.handle(.noUpdateFound)
        XCTAssertEqual(model.state, .upToDate)
        XCTAssertTrue(model.canCheck)

        checker.canCheckForUpdates = false
        model.checkForUpdates()
        XCTAssertEqual(model.state, .upToDate)
        XCTAssertFalse(model.canCheck)
        XCTAssertEqual(checker.checkCount, 1)
    }

    func testBuildWithoutUpdateMechanismReportsUnavailable() {
        let model = UpdateViewModel(installedVersion: "1.0", canonicalVersion: "1.0.0")
        XCTAssertFalse(model.isAvailable)
        XCTAssertFalse(model.canCheck)
        model.checkForUpdates()
        XCTAssertEqual(model.state, .failed("Updates aren't available in this build."))
    }

    func testPreparingAndStartupFailure() {
        let checker = TestUpdateChecker()
        let model = makeModel(checker: checker)
        model.beginPreparing()
        XCTAssertEqual(model.state, .preparing)
        XCTAssertFalse(model.canCheck)

        model.startupFailed()
        XCTAssertFalse(model.isAvailable)
        XCTAssertFalse(model.canCheck)
        XCTAssertEqual(model.state, .failed("Couldn't prepare updates. Restart the app."))
    }

    func testCycleEndPreservesResultsAndHonorsAvailabilityChanges() {
        let checker = TestUpdateChecker()
        let model = makeModel(checker: checker)
        model.checkForUpdates()
        model.handle(.updateCycleFinished)
        XCTAssertEqual(model.state, .idle)
        XCTAssertTrue(model.canCheck)

        let results: [(UpdateReport, UpdateState)] = [
            (.foundUpdate(version: "26.12.18.1"), .available(version: "26.12.18.1")),
            (.noUpdateFound, .upToDate),
            (.failed(message: "Failure"), .failed("Failure"))
        ]
        for (report, expected) in results {
            let freshChecker = TestUpdateChecker()
            let freshModel = makeModel(checker: freshChecker)
            freshModel.checkForUpdates()
            freshModel.handle(report)
            freshModel.handle(.updateCycleFinished)
            XCTAssertEqual(freshModel.state, expected)
            XCTAssertTrue(freshModel.canCheck)
        }

        model.checkForUpdates()
        checker.canCheckForUpdates = false
        model.handle(.availabilityChanged(false))
        model.handle(.updateCycleFinished)
        XCTAssertEqual(model.state, .idle)
        XCTAssertFalse(model.canCheck)
        model.checkForUpdates()
        XCTAssertEqual(checker.checkCount, 2)

        checker.canCheckForUpdates = true
        model.handle(.availabilityChanged(true))
        XCTAssertTrue(model.canCheck)
        model.checkForUpdates()
        XCTAssertEqual(checker.checkCount, 3)
    }

    func testInstalledVersionMentionsCanonicalFormOnlyWhenDifferent() {
        let model = UpdateViewModel(installedVersion: "1.0", canonicalVersion: "1.0.0")
        XCTAssertEqual(model.installedVersionDescription, "Version 1.0 (1.0.0) is installed")

        let same = UpdateViewModel(installedVersion: "26.12.19.1", canonicalVersion: "26.12.19.1")
        XCTAssertEqual(same.installedVersionDescription, "Version 26.12.19.1 is installed")
    }

    private func makeModel(checker: TestUpdateChecker) -> UpdateViewModel {
        let model = UpdateViewModel(installedVersion: "1.0", canonicalVersion: "1.0.0")
        model.attach(checker)
        return model
    }
}

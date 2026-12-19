import Foundation
import Sparkle

enum UpdateErrorMapping {
    private static let sparkleErrorDomain = SUSparkleErrorDomain
    private static let noUpdateCode = Int(SUError.noUpdateError.rawValue)
    private static let installationCanceledCode = Int(SUError.installationCanceledError.rawValue)
    private static let installationAuthorizeLaterCode = Int(SUError.installationAuthorizeLaterError.rawValue)
    private static let runningFromDiskImageCode = Int(SUError.runningFromDiskImageError.rawValue)
    private static let runningTranslocatedCode = Int(SUError.runningTranslocated.rawValue)
    private static let insecureFeedURLCode = Int(SUError.insecureFeedURLError.rawValue)
    private static let feedOrDownloadErrorCodes: Set<Int> = [
        Int(SUError.appcastParseError.rawValue),
        Int(SUError.appcastError.rawValue),
        Int(SUError.resumeAppcastError.rawValue),
        Int(SUError.downloadError.rawValue)
    ]
    private static let connectivityURLErrorCodes: Set<Int> = [
        NSURLErrorTimedOut,
        NSURLErrorCannotFindHost,
        NSURLErrorCannotConnectToHost,
        NSURLErrorNetworkConnectionLost,
        NSURLErrorDNSLookupFailed,
        NSURLErrorNotConnectedToInternet,
        NSURLErrorInternationalRoamingOff,
        NSURLErrorCallIsActive,
        NSURLErrorDataNotAllowed
    ]

    static func report(forError error: NSError) -> UpdateReport {
        if error.domain == sparkleErrorDomain,
           feedOrDownloadErrorCodes.contains(error.code),
           hasUnderlyingConnectivityError(in: error) {
            return downloadFailureReport()
        }
        return report(forErrorCode: error.code, domain: error.domain)
    }

    static func report(forErrorCode code: Int, domain: String) -> UpdateReport {
        if isConnectivityURLError(code: code, domain: domain) {
            return downloadFailureReport()
        }
        guard domain == sparkleErrorDomain else {
            return .failed(message: appLocalized("update.error.generic", fallback: "Couldn't check for updates. Try again later."))
        }

        switch code {
        case noUpdateCode:
            return .noUpdateFound

        case installationCanceledCode, installationAuthorizeLaterCode:
            return .cancelledByUser

        case runningFromDiskImageCode:
            return .failed(message: appLocalized(
                "update.error.diskImage",
                fallback: "Copy the app to Applications — updates can't be installed from a disk image."
            ))

        case runningTranslocatedCode:
            return .failed(message: appLocalized(
                "update.error.translocated",
                fallback: "Copy the app to Applications and launch it from there, otherwise updates can't be installed."
            ))

        case insecureFeedURLCode:
            return .failed(message: appLocalized(
                "update.error.insecureFeed",
                fallback: "The update feed URL must use HTTPS."
            ))

        case Int(SUError.appcastParseError.rawValue),
             Int(SUError.appcastError.rawValue),
             Int(SUError.resumeAppcastError.rawValue):
            return .failed(message: appLocalized(
                "update.error.readData",
                fallback: "Couldn't read the update information."
            ))

        case Int(SUError.temporaryDirectoryError.rawValue),
             Int(SUError.downloadError.rawValue):
            return downloadFailureReport()

        case 3000...3999:
            return .failed(message: appLocalized(
                "update.error.authenticity",
                fallback: "Couldn't verify the update's authenticity."
            ))

        case 4000...4999:
            return .failed(message: appLocalized(
                "update.error.install",
                fallback: "Couldn't install the update."
            ))

        default:
            return .failed(message: appLocalized("update.error.generic", fallback: "Couldn't check for updates. Try again later."))
        }
    }

    private static func downloadFailureReport() -> UpdateReport {
        .failed(message: appLocalized(
            "update.error.download",
            fallback: "Couldn't download the update. Check your connection."
        ))
    }

    private static func isConnectivityURLError(code: Int, domain: String) -> Bool {
        domain == NSURLErrorDomain && connectivityURLErrorCodes.contains(code)
    }

    private static func hasUnderlyingConnectivityError(in error: NSError) -> Bool {
        var current = error.userInfo[NSUnderlyingErrorKey] as? NSError
        var depth = 0
        while let underlying = current, depth < 8 {
            if underlying.domain == sparkleErrorDomain, (3000...3999).contains(underlying.code) {
                return false
            }
            if isConnectivityURLError(code: underlying.code, domain: underlying.domain) {
                return true
            }
            current = underlying.userInfo[NSUnderlyingErrorKey] as? NSError
            depth += 1
        }
        return false
    }
}

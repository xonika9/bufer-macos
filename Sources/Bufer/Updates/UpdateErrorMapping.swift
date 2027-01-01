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
    private static let tlsCertificateURLErrorCodes: Set<Int> = [
        NSURLErrorSecureConnectionFailed,
        NSURLErrorServerCertificateHasBadDate,
        NSURLErrorServerCertificateUntrusted,
        NSURLErrorServerCertificateHasUnknownRoot,
        NSURLErrorServerCertificateNotYetValid,
        NSURLErrorClientCertificateRejected,
        NSURLErrorClientCertificateRequired
    ]

    static func report(forError error: NSError) -> UpdateReport {
        if isTLSCertificateURLError(code: error.code, domain: error.domain) {
            return authenticityFailureReport()
        }
        if error.domain == sparkleErrorDomain,
           feedOrDownloadErrorCodes.contains(error.code) {
            if hasUnderlyingAuthenticityError(in: error) {
                return authenticityFailureReport()
            }
            if hasUnderlyingConnectivityError(in: error) {
                return downloadFailureReport()
            }
        } else if error.domain == NSURLErrorDomain,
                  hasUnderlyingTLSError(in: error) {
            return authenticityFailureReport()
        }
        return report(forErrorCode: error.code, domain: error.domain)
    }

    static func report(forErrorCode code: Int, domain: String) -> UpdateReport {
        if isTLSCertificateURLError(code: code, domain: domain) {
            return authenticityFailureReport()
        }
        if isConnectivityURLError(code: code, domain: domain) {
            return downloadFailureReport()
        }
        guard domain == sparkleErrorDomain else {
            return genericFailureReport()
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
            return authenticityFailureReport()

        case 4000...4999:
            return .failed(message: appLocalized(
                "update.error.install",
                fallback: "Couldn't install the update."
            ))

        default:
            return genericFailureReport()
        }
    }

    private static func genericFailureReport() -> UpdateReport {
        .failed(message: appLocalized(
            "update.error.generic",
            fallback: "Couldn't check for updates. Try again later."
        ))
    }

    private static func authenticityFailureReport() -> UpdateReport {
        .failed(message: appLocalized(
            "update.error.authenticity",
            fallback: "Couldn't verify the update's authenticity."
        ))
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

    private static func isTLSCertificateURLError(code: Int, domain: String) -> Bool {
        domain == NSURLErrorDomain && tlsCertificateURLErrorCodes.contains(code)
    }

    private static func isSparkleAuthenticityError(code: Int, domain: String) -> Bool {
        domain == sparkleErrorDomain && (3000...3999).contains(code)
    }

    private static func hasUnderlyingTLSError(in error: NSError) -> Bool {
        containsUnderlyingError(in: error) { current in
            isTLSCertificateURLError(code: current.code, domain: current.domain)
        }
    }

    private static func hasUnderlyingAuthenticityError(in error: NSError) -> Bool {
        containsUnderlyingError(in: error) { current in
            isTLSCertificateURLError(code: current.code, domain: current.domain)
                || isSparkleAuthenticityError(code: current.code, domain: current.domain)
        }
    }

    private static func underlyingErrors(of error: NSError) -> [NSError] {
        var result: [NSError] = []
        if let single = error.userInfo[NSUnderlyingErrorKey] as? NSError {
            result.append(single)
        }
        if let multiple = error.userInfo[NSMultipleUnderlyingErrorsKey] as? [NSError] {
            result.append(contentsOf: multiple)
        }
        return result
    }

    private static func hasUnderlyingConnectivityError(in error: NSError) -> Bool {
        var foundConnectivity = false
        let foundAuthenticity = containsUnderlyingError(in: error) { current in
            if isSparkleAuthenticityError(code: current.code, domain: current.domain) {
                return true
            }
            if isConnectivityURLError(code: current.code, domain: current.domain) {
                foundConnectivity = true
            }
            return false
        }
        return foundConnectivity && !foundAuthenticity
    }

    private static func containsUnderlyingError(
        in error: NSError,
        where predicate: (NSError) -> Bool
    ) -> Bool {
        var queue: [(error: NSError, depth: Int)] = underlyingErrors(of: error).map { ($0, 1) }
        var seen: Set<ObjectIdentifier> = [ObjectIdentifier(error)]
        var index = 0
        var visited = 0
        while index < queue.count, visited < 32 {
            let (current, depth) = queue[index]
            index += 1
            guard seen.insert(ObjectIdentifier(current)).inserted else {
                continue
            }
            visited += 1
            if predicate(current) {
                return true
            }
            if depth < 8 {
                for next in underlyingErrors(of: current) {
                    queue.append((next, depth + 1))
                }
            }
        }
        return false
    }
}

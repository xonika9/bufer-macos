import Darwin

switch SingleInstanceGate.shared.claimSession() {
case .secondary:
    exit(EXIT_SUCCESS)
case .failed:
    SingleInstanceGate.presentStorageUnavailableAlertIfInteractive()
    exit(EXIT_FAILURE)
case .primary:
    break
}

BuferApp.main()

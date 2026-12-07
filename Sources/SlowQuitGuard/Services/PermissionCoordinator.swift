import Foundation

@MainActor
final class PermissionCoordinator {
    var onPresentGuide: (() -> Void)?
    private var awaitingInitialCheck = false

    func showIfNeeded(for state: ProtectionState) {
        awaitingInitialCheck = state == .starting
        if state == .accessibilityRequired || state == .postingPermissionRequired {
            showGuide()
        }
    }

    func acceptRuntimeState(_ state: ProtectionState) {
        if awaitingInitialCheck { showIfNeeded(for: state) }
    }

    func showGuide() { onPresentGuide?() }
}

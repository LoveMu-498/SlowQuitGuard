import Testing
@testable import SlowQuitGuard

@MainActor
struct PermissionCoordinatorTests {
    @Test func waitsForTheFirstRuntimeCheckBeforeShowingTheGuide() {
        let coordinator = PermissionCoordinator()
        var presentations = 0
        coordinator.onPresentGuide = { presentations += 1 }

        coordinator.showIfNeeded(for: .starting)
        coordinator.acceptRuntimeState(.starting)
        #expect(presentations == 0)

        coordinator.acceptRuntimeState(.accessibilityRequired)
        coordinator.acceptRuntimeState(.accessibilityRequired)
        coordinator.acceptRuntimeState(.ready)
        #expect(presentations == 1)
    }

    @Test func permissionAndSendingFailuresOpenTheSameGuide() {
        let coordinator = PermissionCoordinator()
        var presentations = 0
        coordinator.onPresentGuide = { presentations += 1 }

        coordinator.showIfNeeded(for: .accessibilityRequired)
        coordinator.showIfNeeded(for: .postingPermissionRequired)
        #expect(presentations == 2)
    }

    @Test func connectionFailureAndTemporaryPausesDoNotPromptForPermissions() {
        let coordinator = PermissionCoordinator()
        var presentations = 0
        coordinator.onPresentGuide = { presentations += 1 }

        for state in [ProtectionState.ready, .connectionFailed, .paused, .secureInput, .sessionInactive] {
            coordinator.showIfNeeded(for: .starting)
            coordinator.acceptRuntimeState(state)
            coordinator.acceptRuntimeState(.accessibilityRequired)
        }
        #expect(presentations == 0)
    }
}

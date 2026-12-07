import AppKit
import CoreGraphics
import QuitGuardCore
import Testing
@testable import SlowQuitGuard

struct CurrentApplicationTests {
    @Test func anUnroutedEventDoesNotGuessAPID() throws {
        let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 12, keyDown: true))
        let rules = ApplicationProtectionRules()
        #expect(CurrentApplication.recipientPID(of: event) == nil)
        #expect(CurrentApplication.target(forKeyboardEvent: event, rules: rules) == nil)
        event.setIntegerValueField(.eventTargetUnixProcessID, value: 1234)
        #expect(CurrentApplication.recipientPID(of: event) == 1234)
        event.setIntegerValueField(.eventTargetUnixProcessID, value: -1)
        #expect(CurrentApplication.recipientPID(of: event) == nil)
    }

    // A directly launched GUI can be registered with AppKit without a launchDate.
    private final class DirectlyLaunchedApp: NSRunningApplication, @unchecked Sendable {
        var pid = getpid()
        override var processIdentifier: pid_t { pid }
        var policy: NSApplication.ActivationPolicy = .regular
        var identifier = "test.direct-launch"
        var reportedDate: Date?
        var reportsActive = false
        override var isActive: Bool { reportsActive }
        override var activationPolicy: NSApplication.ActivationPolicy { policy }
        override var isTerminated: Bool { false }
        override var bundleIdentifier: String? { identifier }
        override var localizedName: String? { "Direct Launch" }
        override var launchDate: Date? { reportedDate }
    }

    @Test func shortPressIsProtectedWithoutALaunchServicesDate() throws {
        let app = DirectlyLaunchedApp()
        let target = try #require(CurrentApplication.target(for: app, rules: .init()))
        let start = try #require(target.identity.launchTime)
        #expect(start > 0 && start <= Date().timeIntervalSince1970)
        #expect(target.identity.processID == app.pid)
        #expect(CurrentApplication.target(for: app, rules: .init())?.identity == target.identity)

        let policy = RuntimePolicy(enabled: true, globalDuration: 1, sessionActive: true,
                                   qKeyCodes: [12], rules: .init(), applicationDurations: [:])
        let quit = policy.quitPolicy(for: target)
        var machine = HoldStateMachine()
        let down = KeyInput(.down, keyCode: 12, modifiers: .command)
        let up = KeyInput(.up, keyCode: 12, modifiers: .command)
        let swallowedDown = machine.handle(down, now: 0, target: quit.target, qKeyCodes: [12], enabled: true, duration: quit.duration)
        let swallowedUp = machine.handle(up, now: 0.05, target: quit.target, qKeyCodes: [12], enabled: true, duration: quit.duration)
        #expect(swallowedDown && swallowedUp)
        #expect(machine.hold == nil)
    }

    @Test func missingLifetimeDrainsOnlyTheProtectedPressAndNeverApprovesAnotherInstance() throws {
        let app = DirectlyLaunchedApp()
        app.pid = .max
        let candidate = try #require(CurrentApplication.target(for: app, rules: .init()))
        #expect(candidate.identity.launchTime == nil)
        var machine = HoldStateMachine()
        func handle(_ kind: KeyInput.Kind, _ target: QuitTarget?, _ time: Double) -> Bool {
            machine.handle(.init(kind, keyCode: 12, modifiers: .command), now: time,
                           target: target, qKeyCodes: [12], enabled: true, duration: 1)
        }
        #expect(handle(.down, candidate, 0))
        #expect(machine.hold == nil)
        app.reportedDate = Date()
        let verified = try #require(CurrentApplication.target(for: app, rules: .init()))
        #expect(handle(.down, verified, 2))
        let approval = machine.approveIfDue(now: 2, target: verified, shortcutStillHeld: true, enabled: true)
        #expect(approval == nil)
        #expect(handle(.up, verified, 2.1))
        #expect(!handle(.down, nil, 3))
        #expect(handle(.down, verified, 4))
        #expect(machine.hold?.target == verified)
        app.pid = -1
        let withoutPID = try #require(CurrentApplication.target(for: app, rules: .init()))
        #expect(withoutPID.identity.launchTime == nil)
    }

    @Test func onlyExplicitRulesApplyToAccessoryApplications() throws {
        let app = DirectlyLaunchedApp()
        app.policy = .accessory
        for mode in [ApplicationProtectionRules.Mode.blacklist, .whitelist] {
            var policy = RuntimePolicy(enabled: true, globalDuration: 1, sessionActive: true,
                                       qKeyCodes: [12], rules: .init(mode: mode), applicationDurations: [:])
            #expect(CurrentApplication.target(for: app, rules: policy.rules) == nil)
            policy.rules.setProtection(true, for: app.identifier)
            let target = try #require(CurrentApplication.target(for: app, rules: policy.rules))
            #expect(policy.quitPolicy(for: target).target == target)
            policy.rules.setProtection(false, for: app.identifier)
            let excluded = CurrentApplication.target(for: app, rules: policy.rules)
            #expect(policy.quitPolicy(for: excluded).unprotectedTarget == target)
            policy.rules.restoreDefault(for: app.identifier)
            #expect(CurrentApplication.target(for: app, rules: policy.rules) == nil)
        }
        app.policy = .prohibited
        #expect(CurrentApplication.target(for: app, rules: .init(protectedBundleIDs: [app.identifier])) == nil)
    }

    @MainActor @Test func menuKeepsItsSelectionAndOnlyRecallsALiveInstanceForItsOwnWindow() throws {
        let domain = "SlowQuitGuard.Tests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let model = ProtectionModel(defaults: defaults)
        let app = DirectlyLaunchedApp()
        app.pid = .max
        app.reportedDate = Date(timeIntervalSince1970: 100)
        model.updateFrontmostApplication(app)
        #expect(model.menuTarget?.bundleID == app.identifier && !model.menuTargetIsPrevious)
        model.updateFrontmostApplication(.current)
        #expect(model.menuTarget?.bundleID == app.identifier && model.menuTargetIsPrevious)
        app.reportedDate = Date(timeIntervalSince1970: 200)
        model.updateFrontmostApplication(.current)
        #expect(model.menuTarget == nil)

        model.updateFrontmostApplication(app)
        model.settingsWindow.menuDidBegin()
        let finder = DirectlyLaunchedApp()
        finder.pid = .max - 1
        finder.identifier = "com.apple.finder"
        model.updateFrontmostApplication(finder)
        #expect(model.menuTarget?.bundleID == app.identifier)
        model.settingsWindow.menuDidClose()
        model.updateFrontmostApplication(finder)
        #expect(model.menuTarget == nil)
        model.updateFrontmostApplication(.current)
        #expect(model.menuTarget == nil)
    }

    @MainActor @Test func multipleInstancesShareOneRuleAndKeepTheirOwnQuitTargets() throws {
        let launcher = DirectlyLaunchedApp()
        launcher.policy = .accessory
        let first = DirectlyLaunchedApp()
        let second = DirectlyLaunchedApp()
        for (index, app) in [launcher, first, second].enumerated() {
            app.pid = Int32(100 + index)
            app.reportedDate = Date(timeIntervalSince1970: Double(index + 10))
        }
        let rules = ApplicationProtectionRules(protectedBundleIDs: [first.identifier])
        second.reportsActive = true
        for order in [[second, first, launcher], [launcher, first, second]] {
            let items = ApplicationCatalog.running(order, rules: rules)
            #expect(items.count == 1 && items.first?.target.identity.processID == second.pid)
        }
        let a = try #require(CurrentApplication.target(for: first, rules: rules))
        let b = try #require(CurrentApplication.target(for: second, rules: rules))
        var machine = HoldStateMachine()
        let captured = machine.handle(.init(.down, keyCode: 12, modifiers: .command), now: 0,
                                      target: a, qKeyCodes: [12], enabled: true, duration: 1)
        let approval = machine.approveIfDue(now: 1, target: b, shortcutStillHeld: true, enabled: true)
        #expect(captured && approval == nil)
    }
}

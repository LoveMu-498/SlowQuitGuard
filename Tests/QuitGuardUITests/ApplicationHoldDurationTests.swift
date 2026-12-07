import AppKit
import QuitGuardCore
import Testing
@testable import SlowQuitGuard

@MainActor
struct ApplicationHoldDurationTests {
    @Test func quickAdjustmentWritesRuleAndDurationOnlyWhenSaved() throws {
        let domain = "SlowQuitGuard.Tests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let model = ProtectionModel(defaults: defaults)
        let app = StoredApplication(bundleID: "test.duration.quick", name: "Editor", path: nil)
        model.holdDuration = 0.5
        let draft = QuickAdjustmentDraft(model: model, application: app)
        draft.step(by: -1, globalDuration: model.holdDuration)
        #expect(draft.tenths == nil)
        draft.step(by: 1, globalDuration: model.holdDuration)
        draft.step(by: 1, globalDuration: model.holdDuration)
        #expect(draft.tenths == 7)
        draft.rule = false
        #expect(model.customDuration(for: app.id) == nil)
        #expect(model.explicitProtection(for: app.id) == nil)
        let reopened = QuickAdjustmentDraft(model: model, application: app)
        #expect(reopened.tenths == nil)
        #expect(reopened.rule == nil)

        draft.save(to: model)
        let reloaded = ProtectionModel(defaults: defaults)
        #expect(reloaded.customDuration(for: app.id)?.tenths == 7)
        #expect(reloaded.explicitProtection(for: app.id) == false)

        let followGlobal = QuickAdjustmentDraft(model: reloaded, application: app)
        followGlobal.tenths = nil
        // An untouched field should preserve changes made elsewhere while editing.
        reloaded.setProtection(true, for: app)
        followGlobal.save(to: reloaded)
        let final = ProtectionModel(defaults: defaults)
        #expect(final.customDuration(for: app.id) == nil)
        #expect(final.explicitProtection(for: app.id) == true)
    }

    @Test func ruleDisplayKeepsTheChosenCopyAndRecoversIfItsPathChanges() throws {
        let id = "com.apple.TextEdit"
        let canonical = try #require(NSWorkspace.shared.urlForApplication(withBundleIdentifier: id))
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent("SlowQuitGuard-Catalog-\(UUID())")
        try files.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: directory) }
        let chosen = directory.appendingPathComponent("Chosen.app")
        try files.createSymbolicLink(at: chosen, withDestinationURL: canonical)
        let saved = try #require(ApplicationCatalog.record(for: chosen))
        let domain = "SlowQuitGuard.Tests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let model = ProtectionModel(defaults: defaults)
        model.saveDuration(15, for: saved)
        #expect(ApplicationCatalog.record(for: id, saved: saved).path == chosen.path)
        try files.removeItem(at: chosen)
        #expect(ApplicationCatalog.record(for: id, saved: saved).path == canonical.path)

        let different = try #require(NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.finder"))
        try files.createSymbolicLink(at: chosen, withDestinationURL: different)
        #expect(ApplicationCatalog.record(for: id, saved: saved).path == canonical.path)
        #expect(model.customApplicationDurations.first?.application.path == canonical.path)
        #expect(ProtectionModel(defaults: defaults).customDuration(for: id)?.application.path == chosen.path)
    }

    @Test func savedAppDurationsFollowListRulesAndReloadIndependently() throws {
        let domain = "SlowQuitGuard.Tests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        defaults.set(1.1, forKey: "holdDuration")
        let model = ProtectionModel(defaults: defaults)
        let app = StoredApplication(bundleID: "test.duration.editor", name: "Editor", path: nil)
        let target = QuitTarget(identity: .init(processID: 99, bundleID: app.bundleID), name: app.name)

        #expect(model.makePolicy().quitPolicy(for: target).duration == 1.1)
        model.saveDuration(6, for: app)
        #expect(model.protectedApplications.isEmpty)
        let policy = model.makePolicy().quitPolicy(for: target)
        #expect(policy.duration == 0.6)
        #expect(policy.globalDuration == 1.1)

        model.saveDuration(25, for: .init(bundleID: "test.duration.other", name: "Other", path: nil))
        #expect(model.makePolicy().quitPolicy(for: target) == policy)
        model.holdDuration = 1.5
        #expect(model.makePolicy().quitPolicy(for: target) != policy)
        #expect(model.makePolicy().quitPolicy(for: target).duration == 0.6)

        model.protectionMode = .whitelist
        #expect(model.makePolicy().quitPolicy(for: target).unprotectedTarget == target)
        model.setProtection(false, for: app.bundleID)
        let reloaded = ProtectionModel(defaults: defaults)
        #expect(reloaded.makePolicy().quitPolicy(for: target).target == nil)
        #expect(reloaded.customDuration(for: app.bundleID)?.tenths == 6)
        reloaded.setProtection(true, for: app.bundleID)
        #expect(reloaded.makePolicy().quitPolicy(for: target).duration == 0.6)
        reloaded.saveDuration(nil, for: app)
        #expect(reloaded.makePolicy().quitPolicy(for: target).duration == 1.5)
        #expect(ProtectionModel(defaults: defaults).customDuration(for: app.bundleID) == nil)
    }

    @Test func foregroundApplicationDeterminesProtectionAndDurationForTheSamePolicy() throws {
        let domain = "SlowQuitGuard.Tests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let model = ProtectionModel(defaults: defaults)
        let first = StoredApplication(bundleID: "test.excluded", name: "Excluded", path: nil)
        let second = StoredApplication(bundleID: "test.protected", name: "Protected", path: nil)
        model.setProtection(false, for: first.bundleID)
        model.saveDuration(19, for: second)
        let policy = model.makePolicy()
        let excluded = QuitTarget(identity: .init(processID: 1, bundleID: first.bundleID), name: first.name)
        let protected = QuitTarget(identity: .init(processID: 2, bundleID: second.bundleID), name: second.name)

        #expect(policy.quitPolicy(for: excluded).target == nil)
        #expect(policy.quitPolicy(for: excluded).unprotectedTarget == excluded)
        #expect(policy.quitPolicy(for: protected).target == protected)
        #expect(policy.quitPolicy(for: protected).duration == 1.9)
        #expect(policy.quitPolicy(for: nil).target == nil)
    }

    @Test func removingARuleDiscardsItsSavedMetadataButKeepsCustomDuration() throws {
        let domain = "SlowQuitGuard.Tests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let app = StoredApplication(bundleID: "test.duration.editor", name: "Editor", path: "/Apps/Editor.app")
        let historical = StoredApplication(bundleID: "test.removed", name: "Removed", path: "/Apps/Removed.app")
        defaults.set([app.bundleID], forKey: "protectedBundleIDs")
        defaults.set(try JSONEncoder().encode([app, historical]), forKey: "applicationRecords")
        func savedRecords() throws -> [StoredApplication] {
            let data = try #require(defaults.data(forKey: "applicationRecords"))
            return try JSONDecoder().decode([StoredApplication].self, from: data)
        }

        let model = ProtectionModel(defaults: defaults)
        #expect(try savedRecords() == [app])
        model.saveDuration(20, for: app)
        model.restoreDefault(for: app.bundleID)
        #expect(try savedRecords().isEmpty)
        #expect(ProtectionModel(defaults: defaults).customDuration(for: app.bundleID)?.duration == 2)
    }
}

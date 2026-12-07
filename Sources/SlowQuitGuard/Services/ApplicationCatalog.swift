import AppKit
import QuitGuardCore

struct RunningApplicationItem: Identifiable {
    let target: QuitTarget
    let application: NSRunningApplication
    var bundleID: String { target.identity.bundleID }
    var name: String { target.name }
    var record: StoredApplication { .init(bundleID: bundleID, name: name, path: application.bundleURL?.path) }
    var icon: NSImage? { application.icon }
    var id: String { bundleID }

    fileprivate func isPreferredRepresentative(over other: Self) -> Bool {
        if application.activationPolicy != other.application.activationPolicy { return application.activationPolicy == .regular }
        if application.isActive != other.application.isActive { return application.isActive }
        return target.identity.processID < other.target.identity.processID
    }
}

@MainActor
enum ApplicationCatalog {
    static func running(_ applications: [NSRunningApplication] = NSWorkspace.shared.runningApplications,
                        rules: ApplicationProtectionRules) -> [RunningApplicationItem] {
        var result: [String: RunningApplicationItem] = [:]
        for app in applications {
            guard let target = CurrentApplication.target(for: app, rules: rules) else { continue }
            let id = target.identity.bundleID
            let item = RunningApplicationItem(target: target, application: app)
            if let existing = result[id], !item.isPreferredRepresentative(over: existing) { continue }
            result[id] = item
        }
        return result.values.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.bundleID < $1.bundleID : order == .orderedAscending
        }
    }

    static func name(for bundleID: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return bundleID }
        return url.deletingPathExtension().lastPathComponent
    }

    static func record(for url: URL) -> StoredApplication? {
        let resolved = url.resolvingSymlinksInPath()
        guard url.pathExtension.lowercased() == "app",
              let info = CFBundleCopyInfoDictionaryInDirectory(resolved as CFURL) as? [String: Any],
              let id = info["CFBundleIdentifier"] as? String, !id.isEmpty,
              id != "com.apple.finder", id != Bundle.main.bundleIdentifier else { return nil }
        let bundle = Bundle(url: resolved)
        let localized = bundle?.bundleIdentifier == id ? bundle?.localizedInfoDictionary?["CFBundleDisplayName"] as? String : nil
        let name = localized ?? info["CFBundleDisplayName"] as? String
            ?? url.deletingPathExtension().lastPathComponent
        return StoredApplication(bundleID: id, name: name, path: url.path)
    }

    static func record(for bundleID: String, saved: StoredApplication? = nil) -> StoredApplication {
        if let path = saved?.path,
           let record = record(for: URL(fileURLWithPath: path)), record.bundleID == bundleID {
            return record
        }
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID),
           let record = record(for: url), record.bundleID == bundleID {
            return record
        }
        return StoredApplication(bundleID: bundleID, name: saved?.name ?? bundleID, path: nil)
    }
}

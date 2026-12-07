import Foundation

enum PermissionSettingsDestination {
    case deviceControl

    var title: String { title(macOSMajorVersion: ProcessInfo.processInfo.operatingSystemVersion.majorVersion) }

    func title(macOSMajorVersion: Int) -> String {
        macOSMajorVersion >= 27 ? "设备控制和数据访问" : "辅助功能"
    }

    var url: URL {
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
    }
}

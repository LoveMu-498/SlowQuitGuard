import Foundation
import Testing
@testable import SlowQuitGuard

@Test func thePermissionGuideOpensDeviceControlInPrivacySettings() {
    let destination = PermissionSettingsDestination.deviceControl
    #expect(destination.url.query == "Privacy_Accessibility")
    #expect(destination.url.scheme == "x-apple.systempreferences")
}

@Test func permissionNamesMatchTheRunningMacOSGeneration() {
    #expect(PermissionSettingsDestination.deviceControl.title(macOSMajorVersion: 26) == "辅助功能")
    #expect(PermissionSettingsDestination.deviceControl.title(macOSMajorVersion: 27) == "设备控制和数据访问")
}

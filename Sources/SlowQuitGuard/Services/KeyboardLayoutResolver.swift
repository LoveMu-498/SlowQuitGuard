import Carbon.HIToolbox
import Foundation

enum KeyboardLayoutResolver {
    static func qKeyCodes() -> Set<UInt16> { keyCodes(for: 0x51, fallback: UInt16(kVK_ANSI_Q)) }

    static func eKeyCodes() -> Set<UInt16> { keyCodes(for: 0x45, fallback: UInt16(kVK_ANSI_E)) }

    private static func keyCodes(for uppercase: UniChar, fallback: UInt16) -> Set<UInt16> {
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else {
            return [fallback]
        }
        let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue()
        defer { withExtendedLifetime((source, data)) {} }
        guard CFDataGetLength(data) >= MemoryLayout<UCKeyboardLayout>.size,
              let bytes = CFDataGetBytePtr(data) else { return [fallback] }
        let layout = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
        let keyboardType = UInt32(LMGetKbdType())
        var characters = [UniChar](repeating: 0, count: 8)
        var matches: Set<UInt16> = []
        for code: UInt16 in 0..<128 {
            var deadKeyState: UInt32 = 0
            var length = 0
            let status = UCKeyTranslate(
                layout, code, UInt16(kUCKeyActionDown), UInt32(cmdKey >> 8),
                keyboardType, OptionBits(kUCKeyTranslateNoDeadKeysMask),
                &deadKeyState, characters.count, &length, &characters
            )
            if status == noErr, length == 1, characters[0] == uppercase || characters[0] == uppercase + 32 {
                matches.insert(code)
            }
        }
        return matches.isEmpty ? [fallback] : matches
    }
}

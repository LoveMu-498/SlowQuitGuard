import QuitGuardCore

enum EncouragementCue {
    static func resourceName(for duration: Double) -> String? {
        guard HoldDuration.range.contains(duration) else { return nil }
        let tenths = Int((duration * 10).rounded())
        return "encouragement-\(tenths)"
    }
}

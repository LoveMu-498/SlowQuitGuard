import QuitGuardCore

enum HoldDurationCue {
    static func resourceName(for relation: HoldDurationRelation) -> String? {
        switch relation {
        case .standard: nil
        case .shorter: "durationShorter"
        case .longer: "durationLonger"
        }
    }
}

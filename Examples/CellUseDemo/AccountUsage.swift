import Foundation

struct AccountUsage: Decodable {
    struct Limits: Decodable {
        let primary_window: Window?
        let secondary_window: Window?
        var limit_reached: Bool?
    }
    /// OpenAI annonce parfois la fin de l'essai par ce message, alors que le compteur affiche 99 %.
    struct Upsell: Decodable { let banner_type: String?, reset_at: Int? }
    var rate_limit_upsell: Upsell?

    struct Window: Decodable {
        var used_percent: Double
        let limit_window_seconds: Int
        let reset_at: Int
        /// Essai gratuit de Skydive.
        var is_trial: Bool?
        /// Faux quand le quota ne se recharge pas à la date indiquée.
        var will_reset: Bool?

        /// Minutes utilisées et restantes. L'essai offre 60 minutes par semaine ; pour les
        /// autres forfaits, OpenAI ne donne qu'un pourcentage.
        var trialMinutes: (used: Int, left: Int)? {
            guard is_trial == true, limit_window_seconds == 604800 else { return nil }
            let left = Int((60*remainingPercent/100).rounded())
            return (60-left,left)
        }

        /// OpenAI compte à l'envers de Claude : la barre part de 100 % et descend vers 0 %.
        var remainingPercent: Double { 100-used_percent }
        var label: String {
            let seconds = limit_window_seconds
            if seconds == 604800 { return "Weekly" }
            if seconds % 3600 == 0 { return "\(seconds/3600) hour" }
            return "\(seconds/60) min"
        }
        var remaining: String { (1-used_percent/100).formatted(.percent.precision(.fractionLength(0...2))) }
    }
    let rate_limit: Limits?
    /// Présent sur certains comptes quand la demande précise `source=skydive`.
    var skydive_rate_limit: Limits?
    var plan_type: String?

    var plan: String? {
        guard let plan_type, !plan_type.isEmpty, plan_type.count <= 30 else { return nil }
        return plan_type.replacingOccurrences(of:"_",with:" ").capitalized
    }
    /// Vrai si OpenAI donne à Skydive un quota différent de celui de ChatGPT.
    func isSeparate(from chat: AccountUsage?) -> Bool {
        if skydive_rate_limit != nil || windows.contains(where:{ $0.is_trial == true }) { return true }
        guard let chat else { return false }
        return windows.map(\.limit_window_seconds) != chat.windows.map(\.limit_window_seconds)
            || zip(windows,chat.windows).contains { abs($0.reset_at-$1.reset_at) > 60 || abs($0.used_percent-$1.used_percent) > 2 }
    }
    var windows: [Window] {
        let limits = skydive_rate_limit ?? rate_limit
        var found = [limits?.primary_window,limits?.secondary_window].compactMap { $0 }.filter {
            (0...100).contains($0.used_percent) && $0.limit_window_seconds > 0 && $0.reset_at > 0
        }
        for i in found.indices {
            let upsell = found[i].is_trial == true && rate_limit_upsell?.banner_type?.hasSuffix("rate_limit_reached") == true
                && rate_limit_upsell?.reset_at == found[i].reset_at
            if upsell || (limits?.limit_reached == true && found.count == 1) { found[i].used_percent = 100 }
        }
        return found
    }

    struct Change: Codable, Sendable {
        let seconds: Int
        let points: Double
    }
    func changes(since before: AccountUsage) -> [Change] {
        windows.compactMap { current in
            guard let start = before.windows.first(where:{
                $0.limit_window_seconds == current.limit_window_seconds && abs($0.reset_at-current.reset_at) <= 60
            }), current.used_percent >= start.used_percent else { return nil }
            return Change(seconds:current.limit_window_seconds,points:current.used_percent-start.used_percent)
        }
    }
}

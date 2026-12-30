import AppIntents

/// Reçoit le toucher dans l'app, sans quitter Messages, Mail ou WhatsApp.
@MainActor enum ApprovalButtons {
    static var pressed: ((_ id: String, _ approved: Bool) -> Void)?
}

struct ApprovalIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Confirmation needed"
    static let isDiscoverable = false
    // Un iPhone verrouillé doit d'abord être déverrouillé.
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title:"Confirmation needed") var request: String
    @Parameter(title:"Confirm") var approved: Bool

    init() {}
    init(request: String, approved: Bool) {
        self.request = request
        self.approved = approved
    }

    @MainActor func perform() async throws -> some IntentResult {
        ApprovalButtons.pressed?(request,approved)
        return .result()
    }
}

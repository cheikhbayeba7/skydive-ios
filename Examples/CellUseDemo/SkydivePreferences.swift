import SwiftUI
import UIKit

extension GlideAccount {
    var memoryKey: String? { identity.flatMap { SkydiveMemory.key(account:$0.account,subject:$0.subject) } }
}

/// Réglages propres à cet iPhone, lus au début de chaque session.
enum SkydivePreferences {
    static let memoryDisabled = "memory.disabled"
    /// La dernière session a échoué sur la mémoire : la prochaine démarre sans elle.
    static let memorySkipped = "memory.skipOnce"
    static let instructions = "preferences.instructions"
    static let appsHidden = "context.appsHidden"
    static let deepThinking = "preferences.deepThinking"

    @MainActor static func brief() -> SessionBrief {
        let settings = UserDefaults.standard
        return SessionBrief(preferences:settings.string(forKey:instructions) ?? "",phone:phone(),
                            deepThinking:settings.bool(forKey:deepThinking))
    }

    @MainActor static func phone() -> String {
        let date = Date().formatted(Date.ISO8601FormatStyle(timeZone:.current))
        let day = Date().formatted(Date.FormatStyle(locale:Locale(identifier:"en_US")).weekday(.wide))
        var system = utsname()
        uname(&system)
        let model = withUnsafeBytes(of:&system.machine) { String(decoding:$0.prefix { $0 != 0 },as:UTF8.self) }
        return "\(model), iOS \(UIDevice.current.systemVersion), language \(Locale.preferredLanguages.first ?? "en"), "
            + "region \(Locale.current.region?.identifier ?? "unknown"), session started \(day) \(date), time zone \(TimeZone.current.identifier)."
    }
}

/// Demande les noms des apps visibles sur la connexion déjà ouverte. Si l'iPhone
/// ne répond pas assez vite, la session démarre sans la liste.
@MainActor struct InstalledApps {
    private let request: UInt64
    private let deadline = ContinuousClock.now.advanced(by:.milliseconds(1500))

    init() { request = UserDefaults.standard.bool(forKey:SkydivePreferences.appsHidden) ? 0 : skydive_apps_begin() }

    func read() async throws -> String {
        guard request != 0 else { return "" }
        var bytes = [UInt8](repeating:0,count:4096)
        repeat {
            let count = skydive_apps_take(request,&bytes,bytes.count)
            if count < 0 { return "" }
            if count > 0 { return String(decoding:bytes.prefix(Int(count)),as:UTF8.self) }
            try await Task.sleep(for:.milliseconds(20))
        } while ContinuousClock.now < deadline
        return ""
    }
}

struct MemoryAndPreferences: View {
    let account: GlideAccount
    @AppStorage(SkydivePreferences.memoryDisabled) private var memoryDisabled = false
    @AppStorage(SkydivePreferences.instructions) private var instructions = ""
    @AppStorage(SkydivePreferences.appsHidden) private var appsHidden = false
    @AppStorage(SkydivePreferences.deepThinking) private var deepThinking = false
    @State private var saved = 0
    @State private var stored = false
    @State private var confirmErase = false
    @State private var eraseFailed = false
    @FocusState private var writing: Bool

    private func count() async {
        guard let key = account.memoryKey else { saved = 0; stored = false; return }
        stored = SkydiveMemory.exists(key:key)
        saved = await Task.detached { SkydiveMemory.savedItems(key:key) }.value
    }

    var body: some View {
        Form {
            Section {
                Toggle("Remember across sessions",isOn:Binding(get:{ !memoryDisabled },set:{ memoryDisabled = !$0 }))
                LabeledContent("Saved items",value:String(saved))
                Button("Erase memory",role:.destructive) { confirmErase = true }.disabled(!stored)
            } header: { Text("Memory") } footer: {
                if account.signedIn && account.memoryKey == nil {
                    Text("Memory isn’t available with this sign-in. Sign out, then connect ChatGPT again.")
                } else {
                    Text("Skydive keeps your requests and what you ask it to remember on this iPhone for 30 days, separately for each ChatGPT account. It is sent to OpenAI when a session starts. It can include text seen on screen or dictated. Signing out erases it.")
                }
            }
            Section {
                TextField("For example: reply in French, use WhatsApp for messages.",text:$instructions,axis:.vertical)
                    .lineLimit(4...12).focused($writing)
                    .onChange(of:instructions) { _, text in
                        if text.count > SessionBrief.preferenceLimit { instructions = String(text.prefix(SessionBrief.preferenceLimit)) }
                    }
            } header: { Text("My preferences") } footer: {
                Text("Skydive reads this at the start of every session. It never starts a task by itself. Don’t write passwords here.")
                    + Text(verbatim:" \(instructions.count)/\(SessionBrief.preferenceLimit)")
            }
            Section {
                Toggle("Share my app names",isOn:Binding(get:{ !appsHidden },set:{ appsHidden = !$0 }))
            } footer: {
                Text("Sends the names of the apps on this iPhone to OpenAI when a session starts, so Skydive knows what it can open. Their content is never read.")
            }
            Section {
                Toggle("Think longer",isOn:$deepThinking)
            } footer: {
                Text("Can help with tasks that take several steps. Each action may take a little longer.")
            }
        }
        .navigationTitle("Memory & preferences")
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .toolbar {
            ToolbarItemGroup(placement:.keyboard) { Spacer(); Button("Done") { writing = false } }
        }
        .task { await count() }
        .confirmationDialog("Erase Skydive’s memory?",isPresented:$confirmErase,titleVisibility:.visible) {
            Button("Erase memory",role:.destructive) {
                if let key = account.memoryKey {
                    do { try SkydiveMemory.erase(key:key) } catch { eraseFailed = true }
                }
                Task { await count() }
            }
        } message: { Text("Skydive will forget every earlier session on this iPhone. This can’t be undone.") }
        .alert("Couldn’t erase the memory",isPresented:$eraseFailed) {
            Button("OK",role:.cancel) {}
        } message: { Text("Unlock your iPhone and try again.") }
    }
}

/// Champ de saisie et bouton du micro, visibles pendant une session.
struct TypedRequestBar: View {
    let live: GlideLive
    @FocusState.Binding var writing: Bool
    @State private var draft = ""

    private var ready: Bool {
        live.streaming && !live.typedPending && !draft.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(spacing:8) {
            HStack(alignment:.bottom,spacing:8) {
                Button { live.setTypedOnly(!live.typedOnly) } label: {
                    Image(systemName:live.typedOnly ? "mic.slash.fill" : "mic.fill")
                        .foregroundStyle(live.typedOnly ? .red : .primary)
                        .frame(width:46,height:46).background(.white.opacity(0.85),in:Circle())
                }.accessibilityLabel(tr(live.typedOnly ? "Turn microphone on" : "Turn microphone off"))
                HStack(alignment:.bottom,spacing:4) {
                    TextField("Type a request",text:$draft,axis:.vertical)
                        .lineLimit(1...4).focused($writing).multilineTextAlignment(.leading)
                        .padding(.vertical,12).padding(.leading,16)
                    Button { live.submit(draft) } label: {
                        Group {
                            if live.typedPending { ProgressView() }
                            else { Image(systemName:"arrow.up.circle.fill").font(.title2) }
                        }.frame(width:44,height:46)
                    }.disabled(!ready).accessibilityLabel("Send request")
                }.background(.white.opacity(0.85),in:RoundedRectangle(cornerRadius:23))
            }.buttonStyle(.plain).disabled(!live.streaming)
            if !live.typedProblem.isEmpty { Text(tr(live.typedProblem)).font(.footnote).foregroundStyle(.red) }
        }
        .frame(maxWidth:380)
        .onChange(of:live.typedAccepted) { _, count in
            if count > 0 { draft = ""; writing = false }
        }
    }
}

import AVFoundation
import UIKit
import UserNotifications
import CellUse
import CellUseRuntime
import DeviceHubClient
import DeviceHubCore
import DeviceHubMedia
import Foundation
@preconcurrency import WebRTC

private struct IncomingEvent: Sendable {
    let data: Data
    let arrival: Double
}

private struct ApprovalCancel: Sendable {
    let targets: [String?]
    let arrival: Double
}

private struct IncomingFeedback: Sendable {
    let feedback: FastFeedback
    let arrival: Double
}

private final class Events: NSObject, RTCDataChannelDelegate {
    let stream: AsyncStream<IncomingEvent>
    let feedbackStream: AsyncStream<IncomingFeedback>
    /// Mémoire et accusés de réception : jamais bloqués par une action à l'écran.
    let controlStream: AsyncStream<Data>
    private let controlSink: AsyncStream<Data>.Continuation
    /// L'annulation d'une demande d'accord doit passer devant la demande en attente.
    let cancelStream: AsyncStream<ApprovalCancel>
    private let cancelSink: AsyncStream<ApprovalCancel>.Continuation
    private let sink: AsyncStream<IncomingEvent>.Continuation
    private let feedbackSink: AsyncStream<IncomingFeedback>.Continuation
    override init() {
        (stream,sink) = AsyncStream.makeStream(of:IncomingEvent.self,bufferingPolicy:.bufferingOldest(1024))
        (feedbackStream,feedbackSink) = AsyncStream.makeStream(of:IncomingFeedback.self,bufferingPolicy:.bufferingOldest(256))
        (controlStream,controlSink) = AsyncStream.makeStream(of:Data.self,bufferingPolicy:.bufferingOldest(2048))
        (cancelStream,cancelSink) = AsyncStream.makeStream(of:ApprovalCancel.self,bufferingPolicy:.bufferingNewest(64))
        super.init()
    }
    func dataChannelDidChangeState(_ dataChannel: RTCDataChannel) {
        if dataChannel.readyState == .closed {
            finish()
        }
    }
    func dataChannel(_ dataChannel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
        let arrival = ProcessInfo.processInfo.systemUptime
        if ControlEvent.matches(buffer.data) {
            // Un trou dans la mémoire la rendrait fausse : mieux vaut fermer la session.
            if case .dropped = controlSink.yield(buffer.data) { finish() }
            return
        }
        let cancelled = ApprovalGate.cancellations(in:buffer.data)
        if !cancelled.isEmpty { cancelSink.yield(ApprovalCancel(targets:cancelled,arrival:arrival)) }
        if let fast = ReplyPipeline.extractFastFeedback(from:buffer.data) {
            if case .ignore = fast { return }
            if case .dropped = feedbackSink.yield(IncomingFeedback(feedback:fast,arrival:arrival)) {
                if case .inkBatch = fast {
                    if case .dropped = sink.yield(IncomingEvent(data:buffer.data,arrival:arrival)) { sink.finish() }
                }
            }
            return
        }
        if case .dropped = sink.yield(IncomingEvent(data:buffer.data,arrival:arrival)) { sink.finish() }
    }
    func finish() {
        controlSink.finish()
        cancelSink.finish()
        sink.finish()
        feedbackSink.finish()
    }
}

@MainActor @Observable final class GlideLive {
    private static let ssl: Void = { RTCInitializeSSL() }()
    @ObservationIgnored private var capture: SkydiveAudio?
    @ObservationIgnored private var callFactory: RTCPeerConnectionFactory?
    private(set) var active = false
    private(set) var connected = false
    private(set) var message = ""
    private(set) var note: SessionNote?
    private var lastHelp: (text:String, time:Double)?
    private var lastServerReplyAt = -Double.infinity
    private var noteExpiry: Task<Void,Never>?
    private var acceptingNotesSince = Double.infinity

    private func display(_ next: SessionNote?, arrival: Double? = nil) {
        // La demande d'accord garde sa place à l'écran. Les réponses restent dans l'historique.
        guard streaming, approval.request == nil else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if ReplyPipeline.shouldIgnoreDisplay(
            incoming:next,
            current:note,
            isLocal:arrival == nil,
            sinceLastServerReply:now - lastServerReplyAt
        ) { return }
        if let next, next.kind == .help, arrival == nil {
            if let lastHelp, lastHelp.text == next.text, now - lastHelp.time < 15 { return }
            lastHelp = (next.text,now)
        }
        guard note != next || arrival != nil else { return }
        let start = ProcessInfo.processInfo.systemUptime
        noteExpiry?.cancel()
        note = next
        if let next, next.needsAlert, arrival != nil {
            lastServerReplyAt = start
        }
        var islandRequested: Bool?
        if let next {
            let hidePreview = UserDefaults.standard.bool(forKey:"replies.private")
            let preview = next.islandPreview(hidden:hidePreview)
            if next.needsAlert {
                let requested = activity.requestReply(preview,hidden:hidePreview)
                islandRequested = requested
                if !requested && leftApp {
                    deliverFallbackNotification(preview,hidden:hidePreview)
                }
            } else {
                activity.update(.feedback(preview))
            }
        } else {
            activity.update(audioReady ? .sharing : .ready)
        }
        diagnostics.record(.feedback,.processed,since:start,arrival:arrival,
            notice:next.flatMap { GlideReport.Notice(rawValue:$0.kind.rawValue) } ?? .cleared,
            islandRequested:islandRequested)
        guard let next else { return }
        let lifetime: Int = switch next.kind {
        case .reply: 24
        case .done, .help: 18
        case .progress: 5
        }
        noteExpiry = Task { [weak self] in
            do { try await Task.sleep(for:.seconds(lifetime)) } catch { return }
            self?.display(nil)
        }
    }

    private func deliverFallbackNotification(_ preview: SessionNote, hidden: Bool) {
        let title = tr(SessionActivity.alertTitle(for:preview.kind,hidden:hidden))
        let body = hidden ? tr("Open Skydive to read the reply.") : preview.text
        Task {
            let center = UNUserNotificationCenter.current()
            let settings = await center.notificationSettings()
            let status = settings.authorizationStatus
            guard status == .authorized || status == .provisional else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            content.interruptionLevel = .active
            let request = UNNotificationRequest(
                identifier:"skydive-reply-\(UUID().uuidString)",
                content:content,
                trigger:nil
            )
            try? await center.add(request)
        }
    }

    private func clearNotes() {
        lastHelp = nil
        lastServerReplyAt = -Double.infinity
        acceptingNotesSince = .infinity
        noteExpiry?.cancel()
        noteExpiry = nil
        note = nil
    }
    private(set) var issue: ControlIssue? {
        didSet { activity.setIssue(issue) }
    }
    private(set) var inputs = 0
    @ObservationIgnored private let activity = SessionActivity()
    private var run: Task<Void,Never>?
    private var pump: Task<Void,Never>?
    private var feedbackPump: Task<Void,Never>?
    private var heartbeat: Task<Void,Never>?
    private var audioMonitor: Task<Void,Never>?
    private(set) var audioReady = false
    private(set) var quietInput = false
    private weak var frameModel: ProbeModel?
    private var peer: RTCPeerConnection?
    private var channel: RTCDataChannel?
    private var events: Events?
    private var cursor = GlideCursor(width:720,height:1560)
    private var receipts: [String:[String:Any]] = [:]
    @ObservationIgnored let diagnostics = GlideDiagnostics()
    @ObservationIgnored private let frameGate = SignalGate()
    @ObservationIgnored private var audioObserver: NSObjectProtocol?
    private var failure: GlideReport.End = .connectionFailed
    private var origin = 0.0
    private var frameTime = Date.distantPast
    private var lastAction = Date.distantPast
    private var checking = false
    private var generation = UUID()
    private var device: DeviceSession?
    private var originalSize = CGSize.zero
    @ObservationIgnored private let launcher = PairedLauncher()
    private var failedLaunches = Set<QuickLaunch>()
    private var deletions = DeleteBudget()
    private var leftApp = false
    private var shareAfter = Date.distantFuture

    private(set) var paused = false
    private(set) var failedInputs = 0
    private var transition = UUID()
    private var microphone: RTCAudioTrack?
    private var contactTimeout: Task<Void,Never>?
    private var scrollInFlight = false
    private var feedback = NavigationFeedback()
    private var contactStart = 0.0
    private var lastMovement = 0.0
    private var touching = false

    private func cancelContact() {
        contactTimeout?.cancel()
        contactTimeout = nil
        guard touching || cursor.dragStart != nil else { return }
        cursor = GlideCursor(width:cursor.width,height:cursor.height)
        transition = UUID()
        frameGate.signal()
        if touching, let device { Task { try? await device.command(.releaseAllInput) } }
        touching = false
    }

    private func resetTouchTimeout() {
        contactTimeout?.cancel()
        contactTimeout = Task { [weak self] in
            do { try await Task.sleep(for:.seconds(6)) } catch { return }
            self?.cancelContact()
        }
    }


    private weak var usageAccount: GlideAccount?
    private var armed = false
    var streaming: Bool { connected && armed }

    private(set) var needsUnmute = false

    // MARK: Demandes écrites

    static let typedLimit = 8192
    /// Micro coupé : seules les demandes écrites sont envoyées.
    private(set) var typedOnly = false
    private(set) var typedPending = false
    private(set) var typedAccepted = 0
    private(set) var typedProblem = ""
    private var typedRequest: (event: String, submission: String)?
    private var typedTimeout: Task<Void,Never>?

    func setTypedOnly(_ value: Bool) {
        guard typedOnly != value else { return }
        typedOnly = value
        microphone?.isEnabled = streaming && !value
        activity.setVoiceOff(value)
        if streaming { monitorAudio() }
    }

    /// Envoie une demande écrite. Elle n'est jamais renvoyée automatiquement.
    func submit(_ text: String) {
        let text = text.trimmingCharacters(in:.whitespacesAndNewlines)
        typedProblem = ""
        guard streaming, !typedPending, !text.isEmpty else { return }
        guard text.utf16.count <= Self.typedLimit else { typedProblem = "This request is too long."; return }
        let event = UUID().uuidString, submission = UUID().uuidString
        let body: [String:Any] = ["type":"input.text.append","event_id":event,"submission_id":submission,"source":"typed","text":text]
        guard let data = try? JSONSerialization.data(withJSONObject:body),
              channel?.sendData(RTCDataBuffer(data:data,isBinary:false)) == true else {
            typedProblem = "Your request wasn’t sent. Try again."
            return
        }
        approval.newRequest()
        typedRequest = (event,submission)
        typedPending = true
        typedTimeout = Task { [weak self] in
            do { try await Task.sleep(for:.seconds(8)) } catch { return }
            guard let self, self.typedRequest?.event == event else { return }
            self.clearTyped()
            self.typedProblem = "Skydive didn’t confirm your request. Check the screen before sending it again."
        }
    }

    private func clearTyped() {
        typedTimeout?.cancel(); typedTimeout = nil
        typedRequest = nil
        typedPending = false
    }

    // MARK: Accord avant envoi

    private var approval = ApprovalGate()
    private var cancelPump: Task<Void,Never>?

    /// Attend le toucher de l'utilisateur. Les commandes sont traitées une à une :
    /// aucune action, donc aucun toucher de l'assistant, n'est possible pendant l'attente.
    private func askApproval(_ body: [String:Any], commandID: String, arrival: Double, model: ProbeModel) async throws -> Bool {
        let pointer = cursor.x.flatMap { x in cursor.y.map { CGPoint(x:x,y:$0) } }
        cancelContact()
        func now() -> Double { ProcessInfo.processInfo.systemUptime }
        guard streaming, leftApp, model.backgrounded, !checking, model.inputReady else {
            approval.refuse(command:body,now:now(),cursor:pointer)
            display(SessionNote(.help,tr("Skydive couldn’t ask for your approval. Nothing was confirmed.")))
            return false
        }
        guard let request = approval.open(id:UUID().uuidString,command:body,commandID:commandID,arrival:arrival,now:now(),cursor:pointer) else { return false }
        let place = approval.target.map { CGPoint(x:$0.x/Double(cursor.width),y:$0.y/Double(cursor.height)) }
        let before = model.latestFrame.flatMap { ScreenPrint($0.image,target:place) }
        noteExpiry?.cancel()
        note = nil
        defer { activity.finishApproval(ready:audioReady) }
        guard activity.requestApproval(request,hidden:UserDefaults.standard.bool(forKey:"replies.private")) else {
            approval.refuse(command:body,now:now(),cursor:pointer)
            display(SessionNote(.help,tr("Turn on Live Activities for Skydive to approve messages.")))
            return false
        }
        ApprovalButtons.pressed = { [weak self] id, approved in self?.approval.decide(id,approved:approved) }
        defer { ApprovalButtons.pressed = nil }
        let current = transition
        while true {
            let same = transition == current && streaming && leftApp && model.backgrounded
            if let approved = approval.outcome(now:now(),sameScreen:same) {
                guard approved else {
                    activity.finishApproval(ready:audioReady)
                    if approval.stopped(now:now()) {
                        display(SessionNote(.help,tr("Not confirmed. Skydive won’t do this action.")))
                    }
                    return false
                }
                break
            }
            try await Task.sleep(for:.milliseconds(80))
        }
        activity.finishApproval(ready:audioReady)
        // L'île dynamique se referme, puis l'action suivante exige une nouvelle image.
        try await Task.sleep(for:.milliseconds(700))
        guard transition == current, streaming, leftApp, model.backgrounded, let frame = model.latestFrame, valid(frame),
              let before, let after = ScreenPrint(frame.image,target:place), after.matches(before) else {
            approval.refuse(command:body,now:now(),cursor:pointer)
            display(SessionNote(.help,tr("The screen changed. Nothing was confirmed.")))
            return false
        }
        guard approval.settle(now:now()) else { return false }
        lastAction = Date()
        // Le service vise ce point, puis envoie parfois un toucher sans coordonnées.
        if let target = approval.target {
            _ = try? cursor.decode(["type":"computer.move","x":["absolute":Double(target.x)],"y":["absolute":Double(target.y)]])
        }
        return true
    }

    // MARK: Mémoire

    private var memory: SkydiveMemory?
    private var startedTasks = 0
    /// Vrai si Skydive se souvient des sessions précédentes pendant celle-ci.
    private(set) var remembers = false
    private var controlPump: Task<Void,Never>?
    private var firstPage: Task<Void,Never>?
    private var connectedAt = 0.0

    private func prepareMemory(_ account: GlideAccount) async -> Data? {
        let settings = UserDefaults.standard
        let skipped = settings.bool(forKey:SkydivePreferences.memorySkipped)
        settings.removeObject(forKey:SkydivePreferences.memorySkipped)
        guard !skipped, !settings.bool(forKey:SkydivePreferences.memoryDisabled), let key = account.memoryKey else { return nil }
        let opened = await Task.detached { () -> (SkydiveMemory,Data)? in
            await SkydiveMemory.launchCleanup.value
            guard let memory = try? SkydiveMemory(key:key), let offer = try? await memory.offer() else { return nil }
            return (memory,offer)
        }.value
        memory = opened?.0
        return opened?.1
    }

    private func receiveControl(_ data: Data) async {
        guard active else { return }
        if let event = try? JSONSerialization.jsonObject(with:data) as? [String:Any], event["type"] as? String == "input.accepted" {
            guard let typedRequest, event["client_event_id"] as? String == typedRequest.event
                    || event["submission_id"] as? String == typedRequest.submission else { return }
            clearTyped()
            typedAccepted += 1
            diagnostics.typedRequest()
            return
        }
        guard let memory else { return }
        do {
            let frames = try await memory.handle(data)
            guard self.memory === memory else { return }
            try send(frames)
            // Une nouvelle tâche vient d'une nouvelle demande de l'utilisateur, même dite à voix haute.
            let started = await memory.startedTasks
            if started > startedTasks { startedTasks = started; approval.newRequest() }
            diagnostics.memory(updates:await memory.updates,pages:await memory.pages,unsaved:await memory.unsaved)
            guard await memory.waitingForFirstUpdate, firstPage == nil else { return }
            firstPage = Task { [weak self] in
                do { try await Task.sleep(for:.seconds(3)) } catch { return }
                guard let self, self.memory === memory else { return }
                do { try self.send(try await memory.answerFirstRequest()) }
                catch { if self.memory === memory { self.memoryFailed() } }
            }
        } catch { if self.memory === memory { memoryFailed() } }
    }

    private func send(_ frames: [MemoryFrame]) throws {
        for frame in frames {
            guard channel?.sendData(RTCDataBuffer(data:frame.data,isBinary:frame.binary)) == true else { throw GlideError("Memory reply failed.") }
        }
    }

    private func memoryFailed() {
        UserDefaults.standard.set(true,forKey:SkydivePreferences.memorySkipped)
        stop("Skydive had a problem with its memory. Start again: the next session will run without it.", .invalidEvent)
    }

    /// Une fermeture dès le départ, avant toute demande, met la mémoire en cause.
    private var memorySuspected: Bool {
        remembers && inputs == 0 && typedAccepted == 0 && ProcessInfo.processInfo.systemUptime-connectedAt < 12
    }

    func resumeFromButton(_ model: ProbeModel) {
        guard paused else { return }
        if needsUnmute {
            do { try AVAudioApplication.shared.setInputMuted(false) }
            catch { message = "Couldn’t unmute Skydive."; return }
        }
        resume(model)
    }

    func resume(_ model: ProbeModel) {
        guard connected, !leftApp, !armed, !model.backgrounded,
              let device, model.session?.id == device.id else { return }
        transition = UUID()
        needsUnmute = false
        paused = false
        armed = true
        shareAfter = Date()
        frameTime = .distantPast
        do {
            if AVAudioSession.sharedInstance().category == .record { try PhoneMic.activate() }
            else { try Self.activateAudio() }
        } catch { audioFailed(); return }
        microphone?.isEnabled = !typedOnly
        guard capture?.startCapture() == true else {
            recordInput()
            audioFailed()
            return
        }
        diagnostics.sharing(true)
        acceptingNotesSince = ProcessInfo.processInfo.systemUptime
        issue = nil
        activity.ensureActive()
        activity.update(.ready)
        if let capture { activity.follow(capture) }
        monitorAudio()
    }

    private func recordInput() {
        guard let capture else { return }
        let session = AVAudioSession.sharedInstance()
        diagnostics.route(muted:AVAudioApplication.shared.isInputMuted,
                          builtIn:session.currentRoute.inputs.contains { $0.portType == .builtInMic },
                          recordingOnly:session.category == .record, signal:capture.hasSignal)
        diagnostics.input(frames:Int(capture.inputFrames), forwarded:Int(capture.deliveredFrames),
                          signal:capture.hasSignal, status:capture.lastStatus)
    }

    private func monitorAudio() {
        audioMonitor?.cancel()
        audioReady = false
        quietInput = false
        message = "Starting the microphone…"
        guard let pc = peer else { return }
        audioMonitor = Task {
            var health = AudioHealth(now:ProcessInfo.processInfo.systemUptime)
            let opened = ProcessInfo.processInfo.systemUptime
            while !Task.isCancelled && streaming {
                do { try await Task.sleep(for:.milliseconds(audioReady ? 500 : (quietInput ? 400 : 125))) } catch { return }
                guard !Task.isCancelled, streaming, peer === pc else { return }
                let counters: MediaCounters = await withCheckedContinuation { reply in
                    pc.statistics { report in
                        var sample = MediaCounters()
                        for stat in report.statistics.values {
                            sample.include(type:stat.type,values:stat.values)
                        }
                        reply.resume(returning:sample)
                    }
                }
                guard !Task.isCancelled, streaming, peer === pc else { return }
                recordInput()
                if typedOnly {
                    // Le silence est voulu. Seul l'envoi de l'écran est surveillé.
                    if counters.reportsVideo && counters.videoPackets == 0 && ProcessInfo.processInfo.systemUptime-opened >= 6 {
                        stop("Your screen wasn’t sending. Start a new session to retry.", .connectionFailed)
                        return
                    }
                    if !audioReady {
                        audioReady = true
                        if note == nil { activity.update(.sharing) }
                        message = "Your microphone is off. Type your request."
                    }
                    continue
                }
                if AVAudioApplication.shared.isInputMuted {
                    pause()
                    issue = .muted
                    needsUnmute = true
                    message = "Skydive’s microphone is muted."
                    return
                }
                diagnostics.media(audio:counters.audioPackets,video:counters.videoPackets,
                                  seconds:counters.sampledSeconds,energy:counters.energy)
                var measured = counters
                measured.rawSignal = capture?.hasSignal
                measured.deliveredFrames = capture?.deliveredFrames
                switch health.update(measured,now:ProcessInfo.processInfo.systemUptime) {
                case .pending: break
                case .flowing:
                    if !audioReady {
                        diagnostics.firstSound()
                        audioReady = true
                        if note == nil { activity.update(.sharing) }
                        quietInput = false
                        message = "What would you like to do?"
                    }
                case .quiet:
                    if !quietInput {
                        audioReady = false
                        quietInput = true
                        message = "Try Voice Memos with Skydive closed. If that’s silent too, restart your iPhone."
                    }
                case .noVideo:
                    stop("Your screen wasn’t sending. Start a new session to retry.", .connectionFailed)
                    return
                case .restart:
                    audioReady = false
                    quietInput = false
                    diagnostics.restartedAudio()
                    message = "Reconnecting the microphone…"
                    microphone?.isEnabled = false
                    capture?.stopCapture()
                    do {
                        try await Task.sleep(for:.milliseconds(250))
                        guard !Task.isCancelled, streaming, peer === pc else { return }
                        try AVAudioSession.sharedInstance().setActive(false)
                        try PhoneMic.activate(alternate:true)
                        microphone?.isEnabled = true
                        guard capture?.startCapture() == true else {
                            recordInput()
                            audioFailed()
                            return
                        }
                    } catch {
                        guard !Task.isCancelled, streaming, peer === pc else { return }
                        audioFailed()
                        return
                    }
                case .stalled:
                    audioFailed()
                    return
                }
            }
        }
    }

    private func audioFailed() {
        stop("The microphone stopped sending audio. Start a new session to retry.", .connectionFailed)
    }

    func pause() {
        guard streaming else { return }
        launcher.cancelLaunch()
        transition = UUID()
        cancelContact()
        armed = false
        paused = true
        frameGate.signal()
        shareAfter = .distantFuture
        frameTime = .distantPast
        audioMonitor?.cancel(); audioMonitor = nil; audioReady = false
        microphone?.isEnabled = false
        capture?.stopCapture()
        recordInput()
        try? AVAudioSession.sharedInstance().setActive(false,options:.notifyOthersOnDeactivation)
        diagnostics.sharing(false)
        clearNotes()
        issue = nil
        activity.update(.paused)
        message = "Your screen and microphone are off."
    }

    func background(_ value: Bool) {
        guard active, leftApp != value else { return }
        cancelContact()
        leftApp = value
        activity.setBackgrounded(value)
        guard connected else {
            if value { stop("Stay in Skydive while the session connects.", .setupInterrupted) }
            return
        }
        transition = UUID()
        frameGate.signal()
        frameTime = .distantPast
        cursor = GlideCursor(width:cursor.width,height:cursor.height)
        if armed { shareAfter = Date().addingTimeInterval(0.25) }
    }

    func stop(_ reason: String = "Session ended.", _ end: GlideReport.End = .stopped) {
        guard active else { return }
        launcher.cancelLaunch()
        if let audioObserver { NotificationCenter.default.removeObserver(audioObserver) }
        audioObserver = nil
        clearTyped()
        controlPump?.cancel(); controlPump = nil
        cancelPump?.cancel(); cancelPump = nil
        approval = ApprovalGate()
        firstPage?.cancel(); firstPage = nil
        if let memory { Task { await memory.close() } }
        memory = nil
        startedTasks = 0
        remembers = false
        cancelContact()
        recordInput()
        capture?.stopCapture()
        clearNotes()
        let failureIssue: ControlIssue? = switch end {
        case .phoneDisconnected: .disconnected
        case .channelClosed, .serviceEnded, .serviceError: .service
        case .confirmation: .confirmation
        default: nil
        }
        activity.end(issue:failureIssue)
        issue = nil
        diagnostics.finish(end)
        if let usageAccount { diagnostics.measureEnd(usageAccount) }
        needsUnmute = false
        active = false; connected = false; generation = UUID()
        armed = false; paused = false
        audioMonitor?.cancel(); audioMonitor = nil; audioReady = false
        microphone?.isEnabled = false; microphone = nil
        transition = UUID()
        frameGate.signal()
        frameModel?.liveFrameSignal?.finish()
        frameModel?.liveFrameSignal = nil
        if let model = frameModel, let id = device?.id {
            // Stop local capture too. Leave the paired VPN available.
            Task { @MainActor in
                guard !self.active, model.session?.id == id, !model.closing else { return }
                await model.stop()
            }
        }
        frameModel = nil
        heartbeat?.cancel(); heartbeat = nil
        feedbackPump?.cancel(); feedbackPump = nil
        run?.cancel(); pump?.cancel(); run = nil; pump = nil
        events?.finish(); events = nil
        channel?.delegate = nil; channel?.close(); channel = nil
        peer?.close(); peer = nil; device = nil
        callFactory = nil
        capture = nil
        try? AVAudioSession.sharedInstance().setPreferredInput(nil)
        try? AVAudioSession.sharedInstance().setActive(false,options:.notifyOthersOnDeactivation)
        message = end == .stopped || end == .hangup ? "" : reason
    }

    func start(_ model: ProbeModel, _ account: GlideAccount, meter: Task<AccountUsage?,Never>, tappedAt: Double) {
        guard !active, model.canArmControlDemo, let session = model.session,
              let frame = model.latestFrame, frame.image.height > frame.image.width else {
            message = "Connect your iPhone in portrait first."; return
        }
        active = true; message = "Connecting…"; device = session
        frameModel = model
        origin = ProcessInfo.processInfo.systemUptime
        failedInputs = 0; frameTime = .distantPast; lastAction = .distantPast
        failedLaunches.removeAll()
        typedOnly = false; typedAccepted = 0; typedProblem = ""
        activity.setVoiceOff(false)
        leftApp = false; checking = false; inputs = 0; receipts.removeAll()
        originalSize = CGSize(width:frame.image.width,height:frame.image.height)
        cursor = GlideCursor(width:720,height:2*Int((360*originalSize.height/originalSize.width).rounded()))
        let id = generation
        feedback = NavigationFeedback()
        diagnostics.start(at:origin,tappedAt:tappedAt)
        usageAccount = account
        diagnostics.measureStart(meter)
        failure = .connectionFailed
        audioObserver = NotificationCenter.default.addObserver(forName:AVAudioSession.interruptionNotification,
            object:AVAudioSession.sharedInstance(),queue:.main) { [weak self] note in
            guard let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  type == AVAudioSession.InterruptionType.began.rawValue else { return }
            Task { @MainActor in
                guard let self, self.generation == id else { return }
                self.diagnostics.interruption()
                if self.streaming {
                    self.pause()
                    self.issue = .interrupted
                    self.message = ControlIssue.interrupted.hint
                }
            }
        }
        run = Task {
            do {
                guard await AVAudioApplication.requestRecordPermission() else { throw GlideError("Allow microphone access in Settings.") }
                try Task.checkCancellation()
                try await connect(model,account)
            } catch { if generation == id { stop(error.localizedDescription, failure) } }
        }
    }

    private static func activateAudio() throws {
        let audio = AVAudioSession.sharedInstance()
        try audio.setCategory(.playAndRecord,mode:.default,options:[.defaultToSpeaker,.allowBluetoothHFP,.mixWithOthers])
        try? audio.setPreferredSampleRate(48000)
        try? audio.setPreferredIOBufferDuration(0.01)
        try? audio.setAllowHapticsAndSystemSoundsDuringRecording(true)
        try audio.setActive(true)
    }

    private func connect(_ model: ProbeModel, _ account: GlideAccount) async throws {
        let names = InstalledApps()
        var brief = SkydivePreferences.brief()
        brief.memory = await prepareMemory(account)
        try Task.checkCancellation()
        try Self.activateAudio()
        let config = RTCConfiguration()
        config.sdpSemantics = .unifiedPlan
        _ = Self.ssl
        let io = SkydiveAudio()
        capture = io
        let factory = RTCPeerConnectionFactory(encoderFactory:RTCDefaultVideoEncoderFactory(),
            decoderFactory:RTCDefaultVideoDecoderFactory(),audioDevice:io)
        callFactory = factory
        let constraints = RTCMediaConstraints(mandatoryConstraints:nil,optionalConstraints:nil)
        guard let pc = factory.peerConnection(with:config,constraints:constraints,delegate:nil) else {
            throw GlideError("WebRTC could not start.")
        }
        peer = pc
        let mic = factory.audioTrack(withTrackId:"mic")
        let source = factory.videoSource(forScreenCast:true)
        let capturer = RTCVideoCapturer(delegate:source)
        let video = factory.videoTrack(with:source,trackId:"screen")
        let send = RTCRtpTransceiverInit()
        send.direction = .sendOnly
        mic.isEnabled = false
        microphone = mic
        guard pc.add(mic,streamIds:["glide"]) != nil else { throw GlideError("Microphone track unavailable.") }
        guard let screen = pc.addTransceiver(with:video,init:send) else { throw GlideError("Screen track unavailable.") }
        let dc = RTCDataChannelConfiguration()
        dc.isNegotiated = true; dc.channelId = 0; dc.isOrdered = true
        guard let data = pc.dataChannel(forLabel:"",configuration:dc) else { throw GlideError("No command channel.") }
        let listener = Events()
        events = listener; channel = data; data.delegate = listener
        let offer = try await pc.offer(for:constraints)
        try Task.checkCancellation()
        try await pc.setLocalDescription(offer)
        for _ in 0..<150 where pc.iceGatheringState != .complete { try await Task.sleep(for:.milliseconds(20)) }
        try Task.checkCancellation()
        brief.apps = try await names.read()
        diagnostics.apps(brief.apps.isEmpty ? 0 : brief.apps.split(separator:"\n").count)
        let (answer,accepted) = try await account.answer(pc.localDescription?.sdp ?? offer.sdp,width:cursor.width,height:cursor.height,
            pairedLaunchAvailable:skydive_launch_available(),brief:brief)
        try Task.checkCancellation()
        remembers = accepted
        if !accepted { memory = nil }
        diagnostics.memoryUsed(accepted,offered:brief.memory != nil)
        try await pc.setRemoteDescription(RTCSessionDescription(type:.answer,sdp:answer))
        for _ in 0..<750 where data.readyState != .open { try await Task.sleep(for:.milliseconds(20)) }
        try Task.checkCancellation()
        guard data.readyState == .open else { throw GlideError("Could not open Skydive’s command channel.") }
        let parameters = screen.sender.parameters
        parameters.degradationPreference = NSNumber(value:RTCDegradationPreference.maintainResolution.rawValue)
        screen.sender.parameters = parameters
        activity.setBackgrounded(leftApp)
        activity.start()
        diagnostics.connected()
        connected = true
        connectedAt = ProcessInfo.processInfo.systemUptime
        controlPump = Task(priority:.userInitiated) { [weak self] in
            for await item in listener.controlStream {
                guard !Task.isCancelled, let self else { return }
                await self.receiveControl(item)
            }
        }
        cancelPump = Task(priority:.userInitiated) { [weak self] in
            for await item in listener.cancelStream {
                guard !Task.isCancelled, let self else { return }
                for target in item.targets { self.approval.cancel(target:target,arrival:item.arrival) }
            }
        }
        resume(model)
        try Task.checkCancellation()
        let renderer = SkydiveRenderer(width:cursor.width,height:cursor.height)
        let (signals,signal) = AsyncStream<Void>.makeStream(bufferingPolicy:.bufferingNewest(1))
        model.liveFrameSignal = signal
        // Also check for disconnection or a stalled stream without new frames.
        // Wake faster while waiting for a post-action screenshot so responses arrive sooner.
        heartbeat = Task { [weak self] in
            while !Task.isCancelled {
                signal.yield(())
                let fast = self.map { $0.feedback.pending != nil || Date() <= $0.shareAfter } ?? false
                do { try await Task.sleep(for:fast ? .milliseconds(50) : .milliseconds(150),clock:.continuous) } catch { return }
            }
        }
        pump = Task {
            var processed = Date.distantPast
            var pacing = ScreenPacing()
            var wait = ControlWait()
            for await _ in signals {
                guard !Task.isCancelled else { return }
                let frame = model.latestFrame
                let state = GlideControlState.evaluate(
                    sameDevice: device != nil && model.session?.id == device?.id,
                    channelOpen: data.readyState == .open,
                    background: streaming && leftApp == model.backgrounded && Date() > shareAfter,
                    inputReady: model.inputReady,
                    freshFrame: frame.map { valid($0) && $0.metadata.receivedAt > shareAfter } ?? false)
                if streaming && leftApp == model.backgrounded && Date() > shareAfter {
                    let reason: ControlIssue?
                    if quietInput { reason = .silent }
                    else if checking { reason = .safety }
                    else if let frame, frame.metadata.orientation != .portrait { reason = .orientation }
                    else if !model.inputReady { reason = .touch }
                    else if state == .paused { reason = .screen }
                    else { reason = nil }
                    let currentIssue = wait.update(reason,now:ProcessInfo.processInfo.systemUptime)
                    if currentIssue != issue { issue = currentIssue }
                } else { wait = ControlWait() }
                // App transitions and the deliberate post-input hold aren't capture stalls.
                diagnostics.tick(unavailable:state == .paused && streaming && Date() > shareAfter &&
                                 leftApp == model.backgrounded && (frame == nil || frame.map(valid) == false))
                switch state {
                case .disconnected:
                    stop(data.readyState == .open ? "Phone control disconnected." : "Live channel closed.",
                         data.readyState == .open ? .phoneDisconnected : .channelClosed)
                    return
                case .paused:
                    // A late frame must not erase the cursor between down and up.
                    if !model.inputReady || (frame != nil && frame?.metadata.orientation != .portrait) {
                        cancelContact()
                        if frameTime != .distantPast {
                            transition = UUID()
                            frameGate.signal()
                            cursor = GlideCursor(width:cursor.width,height:cursor.height)
                        }
                    }
                    frameTime = .distantPast
                case .ready:
                    guard let f = frame, f.metadata.receivedAt > processed else { continue }
                    let stamp = f.metadata.receivedAt
                    let prior = model.previousFrameTime
                    guard !scrollInFlight, feedback.canSample(previous:prior,frame:stamp) else { continue }
                    let urgent = feedback.pending != nil || touching || frameTime <= max(lastAction,shareAfter)
                    guard pacing.shouldRender(stamp,urgent:urgent) else { continue }
                    let started = ProcessInfo.processInfo.systemUptime
                    let before = transition
                    // Always submit the first new frame after input, during a drag,
                    // or after one second of an unchanged screen.
                    let compare = feedback.pending == nil && !touching && frameTime > max(lastAction,shareAfter)
                        && stamp.timeIntervalSince(frameTime) < 1
                    let pending = feedback.pending
                    let scroll = feedback.vertical ? pending : nil
                    let result = await renderer.prepare(f.image,time:stamp,compareWith:compare ? frameTime : nil,
                                                        scrollEnded:scroll,tapTarget:feedback.target,reference:frameTime)
                    guard !Task.isCancelled, before == transition, streaming,
                          leftApp == model.backgrounded, stamp > shareAfter,
                          model.inputReady, model.session?.id == device?.id,
                          data.readyState == .open, valid(f), model.latestFrame.map(valid) == true else { continue }
                    guard !scrollInFlight, pending == feedback.pending, let result, feedback.ready(previous:prior,frame:stamp,switchChanged:result.switchChanged) else { continue }
                    pacing.rendered(duplicate:result.duplicate)
                    if result.moving {
                        processed = stamp
                        diagnostics.render(since:started,skipped:true,moving:true)
                        continue
                    }
                    if result.duplicate && frameTime > lastAction && !touching {
                        processed = stamp
                        diagnostics.render(since:started,skipped:true)
                        continue
                    }
                    let pixel = result.buffer
                    processed = stamp
                    diagnostics.render(since:started,skipped:false,settleLimit:result.settleLimitReached)
                    let rtc = RTCVideoFrame(buffer:RTCCVPixelBuffer(pixelBuffer:pixel),rotation:._0,
                        timeStampNs:Int64(ProcessInfo.processInfo.systemUptime*1e9))
                    source.capturer(capturer,didCapture:rtc)
                    if let lift = feedback.pending {
                        if feedback.tap { diagnostics.tapFrame(delay:Date().timeIntervalSince(lift)) }
                        else { diagnostics.navigationFrame(delay:Date().timeIntervalSince(lift)) }
                        feedback.published(at:ProcessInfo.processInfo.systemUptime)
                    }
                    frameTime = stamp
                    frameGate.signal()
                    diagnostics.frame(age:-frameTime.timeIntervalSinceNow)
                }
            }
        }
        feedbackPump = Task(priority:.userInitiated) { [weak self] in
            for await item in listener.feedbackStream {
                guard !Task.isCancelled, let self else { return }
                self.receiveFastFeedback(item.feedback,arrival:item.arrival)
            }
        }
        for await bytes in listener.stream {
            try Task.checkCancellation()
            try await receive(bytes.data,model,arrival:bytes.arrival)
        }
        try Task.checkCancellation()
        stop("Channel closed.", .channelClosed)
    }

    private func receiveFastFeedback(_ feedback: FastFeedback, arrival: Double) {
        guard active else { return }
        switch feedback {
        case .ignore: return
        case .label(let progress):
            if !checking, arrival >= acceptingNotesSince { display(progress,arrival:arrival) }
        case .inkBatch(let commands):
            diagnostics.batch()
            var results = [[String:Any]]()
            var batchReply: SessionNote?
            func flushReply() {
                guard let reply = batchReply else { return }
                batchReply = nil
                display(reply,arrival:arrival)
                ReplyInbox.shared.receive(SavedReply(id:UUID(),date:Date(),note:reply))
            }
            defer { flushReply() }
            let allowed = streaming && arrival >= acceptingNotesSince
            for (index,cmd) in commands.enumerated() {
                if let result = receipts[cmd.id] { results.append(result); continue }
                let began = ProcessInfo.processInfo.systemUptime
                let handled = allowed && (cmd.note != nil || cmd.isClear)
                if handled {
                    if let reply = cmd.note {
                        if reply.kind == .done {
                            // Suppress routine action confirmations; acknowledge silently.
                        } else {
                            if let prior = batchReply, reply.kind == .reply {
                                batchReply = prior.appending(reply)
                            } else {
                                flushReply()
                                batchReply = reply
                            }
                            if !ReplyPipeline.nextInkCommandCoalesces(in:commands,after:index,receipts:receipts,allowed:allowed) {
                                flushReply()
                            }
                        }
                    } else if ReplyPipeline.shouldClearNote(note) {
                        display(nil)
                    }
                }
                if !handled { diagnostics.record(.feedback,allowed ? .unsupported : .paused,since:began,arrival:arrival) }
                var result: [String:Any] = ["command_id":cmd.id,"status":handled ? "succeeded" : "failed",
                    "timestamp":Int((ProcessInfo.processInfo.systemUptime-origin)*1e6)]
                if !handled { result["code"] = "execution_failed" }
                receipts[cmd.id] = result
                results.append(result)
            }
            flushReply()
            if !results.isEmpty {
                do {
                    let replyID = UUID().uuidString
                    let reply: [String:Any] = ["type":"computer.command.results","event_id":replyID,"results":results,"held_modifiers":[String]()]
                    let buffer = RTCDataBuffer(data:try JSONSerialization.data(withJSONObject:reply),isBinary:false)
                    let sent = ProcessInfo.processInfo.systemUptime
                    guard channel?.sendData(buffer) == true else {
                        stop("Could not acknowledge command.", .replyFailed)
                        return
                    }
                    diagnostics.sentReply(id:replyID,at:sent)
                } catch {
                    stop("Could not acknowledge command.", .replyFailed)
                }
            }
        }
    }

    private func valid(_ f: RemoteDisplayFrame) -> Bool {
        f.metadata.orientation == .portrait && f.image.width == Int(originalSize.width) &&
        f.image.height == Int(originalSize.height) && (0...1.5).contains(-f.metadata.receivedAt.timeIntervalSinceNow)
    }

    private func receive(_ bytes: Data, _ model: ProbeModel, arrival: Double) async throws {
        failure = .invalidEvent
        guard let event = try JSONSerialization.jsonObject(with:bytes) as? [String:Any] else { return }
        if let progress = SessionNote.label(event) {
            if !checking, arrival >= acceptingNotesSince { display(progress,arrival:arrival) }
            return
        }
        switch event["type"] as? String {
        case "computer.safety.started": cancelContact(); checking = true; return
        case "computer.safety.finished":
            guard event["outcome"] as? String != "blocked" else { failure = .safetyBlocked; throw GlideError("OpenAI blocked the action.") }
            checking = false; return
        case "error":
            diagnostics.serviceError(event,arrival:arrival)
            failure = .serviceError
            if (event["error"] as? [String:Any])?["code"] as? String == "rate_limit_exceeded" {
                throw GlideError("OpenAI says your Skydive usage limit is reached. Check your usage in ChatGPT, then try again after it resets.")
            }
            if memorySuspected { memoryFailed(); throw CancellationError() }
            throw GlideError("The service returned an error. Check the last action before starting again.")
        case "session.closed":
            failure = .serviceEnded
            if memorySuspected { memoryFailed(); throw CancellationError() }
            throw GlideError("Skydive ended the session.")
        case "computer.commands": diagnostics.batch()
        default: return
        }
        var results = [[String:Any]]()
        let updates = (event["updates"] as? [[String:Any]] ?? []).filter { $0["op"] as? String == "ready" }
        var batchReply: SessionNote?
        func flushReply() {
            guard let reply = batchReply else { return }
            batchReply = nil
            display(reply,arrival:arrival)
            ReplyInbox.shared.receive(SavedReply(id:UUID(),date:Date(),note:reply))
        }
        defer { flushReply() }
        for (index,item) in updates.enumerated() {
            try Task.checkCancellation()
            guard let id = item["command_id"] as? String, !id.isEmpty,
                  let body = item["command"] as? [String:Any] else { throw GlideError("Invalid command.") }
            if let result = receipts[id] { results.append(result); continue }
            let kind = body["type"] as? String
            if kind != "computer.ink" { flushReply() }
            let began = ProcessInfo.processInfo.systemUptime
            let launch = QuickLaunch.parse(body)
            let actionKind: GlideReport.Kind
            if let launch { actionKind = launch == .routine ? .shortcut : .launch }
            else { actionKind = GlideCursor.requestsHome(body) ? .home : .init(command:kind) }
            // Text replies never enter the touch or keyboard decoder.
            if kind == "computer.ink" || kind == "computer.annotations.clear" {
                let reply = SessionNote.ink(body)
                let allowed = streaming && arrival >= acceptingNotesSince
                let handled = allowed && (reply != nil || kind == "computer.annotations.clear")
                if handled {
                    if let reply {
                        if reply.kind == .done {
                            // Suppress routine action confirmations; acknowledge silently.
                        } else {
                            if let prior = batchReply, reply.kind == .reply {
                                batchReply = prior.appending(reply)
                            } else {
                                flushReply()
                                batchReply = reply
                            }
                            if !ReplyPipeline.nextInkCoalesces(in:updates,after:index,receipts:receipts,allowed:allowed) {
                                flushReply()
                            }
                        }
                    } else if ReplyPipeline.shouldClearNote(note) { display(nil) }
                }
                if !handled { diagnostics.record(.feedback,allowed ? .unsupported : .paused,since:began,arrival:arrival) }
                var result: [String:Any] = ["command_id":id,"status":handled ? "succeeded" : "failed",
                    "timestamp":Int((ProcessInfo.processInfo.systemUptime-origin)*1e6)]
                if !handled { result["code"] = "execution_failed" }
                receipts[id] = result
                results.append(result)
                continue
            }
            if kind == "computer.confirm" {
                let approved = try await askApproval(body,commandID:id,arrival:arrival,model:model)
                try Task.checkCancellation()
                diagnostics.record(actionKind,approved ? .approved : .refused,since:began,arrival:arrival)
                var result = ApprovalGate.receipt(commandID:id,approved:approved)
                result["timestamp"] = Int((ProcessInfo.processInfo.systemUptime-origin)*1e6)
                receipts[id] = result
                results.append(result)
                continue
            }
            if kind == "computer.confirm.cancel" {
                // Déjà appliquée dès sa réception.
                let result: [String:Any] = ["command_id":id,"status":"succeeded",
                    "timestamp":Int((ProcessInfo.processInfo.systemUptime-origin)*1e6)]
                receipts[id] = result
                results.append(result)
                continue
            }
            if kind == "computer.hangup" {
                diagnostics.record(actionKind,.ended,since:began)
                stop("Voice assistant ended the call.", .hangup); return
            }
            if kind == "computer.stop" {
                // La demande est terminée, mais la session reste ouverte.
                approval.taskEnded()
                cancelContact()
                diagnostics.record(actionKind,.processed,since:began,arrival:arrival)
                let result: [String:Any] = ["command_id":id,"status":"succeeded",
                    "timestamp":Int((ProcessInfo.processInfo.systemUptime-origin)*1e6)]
                receipts[id] = result
                results.append(result)
                continue
            }
            var linkPath: GlideReport.LinkPath?
            var pickupMs: Int?
            var serviceMs: Int?
            var unconfirmed = false
            var scrollStep: GlideReport.Scroll?
            var tapPoint: CGPoint?
            var tapped = false
            var navigated = false
            var verticalScroll = false
            var issue: GlideReport.Result = .paused
            let before = inputs
            var receipt: [String:Any] = ["command_id":id,"status":"succeeded"]
            do {
                let current = transition
                guard streaming, leftApp == model.backgrounded,
                      launch != nil || GlideCursor.permitsCommand(body, outsideApp:leftApp) else { throw GlideError("Screen control paused.") }
                guard ["computer.inspect","computer.wait","computer.sleep"].contains(kind ?? "") || approval.accepts(arrival:arrival) else {
                    issue = .oldView
                    throw GlideError("This action was planned before the user answered.")
                }
                if !["computer.inspect","computer.wait","computer.sleep"].contains(kind ?? ""), !GlideCursor.requestsHome(body) {
                    var probe = cursor
                    _ = try? probe.decode(body)
                    func position(_ cursor: GlideCursor) -> CGPoint? { cursor.x.flatMap { x in cursor.y.map { CGPoint(x:x,y:$0) } } }
                    var points = [CGPoint?]()
                    if kind == "computer.click" { points = [position(probe)] }
                    else if ["computer.drag","computer.hold","computer.release"].contains(kind ?? "") || cursor.dragStart != nil {
                        // Le départ compte autant que l'arrivée : iOS peut y voir un simple appui.
                        points = [position(probe),position(cursor),cursor.dragStart]
                        if let from = body["from"] as? [String:Any] {
                            var start = cursor
                            _ = try? start.decode(["type":"computer.move","x":from["x"] ?? NSNull(),"y":from["y"] ?? NSNull()])
                            points.append(position(start))
                        }
                    }
                    let time = ProcessInfo.processInfo.systemUptime
                    guard kind == "computer.move" && cursor.dragStart == nil
                            || approval.permits(points:points.compactMap { $0 },width:cursor.width,now:time) else {
                        issue = .refused
                        if !approval.stopped(now:time) {
                            display(SessionNote(.help,tr("This area stays blocked because nothing was confirmed. Type a new request to unblock it.")))
                        }
                        throw GlideError("The user did not approve this action.")
                    }
                }
                guard feedback.accepts(arrival:arrival,kind:kind) else {
                    issue = .oldView
                    throw GlideError("Waiting for a command based on the new screen.")
                }
                // The server can batch a tap and subsequent typing. Give the next
                // frame time to arrive instead of rejecting all but the first input.
                let until = ContinuousClock.now.advanced(by:.milliseconds(1200))
                try await frameGate.wait(until:until) {
                    frameTime <= max(lastAction,shareAfter) && transition == current
                }
                diagnostics.frameWait(since:began)
                issue = transition != current ? .screenChanged : (!model.inputReady ? .inputUnavailable : .frameTimeout)
                guard transition == current, streaming, leftApp == model.backgrounded,
                      frameTime > max(lastAction,shareAfter) else { throw GlideError("Screen changed.") }
                issue = actionKind == .unknown ? .unsupported : .invalidAction
                let verticalDrag = cursor.isVerticalDrag
                if kind == "computer.wait" || kind == "computer.sleep" {
                    let seconds = (body["duration"] ?? body["seconds"]) as? Double ?? ((body["ms"] as? Double ?? 250) / 1000)
                    try await Task.sleep(for:.seconds(min(2,max(0,seconds))))
                } else if kind == "computer.inspect" {
                    // Frames are sent continuously by the capture task.
                } else if let events = try cursor.contact(body) {
                    issue = checking ? .safetyCheck : .inputUnavailable
                    guard !checking, leftApp, model.backgrounded, let device, model.inputReady,
                          model.session?.id == device.id, model.latestFrame.map(valid) == true else {
                        throw GlideError("Touch unavailable.")
                    }
                    issue = .deliveryFailed
                    if !touching {
                        contactStart = began
                        lastMovement = 0
                    }
                    // Let vertical lists stop under the finger. Keep paging
                    // gestures quick and retain the longer icon drop hold.
                    let longPress = began-contactStart >= 0.5
                    if kind == "computer.release", lastMovement > 0, longPress || verticalDrag {
                        let remaining = (longPress ? 0.16 : 0.12) - (began-lastMovement)
                        if remaining > 0 { try await Task.sleep(for:.seconds(remaining)) }
                        guard transition == current, touching else { throw GlideError("Drag cancelled.") }
                    }
                    touching = true
                    resetTouchTimeout()
                    let motionStart = ContinuousClock.now
                    for (i,event) in events.enumerated() {
                        // Schedule against the start of this segment so transport
                        // delays do not compound with an extra delay at every point.
                        if i > 0 {
                            try await Task.sleep(until:motionStart.advanced(by:.milliseconds(i*22)),clock:.continuous)
                        }
                        try Task.checkCancellation()
                        guard transition == current, streaming, leftApp, model.backgrounded, model.inputReady,
                              model.session?.id == device.id else { throw GlideError("Touch interrupted.") }
                        try await device.command(CellUseRuntime.nativeCommand(event,width:Int(originalSize.width),height:Int(originalSize.height)))
                    }
                    try Task.checkCancellation()
                    guard transition == current else { throw GlideError("Touch interrupted.") }
                    inputs += 1
                    if kind == "computer.move" { lastMovement = ProcessInfo.processInfo.systemUptime }
                    if kind == "computer.release" {
                        navigated = true
                        verticalScroll = verticalDrag
                        touching = false
                        contactTimeout?.cancel()
                        lastAction = Date()
                    }
                } else if let launch {
                    issue = checking ? .safetyCheck : .inputUnavailable
                    guard !checking, !touching, cursor.dragStart == nil, model.inputReady,
                          let device, model.session?.id == device.id, model.latestFrame.map(valid) == true,
                          Date().timeIntervalSince(frameTime) < 1.5,
                          launch.permitted(disabled:UserDefaults.standard.bool(forKey:"launch.disabled"),
                              routineEnabled:UserDefaults.standard.bool(forKey:"launch.alarmRoutine"),
                              outside:leftApp,attempted:failedLaunches) else { throw GlideError("Launch unavailable.") }
                    // An open callback acknowledges the handoff only. Require a fresh
                    // view before accepting another command, even across scene changes.
                    let sessionID = generation
                    let (opened,path) = try await launcher.openApp(launch) {
                        streaming && !checking && generation == sessionID && model.session?.id == device.id
                    }
                    linkPath = path
                    pickupMs = launcher.pickupMs
                    serviceMs = launcher.serviceMs
                    try Task.checkCancellation()
                    guard sessionID == generation, streaming else { throw GlideError("Session changed.") }
                    if path.blocksRepeat || launch == .routine { failedLaunches.insert(launch) }
                    issue = .deliveryFailed
                    guard opened || path.needsVerification else { throw GlideError("Use visual navigation.") }
                    // A timed-out request may still have foregrounded the app.
                    // Keep the navigation fence until a post-launch image is sent.
                    if opened { inputs += 1 }
                    else {
                        unconfirmed = true
                        failedInputs += 1
                        receipt["status"] = "failed"
                        receipt["code"] = "execution_failed"
                    }
                    navigated = true
                    lastAction = Date()
                    shareAfter = lastAction.addingTimeInterval(0.35)
                    frameTime = .distantPast
                } else if GlideCursor.requestsHome(body) {
                    issue = checking ? .safetyCheck : .inputUnavailable
                    guard !checking, let device, model.session?.id == device.id, model.inputReady,
                          frameTime > lastAction,
                          Date().timeIntervalSince(frameTime) < 1.5, model.latestFrame.map(valid) == true
                    else { throw GlideError("Home unavailable.") }
                    issue = .deliveryFailed
                    try await device.command(.buttonTap(.home))
                    try Task.checkCancellation()
                    inputs += 1
                    lastAction = Date()
                    navigated = true
                    shareAfter = lastAction.addingTimeInterval(0.35)
                    frameTime = .distantPast
                    cursor = GlideCursor(width:cursor.width,height:cursor.height)
                } else if let count = GlideCursor.deletedCharacters(body) {
                    guard deletions.spend(count,at:ProcessInfo.processInfo.systemUptime) else { throw GlideError("Too many deletions.") }
                    issue = checking ? .safetyCheck : .inputUnavailable
                    guard !checking, !touching, let device, frameTime > lastAction else { throw GlideError("Input unavailable.") }
                    // A failure part way may already have removed characters. Never replay it.
                    for i in 0..<count {
                        if i > 0 { try await Task.sleep(for:.milliseconds(40)) }
                        try Task.checkCancellation()
                        issue = .contextChanged
                        guard transition == current, streaming, !checking, leftApp, model.backgrounded, model.inputReady,
                              model.session?.id == device.id, Date().timeIntervalSince(frameTime) < 1.5,
                              model.latestFrame.map(valid) == true else { throw GlideError("Screen changed.") }
                        issue = .deliveryFailed
                        lastAction = Date()
                        try await device.command(.keyTap(.delete,modifiers:[]))
                    }
                    try Task.checkCancellation()
                    inputs += 1; lastAction = Date()
                } else if skydive_paste_available(), let text = GlideCursor.pastedText(body) {
                    issue = checking ? .safetyCheck : .inputUnavailable
                    guard !checking, !touching, let device, frameTime > lastAction else { throw GlideError("Input unavailable.") }
                    issue = .deliveryFailed
                    try await TextPaster.paste(text,into:device) {
                        transition == current && streaming && !checking && leftApp && model.backgrounded && model.inputReady &&
                        model.session?.id == device.id && Date().timeIntervalSince(frameTime) < 1.5 &&
                        model.latestFrame.map(valid) == true
                    }
                    try Task.checkCancellation()
                    inputs += 1; lastAction = Date()
                } else if let action = try cursor.decode(body) {
                    issue = checking ? .safetyCheck : .inputUnavailable
                    guard !checking, let device, frameTime > lastAction else { throw GlideError("Input unavailable.") }
                    if case let .tap(x,y) = action { tapped = true; tapPoint = CGPoint(x:x,y:y) }
                    let size = originalSize
                    issue = .deliveryFailed
                    if case let .swipe(x,y,endX,endY,_) = action {
                        navigated = true
                        if kind == "computer.scroll" {
                            let distance = abs(endY-y)
                            if abs(endX-x) > distance { scrollStep = .horizontal }
                            else if distance < 0.15 { scrollStep = endY < y ? .fineDown : .fineUp }
                            else if distance < 0.4 { scrollStep = endY < y ? .normalDown : .normalUp }
                            else { scrollStep = endY < y ? .largeDown : .largeUp }
                        }
                        verticalScroll = kind != "computer.hotkey" && abs(endY-y) > abs(endX-x)
                    }
                    // Never send the model a partial scroll as the next actionable view.
                    scrollInFlight = kind == "computer.scroll"
                    defer { scrollInFlight = false }
                    let pace = navigated ? 1.0 : 0.65
                    try await PhoneInputDelivery.deliver(action,settleVertical:kind != "computer.hotkey",contextIsValid:{
                        self.transition == current && self.streaming && self.leftApp && model.backgrounded && model.inputReady &&
                        model.session?.id == device.id && Date().timeIntervalSince(self.frameTime) < 1.5 &&
                        model.latestFrame.map(self.valid) == true
                    },send:{ event in
                        try await device.command(CellUseRuntime.nativeCommand(event,width:Int(size.width),height:Int(size.height)))
                    },sleep:{ delay in try await Task.sleep(for:.seconds(delay * pace)) })
                    try Task.checkCancellation()
                    inputs += 1; lastAction = Date()
                }
                try Task.checkCancellation()
                let outcome: GlideReport.Result = unconfirmed ? .deliveryFailed : (inputs > before ? .accepted : .processed)
                diagnostics.record(actionKind,outcome,since:began,arrival:arrival,scroll:scrollStep,
                                   link:linkPath,pickupMs:pickupMs,serviceMs:serviceMs)
                if inputs > before && streaming {
                    activity.performedAction()
                    lastHelp = nil
                    if note?.kind == .help || note?.kind == .done { display(nil) }
                }
                if (navigated || tapped) && streaming {
                    if note == nil {
                        display(SessionNote(.progress,tr(verticalScroll ? "Scrolling…" : "Checking the screen…")))
                    }
                    feedback.began(at:lastAction,vertical:verticalScroll,tap:tapped,target:tapPoint)
                    if navigated { cursor = GlideCursor(width:cursor.width,height:cursor.height) }
                    // Wait for a post-input image before acknowledging a tap or lift. If
                    // capture stalls, retain the guard against stale input.
                    let timeout = ContinuousClock.now.advanced(by:.milliseconds(2600))
                    try await frameGate.wait(until:timeout) {
                        feedback.pending != nil && streaming
                    }
                    if feedback.pending != nil && streaming {
                        diagnostics.navigationTimeout()
                        display(SessionNote(.help,tr("Waiting for the screen to settle.")))
                    }
                }
            } catch {
                try Task.checkCancellation()
                cancelContact()
                if let delivery = error as? PhoneInputDelivery.Failure {
                    switch delivery {
                    case .contextChanged: issue = .contextChanged
                    case .invalidAction: issue = .invalidAction
                    }
                }
                diagnostics.record(actionKind,issue,since:began,arrival:arrival,scroll:scrollStep,link:linkPath,pickupMs:pickupMs,serviceMs:serviceMs)
                if launch == nil && streaming && arrival >= acceptingNotesSince && !checking {
                    switch issue {
                    case .unsupported, .invalidAction: display(SessionNote(.help,tr("I can’t perform that action on this iPhone.")))
                    case .deliveryFailed, .inputUnavailable: display(SessionNote(.help,tr("I couldn’t control this screen. Try again.")))
                    case .frameTimeout: display(SessionNote(.help,tr("I couldn’t see an updated screen.")))
                    default: break
                    }
                }
                // Keep stale commands blocked. Use the previously accepted
                // failure receipt without replaying input on a changed screen.
                if issue != .oldView { failedInputs += 1 }
                receipt["status"] = "failed"
                receipt["code"] = "execution_failed"
            }
            receipt["timestamp"] = Int((ProcessInfo.processInfo.systemUptime-origin)*1e6)
            receipts[id] = receipt; results.append(receipt)
        }
        if !results.isEmpty {
            failure = .replyFailed
            let replyID = UUID().uuidString
            let reply: [String:Any] = ["type":"computer.command.results","event_id":replyID,"results":results,"held_modifiers":[String]()]
            let buffer = RTCDataBuffer(data:try JSONSerialization.data(withJSONObject:reply),isBinary:false)
            let sent = ProcessInfo.processInfo.systemUptime
            guard channel?.sendData(buffer) == true else { throw GlideError("Could not acknowledge command.") }
            diagnostics.sentReply(id:replyID,at:sent)

        }
    }
}

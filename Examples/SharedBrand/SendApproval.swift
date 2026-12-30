import CoreGraphics
import Foundation

/// Demande d'accord affichée dans l'île dynamique et sur l'écran verrouillé.
struct ApprovalRequest: Codable, Hashable, Sendable {
    let id: String
    let text: String

    /// Le texte vient de l'assistant : une seule ligne, courte, sans caractère de contrôle.
    init(id: String, command: [String:Any]) {
        self.id = id
        let raw = ["action","title","prompt","text","message","description"].lazy
            .compactMap { command[$0] as? String }
            .map { value in
                String(value.unicodeScalars.map { scalar -> Character in
                    let invisible = CharacterSet.controlCharacters.contains(scalar) || CharacterSet.newlines.contains(scalar)
                    return invisible ? " " : Character(scalar)
                }).split(whereSeparator:\.isWhitespace).joined(separator:" ")
            }
            .first { !$0.isEmpty } ?? ""
        var clipped = ""
        for character in raw {
            if clipped.utf8.count + character.utf8.count > 150 { clipped += "…"; break }
            clipped.append(character)
        }
        text = clipped
    }
}

/// Un envoi n'a lieu qu'après un toucher de l'utilisateur. Sans réponse, rien n'est envoyé.
struct ApprovalGate {
    static let limit = 30.0

    private(set) var request: ApprovalRequest?
    private var commandID = ""
    private var deadline = 0.0
    private var decision: Bool?
    private var cancelledIDs = Set<String>()
    private var cancelledAll = -Double.infinity
    /// Les commandes reçues avant la réponse ont été préparées sans la connaître.
    private var blockedThrough = -Double.infinity
    private var cancelledByService = false
    /// Accord donné mais pas encore transmis : le service peut encore l'annuler.
    private var settling = false, revoked = false
    /// Après un refus, plus aucune action jusqu'à la fin de la tâche ou une nouvelle demande.
    private var stoppedUntil = -Double.infinity
    private static let longestStop = 45.0
    private(set) var target: CGPoint?
    /// Le bouton refusé monte ou descend avec le clavier : toute sa colonne reste interdite,
    /// jusqu'à un nouvel accord ou une nouvelle demande de l'utilisateur, trois minutes au plus.
    private var refused: (x: Double, until: Double)?
    private static let longestRefusal = 180.0

    /// Renvoie nil si l'assistant a déjà annulé cette demande.
    mutating func open(id: String, command: [String:Any], commandID: String, arrival: Double, now: Double, cursor: CGPoint? = nil) -> ApprovalRequest? {
        target = Self.point(command["at"]) ?? cursor
        cancelledByService = false
        settling = false
        revoked = false
        guard cancelledIDs.remove(commandID) == nil, arrival > cancelledAll else {
            cancelledByService = true
            finish(approved:false,now:now)
            return nil
        }
        let next = ApprovalRequest(id:id,command:command)
        request = next
        self.commandID = commandID
        deadline = now + Self.limit
        decision = nil
        return next
    }

    /// Seul le bouton de la demande affichée compte, et seul le premier toucher.
    mutating func decide(_ id: String, approved: Bool) {
        guard request?.id == id, decision == nil else { return }
        decision = approved
    }

    /// Annulation par le service, pour une demande précise ou pour toutes.
    mutating func cancel(target: String?, arrival: Double) {
        if let target {
            if request != nil && target == commandID { decision = false; cancelledByService = true }
            else if settling && target == commandID { revoked = true }
            else { cancelledIDs.insert(target) }
        } else {
            cancelledAll = max(cancelledAll,arrival)
            if request != nil { decision = false; cancelledByService = true }
            else if settling { revoked = true }
        }
    }

    /// nil tant qu'il faut attendre. `sameScreen` est faux après une pause ou un changement d'app.
    mutating func outcome(now: Double, sameScreen: Bool) -> Bool? {
        guard request != nil else { return false }
        guard sameScreen else { finish(approved:false,now:now); return false }
        guard now < deadline else { finish(approved:false,now:now); return false }
        guard let decision else { return nil }
        finish(approved:decision,now:now)
        settling = decision
        return decision
    }

    /// Demande impossible à afficher ou devenue fausse. L'utilisateur n'a rien refusé :
    /// seul le bouton visé reste interdit.
    mutating func refuse(command: [String:Any], now: Double, cursor: CGPoint? = nil) {
        target = Self.point(command["at"]) ?? cursor
        cancelledByService = true
        finish(approved:false,now:now)
    }

    /// À appeler juste avant de transmettre l'accord. Faux si le service l'a annulé entre-temps.
    mutating func settle(now: Double) -> Bool {
        guard settling, !revoked else {
            cancelledByService = true
            finish(approved:false,now:now)
            return false
        }
        settling = false
        blockedThrough = max(blockedThrough,now)
        return true
    }

    private mutating func finish(approved: Bool, now: Double) {
        request = nil
        decision = nil
        settling = false
        // Même après un accord, l'assistant doit d'abord revoir l'écran.
        blockedThrough = max(blockedThrough,now)
        refused = approved ? nil : target.map { (Double($0.x),now + Self.longestRefusal) }
        // Le service annule lui-même quand l'utilisateur corrige sa demande : la suite reste possible.
        stoppedUntil = approved || cancelledByService ? -Double.infinity : now + Self.longestStop
    }

    /// Vrai juste après un « Annuler » ou une absence de réponse.
    func stopped(now: Double) -> Bool { now < stoppedUntil }

    /// Faux si l'utilisateur vient de refuser, ou si le doigt passe par la colonne du bouton refusé.
    /// Les positions sont en pixels de l'image envoyée.
    func permits(points: [CGPoint], width: Int, now: Double) -> Bool {
        guard !stopped(now:now) else { return false }
        guard let refused, now < refused.until else { return true }
        return points.allSatisfy { abs(Double($0.x)-refused.x) > Double(width)*0.10 }
    }

    /// L'assistant annonce la fin de la tâche : le bouton refusé reste interdit.
    mutating func taskEnded() { stoppedUntil = -Double.infinity }
    /// Nouvelle demande de l'utilisateur, écrite ou dite.
    mutating func newRequest() { taskEnded(); refused = nil }

    private static func point(_ value: Any?) -> CGPoint? {
        let pair = value as? [Double] ?? (value as? [String:Any]).flatMap { p in
            (p["x"] as? Double).flatMap { x in (p["y"] as? Double).map { [x,$0] } }
        }
        guard let pair, pair.count == 2, pair.allSatisfy(\.isFinite) else { return nil }
        return CGPoint(x:pair[0],y:pair[1])
    }

    /// Faux pour une action prévue avant de connaître la réponse.
    func accepts(arrival: Double) -> Bool {
        request == nil && arrival > blockedThrough
    }

    static func receipt(commandID: String, approved: Bool) -> [String:Any] {
        approved ? ["command_id":commandID,"status":"succeeded","output":["review":"continued"]]
                 : ["command_id":commandID,"status":"interrupted","code":"review_cancelled"]
    }

    /// Annulation envoyée seule ou dans un lot de commandes.
    static func cancellations(in data: Data) -> [String?] {
        guard data.range(of:Data("computer.confirm.cancel".utf8)) != nil,
              let event = try? JSONSerialization.jsonObject(with:data) as? [String:Any] else { return [] }
        let commands: [[String:Any]] = switch event["type"] as? String {
        case "computer.confirm.cancel": [event]
        case "computer.commands":
            (event["updates"] as? [[String:Any]] ?? []).filter { $0["op"] as? String == "ready" }.compactMap { $0["command"] as? [String:Any] }
        default: []
        }
        return commands.filter { $0["type"] as? String == "computer.confirm.cancel" }.map { command in
            ["target_command_id","confirm_id","command_id"].lazy.compactMap { command[$0] as? String }.first { !$0.isEmpty }
        }
    }
}

/// Empreinte grossière de l'écran, sans le haut où s'ouvre l'île dynamique.
/// Elle sert à refuser un accord donné pour un écran qui a changé entre-temps.
struct ScreenPrint {
    private let page: [UInt8], button: [UInt8]

    /// `target` est en fraction de la largeur et de la hauteur.
    init?(_ image: CGImage, target: CGPoint?) {
        let w = Double(image.width), h = Double(image.height)
        guard let page = Self.sample(image,CGRect(x:0,y:h*0.27,width:w,height:h*0.73),24,40) else { return nil }
        self.page = page
        let side = w*0.16
        button = target.flatMap { p in
            Self.sample(image,CGRect(x:p.x*w-side/2,y:p.y*h-side/2,width:side,height:side),12,12)
        } ?? []
    }

    private static func sample(_ image: CGImage, _ area: CGRect, _ columns: Int, _ rows: Int) -> [UInt8]? {
        guard let part = image.cropping(to:area.intersection(CGRect(x:0,y:0,width:image.width,height:image.height))) else { return nil }
        var bytes = [UInt8](repeating:0,count:columns*rows)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data:buffer.baseAddress,width:columns,height:rows,bitsPerComponent:8,bytesPerRow:columns,
                space:CGColorSpaceCreateDeviceGray(),bitmapInfo:CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(part,in:CGRect(x:0,y:0,width:columns,height:rows))
            return true
        }
        return drawn ? bytes : nil
    }

    private static func distance(_ a: [UInt8], _ b: [UInt8]) -> Double {
        guard a.count == b.count else { return 1 }
        guard !a.isEmpty else { return 0 }
        return zip(a,b).reduce(0.0) { $0 + abs(Double($1.0)-Double($1.1)) } / Double(a.count*255)
    }

    func matches(_ other: ScreenPrint) -> Bool {
        Self.distance(page,other.page) < 0.06 && Self.distance(button,other.button) < 0.10
    }
}

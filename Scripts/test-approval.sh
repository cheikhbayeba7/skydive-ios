#!/bin/bash
# Vérifie l'envoi après accord : accord, refus, délai, changement d'écran,
# annulation par le service et blocage des actions pendant l'attente.
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/main.swift" <<'SWIFT'
import CoreGraphics
import Foundation

nonisolated(unsafe) let command: [String:Any] = ["type":"computer.confirm","action":"Envoyer à Awa\n dans Messages :\u{7} « Bonjour »","at":[600.0,1400.0],"ms":3000]
@MainActor func opened(arrival: Double = 10) -> ApprovalGate {
    var gate = ApprovalGate()
    let request = gate.open(id:"A",command:command,commandID:"c1",arrival:arrival,now:10.1)
    precondition(request?.text == "Envoyer à Awa dans Messages : « Bonjour »")
    precondition(gate.request?.id == "A")
    return gate
}

// Accord : seulement après le toucher. Tout ce qui était prévu avant la réponse est refusé, même lot compris.
var gate = opened()
precondition(gate.outcome(now:13.2,sameScreen:true) == nil)       // Le délai « ms » du service ne vaut pas accord.
precondition(!gate.accepts(arrival:10) && !gate.accepts(arrival:12))
gate.decide("B",approved:true)
precondition(gate.outcome(now:14,sameScreen:true) == nil)         // Bouton d'une autre demande.
gate.decide("A",approved:true)
precondition(gate.outcome(now:15,sameScreen:true) == true)
precondition(gate.settle(now:15.7))                                // L'île s'est refermée, l'accord est transmis.
precondition(!gate.accepts(arrival:10) && !gate.accepts(arrival:15.5) && gate.accepts(arrival:15.8))
precondition(gate.outcome(now:16,sameScreen:true) == false)       // Un accord ne sert qu'une fois.

// Refus : le premier toucher compte, et tout ce qui était prévu est refusé.
gate = opened()
gate.decide("A",approved:false)
gate.decide("A",approved:true)
precondition(gate.outcome(now:12,sameScreen:true) == false)
precondition(!gate.accepts(arrival:10) && !gate.accepts(arrival:11.9) && gate.accepts(arrival:12.1))

// Après un refus, l'app bloque tout, puis garde le bouton refusé interdit.
let send = CGPoint(x:620,y:1410), field = CGPoint(x:300,y:1400)
precondition(gate.stopped(now:12.5) && !gate.permits(points:[field],width:720,now:12.5) && !gate.permits(points:[],width:720,now:12.5))
gate.taskEnded()
precondition(gate.permits(points:[field],width:720,now:13) && gate.permits(points:[],width:720,now:13) && !gate.permits(points:[send],width:720,now:13))
// Le bouton remonte avec le clavier ; un glisser qui en part est refusé aussi.
precondition(!gate.permits(points:[CGPoint(x:655,y:900)],width:720,now:13) && !gate.permits(points:[field,send],width:720,now:13))
precondition(gate.permits(points:[send],width:720,now:193))         // Trois minutes au plus.
_ = gate.open(id:"C",command:command,commandID:"c3",arrival:20,now:20)
gate.decide("C",approved:true)
precondition(gate.outcome(now:21,sameScreen:true) == true && gate.permits(points:[send],width:720,now:21) && gate.target == CGPoint(x:600,y:1400))
gate = opened()
precondition(gate.outcome(now:41,sameScreen:true) == false && !gate.permits(points:[field],width:720,now:85) && gate.permits(points:[field],width:720,now:86.1))
precondition(!gate.permits(points:[send],width:720,now:200))
gate.newRequest()
precondition(gate.permits(points:[send],width:720,now:201))

// Sans réponse, après une pause ou un changement d'app : rien n'est envoyé.
gate = opened()
precondition(gate.outcome(now:40,sameScreen:true) == nil && gate.outcome(now:40.1,sameScreen:true) == false)
gate.decide("A",approved:true)
precondition(gate.outcome(now:41,sameScreen:true) == false && !gate.accepts(arrival:40))
gate = opened()
gate.decide("A",approved:true)
precondition(gate.outcome(now:12,sameScreen:false) == false)

// Annulation par le service, pendant ou avant la demande.
gate = opened()
gate.cancel(target:"autre",arrival:11)
precondition(gate.outcome(now:11.1,sameScreen:true) == nil)
gate.decide("A",approved:true)
gate.cancel(target:"c1",arrival:11.2)
precondition(gate.outcome(now:11.3,sameScreen:true) == false)
precondition(gate.permits(points:[field],width:720,now:11.4) && !gate.permits(points:[send],width:720,now:11.4))
gate = opened()
gate.cancel(target:nil,arrival:11)
precondition(gate.outcome(now:11.1,sameScreen:true) == false)
var early = ApprovalGate()
early.cancel(target:"c1",arrival:9)
precondition(early.open(id:"A",command:command,commandID:"c1",arrival:9.5,now:10) == nil && !early.accepts(arrival:9.5))
precondition(early.open(id:"B",command:command,commandID:"c2",arrival:11,now:11) != nil)
early = ApprovalGate()
early.cancel(target:nil,arrival:9)
precondition(early.open(id:"A",command:command,commandID:"c1",arrival:8,now:10) == nil)
precondition(early.open(id:"B",command:command,commandID:"c2",arrival:11,now:11) != nil)

// Île dynamique indisponible.
var hidden = ApprovalGate()
hidden.refuse(command:command,now:6)
precondition(hidden.request == nil && !hidden.accepts(arrival:5) && hidden.accepts(arrival:6.1))
precondition(!hidden.stopped(now:6.1) && !hidden.permits(points:[send],width:720,now:6.1) && hidden.permits(points:[field],width:720,now:6.1))
var blind = ApprovalGate()                                         // Sans position, le curseur sert de repère.
blind.refuse(command:["action":"x"],now:6,cursor:send)
precondition(!blind.permits(points:[send],width:720,now:7))

// L'utilisateur se ravise pendant que l'accord est transmis.
for target in ["c1",nil] as [String?] {
    gate = opened()
    gate.decide("A",approved:true)
    precondition(gate.outcome(now:12,sameScreen:true) == true)
    gate.cancel(target:target,arrival:12.3)
    precondition(!gate.settle(now:12.7) && !gate.permits(points:[send],width:720,now:13) && !gate.settle(now:13))
}

// Un écran différent annule l'accord ; l'île dynamique ouverte en haut ne compte pas.
func screen(_ page: Double, button: Double, top: Double = 0.2) -> ScreenPrint {
    let c = CGContext(data:nil,width:720,height:1560,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceGray(),bitmapInfo:0)!
    func fill(_ gray: Double, _ r: CGRect) { c.setFillColor(gray:gray,alpha:1); c.fill(CGRect(x:r.minX,y:1560-r.maxY,width:r.width,height:r.height)) }
    fill(page,CGRect(x:0,y:0,width:720,height:1560))
    fill(top,CGRect(x:0,y:0,width:720,height:400))
    fill(button,CGRect(x:560,y:1360,width:80,height:80))
    return ScreenPrint(c.makeImage()!,target:CGPoint(x:600.0/720,y:1400.0/1560))!
}
precondition(screen(0.9,button:0.4).matches(screen(0.9,button:0.4,top:0)))
precondition(!screen(0.9,button:0.4).matches(screen(0.7,button:0.4)))
precondition(!screen(0.9,button:0.4).matches(screen(0.9,button:0.9)))

// Texte absent, trop long, et réponses attendues par le service.
precondition(ApprovalRequest(id:"A",command:["action":" \n "]).text.isEmpty)
precondition(ApprovalRequest(id:"A",command:["title":"Titre"]).text == "Titre")
let long = ApprovalRequest(id:"A",command:["action":String(repeating:"é",count:900)]).text
precondition(long.hasSuffix("…") && long.utf8.count <= 153)
let yes = ApprovalGate.receipt(commandID:"c1",approved:true), no = ApprovalGate.receipt(commandID:"c1",approved:false)
precondition(yes["status"] as? String == "succeeded" && (yes["output"] as? [String:String])?["review"] == "continued")
precondition(no["status"] as? String == "interrupted" && no["code"] as? String == "review_cancelled" && no["output"] == nil)

func found(_ json: String) -> [String?] { ApprovalGate.cancellations(in:Data(json.utf8)) }
precondition(found(#"{"type":"computer.confirm.cancel"}"#) == [nil])
precondition(found(#"{"type":"computer.confirm.cancel","target_command_id":"c1"}"#) == ["c1"])
precondition(found(#"{"type":"computer.commands","updates":[{"op":"ready","command_id":"x","command":{"type":"computer.confirm.cancel","confirm_id":"c1"}}]}"#) == ["c1"])
precondition(found(#"{"type":"computer.commands","updates":[{"op":"ready","command":{"type":"computer.text","text":"computer.confirm.cancel"}}]}"#).isEmpty)
print("Accord : toucher, refus, délai, changement d'écran, annulation et blocage vérifiés")
SWIFT
swiftc -swift-version 6 Examples/SharedBrand/SendApproval.swift "$tmp/main.swift" -o "$tmp/check"
"$tmp/check"

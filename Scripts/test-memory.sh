#!/bin/bash
# Vérifie la mémoire locale : révisions, doublons, morceaux, pages, durée,
# séparation des comptes, effacement et fichier abîmé.
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/main.swift" <<'SWIFT'
import Foundation

let folder = URL(fileURLWithPath:CommandLine.arguments[1])
let key = String(repeating:"a",count:64), other = String(repeating:"b",count:64)
let start = Date(timeIntervalSince1970:1_800_000_000)

func open(_ key: String = key, at date: Date = start) throws -> SkydiveMemory {
    try SkydiveMemory(directory:folder,key:key,now:date)
}
func parse(_ data: Data) -> [String:Any] {
    try! JSONSerialization.jsonObject(with:data) as! [String:Any]
}
func mustFail(line: UInt = #line, _ body: () async throws -> Void) async {
    do { try await body() } catch { return }
    fatalError("Accepté à tort, ligne \(line)")
}
func update(_ id: String, _ base: Int, _ rest: String = "") -> Data {
    Data(#"{"type":"memory.update","update":{"update_id":"\#(id)","base_revision":\#(base)\#(rest)}}"#.utf8)
}
func request(_ revision: Int, _ page: Int = 0, stream: String = "gzip-binary-v1") -> Data {
    Data(#"{"type":"memory.history.request","origin_revision":\#(revision),"page_index":\#(page),"stream":"\#(stream)"}"#.utf8)
}
func gunzip(_ data: Data) throws -> Data {
    let input = folder.appending(path:"page.gz")
    try data.write(to:input)
    let task = Process(), pipe = Pipe()
    task.executableURL = URL(fileURLWithPath:"/usr/bin/gzip")
    task.arguments = ["-dc",input.path]
    task.standardOutput = pipe
    try task.run()
    let output = pipe.fileHandleForReading.readDataToEndOfFile()
    task.waitUntilExit()
    precondition(task.terminationStatus == 0)
    return output
}
func number(_ data: Data, _ range: Range<Int>) -> Int {
    data.dropFirst(range.lowerBound).prefix(range.count).reduce(0) { $0 << 8 | Int($1) }
}
func page(_ frames: [MemoryFrame], revision: Int, index: Int = 0) throws -> String {
    var packed = Data()
    for (i,frame) in frames.enumerated() {
        precondition(frame.binary && frame.data.count > 24 && frame.data.count <= 24+32*1024)
        precondition(number(frame.data,0..<8) == revision && number(frame.data,8..<16) == index)
        precondition(number(frame.data,16..<20) == i && number(frame.data,20..<24) == frames.count)
        packed += frame.data.dropFirst(24)
    }
    return String(decoding:try gunzip(packed),as:UTF8.self)
}

// JSON : nombres intacts, clés triées, texte non modifié, entrées invalides refusées.
let raw = #" { "z" : 1797380000.1230001 , "a":[1.0,-2e3,true,null,"é\/\n\u00e9\ud83d\ude00\u0001"], "m":{} } "#
let value = try JSONValue(parsing:Data(raw.utf8))
precondition(String(decoding:value.encoded(),as:UTF8.self) ==
    #"{"a":[1.0,-2e3,true,null,"é/\né😀\u0001"],"m":{},"z":1797380000.1230001}"#)
for bad in ["","{","[1,]","{\"a\":1,}","01","1.","\"\\x\"","\"\\ud800\"","nul","[1] 2",String(repeating:"[",count:300)] {
    await mustFail { _ = try JSONValue(parsing:Data(bad.utf8)) }
}

// Première session : offre vide, puis page demandée avant la première écriture.
do {
    let memory = try open()
    let offer = parse(try await memory.offer())
    let history = offer["history"] as! [String:Any], snapshot = offer["state_snapshot"] as! [String:Any]
    precondition(history["resume"] as? Bool == false && history["number"] as? Int == 1)
    precondition(history["retention_days"] as? Int == 30 && history["remaining_items"] as? Int == 10_000)
    precondition(history["last_item_sequence"] == nil)
    precondition(snapshot["revision"] as? Int == 0 && snapshot["next_task_id"] as? Int == 1)
    precondition((snapshot["items"] as! [Any]).isEmpty)
    let early = try await memory.handle(request(0))
    precondition(early.isEmpty)
    let waiting = await memory.waitingForFirstUpdate
    precondition(waiting)
    let frames = try await memory.handle(update("u1",0,#","upsert_tasks":[{"id":1,"title":"Appeler","state":"done"},{"id":2,"title":"Alarmes","state":"active"}],"next_task_id":3,"upsert_items":[{"id":"b","created":10,"text":"é"},{"text":"x","id":"a","created":10},{"id":"c","created":1799999990.5}],"last_item_sequence":7"#))
    let ack = parse(frames[0].data)
    precondition(ack["type"] as? String == "memory.updated" && ack["outcome"] as? String == "committed")
    precondition(ack["revision"] as? Int == 1 && ack["update_id"] as? String == "u1" && !frames[0].binary)
    let first = try page(Array(frames.dropFirst()),revision:0)
    precondition(first == #"[{"created":1799999990.5,"id":"c"},{"created":10,"id":"a","text":"x"},{"created":10,"id":"b","text":"é"}]"#,first)

    // Un doublon identique est reconfirmé sans être appliqué ; un doublon différent est refusé.
    let same = try await memory.handle(update("u2",1,#","delete_item_ids":["a"]"#))
    let again = try await memory.handle(update("u2",1,#","delete_item_ids":["a"]"#))
    precondition(parse(same[0].data)["revision"] as? Int == 2 && parse(again[0].data)["revision"] as? Int == 2)
    await mustFail { _ = try await memory.handle(update("u2",1,#","delete_item_ids":["b"]"#)) }
    await mustFail { _ = try await memory.handle(update("u9",7)) }
    await mustFail { _ = try await memory.handle(update("u9",2,#","upsert_secrets":[]"#)) }
    await mustFail { _ = try await memory.handle(update("u9",2,#","upsert_items":[{"created":1}]"#)) }

    // Une mise à jour refusée ne change rien.
    let kept = try page(try await memory.handle(request(2)),revision:2)
    precondition(!kept.contains(#""id":"a""#) && kept.contains(#""id":"b""#))

    // Morceaux dans l'ordre, puis désordonnés.
    let whole = Data(#"{"update_id":"u3","base_revision":2,"upsert_files":[{"id":"f"}]}"#.utf8)
    func chunk(_ i: Int, _ part: Data, count: Int = 2) -> Data {
        Data(#"{"type":"memory.update.chunk","chunk":{"update_id":"u3","index":\#(i),"count":\#(count),"data":"\#(part.base64EncodedString())"}}"#.utf8)
    }
    await mustFail { _ = try await memory.handle(chunk(1,whole)) }
    let half = try await memory.handle(chunk(0,whole.prefix(20)))
    precondition(half.isEmpty)
    let joined = try await memory.handle(chunk(1,whole.dropFirst(20)))
    precondition(parse(joined[0].data)["revision"] as? Int == 3)

    let missing = try await memory.handle(Data(#"{"type":"memory.attachment.request","attachment_id":"p","transfer_id":"t"}"#.utf8))
    precondition(parse(missing[0].data)["type"] as? String == "memory.attachment.unavailable")
    await mustFail { _ = try await memory.handle(request(99)) }
    await mustFail { _ = try await memory.handle(request(3,stream:"zip")) }
    let json = parse(try await memory.handle(request(3,stream:"json"))[0].data)
    precondition(json["type"] as? String == "memory.history.page" && json["chunk_count"] as? Int == 1)
}

// Deuxième session : tout est là, l'historique est nouveau et la tâche coupée n'est plus active.
do {
    let memory = try open(at:start.addingTimeInterval(60))
    let offer = parse(try await memory.offer())
    let history = offer["history"] as! [String:Any], snapshot = offer["state_snapshot"] as! [String:Any]
    precondition(history["resume"] as? Bool == false && history["number"] as? Int == 2)
    precondition(history["remaining_items"] as? Int == 9_998)
    precondition(snapshot["revision"] as? Int == 3 && snapshot["last_update_id"] as? String == "u3")
    precondition(snapshot["next_task_id"] as? Int == 3 && (snapshot["files"] as! [Any]).count == 1)
    let tasks = snapshot["tasks"] as! [[String:Any]]
    precondition(tasks.map { $0["state"] as! String } == ["done","done"])
    precondition(tasks[1]["title"] as? String == "[Interrupted, not finished] Alarmes")
    // La page garde la vue du début de session malgré une nouvelle écriture.
    _ = try await memory.handle(update("u4",3,#","upsert_items":[{"id":"n","created":1800000050}]"#))
    let old = try page(try await memory.handle(request(3)),revision:3)
    precondition(!old.contains(#""id":"n""#))
    let new = try page(try await memory.handle(request(4)),revision:4)
    precondition(new.hasPrefix(#"[{"created":1800000050,"id":"n"}"#))
    await memory.close()
    await mustFail { _ = try await memory.handle(update("late",4)) }
}

// Pagination par 200 et trames de 32 Kio.
do {
    let memory = try open(other)
    let filler = (0..<450).map { i in
        #"{"id":"i\#(i)","created":\#(i),"text":"\#((0..<14).map { _ in UUID().uuidString }.joined())"}"#
    }.joined(separator:",")
    _ = try await memory.handle(update("big",0,#","upsert_items":[\#(filler)]"#))
    var counts = [Int]()
    for index in 0..<4 {
        let frames = try await memory.handle(request(1,index))
        if index == 0 { precondition(frames.count > 1) }
        let list = try JSONSerialization.jsonObject(with:Data(try page(frames,revision:1,index:index).utf8)) as! [Any]
        counts.append(list.count)
    }
    precondition(counts == [200,200,50,0])
}

// Les comptes ne se mélangent pas.
let mine = parse(try await open().offer())["state_snapshot"] as! [String:Any]
let theirs = parse(try await open(other).offer())["state_snapshot"] as! [String:Any]
precondition(mine["revision"] as? Int == 4 && theirs["revision"] as? Int == 1)
await mustFail { _ = try open("../x") }

// Trente jours après leur dernière écriture, les éléments disparaissent.
do {
    let near = parse(try await open(at:start.addingTimeInterval(29*86_400)).offer())
    precondition((near["history"] as! [String:Any])["remaining_items"] as? Int == 9_997)
    let far = try open(at:start.addingTimeInterval(31*86_400))
    let snapshot = parse(try await far.offer())
    precondition((snapshot["history"] as! [String:Any])["remaining_items"] as? Int == 10_000)
    precondition(((snapshot["state_snapshot"] as! [String:Any])["tasks"] as! [Any]).isEmpty)
}

// Longue session : la mémoire ne déborde pas, garde les demandes et oublie le repos.
do {
    let long = String(repeating:"d",count:64)
    let memory = try open(long)
    _ = try await memory.handle(update("0",0,#","upsert_items":[{"id":"ask","kind":"user_text","task_ids":[1],"created":1}]"#))
    var base = 1
    for block in 0..<11 {
        let items = (0..<1000).map { #"{"id":"r\#(block)-\#($0)","kind":"reasoning","task_ids":[\#($0 % 2 == 0 ? "" : "1")],"created":\#(100+block)}"# }
        _ = try await memory.handle(update("b\(block)",base,#","upsert_items":[\#(items.joined(separator:","))]"#))
        base += 1
    }
    let left = parse(try await memory.offer())["history"] as! [String:Any]
    let remaining = left["remaining_items"] as! Int
    precondition(remaining >= 0 && remaining < 1001,"\(remaining)")
    await memory.close()
    let next = try open(long,at:start.addingTimeInterval(60))
    let offer = parse(try await next.offer())
    precondition((offer["history"] as! [String:Any])["remaining_items"] as? Int == 8_000)
    precondition((offer["state_snapshot"] as! [String:Any])["revision"] as? Int == 12)
    var all = ""
    for index in 0..<10 { all += try page(try await next.handle(request(12,index)),revision:12,index:index) }
    precondition(all.contains(#""id":"ask""#) && !all.contains(#""task_ids":[]"#))
}

// Le ménage retire du disque ce qui a expiré, sans session, et garde le reste.
do {
    let old = String(repeating:"e",count:64)
    let folder = folder.appending(path:"menage")
    func open(_ key: String, at date: Date = start) throws -> SkydiveMemory { try SkydiveMemory(directory:folder,key:key,now:date) }
    let file = folder.appending(path:old+".json")
    let first = try open(old)
    _ = try await first.handle(update("0",0,#","upsert_tasks":[{"id":1,"title":"","state":"running"}],"upsert_items":[{"id":"vieux","kind":"user_text","task_ids":[1],"created":1}]"#))
    let one = await first.startedTasks
    precondition(one == 1)
    await first.close()
    let second = try open(old,at:start.addingTimeInterval(20*86_400))
    _ = try await second.handle(update("1",1,#","upsert_items":[{"id":"neuf","kind":"user_text","task_ids":[1],"created":2}]"#))
    let none = await second.startedTasks
    precondition(none == 0)
    await second.close()
    try FileManager.default.setAttributes([.modificationDate:start.addingTimeInterval(20*86_400)],ofItemAtPath:file.path)
    await SkydiveMemory.cleanUp(directory:folder,now:start.addingTimeInterval(31*86_400))
    let kept = String(decoding:try Data(contentsOf:file),as:UTF8.self)
    precondition(!kept.contains("vieux") && kept.contains("neuf"))
    // Effacée pendant le ménage : elle ne revient pas.
    let bytes = try Data(contentsOf:file)
    let cleaning = try open(old,at:start.addingTimeInterval(60*86_400))
    try SkydiveMemory.erase(directory:folder,key:old)
    await cleaning.closeAfterCleanup()
    precondition(!SkydiveMemory.exists(directory:folder,key:old))
    try bytes.write(to:file)
    try FileManager.default.setAttributes([.modificationDate:start],ofItemAtPath:file.path)
    precondition(SkydiveMemory.exists(directory:folder,key:old))
    await SkydiveMemory.cleanUp(directory:folder,now:start.addingTimeInterval(31*86_400))
    precondition(!SkydiveMemory.exists(directory:folder,key:old))
}

// Un élément expiré par le service n'est plus renvoyé.
do {
    let memory = try open(String(repeating:"c",count:64))
    _ = try await memory.handle(update("e",0,#","upsert_items":[{"id":"old","created":1,"expires_at":5},{"id":"ok","created":2}]"#))
    let text = try page(try await memory.handle(request(1)),revision:1)
    precondition(text == #"[{"created":2,"id":"ok"}]"#)
}

// Fichier abîmé : mis de côté, jamais bloquant. Effacement complet.
let file = folder.appending(path:key+".json")
try Data("{abîmé".utf8).write(to:file)
let fresh = parse(try await open().offer())["state_snapshot"] as! [String:Any]
precondition(fresh["revision"] as? Int == 0)
_ = try await open().handle(update("z",0,#","upsert_items":[{"id":"k"}]"#))
precondition(FileManager.default.fileExists(atPath:file.path))
precondition(SkydiveMemory.savedItems(directory:folder,key:key) == 1)
try SkydiveMemory.erase(directory:folder,key:key)
precondition(!FileManager.default.fileExists(atPath:file.path))
let rest = try FileManager.default.contentsOfDirectory(atPath:folder.path).filter { $0.hasPrefix(key) }
precondition(rest.isEmpty)
precondition(SkydiveMemory.savedItems(directory:folder,key:key) == 0)
precondition(SkydiveMemory.savedItems(directory:folder,key:other) == 450)
try SkydiveMemory.erase(directory:folder,key:key)

precondition(ControlEvent.matches(update("a",0)) && ControlEvent.matches(request(0)))
precondition(ControlEvent.matches(Data(#"{"type":"input.accepted","submission_id":"s"}"#.utf8)))
precondition(!ControlEvent.matches(Data(#"{"type":"computer.commands","updates":[{"command":{"text":"\"memory.update\""}}]}"#.utf8)))
print("Mémoire : révisions, doublons, morceaux, pages, durée, comptes et effacement vérifiés")
SWIFT
swiftc -swift-version 6 Examples/CellUseDemo/SkydiveMemory.swift "$tmp/main.swift" -o "$tmp/check"
mkdir "$tmp/archive"
"$tmp/check" "$tmp/archive"

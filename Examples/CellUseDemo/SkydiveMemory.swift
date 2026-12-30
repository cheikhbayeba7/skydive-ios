import CryptoKit
import Foundation
import zlib

/// Mémoire de Skydive, gardée sur cet iPhone et renvoyée au service au début
/// de chaque session. Le format suit les notes publiques de Ripcord et de
/// Freefall (voir THIRD_PARTY_NOTICES.md). Aucun élément enregistré n'est
/// jamais exécuté ni interprété comme une demande.

struct MemoryError: Error {
    let reason: String
    init(_ reason: String) { self.reason = reason }
}

/// JSON qui conserve les nombres tels qu'ils ont été écrits et trie les clés :
/// le service compare les pages renvoyées à ce qu'il a lui-même enregistré.
enum JSONValue: Sendable, Equatable {
    case null, bool(Bool), number(String), string(String)
    case array([JSONValue]), object([String:JSONValue])

    init(parsing data: Data) throws {
        var reader = Reader(bytes:Array(data))
        self = try reader.value(depth:0)
        reader.space()
        guard reader.position == reader.bytes.count else { throw MemoryError("JSON") }
    }

    subscript(key: String) -> JSONValue? {
        if case .object(let fields) = self { return fields[key] }
        return nil
    }
    var text: String? { if case .string(let value) = self { return value } else { return nil } }
    var integer: Int? {
        guard case .number(let digits) = self, let value = Int(digits), value >= 0 else { return nil }
        return value
    }
    var double: Double? { if case .number(let digits) = self { return Double(digits) } else { return nil } }
    static func int(_ value: Int) -> JSONValue { .number(String(value)) }

    func encoded() -> Data {
        var out = [UInt8]()
        write(to:&out)
        return Data(out)
    }

    private func write(to out: inout [UInt8]) {
        switch self {
        case .null: out += Array("null".utf8)
        case .bool(let value): out += Array((value ? "true" : "false").utf8)
        case .number(let digits): out += Array(digits.utf8)
        case .string(let value): Self.write(value,to:&out)
        case .array(let list):
            out.append(UInt8(ascii:"["))
            for (i,value) in list.enumerated() {
                if i > 0 { out.append(UInt8(ascii:",")) }
                value.write(to:&out)
            }
            out.append(UInt8(ascii:"]"))
        case .object(let fields):
            out.append(UInt8(ascii:"{"))
            for (i,key) in fields.keys.sorted(by:Self.precedes).enumerated() {
                if i > 0 { out.append(UInt8(ascii:",")) }
                Self.write(key,to:&out)
                out.append(UInt8(ascii:":"))
                fields[key]!.write(to:&out)
            }
            out.append(UInt8(ascii:"}"))
        }
    }

    static func precedes(_ a: String, _ b: String) -> Bool { a.utf8.lexicographicallyPrecedes(b.utf8) }

    private static func write(_ value: String, to out: inout [UInt8]) {
        let hex = Array("0123456789abcdef".utf8)
        out.append(UInt8(ascii:"\""))
        for byte in value.utf8 {
            switch byte {
            case 0x22, 0x5c: out += [0x5c,byte]
            case 0x08: out += [0x5c,UInt8(ascii:"b")]
            case 0x09: out += [0x5c,UInt8(ascii:"t")]
            case 0x0a: out += [0x5c,UInt8(ascii:"n")]
            case 0x0c: out += [0x5c,UInt8(ascii:"f")]
            case 0x0d: out += [0x5c,UInt8(ascii:"r")]
            case 0..<0x20: out += Array("\\u00".utf8) + [hex[Int(byte >> 4)],hex[Int(byte & 15)]]
            default: out.append(byte)
            }
        }
        out.append(UInt8(ascii:"\""))
    }

    private struct Reader {
        let bytes: [UInt8]
        var position = 0

        mutating func space() {
            while position < bytes.count, [0x20,0x09,0x0a,0x0d].contains(bytes[position]) { position += 1 }
        }
        private var next: UInt8? { position < bytes.count ? bytes[position] : nil }
        private mutating func take(_ byte: Character) -> Bool {
            guard next == byte.asciiValue else { return false }
            position += 1
            return true
        }
        private mutating func word(_ word: String, _ value: JSONValue) throws -> JSONValue {
            let expected = Array(word.utf8)
            guard bytes.count-position >= expected.count,
                  Array(bytes[position..<position+expected.count]) == expected else { throw MemoryError("JSON") }
            position += expected.count
            return value
        }

        mutating func value(depth: Int) throws -> JSONValue {
            guard depth < 128 else { throw MemoryError("JSON") }
            space()
            guard let byte = next else { throw MemoryError("JSON") }
            switch Character(UnicodeScalar(byte)) {
            case "n": return try word("null",.null)
            case "t": return try word("true",.bool(true))
            case "f": return try word("false",.bool(false))
            case "\"": return .string(try string())
            case "[":
                position += 1
                var list = [JSONValue]()
                space()
                if take("]") { return .array(list) }
                while true {
                    list.append(try value(depth:depth+1))
                    space()
                    if take("]") { return .array(list) }
                    guard take(",") else { throw MemoryError("JSON") }
                }
            case "{":
                position += 1
                var fields = [String:JSONValue]()
                space()
                if take("}") { return .object(fields) }
                while true {
                    space()
                    let key = try string()
                    space()
                    guard take(":") else { throw MemoryError("JSON") }
                    fields[key] = try value(depth:depth+1)
                    space()
                    if take("}") { return .object(fields) }
                    guard take(",") else { throw MemoryError("JSON") }
                }
            default: return .number(try number())
            }
        }

        private mutating func digits() -> Int {
            let start = position
            while let byte = next, (0x30...0x39).contains(byte) { position += 1 }
            return position-start
        }

        private mutating func number() throws -> String {
            let start = position
            _ = take("-")
            let zero = next == UInt8(ascii:"0")
            let whole = digits()
            guard whole > 0, !zero || whole == 1 else { throw MemoryError("JSON") }
            if take(".") { guard digits() > 0 else { throw MemoryError("JSON") } }
            if take("e") || take("E") {
                if !take("+") { _ = take("-") }
                guard digits() > 0 else { throw MemoryError("JSON") }
            }
            return String(decoding:bytes[start..<position],as:UTF8.self)
        }

        private mutating func unit() throws -> UInt32 {
            guard bytes.count-position >= 4,
                  bytes[position..<position+4].allSatisfy({ Character(UnicodeScalar($0)).isHexDigit && $0 < 128 }),
                  let value = UInt32(String(decoding:bytes[position..<position+4],as:UTF8.self),radix:16)
            else { throw MemoryError("JSON") }
            position += 4
            return value
        }

        private mutating func string() throws -> String {
            guard take("\"") else { throw MemoryError("JSON") }
            var out = [UInt8]()
            while let byte = next {
                position += 1
                if byte == UInt8(ascii:"\"") {
                    guard let text = String(validating:out,as:UTF8.self) else { throw MemoryError("JSON") }
                    return text
                }
                guard byte >= 0x20 else { throw MemoryError("JSON") }
                guard byte == UInt8(ascii:"\\") else { out.append(byte); continue }
                guard let escape = next else { throw MemoryError("JSON") }
                position += 1
                switch Character(UnicodeScalar(escape)) {
                case "\"","\\","/": out.append(escape)
                case "b": out.append(0x08)
                case "f": out.append(0x0c)
                case "n": out.append(0x0a)
                case "r": out.append(0x0d)
                case "t": out.append(0x09)
                case "u":
                    var code = try unit()
                    if (0xd800..<0xdc00).contains(code) {
                        guard take("\\"), take("u") else { throw MemoryError("JSON") }
                        let low = try unit()
                        guard (0xdc00..<0xe000).contains(low) else { throw MemoryError("JSON") }
                        code = 0x10000 + (code-0xd800) << 10 + (low-0xdc00)
                    }
                    guard let scalar = UnicodeScalar(code) else { throw MemoryError("JSON") }
                    out += Array(String(Character(scalar)).utf8)
                default: throw MemoryError("JSON")
                }
            }
            throw MemoryError("JSON")
        }
    }
}

/// Un message à renvoyer sur le canal de données.
struct MemoryFrame: Sendable {
    let data: Data
    let binary: Bool
}

/// Ces événements suivent une file séparée : une action longue à l'écran ne
/// doit pas retarder la confirmation d'une écriture.
enum ControlEvent {
    static func matches(_ data: Data) -> Bool {
        guard data.range(of:Data("\"memory.".utf8)) != nil || data.range(of:Data("\"input.accepted\"".utf8)) != nil,
              let event = try? JSONSerialization.jsonObject(with:data) as? [String:Any],
              let type = event["type"] as? String else { return false }
        return type.hasPrefix("memory.") || type == "input.accepted"
    }
}

actor SkydiveMemory {
    static let days = 30
    static let maxItems = 10_000
    /// Place laissée libre au début : une longue session ne doit pas remplir la mémoire.
    private static let startItems = 2_000
    private static let maxArchive = 32 << 20
    private static let maxUpdate = 7 << 20
    private static let pageSize = 200
    private static let chunkSize = 32 * 1024
    private static let mutations: Set<String> = ["delete_task_ids","delete_file_ids","delete_item_ids",
                                                 "upsert_tasks","upsert_files","upsert_items"]

    /// Contenu reçu et date de sa dernière écriture ici.
    private struct Record: Sendable {
        var saved: Double
        var body: JSONValue
    }
    private struct Commit: Sendable {
        let id: String, digest: String
        let revision: Int
    }
    private struct Archive: Sendable {
        var number = 0, revision = 0, nextTask = 1
        var tasks = [Int:Record](), files = [String:Record](), items = [String:Record]()
        var recent = [Commit]()
    }
    private struct Parts { let id: String, count: Int; var next = 0, data = Data() }

    private let file: URL
    private let history = UUID().uuidString.lowercased()
    private var archive: Archive
    private let origin: Archive
    private var pinned: Archive?
    private var parts: Parts?
    private var firstRequest: JSONValue?
    private var closed = false
    private var openedAt: Double
    private let clock: ContinuousClock.Instant = .now
    private static let finished: Set<String> = ["done","completed","cancelled","canceled","failed"]
    private(set) var updates = 0
    /// Tâches créées pendant cette session.
    private(set) var startedTasks = 0
    private(set) var pages = 0
    /// Il reste des changements à écrire sur le disque, par exemple après un échec.
    private(set) var unsaved = false
    private var lastWrite = -Double.infinity

    static var defaultDirectory: URL { URL.applicationSupportDirectory.appending(path:"Memory") }

    /// Identifie le compte sans écrire son identifiant sur le disque.
    static func key(account: String?, subject: String?) -> String? {
        guard let subject, !subject.isEmpty else { return nil }
        let digest = SHA256.hash(data:Data("\(account ?? "")\n\(subject)".utf8))
        return digest.map { String(format:"%02x",$0) }.joined()
    }

    private static func location(_ directory: URL, _ key: String) throws -> URL {
        guard key.count == 64, key.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { throw MemoryError("key") }
        return directory.appending(path:key+".json")
    }

    init(directory: URL = SkydiveMemory.defaultDirectory, key: String, now: Date = Date()) throws {
        file = try Self.location(directory,key)
        openedAt = now.timeIntervalSince1970
        var loaded = Archive()
        if FileManager.default.fileExists(atPath:file.path) {
            let data = try Data(contentsOf:file)
            do { loaded = try Self.decode(data) }
            catch {
                // Un fichier illisible ne doit pas bloquer Skydive. Il est mis de côté.
                let broken = file.appendingPathExtension("illisible")
                try? FileManager.default.removeItem(at:broken)
                try FileManager.default.moveItem(at:file,to:broken)
            }
        }
        let before = (loaded.tasks.count,loaded.files.count,loaded.items.count)
        var interrupted = false
        let limit = openedAt - Double(Self.days)*86_400
        loaded.tasks = loaded.tasks.filter { $0.value.saved > limit }
        loaded.files = loaded.files.filter { $0.value.saved > limit }
        let now = openedAt
        loaded.items = loaded.items.filter { $0.value.saved > limit && !Self.expired($0.value.body,at:now) }
        // Au repos, le service écrit plusieurs raisonnements par seconde. Ceux qui ne
        // concernent aucune tâche ne servent plus après la session.
        loaded.items = loaded.items.filter { !Self.isIdle($0.value.body) }
        Self.trim(&loaded.items,to:Self.startItems)
        // Une tâche coupée ne repart jamais seule : l'utilisateur doit la redemander.
        for (id,record) in loaded.tasks {
            guard case .object(var fields) = record.body, !Self.finished.contains(fields["state"]?.text ?? "") else { continue }
            interrupted = true
            fields["state"] = .string("done")
            fields["title"] = .string("[Interrupted, not finished] " + (fields["title"]?.text ?? ""))
            loaded.tasks[id]?.body = .object(fields)
        }
        // Ce qui a expiré doit aussi disparaître du fichier, à la fermeture au plus tard.
        unsaved = interrupted || before != (loaded.tasks.count,loaded.files.count,loaded.items.count)
        loaded.number += 1
        archive = loaded
        origin = loaded
    }

    /// Champs à ajouter à l'offre. Chaque connexion ouvre un nouvel historique.
    func offer() throws -> Data {
        let history: [String:JSONValue] = ["id":.string(history),"number":.int(archive.number),"resume":.bool(false),
            "retention_days":.int(Self.days),"remaining_items":.int(Self.maxItems-archive.items.count)]
        let data = JSONValue.object(["history":.object(history),"state_snapshot":try snapshot(archive)]).encoded()
        guard data.count <= Self.maxUpdate else { throw MemoryError("size") }
        return data
    }

    private func snapshot(_ archive: Archive) throws -> JSONValue {
        var fields: [String:JSONValue] = ["version":.int(1),"revision":.int(archive.revision),
            "next_task_id":.int(archive.nextTask),
            "tasks":.array(archive.tasks.sorted { $0.key < $1.key }.map(\.value.body)),
            "files":.array(archive.files.sorted { JSONValue.precedes($0.key,$1.key) }.map(\.value.body)),
            "items":.array([])]
        if let last = archive.recent.last { fields["last_update_id"] = .string(last.id) }
        return .object(fields)
    }

    private static func isReasoning(_ item: JSONValue) -> Bool { item["kind"]?.text == "reasoning" }
    private static func isIdle(_ item: JSONValue) -> Bool { isReasoning(item) && item["task_ids"] == .array([]) }

    /// Retire d'abord les raisonnements, du plus ancien au plus récent, puis le reste.
    private static func trim(_ items: inout [String:Record], to limit: Int) {
        guard items.count > limit else { return }
        let ordered = newestFirst(items)
        let kept = ordered.filter { !isReasoning($0) } + ordered.filter(isReasoning)
        for id in kept.dropFirst(limit).compactMap({ $0["id"]?.text }) { items[id] = nil }
    }

    var waitingForFirstUpdate: Bool { firstRequest != nil }

    /// Répond à une page demandée alors que la mémoire est encore vide.
    func answerFirstRequest() throws -> [MemoryFrame] {
        guard !closed, let request = firstRequest else { return [] }
        firstRequest = nil
        return try page(request)
    }

    func close() {
        guard !closed else { return }
        closed = true
        if unsaved { save() }
    }

    /// Fin du ménage : un fichier effacé entre-temps par l'utilisateur ne doit pas revenir.
    func closeAfterCleanup() {
        Self.disk.withLock {
            if FileManager.default.fileExists(atPath:file.path) { close() } else { closed = true }
        }
    }
    private static let disk = NSLock()

    private func save() {
        do {
            var bytes = Self.encode(archive)
            while bytes.count > Self.maxArchive, archive.items.count > 1 {
                Self.trim(&archive.items,to:archive.items.count/2)
                bytes = Self.encode(archive)
            }
            guard bytes.count <= Self.maxArchive else { throw MemoryError("size") }
            try write(bytes)
            unsaved = false
        } catch { unsaved = true }
        lastWrite = now
    }

    func handle(_ data: Data) throws -> [MemoryFrame] {
        guard !closed else { throw MemoryError("closed") }
        let event = try JSONValue(parsing:data)
        let update: JSONValue
        switch event["type"]?.text {
        case "memory.update":
            guard parts == nil, let body = event["update"] else { throw MemoryError("update") }
            update = body
        case "memory.update.chunk":
            guard let chunk = event["chunk"] else { throw MemoryError("chunk") }
            do {
                guard let body = try assemble(chunk) else { return [] }
                update = body
            } catch { parts = nil; throw error }
        case "memory.history.request":
            if archive.revision == 0 && archive.items.isEmpty {
                guard firstRequest == nil else { throw MemoryError("request") }
                firstRequest = event
                return []
            }
            return try page(event)
        case "memory.attachment.request":
            return [Self.message(["type":.string("memory.attachment.unavailable"),
                "attachment_id":.string(try Self.identifier(event["attachment_id"])),
                "transfer_id":.string(try Self.identifier(event["transfer_id"]))])]
        default: return []
        }
        var frames = [try commit(update)]
        frames += try answerFirstRequest()
        return frames
    }

    private static func message(_ fields: [String:JSONValue]) -> MemoryFrame {
        var fields = fields
        fields["event_id"] = .string(UUID().uuidString)
        return MemoryFrame(data:JSONValue.object(fields).encoded(),binary:false)
    }

    private static func identifier(_ value: JSONValue?) throws -> String {
        guard let text = value?.text, !text.isEmpty, text.utf8.count <= 256 else { throw MemoryError("identifier") }
        return text
    }

    private static func list(_ value: JSONValue?) throws -> [JSONValue] {
        switch value {
        case nil, .null: return []
        case .array(let list): return list
        default: throw MemoryError("list")
        }
    }

    private func commit(_ update: JSONValue) throws -> MemoryFrame {
        let id = try Self.identifier(update["update_id"])
        let raw = update.encoded()
        guard raw.count <= Self.maxUpdate else { throw MemoryError("size") }
        let digest = SHA256.hash(data:raw).map { String(format:"%02x",$0) }.joined()
        let revision: Int
        if let known = archive.recent.first(where:{ $0.id == id }) {
            guard known.digest == digest else { throw MemoryError("duplicate") }
            revision = known.revision
        } else {
            var next = archive
            try apply(update,to:&next)
            startedTasks += next.tasks.keys.filter { archive.tasks[$0] == nil }.count
            next.recent.append(Commit(id:id,digest:digest,revision:next.revision))
            if next.recent.count > 128 { next.recent.removeFirst() }
            archive = next
            unsaved = true
            // Les demandes et les tâches sont écrites aussitôt, les raisonnements
            // toutes les cinq secondes et à la fin de la session.
            let items = try Self.list(update["upsert_items"])
            let minor = try Self.list(update["upsert_tasks"]).isEmpty && Self.list(update["upsert_files"]).isEmpty
                && !items.isEmpty && items.allSatisfy(Self.isReasoning)
            if !minor || now-lastWrite >= 5 { save() }
            revision = next.revision
            updates += 1
        }
        return Self.message(["type":.string("memory.updated"),"update_id":.string(id),
                             "outcome":.string("committed"),"revision":.int(revision)])
    }

    private func apply(_ update: JSONValue, to next: inout Archive) throws {
        guard case .object(let fields) = update, fields["base_revision"]?.integer == next.revision else { throw MemoryError("revision") }
        for key in fields.keys where key.hasPrefix("delete_") || key.hasPrefix("upsert_") {
            guard Self.mutations.contains(key) else { throw MemoryError("mutation") }
        }
        let saved = now
        for id in try Self.list(fields["delete_task_ids"]) {
            guard let id = id.integer else { throw MemoryError("identifier") }
            next.tasks[id] = nil
        }
        for task in try Self.list(fields["upsert_tasks"]) {
            guard let id = task["id"]?.integer, id < Int.max else { throw MemoryError("identifier") }
            next.tasks[id] = Record(saved:saved,body:task)
            next.nextTask = max(next.nextTask,id+1)
        }
        if let id = fields["next_task_id"], id != .null {
            guard let id = id.integer else { throw MemoryError("identifier") }
            next.nextTask = max(next.nextTask,id)
        }
        for id in try Self.list(fields["delete_file_ids"]) { next.files[try Self.identifier(id)] = nil }
        for entry in try Self.list(fields["upsert_files"]) {
            next.files[try Self.identifier(entry["id"])] = Record(saved:saved,body:entry)
        }
        for id in try Self.list(fields["delete_item_ids"]) { next.items[try Self.identifier(id)] = nil }
        for entry in try Self.list(fields["upsert_items"]) {
            next.items[try Self.identifier(entry["id"])] = Record(saved:saved,body:entry)
        }
        if next.items.count > Self.maxItems { Self.trim(&next.items,to:Self.maxItems*9/10) }
        next.revision += 1
    }

    private func assemble(_ chunk: JSONValue) throws -> JSONValue? {
        let id = try Self.identifier(chunk["update_id"])
        guard let index = chunk["index"]?.integer, let count = chunk["count"]?.integer,
              (1...1024).contains(count), index < count else { throw MemoryError("chunk") }
        if index == 0 {
            guard parts == nil else { throw MemoryError("chunk") }
            parts = Parts(id:id,count:count)
        }
        guard var current = parts, current.id == id, current.next == index, current.count == count,
              let text = chunk["data"]?.text, text.utf8.count <= 65_536, let bytes = Data(base64Encoded:text),
              current.data.count + bytes.count <= Self.maxUpdate else { throw MemoryError("chunk") }
        current.data += bytes
        current.next += 1
        guard current.next == count else { parts = current; return nil }
        parts = nil
        let value = try JSONValue(parsing:current.data)
        let update = value["update"] ?? value
        guard update["update_id"]?.text == id else { throw MemoryError("chunk") }
        return update
    }

    private var now: Double {
        let elapsed = clock.duration(to:.now)
        return openedAt + Double(elapsed.components.seconds)
    }

    private static func expired(_ item: JSONValue, at date: Double) -> Bool {
        item["expires_at"]?.double.map { $0 <= date } ?? false
    }

    private static func newestFirst(_ items: [String:Record]) -> [JSONValue] {
        items.map { (id:$0.key,date:$0.value.body["created"]?.double ?? 0,body:$0.value.body) }
            .sorted { $0.date != $1.date ? $0.date > $1.date : JSONValue.precedes($0.id,$1.id) }
            .map(\.body)
    }

    private func page(_ request: JSONValue) throws -> [MemoryFrame] {
        guard let revision = request["origin_revision"]?.integer, let index = request["page_index"]?.integer,
              index <= Self.maxItems/Self.pageSize else { throw MemoryError("request") }
        // Les pages suivantes gardent la même vue, même si la mémoire change.
        if pinned == nil || index == 0 {
            if origin.revision == revision && revision > 0 { pinned = origin }
            else if revision == archive.revision || (revision == 0 && origin.revision == 0) { pinned = archive }
            else { throw MemoryError("revision") }
        }
        guard let view = pinned, view.revision == revision || (revision == 0 && origin.revision == 0) else { throw MemoryError("revision") }
        let date = now
        let items = Self.newestFirst(view.items.filter { !Self.expired($0.value.body,at:date) })
        let body = JSONValue.array(Array(items.dropFirst(index*Self.pageSize).prefix(Self.pageSize))).encoded()
        pages += 1
        switch request["stream"] {
        case .string("gzip-binary-v1"):
            let packed = try Self.gzip(body)
            let count = (packed.count + Self.chunkSize-1)/Self.chunkSize
            return (0..<count).map { i in
                var frame = Data()
                withUnsafeBytes(of:UInt64(revision).bigEndian) { frame.append(contentsOf:$0) }
                withUnsafeBytes(of:UInt64(index).bigEndian) { frame.append(contentsOf:$0) }
                withUnsafeBytes(of:UInt32(i).bigEndian) { frame.append(contentsOf:$0) }
                withUnsafeBytes(of:UInt32(count).bigEndian) { frame.append(contentsOf:$0) }
                frame += packed.dropFirst(i*Self.chunkSize).prefix(Self.chunkSize)
                return MemoryFrame(data:frame,binary:true)
            }
        case nil, .null, .string("json"):
            let count = (body.count + Self.chunkSize-1)/Self.chunkSize
            return (0..<count).map { i in
                Self.message(["type":.string("memory.history.page"),"origin_revision":.int(revision),
                    "page_index":.int(index),"chunk_index":.int(i),"chunk_count":.int(count),
                    "data":.string(body.dropFirst(i*Self.chunkSize).prefix(Self.chunkSize).base64EncodedString())])
            }
        default: throw MemoryError("stream")
        }
    }

    private static func gzip(_ data: Data) throws -> Data {
        var stream = z_stream()
        guard deflateInit2_(&stream,Z_BEST_SPEED,Z_DEFLATED,MAX_WBITS+16,8,Z_DEFAULT_STRATEGY,
                            ZLIB_VERSION,Int32(MemoryLayout<z_stream>.size)) == Z_OK else { throw MemoryError("gzip") }
        defer { deflateEnd(&stream) }
        var input = Array(data)
        var output = [UInt8](repeating:0,count:Int(deflateBound(&stream,uLong(input.count))) + 64)
        let capacity = output.count
        let status = input.withUnsafeMutableBufferPointer { source in
            output.withUnsafeMutableBufferPointer { target in
                stream.next_in = source.baseAddress
                stream.avail_in = uInt(source.count)
                stream.next_out = target.baseAddress
                stream.avail_out = uInt(capacity)
                return deflate(&stream,Z_FINISH)
            }
        }
        guard status == Z_STREAM_END else { throw MemoryError("gzip") }
        return Data(output.prefix(capacity-Int(stream.avail_out)))
    }

    // MARK: Fichier

    private static func encode(_ archive: Archive) -> Data {
        func record(_ value: Record) -> JSONValue {
            .object(["saved":.number(String(value.saved)),"body":value.body])
        }
        let commits = archive.recent.map { JSONValue.object(["id":.string($0.id),"digest":.string($0.digest),"revision":.int($0.revision)]) }
        return JSONValue.object(["version":.int(1),"number":.int(archive.number),"revision":.int(archive.revision),
            "next_task_id":.int(archive.nextTask),"recent":.array(commits),
            "tasks":.array(archive.tasks.values.map(record)),"files":.array(archive.files.values.map(record)),
            "items":.array(archive.items.values.map(record))]).encoded()
    }

    private static func decode(_ data: Data) throws -> Archive {
        guard data.count <= maxArchive else { throw MemoryError("size") }
        let root = try JSONValue(parsing:data)
        guard root["version"]?.integer == 1, let number = root["number"]?.integer,
              let revision = root["revision"]?.integer, let nextTask = root["next_task_id"]?.integer, nextTask > 0
        else { throw MemoryError("archive") }
        func records(_ key: String) throws -> [Record] {
            try list(root[key]).map {
                guard let saved = $0["saved"]?.double, let body = $0["body"] else { throw MemoryError("archive") }
                return Record(saved:saved,body:body)
            }
        }
        var archive = Archive(number:number,revision:revision,nextTask:nextTask)
        for task in try records("tasks") {
            guard let id = task.body["id"]?.integer else { throw MemoryError("archive") }
            archive.tasks[id] = task
        }
        for entry in try records("files") { archive.files[try identifier(entry.body["id"])] = entry }
        for entry in try records("items") { archive.items[try identifier(entry.body["id"])] = entry }
        archive.recent = try list(root["recent"]).map {
            guard let digest = $0["digest"]?.text, let revision = $0["revision"]?.integer else { throw MemoryError("archive") }
            return Commit(id:try identifier($0["id"]),digest:digest,revision:revision)
        }
        guard archive.items.count <= maxItems, (archive.recent.last?.revision ?? 0) == revision else { throw MemoryError("archive") }
        return archive
    }

    private func write(_ data: Data) throws {
        var directory = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
        #if os(iOS)
        // Le fichier reste chiffré quand l'iPhone est verrouillé.
        try data.write(to:file,options:[.atomic,.completeFileProtectionUnlessOpen])
        #else
        try data.write(to:file,options:.atomic)
        #endif
    }

    static func erase(directory: URL = SkydiveMemory.defaultDirectory, key: String) throws {
        let file = try location(directory,key)
        try disk.withLock {
            for target in [file,file.appendingPathExtension("illisible")] where FileManager.default.fileExists(atPath:target.path) {
                try FileManager.default.removeItem(at:target)
            }
        }
    }

    static func exists(directory: URL = SkydiveMemory.defaultDirectory, key: String) -> Bool {
        guard let file = try? location(directory,key) else { return false }
        return [file,file.appendingPathExtension("illisible")].contains { FileManager.default.fileExists(atPath:$0.path) }
    }

    /// Au lancement, retire ce qui a plus de 30 jours, même si la mémoire est désactivée
    /// ou si le compte n'est plus utilisé. Une session attend la fin de ce nettoyage.
    static let launchCleanup = Task.detached(priority:.utility) { await cleanUp() }

    static func cleanUp(directory: URL = SkydiveMemory.defaultDirectory, now: Date = Date()) async {
        let limit = now.addingTimeInterval(-Double(days)*86_400)
        let files = (try? FileManager.default.contentsOfDirectory(at:directory,includingPropertiesForKeys:[.contentModificationDateKey])) ?? []
        for file in files {
            let written = (try? file.resourceValues(forKeys:[.contentModificationDateKey]))?.contentModificationDate
            if let written, written < limit { try? FileManager.default.removeItem(at:file); continue }
            guard file.pathExtension == "json",
                  let memory = try? SkydiveMemory(directory:directory,key:file.deletingPathExtension().lastPathComponent,now:now) else { continue }
            await memory.closeAfterCleanup()
        }
    }

    /// Nombre d'éléments enregistrés, pour l'écran des réglages.
    static func savedItems(directory: URL = SkydiveMemory.defaultDirectory, key: String) -> Int {
        guard let file = try? location(directory,key), let data = try? Data(contentsOf:file),
              let archive = try? decode(data) else { return 0 }
        return archive.items.count + archive.tasks.count
    }
}

import SwiftUI
import Photos
import Vision
import CoreML
import PhotosUI
import SQLite3
import Combine
import CoreImage
import BackgroundTasks
import AVFoundation
import ImageIO

enum Kind: Int, CaseIterable {
    case video = 1, photo = 2, screenshot = 4, gif = 8
    var title: String {
        switch self {
        case .video: return "Видео"
        case .photo: return "Фото"
        case .screenshot: return "Скриншоты"
        case .gif: return "GIF"
        }
    }
    var symbol: String {
        switch self {
        case .video: return "video.fill"
        case .photo: return "photo.fill"
        case .screenshot: return "viewfinder"
        case .gif: return "square.stack.3d.up.fill"
        }
    }
}

@main
struct RazSwipe: App {
    init() { _ = ScannerStore.shared }
    var body: some Scene { WindowGroup { Home() } }
}

struct Deck: Identifiable {
    let id = UUID()
    var title: String
    let photos: [PHAsset]
    var random = false
    var kind: Kind? = nil
    var done = 0
    var cover: PHAsset? = nil
    var key = ""
    var total: Int { done + photos.count }
    var finished: Bool { total > 0 && photos.isEmpty }
}

struct History {
    let seen: Set<String>
    var missing: [String: Int] = [:]
    static let key = "removedGroups04"
    static var removed: [String: [String]] {
        get { UserDefaults.standard.dictionary(forKey: key) as? [String: [String]] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }
    init(_ live: [PHAsset]) {
        seen = Set(UserDefaults.standard.stringArray(forKey: "seen") ?? [])
        let current = Set(live.map(\.localIdentifier))
        for (id, keys) in Self.removed where seen.contains(id) && !current.contains(id) {
            for key in Set(keys) { missing[key, default: 0] += 1 }
        }
    }
    func make(_ key: String, _ title: String, _ items: [PHAsset], kind: Kind? = nil) -> Deck {
        let left = items.filter { !seen.contains($0.localIdentifier) }
        return Deck(title: title, photos: left, random: key == "all", kind: kind,
                    done: items.count - left.count + (missing[key] ?? 0), cover: left.first ?? items.first, key: key)
    }
    static func month(_ asset: PHAsset) -> String {
        guard let date = asset.creationDate else { return "m000000" }
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month], from: date)
        return String(format: "m%04d%02d", parts.year ?? 0, parts.month ?? 0)
    }
    func months(_ live: [PHAsset]) -> [Deck] {
        let groups = Dictionary(grouping: live, by: Self.month)
        let names = ["Январь","Февраль","Март","Апрель","Май","Июнь","Июль","Август","Сентябрь","Октябрь","Ноябрь","Декабрь"]
        return Set(groups.keys).union(missing.keys.filter { $0.hasPrefix("m") }).sorted(by: >).map { key in
            let month = Int(key.suffix(2)) ?? 0
            let year = key.dropFirst().dropLast(2)
            let title = (1...12).contains(month) ? "\(names[month-1]) \(year)" : "Без даты"
            return make(key, title, groups[key] ?? [])
        }
    }
}

struct Meter {
    let done: Int
    let total: Int
    var ratio: Double { total > 0 ? min(1, Double(done) / Double(total)) : 0 }
    var percent: Int { total > 0 ? min(100, done * 100 / total) : 0 }
}

struct Ring: View {
    let value: Meter
    let size: CGFloat
    var body: some View {
        ZStack {
            Circle().fill(.black.opacity(0.52))
            Circle().stroke(.white.opacity(0.23), lineWidth: size * 0.075)
            Circle().trim(from: 0, to: value.ratio)
                .stroke(.mint, style: StrokeStyle(lineWidth: size * 0.075, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text("\(value.percent)%").font(.system(size: size * 0.257, weight: .bold, design: .rounded))
                .monospacedDigit().foregroundStyle(.white)
        }.frame(width: size, height: size)
        .accessibilityElement(children: .ignore).accessibilityLabel("Разобрано \(value.percent)%")
    }
}

func cpuIfNeeded(_ request: VNRequest,_ bg: Bool) {
    guard bg else { return }
    if #available(iOS 17.0, *), let stages = try? request.supportedComputeStageDevices {
        for (stage,devices) in stages {
            if let cpu = devices.first(where: { if case .cpu = $0 { return true }; return false }) {
                request.setComputeDevice(cpu,for:stage)
            }
        }
    } else { request.usesCPUOnly = true }
}

private let softwareContext = CIContext(options:[.useSoftwareRenderer:true,.cacheIntermediates:false])
enum Subject: Int, CaseIterable {
    case person = 1, group = 2, cat = 4, dog = 8
    var key: String { "s\(rawValue)" }
    var title: String {
        switch self {
        case .person: return "Один человек"
        case .group: return "Несколько людей"
        case .cat: return "Кошки"
        case .dog: return "Собаки"
        }
    }
    static func classify(_ asset: PHAsset, background: Bool, position:Int, visionFailed: inout Bool) -> Finding? {
        let opts = PHImageRequestOptions()
        opts.isSynchronous = true
        opts.isNetworkAccessAllowed = false
        opts.resizeMode = .fast
        opts.deliveryMode = .highQualityFormat
        var image: UIImage?
        PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 448, height: 448),
            contentMode: .aspectFit, options: opts) { value, _ in image = value }
        guard let image, let cg = image.cgImage else { trace("thumbnail unavailable item=\(position) bg=\(background)"); return nil }
        let orientation: CGImagePropertyOrientation
        switch image.imageOrientation {
        case .down: orientation = .down
        case .left: orientation = .left
        case .right: orientation = .right
        case .upMirrored: orientation = .upMirrored
        case .downMirrored: orientation = .downMirrored
        case .leftMirrored: orientation = .leftMirrored
        case .rightMirrored: orientation = .rightMirrored
        default: orientation = .up
        }
        let faces = VNDetectFaceRectanglesRequest()
        let pets = VNRecognizeAnimalsRequest()
        let tags = VNClassifyImageRequest()
        for request in [tags, pets, faces] as [VNRequest] { cpuIfNeeded(request,background) }
        let options: [VNImageOption:Any] = background ? [.ciContext:softwareContext] : [:]
        let handler = VNImageRequestHandler(cgImage:cg,orientation:orientation,options:options)
        let started = Date()
        do {
            if background {
                for (stage,request) in zip(["faces","pets","tags"],[faces,pets,tags] as [VNRequest]) {
                    do { try handler.perform([request]) }
                    catch {
                        failure("vision stage=\(stage) item=\(position) cpu=true ms=\(Int(Date().timeIntervalSince(started)*1000))",error)
                        visionFailed = true
                        return nil
                    }
                }
            } else { try handler.perform([faces,pets,tags]) }
        } catch { failure("vision combined item=\(position) cpu=false",error); visionFailed = true; return nil }
        let count = faces.results?.count ?? 0
        var mask = count > 1 ? Subject.group.rawValue : (count == 1 ? Subject.person.rawValue : 0)
        for observation in pets.results ?? [] {
            guard let label = observation.labels.first, label.confidence >= 0.55 else { continue }
            if label.identifier.lowercased() == "cat" { mask |= Subject.cat.rawValue }
            if label.identifier.lowercased() == "dog" { mask |= Subject.dog.rawValue }
        }
        let labels = (tags.results ?? []).prefix(18).filter { $0.confidence > 0.12 }.map(\.identifier)
        var words = Vocabulary.keywords(labels, mask)
        if labels.isEmpty || labels.contains(where: { ["text","document","paper","receipt"].contains($0) }) || asset.mediaSubtypes.contains(.photoScreenshot) {
            let text = VNRecognizeTextRequest()
            text.recognitionLevel = .accurate
            text.recognitionLanguages = ["ru-RU","en-US"]
            text.usesLanguageCorrection = false
            cpuIfNeeded(text,background)
            do { try handler.perform([text]) } catch { failure("ocr item=\(position) bg=\(background)",error) }
            let lines = (text.results ?? []).prefix(14).compactMap { $0.topCandidates(1).first?.string }
            words += " " + Vocabulary.normalize(String(lines.joined(separator:" ").prefix(480)))
        }
        let ids = count == 0 ? "" : FaceBank.shared.identify(faces.results ?? [],cg,orientation,background)
        return Finding(faces:ids,mask: mask, words: words, modified: asset.modificationDate?.timeIntervalSince1970 ?? 0)
    }
}


struct Finding: Codable {
    var faces: String? = nil
    let mask: Int
    let words: String
    let modified: Double
}


final class FaceBank {
    static let shared = FaceBank()
    private let lock = NSLock()
    private let root: URL
    private var prototypes = [(String,[Float])]()
    private init() {
        root = FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("similar07")
        try? FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        let urls = (try? FileManager.default.contentsOfDirectory(at:root,includingPropertiesForKeys:nil)) ?? []
        for url in urls.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }).suffix(400) {
            if let data = try? Data(contentsOf:url), data.count == 256 * MemoryLayout<Float>.size {
                prototypes.append((url.lastPathComponent,data.withUnsafeBytes { Array($0.bindMemory(to:Float.self)) }))
            }
        }
    }
    func match(_ feature: VNFeaturePrintObservation, excluding: Set<String>) -> String? {
        guard feature.elementType == .float, feature.elementCount >= 256 else { return nil }
        var vector = feature.data.withUnsafeBytes { Array($0.bindMemory(to:Float.self).prefix(256)) }
        let norm = sqrt(vector.reduce(Float(0)) { $0 + $1*$1 })
        guard norm > 0 else { return nil }
        for i in vector.indices { vector[i] /= norm }
        lock.lock()
        defer { lock.unlock() }
        var best: Float = 0.84
        var target: String?
        for (key,ref) in prototypes where !excluding.contains(key) {
            var dot: Float = 0
            for i in 0..<256 { dot += ref[i]*vector[i] }
            if dot > best { best = dot; target = key }
        }
        if let target { return target }
        let key = "f"+String(Int(Date().timeIntervalSince1970*1000))+"-"+UUID().uuidString
        let data = vector.withUnsafeBytes { Data($0) }
        try? data.write(to:root.appendingPathComponent(key),options:.atomic)
        prototypes.append((key,vector))
        if prototypes.count > 400 { prototypes.removeFirst() }
        return key
    }
    func identify(_ faces: [VNFaceObservation], _ cg: CGImage, _ orientation: CGImagePropertyOrientation, _ bg: Bool) -> String {
        var ids = Set<String>()
        for face in faces.prefix(8) where face.confidence >= 0.65 {
            let box = face.boundingBox
            if min(box.width,box.height) < 0.075 { continue }
            let req = VNGenerateImageFeaturePrintRequest()
            cpuIfNeeded(req,bg)
            req.regionOfInterest = box.insetBy(dx:-box.width*0.08,dy:-box.height*0.08).intersection(CGRect(x:0,y:0,width:1,height:1))
            req.imageCropAndScaleOption = .centerCrop
            do {
                try VNImageRequestHandler(cgImage:cg,orientation:orientation,options:bg ? [.ciContext:softwareContext] : [:]).perform([req])
                if let feature = req.results?.first as? VNFeaturePrintObservation, let key = match(feature,excluding:ids) { ids.insert(key) }
            } catch { failure("face print",error) }
        }
        return ids.sorted().joined(separator:",")
    }
}

struct FaceRules: Codable, Equatable {
    var titles = [String:String]()
    var merged = [String:String]()
    var removed = Set<String>()
    func root(_ key:String) -> String {
        var current = key
        var visited = Set<String>()
        while let target = merged[current], visited.insert(current).inserted { current = target }
        return current
    }
    func keys(_ finding: Finding?) -> Set<String> {
        Set((finding?.faces ?? "").split(separator:",").map { root(String($0)) }).subtracting(removed)
    }
    func title(_ key:String) -> String { titles[key] ?? "Человек " + String(key.suffix(4)) }
}

struct FaceEditor: View {
    @ObservedObject var prefs: Preferences
    let groups: [Deck]
    @State private var selected = Set<String>()
    @State private var editing: Deck?
    @State private var name = ""
    @State private var confirm = false
    var body: some View {
        List {
            Text("Нажмите карандаш, чтобы дать имя. Выберите несколько групп и объедините их, если это один человек. Удаление группы не удаляет снимки.").font(.footnote)
            ForEach(groups,id:\.key) { group in
                HStack {
                    Button {
                        if !selected.insert(group.key).inserted { selected.remove(group.key) }
                    } label: {
                        HStack {
                            Image(systemName:selected.contains(group.key) ? "checkmark.circle.fill":"circle")
                            if let photo = group.cover { Cover(photo:photo).frame(width:52,height:52).clipShape(Circle()) }
                            Text(group.title).foregroundStyle(.primary)
                            Spacer()
                            Text("\(group.total)").foregroundStyle(.secondary)
                        }
                    }.buttonStyle(.borderless)
                    Button { name = prefs.faces.titles[group.key] ?? ""; editing = group } label: {
                        Image(systemName:"pencil").frame(width:36,height:44)
                    }.buttonStyle(.borderless)
                }
            }
            if groups.isEmpty { Text("Для поиска лиц раскройте «Люди и животные» на главном экране.") }
            if !prefs.names.isEmpty {
                Section("Старые привязки к альбомам") {
                    ForEach(prefs.names.keys.sorted(),id:\.self) { key in
                        HStack {
                            Text(prefs.names[key] ?? "")
                            Spacer()
                            Button("Отвязать") { prefs.names.removeValue(forKey:key) }
                        }
                    }
                }
            }
            if !prefs.faces.removed.isEmpty { Button("Вернуть удалённые группы") { prefs.faces.removed = [] } }
        }.navigationTitle("Люди").navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge:.bottom) {
            HStack {
                Button("Объединить") {
                    let chosen = groups.filter { selected.contains($0.key) }
                    guard let main = chosen.first(where:{ prefs.faces.titles[$0.key] != nil }) ?? chosen.first else { return }
                    var rules = prefs.faces
                    for g in chosen where g.key != main.key { rules.merged[g.key] = main.key }
                    prefs.faces = rules
                    selected = []
                }.disabled(selected.count < 2)
                Spacer()
                Button("Удалить группы",role:.destructive) { confirm = true }.disabled(selected.isEmpty)
            }.padding().background(.bar)
        }
        .alert("Имя человека",isPresented:Binding(get:{ editing != nil },set:{ if !$0 { editing = nil } }),presenting:editing) { group in
            TextField("Например, Арсений",text:$name)
            Button("Сохранить") {
                let text = name.trimmingCharacters(in:.whitespacesAndNewlines)
                prefs.faces.titles[group.key] = text.isEmpty ? nil : text
            }
            Button("Отмена",role:.cancel) {}
        }
        .confirmationDialog("Убрать выбранные группы из RazSwipe?",isPresented:$confirm) {
            Button("Убрать, сохранив фото",role:.destructive) { prefs.faces.removed.formUnion(selected); selected = [] }
        }
    }
}

enum Vocabulary {
    static let dictionary: [(String,String)] = [
        ("car automobile vehicle truck sedan taxi suv van motor_vehicle sports_car bus", "машина машины машин автомобиль автомобили авто транспорт грузовик автобус такси"),
        ("city cityscape urban downtown skyline skyscraper street building architecture town", "город города городской улица здания архитектура небоскреб"),
        ("ocean sea beach coastline seaside shore", "море океан пляж берег"),
        ("water lake river waterfall", "река озеро вода водопад"),
        ("landscape nature forest tree mountain park outdoors grass", "природа лес деревья горы парк пейзаж"),
        ("flower plant blossom", "цветы растения цветок"),
        ("food dish meal fruit pizza cake dessert restaurant", "еда продукты блюда ресторан"),
        ("sky cloud sunset sunrise", "небо облака закат рассвет"),
        ("snow winter ice", "снег зима лед"),
        ("bicycle bike motorcycle", "велосипед мотоцикл"),
        ("bird", "птица птицы"),
        ("document text paper receipt book", "документы документ текст чеки книги"),
        ("computer laptop phone electronics", "компьютер ноутбук телефон техника"),
        ("train railway", "поезд поезда"),
        ("airplane aircraft airport", "самолет самолеты аэропорт"),
        ("person people human portrait selfie", "человек люди портрет селфи"),
        ("cat kitten", "кошки кошка кот коты котенок животные"),
        ("dog puppy", "собаки собака пес щенок животные")
    ]
    static func normalize(_ s: String) -> String {
        s.lowercased().replacingOccurrences(of: "ё", with: "е")
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: " ")
    }
    static func keywords(_ tags: [String], _ bits: Int) -> String {
        var words = normalize(tags.joined(separator: " "))
        if bits & 3 != 0 { words += " people лицо лица" }
        if bits & 4 != 0 { words += " cat" }
        if bits & 8 != 0 { words += " dog" }
        let tokens = Set(words.split(separator: " "))
        for (en,ru) in dictionary where en.split(separator: " ").contains(where: { tokens.contains($0) }) {
            words += " " + ru
        }
        return words
    }
}


final class ScanDB {
    private var db: OpaquePointer?
    private let lock = NSLock()
    static let shared = ScanDB()
    private init() {
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        guard sqlite3_open(root.appendingPathComponent("media06.sqlite").path, &db) == SQLITE_OK else { return }
        sqlite3_exec(db, "PRAGMA journal_mode=WAL; CREATE TABLE IF NOT EXISTS media(id TEXT PRIMARY KEY,mask INTEGER,words TEXT,stamp REAL)", nil,nil,nil)
        sqlite3_exec(db,"ALTER TABLE media ADD COLUMN faces TEXT",nil,nil,nil)
    }
    func read() -> [String:Finding] {
        lock.lock()
        defer { lock.unlock() }
        var result = [String:Finding]()
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db,"SELECT id,mask,words,stamp,faces FROM media",-1,&stmt,nil) == SQLITE_OK else { return result }
        defer { sqlite3_finalize(stmt) }
        while sqlite3_step(stmt) == SQLITE_ROW {
            let id = String(cString:sqlite3_column_text(stmt,0))
            result[id] = Finding(faces:sqlite3_column_text(stmt,4).map { String(cString:$0) },mask:Int(sqlite3_column_int(stmt,1)),words:String(cString:sqlite3_column_text(stmt,2)),modified:sqlite3_column_double(stmt,3))
        }
        return result
    }
    @discardableResult func save(_ items: [String:Finding]) -> Bool {
        guard !items.isEmpty else { return true }
        lock.lock()
        defer { lock.unlock() }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db,"INSERT OR REPLACE INTO media(id,mask,words,stamp,faces) VALUES(?,?,?,?,?)",-1,&stmt,nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_exec(db,"BEGIN IMMEDIATE",nil,nil,nil) == SQLITE_OK else { return false }
        let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (id,f) in items {
            sqlite3_reset(stmt)
            sqlite3_bind_text(stmt,1,id,-1,copy)
            sqlite3_bind_int(stmt,2,Int32(f.mask))
            sqlite3_bind_text(stmt,3,f.words,-1,copy)
            sqlite3_bind_double(stmt,4,f.modified)
            if let faces = f.faces { sqlite3_bind_text(stmt,5,faces,-1,copy) } else { sqlite3_bind_null(stmt,5) }
            if sqlite3_step(stmt) != SQLITE_DONE { sqlite3_exec(db,"ROLLBACK",nil,nil,nil); return false }
        }
        if sqlite3_exec(db,"COMMIT",nil,nil,nil) == SQLITE_OK { return true }
        sqlite3_exec(db,"ROLLBACK",nil,nil,nil)
        return false
    }
}

final class IncrementalSearch {
    let queue = DispatchQueue(label:"RazSwipe.results",qos:.userInitiated)
    var faceHits = [String:IndexSet]()
    var faceKeys = [String:Set<String>]()
    var rules = FaceRules()
    var hits = [String:IndexSet]()
    var subjects = [Int:IndexSet]()
    var positions = [String:Int]()
    var terms = [(String,[String])]()
    var albums = [String:String]()
    var base = [String:String]()
    func reset(_ source: [PHAsset], _ catalog: LibraryIndex, _ names: [String:String], _ queries: [String]) {
        hits.removeAll()
        faceKeys.removeAll(); faceHits.removeAll()
        subjects.removeAll()
        positions.removeAll()
        base.removeAll()
        terms = queries.map { ($0,Vocabulary.normalize($0).split(separator:" ").map(String.init)) }
        albums = Dictionary(uniqueKeysWithValues:catalog.albums.map { album in
            (album.localIdentifier,Vocabulary.normalize((album.localizedTitle ?? "")+" "+(names["a"+album.localIdentifier] ?? "")))
        })
        for (i,item) in source.enumerated() {
            let id = item.localIdentifier
            positions[id] = i
            var words = item.isFavorite ? " избранное " : " "
            words += catalog.types[id]?.title.lowercased() ?? ""
            for album in catalog.membership[id] ?? [] { words += " " + (albums[album] ?? "") }
            base[id] = words
        }
    }
    func update(_ id: String, _ entry: Finding?) {
        guard let i = positions[id] else { return }
        for subject in Subject.allCases {
            if (entry?.mask ?? 0) & subject.rawValue != 0 { subjects[subject.rawValue,default:IndexSet()].insert(i) }
            else { subjects[subject.rawValue]?.remove(i) }
        }
        let keys = rules.keys(entry)
        for old in faceKeys[id] ?? [] { faceHits[old]?.remove(i) }
        var words = (entry?.words ?? "") + (base[id] ?? "")
        if !keys.isEmpty { faceKeys[id] = keys }
        for key in keys {
            faceHits[key,default:IndexSet()].insert(i)
            if let name = rules.titles[key] { words += " " + Vocabulary.normalize(name) }
        }
        for (term,parts) in terms {
            if !parts.isEmpty && parts.allSatisfy({ words.contains($0) }) { hits[term,default:IndexSet()].insert(i) }
            else { hits[term]?.remove(i) }
        }
    }
}

@MainActor final class ScannerStore: ObservableObject {
    static let shared = ScannerStore()
    private(set) var entries = [String: Finding]()
    let updates = PassthroughSubject<[String:Finding], Never>()
    @Published var storageError = false
    var resume = UserDefaults.standard.bool(forKey:"resume06") {
        didSet { UserDefaults.standard.set(resume,forKey:"resume06") }
    }
    @Published var running = false
    @Published var count = 0
    @Published var total = 0
    @Published var missed = 0
    @Published var paused = false
    private var worker: Task<Void,Never>?
    private var ticket: UIBackgroundTaskIdentifier = .invalid
    private var continuous: BGTask?
    private var registered = false
    private var identifier = "com.ramslolx.razswipe.scan"
    @Published var systemTask = false
    var registrationOK: Bool { registered }
    private var generation = UUID()
    private static let file = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("vision05.json")
    private init() {
        entries = ScanDB.shared.read()
        if entries.isEmpty, let data = try? Data(contentsOf: Self.file),
           let saved = try? JSONDecoder().decode([String: Finding].self, from: data) {
            entries = saved
            ScanDB.shared.save(saved)
        }
        if #available(iOS 26.0, *) {
            let installed = (Bundle.main.bundleIdentifier ?? "com.ramslolx.razswipe") + ".scan"
            let candidates = installed == identifier ? [identifier] : [installed, identifier]
            for candidate in candidates {
                identifier = candidate
                registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: candidate, using: .main) { task in
                Task { @MainActor in
                    guard self.running, let job = task as? BGContinuedProcessingTask else {
                        task.setTaskCompleted(success: false)
                        return
                    }
                    self.systemTask = true
                    self.continuous = job
                    job.progress.totalUnitCount = Int64(max(1,self.total))
                    job.progress.completedUnitCount = Int64(self.count)
                    trace("background granted")
                    job.expirationHandler = { Task { @MainActor in trace("system expiration or cancellation"); if self.continuous === job { self.stop(automatic: true) } } }
                    self.endTicket()
                }
                }
                if registered { break }
            }
        }
    }
    func endTicket() {
        if ticket != .invalid { UIApplication.shared.endBackgroundTask(ticket); ticket = .invalid }
    }
    func background() {
        guard running, continuous == nil, ticket == .invalid else { return }
        ticket = UIApplication.shared.beginBackgroundTask(withName: "RazSwipe Vision") {
            Task { @MainActor in
                if self.continuous == nil && UIApplication.shared.applicationState != .active { self.stop(automatic: true) }
                self.endTicket()
            }
        }
    }
    func finish(_ success: Bool) {
        if #available(iOS 26.0, *), registered && continuous == nil { BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier) }
        trace("task finish success=\(success) granted=\(systemTask) count=\(count) thermal=\(ProcessInfo.processInfo.thermalState.rawValue)")
        continuous?.expirationHandler = nil
        continuous?.setTaskCompleted(success: success)
        systemTask = false
        continuous = nil
        endTicket()
        running = false
        worker = nil
    }
    func stop(automatic: Bool = false) {
        trace("scan stop automatic=\(automatic) count=\(count)/\(total)")
        resume = automatic
        generation = UUID()
        worker?.cancel()
        paused = !automatic
        finish(false)
    }
    func start(_ assets: [PHAsset]) {
        guard !running, !assets.isEmpty else { return }
        let token = UUID()
        generation = token
        paused = false
        total = assets.count
        missed = 0
        let todo = assets.filter { ((entries[$0.localIdentifier]?.mask ?? 0) & 3 != 0 && entries[$0.localIdentifier]?.faces == nil) || entries[$0.localIdentifier] == nil || entries[$0.localIdentifier]?.modified != ($0.modificationDate?.timeIntervalSince1970 ?? 0) }
        count = total - todo.count
        trace("scan start total=\(total) cached=\(count)")
        resume = !todo.isEmpty
        guard !todo.isEmpty else { return }
        running = true
        trace("background registration=\(registered) bundleMatch=\(identifier.hasPrefix(Bundle.main.bundleIdentifier ?? "?"))")
        if #available(iOS 26.0, *), registered {
            let req = BGContinuedProcessingTaskRequest(identifier: identifier, title: "RazSwipe", subtitle: "Поиск объектов")
            req.strategy = .queue
            do { try BGTaskScheduler.shared.submit(req); trace("background requested") } catch { failure("background submit",error) }
        }
        worker = Task.detached(priority: .utility) { [weak self] in
            var batch = [String:Finding]()
            var skipped = 0
            var last = Date()
            defer { ScanDB.shared.save(batch) }
            for (i,asset) in todo.enumerated() {
                if Task.isCancelled { return }
                var retry = 0
                while !Task.isCancelled {
                    let state = await MainActor.run { UIApplication.shared.applicationState.rawValue }
                    if state == UIApplication.State.inactive.rawValue && retry == 0 {
                        try? await Task.sleep(nanoseconds:500_000_000)
                    }
                    let bg = await MainActor.run { UIApplication.shared.applicationState != .active }
                    var failed = false
                    if let result = autoreleasepool(invoking: { Subject.classify(asset,background:bg,position:i,visionFailed:&failed) }) {
                        batch[asset.localIdentifier] = result
                        if retry > 0 { trace("vision recovered item=\(i) retries=\(retry)") }
                        break
                    }
                    if !failed || !bg { skipped += 1; break }
                    let ok = ScanDB.shared.save(batch)
                    await self?.publish(batch,token,todo.count-i,skipped,ok)
                    batch = [:]
                    retry += 1
                    if retry > 5 {
                        trace("background unavailable after retries; checkpoint item=\(i)")
                        await self?.suspendScan(token)
                        return
                    }
                    let delay = min(16,1 << retry)
                    trace("vision retry item=\(i) attempt=\(retry) delay=\(delay)s")
                    for _ in 0..<(delay*4) {
                        if Task.isCancelled { return }
                        if await MainActor.run(body:{ UIApplication.shared.applicationState == .active }) { break }
                        try? await Task.sleep(nanoseconds:250_000_000)
                    }
                }
                if Task.isCancelled { return }
                let final = i+1 == todo.count
                if final || batch.count >= 96 || Date().timeIntervalSince(last) > 1.2 || i == 0 {
                    let ok = ScanDB.shared.save(batch)
                    await self?.publish(batch,token,todo.count-i-1,skipped,ok)
                    batch = [:]
                    last = Date()
                }
            }
            await self?.completed(token)
        }
    }
    func suspendScan(_ token: UUID) {
        guard token == generation else { return }
        stop(automatic:true)
        if UIApplication.shared.applicationState == .active { paused = true; resume = false }
    }
    func publish(_ data: [String:Finding], _ token: UUID, _ left: Int, _ unavailable: Int, _ ok: Bool) {
        guard generation == token else { return }
        if !ok { storageError = true }
        for (id,finding) in data { entries[id] = finding }
        count = total - left - unavailable
        missed = unavailable
        trace("scan \(count)/\(total) missing=\(missed) batch=\(data.count) db=\(ok)")
        if !data.isEmpty { updates.send(data) }
        if #available(iOS 26.0, *), let job = continuous as? BGContinuedProcessingTask {
            job.progress.completedUnitCount = Int64(count)
            job.updateTitle("RazSwipe",subtitle:"Распознано \(count) из \(total)")
        }
    }
    func completed(_ token: UUID) {
        if generation == token { trace("scan complete"); resume = false; finish(true) }
    }
}


final class Diagnostics: ObservableObject {
    static let shared = Diagnostics()
    private let lock = NSLock()
    private var writer: FileHandle?
    private let clock = ISO8601DateFormatter()
    private let folder = FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("Diagnostics")
    @Published private(set) var active = false
    @Published private(set) var files = [URL]()
    @Published var warning = ""
    private init() {
        clock.formatOptions = [.withInternetDateTime,.withFractionalSeconds]
        try? FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        refresh()
    }
    private func refresh() {
        files = ((try? FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "txt" }.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }
    @MainActor func start() {
        guard !active else { return }
        warning = ""
        let name = "RazSwipe-0.8-" + clock.string(from:Date()).replacingOccurrences(of:":",with:"-") + ".txt"
        let url = folder.appendingPathComponent(name)
        do {
            try Data().write(to:url,options:.withoutOverwriting)
            let file = try FileHandle(forWritingTo:url)
            lock.lock()
            writer = file
            lock.unlock()
            active = true
            write("START RazSwipe 0.8 iOS \(UIDevice.current.systemVersion)")
            write("environment cores=\(ProcessInfo.processInfo.activeProcessorCount) thermal=\(ProcessInfo.processInfo.thermalState.rawValue) lowPower=\(ProcessInfo.processInfo.isLowPowerModeEnabled)")
            let scan = ScannerStore.shared
            write("scan registered=\(scan.registrationOK) granted=\(scan.systemTask) running=\(scan.running) count=\(scan.count)/\(scan.total) missing=\(scan.missed)")
        } catch { warning = "Не удалось создать журнал. Проверьте свободное место." }
    }
    func write(_ message:String) {
        lock.lock()
        defer { lock.unlock() }
        guard let file = writer else { return }
        do {
            try file.write(contentsOf:Data((clock.string(from:Date()) + " " + message + "\n").utf8))
        } catch {
            writer = nil
            try? file.close()
            DispatchQueue.main.async {
                self.active = false
                self.warning = "Запись прервана. Проверьте свободное место."
                self.refresh()
            }
        }
    }
    func stop() {
        write("STOP")
        lock.lock()
        let file = writer
        writer = nil
        lock.unlock()
        try? file?.synchronize()
        try? file?.close()
        active = false
        refresh()
    }
    func remove(_ url: URL) {
        guard files.contains(url) else { return }
        do { try FileManager.default.removeItem(at:url); refresh() }
        catch { warning = "Не удалось удалить журнал." }
    }
}

func trace(_ message: String) { Diagnostics.shared.write(message) }
func failure(_ operation:String, _ error: Error?) {
    let code = error.map { ($0 as NSError).domain + " " + String(($0 as NSError).code) } ?? "unknown"
    let underlying = (error as NSError?)?.userInfo[NSUnderlyingErrorKey] as? NSError
    let detail = underlying.map { " underlying=\($0.domain)/\($0.code)" } ?? ""
    trace("ERROR \(operation) \(code)\(detail)")
}

struct DiagnosticSection: View {
    @ObservedObject var journal = Diagnostics.shared
    var body: some View {
        Section {
            Toggle("Запись действий и ошибок", isOn:Binding(get:{journal.active},set:{ enabled in
                if enabled { journal.start() } else { journal.stop() }
            })).tint(.red).foregroundStyle(.red)
            if journal.active {
                Button("⏺  Остановить и сохранить журнал") { journal.stop() }.tint(.red)
            }
            if !journal.warning.isEmpty { Text(journal.warning).foregroundStyle(.red) }
            ForEach(journal.files,id:\.self) { file in
                ShareLink(item:file) {
                    Label(file.lastPathComponent,systemImage:"square.and.arrow.up").font(.caption)
                }.swipeActions { Button("Удалить",role:.destructive) { journal.remove(file) } }
            }
        } header: { Text("Диагностика").foregroundStyle(.red) }
        footer: { Text("Записываются события RazSwipe, время, счётчики и коды ошибок. Без фото, имён и текста поиска. После остановки нажмите файл и выберите «Сохранить в Файлы».") }
    }
}

final class Preferences: ObservableObject {
    @Published var faces: FaceRules = (try? JSONDecoder().decode(FaceRules.self,from:UserDefaults.standard.data(forKey:"faces07") ?? Data())) ?? FaceRules() {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(faces),forKey:"faces07") }
    }
    static let sections = ["Случайно","Ранее искали","Даты","Альбомы","Типы медиа","Люди и животные"]
    @Published var order = UserDefaults.standard.dictionary(forKey: "orders05") as? [String:[String]] ?? [:] {
        didSet { UserDefaults.standard.set(order, forKey: "orders05") }
    }
    @Published var hidden = Set(UserDefaults.standard.stringArray(forKey: "hidden05") ?? []) {
        didSet { UserDefaults.standard.set(Array(hidden),forKey: "hidden05") }
    }
    @Published var recent = UserDefaults.standard.stringArray(forKey: "recent05") ?? [] {
        didSet { UserDefaults.standard.set(recent,forKey: "recent05") }
    }
    @Published var names = UserDefaults.standard.dictionary(forKey: "names05") as? [String:String] ?? [:] {
        didSet { UserDefaults.standard.set(names,forKey: "names05") }
    }
    func sorted(_ section: String, _ keys: [String]) -> [String] {
        let all = Set(keys)
        let saved = (order[section] ?? []).filter { all.contains($0) }
        let prior = Set(saved)
        return saved + keys.filter { !prior.contains($0) }
    }
    func decks(_ section: String, _ items: [Deck]) -> [Deck] {
        let lookup = Dictionary(items.map { ($0.key,$0) }, uniquingKeysWith: { first,_ in first })
        return sorted(section,items.map(\.key)).filter { !hidden.contains($0) }.compactMap { lookup[$0] }
    }
}

struct LayoutEditor: View {
    @ObservedObject var prefs: Preferences
    let title: String
    let keys: [String]
    let labels: [String:String]
    var body: some View {
        let list = prefs.sorted(title,keys)
        Section(title) {
            ForEach(list, id: \.self) { key in
                Button {
                    if !prefs.hidden.insert(key).inserted { prefs.hidden.remove(key) }
                } label: {
                    HStack {
                        Image(systemName: prefs.hidden.contains(key) ? "eye.slash" : "eye")
                        Text(labels[key] ?? key).foregroundStyle(.primary)
                    }
                }.buttonStyle(.borderless)
            }.onMove { offsets, target in
                var changed = list
                changed.move(fromOffsets: offsets, toOffset: target)
                prefs.order[title] = changed
            }
        }
    }
}

struct PressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) var reduce
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.scaleEffect(configuration.isPressed && !reduce ? 0.96 : 1)
            .opacity(configuration.isPressed ? 0.84 : 1)
            .animation(.spring(response: 0.24, dampingFraction: 0.8), value: configuration.isPressed)
    }
}
struct LibraryIndex {
    var history = History([])
    var allMedia = Deck(title: "Случайно", photos: [])
    var types = [String: Kind]()
    var categories = [Deck]()
    var albums = [PHAssetCollection]()
    var membership = [String: Set<String>]()
    var tiles = [Deck]()
    init() {}
    init(_ photos: [PHAsset], options: PHFetchOptions) {
        history = History(photos)
        allMedia = history.make("all", "Случайно", photos)
        let available = Set(photos.map(\.localIdentifier))
        var animated = Set<String>()
        let gifs = PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: .smartAlbumAnimated, options: nil)
        for i in 0..<gifs.count {
            PHAsset.fetchAssets(in: gifs.object(at: i), options: nil).enumerateObjects { asset, _, _ in
                animated.insert(asset.localIdentifier)
            }
        }
        var groups = [Kind: [PHAsset]]()
        for asset in photos {
            let kind: Kind
            if asset.mediaType == .video { kind = .video }
            else if asset.mediaSubtypes.contains(.photoScreenshot) { kind = .screenshot }
            else if animated.contains(asset.localIdentifier) { kind = .gif }
            else { kind = .photo }
            types[asset.localIdentifier] = kind
            groups[kind, default: []].append(asset)
        }
        categories = Kind.allCases.map { history.make("k\($0.rawValue)", $0.title, groups[$0] ?? [], kind: $0) }
        let all = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil)
        for i in 0..<all.count {
            let album = all.object(at: i)
            albums.append(album)
            let result = PHAsset.fetchAssets(in: album, options: options)
            var remaining = [PHAsset]()
            for j in 0..<result.count {
                let item = result.object(at: j)
                if available.contains(item.localIdentifier) {
                    remaining.append(item)
                    membership[item.localIdentifier, default: []].insert(album.localIdentifier)
                }
            }
            let tile = history.make("a" + album.localIdentifier, album.localizedTitle ?? "Альбом", remaining)
            if tile.total > 0 { tiles.append(tile) }
        }
        let favorites = photos.filter(\.isFavorite)
        let fav = history.make("fav", "Избранное", favorites)
        if fav.total > 0 { tiles.insert(fav, at: 0) }
    }
}

final class Feed: ObservableObject {
    let stream = PassthroughSubject<Deck,Never>()
    func send(_ value: Deck) { stream.send(value) }
}
struct Home: View {
    @StateObject private var prefs = Preferences()
    @ObservedObject private var scan = ScannerStore.shared
    @Environment(\.accessibilityReduceMotion) var reduce
    @SceneStorage("input06") private var input = ""
    @SceneStorage("query06") private var query = ""
    @State private var results = [Deck]()
    @State private var clusters = [Deck]()
    @State private var people = [Deck]()
    @State private var showRecent = true
    @State private var homeTab = 0
    @FocusState private var typing: Bool
    var names: [Deck] {
        index.tiles.compactMap { tile in
            guard let name = prefs.names[tile.key] else { return nil }
            var copy = tile
            copy.title = name
            copy.key = "n" + tile.key
            return copy
        }
    }
    var animation: Animation? { reduce ? nil : .spring(response: 0.35, dampingFraction: 0.87) }
    @State private var engine = IncrementalSearch()
    @StateObject private var additions = Feed()
    func refreshResults(_ batch: [String:Finding]? = nil) {
        let terms = Array(Set(prefs.recent + (query.isEmpty ? [] : [query])))
        let source = photos
        let catalog = index
        let names = prefs.names
        let rules = prefs.faces
        if batch == nil { searchID = UUID() }
        let token = searchID
        let subjects = showSubjects
        guard !terms.isEmpty || subjects || homeTab == 1 else { results = []; return }
        let initial = batch == nil ? scan.entries : [:]
        let search = engine
        let opened = deck?.key
        search.queue.async {
            if let batch {
                for (id,finding) in batch { search.update(id,finding) }
            } else {
                search.rules = rules
                search.reset(source,catalog,names,terms)
                for asset in source { search.update(asset.localIdentifier,initial[asset.localIdentifier]) }
            }
            let found = terms.map { term in
                catalog.history.make("q"+term,term,(search.hits[term] ?? IndexSet()).map { source[$0] })
            }
            let faces = search.faceHits.compactMap { key, indices -> Deck? in
                guard !indices.isEmpty else { return nil }
                return catalog.history.make(key,rules.title(key),indices.map { source[$0] })
            }.sorted { a,b in
                if a.total != b.total { return a.total > b.total }
                return a.key < b.key
            }
            let classified = Subject.allCases.map { subject in
                catalog.history.make(subject.key,subject.title,(search.subjects[subject.rawValue] ?? IndexSet()).map { source[$0] })
            }.filter { $0.total > 0 }
            DispatchQueue.main.async {
                guard token == searchID else { return }
                trace("search results sets=\(found.count) matches=\(found.reduce(0) { $0 + $1.total })")
                results = found
                people = classified
                clusters = faces
                if let opened, opened == deck?.key, let latest = (found+classified+faces).first(where: { $0.key == opened }) {
                    additions.send(latest)
                }
            }
        }
    }
    @State private var searchID = UUID()

    func search() {
        trace("search submitted")
        typing = false
        let term = input.trimmingCharacters(in: .whitespacesAndNewlines)
        query = Vocabulary.normalize(term).isEmpty ? "" : term
        if !query.isEmpty && !scan.paused { scan.start(photos) }
        refreshResults()
    }
    func open(_ item: Deck) {
        trace("open section=\(item.key.prefix(1)) remaining=\(item.photos.count)")
        guard !item.photos.isEmpty else { return }
        if item.key.hasPrefix("q") {
            prefs.recent = [item.title] + prefs.recent.filter { Vocabulary.normalize($0) != Vocabulary.normalize(item.title) }
            input = ""
            query = ""
            showRecent = true
        }
        typing = false
        deck = item
    }
    var searchBox: some View {
        VStack(spacing: 12) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Машины, город, имя…", text: $input)
                    .focused($typing).submitLabel(.search).onSubmit { search() }
                    .onChange(of: input) { text in if text != query { query = "" } }
                if !input.isEmpty {
                    Button { input = ""; query = ""; typing = false } label: { Image(systemName: "xmark.circle.fill") }
                    Button { search() } label: { Image(systemName: "arrow.up.circle.fill").font(.title2) }
                }
            }.padding(13).background(.thinMaterial, in: RoundedRectangle(cornerRadius: 17))
            if !query.isEmpty, let item = results.first(where: { $0.title == query }) {
                if item.total > 0 {
                    Button { open(item) } label: { Tile(group: item, wide: true) }
                        .buttonStyle(PressStyle()).disabled(item.photos.isEmpty)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                } else { Text(scan.running ? "Ищу совпадения…" : "Совпадений нет").foregroundStyle(.secondary) }
            }
            if scan.systemTask { Label("Фоновая обработка активна",systemImage:"waveform") .font(.caption) }
            if scan.storageError { Text("Не удалось сохранить индекс. Проверьте свободное место.").font(.caption) }
            if scan.running || scan.paused || scan.missed > 0 {
                HStack {
                    VStack(alignment: .leading) {
                        Text(scan.running ? "Распознавание · \(scan.count) из \(scan.total)" : scan.paused ? "Поиск приостановлен" : "Нет миниатюр · \(scan.missed)").font(.caption)
                        ProgressView(value: Double(scan.count), total: Double(max(1,scan.total)))
                    }
                    Button(scan.running ? "Пауза" : "Продолжить") {
                        if scan.running { scan.stop() } else { scan.start(photos) }
                    }.font(.caption.bold())
                }
            }
        }
    }

    var body: some View {
        TabView(selection: $homeTab) {
            mainPage.tabItem { Label("Главный экран",systemImage:"house.fill") }.tag(0)
            settings.tabItem { Label("Настройки", systemImage:"gearshape.fill") }.tag(1)
        }
        .onAppear { reload() }
        .onChange(of: homeTab) { endManage(); trace("tab \($0)"); refreshResults() }
        .onChange(of: prefs.faces) { _ in refreshResults() }
        .onReceive(NotificationCenter.default.publisher(for:UIApplication.didReceiveMemoryWarningNotification)) { _ in trace("WARN memory pressure") }
        .onChange(of: phase) { value in
            trace("phase \(value) granted=\(scan.systemTask) running=\(scan.running) lowPower=\(ProcessInfo.processInfo.isLowPowerModeEnabled) thermal=\(ProcessInfo.processInfo.thermalState.rawValue)")
            if value == .inactive || value == .background { scan.background() }
            if value == .active {
                scan.endTicket()
                if PHPhotoLibrary.authorizationStatus(for: .readWrite) != status { reload() }
                else if scan.resume && !scan.running { scan.start(photos) }
            }
        }
        .onReceive(scan.updates) { batch in refreshResults(batch) }
        .onChange(of: showSubjects) { open in
            if open { scan.start(photos); refreshResults() } else { endManage() }
        }
        .onChange(of: prefs.recent) { _ in refreshResults() }
        .onChange(of: prefs.names) { _ in trace("contact link changed"); refreshResults() }
        .onChange(of:prefs.hidden) { _ in trace("layout visibility") }
        .onChange(of:prefs.order) { _ in trace("layout order") }
        .alert("Сбросить историю просмотра?", isPresented: $reset) {
            Button("Сбросить", role: .destructive) {
                trace("history reset")
                History.removed = [:]
                UserDefaults.standard.removeObject(forKey: "seen")
                reload()
            }
            Button("Отмена", role: .cancel) {}
        } message: { Text("Медиатека не изменится.") }
    }

    func editor(_ name: String, _ groups: [Deck]) -> some View {
        LayoutEditor(prefs: prefs, title: name, keys: groups.map(\.key),
            labels: Dictionary(groups.map { ($0.key,$0.title) }, uniquingKeysWith: { first,_ in first }))
    }
    var settings: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink("Настроить главный экран") {
                        List {
                            Text("Нажмите глаз, чтобы скрыть блок. Перетащите за полоски для изменения порядка. Даты всегда идут от новых к старым.").font(.footnote).foregroundStyle(.secondary)
                            LayoutEditor(prefs: prefs,title:"Разделы",keys:Preferences.sections,labels:[:])
                            editor("Типы медиа",index.categories)
                            editor("Альбомы",index.tiles)
                            editor("Люди и животные",Subject.allCases.map { Deck(title:$0.title, photos:[],key:$0.key) } + names)
                            Button("Вернуть исходный вид") { prefs.hidden = []; prefs.order = [:] }
                        }.environment(\.editMode,.constant(.active)).navigationTitle("Главный экран")
                    }
                    NavigationLink("Люди") { FaceEditor(prefs:prefs,groups:clusters).onAppear { scan.start(photos) } }
                    Button("Начать просмотр заново") { reset = true }
                }
                RemovalStats()
                DiagnosticSection()
                Section {
                    Link(destination: URL(string: "https://t.me/ramslolx")!) {
                        Label("Написать разработчику",systemImage:"paperplane.fill")
                    }
                    LabeledContent("Версия",value:"0.8")
                }
            }.navigationTitle("Настройки")
        }
    }
    @State private var index = LibraryIndex()
    @State private var expanded = false
    @State private var showSubjects = false
    @State private var showAlbums = false
    @Environment(\.scenePhase) var phase
    @State private var photos = [PHAsset]()
    @State private var months = [Deck]()
    @State private var deck: Deck?
    @State private var status = PHAuthorizationStatus.notDetermined
    @State private var loading = true
    @State private var reset = false
    @State private var generation = UUID()

    func reload() {
        guard deck == nil else { return }
        let token = UUID()
        generation = token
        trace("library reload")
        status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard status == .authorized || status == .limited else {
            loading = false
            scan.stop()
            results = []; people = []; searchID = UUID()
            photos = []
            months = []
            index = LibraryIndex()
            return
        }
        loading = true
        DispatchQueue.global(qos: .userInitiated).async {
            let options = PHFetchOptions()
            options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
            options.includeAllBurstAssets = true
            options.predicate = NSPredicate(format: "mediaType == %d OR mediaType == %d", PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue)
            let result = PHAsset.fetchAssets(with: options)
            var list = [PHAsset]()
            result.enumerateObjects { asset, _, _ in
                list.append(asset)
            }
            let items = list
            let catalog = LibraryIndex(items, options: options)
            let sections = catalog.history.months(items)
            DispatchQueue.main.async {
                guard generation == token else { return }
                trace("library loaded \(items.count)")
                index = catalog
                photos = items
                months = sections
                loading = false
                refreshResults()
                if (scan.resume || showSubjects || !query.isEmpty || !prefs.recent.isEmpty) && !scan.paused { scan.start(items) }
            }
        }
    }


    func grid(_ decks: [Deck]) -> some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible())], spacing: 12) {
            ForEach(decks, id: \.key) { group in
                Button { open(group) } label: {
                    Tile(group: group, wide: false).contentShape(Rectangle())
                }.buttonStyle(PressStyle()).disabled(group.photos.isEmpty)
            }
        }
    }

    @State private var atEnd = false
    var mainPage: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if loading { ProgressView("Загрузка…").frame(maxWidth: .infinity) }
                    else if status == .notDetermined {
                        Button("Разрешить доступ к медиатеке") {
                            PHPhotoLibrary.requestAuthorization(for: .readWrite) { _ in
                                DispatchQueue.main.async { reload() }
                            }
                        }.buttonStyle(.borderedProminent)
                    } else {
                        if status != .authorized {
                            Button("Настроить доступ к фото") {
                                UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!)
                            }
                        }
                        if status == .limited || status == .authorized {
                            searchBox
                            library
                            GeometryReader { proxy in
                                let y = proxy.frame(in:.global).maxY
                                Color.clear.onAppear { atEnd = y < UIScreen.main.bounds.height }
                                    .onChange(of:y) { atEnd = $0 < UIScreen.main.bounds.height }
                            }.frame(height:4)
                        }
                    }

                }.padding()
            }
            .navigationTitle("RazSwipe")
            .refreshable { reload() }
            .simultaneousGesture(DragGesture(minimumDistance:16).onEnded { v in
                if atEnd && !loading && v.translation.height < -110 && abs(v.translation.width) < 60 { reload() }
            })
            .fullScreenCover(item: $deck, onDismiss: { reload() }) { Review(deck: $0, index: index, feed: additions) }
        }
    }

    @ViewBuilder var library: some View {
        ForEach(prefs.sorted("Разделы", Preferences.sections).filter { !prefs.hidden.contains($0) }, id:\.self) { part in
            switch part {
            case "Случайно":
                Button { open(index.allMedia) } label: { Tile(group: index.allMedia, wide: true) }
                    .buttonStyle(PressStyle()).disabled(index.allMedia.photos.isEmpty)
            case "Ранее искали":
                if !prefs.recent.isEmpty {
                    panel(part, icon: "clock", open: $showRecent, groups: prefs.recent.compactMap { term in results.first { $0.title == term } })
                }
            case "Даты": panel(part, icon:"calendar",open:$expanded,groups:months)
            case "Альбомы": panel(part,icon:"rectangle.stack",open:$showAlbums,groups:prefs.decks(part,index.tiles))
            case "Типы медиа":
                Text(part).font(.title2.bold())
                grid(prefs.decks(part,index.categories))
            default: panel(part,icon:"pawprint",open:$showSubjects,groups:prefs.decks(part,people+names+clusters),subjects:true)
            }
        }
    }
    @State private var managing = false
    @State private var chosen = [String]()
    @State private var editName = ""
    @State private var naming = false
    @State private var removing = false
    @State private var frozen = [Deck]()
    func endManage() {
        managing = false
        frozen = []
        chosen = []
    }
    var manageFaces: some View {
        VStack {
            HStack {
                Text("Выбрано \(chosen.count)").font(.caption)
                Spacer()
                Button("Объединить") {
                    guard let first = chosen.first else { return }
                    var rules = prefs.faces
                    for key in chosen.dropFirst() { rules.merged[key] = first }
                    trace("faces merge count=\(chosen.count)")
                    prefs.faces = rules
                    endManage()
                }.disabled(chosen.count < 2)
                Button {
                    if let first = chosen.first { editName = prefs.faces.titles[first] ?? ""; naming = true }
                } label: { Image(systemName:"pencil").frame(width:36,height:44) }
                .disabled(chosen.count != 1).accessibilityLabel("Переименовать")
                Button(role:.destructive) { removing = true } label: {
                    Image(systemName:"trash").frame(width:36,height:44)
                }.disabled(chosen.isEmpty)
            }
            Text("При объединении сохраняется имя первой выбранной группы.").font(.caption).foregroundStyle(.secondary)
            LazyVGrid(columns:[GridItem(.flexible()),GridItem(.flexible())],spacing:10) {
                ForEach(frozen,id:\.key) { group in
                    Button {
                        if let i = chosen.firstIndex(of:group.key) { chosen.remove(at:i) }
                        else { chosen.append(group.key) }
                    } label: {
                        Tile(group:group,wide:false).overlay(alignment:.topLeading) {
                            Image(systemName:chosen.contains(group.key) ? "checkmark.circle.fill":"circle")
                                .font(.title).foregroundStyle(.white,.blue).background(.black.opacity(0.35),in:Circle()).padding(10)
                        }.overlay(RoundedRectangle(cornerRadius:20).stroke(chosen.contains(group.key) ? Color.blue : Color.clear,lineWidth:3))
                    }.buttonStyle(PressStyle())
                }
            }
        }
        .alert("Имя человека",isPresented:$naming) {
            TextField("Имя",text:$editName)
            Button("Сохранить") {
                if let key = chosen.first {
                    let value = editName.trimmingCharacters(in:.whitespacesAndNewlines)
                    prefs.faces.titles[key] = value.isEmpty ? nil : value
                    trace("faces rename")
                }
                endManage()
            }
            Button("Отмена",role:.cancel) {}
        }
        .confirmationDialog("Убрать группы из RazSwipe? Снимки останутся в медиатеке.",isPresented:$removing,titleVisibility:.visible) {
            Button("Убрать группы",role:.destructive) {
                trace("faces hide count=\(chosen.count)")
                prefs.faces.removed.formUnion(chosen)
                endManage()
            }
        }
    }

    func panel(_ title: String, icon: String, open: Binding<Bool>, groups: [Deck], subjects: Bool = false) -> some View {
        VStack(spacing: 10) {
            HStack {
                Button { trace("panel \(title) open=\(!open.wrappedValue)"); withAnimation(animation) { open.wrappedValue.toggle() } } label: {
                    HStack {
                        Label(title, systemImage: icon).font(.headline)
                        Spacer()
                        Text("\(groups.count)").foregroundStyle(.secondary)
                        Image(systemName: "chevron.down").rotationEffect(.degrees(open.wrappedValue ? 180 : 0))
                    }.padding(.horizontal, 4).frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(.plain)
                if subjects && open.wrappedValue && (managing || !clusters.isEmpty) {
                    Button(managing ? "Отмена" : "Выделить") {
                        if managing { endManage() }
                        else { frozen = clusters; managing = true }
                    }.font(.subheadline.bold()).frame(minHeight:44)
                }
                if title == "Ранее искали" {
                    Button(role:.destructive) {
                        if !prefs.recent.isEmpty { withAnimation(animation) { trace("recent remove"); prefs.recent.removeFirst() } }
                    } label: { Image(systemName:"trash").frame(width:40,height:44) }
                    .accessibilityLabel("Убрать последний запрос")
                }
            }.zIndex(2)
            if open.wrappedValue {
                VStack {
                    if subjects && managing { manageFaces }
                    else if groups.isEmpty { Text(subjects && scan.running ? "Идёт поиск…" : "Пока пусто").foregroundStyle(.secondary) }
                    else { grid(groups) }
                    if subjects && !managing { Text("Нажмите «Выделить», чтобы подписать или объединить группы лиц.").font(.caption).foregroundStyle(.secondary) }
                }.transition(.opacity.combined(with: .scale(scale:0.97,anchor:.top)))
            }
        }.padding(12).background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 24))
    }
}

struct Tile: View {
    let group: Deck
    let wide: Bool
    var value: Meter { Meter(done: group.done, total: group.total) }
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: wide ? 24 : 20, style: .continuous)
        Color.clear.aspectRatio(wide ? 2 : 1, contentMode: .fit)
            .overlay {
                ZStack {
                    LinearGradient(colors: [Color(white: 0.36), Color(white: 0.11)], startPoint: .topLeading, endPoint: .bottomTrailing)
                    if let image = group.cover { Cover(photo: image).id(image.localIdentifier) }
                    LinearGradient(colors: [.black.opacity(0.06), .black.opacity(0.03), .black.opacity(0.82)],
                        startPoint: .top, endPoint: .bottom)
                }.opacity(group.finished ? 0.38 : 1)
            }
            .overlay {
                if #available(iOS 26.0, *), wide && !group.finished {
                    Color.clear.glassEffect(.clear.interactive(), in: shape).allowsHitTesting(false)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if !group.finished {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(group.title).font(wide ? .title2.bold() : .headline).lineLimit(2).minimumScaleFactor(0.7)
                        Text("Осталось \(group.photos.count)").font(.caption.monospacedDigit())
                    }.foregroundStyle(.white).shadow(radius: 3).padding(wide ? 18 : 12)
                }
            }
            .overlay(alignment: .topLeading) {
                if !group.finished {
                    if wide {
                        badge("shuffle")
                    } else if let kind = group.kind { badge(kind.symbol) }
                }
            }
            .overlay(alignment: .topTrailing) {
                if group.total > 0 && !group.finished {
                    Ring(value: value, size: wide ? 64 : 44).padding(wide ? 16 : 12)
                }
            }
            .overlay {
                if group.finished {
                    Ring(value: value, size: wide ? 96 : 76)
                }
            }
            .overlay(alignment: .bottom) {
                if group.finished {
                    Text(group.title).font(.caption.bold()).lineLimit(1).minimumScaleFactor(0.7)
                        .padding(.horizontal, 6).padding(.bottom, 7)
                }
            }
            .clipShape(shape)
            .overlay(shape.strokeBorder(.white.opacity(wide ? 0.4 : 0.15), lineWidth: 1))
            .contentShape(Rectangle())
    }
    func badge(_ name: String) -> some View {
        Image(systemName: name).foregroundStyle(.white).padding(10)
            .background(.black.opacity(0.35), in: Circle()).padding(10)
    }
}

struct Cover: View {
    let photo: PHAsset
    @State private var image: UIImage?
    @State private var request: PHImageRequestID?
    var body: some View {
        GeometryReader { geo in
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
                    .frame(width: geo.size.width, height: geo.size.height).clipped()
            }
        }.allowsHitTesting(false).onAppear {
            let opts = PHImageRequestOptions()
            opts.isNetworkAccessAllowed = true
            opts.resizeMode = .fast
            request = PHImageManager.default().requestImage(for: photo, targetSize: CGSize(width: 440, height: 440), contentMode: .aspectFill, options: opts) { value, _ in
                if let value { DispatchQueue.main.async { image = value } }
            }
        }.onDisappear {
            if let request { PHImageManager.default().cancelImageRequest(request) }
            image = nil
        }
    }
}

enum Pick: String, CaseIterable {
    case trash = "Корзина", star = "Избранное", album = "В альбом", keep = "Оставить"
    var color: Color {
        switch self {
        case .trash: return .red
        case .star: return .pink
        case .album: return .blue
        case .keep: return .green
        }
    }
    var icon: String {
        switch self {
        case .trash: return "trash"
        case .star: return "heart.fill"
        case .album: return "rectangle.stack.badge.plus"
        case .keep: return "checkmark"
        }
    }
    static func direction(_ d: CGSize) -> Pick {
        if abs(d.width) > abs(d.height) { return d.width < 0 ? .trash : .keep }
        return d.height < 0 ? .star : .album
    }
    static func progress(_ d: CGSize) -> Double {
        min(1, Double(max(abs(d.width), abs(d.height))) / 84)
    }
}

struct Decision {
    let pick: Pick
    var target: PHAssetCollection? = nil
    var newName: String? = nil
}


final class PreviewPool {
    static let shared = PreviewPool()
    let cache = NSCache<NSString,UIImage>()
    var requests = [String:PHImageRequestID]()
    init() { cache.countLimit = 8; cache.totalCostLimit = 32*1024*1024 }
    func warm(_ items:[PHAsset]) {
        let keys = Set(items.map(\.localIdentifier))
        for id in Array(requests.keys) where !keys.contains(id) {
            if let ticket = requests.removeValue(forKey:id) { PHImageManager.default().cancelImageRequest(ticket) }
        }
        for item in items {
            let id = item.localIdentifier
            if cache.object(forKey:id as NSString) != nil || requests[id] != nil { continue }
            let options = PHImageRequestOptions()
            options.resizeMode = .fast
            options.isNetworkAccessAllowed = true
            requests[id] = PHImageManager.default().requestImage(for:item,targetSize:CGSize(width:960,height:960),contentMode:.aspectFit,options:options) { value,info in
                DispatchQueue.main.async {
                    if let image = value {
                        self.cache.setObject(image,forKey:id as NSString,cost:(image.cgImage?.bytesPerRow ?? 0)*(image.cgImage?.height ?? 0))
                    }
                    if info?[PHImageResultIsDegradedKey] as? Bool != true { self.requests.removeValue(forKey:id) }
                }
            }
        }
    }
}

final class ThumbCell: UICollectionViewCell {
    let image = UIImageView()
    var id = ""
    var request: PHImageRequestID?
    override init(frame:CGRect) {
        super.init(frame:frame)
        image.contentMode = .scaleAspectFill
        image.clipsToBounds = true
        image.backgroundColor = .secondarySystemFill
        image.frame = contentView.bounds
        image.autoresizingMask = [.flexibleWidth,.flexibleHeight]
        contentView.addSubview(image)
    }
    required init?(coder:NSCoder) { fatalError() }
    override func prepareForReuse() {
        super.prepareForReuse()
        if let request { PHImageManager.default().cancelImageRequest(request) }
        image.image = nil
        id = ""
    }
}

struct ContactSheet: UIViewRepresentable {
    let items:[PHAsset]
    let select:(Int)->Void
    class GridLayout: UICollectionViewFlowLayout {
        override func prepare() {
            if let view = collectionView {
                let w = max(1,floor((view.bounds.width-9)/10))
                let side = max(0,(view.bounds.width-w*10-9)/2)
                if itemSize.width != w { itemSize = CGSize(width:w,height:w) }
                if sectionInset.left != side { sectionInset = UIEdgeInsets(top:0,left:side,bottom:0,right:side) }
            }
            super.prepare()
        }
        override func shouldInvalidateLayout(forBoundsChange bounds:CGRect) -> Bool { collectionView?.bounds.width != bounds.width }
    }
    class Model: NSObject,UICollectionViewDataSource,UICollectionViewDelegate {
        var parent:ContactSheet
        init(_ value:ContactSheet) { parent = value }
        func collectionView(_ view:UICollectionView,numberOfItemsInSection section:Int) -> Int { parent.items.count }
        func collectionView(_ view:UICollectionView,didSelectItemAt indexPath:IndexPath) { parent.select(indexPath.item) }
        func collectionView(_ view:UICollectionView,cellForItemAt indexPath:IndexPath) -> UICollectionViewCell {
            let cell = view.dequeueReusableCell(withReuseIdentifier:"thumb",for:indexPath) as! ThumbCell
            let asset = parent.items[indexPath.item]
            let id = asset.localIdentifier
            cell.id = id
            let options = PHImageRequestOptions()
            options.resizeMode = .fast
            options.deliveryMode = .fastFormat
            options.isNetworkAccessAllowed = true
            cell.request = PHImageManager.default().requestImage(for:asset,targetSize:CGSize(width:128,height:128),contentMode:.aspectFill,options:options) { [weak cell] value,_ in
                DispatchQueue.main.async { if cell?.id == id { cell?.image.image = value } }
            }
            return cell
        }
    }
    func makeCoordinator() -> Model { Model(self) }
    func makeUIView(context:Context) -> UICollectionView {
        let layout = GridLayout()
        layout.minimumLineSpacing = 1
        layout.minimumInteritemSpacing = 1
        let view = UICollectionView(frame:.zero,collectionViewLayout:layout)
        view.register(ThumbCell.self,forCellWithReuseIdentifier:"thumb")
        view.dataSource = context.coordinator
        view.delegate = context.coordinator
        return view
    }
    func updateUIView(_ uiView:UICollectionView,context:Context) {
        let old = context.coordinator.parent.items
        context.coordinator.parent = self
        if old.count != items.count || old.first?.localIdentifier != items.first?.localIdentifier { uiView.reloadData() }
    }
}

final class ByteCounter: @unchecked Sendable {
    let lock = NSLock()
    var bytes: Int64 = 0
    func add(_ n:Int) { lock.lock(); bytes += Int64(n); lock.unlock() }
    func value() -> Int64 { lock.lock(); defer { lock.unlock() }; return bytes }
    static func measure(_ items:[PHAsset]) async -> (Int64,Int) {
        var sum:Int64 = 0
        var missing = 0
        for item in items {
            let resources = PHAssetResource.assetResources(for:item).filter { [.photo,.video,.pairedVideo,.alternatePhoto].contains($0.type) }
            var incomplete = resources.isEmpty
            for resource in resources {
                let counter = ByteCounter()
                let result:Int64? = await withCheckedContinuation { continuation in
                    let options = PHAssetResourceRequestOptions()
                    options.isNetworkAccessAllowed = false
                    PHAssetResourceManager.default().requestData(for:resource,options:options,dataReceivedHandler:{ counter.add($0.count) }) { error in
                        continuation.resume(returning:error == nil ? counter.value() : nil)
                    }
                }
                if let result { sum += result } else { incomplete = true }
            }
            if incomplete { missing += 1 }
        }
        return (sum,missing)
    }
}

struct RemovalStats: View {
    @AppStorage("bytes07") var total = 0
    @AppStorage("missing07") var missed = 0
    var body: some View {
        Section {
            LabeledContent("Удалено",value:ByteCountFormatter.string(fromByteCount:Int64(total),countStyle:.file))
        } footer: {
            Text("Размер оригиналов, отправленных в «Недавно удалённые» с версии 0.7. Место может освободиться позже." + (missed > 0 ? " Не удалось измерить: \(missed)." : ""))
        }
    }
}

struct Review: View {
    @State private var browsing = true
    @AppStorage("aspect07") var aspect = 0
    var overview: some View {
        VStack(spacing:10) {
            HStack {
                Button("Выйти") { apply() }.bold()
                Spacer()
                Text(deck.title).font(.headline).lineLimit(1)
                Spacer()
                Text("\(Meter(done:deck.done,total:deck.total).percent)%").bold().monospacedDigit()
            }.padding(.horizontal)
            ProgressView(value:Meter(done:deck.done,total:deck.total).ratio).tint(.mint).padding(.horizontal)
            ContactSheet(items:queue) { i in
                guard queue.indices.contains(i) else { return }
                if i > 0 { queue = Array(queue[i...]) + Array(queue[..<i]) }
                browsing = false
            }
            Button("Начать просмотр · \(queue.count)") { browsing = false }.buttonStyle(.borderedProminent).disabled(queue.isEmpty)
        }.padding(.vertical,10)
    }
    @State var deck: Deck
    let index: LibraryIndex
    let feed: Feed
    @Environment(\.dismiss) var dismiss
    @State private var choices = [Decision]()
    @State private var ready: String?
    @State private var selecting = false
    @State private var newName = ""
    @State private var busy = false
    @State private var error = ""
    @State private var queue = [PHAsset]()
    @State private var random = false
    @State private var filters = false
    @State private var allowed = Set(Kind.allCases)
    @State private var lastSelection = Set(Kind.allCases)
    @AppStorage("videoMuted") private var muted = true
    @Environment(\.scenePhase) private var phase
    var current: PHAsset? { choices.count < queue.count ? queue[choices.count] : nil }

    func rebuild() {
        let processed = Array(queue.prefix(choices.count))
        let used = Set(processed.map(\.localIdentifier))
        var rest = deck.photos.filter {
            !used.contains($0.localIdentifier) && allowed.contains(index.types[$0.localIdentifier] ?? .photo)
        }
        if random { rest.shuffle() }
        if current?.localIdentifier != rest.first?.localIdentifier { ready = nil }
        queue = processed + rest
    }

    var filterSheet: some View {
        NavigationStack {
            List {
                Section("Показывать в этом разделе") {
                    ForEach(Kind.allCases, id: \.self) { kind in
                        Button {
                            if allowed.contains(kind) { allowed.remove(kind) }
                            else { allowed.insert(kind) }
                        } label: {
                            HStack {
                                Label(kind.title, systemImage: kind.symbol).foregroundStyle(.primary)
                                Spacer()
                                Image(systemName: allowed.contains(kind) ? "checkmark.circle.fill" : "circle")
                            }.contentShape(Rectangle())
                        }.accessibilityValue(allowed.contains(kind) ? "Включено" : "Выключено")
                    }
                    Button("Выбрать всё") { allowed = Set(Kind.allCases) }
                }
            }.navigationTitle("Типы медиа").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Применить") { filters = false } }
        }.presentationDetents([.medium, .large])
    }
    var membership: Set<String> { index.membership[current?.localIdentifier ?? ""] ?? [] }
    var pendingNames: [String] { Set(choices.compactMap(\.newName)).sorted() }
    var trimmed: String { newName.trimmingCharacters(in: .whitespacesAndNewlines) }
    func record(_ decision: Decision) {
        guard let asset = current, ready == asset.localIdentifier, !busy else { return }
        ready = nil
        choices.append(decision)
        trace("record \(decision.pick.rawValue) position=\(choices.count) newAlbum=\(decision.newName != nil)")
        selecting = false
    }
    func choose(_ pick: Pick) {
        guard !busy, let asset = current, ready == asset.localIdentifier else { return }
        if pick == .trash && !asset.canPerform(.delete) || pick == .star && !asset.isFavorite && !asset.canPerform(.properties) {
            error = "iOS не разрешает это действие для этого файла."
            return
        }
        trace("choose \(pick.rawValue)")
        if pick == .album { newName = ""; selecting = true }
        else { record(Decision(pick: pick)) }
    }
    func apply() {
        guard !busy else { return }
        trace("exit decisions=\(choices.count)")
        if choices.isEmpty { dismiss(); return }
        busy = true
        let pairs = Array(zip(queue, choices))
        let trash = pairs.filter { $0.1.pick == .trash }.map { $0.0 }
        let labels = ScannerStore.shared.entries
        var removed = History.removed
        for item in trash {
            let id = item.localIdentifier
            var keys = ["all", History.month(item), "k\((index.types[id] ?? .photo).rawValue)"]
            if item.isFavorite { keys.append("fav") }
            for album in index.membership[id] ?? [] { keys.append("a" + album) }
            for subject in Subject.allCases where (labels[id]?.mask ?? 0) & subject.rawValue != 0 { keys.append(subject.key) }
            if deck.key.hasPrefix("q") || deck.key.hasPrefix("f") { keys.append(deck.key) }
            removed[id] = keys
        }
        let stars = pairs.filter { $0.1.pick == .star && !$0.0.isFavorite }.map { $0.0 }
        if pairs.contains(where: { pair in
            guard let album = pair.1.target else { return false }
            return !album.canPerform(.addContent)
        }) {
            busy = false
            error = "Альбом недоступен. Вернитесь к просмотру и отмените выбор."
            return
        }
        let existing = Dictionary(grouping: pairs.filter { $0.1.target != nil }) { $0.1.target!.localIdentifier }
        let fresh = Dictionary(grouping: pairs.filter { $0.1.newName != nil }) { $0.1.newName! }
        Task { @MainActor in
            defer { busy = false }
            do {
                let volume = await ByteCounter.measure(trash)
                if !trash.isEmpty || !stars.isEmpty || !existing.isEmpty || !fresh.isEmpty {
                    try await PHPhotoLibrary.shared().performChanges {
                        if !trash.isEmpty { PHAssetChangeRequest.deleteAssets(trash as NSArray) }
                        for photo in stars { PHAssetChangeRequest(for: photo).isFavorite = true }
                        for batch in existing.values {
                            if let album = batch.first?.1.target {
                                PHAssetCollectionChangeRequest(for: album)?.addAssets(batch.map { $0.0 } as NSArray)
                            }
                        }
                        for (title, batch) in fresh {
                            let change = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: title)
                            change.addAssets(batch.map { $0.0 } as NSArray)
                        }
                    }
                }
                if !trash.isEmpty {
                    History.removed = removed
                    let defaults = UserDefaults.standard
                    defaults.set(defaults.integer(forKey:"bytes07")+Int(volume.0),forKey:"bytes07")
                    defaults.set(defaults.integer(forKey:"missing07")+volume.1,forKey:"missing07")
                }
                var seen = Set(UserDefaults.standard.stringArray(forKey: "seen") ?? [])
                seen.formUnion(pairs.map { $0.0.localIdentifier })
                trace("saved trash=\(trash.count) stars=\(stars.count)")
                UserDefaults.standard.set(Array(seen), forKey: "seen")
                dismiss()
            } catch { failure("photo changes",error); self.error = error.localizedDescription }
        }
    }

    var albumSheet: some View {
        NavigationStack {
            List {
                Section("Создать при выходе") {
                    HStack {
                        TextField("Название альбома", text: $newName)
                        Button("Создать") { record(Decision(pick: .album, newName: trimmed)) }
                            .disabled(trimmed.isEmpty || pendingNames.contains(trimmed))
                    }
                }
                if !pendingNames.isEmpty {
                    Section("Новые альбомы") {
                        ForEach(pendingNames, id: \.self) { name in
                            Button(name) { record(Decision(pick: .album, newName: name)) }
                        }
                    }
                }
                Section("Мои альбомы") {
                    ForEach(index.albums.filter { $0.canPerform(.addContent) }, id: \.localIdentifier) { album in
                        let added = membership.contains(album.localIdentifier)
                        Button {
                            record(Decision(pick: .album, target: album))
                        } label: {
                            Label(album.localizedTitle ?? "Альбом", systemImage: added ? "checkmark.circle" : "rectangle.stack")
                        }.disabled(added)
                    }
                }
            }.navigationTitle("В альбом").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Отмена") { selecting = false } }
        }
    }

    var controls: some View {
        HStack(spacing: 2) {
            ForEach(Pick.allCases, id: \.self) { p in
                Button { trace("action button"); choose(p) } label: {
                    VStack(spacing: 5) {
                        Image(systemName: p.icon).font(.title3).frame(width: 48, height: 48)
                            .background(p.color.opacity(0.14), in: Circle())
                        Text(p.rawValue).font(.caption).lineLimit(1).minimumScaleFactor(0.65)
                        Text("\(choices.filter { $0.pick == p }.count)").font(.caption.bold())
                    }.frame(maxWidth: .infinity).foregroundColor(p.color)
                }.disabled(ready == nil || current == nil)
            }
        }
    }

    var body: some View {
        Group {
            if browsing { overview }
            else { reviewPage }
        }
        .onAppear {
            if queue.isEmpty && choices.isEmpty { random = deck.random; rebuild() }
        }
        .onChange(of: current?.localIdentifier) { _ in warm() }
        .onChange(of: browsing) { _ in warm() }
        .onDisappear { PreviewPool.shared.warm([]) }
        .onReceive(feed.stream) { updated in
            guard updated.key == deck.key, !busy else { return }
            let known = Set(deck.photos.map(\.localIdentifier))
            var more = updated.photos.filter { !known.contains($0.localIdentifier) && allowed.contains(index.types[$0.localIdentifier] ?? .photo) }
            if random { more.shuffle() }
            queue.append(contentsOf:more)
            deck = updated
            warm()
        }
    }
    func warm() {
        PreviewPool.shared.warm(Array(queue.dropFirst(choices.count).prefix(4)))
    }
    var reviewPage: some View {
        VStack(spacing: 12) {
            HStack {
                Button("Выйти") { apply() }.bold()
                Spacer()
                Text("\(min(choices.count + 1, queue.count))/\(queue.count)").monospacedDigit().bold()
                Spacer()
                Menu {
                    Picker("Формат просмотра",selection:$aspect) {
                        Text("Оригинал").tag(0)
                        Text("Заполнить").tag(1)
                        Text("1:1").tag(2)
                        Text("4:3").tag(3)
                        Text("16:9").tag(4)
                        Text("9:16").tag(5)
                    }
                } label: { Image(systemName:"aspectratio").frame(width:36,height:44) }.accessibilityLabel("Формат просмотра")
                Button { filters = true } label: {
                    Image(systemName: allowed.count == 4 ? "gearshape" : "gearshape.fill").frame(width: 40, height: 44)
                }.accessibilityLabel("Фильтр медиа")
                Button {
                    if let last = queue.prefix(choices.count).last, let kind = index.types[last.localIdentifier] {
                        if allowed.insert(kind).inserted { lastSelection = allowed; rebuild() }
                    }
                    ready = nil
                    trace("undo")
                    _ = choices.popLast()
                } label: {
                    Image(systemName: "arrow.uturn.backward").frame(width: 50, height: 44)
                }.accessibilityLabel("Отменить свайп").disabled(choices.isEmpty)
            }

            HStack {
                Text(deck.title).font(.headline).lineLimit(1)
                Spacer()
                Menu {
                    Picker("Порядок", selection: $random) {
                        Text("Сначала новые").tag(false)
                        Text("Случайно").tag(true)
                    }
                } label: {
                    Label(random ? "Случайно" : "Сначала новые", systemImage: random ? "shuffle" : "calendar")
                        .font(.subheadline)
                }
            }
            if let asset = current {
                if asset.isFavorite || !membership.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack {
                            if asset.isFavorite { Label("Избранное", systemImage: "heart.fill").foregroundColor(.pink) }
                            ForEach(index.albums.filter { membership.contains($0.localIdentifier) }, id: \.localIdentifier) { album in
                                Label(album.localizedTitle ?? "Альбом", systemImage: "rectangle.stack")
                            }
                        }.font(.caption.bold())
                    }.fixedSize(horizontal: false, vertical: true)
                }
                Card(next: choices.count + 1 < queue.count ? queue[choices.count + 1] : nil, asset: asset, kind: index.types[asset.localIdentifier] ?? .photo,
                     active: !filters && !selecting && !busy && phase == .active,
                     muted: $muted, ready: $ready, choose: { pick in
                        if current?.localIdentifier == asset.localIdentifier && !selecting && !filters { choose(pick) }
                     }).id(asset.localIdentifier)
            } else {
                Spacer()
                if choices.count < deck.photos.count {
                    Button("Изменить фильтр") { filters = true }
                    Text("Нет материалов по выбранным типам").font(.footnote)
                } else {
                    Label("Всё просмотрено", systemImage: "checkmark.circle").font(.headline)
                }
                Spacer()
            }
            controls
            let progress = Meter(done: deck.done + choices.count, total: deck.total)
            HStack(spacing: 10) {
                ProgressView(value: progress.ratio).tint(.mint)
                Text("\(progress.percent)%").font(.subheadline.bold()).monospacedDigit()
            }.animation(.easeOut(duration: 0.22), value: progress.done)
            Text("При выходе выбор применится").font(.footnote).foregroundStyle(.secondary)
        }.padding().disabled(busy).interactiveDismissDisabled()
        .overlay { if busy { ProgressView("Сохранение…").padding().background(.regularMaterial) } }
        .onChange(of: random) { trace("random=\($0)"); rebuild() }
        .onChange(of: filters) { trace("filters open=\($0)") }
        .onChange(of: allowed) { trace("filters count=\($0.count)") }
        .onChange(of: selecting) { trace("albums open=\($0)") }
        .onChange(of: error) { if !$0.isEmpty { trace("ERROR review action") } }
        .sheet(isPresented: $filters, onDismiss: {
            if lastSelection != allowed { rebuild(); lastSelection = allowed }
        }) { filterSheet }
        .sheet(isPresented: $selecting) { albumSheet }
        .alert("Изменения не сохранены", isPresented: Binding(get: { !error.isEmpty }, set: { if !$0 { error = "" } })) {
            Button("Вернуться к просмотру", role: .cancel) {}
            Button("Выйти без сохранения", role: .destructive) { trace("discard"); dismiss() }
        } message: { Text(error) }
    }
}

final class PlayerSurface: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var videoLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}

struct Playback: UIViewRepresentable {
    let player: AVPlayer
    func makeUIView(context: Context) -> PlayerSurface {
        let surface = PlayerSurface()
        surface.videoLayer.videoGravity = .resizeAspect
        surface.videoLayer.player = player
        return surface
    }
    func updateUIView(_ uiView: PlayerSurface, context: Context) {
        uiView.videoLayer.player = player
    }
    static func dismantleUIView(_ uiView: PlayerSurface, coordinator: ()) {
        uiView.videoLayer.player = nil
    }
}

struct AnimatedFrame: View {
    let source: CGImageSource
    let active: Bool
    @State private var frame: UIImage?
    var body: some View {
        ZStack {
            if let frame { Image(uiImage: frame).resizable().scaledToFit() }
            else { ProgressView().tint(.white) }
        }.task(id: active) {
            guard active else { return }
            let count = CGImageSourceGetCount(source)
            var cursor = 0
            let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceThumbnailMaxPixelSize: 1280,
                        kCGImageSourceCreateThumbnailWithTransform: true]
            while !Task.isCancelled && count > 0 {
                guard let cg = CGImageSourceCreateThumbnailAtIndex(source, cursor, opts as CFDictionary) else { break }
                frame = UIImage(cgImage: cg)
                if count == 1 { break }
                let props = CGImageSourceCopyPropertiesAtIndex(source, cursor, nil) as? [String: Any]
                let gif = props?[kCGImagePropertyGIFDictionary as String] as? [String: Any]
                let delay = (gif?[kCGImagePropertyGIFUnclampedDelayTime as String] as? Double)
                    ?? (gif?[kCGImagePropertyGIFDelayTime as String] as? Double) ?? 0.1
                cursor = (cursor + 1) % count
                try? await Task.sleep(nanoseconds: UInt64(min(60, max(0.02, delay)) * 1_000_000_000))
            }
        }
    }
}


struct MovieBar: View {
    let player: AVPlayer
    @Binding var paused: Bool
    @Binding var muted: Bool
    @Binding var seeking: Bool
    let sync: () -> Void
    @State private var seconds = 0.0
    @State private var duration = 0.0
    @State private var revision = UUID()
    func stamp(_ value: Double) -> String {
        String(format:"%d:%02d",Int(value)/60,Int(value)%60)
    }
    func sample() {
        guard !seeking else { return }
        let length = player.currentItem?.duration.seconds ?? 0
        if length.isFinite && length > 0 { duration = length }
        let t = player.currentTime().seconds
        if t.isFinite { seconds = max(0,min(duration,t)) }
    }
    var body: some View {
        HStack(spacing: 8) {
            Button { paused.toggle(); trace("paused=\(paused)"); sync() } label: {
                Image(systemName: paused ? "play.fill" : "pause.fill").frame(width:36,height:44)
            }.accessibilityLabel(paused ? "Играть" : "Пауза")
            Text(stamp(seconds))
            Slider(value:$seconds, in:0...max(0.01,duration),onEditingChanged: { dragging in
                let token = UUID()
                revision = token
                if dragging {
                    seeking = true
                    player.pause()
                } else {
                    trace("seek seconds=\(Int(seconds))")
                    player.seek(to:CMTime(seconds:seconds,preferredTimescale:600),toleranceBefore:.zero,toleranceAfter:.zero) { _ in
                        DispatchQueue.main.async {
                            guard revision == token else { return }
                            seeking = false
                        }
                    }
                }
            }).disabled(duration <= 0).accessibilityLabel("Перемотка")
            Text(stamp(duration))
            Button { muted.toggle() } label: {
                Image(systemName: muted ? "speaker.slash.fill" : "speaker.wave.2.fill").frame(width:36,height:44)
            }.accessibilityLabel(muted ? "Включить звук" : "Выключить звук")
        }.font(.caption.monospacedDigit()).padding(.horizontal,6)
        .background(.thinMaterial,in:Capsule())
        .onAppear { sample() }
        .onReceive(Timer.publish(every:0.25,on:.main,in:.common).autoconnect()) { _ in sample() }
    }
}

struct MotionPhoto: UIViewRepresentable {
    let source: PHLivePhoto
    func makeUIView(context: Context) -> PHLivePhotoView {
        let v = PHLivePhotoView()
        v.contentMode = .scaleAspectFit
        v.isUserInteractionEnabled = false
        v.livePhoto = source
        v.isMuted = false
        try? AVAudioSession.sharedInstance().setCategory(.playback, options:[.mixWithOthers])
        try? AVAudioSession.sharedInstance().setActive(true)
        v.startPlayback(with:.full)
        return v
    }
    func updateUIView(_ uiView: PHLivePhotoView, context: Context) {}
    static func dismantleUIView(_ uiView: PHLivePhotoView, coordinator: ()) {
        uiView.stopPlayback()
        uiView.livePhoto = nil
    }
}

extension PHAsset {
    func fitted(_ bounds: CGSize) -> CGSize {
        let ratio = CGFloat(max(1,pixelWidth)) / CGFloat(max(1,pixelHeight))
        let w = max(1,min(bounds.width,bounds.height*ratio))
        return CGSize(width:w,height:max(1,w/ratio))
    }
}

struct Card: View {
    @AppStorage("aspect07") var aspect = 0
    let next: PHAsset?
    let asset: PHAsset
    let kind: Kind
    let active: Bool
    @Binding var muted: Bool
    @Binding var ready: String?
    @State private var player: AVPlayer?
    @State private var animation: CGImageSource?
    @State private var paused = false
    @State private var visible = false
    @State private var playerStatus: NSKeyValueObservation?
    var loaded: Bool { ready == asset.localIdentifier }
    func syncPlayback() {
        guard let player else { return }
        player.isMuted = muted
        if active && visible && !paused && !seeking {
            if !muted {
                try? AVAudioSession.sharedInstance().setCategory(.playback, options: [.mixWithOthers])
            }
            player.play()
        } else { player.pause() }
    }
    func loadVideo(_ key: UUID) {
        let opts = PHVideoRequestOptions()
        opts.isNetworkAccessAllowed = true
        opts.deliveryMode = .automatic
        request = PHImageManager.default().requestPlayerItem(forVideo: asset, options: opts) { item, _ in
            DispatchQueue.main.async {
                guard token == key else { return }
                guard let item else { failed = true; return }
                let video = AVPlayer(playerItem: item)
                video.isMuted = muted
                player = video
                playerStatus = item.observe(\.status, options: [.initial, .new]) { item, _ in
                    DispatchQueue.main.async {
                        guard token == key else { return }
                        if item.status == .readyToPlay { ready = asset.localIdentifier }
                        if item.status == .failed {
                            failure("player",item.error)
                            player?.pause()
                            player = nil
                            ready = nil
                            failed = true
                        }
                    }
                }
                syncPlayback()
            }
        }
    }
    func loadAnimation(_ key: UUID) {
        let opts = PHImageRequestOptions()
        opts.isNetworkAccessAllowed = true
        opts.version = .original
        opts.deliveryMode = .highQualityFormat
        request = PHImageManager.default().requestImageDataAndOrientation(for: asset, options: opts) { data, _, _, _ in
            DispatchQueue.main.async {
                guard key == token else { return }
                guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil),
                      CGImageSourceGetCount(source) > 0 else { failed = true; return }
                animation = source
                ready = asset.localIdentifier
            }
        }
    }
    let choose: (Pick) -> Void
    @State private var image: UIImage?
    @State private var failed = false
    @State private var request: PHImageRequestID?
    @State private var token = UUID()
    @GestureState private var delta = CGSize.zero

    func load() {
        trace("media load kind=\(kind.rawValue) size=\(asset.pixelWidth)x\(asset.pixelHeight) live=\(isLive)")
        failed = false
        let key = UUID()
        token = key
        if kind == .video { loadVideo(key); return }
        if kind == .gif { loadAnimation(key); return }
        if let preview = PreviewPool.shared.cache.object(forKey:asset.localIdentifier as NSString) { image = preview; ready = asset.localIdentifier }
        let opts = PHImageRequestOptions()
        opts.isNetworkAccessAllowed = true
        opts.deliveryMode = .highQualityFormat
        opts.resizeMode = .fast
        request = PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 1600, height: 1600), contentMode: .aspectFit, options: opts) { result, _ in
            DispatchQueue.main.async {
                guard token == key else { return }
                if let result { image = result }
                failed = image == nil
                if result != nil { ready = asset.localIdentifier }
            }
        }
    }
    @State private var seeking = false
    @State private var live: PHLivePhoto?
    @State private var liveID: PHImageRequestID?
    @State private var liveFailed = false
    @GestureState private var held = false
    @State private var exitOffset = CGSize.zero
    @State private var flying = false
    @Environment(\.accessibilityReduceMotion) var reduce
    var isLive: Bool { asset.mediaSubtypes.contains(.photoLive) }
    var offset: CGSize { flying ? exitOffset : delta }
    func fetchLive() {
        guard isLive, live == nil, liveID == nil else { return }
        liveFailed = false
        let key = token
        let opts = PHLivePhotoRequestOptions()
        opts.isNetworkAccessAllowed = true
        opts.deliveryMode = .highQualityFormat
        liveID = PHImageManager.default().requestLivePhoto(for:asset,targetSize:CGSize(width:1280,height:1280),contentMode:.aspectFit,options:opts) { value,info in
            if (info?[PHImageResultIsDegradedKey] as? Bool) == true { return }
            DispatchQueue.main.async {
                guard key == token else { return }
                live = value
                liveID = nil
                liveFailed = value == nil
                if value == nil { failure("live photo",info?[PHImageErrorKey] as? Error) }
            }
        }
    }
    var hold: some Gesture {
        LongPressGesture(minimumDuration:0.28,maximumDistance:12)
            .sequenced(before:DragGesture(minimumDistance:0))
            .updating($held) { value,state,_ in
                if isLive, case .second(true,_) = value { state = true }
            }
    }
    var swipe: some Gesture {
        DragGesture(minimumDistance:4).updating($delta) { v,state,_ in
            if !held && !flying { state = v.translation }
        }.onEnded { v in
            guard loaded, !held, !flying, !holdingLive, active, Pick.progress(v.translation) >= 1 else { return }
            trace("swipe")
            let p = Pick.direction(v.translation)
            if reduce || p == .album { choose(p); return }
            flying = true
            exitOffset = v.translation
            let key = token
            withAnimation(.easeOut(duration:0.17)) {
                exitOffset = CGSize(width:p == .star ? v.translation.width : (p == .trash ? -650 : 650),
                                    height:p == .star ? -950 : v.translation.height)
            }
            DispatchQueue.main.asyncAfter(deadline:.now()+0.18) {
                guard key == token, visible else { return }
                choose(p)
                flying = false
                exitOffset = .zero
            }
        }
    }
    @State private var holdingLive = false
    @ViewBuilder var front: some View {
        ZStack {
            Color.black
            if let preview = PreviewPool.shared.cache.object(forKey:asset.localIdentifier as NSString), !loaded { Image(uiImage:preview).resizable().scaledToFit() }
            if let player {
                Playback(player:player).opacity(loaded ? 1 : 0)
                if !loaded { ProgressView().tint(.white) }
            } else if let animation {
                AnimatedFrame(source:animation, active:active)
            } else if let image {
                Image(uiImage:image).resizable().scaledToFit()
                if held && isLive && active {
                    if let live { MotionPhoto(source:live) }
                    else if liveFailed { Text("Live Photo недоступно").foregroundStyle(.white).padding().background(.black.opacity(0.7)) }
                    else { ProgressView().tint(.white) }
                }
            } else if failed {
                Button("Загрузить ещё раз") { load() }.buttonStyle(.borderedProminent)
            } else if PreviewPool.shared.cache.object(forKey:asset.localIdentifier as NSString) == nil { ProgressView().tint(.white) }
            if loaded && !held {
                let p = Pick.direction(offset)
                let progress = Pick.progress(offset)
                Label(p.rawValue,systemImage:p.icon).bold().padding().background(p.color,in:Capsule())
                    .foregroundStyle(.white).opacity(progress).scaleEffect(0.82+0.18*progress)
            }
        }.overlay(alignment:.topLeading) {
            if isLive {
                Label("Live Photo",systemImage:"livephoto").font(.caption.bold()).padding(8)
                    .foregroundStyle(held ? .yellow : .white).background(.black.opacity(0.55),in:Capsule()).padding(10)
            }
        }
    }
    func box(_ bounds:CGSize) -> CGSize {
        if aspect == 0 { return asset.fitted(bounds) }
        if aspect == 1 { return bounds }
        let ratio:CGFloat = aspect == 2 ? 1 : aspect == 3 ? 4.0/3 : aspect == 4 ? 16.0/9 : 9.0/16
        let w = max(1,min(bounds.width,bounds.height*ratio))
        return CGSize(width:w,height:w/ratio)
    }
    var stack: some View {
        GeometryReader { geo in
            let size = box(geo.size)
            let ratio = CGFloat(max(1,asset.pixelWidth))/CGFloat(max(1,asset.pixelHeight))
            let fillWidth = max(size.width,size.height*ratio)
            let progress = Pick.progress(offset)
            ZStack {
                if let next {
                    let incoming = next.fitted(geo.size)
                    Cover(photo:next).id(next.localIdentifier)
                        .frame(width:incoming.width,height:incoming.height)
                        .clipShape(RoundedRectangle(cornerRadius:20))
                        .scaleEffect(reduce ? 1 : 0.89+0.11*progress)
                        .opacity(progress)
                }
                front.frame(width:fillWidth,height:fillWidth/ratio)
                    .frame(width:size.width,height:size.height).clipped()
                    .clipShape(RoundedRectangle(cornerRadius:20))
                    .contentShape(Rectangle())
                    .rotationEffect(.degrees(reduce ? 0 : Double(offset.width/32)))
                    .offset(offset)
                    .gesture(swipe)
                    .simultaneousGesture(hold)
            }.frame(width:geo.size.width,height:geo.size.height)
            .clipped()
        }
    }
    var body: some View {
        VStack(spacing:6) {
            stack
            if let player {
                MovieBar(player:player,paused:$paused,muted:$muted,seeking:$seeking,sync:syncPlayback)
            }
        }
        .onChange(of:held) { value in
            if isLive { trace("live held=\(value)") }
            if value && isLive { holdingLive = true; fetchLive() }
            else { DispatchQueue.main.async { holdingLive = false } }
        }
        .onChange(of:seeking) { _ in syncPlayback() }
        .onChange(of: active) { _ in syncPlayback() }
        .onChange(of: failed) { if $0 { trace("ERROR media load") } }
        .onChange(of: loaded) { if $0 { trace("media ready") } }
        .onChange(of: muted) { trace("muted=\($0)"); syncPlayback() }
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)) { event in
            guard !seeking, let item = event.object as? AVPlayerItem, item === player?.currentItem else { return }
            player?.seek(to: .zero)
            syncPlayback()
        }
        .onAppear { visible = true; load() }.onDisappear {
            visible = false
            if let liveID { PHImageManager.default().cancelImageRequest(liveID) }
            live = nil
            playerStatus?.invalidate()
            player?.pause()
            player = nil
            animation = nil
            token = UUID()
            if let request { PHImageManager.default().cancelImageRequest(request) }
        }
    }
}

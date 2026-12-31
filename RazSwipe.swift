import SwiftUI
import UserNotifications
import Photos
import Vision
import CoreML
import Accelerate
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

final class UpdateNotice: NSObject, UNUserNotificationCenterDelegate {
    static let shared = UpdateNotice()
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner,.sound])
    }
    @MainActor private var scheduling = false
    @MainActor func schedule() async {
        guard !scheduling else { return }
        scheduling = true
        defer { scheduling = false }
        let defaults = UserDefaults.standard
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let bundle = Bundle.main
        let build = bundle.object(forInfoDictionaryKey:"CFBundleVersion") as? String ?? "9"
        let stamp = build + "-" + bundle.bundleURL.deletingLastPathComponent().lastPathComponent
        let id = "RazSwipe.update"
        if defaults.string(forKey:"install081") != stamp {
            let created = try? bundle.bundleURL.resourceValues(forKeys:[.creationDateKey]).creationDate
            let now = Date()
            let installed = created.flatMap { $0 <= now && now.timeIntervalSince($0) < 160*3600 ? $0 : nil } ?? now
            defaults.set(installed.timeIntervalSince1970 + 576000,forKey:"noticeDue081")
            defaults.set(stamp,forKey:"install081")
            center.removePendingNotificationRequests(withIdentifiers:[id])
            center.removeDeliveredNotifications(withIdentifiers:[id])
        }
        let remaining = defaults.double(forKey:"noticeDue081") - Date().timeIntervalSince1970
        guard remaining > 0 else { return }
        do {
            let settings = await center.notificationSettings()
            if settings.authorizationStatus == .notDetermined {
                guard try await center.requestAuthorization(options:[.alert,.sound]) else { return }
            } else if settings.authorizationStatus == .denied { return }
            if await center.pendingNotificationRequests().contains(where: { $0.identifier == id }) { return }
            let content = UNMutableNotificationContent()
            content.title = "RazSwipe"
            content.body = "Обновите приложение!"
            content.sound = .default
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval:max(1,remaining),repeats:false)
            try await center.add(UNNotificationRequest(identifier:id,content:content,trigger:trigger))
            trace("update reminder scheduled")
        } catch { failure("notification",error) }
    }
}

@main
struct RazSwipe: App {
    init() { _ = Diagnostics.shared; _ = ScannerStore.shared; _ = GroupShelf.shared }
    var body: some Scene { WindowGroup { Home() } }
}

struct Deck: Identifiable {
    let id = UUID()
    var title: String
    var photos: [PHAsset]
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

struct YearSection: Identifiable {
    let id:String
    let summary:Deck
    let months:[Deck]
    static func sections(_ dates:[Deck]) -> [YearSection] {
        let groups = Dictionary(grouping:dates) { String($0.key.dropFirst().prefix(4)) }
        return groups.keys.sorted(by:>).map { year in
            let rows = (groups[year] ?? []).sorted { $0.key > $1.key }
            let remaining = rows.flatMap { $0.photos }
            let title = year == "0000" ? "Без даты" : year
            let deck = Deck(title:title,photos:remaining,done:rows.reduce(0) { $0 + $1.done },
                            cover:remaining.first ?? rows.first?.cover,key:"y"+year)
            return YearSection(id:year,summary:deck,months:rows)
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
enum ScanImage {
    static func read(_ asset: PHAsset,_ background: Bool,_ target:CGFloat = 448) -> UIImage? {
        var image: UIImage?
        var cloud = false
        var code = "none"
        let network = !background && UserDefaults.standard.bool(forKey:"scanCloud1")
        for attempt in 0..<(network ? 3 : 2) {
            if Task.isCancelled { return nil }
            let opts = PHImageRequestOptions()
            opts.isSynchronous = true
            opts.isNetworkAccessAllowed = attempt == 2
            opts.deliveryMode = attempt == 1 ? .fastFormat : .highQualityFormat
            opts.resizeMode = .fast
            let side: CGFloat = attempt == 1 ? 256 : target
            PHImageManager.default().requestImage(for:asset,targetSize:CGSize(width:side,height:side),contentMode:.aspectFit,options:opts) { value,info in
                image = value
                if info?[PHImageResultIsInCloudKey] as? Bool == true { cloud = true }
                if let e = info?[PHImageErrorKey] as? NSError { code = "\(e.domain)/\(e.code)" }
            }
            if image?.cgImage != nil {
                if attempt > 0 { trace("thumbnail recovered attempt=\(attempt) cloud=\(cloud)") }
                return image
            }
        }
        trace("thumbnail unavailable type=\(asset.mediaType.rawValue) cloud=\(cloud) network=\(network) error=\(code) bg=\(background)")
        return nil
    }
}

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
    static func classify(_ asset: PHAsset, background: Bool, position:Int, previous: Int?, visionFailed: inout Bool) -> Finding? {
        guard let image = ScanImage.read(asset, background), let cg = image.cgImage else { return nil }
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
                for (stage,request) in zip(["faces","pets"],[faces,pets] as [VNRequest]) {
                    do { try handler.perform([request]) }
                    catch {
                        failure("vision stage=\(stage) item=\(position) cpu=true ms=\(Int(Date().timeIntervalSince(started)*1000))",error)
                        visionFailed = true
                        return nil
                    }
                }
            } else if previous != nil { try handler.perform([tags]) } else { try handler.perform([faces,pets,tags]) }
        } catch { failure("vision combined item=\(position) cpu=false",error); visionFailed = true; return nil }
        let count = faces.results?.count ?? 0
        var mask = count > 1 ? Subject.group.rawValue : (count == 1 ? Subject.person.rawValue : 0)
        if !background, let previous { mask = previous & ~16 }
        for observation in pets.results ?? [] {
            guard let label = observation.labels.first, label.confidence >= 0.55 else { continue }
            if label.identifier.lowercased() == "cat" { mask |= Subject.cat.rawValue }
            if label.identifier.lowercased() == "dog" { mask |= Subject.dog.rawValue }
        }
        let labels = (tags.results ?? []).prefix(18).filter { $0.confidence > 0.12 }.map(\.identifier)
        var words = Vocabulary.keywords(labels, mask)
        if !background && (labels.isEmpty || labels.contains(where: { ["text","document","paper","receipt"].contains($0) }) || asset.mediaSubtypes.contains(.photoScreenshot)) {
            let text = VNRecognizeTextRequest()
            text.recognitionLevel = .accurate
            text.recognitionLanguages = ["ru-RU","en-US"]
            text.usesLanguageCorrection = false
            cpuIfNeeded(text,background)
            do { try handler.perform([text]) } catch { failure("ocr item=\(position) bg=\(background)",error) }
            let lines = (text.results ?? []).prefix(14).compactMap { $0.topCandidates(1).first?.string }
            words += " " + Vocabulary.normalize(String(lines.joined(separator:" ").prefix(480)))
        }
        return Finding(mask: background ? mask | 16 : mask, words: "v2 " + words, modified: asset.modificationDate?.timeIntervalSince1970 ?? 0)
    }
}


struct Finding: Codable {
    var faces: String? = nil
    let mask: Int
    let words: String
    let modified: Double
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
    static let map: [String:String] = {
        var table = [String:String]()
        func add(_ key:String,_ values:String) {
            for word in key.split(separator:" ") { table[String(word)] = values }
        }
        add("car automobile sedan suv motorcar","машина машины машин автомобиль автомобили авто транспорт")
        add("vehicle transport","транспорт")
        add("truck lorry","грузовик грузовики транспорт")
        add("bus","автобус автобусы транспорт")
        add("taxi cab","такси транспорт машина машины")
        add("city cityscape urban downtown skyline town","город города городской")
        add("street road","улица улицы дорога дороги")
        add("building architecture skyscraper","здание здания архитектура")
        add("sea ocean","море океан")
        add("beach coastline shore seaside","пляж берег")
        add("lake","озеро вода"); add("water","вода"); add("river","река вода")
        add("waterfall","водопад вода")
        add("forest woods","лес природа"); add("tree trees","дерево деревья природа")
        add("landscape outdoors nature","природа пейзаж"); add("mountain mountains","горы гора природа")
        add("park","парк"); add("flower blossom flowers","цветы цветок"); add("plant","растение растения")
        add("food meal dish fruit pizza cake dessert","еда продукты блюда")
        add("restaurant","ресторан"); add("sky","небо"); add("cloud clouds","облака")
        add("sunset","закат"); add("sunrise","рассвет"); add("snow","снег зима")
        add("ice","лед"); add("winter","зима"); add("bicycle bike","велосипед")
        add("motorcycle","мотоцикл"); add("bird","птица птицы")
        add("document paper","документы документ"); add("text","текст"); add("receipt","чек чеки")
        add("book","книга книги"); add("computer laptop","компьютер ноутбук")
        add("phone cellphone smartphone","телефон"); add("train","поезд поезда")
        add("airplane aircraft","самолет самолеты"); add("airport","аэропорт")
        add("people person human","человек люди"); add("portrait","портрет"); add("selfie","селфи")
        add("cat kitten feline","кошки кошка кот коты котенок животные")
        add("dog puppy canine","собаки собака пес щенок животные")
        add("cat kitten feline","кошки кошка кот коты котенок кошку кота животные")
        add("dog puppy canine","собаки собака пес щенок собаку животные")
        add("motorcar automobile car sedan suv","машина машины машин машину автомобиль автомобили авто транспорт")
        add("motorbike","мотоцикл мото транспорт")
        add("reptile lizard gecko","ящерица рептилия рептилии геккон")
        add("sneaker shoe footwear","обувь кроссовки")
        add("sun","солнце"); add("moon","луна"); add("rain rainbow","дождь")
        add("rainbow","радуга"); add("night nighttime","ночь")
        add("flower flowers blossom","цветы цветок цветов")
        add("bridge","мост"); add("building","дом дома здание здания архитектура")
        add("money banknote","деньги"); add("game gaming","игра игры")
        add("horse","лошадь лошади"); add("fish","рыба рыбы"); add("boat ship","лодка корабль")
        add("screen screenshot","скриншот скриншоты"); add("pizza","пицца еда")
        add("guitar","гитара"); add("concert","концерт"); add("stadium","стадион")
        return table
    }()
    static func keywords(_ tags:[String],_ bits:Int) -> String {
        var words = normalize(tags.joined(separator:" "))
        if bits & 3 != 0 { words += " people лицо лица" }
        if bits & 4 != 0 { words += " cat" }
        if bits & 8 != 0 { words += " dog" }
        let extra = Set(words.split(separator:" ").compactMap { map[String($0)] })
        return words + " " + extra.sorted().joined(separator:" ")
    }
    static func cleaned(_ raw:String) -> String {
        if raw.hasPrefix("v2 ") { return String(raw.dropFirst(3)) }
        if !raw.contains(" ") { return raw }
        var rest = raw
        var changed = false
        for (_,legacy) in dictionary {
            if let range = rest.range(of:" "+legacy,options:.literal) { rest.removeSubrange(range); changed = true }
        }
        guard changed else { return raw }
        let parts = rest.split(separator:" ")
        let tags = parts.prefix { $0.allSatisfy { $0.isASCII } || $0 == "лицо" || $0 == "лица" }
        return keywords(tags.map(String.init),0) + " " + parts.dropFirst(tags.count).joined(separator:" ")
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
    var cache = [String:(String,String)]()
    var hits = [String:IndexSet]()
    var subjects = [Int:IndexSet]()
    var positions = [String:Int]()
    var terms = [(String,[String])]()
    var albums = [String:String]()
    var base = [String:String]()
    func reset(_ source: [PHAsset], _ catalog: LibraryIndex, _ names: [String:String], _ queries: [String]) {
        hits.removeAll()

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
            if catalog.types[id] == .screenshot { words += " скриншот снимок экрана" }
            if item.mediaSubtypes.contains(.photoLive) { words += " live живое" }
            if let date = item.creationDate {
                let c = Calendar.current.dateComponents([.year,.month],from:date)
                if let year = c.year, let month = c.month, (1...12).contains(month) {
                    words += " " + String(year) + " " + ["январь","февраль","март","апрель","май","июнь","июль","август","сентябрь","октябрь","ноябрь","декабрь"][month-1]
                }
            }
            base[id] = words
        }
    }
    func update(_ id: String, _ entry: Finding?) {
        guard let i = positions[id] else { return }
        for subject in Subject.allCases {
            if (entry?.mask ?? 0) & subject.rawValue != 0 { subjects[subject.rawValue,default:IndexSet()].insert(i) }
            else { subjects[subject.rawValue]?.remove(i) }
        }
        guard !terms.isEmpty else { return }
        let raw = entry?.words ?? ""
        if cache[id]?.0 != raw { cache[id] = (raw,Vocabulary.cleaned(raw)) }
        let words = " " + (cache[id]?.1 ?? "") + " " + (base[id] ?? "") + " "
        for (term,parts) in terms {
            if !parts.isEmpty && parts.allSatisfy({ words.contains(" " + $0 + " ") }) { hits[term,default:IndexSet()].insert(i) }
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
    @Published var remainingTags = 0
    @Published var missed = 0
    var units: Int { max(0,2*count-remainingTags) }
    func checkpoint() {
        trace("protected data unavailable running=\(running) count=\(count) pending=\(remainingTags)")
        guard running else { return }
        generation = UUID()
        worker?.cancel()
        resume = true
        finish(true)
    }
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
                        task.setTaskCompleted(success: !self.running)
                        return
                    }
                    self.systemTask = true
                    self.continuous = job
                    job.progress.totalUnitCount = Int64(max(1,2*self.total+1))
                    job.progress.completedUnitCount = Int64(self.units + 2*self.missed)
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
        if success && !resume && missed == 0, #available(iOS 26.0,*), let job = continuous as? BGContinuedProcessingTask { job.progress.completedUnitCount = job.progress.totalUnitCount }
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
        finish(!automatic)
    }
    func start(_ assets: [PHAsset]) {
        guard !running, !assets.isEmpty else { return }
        guard UIApplication.shared.isProtectedDataAvailable else { resume = true; return }
        let token = UUID()
        generation = token
        paused = false
        total = assets.count
        missed = 0
        let todo = assets.filter { entries[$0.localIdentifier] == nil || entries[$0.localIdentifier]?.modified != ($0.modificationDate?.timeIntervalSince1970 ?? 0) }
        let pending = assets.filter { ((entries[$0.localIdentifier]?.mask ?? 0) & 16) != 0 && entries[$0.localIdentifier]?.modified == ($0.modificationDate?.timeIntervalSince1970 ?? 0) }
        remainingTags = pending.count
        let masks = Dictionary(pending.map { ($0.localIdentifier,entries[$0.localIdentifier]?.mask ?? 16) }, uniquingKeysWith: { first,_ in first })
        count = total - todo.count
        trace("scan start total=\(total) cached=\(count)")
        resume = !todo.isEmpty || !pending.isEmpty
        guard resume else { return }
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
            var delayed = pending
            var partial = masks
            var newSinceTags = 0
            var i = 0
            var lastLeft = todo.count
            while i < todo.count || !delayed.isEmpty {
                let active = await MainActor.run { UIApplication.shared.applicationState == .active }
                if Task.isCancelled { return }
                let filling = active && !delayed.isEmpty && (i == todo.count || newSinceTags >= 3)
                if !filling && i == todo.count { break }
                let asset = filling ? delayed.removeLast() : todo[i]
                if !filling { i += 1; newSinceTags += 1 } else { newSinceTags = 0 }
                lastLeft = todo.count-i
                if Task.isCancelled { return }
                var retry = 0
                while !Task.isCancelled {
                    let state = await MainActor.run { UIApplication.shared.applicationState.rawValue }
                    if state == UIApplication.State.inactive.rawValue && retry == 0 {
                        try? await Task.sleep(nanoseconds:500_000_000)
                    }
                    let bg = await MainActor.run { UIApplication.shared.applicationState != .active }
                    if bg && filling { delayed.append(asset); break }
                    var failed = false
                    if let result = autoreleasepool(invoking: { Subject.classify(asset,background:bg,position:i,previous:partial[asset.localIdentifier],visionFailed:&failed) }) {
                        batch[asset.localIdentifier] = result
                        if result.mask & 16 != 0 { delayed.append(asset); partial[asset.localIdentifier] = result.mask } else { partial.removeValue(forKey:asset.localIdentifier) }
                        if retry > 0 { trace("vision recovered item=\(i) retries=\(retry)") }
                        break
                    }
                    if !failed || !bg { if !filling { skipped += 1 }; break }
                    let ok = ScanDB.shared.save(batch)
                    await self?.publish(batch,token,lastLeft + 1,skipped,ok,partial.count)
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
                let final = i == todo.count && (delayed.isEmpty || !active)
                if final || batch.count >= 96 || Date().timeIntervalSince(last) > 1.2 || (i == 1 && !filling) {
                    let ok = ScanDB.shared.save(batch)
                    await self?.publish(batch,token,lastLeft,skipped,ok,partial.count)
                    batch = [:]
                    last = Date()
                }
            }
            if !batch.isEmpty { let ok = ScanDB.shared.save(batch); await self?.publish(batch,token,lastLeft,skipped,ok,partial.count); batch = [:] }
            await self?.completed(token,partial.count)
        }
    }
    func suspendScan(_ token: UUID) {
        guard token == generation else { return }
        stop(automatic:true)
        if UIApplication.shared.applicationState == .active { paused = true; resume = false }
    }
    func publish(_ data: [String:Finding], _ token: UUID, _ left: Int, _ unavailable: Int, _ ok: Bool, _ pending: Int) {
        guard generation == token else { return }
        if !ok { storageError = true }
        for (id,finding) in data { entries[id] = finding }
        count = total - left - unavailable
        remainingTags = pending
        missed = unavailable
        trace("scan \(count)/\(total) missing=\(missed) pending=\(pending) protected=\(UIApplication.shared.isProtectedDataAvailable) batch=\(data.count) db=\(ok)")
        if !data.isEmpty { updates.send(data) }
        if #available(iOS 26.0, *), let job = continuous as? BGContinuedProcessingTask {
            job.progress.completedUnitCount = Int64(units + 2*missed)
            job.updateTitle("RazSwipe",subtitle: missed > 0 ? "Проверено \(count+missed)/\(total) · Пропущено \(missed)" : "Проверено \(count)/\(total) · Метки \(count-remainingTags)")
        }
    }
    func completed(_ token: UUID,_ deferred: Int) {
        if generation == token { trace("scan complete deferred=\(deferred)"); resume = deferred > 0; finish(true) }
    }
}


final class Diagnostics: ObservableObject {
    static let shared = Diagnostics()
    private let lock = NSLock()
    private var writer: FileHandle?
    private let sessionKey = "diagnostics.activeFile11"
    private var savedName:String? { UserDefaults.standard.string(forKey:sessionKey) }
    private let clock = ISO8601DateFormatter()
    private let folder = FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("Diagnostics")
    @Published private(set) var active = false
    @Published private(set) var files = [URL]()
    @Published var warning = ""
    private init() {
        clock.formatOptions = [.withInternetDateTime,.withFractionalSeconds]
        try? FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        active = savedName != nil
        resumeFile()
        refresh()
    }
    func resumeFile() {
        guard active, let name = savedName, name.hasPrefix("RazSwipe-"), name.hasSuffix(".txt"), !name.contains("/") else { return }
        lock.lock()
        guard writer == nil else { lock.unlock(); return }
        do {
            let url = folder.appendingPathComponent(name)
            if !FileManager.default.fileExists(atPath:url.path) { try Data().write(to:url,options:.withoutOverwriting) }
            let file = try FileHandle(forWritingTo:url)
            try file.seekToEnd()
            writer = file
            lock.unlock()
            if !warning.isEmpty { warning = "" }
            write("RESUME RazSwipe 1.1")
        } catch {
            lock.unlock()
            warning = "Запись приостановлена. Проверьте свободное место и разблокируйте устройство."
        }
    }
    private func refresh() {
        files = ((try? FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "txt" && $0.lastPathComponent != savedName }.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }
    @MainActor func start() {
        guard !active else { return }
        warning = ""
        let name = "RazSwipe-1.1-" + clock.string(from:Date()).replacingOccurrences(of:":",with:"-") + ".txt"
        let url = folder.appendingPathComponent(name)
        do {
            try Data().write(to:url,options:.withoutOverwriting)
            let file = try FileHandle(forWritingTo:url)
            lock.lock()
            writer = file
            lock.unlock()
            UserDefaults.standard.set(name,forKey:sessionKey)
            active = true
            write("START RazSwipe 1.1 iOS \(UIDevice.current.systemVersion)")
            write("environment cores=\(ProcessInfo.processInfo.activeProcessorCount) thermal=\(ProcessInfo.processInfo.thermalState.rawValue) lowPower=\(ProcessInfo.processInfo.isLowPowerModeEnabled)")
            let scan = ScannerStore.shared
            write(GroupShelf.shared.summary)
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
                guard self.active else { return }
                self.warning = "Запись прервана. Проверьте свободное место."
                self.refresh()
            }
        }
    }
    @MainActor func stop() {
        write(GroupShelf.shared.summary)
        write("STOP")
        lock.lock()
        let file = writer
        writer = nil
        lock.unlock()
        try? file?.synchronize()
        try? file?.close()
        UserDefaults.standard.removeObject(forKey:sessionKey)
        warning = ""
        active = false
        refresh()
    }
    func remove(_ url: URL) {
        guard files.contains(url), url.lastPathComponent != savedName else { return }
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
        footer: { Text("Записываются события RazSwipe, время, счётчики и коды ошибок. Без фото, имён и текста поиска. Запись возобновляется при запуске до ручного отключения. После остановки нажмите файл и выберите «Сохранить в Файлы».") }
    }
}

final class Preferences: ObservableObject {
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
    var allMedia = Deck(title: "Вся медиатека", photos: [])
    var assetsByID = [String:PHAsset]()
    var types = [String: Kind]()
    var categories = [Deck]()
    var albums = [PHAssetCollection]()
    var membership = [String: Set<String>]()
    var tiles = [Deck]()
    init() {}
    init(_ photos: [PHAsset], options: PHFetchOptions) {
        assetsByID = Dictionary(photos.map { ($0.localIdentifier,$0) },uniquingKeysWith:{a,_ in a})
        history = History(photos)
        allMedia = history.make("all", "Вся медиатека", photos)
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
    var historyChanged = false
    var libraryEdited = false
    let stream = PassthroughSubject<Deck,Never>()
    func send(_ value: Deck) { stream.send(value) }
}

struct NamedGroup: Codable, Identifiable {
    var id = UUID()
    var name:String
    var pet:Bool
    var examples = [String]()
    var scores = [String:Float]()
    var dates = [String:Double]()
    var hidden = Set<String>()
    var signature = ""
    var linked:[String]?
    var strict = false
    var threshold:Float { strict ? 0.63 : 0.52 }
    var selected:[String] {
        let ranked = scores.filter { $0.value >= threshold && !hidden.contains($0.key) }.sorted { $0.value > $1.value }.map(\.key)
        let priority = Set(ranked)
        return ranked + (linked ?? []).filter { !hidden.contains($0) && !priority.contains($0) && !examples.contains($0) }
    }
}

final class FaceCache: @unchecked Sendable {
    static let shared = FaceCache()
    private var db:OpaquePointer?
    private let lock = NSLock()
    private let copy = unsafeBitCast(-1,to:sqlite3_destructor_type.self)
    private init() {
        var folder = FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("LocalSFace",isDirectory:true)
        do {
            try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.protectionKey:FileProtectionType.completeUntilFirstUserAuthentication])
            var values = URLResourceValues(); values.isExcludedFromBackup = true
            try folder.setResourceValues(values)
        } catch { failure("face directory",error); return }
        guard sqlite3_open(folder.appendingPathComponent("embeddings1.sqlite").path,&db)==SQLITE_OK else { trace("ERROR face db open"); return }
        sqlite3_exec(db,"PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL; CREATE TABLE IF NOT EXISTS faces(id TEXT PRIMARY KEY,stamp REAL NOT NULL,vec BLOB NOT NULL);",nil,nil,nil)
    }
    func read(_ id:String,_ stamp:Double) -> [[Float]]? {
        lock.lock(); defer { lock.unlock() }
        var stmt:OpaquePointer?
        guard let db, sqlite3_prepare_v2(db,"SELECT vec FROM faces WHERE id=? AND stamp=?",-1,&stmt,nil)==SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt,1,id,-1,copy); sqlite3_bind_double(stmt,2,stamp)
        guard sqlite3_step(stmt)==SQLITE_ROW else { return nil }
        let bytes = Int(sqlite3_column_bytes(stmt,0))
        if bytes == 0 { return [] }
        guard bytes%512 == 0,bytes <= 32*512,let ptr = sqlite3_column_blob(stmt,0) else { return nil }
        var result = [[Float]]()
        for i in 0..<(bytes/512) {
            var f = [Float](repeating:0,count:128)
            f.withUnsafeMutableBytes { $0.copyMemory(from:UnsafeRawBufferPointer(start:ptr.advanced(by:i*512),count:512)) }
            result.append(f)
        }
        return result
    }
    func put(_ id:String,_ stamp:Double,_ faces:[[Float]]) {
        lock.lock(); defer { lock.unlock() }
        var stmt:OpaquePointer?
        guard let db, sqlite3_prepare_v2(db,"INSERT OR REPLACE INTO faces VALUES(?,?,?)",-1,&stmt,nil)==SQLITE_OK else { trace("ERROR face cache unavailable"); return }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt,1,id,-1,copy); sqlite3_bind_double(stmt,2,stamp)
        if faces.isEmpty { sqlite3_bind_zeroblob(stmt,3,0) }
        else {
            let floats = faces.flatMap { $0 }
            _ = floats.withUnsafeBytes { sqlite3_bind_blob(stmt,3,$0.baseAddress,Int32($0.count),copy) }
        }
        if sqlite3_step(stmt) != SQLITE_DONE { trace("ERROR face cache write code=\(sqlite3_errcode(db))") }
    }
    func prune(_ live:Set<String>) {
        lock.lock(); defer { lock.unlock() }
        var stmt:OpaquePointer?
        guard let db,sqlite3_prepare_v2(db,"SELECT id FROM faces",-1,&stmt,nil)==SQLITE_OK else { return }
        var stale = [String]()
        while sqlite3_step(stmt)==SQLITE_ROW {
            let id = String(cString:sqlite3_column_text(stmt,0))
            if !live.contains(id) { stale.append(id) }
        }
        sqlite3_finalize(stmt)
        guard !stale.isEmpty,sqlite3_prepare_v2(db,"DELETE FROM faces WHERE id=?",-1,&stmt,nil)==SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        for id in stale { sqlite3_reset(stmt); sqlite3_bind_text(stmt,1,id,-1,copy); sqlite3_step(stmt) }
    }
}

struct FaceClusters {
    var centers = [[Float]]()
    var ids = [[String]]()
    mutating func add(_ id:String,_ faces:[[Float]]) {
        for face in faces {
            var top:Float = 0.56
            var best:Int?
            for i in centers.indices {
                let score = vDSP.dot(face,centers[i])
                if score > top { top = score; best = i }
            }
            if let best {
                if ids[best].last != id { ids[best].append(id) }
            } else if faces.count == 1 && centers.count < 1500 {
                centers.append(face); ids.append([id])
            }
        }
    }
    func results(_ known:Set<String>) -> [[String]] {
        ids.filter { $0.count >= 2 && !known.contains($0[0]) }.sorted { $0.count > $1.count }
    }
}
struct FaceWork: @unchecked Sendable {
    let pos:Int
    let asset:PHAsset
    let vectors:[[Float]]?
    let cached:Bool
    static func run(_ index:Int,_ a:PHAsset,_ bg:Bool) -> FaceWork {
        let id = a.localIdentifier, stamp = a.modificationDate?.timeIntervalSince1970 ?? 0
        if let v = FaceCache.shared.read(id,stamp) { return FaceWork(pos:index,asset:a,vectors:v,cached:true) }
        let v = autoreleasepool { LocalFaces.features(a,bg) }
        if let v { FaceCache.shared.put(id,stamp,v) }
        return FaceWork(pos:index,asset:a,vectors:v,cached:false)
    }
}

enum LocalFaces {
    static func features(_ asset:PHAsset,_ bg:Bool) -> [[Float]]? {
        guard let detector = Bundle.main.path(forResource:"detect",ofType:"onnx"),
              let model = Bundle.main.path(forResource:"face",ofType:"onnx"),
              let photo = ScanImage.read(asset,bg,640) else { return nil }
        let scale:CGFloat = 640 / max(photo.size.width,photo.size.height,1)
        let w = max(1,Int((photo.size.width*scale).rounded()))
        let h = max(1,Int((photo.size.height*scale).rounded()))
        var bytes = [UInt8](repeating:0,count:w*h*4)
        let ok = bytes.withUnsafeMutableBytes { raw -> Bool in
            guard let c = CGContext(data:raw.baseAddress,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
            c.translateBy(x:0,y:CGFloat(h))
            c.scaleBy(x:1,y:-1)
            UIGraphicsPushContext(c)
            photo.draw(in:CGRect(x:0,y:0,width:w,height:h))
            UIGraphicsPopContext()
            return true
        }
        guard ok else { return nil }
        var values = [Float](repeating:0,count:128*32)
        let count = RSFaces(detector,model,bytes,Int32(w),Int32(h),&values,32)
        guard count >= 0 else { trace("ERROR SFace inference code=\(count)"); return nil }
        return (0..<Int(count)).map { Array(values[($0*128)..<($0*128+128)]) }
    }
    static func similarity(_ faces:[[Float]],_ samples:[[Float]]) -> Float {
        var best:Float = -1
        for f in faces {
            for s in samples {
                var value:Float = 0
                for i in 0..<128 { value += f[i]*s[i] }
                best = max(best,value)
            }
        }
        return best
    }
}
@MainActor final class GroupShelf:ObservableObject {
    static let shared = GroupShelf()
    private(set) var tileRevision = 0
    @Published var groups = [NamedGroup]() { didSet { tileRevision &+= 1 } }
    @Published var active:UUID?
    @Published var lastID:UUID?
    private var started = Date()
    private var finishedAt = Date()
    private var runID = ""
    private var report = ""
    var summary:String {
        let group = groups.first { $0.id == lastID }
        let hits = group?.selected.count ?? clusters.count
        return "SFace \(report) run=\(runID) active=\(active != nil) checked=\(progress)/\(total) matches=\(hits) background=\(granted) elapsed=\(Int((active == nil ? finishedAt : Date()).timeIntervalSince(started)))s"
    }
    @Published var message = ""
    @Published var warning = ""
    @Published var progress = 0
    @Published var total = 0
    @Published var granted = false
    private var worker:Task<Void,Never>?
    private var token = UUID()
    private var identifier = "com.ramslolx.razswipe.faces"
    private var registered = false
    private var system:BGTask?
    private var pausedID:UUID? {
        get { UserDefaults.standard.string(forKey:"pendingFace3").flatMap { UUID(uuidString:$0) } }
        set { UserDefaults.standard.set(newValue?.uuidString,forKey:"pendingFace3") }
    }

    static let indexID = UUID(uuidString:"72617A53-7769-7065-0000-000000000004")!
    @Published var clusters = [[String]]() { didSet { tileRevision &+= 1 } }
    private let clusterFile = FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("clusters4.plist")
    private let nightKey = "com.ramslolx.razswipe.night"
    private var night:BGProcessingTask?
    private var nightRegistered = false
    
    func setupNight() {
        if let d = try? Data(contentsOf:clusterFile), let c = try? PropertyListDecoder().decode([[String]].self,from:d) { clusters = c }
        nightRegistered = BGTaskScheduler.shared.register(forTaskWithIdentifier:nightKey,using:.main) { task in
            Task { @MainActor in
                guard let job = task as? BGProcessingTask else { task.setTaskCompleted(success:false); return }
                self.scheduleNight()
                let auth = PHPhotoLibrary.authorizationStatus(for:.readWrite)
                guard self.active == nil, self.nightly, auth == .authorized || auth == .limited else { job.setTaskCompleted(success:true); return }
                self.night = job
                job.expirationHandler = { Task { @MainActor in
                    guard self.night === job else { return }
                    if self.active != nil { self.pauseForSystem() } else { self.endNight(false) }
                } }
                let assets = await Task.detached(priority:.utility) {
                    let all = PHAsset.fetchAssets(with:.image,options:nil)
                    var result = [PHAsset]()
                    all.enumerateObjects { a,_,_ in result.append(a) }
                    return result
                }.value
                guard self.night === job else { return }
                guard !assets.isEmpty,self.active == nil else { self.endNight(true); return }
                let id = self.pausedID ?? Self.indexID
                let valid = self.groups.contains { $0.id == id && !$0.examples.isEmpty }
                self.start(valid ? id : Self.indexID,assets)
            }
        }
        scheduleNight()
    }
    var nightly:Bool { UserDefaults.standard.bool(forKey:"nightFaces4") }
    func scheduleNight() {
        guard nightRegistered else { return }
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier:nightKey)
        guard nightly else { return }
        let req = BGProcessingTaskRequest(identifier:nightKey)
        req.requiresExternalPower = true
        req.requiresNetworkConnectivity = false
        let now = Date()
        req.earliestBeginDate = Calendar.current.nextDate(after:now,matching:DateComponents(hour:1,minute:0),matchingPolicy:.nextTime)
        do { try BGTaskScheduler.shared.submit(req); trace("SFace night scheduled") }
        catch { failure("night schedule",error) }
    }
    func endNight(_ ok:Bool) {
        night?.expirationHandler = nil
        night?.setTaskCompleted(success:ok)
        night = nil
    }
    func replaceClusters(_ key:UUID,_ result:[[String]]) {
        guard key == token else { return }
        trace("SFace clusters=\(result.count)")
        clusters = result
        do {
            try PropertyListEncoder().encode(result).write(to:clusterFile,options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication])
        } catch { failure("face clusters save",error) }
    }
    func completedScan(_ key:UUID,_ skipped:Int,_ summary:String) {
        guard key == token else { return }
        let shouldRetry = skipped > 0 && UIApplication.shared.applicationState != .active
        let id = active
        finish(key,summary)
        if shouldRetry {
            pausedID = id
            message = "Часть снимков недоступна. Продолжу после разблокировки."
            return
        }
        let notice = UNMutableNotificationContent()
        notice.title = "RazSwipe"
        notice.body = skipped == 0 ? "Поиск лиц завершён. Откройте «Люди и животные»." : "Обработка завершена. Пропущено снимков: \(skipped)."
        notice.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier:"faces4",content:notice,trigger:nil)) { error in
            if let error { failure("face notification",error) }
        }
    }

    private let file = FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("groupsB3.plist")
    private init() {
        setupNight()
        if FileManager.default.fileExists(atPath:file.path) {
            do { groups = try PropertyListDecoder().decode([NamedGroup].self,from:Data(contentsOf:file)) }
            catch { warning = "Не удалось открыть подборки"; failure("groups read",error) }
        }
        if #available(iOS 26.0,*) {
            let bundle = Bundle.main.bundleIdentifier ?? "com.ramslolx.razswipe"
            for key in Set([bundle + ".faces",identifier]).sorted(by:{ $0.hasPrefix(bundle+".") && !$1.hasPrefix(bundle+".") }) {
                registered = BGTaskScheduler.shared.register(forTaskWithIdentifier:key,using:.main) { task in
                    Task { @MainActor in
                        guard self.active != nil, let job = task as? BGContinuedProcessingTask else { task.setTaskCompleted(success:true); return }
                        self.system = job
                        self.granted = true
                        job.progress.totalUnitCount = Int64(max(1,self.total+1))
                        job.progress.completedUnitCount = Int64(self.progress)
                        job.expirationHandler = { Task { @MainActor in
                            if self.system === job { self.pauseForSystem() }
                        } }
                        trace("SFace background granted")
                    }
                }
                if registered { identifier = key; break }
            }
        }
    }
    func save() {
        do {
            try FileManager.default.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
            try PropertyListEncoder().encode(groups).write(to:file,options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication])
            warning = ""
        } catch { warning = "Подборки не сохранены"; failure("groups save",error) }
    }
    func stop(_ text:String = "Поиск на паузе") {
        pausedID = nil
        finishedAt = Date()
        trace(summary + " stop=" + text)
        token = UUID()
        worker?.cancel(); worker = nil
        if system == nil && registered { BGTaskScheduler.shared.cancel(taskRequestWithIdentifier:identifier) }
        system?.expirationHandler = nil
        system?.setTaskCompleted(success:true)
        endNight(true)
        system = nil; granted = false
        active = nil; message = text
        save()
    }
    func pauseForSystem() {
        guard let id = active else { return }
        trace("SFace checkpoint \(progress)/\(total)")
        stop(); pausedID = id
    }
    func resume(_ assets:[PHAsset]) {
        if let id = pausedID, UIApplication.shared.applicationState == .active, !assets.isEmpty, active == nil, UIApplication.shared.isProtectedDataAvailable {
            start(id,assets)
        }
    }
    func start(_ id:UUID,_ assets:[PHAsset]) {
        let indexing = id == Self.indexID
        let stub = NamedGroup(id:Self.indexID,name:"Неназванные люди",pet:false)
        guard active == nil, let group = indexing ? stub : groups.first(where:{$0.id == id}), !group.pet, indexing || !group.examples.isEmpty else { return }
        pausedID = id
        active = id; report = ""; lastID = id; started = Date(); runID = String(UUID().uuidString.prefix(8)); message = indexing ? "Собираю группы…" : "Проверяю образцы…"
        let key = UUID(); token = key
        let examples = Set(group.examples)
        let samples = assets.filter { examples.contains($0.localIdentifier) }
        let labels = ScannerStore.shared.entries
        var first = [PHAsset](), other = [PHAsset]()
        for a in assets where a.mediaType == .image && !examples.contains(a.localIdentifier) {
            if ((labels[a.localIdentifier]?.mask ?? 0) & 3) != 0 { first.append(a) }
            else { other.append(a) }
        }
        let candidates = first + other
        total = candidates.count; progress = 0
        if #available(iOS 26.0,*), registered, night == nil, UIApplication.shared.applicationState == .active {
            let req = BGContinuedProcessingTaskRequest(identifier:identifier,title:"RazSwipe",subtitle:"Поиск по лицу")
            req.strategy = .queue
            do { try BGTaskScheduler.shared.submit(req) } catch { failure("SFace background",error) }
        }
        trace("SFace start samples=\(samples.count) total=\(total) priority=\(first.count) night=\(night != nil)")
        let completeAccess = PHPhotoLibrary.authorizationStatus(for:.readWrite) == .authorized
        worker = Task.detached(priority:.utility) {
            if completeAccess && !assets.isEmpty { FaceCache.shared.prune(Set(assets.map(\.localIdentifier))) }
            var refs = [[Float]](), signature = ""
            let background = await MainActor.run { UIApplication.shared.applicationState != .active }
            for a in samples {
                guard !Task.isCancelled else { return }
                let vectors = FaceWork.run(0,a,background).vectors
                if let vectors, vectors.count == 1 {
                    refs.append(vectors[0])
                    signature += a.localIdentifier + String(a.modificationDate?.timeIntervalSince1970 ?? 0)
                } else { trace("WARN SFace sample rejected faces=\(vectors?.count ?? -1)") }
            }
            trace("SFace samples requested=\(group.examples.count) available=\(samples.count) valid=\(refs.count) threshold=\(group.threshold)")
            guard indexing || !refs.isEmpty else {
                if background { await self.suspendIfCurrent(key); await self.resume(assets) }
                else { await self.finish(key,"Нужен снимок с одним хорошо видимым лицом") }
                return
            }
            if !indexing { await self.prepare(key,signature,refs.count,group.examples.count) }
            var batch = [String:(Float,Double)]()
            var skipped = 0, cached = 0, empty = 0, multiple = 0, detected = 0, done = 0
            var last = Date()
            var bg = background
            var clusters = FaceClusters()
            var delayed = [PHAsset]()
            var pending = candidates
            for pass in 0...1 {
                if pass == 1 {
                    guard !delayed.isEmpty else { break }
                    let ready = await MainActor.run { UIApplication.shared.isProtectedDataAvailable && UIApplication.shared.applicationState == .active }
                    if !ready { break }
                    pending = delayed; delayed = []; bg = false
                }
                let source = pending
                await withTaskGroup(of:FaceWork.self) { jobs in
                    var cursor = 0, live = 0
                    while cursor < source.count || live > 0 {
                        if Task.isCancelled { jobs.cancelAll(); return }
                        let thermal = ProcessInfo.processInfo.thermalState
                        let hot = thermal == .serious || thermal == .critical
                        let capacity = hot || ProcessInfo.processInfo.isLowPowerModeEnabled ? 1 : 2
                        while cursor < source.count && live < capacity {
                            let n = cursor, a = source[n], backgroundMode = bg
                            jobs.addTask { FaceWork.run(n,a,backgroundMode) }
                            cursor += 1; live += 1
                        }
                        guard let item = await jobs.next() else { break }
                        live -= 1
                        let a = item.asset, identity = a.localIdentifier
                        if item.cached { cached += 1 }
                        if let faces = item.vectors {
                            if faces.isEmpty { empty += 1 }
                            if faces.count > 1 { multiple += 1 }
                            detected += faces.count
                            clusters.add(identity,faces)
                            if !indexing { batch[identity] = (LocalFaces.similarity(faces,refs),a.modificationDate?.timeIntervalSince1970 ?? 0) }
                            done += 1
                        } else if bg && pass == 0 { delayed.append(a) }
                        else { skipped += 1; done += 1 }
                        if !item.cached && hot { try? await Task.sleep(nanoseconds:thermal == .critical ? 800_000_000 : 100_000_000) }
                        if Date().timeIntervalSince(last) > 1.5 || batch.count >= 2048 {
                            await self.publish(key,batch,done,"cached=\(cached) noFace=\(empty) groupPhotos=\(multiple) faces=\(detected) errors=\(skipped) deferred=\(delayed.count)")
                            batch = [:]; last = Date()
                            bg = await MainActor.run { UIApplication.shared.applicationState != .active }
                        }
                    }
                }
                if Task.isCancelled { return }
            }
            let stats = "cached=\(cached) noFace=\(empty) groupPhotos=\(multiple) faces=\(detected) errors=\(skipped) deferred=\(delayed.count)"
            await self.publish(key,batch,done,stats)
            await self.replaceClusters(key,clusters.results([]))
            trace("SFace results total=\(candidates.count) \(stats)")
            if !delayed.isEmpty { await self.suspendIfCurrent(key); await self.resume(assets); return }
            await self.completedScan(key,skipped,"Завершено · из базы \(cached) · пропущено \(skipped)")
        }
    }
    func suspendIfCurrent(_ key:UUID) {
        if key == token { pauseForSystem() }
    }
    func prepare(_ key:UUID,_ signature:String,_ n:Int,_ count:Int) {
        guard token == key,let i = groups.firstIndex(where:{$0.id == active}) else { return }
        if groups[i].signature != signature { groups[i].scores = [:]; groups[i].signature = signature }
        groups[i].dates = [:]
        message = "Подходят образцы \(n) из \(count)"
    }
    private var checkpoint = Date()
    func publish(_ key:UUID,_ data:[String:(Float,Double)],_ count:Int,_ stats:String) {
        guard token == key else { return }
        report = stats
        if let i = groups.firstIndex(where:{$0.id == active}) {
        var g = groups[i]
        for (id,pair) in data {
            g.scores[id] = pair.0 >= 0.52 ? pair.0 : nil
        }
        groups[i] = g
        }
        progress = count
        if #available(iOS 26.0,*),let job = system as? BGContinuedProcessingTask {
            job.progress.completedUnitCount = Int64(count)
            job.updateTitle("RazSwipe",subtitle:"Лица · \(count * 100 / max(1,total))% · \(count)/\(total)")
        }
        if Date().timeIntervalSince(checkpoint)>20 {
            save(); checkpoint = Date(); trace(summary + " thermal=\(ProcessInfo.processInfo.thermalState.rawValue)")
        }
    }
    func finish(_ key:UUID,_ msg:String) {
        guard token == key else { return }
        trace("SFace finish \(msg)")
        if #available(iOS 26.0,*),let job = system as? BGContinuedProcessingTask { job.progress.completedUnitCount = job.progress.totalUnitCount }
        stop(msg)
    }
}


struct FaceMeter:View {
    let fraction:Double
    var body: some View {
        ZStack {
            Circle().fill(.ultraThinMaterial)
            Circle().stroke(Color.red.opacity(0.18),lineWidth:5)
            Circle().trim(from:0,to:min(1,max(0,fraction))).stroke(Color.red,style:StrokeStyle(lineWidth:5,lineCap:.round)).rotationEffect(.degrees(-90))
            Text("\(Int(fraction*100))%").font(.subheadline.bold()).monospacedDigit().foregroundStyle(.red)
        }.frame(width:64,height:64).animation(.easeOut(duration:0.35),value:fraction)
    }
}

enum TogetherMatcher {
    // Each selected identity must map to a distinct face in this frame.
    static func accepts(_ edges:[[Int]],_ count:Int) -> Bool {
        guard edges.count > 1, edges.count <= count, !edges.contains(where:{$0.isEmpty}) else { return false }
        var owner = Array(repeating:-1,count:count)
        func assign(_ person:Int,_ visited:inout Set<Int>) -> Bool {
            for face in edges[person] where visited.insert(face).inserted {
                let prior = owner[face]
                if prior == -1 || assign(prior,&visited) {
                    owner[face] = person
                    return true
                }
            }
            return false
        }
        for i in edges.indices {
            var visited = Set<Int>()
            if !assign(i,&visited) { return false }
        }
        return true
    }
}
enum PeopleAction { case name, delete, together }
final class PeopleSelection:ObservableObject {
    @Published var marked = Set<String>()
    @Published var busy = false
    var task:Task<Void,Never>?
    let actions = PassthroughSubject<PeopleAction,Never>()
    func clear() {
        task?.cancel(); task = nil; busy = false
        withAnimation(.easeOut(duration:0.18)) { marked = [] }
    }
}
struct PeopleBar:View {
    @ObservedObject var state:PeopleSelection
    var body:some View {
        if !state.marked.isEmpty {
            HStack(spacing:4) {
                Button { state.clear() } label: {
                    Image(systemName:"xmark.circle.fill").font(.title2).frame(width:44,height:48)
                }.accessibilityLabel("Отмена")
                if state.busy {
                    Spacer()
                    ProgressView("Ищу общие снимки…").font(.footnote)
                    Spacer()
                } else {
                    Button { state.actions.send(.name) } label: {
                        Text(state.marked.count == 1 ? "Переименовать" : "Объединить (\(state.marked.count))")
                            .font(.subheadline.bold()).lineLimit(1).minimumScaleFactor(0.75).frame(maxWidth:.infinity,minHeight:44)
                    }
                    if state.marked.count > 1 {
                        Button { state.actions.send(.together) } label: {
                            Label("Вместе",systemImage:"person.2").font(.subheadline.bold()).lineLimit(1).minimumScaleFactor(0.8)
                                .frame(minHeight:44)
                        }.padding(.horizontal,4)
                    }
                    Button(role:.destructive) { state.actions.send(.delete) } label: {
                        Image(systemName:"trash").frame(width:44,height:48)
                    }.accessibilityLabel("Удалить подборки")
                }
            }.padding(.horizontal,6).background(Color(uiColor:.secondarySystemBackground),in:RoundedRectangle(cornerRadius:18))
            .shadow(color:.black.opacity(0.12),radius:8,y:2).padding(.horizontal,12).padding(.vertical,4)
            .transition(.move(edge:.bottom).combined(with:.opacity))
        }
    }
}

struct FaceQuery {
    let ids:[String]
    let hidden:Set<String>
    let threshold:Float
    static func common(_ groups:[Self],_ photos:[PHAsset],_ lookup:[String:PHAsset]) -> ([PHAsset],Int,String) {
        let cache = FaceCache.shared
        var refs = [[[Float]]]()
        for group in groups {
            var samples = [[Float]]()
            for id in group.ids {
                if Task.isCancelled { return ([],0,"") }
                guard let asset = lookup[id] else { continue }
                if let vectors = FaceWork.run(0,asset,false).vectors, vectors.count == 1 { samples.append(vectors[0]) }
            }
            guard !samples.isEmpty else { return ([],0,"В одной из подборок нет доступного образца с одним лицом.") }
            refs.append(samples)
        }
        var result = [PHAsset](), skipped = 0
        for a in photos where a.mediaType == .image {
            if Task.isCancelled { return ([],skipped,"") }
            let id = a.localIdentifier
            guard let vectors = cache.read(id,a.modificationDate?.timeIntervalSince1970 ?? 0) else { skipped += 1; continue }
            if vectors.count < groups.count || groups.contains(where:{$0.hidden.contains(id)}) { continue }
            var edges = [[Int]]()
            for (p,g) in groups.enumerated() {
                let valid = vectors.indices.filter { j in
                    refs[p].contains { sample in vDSP.dot(sample,vectors[j]) >= g.threshold }
                }
                if valid.isEmpty { break }
                edges.append(valid)
            }
            if edges.count == groups.count && TogetherMatcher.accepts(edges,vectors.count) { result.append(a) }
        }
        return (result,skipped,"")
    }
}


final class HomeScrollMarker:UIView {
    weak var scroll:UIScrollView?
    var position:NSKeyValueObservation?
    var sizeChange:NSKeyValueObservation?
    var pending:CGFloat?
    static let key = "homeY5"
    private var latestY:CGFloat?
    private var flushPending = false
    private func persistPosition() {
        guard let y = latestY else { return }
        latestY = nil
        UserDefaults.standard.set(Double(y),forKey:Self.key)
    }
    private func remember(_ y:CGFloat) {
        latestY = y
        guard !flushPending else { return }
        flushPending = true
        DispatchQueue.main.asyncAfter(deadline:.now()+0.35) { [weak self] in
            self?.flushPending = false
            self?.persistPosition()
        }
    }
    func restore() {
        guard let view = scroll,let value = pending,view.bounds.height > 0 else { return }
        guard !view.isTracking && !view.isDragging && !view.isDecelerating else { pending = nil; return }
        let limit = max(0,view.contentSize.height + view.adjustedContentInset.bottom + view.adjustedContentInset.top - view.bounds.height)
        let y = min(value,limit)-view.adjustedContentInset.top
        if abs(view.contentOffset.y-y) > 1 { view.setContentOffset(CGPoint(x:0,y:y),animated:false) }
        if limit+1 >= value { pending = nil }
    }
    func connect() {
        guard window != nil else { return }
        var ancestor = superview
        while let parent = ancestor, !(parent is UIScrollView) { ancestor = parent.superview }
        guard let view = ancestor as? UIScrollView,view !== scroll else { return }
        scroll = view
        let saved = CGFloat(UserDefaults.standard.double(forKey:Self.key))
        pending = saved > 1 ? saved : nil
        position = view.observe(\.contentOffset,options:[.new]) { [weak self] view,_ in
            guard let self,view.isTracking || view.isDragging || view.isDecelerating else { return }
            self.pending = nil
            let y = max(0,view.contentOffset.y + view.adjustedContentInset.top)
            let limit = max(0,view.contentSize.height+view.adjustedContentInset.top+view.adjustedContentInset.bottom-view.bounds.height)
            let value = min(y,limit)
            self.remember(value)
        }
        sizeChange = view.observe(\.contentSize,options:[.new]) { [weak self] _,_ in
            DispatchQueue.main.async { self?.restore() }
        }
        DispatchQueue.main.async { [weak self] in self?.restore() }
    }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { DispatchQueue.main.async { [weak self] in self?.connect() } }
        else { persistPosition(); position = nil; sizeChange = nil; scroll = nil }
    }
}
struct RememberHome:UIViewRepresentable {
    func makeUIView(context:Context)->HomeScrollMarker { HomeScrollMarker() }
    func updateUIView(_ uiView:HomeScrollMarker,context:Context) {
        DispatchQueue.main.async { [weak uiView] in uiView?.connect(); uiView?.restore() }
    }
}
final class MediaChanges:NSObject,ObservableObject,PHPhotoLibraryChangeObserver {
    var started = false
    var watching = false
    var changed = false
    var current:PHFetchResult<PHAsset>?
    var incremental:[PHAsset]?
    let updates = PassthroughSubject<Void,Never>()
    func watch() {
        if !watching { watching = true; PHPhotoLibrary.shared().register(self) }
    }
    deinit { if watching { PHPhotoLibrary.shared().unregisterChangeObserver(self) } }
    func photoLibraryDidChange(_ change:PHChange) {
        DispatchQueue.main.async {
            guard let before = self.current, let delta = change.changeDetails(for:before) else { return }
            let after = delta.fetchResultAfterChanges
            if var items = self.incremental,delta.hasIncrementalChanges,!delta.hasMoves,items.count == before.count {
                for i in (delta.removedIndexes ?? IndexSet()).reversed() { items.remove(at:i) }
                for i in delta.insertedIndexes ?? IndexSet() { items.insert(after.object(at:i),at:i) }
                for i in delta.changedIndexes ?? IndexSet() where i < after.count && i < items.count { items[i] = after.object(at:i) }
                self.incremental = items.count == after.count ? items : nil
            } else { self.incremental = nil }
            self.current = after
            self.changed = true
            self.updates.send()
        }
    }
}

enum ReviewOutcome {
    static func cancelled(_ error:Error) -> Bool {
        let cause = error as NSError
        return cause.domain == "PHPhotosErrorDomain" && cause.code == 3072
    }
}

struct PersonRow: Identifiable {
    let id:String
    let ids:[String]
    static func build(_ clusters:[[String]], groups:[NamedGroup], ignored:Set<String>, exists:(String)->Bool) -> [PersonRow] {
        var excluded = ignored
        for group in groups where !group.pet {
            excluded.formUnion(group.examples)
            for (key,score) in group.scores where score >= group.threshold && !group.hidden.contains(key) { excluded.insert(key) }
            for key in group.linked ?? [] where !group.hidden.contains(key) { excluded.insert(key) }
        }
        return clusters.compactMap { ids in
            guard let seed = ids.first, !excluded.contains(seed), exists(seed) else { return nil }
            return PersonRow(id:seed,ids:ids)
        }
    }
}

struct GroupTiles: View {
    @ObservedObject var shelf = GroupShelf.shared
    let photos:[PHAsset]
    let index:LibraryIndex
    let feed:Feed
    let reload:()->Void
    @State private var selected:NamedGroup?
    @State private var preview:Deck?
    @State private var create = false
    @State private var name = ""
    @AppStorage("unnamedOpen5") private var expanded = false
    @ObservedObject var selectionState:PeopleSelection
    @State private var info = ""
    var marked:Set<String> { selectionState.marked }
    @State private var naming = false
    @State private var deleting = false
    var byID:[String:PHAsset] { index.assetsByID }
    @State private var visibleGroups = [PersonRow]()
    @AppStorage("nightFaces4") private var nightly = false
    @State private var ignored = Set(UserDefaults.standard.stringArray(forKey:"ignored4") ?? [])
    let columns = [GridItem(.flexible()),GridItem(.flexible())]
    var ratio:Double { min(0.99,Double(shelf.progress)/Double(max(1,shelf.total))) }
    func updateRows() {
        guard expanded else { visibleGroups = []; return }
        visibleGroups = PersonRow.build(shelf.clusters, groups:shelf.groups, ignored:ignored) { byID[$0] != nil }
    }
    func add(_ pet:Bool) {
        let n = name.trimmingCharacters(in:.whitespacesAndNewlines)
        let group = NamedGroup(name:n.isEmpty ? (pet ? "Питомец" : "Человек") : n,pet:pet)
        shelf.groups.append(group); shelf.save(); selected = group
    }
    func toggle(_ key:String) {
        guard !selectionState.busy else { return }
        UISelectionFeedbackGenerator().selectionChanged()
        withAnimation(.spring(response:0.26,dampingFraction:0.7)) {
            if !selectionState.marked.insert(key).inserted { selectionState.marked.remove(key) }
        }
        trace("group selection count=\(marked.count)")
    }
    func process(_ remove:Bool) {
        let gs = shelf.groups.filter { !$0.pet && marked.contains($0.id.uuidString) }
        let us = shelf.clusters.filter { marked.contains($0.first ?? "") }
        guard gs.count + us.count == marked.count else { info = "Список изменился. Выберите людей снова."; selectionState.clear(); return }
        if !remove, gs.count == 1, us.isEmpty, let old = gs.first, let i = shelf.groups.firstIndex(where:{$0.id == old.id}) {
            let newName = name.trimmingCharacters(in:.whitespacesAndNewlines)
            guard !newName.isEmpty else { return }
            shelf.groups[i].name = newName
            shelf.save(); selectionState.clear(); return
        }
        if let id = shelf.active,gs.contains(where:{$0.id == id}) { shelf.stop() }
        var merged = NamedGroup(name:name.trimmingCharacters(in:.whitespacesAndNewlines),pet:false)
        if merged.name.isEmpty { merged.name = gs.first?.name ?? "Человек" }
        var examples = [String]()
        var linked = Set<String>()
        for g in gs {
            examples += g.examples
            linked.formUnion(g.linked ?? [])
            merged.scores.merge(g.scores,uniquingKeysWith:max)
            merged.hidden.formUnion(g.hidden)
            if remove { ignored.formUnion(g.examples) }
        }
        for u in us {
            guard let seed = u.first else { continue }
            examples.append(seed)
            linked.formUnion(u.dropFirst())
            if remove { ignored.formUnion(u) }
        }
        var keys = Set<String>()
        merged.examples = examples.filter { keys.insert($0).inserted }
        merged.linked = Array(linked.subtracting(keys))
        for id in keys { merged.scores[id] = nil }
        shelf.groups.removeAll { !$0.pet && marked.contains($0.id.uuidString) }
        if !remove { shelf.groups.append(merged) }
        UserDefaults.standard.set(Array(ignored),forKey:"ignored4")
        trace("face groups delete=\(remove) count=\(marked.count)")
        shelf.save(); selectionState.clear()
    }
    func tile(_ key:String,_ title:String,_ cover:String?,_ running:Bool,_ pet:Bool,_ open:@escaping ()->Void) -> some View {
        Color.indigo.opacity(0.16).aspectRatio(1,contentMode:.fit)
            .overlay {
                if let cover,let a = byID[cover] { Cover(photo:a, compact:true).id(cover) }
                else { Image(systemName:pet ? "pawprint" : "person").font(.largeTitle) }
            }
            .overlay(alignment:.bottomLeading) {
                Text(title).lineLimit(1).bold().padding(10).frame(maxWidth:.infinity,alignment:.leading).foregroundStyle(.white).background(Color.black.opacity(0.64))
            }.overlay { if running { FaceMeter(fraction:ratio) } }
            .overlay(alignment:.topTrailing) {
                if !marked.isEmpty && !pet {
                    Image(systemName:marked.contains(key) ? "checkmark.circle.fill" : "circle")
                        .font(.title2).foregroundStyle(.white,.blue).padding(6).background(.black.opacity(0.35),in:Circle()).padding(6)
                }
            }.clipShape(RoundedRectangle(cornerRadius:20)).contentShape(Rectangle())
            .overlay { RoundedRectangle(cornerRadius:20).strokeBorder(Color.accentColor,lineWidth:marked.contains(key) ? 4 : 0) }
            .scaleEffect(marked.contains(key) ? 0.94 : 1)
            .animation(.spring(response:0.25,dampingFraction:0.68),value:marked.contains(key))
            .gesture(LongPressGesture(minimumDuration:0.32).exclusively(before:TapGesture()).onEnded { v in
                switch v {
                case .first: if !pet { toggle(key) }
                case .second: if marked.isEmpty { open() } else if !pet { toggle(key) }
                }
            }).accessibilityAddTraits(.isButton).accessibilityAction { if marked.isEmpty { open() } else if !pet { toggle(key) } }
    }

    func action(_ value:PeopleAction) {
        guard !marked.isEmpty,!selectionState.busy else { return }
        let named = shelf.groups.filter { !$0.pet && marked.contains($0.id.uuidString) }
        let unknown = shelf.clusters.filter { marked.contains($0.first ?? "") }
        guard named.count + unknown.count == marked.count else {
            selectionState.clear(); info = "Список людей изменился. Выберите их ещё раз."; return
        }
        switch value {
        case .name:
            name = named.first?.name ?? ""
            naming = true
        case .delete: deleting = true
        case .together:
            let queries = named.map { FaceQuery(ids:$0.examples,hidden:$0.hidden,threshold:$0.threshold) } +
                unknown.compactMap { ids in ids.first.map { FaceQuery(ids:[$0],hidden:[],threshold:0.56) } }
            let list = photos, table = byID
            selectionState.busy = true
            let job = Task.detached(priority:.userInitiated) { FaceQuery.common(queries,list,table) }
            selectionState.task = Task { @MainActor in
                let (hits,missing,problem) = await withTaskCancellationHandler(operation:{ await job.value },onCancel:{ job.cancel() })
                if Task.isCancelled { return }
                selectionState.busy = false
                selectionState.task = nil
                trace("together people=\(queries.count) matches=\(hits.count) unindexed=\(missing)")
                let tail = missing == 0 ? "" : " Ещё не проверено снимков: \(missing). Запустите «Найти людей» для обновления базы."
                if !problem.isEmpty { info = problem }
                else if hits.isEmpty { info = "Общих снимков в базе нет." + tail }
                else {
                    let title = missing == 0 ? "Вместе · \(queries.count)" : "Вместе · часть базы"
                    preview = Deck(title:title,photos:hits,key:"together")
                }
            }
        }
    }

    var discovery: some View {
        VStack {

            Button { expanded.toggle() } label: {
                HStack {
                    Label("Неназванные люди",systemImage:"person.2").bold()
                    Spacer()
                    if shelf.active == GroupShelf.indexID { FaceMeter(fraction:ratio) }
                    Image(systemName:expanded ? "chevron.up" : "chevron.down")
                }.frame(minHeight:48)
            }.buttonStyle(.plain)
            if expanded {
                Text("Удерживайте плитку и выберите людей. «Вместе» найдёт общие фотографии по базе лиц.").font(.caption).foregroundStyle(.secondary)
                if shelf.active == nil {
                    Button("Найти людей") { shelf.start(GroupShelf.indexID,photos) }.buttonStyle(.borderedProminent).disabled(photos.isEmpty)
                } else {
                    Button("Пауза · \(shelf.progress)/\(shelf.total)") { shelf.stop() }
                }
                Toggle("Ночью на зарядке",isOn:$nightly).font(.subheadline).onChange(of:nightly) { _ in shelf.scheduleNight() }
                if shelf.lastID == GroupShelf.indexID { Text(shelf.message).font(.caption) }
                LazyVGrid(columns:columns,spacing:12) {
                    ForEach(visibleGroups) { row in
                        tile(row.id,"Снимков · \(row.ids.count)",row.id,false,false) {
                            preview = Deck(title:"Без имени",photos:row.ids.compactMap { byID[$0] },key:"anonymous")
                        }
                    }
                }

            }
        }
    }
    var body:some View {
        VStack {
            if !shelf.warning.isEmpty { Text(shelf.warning).foregroundStyle(.red) }
            LazyVGrid(columns:columns,spacing:12) {
                ForEach(shelf.groups) { group in
                    tile(group.id.uuidString,group.name,group.examples.first,shelf.active == group.id,group.pet) { selected = group }
                }
                Button { name = ""; create = true } label: {
                    RoundedRectangle(cornerRadius:20).fill(Color.indigo.opacity(0.13)).aspectRatio(1,contentMode:.fit)
                        .overlay { VStack { Image(systemName:"plus").font(.largeTitle); Text("Альбом") } }
                }.disabled(!marked.isEmpty || (!shelf.warning.isEmpty && shelf.groups.isEmpty))
            }
            discovery
        }
        .onAppear { updateRows() }
        .onChange(of:expanded) { _ in updateRows() }
        .onChange(of:index.allMedia.id) { _ in updateRows() }
        .onChange(of:shelf.tileRevision) { _ in updateRows() }
        .onChange(of:ignored) { _ in updateRows() }
        .onReceive(selectionState.actions) { action($0) }
        .alert("Вместе",isPresented:Binding(get:{ !info.isEmpty },set:{ if !$0 { info = "" } })) { Button("OK") { info = "" } } message: { Text(info) }
        .alert("Новый альбом RazSwipe",isPresented:$create) {
            TextField("Имя",text:$name)
            Button("Человек · поиск по лицу") { add(false) }
            Button("Питомец · вручную") { add(true) }
            Button("Отмена",role:.cancel) {}
        }
        .alert(marked.count == 1 ? "Переименовать" : "Объединить людей",isPresented:$naming) {
            TextField("Имя",text:$name)
            Button("Сохранить") { process(false) }
            Button("Отмена",role:.cancel) {}
        }
        .alert("Удалить выбранные подборки? Снимки останутся в «Фото».",isPresented:$deleting) {
            Button("Удалить подборки",role:.destructive) { process(true) }
            Button("Отмена",role:.cancel) {}
        }
        .sheet(item:$selected,onDismiss:reload) { group in GroupDetail(id:group.id,photos:photos,index:index,feed:feed) }
        .fullScreenCover(item:$preview,onDismiss:reload) { Review(deck:$0,index:index,feed:feed) }
    }
}

struct GroupDetail: View {
    let id:UUID
    let photos:[PHAsset]
    let index:LibraryIndex
    let feed:Feed
    @Environment(\.dismiss) var dismiss
    @ObservedObject var shelf = GroupShelf.shared
    @State private var lookup = [String:PHAsset]()
    @State private var seen = Set<String>()
    @State private var picked = [PhotosPickerItem]()
    @State private var notice = ""
    @State private var name = ""
    @State private var rename = false
    @State private var remove = false
    @State private var found = false
    @State private var review:Deck?
    func edit(_ invalidate:Bool = false,_ change:(inout NamedGroup)->Void) {
        guard let i = shelf.groups.firstIndex(where:{$0.id == id}) else { return }
        var g = shelf.groups[i]
        change(&g)
        if invalidate { g.scores = [:]; g.dates = [:]; g.signature = "" }
        shelf.groups[i] = g; shelf.save()
    }
    func open(_ g:NamedGroup,_ list:[PHAsset],_ offset:Int = 0) {
        guard list.indices.contains(offset) else { return }
        review = Deck(title:g.name,photos:Array(list[offset...])+Array(list.prefix(offset)),key:"named"+id.uuidString)
    }
    func grid(_ g:NamedGroup,_ ids:[String],_ browsing:Bool) -> some View {
        let items = ids.compactMap { lookup[$0] }
        let visible = browsing ? items.filter { !seen.contains($0.localIdentifier) } : items
        return VStack {
            if browsing {
                Button("Проверить · \(visible.count)") { open(g,visible) }
                    .buttonStyle(.borderedProminent).disabled(visible.isEmpty)
                if visible.isEmpty && !items.isEmpty { Text("Всё просмотрено") }
            }
            ScrollView {
                LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:5),count:3),spacing:5) {
                    ForEach(visible,id:\.localIdentifier) { asset in
                        ZStack(alignment:.topTrailing) {
                            Color.secondary.opacity(0.1).aspectRatio(1,contentMode:.fit).overlay(Cover(photo:asset)).clipped()
                                .contentShape(Rectangle()).onTapGesture {
                                    if browsing,let i = visible.firstIndex(of:asset) { open(g,visible,i) }
                                }
                            Button {
                                let key = asset.localIdentifier
                                if browsing && !g.pet { trace("SFace user excluded result"); edit { $0.hidden.insert(key) } }
                                else { edit(true) { $0.examples.removeAll { $0 == key } } }
                            } label: { Image(systemName:"xmark.circle.fill").font(.title2).foregroundStyle(.white,.black.opacity(0.65)).padding(6) }
                            .accessibilityLabel("Убрать из подборки").disabled(!browsing && shelf.active == id)
                        }.clipShape(RoundedRectangle(cornerRadius:10))
                    }
                }
            }
        }
    }
    func detail(_ g:NamedGroup) -> some View {
        VStack(spacing:10) {
            if !g.pet {
                Picker("Раздел",selection:$found) {
                    Text("Ваши данные").tag(false)
                    Text("Найденные данные").tag(true)
                }.pickerStyle(.segmented)
            }
            if !found || g.pet {
                Text(g.pet ? "Ручной альбом питомца. Автопоиска нет." : "Добавьте фото одного человека. На каждом образце должно быть одно чёткое лицо.").font(.footnote).foregroundStyle(.secondary)
                PhotosPicker(selection:$picked,matching:.images,photoLibrary:.shared()) {
                    Label("Добавить фото",systemImage:"plus.circle")
                }.disabled(shelf.active == id || lookup.isEmpty)
                .onChange(of:picked) { values in
                    guard !values.isEmpty else { return }
                    let keys = values.compactMap(\.itemIdentifier).filter { lookup[$0] != nil && !g.examples.contains($0) }
                    picked = []
                    if keys.isEmpty { notice = "Фото уже добавлено или недоступно"; return }
                    notice = ""
                    edit(true) { group in
                        for key in keys where !group.examples.contains(key) { group.examples.append(key) }
                    }
                }
                if !notice.isEmpty { Text(notice).font(.caption) }
            } else {
                Toggle("Строже",isOn:Binding(get:{g.strict},set:{ value in edit { $0.strict = value } })).font(.subheadline)
                Text("Проверьте совпадения. Крестик скрывает ошибочный результат.").font(.caption)
            }
            if !g.pet {
                if shelf.active == id {
                    ProgressView(value:Double(shelf.progress),total:Double(max(1,shelf.total)))
                    HStack {
                        Text("\(shelf.progress) / \(shelf.total)").monospacedDigit()
                        if shelf.granted { Image(systemName:"moon.fill").accessibilityLabel("Фоновая задача активна") }
                        Spacer()
                        Button("Пауза") { shelf.stop() }
                    }
                } else {
                    Button(shelf.active == nil ? "Найти по лицу" : "Идёт другой поиск") { found = true; shelf.start(id,photos) }
                        .buttonStyle(.bordered).disabled(g.examples.isEmpty || shelf.active != nil)
                }
                if shelf.lastID == id { Text(shelf.message).font(.caption).foregroundStyle(.secondary) }
            }
            grid(g,found && !g.pet ? g.selected : g.examples,found || g.pet)
        }.padding(.horizontal)
    }
    var body: some View {
        NavigationStack {
            if let g = shelf.groups.first(where:{$0.id == id}) {
                detail(g).navigationTitle(g.name).navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement:.cancellationAction) { Button("Выйти") { dismiss() } }
                    ToolbarItem(placement:.primaryAction) {
                        Menu {
                            Button("Переименовать") { name = g.name; rename = true }
                            if !g.pet { Button("Вернуть скрытые") { trace("SFace restored exclusions"); edit { $0.hidden = [] } } }
                            Button("Удалить альбом",role:.destructive) { remove = true }
                        } label: { Image(systemName:"ellipsis.circle") }
                    }
                }
            }
        }.onAppear {
            lookup = Dictionary(photos.map { ($0.localIdentifier,$0) },uniquingKeysWith:{a,_ in a})
            seen = Set(UserDefaults.standard.stringArray(forKey:"seen") ?? [])
            if shelf.active == id { found = true }
        }
        .alert("Имя",isPresented:$rename) {
            TextField("Имя",text:$name)
            Button("Сохранить") {
                let n = name.trimmingCharacters(in:.whitespacesAndNewlines)
                if !n.isEmpty { edit { $0.name = n } }
            }
            Button("Отмена",role:.cancel) {}
        }
        .alert("Удалить альбом из RazSwipe? Снимки останутся в «Фото».",isPresented:$remove) {
            Button("Удалить",role:.destructive) {
                if shelf.active == id { shelf.stop() }
                shelf.groups.removeAll { $0.id == id }; shelf.save(); dismiss()
            }
            Button("Отмена",role:.cancel) {}
        }
        .fullScreenCover(item:$review,onDismiss:{ seen = Set(UserDefaults.standard.stringArray(forKey:"seen") ?? []) }) {
            Review(deck:$0,index:index,feed:feed)
        }
    }
}

struct Home: View {
    @AppStorage("scanCloud1") private var cloudScan = false
    @StateObject private var prefs = Preferences()
    @ObservedObject private var scan = ScannerStore.shared
    @Environment(\.accessibilityReduceMotion) var reduce
    @SceneStorage("input06") private var input = ""
    @SceneStorage("query06") private var query = ""
    @State private var results = [Deck]()
    @State private var people = [Deck]()
    @AppStorage("home5.showRecent") private var showRecent = true
    @AppStorage("home5.homeTab") private var homeTab = 0
    @FocusState private var typing: Bool
    var animation: Animation? { reduce ? nil : .spring(response: 0.35, dampingFraction: 0.87) }
    @State private var engine = IncrementalSearch()
    @StateObject private var additions = Feed()
    @StateObject private var selectionState = PeopleSelection()
    @StateObject private var changes = MediaChanges()
    func refreshResults(_ batch: [String:Finding]? = nil) {
        let terms = Array(Set(prefs.recent + (query.isEmpty ? [] : [query])))
        let source = photos
        let includeSeen = searchAll
        let catalog = index
        let names = [String:String]()
        let profiles = batch == nil && !terms.isEmpty ? GroupShelf.shared.groups : []

        if batch == nil { searchID = UUID() }
        let token = searchID
        let subjects = showSubjects
        guard !terms.isEmpty || subjects || pendingDeck?.hasPrefix("s") == true else { results = []; return }
        let initial = batch == nil ? scan.entries : [:]
        let search = engine
        let opened = deck?.key
        search.queue.async {
            if let batch {
                for (id,finding) in batch { search.update(id,finding) }
            } else {

                search.reset(source,catalog,names,terms)
                for profile in profiles {
                    let name = " " + Vocabulary.normalize(profile.name)
                    for key in profile.examples + profile.selected { search.base[key,default:""] += name }
                }
                for asset in source { search.update(asset.localIdentifier,initial[asset.localIdentifier]) }
            }
            let found = terms.map { term in
                let items = (search.hits[term] ?? IndexSet()).compactMap { source.indices.contains($0) ? source[$0] : nil }
                return includeSeen ? Deck(title:term,photos:items,cover:items.first,key:"q"+term) : catalog.history.make("q"+term,term,items)
            }
            let classified = Subject.allCases.map { subject in
                catalog.history.make(subject.key,subject.title,(search.subjects[subject.rawValue] ?? IndexSet()).compactMap { source.indices.contains($0) ? source[$0] : nil })
            }
            DispatchQueue.main.async {
                guard token == searchID else { return }
                if !found.isEmpty { trace("search results sets=\(found.count) matches=\(found.reduce(0) { $0 + $1.total })") }
                results = found
                people = classified
                if let key = pendingDeck, deck == nil, let old = (found+classified).first(where:{$0.key == key && !$0.photos.isEmpty}) { pendingDeck = nil; deck = old }

                if let opened, opened == deck?.key, let latest = (found+classified).first(where: { $0.key == opened }) {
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
    func restoreDeck(_ catalog:LibraryIndex,_ dates:[Deck]) {
        guard let key = UserDefaults.standard.string(forKey:"openDeck5") else { return }
        let choices = [catalog.allMedia] + catalog.categories + catalog.tiles + dates
        if let item = choices.first(where:{$0.key == key}), !item.photos.isEmpty {
            deck = item
        } else if key.hasPrefix("q") || key.hasPrefix("s") {
            pendingDeck = key
        } else { UserDefaults.standard.removeObject(forKey:"openDeck5") }
    }
    @State private var pendingDeck:String?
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
        pendingDeck = nil
        UserDefaults.standard.set(item.key,forKey:"openDeck5")
        deck = item
    }
    @State private var searchAll = false
    var searchBox: some View {
        VStack(spacing: 12) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Имя, альбом, текст, дата…", text: $input)
                    .focused($typing).submitLabel(.search).onSubmit { search() }
                    .onChange(of: input) { text in if text != query { query = "" } }
                if !input.isEmpty {
                    Button { input = ""; query = ""; typing = false } label: { Image(systemName: "xmark.circle.fill") }
                    Button { search() } label: { Image(systemName: "arrow.up.circle.fill").font(.title2) }
                }
            }.padding(13).background(Color(uiColor:.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 17))
            if !query.isEmpty {
                Toggle("Включая просмотренные",isOn:$searchAll).font(.subheadline).onChange(of:searchAll) { _ in refreshResults() }
            }
            if !query.isEmpty, let item = results.first(where: { $0.title == query }) {
                if item.total > 0 {
                    Button { open(item) } label: { Tile(group: item, wide: true) }
                        .buttonStyle(PressStyle()).disabled(item.photos.isEmpty)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                } else { Text(scan.running ? "Ищу совпадения…" : "Совпадений нет").foregroundStyle(.secondary) }
            }
            if scan.systemTask { Label("Фоновая обработка активна",systemImage:"waveform") .font(.caption) }
            if scan.storageError { Text("Не удалось сохранить индекс. Проверьте свободное место.").font(.caption) }
            if scan.running || scan.paused || scan.missed > 0 || scan.remainingTags > 0 {
                HStack {
                    VStack(alignment: .leading) {
                        Text(scan.running ? "Распознавание · \(scan.count) из \(scan.total)" : scan.paused ? "Поиск приостановлен" : scan.missed > 0 ? "Пропущено · \(scan.missed)" : "Метки в очереди").font(.caption)
                        if scan.remainingTags > 0 {
                            Text("Для поиска по словам осталось уточнить · \(scan.remainingTags)").font(.caption2).foregroundStyle(.secondary)
                        }
                        ProgressView(value: Double(scan.units), total: Double(max(1,2*scan.total)))
                    }
                    Button(scan.running ? "Пауза" : scan.missed > 0 ? "Повторить" : "Продолжить") {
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
        .onAppear {
            if !changes.started { changes.started = true; reload() }
        }
        .onReceive(changes.updates.debounce(for:.milliseconds(350),scheduler:RunLoop.main)) { _ in
            if phase == .active && deck == nil && changes.changed { reload(reuse:true) }
        }
        .task { await UpdateNotice.shared.schedule() }
        .onChange(of: homeTab) { trace("tab \($0)"); if $0 == 0 && (!query.isEmpty || !prefs.recent.isEmpty) { refreshResults() } }
        .onReceive(NotificationCenter.default.publisher(for:UIApplication.didReceiveMemoryWarningNotification)) { _ in trace("WARN memory pressure") }
        .onChange(of: phase) { value in
            trace("phase \(value) granted=\(scan.systemTask) running=\(scan.running) lowPower=\(ProcessInfo.processInfo.isLowPowerModeEnabled) thermal=\(ProcessInfo.processInfo.thermalState.rawValue)")
            if value == .inactive || value == .background { scan.background() }
            if value == .active {
                Diagnostics.shared.resumeFile()
                Task { await UpdateNotice.shared.schedule() }
                scan.endTicket()
                GroupShelf.shared.resume(photos)
                if PHPhotoLibrary.authorizationStatus(for: .readWrite) != status { reload() }
                else if changes.changed { reload(reuse:true) }
                else if scan.resume && !scan.running { scan.start(photos) }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for:UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in scan.checkpoint(); trace("SFace locked; continue available photos"); GroupShelf.shared.save() }
        .onReceive(NotificationCenter.default.publisher(for:UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in
            Diagnostics.shared.resumeFile()
            if phase == .active { GroupShelf.shared.resume(photos) }
            trace("protected data restored resume=\(scan.resume)")
            if scan.resume && !scan.running && phase == .active { scan.start(photos) }
        }
        .onReceive(scan.updates) { batch in refreshResults(batch) }
        .onChange(of: showSubjects) { open in
            if open { scan.start(photos); refreshResults() } else { selectionState.clear() }
        }
        .onChange(of: prefs.recent) { _ in refreshResults() }
        .onChange(of: prefs.names) { _ in trace("contact link changed"); refreshResults() }
        .onChange(of:prefs.hidden) { _ in if prefs.hidden.contains("Люди и животные") { selectionState.clear() }; trace("layout visibility") }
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
    @AppStorage("columns081") private var columns = 10
    var settings: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink { SwipeTutorial() } label: { Label("Инструкция",systemImage:"book.fill") }
                    Picker("Миниатюры",selection:$columns) {
                        Text("Маленькие · 10 в ряд").tag(10)
                        Text("Средние · 7 в ряд").tag(7)
                        Text("Большие · 4 в ряд").tag(4)
                    }
                    NavigationLink("Настроить главный экран") {
                        List {
                            Text("Нажмите глаз, чтобы скрыть блок. Перетащите за полоски для изменения порядка. Даты всегда идут от новых к старым.").font(.footnote).foregroundStyle(.secondary)
                            LayoutEditor(prefs: prefs,title:"Разделы",keys:Preferences.sections,labels:["Случайно":"Вся медиатека"])
                            editor("Типы медиа",index.categories)
                            editor("Альбомы",index.tiles)
                            editor("Люди и животные",Subject.allCases.map { Deck(title:$0.title, photos:[],key:$0.key) })
                            Button("Вернуть исходный вид") { prefs.hidden = []; prefs.order = [:] }
                        }.environment(\.editMode,.constant(.active)).navigationTitle("Главный экран")
                    }
                    Button("Начать просмотр заново") { reset = true }
                }
                Section {
                    Toggle("Загружать из iCloud для поиска",isOn:$cloudScan)
                } footer: {
                    Text("Если миниатюра недоступна на iPhone, при открытом приложении можно запросить её из iCloud. Возможен расход мобильного трафика. После включения нажмите «Повторить» на главном экране.")
                }
                RemovalStats()
                DiagnosticSection()
                Section {
                    Link(destination: URL(string: "https://t.me/ramslolx")!) {
                        Label("Написать разработчику",systemImage:"paperplane.fill")
                    }
                    LabeledContent("Версия",value:"1.1")
                }
            }.navigationTitle("Настройки")
        }
    }
    @State private var index = LibraryIndex()
    @AppStorage("home5.expanded") private var expanded = false
    @AppStorage("home5.showSubjects") private var showSubjects = false
    @AppStorage("home5.showAlbums") private var showAlbums = false
    @Environment(\.scenePhase) var phase
    @State private var photos = [PHAsset]()
    @State private var years = [YearSection]()
    @State private var expandedYears = Set<String>()
    @State private var deck: Deck?
    @State private var status = PHAuthorizationStatus.notDetermined
    @State private var loading = true
    @State private var reset = false
    @State private var generation = UUID()

    func afterViewing() {
        UserDefaults.standard.removeObject(forKey:"openDeck5")
        if changes.changed || additions.historyChanged || additions.libraryEdited {
            reload(reuse:!additions.libraryEdited || changes.changed)
        } else {
            trace("library kept position")
        }
    }
    func reload(reuse:Bool = false) {
        guard deck == nil else { return }
        let cached = reuse ? changes.current : nil
        let existing = cached == nil ? nil : changes.incremental
        changes.changed = false
        additions.libraryEdited = false
        additions.historyChanged = false
        let token = UUID()
        generation = token
        trace("library refresh reuse=\(existing != nil) initial=\(loading)")
        status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard status == .authorized || status == .limited else {
            loading = false
            changes.current = nil; changes.incremental = nil; selectionState.clear()
            scan.stop()
            results = []; people = []; searchID = UUID()
            photos = []
            years = []
            index = LibraryIndex()
            return
        }
        changes.watch()
        DispatchQueue.global(qos: .userInitiated).async {
            let options = PHFetchOptions()
            options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
            options.includeAllBurstAssets = true
            options.predicate = NSPredicate(format: "mediaType == %d OR mediaType == %d", PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue)
            let result = cached ?? PHAsset.fetchAssets(with: options)
            var list = existing ?? []
            if existing == nil { result.enumerateObjects { asset, _, _ in list.append(asset) } }
            let items = list
            let catalog = LibraryIndex(items, options: options)
            let sections = catalog.history.months(items)
            let yearGroups = YearSection.sections(sections)
            DispatchQueue.main.async {
                guard generation == token else { return }
                trace("library loaded \(items.count)")
                let initial = loading
                if !changes.changed { changes.current = result; changes.incremental = items }
                index = catalog
                photos = items
                GroupShelf.shared.resume(items)
                years = yearGroups
                loading = false
                if initial { restoreDeck(catalog,sections + yearGroups.map(\.summary)) }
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
    @State private var startedAtEnd:Bool?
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
                                let isEnd = y < UIScreen.main.bounds.height
                                Color.clear.onAppear { atEnd = isEnd }
                                    .onChange(of:isEnd) { atEnd = $0 }
                            }.frame(height:4)
                        }
                    }

                }.padding().background(RememberHome().allowsHitTesting(false))
            }
            .safeAreaInset(edge:.bottom,spacing:0) { PeopleBar(state:selectionState) }
            .navigationTitle("RazSwipe")
            .refreshable { reload() }
            .simultaneousGesture(DragGesture(minimumDistance:16).onChanged { _ in
                if startedAtEnd == nil { startedAtEnd = atEnd }
            }.onEnded { v in
                defer { startedAtEnd = nil }
                if startedAtEnd == true && atEnd && !loading && selectionState.marked.isEmpty && v.translation.height < -135 && abs(v.translation.width) < 60 { reload() }
            })
            .fullScreenCover(item: $deck, onDismiss:afterViewing) { Review(deck: $0, index: index, feed: additions) }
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
            case "Даты": panel(part, icon:"calendar",open:$expanded,groups:years.map(\.summary), dates:true)
            case "Альбомы": panel(part,icon:"rectangle.stack",open:$showAlbums,groups:prefs.decks(part,index.tiles))
            case "Типы медиа":
                Text(part).font(.title2.bold())
                grid(prefs.decks(part,index.categories))
            default: panel(part,icon:"pawprint",open:$showSubjects,groups:prefs.decks(part,people),subjects:true)
            }
        }
    }
    var dateSections: some View {
        VStack(spacing:12) {
            ForEach(years) { year in
                let item = year.summary
                let show = expandedYears.contains(year.id)
                if year.id != "0000" {
                    Button {
                        withAnimation(animation) {
                            if show { expandedYears.remove(year.id) } else { expandedYears.insert(year.id) }
                        }
                    } label: {
                        HStack {
                            Text(item.title).font(.title2.bold())
                            Spacer()
                            Text("\(item.total)").foregroundStyle(.secondary).monospacedDigit()
                            Image(systemName:"chevron.down").rotationEffect(.degrees(show ? 180 : 0))
                        }.frame(minHeight:48).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
                if show || year.id == "0000" {
                    Button { open(item) } label: { Tile(group:item,wide:true) }
                        .buttonStyle(PressStyle()).disabled(item.photos.isEmpty)
                    if year.id != "0000" { grid(year.months) }
                }
            }
        }
    }

    func panel(_ title: String, icon: String, open: Binding<Bool>, groups: [Deck], subjects: Bool = false, dates:Bool = false) -> some View {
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
                if title == "Ранее искали" {
                    Button(role:.destructive) {
                        if !prefs.recent.isEmpty { withAnimation(animation) { trace("recent remove"); prefs.recent.removeFirst() } }
                    } label: { Image(systemName:"trash").frame(width:40,height:44) }
                    .accessibilityLabel("Убрать последний запрос")
                }
            }.zIndex(2)
            if open.wrappedValue {
                VStack {
                    if groups.isEmpty && !subjects { Text(subjects && scan.running ? "Идёт поиск…" : "Пока пусто").foregroundStyle(.secondary) }
                    else if dates { dateSections }
                    else { grid(groups) }
                    if subjects { GroupTiles(photos:photos,index:index,feed:additions,reload:afterViewing,selectionState:selectionState) }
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
                        badge(group.key == "all" ? "photo.on.rectangle.angled" : group.key.hasPrefix("y") ? "calendar" : "magnifyingglass")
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
    var compact = false
    @State private var image: UIImage?
    @State private var request: PHImageRequestID?
    @State private var generation = UUID()
    private static let cache: NSCache<NSString,UIImage> = {
        let c = NSCache<NSString,UIImage>()
        c.countLimit = 96
        c.totalCostLimit = 24 * 1024 * 1024
        return c
    }()
    func fetch(_ ticket:UUID) {
        guard ticket == generation else { return }
        let side:CGFloat = compact ? 320 : 440
        let key = "\(photo.localIdentifier)/\(photo.modificationDate?.timeIntervalSince1970 ?? 0)" as NSString
        if compact, let cached = Self.cache.object(forKey:key) { image = cached; return }
        let opts = PHImageRequestOptions()
        opts.isNetworkAccessAllowed = true
        opts.resizeMode = .fast
        if compact { opts.deliveryMode = .highQualityFormat }
        request = PHImageManager.default().requestImage(for:photo,targetSize:CGSize(width:side,height:side),contentMode:.aspectFill,options:opts) { value, info in
            guard let value, (info?[PHImageCancelledKey] as? Bool) != true else { return }
            DispatchQueue.main.async {
                guard ticket == generation else { return }
                if compact, let cg = value.cgImage {
                    Self.cache.setObject(value,forKey:key,cost:cg.bytesPerRow * cg.height)
                }
                image = value
            }
        }
    }
    var body: some View {
        GeometryReader { geo in
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
                    .frame(width: geo.size.width, height: geo.size.height).clipped()
            }
        }.allowsHitTesting(false).task(id:photo.localIdentifier) {
            let ticket = UUID()
            generation = ticket
            if compact {
                let key = "\(photo.localIdentifier)/\(photo.modificationDate?.timeIntervalSince1970 ?? 0)" as NSString
                if let cached = Self.cache.object(forKey:key) { image = cached; return }
                try? await Task.sleep(nanoseconds:65_000_000)
            }
            if !Task.isCancelled { fetch(ticket) }
        }.onDisappear {
            generation = UUID()
            if let request { PHImageManager.default().cancelImageRequest(request) }
            request = nil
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
    let section:String
    let select:(Int)->Void
    class GridLayout: UICollectionViewFlowLayout {
        let columns = CGFloat([4,7,10].contains(UserDefaults.standard.integer(forKey:"columns081")) ? UserDefaults.standard.integer(forKey:"columns081") : 10)
        override func prepare() {
            if let view = collectionView {
                let w = max(1,floor((view.bounds.width-columns+1)/columns))
                let side = max(0,(view.bounds.width-w*columns-columns+1)/2)
                if itemSize.width != w { itemSize = CGSize(width:w,height:w) }
                if sectionInset.left != side { sectionInset = UIEdgeInsets(top:0,left:side,bottom:0,right:side) }
            }
            super.prepare()
        }
        override func shouldInvalidateLayout(forBoundsChange bounds:CGRect) -> Bool { collectionView?.bounds.width != bounds.width }
    }
    class Model: NSObject,UICollectionViewDataSource,UICollectionViewDelegate {
        var parent:ContactSheet
        var restored = false
        init(_ value:ContactSheet) { parent = value }
        func remember(_ view:UICollectionView,_ pos:Int) {
            guard parent.items.indices.contains(pos) else { return }
            UserDefaults.standard.set(["key":parent.section,"id":parent.items[pos].localIdentifier,"index":pos],forKey:"lastGrid5")
        }
        func scrollViewDidScroll(_ scrollView:UIScrollView) {
            guard restored,let view = scrollView as? UICollectionView,view.isDragging || view.isDecelerating,
                  let pos = view.indexPathsForVisibleItems.map(\.item).min() else { return }
            remember(view,pos)
        }
        func restore(_ view:UICollectionView) {
            guard !restored,!parent.items.isEmpty else { return }
            restored = true
            guard let state = UserDefaults.standard.dictionary(forKey:"lastGrid5"),
                  state["key"] as? String == parent.section,let id = state["id"] as? String else { return }
            let target = parent.items.firstIndex(where:{$0.localIdentifier == id}) ?? min(parent.items.count-1,state["index"] as? Int ?? 0)
            guard target > 0 else { return }
            DispatchQueue.main.async { [weak view] in
                guard let view, target < view.numberOfItems(inSection:0), !view.isDragging else { return }
                view.layoutIfNeeded()
                view.scrollToItem(at:IndexPath(item:target,section:0),at:.top,animated:false)
            }
        }
        func collectionView(_ view:UICollectionView,numberOfItemsInSection section:Int) -> Int { parent.items.count }
        func collectionView(_ view:UICollectionView,didSelectItemAt indexPath:IndexPath) { remember(view,indexPath.item); parent.select(indexPath.item) }
        func collectionView(_ view:UICollectionView,cellForItemAt indexPath:IndexPath) -> UICollectionViewCell {
            let cell = view.dequeueReusableCell(withReuseIdentifier:"thumb",for:indexPath) as! ThumbCell
            let asset = parent.items[indexPath.item]
            let id = asset.localIdentifier
            cell.id = id
            let options = PHImageRequestOptions()
            options.resizeMode = .fast
            options.deliveryMode = .fastFormat
            options.isNetworkAccessAllowed = true
            cell.request = PHImageManager.default().requestImage(for:asset,targetSize:CGSize(width:288,height:288),contentMode:.aspectFill,options:options) { [weak cell] value,_ in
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
        context.coordinator.restore(uiView)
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


enum CropMath {
    // Coordinates in the fitted preview. Hit-test once against the initial rectangle.
    static func drag(_ rect:CGRect, in size:CGSize, from start:CGPoint, by delta:CGSize) -> CGRect {
        let w = min(40,rect.width,size.width)
        let h = min(40,rect.height,size.height)
        let horizontal = min(22,rect.width/3)
        let vertical = min(22,rect.height/3)
        let left = abs(start.x-rect.minX) <= horizontal
        let right = abs(start.x-rect.maxX) <= horizontal
        let top = abs(start.y-rect.minY) <= vertical
        let bottom = abs(start.y-rect.maxY) <= vertical
        if !(left || right || top || bottom) {
            let x = min(max(0,size.width-rect.width),max(0,rect.minX+delta.width))
            let y = min(max(0,size.height-rect.height),max(0,rect.minY+delta.height))
            return CGRect(origin:CGPoint(x:x,y:y),size:rect.size)
        }
        let x1 = left ? min(rect.maxX-w,max(0,rect.minX+delta.width)) : rect.minX
        let x2 = right ? max(rect.minX+w,min(size.width,rect.maxX+delta.width)) : rect.maxX
        let y1 = top ? min(rect.maxY-h,max(0,rect.minY+delta.height)) : rect.minY
        let y2 = bottom ? max(rect.minY+h,min(size.height,rect.maxY+delta.height)) : rect.maxY
        return CGRect(x:x1,y:y1,width:x2-x1,height:y2-y1)
    }
    static func rect(_ size:CGSize,_ ratio:CGFloat,_ zoom:CGFloat,_ x:CGFloat,_ y:CGFloat) -> CGRect {
        let w = min(size.width,size.height*ratio)/max(1,zoom)
        let h = w/ratio
        let left:CGFloat = max(0,size.width-w) * min(1,max(0,x))
        let top:CGFloat = max(0,size.height-h) * min(1,max(0,y))
        return CGRect(x:left,y:top,width:w,height:h)
    }
}
struct PhotoCrop: View {
    let asset:PHAsset
    let practice:Bool
    let done:(PHAsset)->Void
    @Environment(\.dismiss) var dismiss
    @State private var input:PHContentEditingInput?
    @State private var image:UIImage?
    @State private var size = CGSize.zero
    @State private var width = ""
    @State private var height = ""
    @State private var x:CGFloat = 0.5
    @State private var y:CGFloat = 0.5
    @State private var free = true
    @State private var freeRect = CGRect(x:0,y:0,width:1,height:1)
    @State private var dragStart:CGRect?
    func region(_ frame:CGSize) -> CGRect {
        if free {
            return CGRect(x:freeRect.minX*frame.width,y:freeRect.minY*frame.height,width:freeRect.width*frame.width,height:freeRect.height*frame.height)
        }
        return CropMath.rect(frame,ratio ?? size.width/size.height,CGFloat(zoom),x,y)
    }
    func unlock() {
        let r = region(size)
        freeRect = CGRect(x:r.minX/size.width,y:r.minY/size.height,width:r.width/size.width,height:r.height/size.height)
        free = true
        typing = false
    }
    @State private var anchor:CGPoint?
    @State private var zoom:Double = 1
    @State private var busy = false
    @State private var message = ""
    @FocusState private var typing:Bool
    var ratio:CGFloat? {
        guard let a = Double(width.replacingOccurrences(of:",",with:".")),
              let b = Double(height.replacingOccurrences(of:",",with:".")),
              a > 0, b > 0, (0.01...100).contains(a/b) else { return nil }
        return CGFloat(a/b)
    }
    func select(_ a:Int,_ b:Int) {
        free = false
        width = String(a); height = String(b)
        x = 0.5; y = 0.5; zoom = 1; typing = false
    }
    static func source(_ input:PHContentEditingInput) -> CIImage? {
        guard let url = input.fullSizeImageURL, let ci = CIImage(contentsOf:url) else { return nil }
        let oriented = ci.oriented(forExifOrientation:input.fullSizeImageOrientation)
        return oriented.transformed(by:CGAffineTransform(translationX:-oriented.extent.minX,y:-oriented.extent.minY))
    }
    func load() {
        let opts = PHContentEditingInputRequestOptions()
        opts.isNetworkAccessAllowed = true
        opts.canHandleAdjustmentData = { _ in false }
        asset.requestContentEditingInput(with:opts) { data,_ in
            DispatchQueue.global(qos:.userInitiated).async {
                guard let data, let ci = Self.source(data) else {
                    DispatchQueue.main.async { message = "Не удалось получить оригинал. Проверьте доступ к iCloud." }
                    return
                }
                let s = ci.extent.size
                let scale = min(1,1600/max(s.width,s.height))
                let small = ci.transformed(by:CGAffineTransform(scaleX:scale,y:scale))
                let preview = CIContext().createCGImage(small,from:small.extent)
                DispatchQueue.main.async {
                    guard let preview else { message = "Нет предпросмотра"; return }
                    input = data; size = s; image = UIImage(cgImage:preview)
                    select(Int(s.width),Int(s.height)); free = true
                }
            }
        }
    }
    func commit() {
        guard let input, free || ratio != nil, !busy else { return }
        if practice { dismiss(); return }
        let region = self.region(size)
        let r = CGRect(x:region.minX.rounded(.up),y:(size.height-region.maxY).rounded(.up),width:region.width.rounded(.down),height:region.height.rounded(.down))
        guard r.width >= 1, r.height >= 1 else { message = "Слишком маленькая рамка"; return }
        busy = true
        let id = asset.localIdentifier
        DispatchQueue.global(qos:.userInitiated).async {
            do {
                guard let source = Self.source(input),let color = CGColorSpace(name:CGColorSpace.sRGB) else { throw CocoaError(.fileReadCorruptFile) }
                let output = PHContentEditingOutput(contentEditingInput:input)
                output.adjustmentData = PHAdjustmentData(formatIdentifier:"com.ramslolx.razswipe.crop",formatVersion:"1",data:try JSONEncoder().encode(r))
                let crop = source.cropped(to:r).transformed(by:CGAffineTransform(translationX:-r.minX,y:-r.minY))
                try CIContext().writeJPEGRepresentation(of:crop,to:output.renderedContentURL,colorSpace:color,options:[:])
                try PHPhotoLibrary.shared().performChangesAndWait {
                    PHAssetChangeRequest(for:asset).contentEditingOutput = output
                }
                let updated = PHAsset.fetchAssets(withLocalIdentifiers:[id],options:nil).firstObject ?? asset
                DispatchQueue.main.async {
                    trace("crop saved size=\(Int(r.width))x\(Int(r.height))")
                    done(updated); busy = false; dismiss()
                }
            } catch {
                let cancelled = ReviewOutcome.cancelled(error)
                if cancelled { trace("crop cancelled") } else { failure("crop save",error) }
                DispatchQueue.main.async { message = cancelled ? "Сохранение отменено. Рамку можно изменить." : error.localizedDescription; busy = false }
            }
        }
    }
    func cropGuides(_ rect:CGRect) -> some View {
        ZStack {
            Rectangle().stroke(.white,lineWidth:1)
            Path { p in
                for fraction in [CGFloat(1)/3,CGFloat(2)/3] {
                    let x = rect.width*fraction, y = rect.height*fraction
                    p.move(to:CGPoint(x:x,y:0)); p.addLine(to:CGPoint(x:x,y:rect.height))
                    p.move(to:CGPoint(x:0,y:y)); p.addLine(to:CGPoint(x:rect.width,y:y))
                }
            }.stroke(.white.opacity(0.48),lineWidth:0.7)
            if free {
                Path { p in
                    for a:CGFloat in [0,1] {
                        for b:CGFloat in [0,1] {
                            let point = CGPoint(x:rect.width*a,y:rect.height*b)
                            p.move(to:CGPoint(x:point.x+(1-2*a)*15,y:point.y))
                            p.addLine(to:point)
                            p.addLine(to:CGPoint(x:point.x,y:point.y+(1-2*b)*15))
                        }
                    }
                }.stroke(.white,lineWidth:4).shadow(radius:1)
            }
        }.frame(width:rect.width,height:rect.height).offset(x:rect.minX,y:rect.minY)
    }
    func canvas(_ photo:UIImage) -> some View {
        GeometryReader { geo in
            let scale = min(geo.size.width/size.width,geo.size.height/size.height)
            let frame = CGSize(width:size.width*scale,height:size.height*scale)
            let rect = region(frame)
            ZStack(alignment:.topLeading) {
                Image(uiImage:photo).resizable().frame(width:frame.width,height:frame.height)
                Path { p in p.addRect(CGRect(origin:.zero,size:frame)); p.addRect(rect) }
                    .fill(.black.opacity(0.61),style:FillStyle(eoFill:true))
                cropGuides(rect)
            }.frame(width:frame.width,height:frame.height).contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance:0).onChanged { v in
                typing = false
                guard frame.width > 0,frame.height > 0 else { return }
                if free {
                    let original = dragStart ?? rect
                    dragStart = original
                    let r = CropMath.drag(original,in:frame,from:v.startLocation,by:v.translation)
                    freeRect = CGRect(x:r.minX/frame.width,y:r.minY/frame.height,width:r.width/frame.width,height:r.height/frame.height)
                    return
                }
                let start = anchor ?? CGPoint(x:x,y:y)
                anchor = start
                if frame.width-rect.width > 0.1 { x = min(1,max(0,start.x+v.translation.width/(frame.width-rect.width))) }
                if frame.height-rect.height > 0.1 { y = min(1,max(0,start.y+v.translation.height/(frame.height-rect.height))) }
            }.onEnded { _ in anchor = nil; dragStart = nil })
            .frame(maxWidth:.infinity,maxHeight:.infinity)
        }
    }
    var body: some View {
        NavigationStack {
            VStack(spacing:12) {
                if let image {
                    canvas(image)
                    if free {
                        Text("Тяните за угол или сторону. За центр можно переместить рамку.").font(.caption)
                    } else {
                        Slider(value:$zoom,in:1...6).accessibilityLabel("Масштаб обрезки")
                    }
                    ScrollView(.horizontal,showsIndicators:false) {
                        HStack {
                            Button("Свободно") { unlock() }.tint(free ? Color.orange : Color.accentColor)
                            Button("Оригинал") { select(Int(size.width),Int(size.height)) }
                            Button { let a = width; width = height; height = a; free = false; typing = false } label: { Image(systemName:"arrow.left.arrow.right") }.accessibilityLabel("Поменять ширину и высоту")
                            ForEach(["1:1","4:5","5:4","4:3","3:4","16:9","9:16","3:2","2:3"],id:\.self) { pair in
                                Button(pair) {
                                    let values = pair.split(separator:":").compactMap { Int($0) }
                                    select(values[0],values[1])
                                }
                            }
                            Button("Сброс") { select(Int(size.width),Int(size.height)); unlock() }
                        }.buttonStyle(.bordered)
                    }
                    if free {
                        let pixels = region(size)
                        HStack {
                            Text("\(Int(pixels.width)) × \(Int(pixels.height))").monospacedDigit()
                            Spacer()
                            Button("Свои пропорции") {
                                width = String(max(1,Int(pixels.width))); height = String(max(1,Int(pixels.height)))
                                free = false; zoom = 1; x = 0.5; y = 0.5
                            }
                        }.font(.subheadline)
                    } else {
                    HStack {
                        Text("Пропорции")
                        TextField("Ширина",text:$width)
                        Text(":")
                        TextField("Высота",text:$height)
                    }.textFieldStyle(.roundedBorder).keyboardType(.decimalPad).focused($typing)
                    }
                    if !free && ratio == nil { Text("Введите положительные числа от 1:100 до 100:1").foregroundStyle(.red).font(.caption) }
                    Text(practice ? "Тренировка. Снимок останется без изменений." : "Сохранение сразу изменит этот снимок в «Фото». Оригинал можно восстановить там же.").font(.footnote)
                } else if message.isEmpty { ProgressView("Получение оригинала…") }
                if !message.isEmpty { Text(message).foregroundStyle(.red).font(.footnote) }
                if busy { ProgressView("Сохранение…") }
            }.padding().navigationTitle("Обрезка").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("Отмена") { dismiss() } }
                ToolbarItem(placement:.confirmationAction) {
                    Button(practice ? "Закрыть" : "Сохранить") { commit() }.disabled(image == nil || (!free && ratio == nil))
                }
                ToolbarItemGroup(placement:.keyboard) { Spacer(); Button("Готово") { typing = false } }
            }
        }.disabled(busy).interactiveDismissDisabled(busy).onAppear { if image == nil { load() } }
    }
}

struct SwipeTutorial: View {
    @Environment(\.dismiss) var dismiss
    @State private var page = 0
    @State private var drag = CGSize.zero
    @State private var hint = ""
    @State private var percent = 0.0
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    private let actions:[Pick] = [.keep,.star,.album,.trash]
    private let prompts = ["Вправо · Оставить","Вверх · В избранное","Вниз · В альбом","Влево · В корзину"]
    private let symbols = ["arrow.right","arrow.up","arrow.down","arrow.left"]
    func move(_ step:Int) {
        hint = ""
        withAnimation(.easeOut(duration:0.2)) { page = min(5,max(0,step)); drag = .zero }
        trace("tutorial step=\(page)")
    }
    var body: some View {
        VStack(spacing:18) {
            ProgressView(value:Double(page),total:5)
            Spacer()
            if page < 4 {
                Text(prompts[page]).font(.title2.bold())
                ZStack {
                    RoundedRectangle(cornerRadius:28).fill(actions[page].color.opacity(0.13))
                    VStack(spacing:20) {
                        Image(systemName:"mountain.2.fill").font(.system(size:62))
                        Image(systemName:symbols[page]).font(.largeTitle.bold())
                    }.foregroundStyle(actions[page].color)
                }.frame(maxWidth:270,maxHeight:300).offset(drag)
                .gesture(DragGesture().onChanged { drag = $0.translation }.onEnded { v in
                    guard page < 4 else { return }
                    if max(abs(v.translation.width),abs(v.translation.height)) > 38 && Pick.direction(v.translation) == actions[page] {
                        move(page+1)
                    } else { withAnimation { drag = .zero }; hint = "Проведите по стрелке" }
                })
                Text(hint.isEmpty ? "Смахните карточку. Это пример." : hint).foregroundStyle(.secondary)
            } else if page == 4 {
                Text("Неназванные люди").font(.title2.bold())
                HStack(spacing:16) {
                    Image(systemName:"person.crop.square").font(.system(size:65))
                    Image(systemName:"arrow.right")
                    FaceMeter(fraction:percent)
                }
                Text("Нажмите «Найти людей». Удерживайте плитку. Отметьте людей и нажмите «Вместе», чтобы найти их общие снимки.").multilineTextAlignment(.center)
                HStack {
                    ForEach(0..<3,id:\.self) { i in
                        Image(systemName:"person.crop.circle.fill").font(.largeTitle).foregroundStyle(.indigo)
                            .offset(x:percent > 0.9 ? CGFloat(1-i)*26 : 0)
                    }
                }.animation(reduceMotion ? nil : .spring(),value:percent > 0.9)
                .task {
                    percent = 0
                    if reduceMotion { percent = 1; return }
                    for step in 1...20 {
                        do { try await Task.sleep(nanoseconds:110_000_000) } catch { return }
                        percent = Double(step)/20
                    }
                }
            } else {
                Image(systemName:"checkmark.circle.fill").font(.system(size:74)).foregroundStyle(.green)
                Text("Готово").font(.title.bold())
                Text("↶ возвращает кадр. «Выйти» применяет свайпы.").multilineTextAlignment(.center)
            }
            Spacer()
            HStack {
                Button("Назад") { move(page-1) }.disabled(page == 0)
                Spacer()
                Button(page == 5 ? "Завершить" : "Далее") { if page == 5 { dismiss() } else { move(page+1) } }.buttonStyle(.borderedProminent)
            }
        }.padding().navigationTitle("Инструкция").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement:.confirmationAction) { Button("Закрыть") { dismiss() } } }
        .onAppear { trace("tutorial open") }.onDisappear { trace("tutorial exit step=\(page)") }
    }
}

struct Review: View {
    @State private var committed = Set<String>()
    func returnToGrid(saved: Bool) {
        if saved {
            let ids = Set(queue.prefix(choices.count).map(\.localIdentifier))
            committed.formUnion(ids)
            deck.photos.removeAll { ids.contains($0.localIdentifier) }
            deck.done += ids.count
        }
        choices = []
        allowed = Set(Kind.allCases)
        lastSelection = allowed
        ready = nil
        queue = deck.photos
        if random { queue.shuffle() }
        browsing = true
        trace("returned to grid remaining=\(queue.count)")
    }
    @State private var browsing = true
    @State private var cropping = false
    @State private var revision = UUID()

    func updated(_ asset:PHAsset) {
        let id = asset.localIdentifier
        feed.libraryEdited = true
        PreviewPool.shared.cache.removeObject(forKey:id as NSString)
        if let n = queue.firstIndex(where:{$0.localIdentifier == id}) { queue[n] = asset }
        if let n = deck.photos.firstIndex(where:{$0.localIdentifier == id}) { deck.photos[n] = asset }
        ready = nil
        revision = UUID()
    }
    var overview: some View {
        VStack(spacing:10) {
            HStack {
                Button("Выйти") { dismiss() }.bold()
                Spacer()
                Text(deck.title).font(.headline).lineLimit(1)
                Spacer()
                Text("\(Meter(done:deck.done,total:deck.total).percent)%").bold().monospacedDigit()
            }.padding(.horizontal)
            ProgressView(value:Meter(done:deck.done,total:deck.total).ratio).tint(.mint).padding(.horizontal)
            if queue.isEmpty { Spacer(); Text("Всё просмотрено").foregroundStyle(.secondary); Spacer() }

            ContactSheet(items:queue,section:deck.key) { i in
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
    @State private var saveCancelled = false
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
        if (pick == .trash && !asset.canPerform(.delete) || pick == .star && !asset.isFavorite && !asset.canPerform(.properties)) {
            trace("review action unavailable")
            error = "iOS не разрешает это действие для этого файла."
            return
        }
        trace("choose \(pick.rawValue)")
        if pick == .album { newName = ""; selecting = true }
        else { record(Decision(pick: pick)) }
    }
    func apply() {

        guard !busy else { return }
        saveCancelled = false
        trace("exit decisions=\(choices.count)")
        if choices.isEmpty { returnToGrid(saved:false); return }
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
            trace("review album unavailable")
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
                feed.historyChanged = true
                if !trash.isEmpty || !stars.isEmpty || !existing.isEmpty || !fresh.isEmpty { feed.libraryEdited = true }
                returnToGrid(saved:true)
            } catch {
                if ReviewOutcome.cancelled(error) {
                    trace("photo changes cancelled")
                    saveCancelled = true
                } else {
                    failure("photo changes",error)
                    self.error = error.localizedDescription
                }
            }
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

    var undoButton: some View {
                Button {
                    if let last = queue.prefix(choices.count).last, let kind = index.types[last.localIdentifier] {
                        if allowed.insert(kind).inserted { lastSelection = allowed; rebuild() }
                    }
                    ready = nil
                    trace("undo")
                    _ = choices.popLast()
                } label: {
                    Label("Назад",systemImage:"arrow.uturn.backward").font(.footnote.weight(.semibold))
                        .padding(.horizontal,15).padding(.vertical,7).background(.thinMaterial,in:Capsule()).frame(minHeight:44)
                }.accessibilityLabel("Отменить свайп").disabled(choices.isEmpty)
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
        .onReceive(feed.stream) { incoming in
            guard incoming.key == deck.key, !busy else { return }
            var updated = incoming
            let before = updated.photos.count
            updated.photos.removeAll { committed.contains($0.localIdentifier) }
            updated.done += before - updated.photos.count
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
                if let a = current, a.mediaType == .image, index.types[a.localIdentifier] != .gif,
                   !a.mediaSubtypes.contains(.photoLive), a.canPerform(.content) {
                    Button { cropping = true } label: { Image(systemName:"crop").frame(width:44,height:44) }.accessibilityLabel("Обрезать снимок")
                }
                Button { filters = true } label: {
                    Image(systemName: allowed.count == 4 ? "gearshape" : "gearshape.fill").frame(width: 40, height: 44)
                }.accessibilityLabel("Фильтр медиа")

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
                if let date = asset.creationDate {
                    Text(date.formatted(date:.long,time:.shortened)).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                } else { Text("Дата неизвестна").font(.caption) }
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
                     active: !cropping && !filters && !selecting && !busy && phase == .active,
                     muted: $muted, ready: $ready, choose: { pick in
                        if current?.localIdentifier == asset.localIdentifier && !selecting && !filters { choose(pick) }
                     }).id(asset.localIdentifier + revision.uuidString)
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
            undoButton.padding(.vertical,-6)
            let progress = Meter(done: deck.done + choices.count, total: deck.total)
            HStack(spacing: 10) {
                ProgressView(value: progress.ratio).tint(.mint)
                Text("\(progress.percent)%").font(.subheadline.bold()).monospacedDigit()
            }.animation(.easeOut(duration: 0.22), value: progress.done)

        }.padding().disabled(busy).interactiveDismissDisabled()
        .overlay { if busy { ProgressView("Сохранение…").padding().background(.regularMaterial) } }
        .onChange(of: random) { trace("random=\($0)"); rebuild() }
        .onChange(of: filters) { trace("filters open=\($0)") }
        .onChange(of: allowed) { trace("filters count=\($0.count)") }
        .onChange(of: selecting) { trace("albums open=\($0)") }

        .sheet(isPresented: $filters, onDismiss: {
            if lastSelection != allowed { rebuild(); lastSelection = allowed }
        }) { filterSheet }
        .sheet(isPresented:$cropping) {
            if let asset = current { PhotoCrop(asset:asset,practice:false,done:updated) }
        }
        .sheet(isPresented: $selecting) { albumSheet }
        .alert("Сохранение отменено",isPresented:$saveCancelled) {
            Button("Продолжить просмотр",role:.cancel) {}
            Button("Повторить") { apply() }
            Button("Выйти без сохранения",role:.destructive) { trace("discard"); returnToGrid(saved:false) }
        } message: { Text("Фото не изменены. Ваш выбор сохранён до выхода из просмотра.") }
        .alert("Изменения не сохранены", isPresented: Binding(get: { !error.isEmpty }, set: { if !$0 { error = "" } })) {
            Button("Вернуться к просмотру", role: .cancel) {}
            Button("Выйти без сохранения", role: .destructive) { trace("discard"); returnToGrid(saved:false) }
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
    var soundPreview:Bool { held && player != nil && active && visible && loaded && !seeking && !paused }
    func syncPlayback() {
        guard let player else { return }
        player.isMuted = muted && !soundPreview
        if active && visible && !paused && !seeking {
            if !player.isMuted {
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
                if (isLive || player != nil) && loaded && active && !flying, case .second(true,_) = value { state = true }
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
    func box(_ bounds:CGSize) -> CGSize { asset.fitted(bounds) }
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
            stack.overlay(alignment:.top) {
                if soundPreview {
                    Image(systemName:"speaker.wave.3.fill").font(.title2)
                        .foregroundStyle(.white).padding(14).background(.black.opacity(0.7),in:Circle())
                        .padding(.top,16).allowsHitTesting(false)
                        .transition(reduce ? .opacity : .scale(scale:0.6).combined(with:.opacity))
                }
            }.animation(reduce ? nil : .easeOut(duration:0.18),value:soundPreview)
            if let player {
                MovieBar(player:player,paused:$paused,muted:$muted,seeking:$seeking,sync:syncPlayback)
            }
        }
        .onChange(of:held) { value in
            if isLive { trace("live held=\(value)") }
            if player != nil { syncPlayback(); trace("video held=\(value)") }
            if value {
                holdingLive = true
                if isLive { fetchLive() }
            } else { DispatchQueue.main.async { holdingLive = false } }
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

import SwiftUI
import UserNotifications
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
    init() { _ = ScannerStore.shared }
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
    static func read(_ asset: PHAsset,_ background: Bool) -> UIImage? {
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
            let side: CGFloat = attempt == 1 ? 256 : 448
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
        return Finding(mask: background ? mask | 16 : mask, words: words, modified: asset.modificationDate?.timeIntervalSince1970 ?? 0)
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
            base[id] = words
        }
    }
    func update(_ id: String, _ entry: Finding?) {
        guard let i = positions[id] else { return }
        for subject in Subject.allCases {
            if (entry?.mask ?? 0) & subject.rawValue != 0 { subjects[subject.rawValue,default:IndexSet()].insert(i) }
            else { subjects[subject.rawValue]?.remove(i) }
        }
        let words = (entry?.words ?? "") + (base[id] ?? "")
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
        let name = "RazSwipe-1.beta1-" + clock.string(from:Date()).replacingOccurrences(of:":",with:"-") + ".txt"
        let url = folder.appendingPathComponent(name)
        do {
            try Data().write(to:url,options:.withoutOverwriting)
            let file = try FileHandle(forWritingTo:url)
            lock.lock()
            writer = file
            lock.unlock()
            active = true
            write("START RazSwipe 1.beta1 iOS \(UIDevice.current.systemVersion)")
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
struct SwipeTutorial: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var page = 0
    @State private var demo = false
    @State private var drag = CGSize.zero
    @State private var feedback = ""
    private let steps: [(String,String,String,Pick?,CGSize)] = [
        ("Откройте блок","Выберите дату, альбом или случайную подборку. Коснитесь миниатюры, чтобы начать с неё. Размер сетки меняется в настройках.","square.grid.3x3.fill",nil,.zero),
        ("Влево · В корзину","Потяните карточку влево. Файл пока только отмечен для удаления.","arrow.left",.trash,CGSize(width:-92,height:0)),
        ("Вправо · Оставить","Смахните вправо, чтобы сохранить файл как есть и отметить его просмотренным.","arrow.right",.keep,CGSize(width:92,height:0)),
        ("Вверх · В избранное","Смахните вверх, чтобы отметить любимый кадр.","arrow.up",.star,CGSize(width:0,height:-84)),
        ("Вниз · В альбом","Смахните вниз. В галерее появится выбор альбома. Здесь можно просто потренироваться.","arrow.down",.album,CGSize(width:0,height:84)),
        ("Видео и Live Photo","Перематывайте видео ползунком. Звук переключается кнопкой динамика. Удерживайте Live Photo для воспроизведения.","livephoto",nil,.zero),
        ("Завершите просмотр","Нажмите «Выйти», чтобы применить решения и вернуться к миниатюрам. Проверьте запрос iOS на удаление. Ещё одно нажатие вернёт на главный экран.","checkmark.circle.fill",nil,.zero),
        ("Поиск по словам","Введите запрос, например «машины». Результаты пополняются по мере сканирования. Для уточнения меток оставьте приложение открытым. После разблокировки вернитесь в RazSwipe.","magnifyingglass",nil,.zero),
        ("Если поиск остановился","В настройках включите запись ошибок. Повторите проблему, вернитесь в приложение и остановите запись. Сохраните журнал для разбора.","doc.text.magnifyingglass",nil,.zero)
    ]
    var body: some View {
        let step = steps[page]
        VStack(spacing:16) {
            ProgressView(value:Double(page+1),total:Double(steps.count))
            ScrollView {
                VStack(spacing:14) {
                    Text(step.0).font(.title2.bold())
                    Text(step.1).multilineTextAlignment(.center)
                    ZStack {
                        RoundedRectangle(cornerRadius:24).fill(Color.secondary.opacity(0.08))
                        if let pick = step.3 {
                            Label(pick.rawValue,systemImage:pick.icon).foregroundStyle(pick.color).font(.headline)
                        }
                        VStack(spacing:8) {
                            Image(systemName:step.3 == nil ? step.2 : "mountain.2.fill").font(.system(size:44))
                            if step.3 != nil { Image(systemName:step.2).font(.title.bold()) }
                        }
                        .foregroundStyle(.white).frame(width:144,height:146)
                        .background(LinearGradient(colors:[.indigo,.blue],startPoint:.topLeading,endPoint:.bottomTrailing),in:RoundedRectangle(cornerRadius:22))
                        .scaleEffect(demo && step.3 == nil ? 1.12 : 1)
                        .offset(drag != .zero ? drag : (demo ? step.4 : .zero))
                        .gesture(DragGesture().onChanged { v in
                            if step.3 != nil { drag = v.translation }
                        }.onEnded { v in
                            guard let expected = step.3 else { return }
                            let actual = Pick.direction(v.translation)
                            feedback = Pick.progress(v.translation) < 1 ? "Потяните чуть дальше" : actual == expected ? "Верно! " + actual.rawValue : "Попробуйте ещё раз"
                            withAnimation(.spring()) { drag = .zero }
                        })
                    }.frame(height:320).clipped()
                    Text(feedback.isEmpty ? (step.3 == nil ? "" : "Попробуйте на карточке. Галерея не изменится.") : feedback).font(.callout).multilineTextAlignment(.center)
                }
            }
            HStack {
                Button("Назад") { page -= 1 }.disabled(page == 0)
                Spacer()
                Text("\(page+1) / \(steps.count)").monospacedDigit()
                Spacer()
                Button(page == steps.count-1 ? "Закрыть" : "Далее") {
                    if page == steps.count-1 { dismiss() } else { page += 1 }
                }.buttonStyle(.borderedProminent)
            }
        }.padding().navigationTitle("Инструкция").navigationBarTitleDisplayMode(.inline)
        .task(id:page) {
            feedback = ""; drag = .zero; demo = false
            guard !reduced else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds:1_100_000_000) } catch { return }
                if drag == .zero && feedback.isEmpty { withAnimation(.easeInOut(duration:0.72)) { demo.toggle() } }
            }
        }
    }
}


struct MatchScore: Codable {
    let modified: Double
    let distance: Float
}
struct PortraitSet: Codable, Identifiable {
    var id = UUID()
    var name: String
    var animal: Bool
    var examples = [String]()
    var excluded = Set<String>()
    var scores = [String:MatchScore]()
    var signature = ""
}
@MainActor final class PortraitShelf: ObservableObject {
    @Published var sets: [PortraitSet] = []
    @Published var warning = false
    private let file = FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("portraitSets1.json")
    init() {
        guard FileManager.default.fileExists(atPath:file.path) else { return }
        do { sets = try JSONDecoder().decode([PortraitSet].self,from:Data(contentsOf:file)) }
        catch { warning = true; failure("profiles load",error) }
    }
    func save() {
        do {
            try FileManager.default.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
            try JSONEncoder().encode(sets).write(to:file,options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication])
            warning = false
        } catch { warning = true; failure("profiles save",error) }
    }
}
enum Similarity {
    static func prints(_ asset:PHAsset, animal:Bool, sample:Bool) -> [VNFeaturePrintObservation] {
        guard let ui = ScanImage.read(asset,false) else { return [] }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width:ui.size.width*ui.scale,height:ui.size.height*ui.scale)
        guard size.width > 0, size.height > 0,
            let cg = UIGraphicsImageRenderer(size:size,format:format).image(actions:{ _ in
                ui.draw(in:CGRect(origin:.zero,size:size))
            }).cgImage else { return [] }
        do {
            let handler = VNImageRequestHandler(cgImage:cg,options:[:])
            let boxes:[CGRect]
            if animal {
                let request = VNRecognizeAnimalsRequest()
                try handler.perform([request])
                boxes = (request.results ?? []).map(\.boundingBox)
            } else {
                let request = VNDetectFaceRectanglesRequest()
                try handler.perform([request])
                boxes = (request.results ?? []).map(\.boundingBox)
            }
            if sample && boxes.count != 1 { return [] }
            var output = [VNFeaturePrintObservation]()
            for box in boxes where box.width > 0 && box.height > 0 {
                let rect = VNImageRectForNormalizedRect(CGRect(x:box.minX,y:1-box.maxY,width:box.width,height:box.height),cg.width,cg.height)
                guard let crop = cg.cropping(to:rect.integral) else { continue }
                let request = VNGenerateImageFeaturePrintRequest()
                request.revision = VNGenerateImageFeaturePrintRequestRevision1
                request.imageCropAndScaleOption = .scaleFit
                try VNImageRequestHandler(cgImage:crop,options:[:]).perform([request])
                if let p = request.results?.first { output.append(p) }
            }
            return output
        } catch { failure("similarity vision",error); return [] }
    }
    static func distance(_ values:[VNFeaturePrintObservation],_ refs:[VNFeaturePrintObservation]) -> Float? {
        var best = Float.infinity
        for p in values {
            for ref in refs {
                var d:Float = 0
                do { try p.computeDistance(&d,to:ref); best = min(d,best) }
                catch { failure("similarity distance",error) }
            }
        }
        return best.isFinite ? best : nil
    }
}

struct PortraitTiles: View {
    @StateObject private var shelf = PortraitShelf()
    @State private var selected:UUID?
    @State private var create = false
    @State private var name = ""
    let photos:[PHAsset]
    let index:LibraryIndex
    let feed:Feed
    let reload:()->Void
    func add(_ animal:Bool) {
        let title = name.trimmingCharacters(in:.whitespacesAndNewlines)
        let item = PortraitSet(name:title.isEmpty ? (animal ? "Питомец" : "Человек") : title,animal:animal)
        shelf.sets.append(item)
        shelf.save()
        selected = item.id
    }
    var body: some View {
        if shelf.warning { Text("Не удалось прочитать или сохранить подборки").foregroundStyle(.red) }
        LazyVGrid(columns:[GridItem(.flexible()),GridItem(.flexible())],spacing:12) {
            ForEach(shelf.sets) { item in
                Button { selected = item.id } label: {
                    ZStack(alignment:.bottomLeading) {
                        Color.indigo.opacity(0.35)
                        if let first = item.examples.first, let photo = photos.first(where:{$0.localIdentifier == first}) {
                            Cover(photo:photo).id(first)
                        }
                        Label(item.name,systemImage:item.animal ? "pawprint.fill" : "person.fill")
                            .lineLimit(1).padding(10).frame(maxWidth:.infinity,alignment:.leading).background(.ultraThinMaterial)
                    }.aspectRatio(1,contentMode:.fit).clipShape(RoundedRectangle(cornerRadius:20))
                }.buttonStyle(.plain)
            }
            Button { name = ""; create = true } label: {
                ZStack {
                    RoundedRectangle(cornerRadius:20).fill(Color.indigo.opacity(0.12))
                    VStack { Image(systemName:"plus").font(.largeTitle); Text("Создать") }
                }.aspectRatio(1,contentMode:.fit)
            }.disabled(shelf.warning && shelf.sets.isEmpty)
        }
        .alert("Новая подборка",isPresented:$create) {
            TextField("Имя",text:$name)
            Button("Человек") { add(false) }
            Button("Кошка или собака") { add(true) }
            Button("Отмена",role:.cancel) {}
        }
        .sheet(isPresented:Binding(get:{selected != nil},set:{if !$0 { selected = nil }}),onDismiss:reload) {
            if let i = shelf.sets.firstIndex(where:{$0.id == selected}) {
                PortraitPage(item:shelf.sets[i],photos:photos,index:index,feed:feed) { value in
                    guard let pos = shelf.sets.firstIndex(where:{$0.id == selected}) else { return }
                    if let value { shelf.sets[pos] = value } else { shelf.sets.remove(at:pos); selected = nil }
                    shelf.save()
                }.id(shelf.sets[i].id)
            }
        }
    }
}

struct PortraitPage: View {
    @State var item: PortraitSet
    let photos:[PHAsset]
    let index:LibraryIndex
    let feed:Feed
    let save:(PortraitSet?)->Void
    @Environment(\.dismiss) var dismiss
    @Environment(\.scenePhase) var phase
    @State private var found = false
    @State private var picked = [PhotosPickerItem]()
    @State private var matches = [PHAsset]()
    @State private var status = ""
    @State private var notice = ""
    @State private var draft = ""
    @State private var rename = false
    @State private var deleting = false
    @State private var removed = false
    @State private var review:Deck?
    @State private var run = UUID()
    @State private var paused = false
    @State private var seen = Set<String>()
    @AppStorage("matchThreshold1") private var limit:Double = 15
    @State private var lookup = [String:PHAsset]()
    func refresh() {
        let keys = item.scores.filter { pair in
            Double(pair.value.distance) <= limit && !seen.contains(pair.key) && !item.excluded.contains(pair.key) && !item.examples.contains(pair.key)
        }.sorted { $0.value.distance < $1.value.distance }
        matches = keys.compactMap { lookup[$0.key] }
    }
    func changed() {
        notice = ""
        item.scores.removeAll()
        matches.removeAll()
        item.signature = ""
        save(item)
        paused = false
        run = UUID()
    }
    @MainActor func search() async {
        guard !removed, !paused, phase == .active, review == nil else { return }
        if lookup.isEmpty {
            lookup = Dictionary(photos.map { ($0.localIdentifier,$0) },uniquingKeysWith:{a,_ in a})
        }
        seen = Set(UserDefaults.standard.stringArray(forKey:"seen") ?? [])
        let samples = item.examples.compactMap { lookup[$0] }
        let animal = item.animal
        guard !samples.isEmpty else { status = "Добавьте образцы"; matches = []; return }
        status = "Проверяю образцы…"
        let references = await Task.detached(priority:.utility) { () -> [(String,[VNFeaturePrintObservation])] in
            samples.map { a in
                autoreleasepool { (a.localIdentifier,Similarity.prints(a,animal:animal,sample:true)) }
            }
        }.value
        guard !Task.isCancelled else { return }
        let refs = references.flatMap { $0.1 }
        notice = refs.count < item.examples.count ? "Подходят \(refs.count) из \(item.examples.count). Используйте кадры с одним лицом или одним питомцем, доступные в «Фото»." : ""
        guard !refs.isEmpty else { status = "Нет подходящих образцов"; matches = []; return }
        let signature = references.filter { !$0.1.isEmpty }.map { pair in
            pair.0 + String(lookup[pair.0]?.modificationDate?.timeIntervalSince1970 ?? 0)
        }.joined(separator:"|")
        if signature != item.signature { item.scores = [:]; item.signature = signature }
        let samplesIDs = Set(item.examples)
        let mask = animal ? 12 : 3
        let db = ScannerStore.shared.entries
        var candidates = [PHAsset]()
        for a in photos {
            let id = a.localIdentifier
            if samplesIDs.contains(id) || seen.contains(id) || item.excluded.contains(id) { continue }
            let modified = a.modificationDate?.timeIntervalSince1970 ?? 0
            if item.scores[id]?.modified == modified { continue }
            item.scores[id] = nil
            if let prior = db[id], prior.modified == modified && prior.mask & mask == 0 { continue }
            candidates.append(a)
        }
        refresh()
        var skipped = 0
        var last = Date()
        trace("similarity start samples=\(refs.count) candidates=\(candidates.count)")
        for (i,a) in candidates.enumerated() {
            if Task.isCancelled { return }
            let d = await Task.detached(priority:.utility) {
                autoreleasepool { Similarity.distance(Similarity.prints(a,animal:animal,sample:false),refs) }
            }.value
            if Task.isCancelled { return }
            if let d {
                item.scores[a.localIdentifier] = MatchScore(modified:a.modificationDate?.timeIntervalSince1970 ?? 0,distance:d)
            } else { skipped += 1 }
            if i == 0 || Date().timeIntervalSince(last) > 1 {
                status = "Сравнение · \(i+1) из \(candidates.count)"
                refresh()
                last = Date()
            }
            if i % 250 == 249 { save(item) }
        }
        refresh()
        save(item)
        status = skipped == 0 ? "Сравнение завершено" : "Без сравнения · \(skipped)"
        trace("similarity complete skipped=\(skipped) results=\(matches.count)")
    }
    var samplesView: some View {
        VStack {
            Text("Добавьте несколько фото с одним лицом или одним питомцем. Первый кадр станет обложкой. Удаление образца не меняет медиатеку.").font(.footnote).foregroundStyle(.secondary)
            PhotosPicker(selection:$picked,matching:.images,photoLibrary:.shared()) {
                Label("Добавить фотографии",systemImage:"plus.circle.fill")
            }.buttonStyle(.borderedProminent)
            .onChange(of:picked) { values in
                guard !values.isEmpty else { return }
                var count = 0
                for v in values {
                    if let id = v.itemIdentifier, lookup[id] != nil, !item.examples.contains(id) {
                        item.examples.append(id); count += 1
                    }
                }
                picked = []
                if count > 0 { changed() }
                else { notice = "Фото уже добавлены или недоступны. Проверьте доступ к медиатеке." }
            }
            ScrollView {
                LazyVGrid(columns:Array(repeating:GridItem(.flexible()),count:3)) {
                    ForEach(item.examples,id:\.self) { id in
                        ZStack(alignment:.topTrailing) {
                            Color.secondary.opacity(0.15)
                            if let a = lookup[id] { Cover(photo:a) }
                            Button { item.examples.removeAll { $0 == id }; changed() } label: {
                                Image(systemName:"xmark.circle.fill").font(.title2).symbolRenderingMode(.palette).foregroundStyle(.white,.black.opacity(0.7)).padding(5)
                            }.accessibilityLabel("Убрать образец")
                        }.aspectRatio(1,contentMode:.fit).clipShape(RoundedRectangle(cornerRadius:12))
                    }
                }
            }
        }
    }
    var resultsView: some View {
        VStack {
            HStack {
                Text("Строже").font(.caption)
                Slider(value:$limit,in:5...30,step:1).onChange(of:limit) { _ in refresh() }
                Text("Шире").font(.caption)
            }
            Text("Сначала самые похожие. Проверьте совпадения. Крестик скрывает кадр только в этой подборке.").font(.footnote).foregroundStyle(.secondary)
            Button("Начать проверку · \(matches.count)") { open(0) }.buttonStyle(.borderedProminent).disabled(matches.isEmpty)
            ScrollView {
                LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:3),count:4),spacing:3) {
                    ForEach(matches,id:\.localIdentifier) { asset in
                        ZStack(alignment:.topTrailing) {
                            Button { if let i = matches.firstIndex(of:asset) { open(i) } } label: {
                                Color.secondary.opacity(0.15).overlay(Cover(photo:asset)).aspectRatio(1,contentMode:.fit).clipped()
                            }
                            Button {
                                item.excluded.insert(asset.localIdentifier)
                                refresh(); save(item)
                            } label: { Image(systemName:"xmark.circle.fill").font(.title3).foregroundStyle(.white,.black).padding(5) }.accessibilityLabel("Не совпадает")
                        }
                    }
                }
            }
        }
    }
    func open(_ i:Int) {
        guard matches.indices.contains(i) else { return }
        let ordered = Array(matches[i...]) + Array(matches.prefix(i))
        review = Deck(title:item.name,photos:ordered,key:"profile-"+item.id.uuidString)
    }
    var body: some View {
        NavigationStack {
            VStack {
                Picker("Раздел",selection:$found) {
                    Text("Ваши данные").tag(false)
                    Text("Найденные данные").tag(true)
                }.pickerStyle(.segmented)
                HStack {
                    Text(paused ? "На паузе" : status).font(.caption)
                    Spacer()
                    if !item.examples.isEmpty {
                        Button(paused ? "Продолжить" : "Пауза") { paused.toggle(); run = UUID() }
                        Button { paused = false; run = UUID() } label: { Image(systemName:"arrow.clockwise") }.accessibilityLabel("Повторить поиск")
                    }
                }
                if !notice.isEmpty { Text(notice).font(.caption).foregroundStyle(.orange) }
                if found { resultsView } else { samplesView }
            }.padding(.horizontal).navigationTitle(item.name).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("Выйти") { dismiss() } }
                ToolbarItem(placement:.primaryAction) {
                    Menu {
                        Button("Переименовать") { draft = item.name; rename = true }
                        Button("Вернуть скрытые") { item.excluded = []; refresh(); save(item); run = UUID() }
                        Button("Удалить подборку",role:.destructive) { deleting = true }
                    } label: { Image(systemName:"ellipsis.circle") }
                }
            }
            .alert("Переименовать",isPresented:$rename) {
                TextField("Имя",text:$draft)
                Button("Сохранить") {
                    let title = draft.trimmingCharacters(in:.whitespacesAndNewlines)
                    if !title.isEmpty { item.name = title; save(item) }
                }
                Button("Отмена",role:.cancel) {}
            }
            .alert("Удалить подборку? Фото останутся в галерее.",isPresented:$deleting) {
                Button("Удалить",role:.destructive) { removed = true; save(nil) }
                Button("Отмена",role:.cancel) {}
            }
        }
        .task(id:run) { await search() }
        .onChange(of:phase) { _ in if !removed { save(item) }; run = UUID() }
        .onChange(of:review?.id) { _ in run = UUID() }
        .onDisappear { if !removed { save(item) } }
        .fullScreenCover(item:$review,onDismiss:{
            seen = Set(UserDefaults.standard.stringArray(forKey:"seen") ?? [])
            refresh()
            run = UUID()
        }) { Review(deck:$0,index:index,feed:feed) }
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
    @State private var showRecent = true
    @State private var homeTab = 0
    @FocusState private var typing: Bool
    var animation: Animation? { reduce ? nil : .spring(response: 0.35, dampingFraction: 0.87) }
    @State private var engine = IncrementalSearch()
    @StateObject private var additions = Feed()
    func refreshResults(_ batch: [String:Finding]? = nil) {
        let terms = Array(Set(prefs.recent + (query.isEmpty ? [] : [query])))
        let source = photos
        let catalog = index
        let names = [String:String]()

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

                search.reset(source,catalog,names,terms)
                for asset in source { search.update(asset.localIdentifier,initial[asset.localIdentifier]) }
            }
            let found = terms.map { term in
                catalog.history.make("q"+term,term,(search.hits[term] ?? IndexSet()).map { source[$0] })
            }
            let classified = Subject.allCases.map { subject in
                catalog.history.make(subject.key,subject.title,(search.subjects[subject.rawValue] ?? IndexSet()).map { source[$0] })
            }
            DispatchQueue.main.async {
                guard token == searchID else { return }
                trace("search results sets=\(found.count) matches=\(found.reduce(0) { $0 + $1.total })")
                results = found
                people = classified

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
        .onAppear { reload() }
        .task { await UpdateNotice.shared.schedule() }
        .onChange(of: homeTab) { trace("tab \($0)"); refreshResults() }
        .onReceive(NotificationCenter.default.publisher(for:UIApplication.didReceiveMemoryWarningNotification)) { _ in trace("WARN memory pressure") }
        .onChange(of: phase) { value in
            trace("phase \(value) granted=\(scan.systemTask) running=\(scan.running) lowPower=\(ProcessInfo.processInfo.isLowPowerModeEnabled) thermal=\(ProcessInfo.processInfo.thermalState.rawValue)")
            if value == .inactive || value == .background { scan.background() }
            if value == .active {
                Task { await UpdateNotice.shared.schedule() }
                scan.endTicket()
                if PHPhotoLibrary.authorizationStatus(for: .readWrite) != status { reload() }
                else if scan.resume && !scan.running { scan.start(photos) }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for:UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in scan.checkpoint() }
        .onReceive(NotificationCenter.default.publisher(for:UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in
            trace("protected data restored resume=\(scan.resume)")
            if scan.resume && !scan.running && phase == .active { scan.start(photos) }
        }
        .onReceive(scan.updates) { batch in refreshResults(batch) }
        .onChange(of: showSubjects) { open in
            if open { scan.start(photos); refreshResults() }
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
                            LayoutEditor(prefs: prefs,title:"Разделы",keys:Preferences.sections,labels:[:])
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
                    LabeledContent("Версия",value:"1.beta1")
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
            default: panel(part,icon:"pawprint",open:$showSubjects,groups:prefs.decks(part,people),subjects:true)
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
                        if !subjects { Text("\(groups.count)").foregroundStyle(.secondary) }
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
                    else { grid(groups) }
                    if subjects { PortraitTiles(photos:photos,index:index,feed:additions,reload:reload) }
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
    @AppStorage("aspect07") var aspect = 0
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
                returnToGrid(saved:true)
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

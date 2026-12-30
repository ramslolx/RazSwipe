import SwiftUI
import Photos
import Vision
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
    var body: some Scene { WindowGroup { Home() } }
}

struct Deck: Identifiable {
    let id = UUID()
    let title: String
    let photos: [PHAsset]
    var random = false
    var kind: Kind? = nil
    var done = 0
    var cover: PHAsset? = nil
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
                    done: items.count - left.count + (missing[key] ?? 0), cover: left.first ?? items.first)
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
    static func classify(_ asset: PHAsset) -> Int? {
        let opts = PHImageRequestOptions()
        opts.isSynchronous = true
        opts.isNetworkAccessAllowed = false
        opts.resizeMode = .fast
        opts.deliveryMode = .highQualityFormat
        var image: UIImage?
        PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 560, height: 560),
            contentMode: .aspectFit, options: opts) { value, _ in image = value }
        guard let image, let cg = image.cgImage else { return nil }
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
        do {
            try VNImageRequestHandler(cgImage: cg, orientation: orientation, options: [:]).perform([faces, pets])
        } catch { return nil }
        let count = faces.results?.count ?? 0
        var mask = count > 1 ? Subject.group.rawValue : (count == 1 ? Subject.person.rawValue : 0)
        for observation in pets.results ?? [] {
            guard let label = observation.labels.first, label.confidence >= 0.55 else { continue }
            if label.identifier.lowercased() == "cat" { mask |= Subject.cat.rawValue }
            if label.identifier.lowercased() == "dog" { mask |= Subject.dog.rawValue }
        }
        return mask
    }
}

struct SubjectPanel: View {
    let assets: [PHAsset]
    let history: History
    let grid: ([Deck]) -> AnyView
    @State private var count = 0
    @State private var skipped = 0
    @State private var groups = [Deck]()
    @State private var complete = false
    @State private var pass = UUID()
    var body: some View {
        VStack(spacing: 12) {
            if !complete {
                ProgressView(value: Double(count), total: Double(max(1,assets.count)))
                Text("Поиск на iPhone · \(count) из \(assets.count)").font(.caption)
            }
            grid(groups)
            if complete && groups.isEmpty { Text("Люди и животные не найдены").font(.footnote) }
            if skipped > 0 {
                Text("Недоступно миниатюр: \(skipped)").font(.caption)
                if complete { Button("Повторить поиск") { pass = UUID() } }
            }
            Text("Поиск по лицам и питомцам на миниатюрах. Для видео проверяется обложка.")
                .font(.caption).foregroundStyle(.secondary)
        }.task(id: pass) {
            complete = false
            let task = Task.detached(priority: .utility) { [self] in
                var cache = UserDefaults.standard.dictionary(forKey: "subjects04") as? [String: Int] ?? [:]
                var sets = [Int: [PHAsset]]()
                var missed = 0
                var changed = false
                var last = Date()
                defer { if changed { UserDefaults.standard.set(cache, forKey: "subjects04") } }
                for (n,item) in assets.enumerated() {
                    if Task.isCancelled { return }
                    let id = item.localIdentifier
                    if cache[id] == nil {
                        cache[id] = autoreleasepool { Subject.classify(item) }
                        changed = true
                    }
                    if let bits = cache[id] {
                        for subject in Subject.allCases where bits & subject.rawValue != 0 {
                            sets[subject.rawValue, default: []].append(item)
                        }
                    } else { missed += 1 }
                    if Date().timeIntervalSince(last) > 1.5 || n + 1 == assets.count {
                        let decks = Subject.allCases.map { history.make($0.key, $0.title, sets[$0.rawValue] ?? []) }.filter { $0.total > 0 }
                        if changed { UserDefaults.standard.set(cache, forKey: "subjects04"); changed = false }
                        let unavailable = missed
                        await MainActor.run {
                            if !Task.isCancelled { groups = decks; count = n + 1; skipped = unavailable }
                        }
                        last = Date()
                    }
                }
                if assets.isEmpty {
                    let decks = Subject.allCases.map { history.make($0.key, $0.title, []) }.filter { $0.total > 0 }
                    await MainActor.run { groups = decks }
                }
            }
            await withTaskCancellationHandler(operation: { await task.value }, onCancel: { task.cancel() })
            if !Task.isCancelled { complete = true }
        }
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

struct Home: View {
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
        status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard status == .authorized || status == .limited else {
            loading = false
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
                index = catalog
                photos = items
                months = sections
                loading = false
            }
        }
    }


    func grid(_ decks: [Deck]) -> some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible())], spacing: 12) {
            ForEach(decks) { group in
                Button { deck = group } label: {
                    Tile(group: group, wide: false).contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(group.photos.isEmpty)
            }
        }
    }

    var body: some View {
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
                            library
                        }
                    }
                    Text("RazSwipe  ·  0.4").font(.footnote).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity).padding(.vertical, 16)
                }.padding()
            }
            .navigationTitle("RazSwipe")
            .toolbar { Button { reload() } label: { Label("Обновить", systemImage: "arrow.clockwise") }.disabled(loading) }
            .alert("Сбросить историю просмотра?", isPresented: $reset) {
                Button("Сбросить", role: .destructive) {
                    History.removed = [:]
                    UserDefaults.standard.removeObject(forKey: "seen")
                    reload()
                }
                Button("Отмена", role: .cancel) {}
            } message: { Text("Фото и альбомы не изменятся.") }
            .fullScreenCover(item: $deck, onDismiss: { reload() }) { Review(deck: $0, index: index) }
        }.onAppear { reload() }
        .onChange(of: phase) { if $0 == .active { reload() } }
    }

    @ViewBuilder var library: some View {
        Button { deck = index.allMedia } label: {
            Tile(group: index.allMedia, wide: true)
        }.buttonStyle(.plain).disabled(index.allMedia.photos.isEmpty)
        if index.allMedia.total == 0 { Text("Нет доступных материалов") }
        panel("Даты", icon: "calendar", open: $expanded, groups: months)
        panel("Альбомы", icon: "rectangle.stack", open: $showAlbums, groups: index.tiles)
        Text("Типы медиа").font(.title2.bold())
        grid(index.categories)
        panel("Люди и животные", icon: "pawprint", open: $showSubjects, groups: [], subjects: true)
        Button("Начать просмотр заново") { reset = true }.font(.subheadline)
    }

    func panel(_ title: String, icon: String, open: Binding<Bool>, groups: [Deck], subjects: Bool = false) -> some View {
        VStack(spacing: 10) {
            Button { open.wrappedValue.toggle() } label: {
                HStack {
                    Label(title, systemImage: icon).font(.headline)
                    Spacer()
                    if !subjects { Text("\(groups.count)").foregroundStyle(.secondary) }
                    Image(systemName: open.wrappedValue ? "chevron.up" : "chevron.down")
                }.padding(.horizontal, 4).frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(.plain).contentShape(Rectangle()).zIndex(2)
            if open.wrappedValue {
                if subjects {
                    if deck == nil && phase == .active {
                        SubjectPanel(assets: photos, history: index.history) { AnyView(grid($0)) }
                    }
                } else if groups.isEmpty { Text("Пока пусто").foregroundStyle(.secondary) }
                else { grid(groups) }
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

struct Review: View {
    let deck: Deck
    let index: LibraryIndex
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
        selecting = false
    }
    func choose(_ pick: Pick) {
        guard !busy, let asset = current, ready == asset.localIdentifier else { return }
        if pick == .trash && !asset.canPerform(.delete) || pick == .star && !asset.isFavorite && !asset.canPerform(.properties) {
            error = "iOS не разрешает это действие для этого файла."
            return
        }
        if pick == .album { newName = ""; selecting = true }
        else { record(Decision(pick: pick)) }
    }
    func apply() {
        guard !busy else { return }
        if choices.isEmpty { dismiss(); return }
        busy = true
        let pairs = Array(zip(queue, choices))
        let trash = pairs.filter { $0.1.pick == .trash }.map { $0.0 }
        let labels = UserDefaults.standard.dictionary(forKey: "subjects04") as? [String: Int] ?? [:]
        var removed = History.removed
        for item in trash {
            let id = item.localIdentifier
            var keys = ["all", History.month(item), "k\((index.types[id] ?? .photo).rawValue)"]
            if item.isFavorite { keys.append("fav") }
            for album in index.membership[id] ?? [] { keys.append("a" + album) }
            for subject in Subject.allCases where (labels[id] ?? 0) & subject.rawValue != 0 { keys.append(subject.key) }
            removed[id] = keys
        }
        let stars = pairs.filter { $0.1.pick == .star && !$0.0.isFavorite }.map { $0.0 }
        let existing = Dictionary(grouping: pairs.filter { $0.1.target != nil }) { $0.1.target!.localIdentifier }
        let fresh = Dictionary(grouping: pairs.filter { $0.1.newName != nil }) { $0.1.newName! }
        Task { @MainActor in
            defer { busy = false }
            do {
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
                if !trash.isEmpty { History.removed = removed }
                var seen = Set(UserDefaults.standard.stringArray(forKey: "seen") ?? [])
                seen.formUnion(pairs.map { $0.0.localIdentifier })
                UserDefaults.standard.set(Array(seen), forKey: "seen")
                dismiss()
            } catch { self.error = error.localizedDescription }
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
                Button { choose(p) } label: {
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
        VStack(spacing: 12) {
            HStack {
                Button("Выйти") { apply() }.bold()
                Spacer()
                Text("\(min(choices.count + 1, queue.count))/\(queue.count)").monospacedDigit().bold()
                Spacer()
                Button { filters = true } label: {
                    Image(systemName: allowed.count == 4 ? "gearshape" : "gearshape.fill").frame(width: 40, height: 44)
                }.accessibilityLabel("Фильтр медиа")
                Button {
                    if let last = queue.prefix(choices.count).last, let kind = index.types[last.localIdentifier] {
                        if allowed.insert(kind).inserted { lastSelection = allowed; rebuild() }
                    }
                    ready = nil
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
                Card(asset: asset, kind: index.types[asset.localIdentifier] ?? .photo,
                     active: !filters && !selecting && !busy && phase == .active,
                     muted: $muted, ready: $ready, choose: choose).id(asset.localIdentifier)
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
        .onAppear {
            if queue.isEmpty && choices.isEmpty {
                random = deck.random
                rebuild()
            }
        }
        .onChange(of: random) { _ in rebuild() }
        .sheet(isPresented: $filters, onDismiss: {
            if lastSelection != allowed { rebuild(); lastSelection = allowed }
        }) { filterSheet }
        .sheet(isPresented: $selecting) { albumSheet }
        .alert("Изменения не сохранены", isPresented: Binding(get: { !error.isEmpty }, set: { if !$0 { error = "" } })) {
            Button("Вернуться к просмотру", role: .cancel) {}
            Button("Выйти без сохранения", role: .destructive) { dismiss() }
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

struct Card: View {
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
        if active && visible && !paused {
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
        failed = false
        let key = UUID()
        token = key
        if kind == .video { loadVideo(key); return }
        if kind == .gif { loadAnimation(key); return }
        let opts = PHImageRequestOptions()
        opts.isNetworkAccessAllowed = true
        opts.deliveryMode = .highQualityFormat
        opts.resizeMode = .fast
        request = PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 1600, height: 1600), contentMode: .aspectFit, options: opts) { result, _ in
            DispatchQueue.main.async {
                guard token == key else { return }
                image = result
                failed = result == nil
                if result != nil { ready = asset.localIdentifier }
            }
        }
    }
    var body: some View {
        ZStack {
            Color.black
            if let player {
                Playback(player: player)
                if !loaded { ProgressView().tint(.white) }
            } else if let animation {
                AnimatedFrame(source: animation, active: active)
            } else if let image {
                Image(uiImage: image).resizable().scaledToFit()
            } else if failed {
                Button("Загрузить ещё раз") { load() }.buttonStyle(.borderedProminent)
            } else { ProgressView().tint(.white) }
            if loaded {
                let p = Pick.direction(delta)
                let progress = Pick.progress(delta)
                Label(p.rawValue, systemImage: p.icon).bold().padding().background(p.color, in: Capsule()).foregroundColor(.white)
                    .opacity(progress).scaleEffect(0.82 + 0.18 * progress)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 24))
        .rotationEffect(.degrees(Double(delta.width / 30))).offset(delta)
        .gesture(DragGesture(minimumDistance: 2).updating($delta) { v, state, _ in state = v.translation }
            .onEnded { v in if loaded, Pick.progress(v.translation) >= 1 { choose(Pick.direction(v.translation)) } })
        .overlay(alignment: .bottomTrailing) {
            if player != nil {
                HStack(spacing: 10) {
                    Button { paused.toggle(); syncPlayback() } label: {
                        Image(systemName: paused ? "play.fill" : "pause.fill").frame(width: 44, height: 44)
                    }.accessibilityLabel(paused ? "Играть" : "Пауза")
                    Button { muted.toggle() } label: {
                        Image(systemName: muted ? "speaker.slash.fill" : "speaker.wave.2.fill").frame(width: 44, height: 44)
                    }.accessibilityLabel(muted ? "Включить звук" : "Выключить звук")
                }.foregroundStyle(.white).background(.black.opacity(0.6), in: Capsule()).padding(14)
            }
        }
        .onChange(of: active) { _ in syncPlayback() }
        .onChange(of: muted) { _ in syncPlayback() }
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)) { event in
            guard let item = event.object as? AVPlayerItem, item === player?.currentItem else { return }
            player?.seek(to: .zero)
            syncPlayback()
        }
        .onAppear { visible = true; load() }.onDisappear {
            visible = false
            playerStatus?.invalidate()
            player?.pause()
            player = nil
            animation = nil
            token = UUID()
            if let request { PHImageManager.default().cancelImageRequest(request) }
        }
    }
}

import SwiftUI
import Photos

@main
struct RazSwipe: App {
    var body: some Scene { WindowGroup { Home() } }
}

struct Deck: Identifiable {
    let id = UUID()
    let title: String
    let photos: [PHAsset]
}

struct LibraryIndex {
    var albums = [PHAssetCollection]()
    var membership = [String: Set<String>]()
    var tiles = [Deck]()
    init() {}
    init(_ photos: [PHAsset], options: PHFetchOptions) {
        let available = Set(photos.map(\.localIdentifier))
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
            if !remaining.isEmpty {
                tiles.append(Deck(title: album.localizedTitle ?? "Альбом", photos: remaining))
            }
        }
        let favorites = photos.filter(\.isFavorite)
        if !favorites.isEmpty { tiles.insert(Deck(title: "Избранное", photos: favorites), at: 0) }
    }
}

struct Home: View {
    @State private var index = LibraryIndex()
    @State private var expanded = false
    @AppStorage("shuffleMonths") private var shuffleMonths = false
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
            let seen = Set(UserDefaults.standard.stringArray(forKey: "seen") ?? [])
            let options = PHFetchOptions()
            options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
            options.includeAllBurstAssets = true
            let result = PHAsset.fetchAssets(with: .image, options: options)
            var list = [PHAsset]()
            result.enumerateObjects { asset, _, _ in
                if !seen.contains(asset.localIdentifier) { list.append(asset) }
            }
            let cal = Calendar(identifier: .gregorian)
            let groups = Dictionary(grouping: list) { asset in
                asset.creationDate.flatMap { cal.dateInterval(of: .month, for: $0)?.start } ?? Date.distantPast
            }
            let fmt = DateFormatter()
            fmt.locale = Locale(identifier: "ru_RU")
            fmt.dateFormat = "LLLL yyyy"
            let sections = groups.keys.sorted(by: >).map { date in
                Deck(title: date == .distantPast ? "Без даты" : fmt.string(from: date).capitalized,
                     photos: groups[date] ?? [])
            }
            let items = list
            let catalog = LibraryIndex(items, options: options)
            DispatchQueue.main.async {
                guard generation == token else { return }
                index = catalog
                photos = items
                months = sections
                loading = false
            }
        }
    }


    func grid(_ decks: [Deck], shuffle: Bool) -> some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible())], spacing: 12) {
            ForEach(decks) { group in
                Button {
                    deck = shuffle ? Deck(title: group.title, photos: group.photos.shuffled()) : group
                } label: {
                    Color.secondary.opacity(0.12).aspectRatio(1, contentMode: .fit)
                        .overlay { if let first = group.photos.first { Cover(photo: first) } }
                        .overlay {
                            LinearGradient(colors: [.clear, .black.opacity(0.82)], startPoint: .center, endPoint: .bottom)
                        }
                        .overlay(alignment: .bottomLeading) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(group.title).font(.headline).lineLimit(2).minimumScaleFactor(0.8)
                                Text("\(group.photos.count) фото").font(.caption.monospacedDigit())
                            }.foregroundStyle(.white).padding(12)
                        }.clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                }.buttonStyle(.plain)
            }
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if loading { ProgressView("Загрузка…").frame(maxWidth: .infinity) }
                    else if status == .notDetermined {
                        Button("Разрешить доступ к фото") {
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
                    Text("RazSwipe  ·  0.2").font(.footnote).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity).padding(.vertical, 16)
                }.padding()
            }
            .navigationTitle("RazSwipe")
            .toolbar { Button { reload() } label: { Label("Обновить", systemImage: "arrow.clockwise") }.disabled(loading) }
            .alert("Сбросить историю просмотра?", isPresented: $reset) {
                Button("Сбросить", role: .destructive) {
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
        Button {
            deck = Deck(title: "Случайные фото", photos: photos.shuffled())
        } label: {
            GeometryReader { geo in
                let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
                ZStack {
                    LinearGradient(colors: [.indigo, .black], startPoint: .topLeading, endPoint: .bottomTrailing)
                    if let first = photos.first {
                        Cover(photo: first).id(first.localIdentifier).saturation(1.25)
                    }
                    Color.black.opacity(0.32)
                    if #available(iOS 26.0, *) {
                        Color.clear.glassEffect(.regular.tint(Color.black.opacity(0.18)).interactive(), in: shape)
                    } else {
                        shape.fill(.ultraThinMaterial).environment(\.colorScheme, .dark)
                    }
                    HStack {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Случайные фото").font(.title2.bold()).minimumScaleFactor(0.75)
                            Text("Осталось \(photos.count)").font(.subheadline.monospacedDigit())
                        }
                        Spacer()
                        Image(systemName: "shuffle").font(.largeTitle.bold())
                    }.foregroundStyle(.white).shadow(radius: 5).padding(20)
                }.frame(width: geo.size.width, height: max(1, (geo.size.width - 12) / 2))
                .clipShape(shape).overlay(shape.strokeBorder(.white.opacity(0.32)))
            }.aspectRatio(2, contentMode: .fit).padding(.bottom, -6)
        }.buttonStyle(.plain).disabled(photos.isEmpty)
        if photos.isEmpty { Text("Нет доступных неразобранных фото") }
        Button {
            withAnimation(.easeInOut(duration: 0.24)) { expanded.toggle() }
        } label: {
            HStack {
                Label("Даты", systemImage: "calendar").font(.headline)
                Spacer()
                Image(systemName: "chevron.down").rotationEffect(.degrees(expanded ? 180 : 0))
            }.padding().background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 16))
        }.buttonStyle(.plain)
        if expanded {
            Picker("Порядок", selection: $shuffleMonths) {
                Text("Сначала новые").tag(false)
                Text("Случайно").tag(true)
            }.pickerStyle(.segmented)
            grid(months, shuffle: shuffleMonths)
        }
        Text("Альбомы").font(.title2.bold())
        if index.tiles.isEmpty { Text("В альбомах нет новых фото").foregroundStyle(.secondary) }
        grid(index.tiles, shuffle: false)
        Button("Начать просмотр заново") { reset = true }.font(.subheadline)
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
        }.onAppear {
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
    var current: PHAsset? { choices.count < deck.photos.count ? deck.photos[choices.count] : nil }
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
            error = "iOS не разрешает это действие для данного снимка."
            return
        }
        if pick == .album { newName = ""; selecting = true }
        else { record(Decision(pick: pick)) }
    }
    func apply() {
        guard !busy else { return }
        if choices.isEmpty { dismiss(); return }
        busy = true
        let pairs = Array(zip(deck.photos, choices))
        let trash = pairs.filter { $0.1.pick == .trash }.map { $0.0 }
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
                Text("\(min(choices.count + 1, deck.photos.count))/\(deck.photos.count)").monospacedDigit().bold()
                Spacer()
                Button { ready = nil; _ = choices.popLast() } label: {
                    Image(systemName: "arrow.uturn.backward").frame(width: 50, height: 44)
                }.accessibilityLabel("Отменить свайп").disabled(choices.isEmpty)
            }
            ProgressView(value: Double(choices.count), total: Double(deck.photos.count))
            Text(deck.title).font(.headline).lineLimit(1)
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
                Card(asset: asset, ready: $ready, choose: choose).id(asset.localIdentifier)
            } else {
                Spacer()
                Label("Все фото просмотрены", systemImage: "checkmark.circle").font(.headline)
                Spacer()
            }
            controls
            Text("При выходе выбор применится").font(.footnote).foregroundStyle(.secondary)
        }.padding().disabled(busy).interactiveDismissDisabled()
        .overlay { if busy { ProgressView("Сохранение…").padding().background(.regularMaterial) } }
        .sheet(isPresented: $selecting) { albumSheet }
        .alert("Изменения не сохранены", isPresented: Binding(get: { !error.isEmpty }, set: { if !$0 { error = "" } })) {
            Button("Вернуться к фото", role: .cancel) {}
            Button("Выйти без сохранения", role: .destructive) { dismiss() }
        } message: { Text(error) }
    }
}

struct Card: View {
    let asset: PHAsset
    @Binding var ready: String?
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
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
            } else if failed {
                Button("Загрузить ещё раз") { load() }.buttonStyle(.borderedProminent)
            } else { ProgressView().tint(.white) }
            if image != nil {
                let p = Pick.direction(delta)
                let progress = Pick.progress(delta)
                Label(p.rawValue, systemImage: p.icon).bold().padding().background(p.color, in: Capsule()).foregroundColor(.white)
                    .opacity(progress).scaleEffect(0.82 + 0.18 * progress)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 24))
        .rotationEffect(.degrees(Double(delta.width / 30))).offset(delta)
        .gesture(DragGesture(minimumDistance: 2).updating($delta) { v, state, _ in state = v.translation }
            .onEnded { v in if image != nil, Pick.progress(v.translation) >= 1 { choose(Pick.direction(v.translation)) } })
        .onAppear { load() }.onDisappear {
            token = UUID()
            if let request { PHImageManager.default().cancelImageRequest(request) }
        }
    }
}

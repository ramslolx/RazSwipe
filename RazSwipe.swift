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

struct Home: View {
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
            DispatchQueue.main.async {
                guard generation == token else { return }
                photos = items
                months = sections
                loading = false
            }
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if loading { ProgressView("Загрузка…") }
                else if status == .notDetermined {
                    Button("Разрешить доступ к фото") {
                        PHPhotoLibrary.requestAuthorization(for: .readWrite) { _ in
                            DispatchQueue.main.async { reload() }
                        }
                    }
                } else {
                    if status != .authorized {
                        Button("Настроить доступ к фото") {
                            UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!)
                        }
                    }
                    if status == .limited || status == .authorized {
                        Section {
                            Button {
                                deck = Deck(title: "Вразброс", photos: photos.shuffled())
                            } label: {
                                VStack(alignment: .leading, spacing: 12) {
                                    Image(systemName: "shuffle").font(.title)
                                    Text("Случайные фото").font(.title2.bold())
                                    Text("Осталось \(photos.count)").font(.subheadline)
                                }.foregroundColor(.white).padding(.vertical, 12)
                            }.listRowBackground(LinearGradient(colors: [.indigo, .purple], startPoint: .leading, endPoint: .trailing))
                            .disabled(photos.isEmpty)
                        }
                        Section("По месяцам") {
                            if months.isEmpty { Text("Нет доступных неразобранных фото") }
                            ForEach(months) { month in
                                Button { deck = month } label: {
                                    HStack {
                                        Image(systemName: "calendar").foregroundColor(.indigo)
                                        Text(month.title).foregroundColor(.primary)
                                        Spacer()
                                        Text("\(month.photos.count)").foregroundColor(.secondary)
                                        Image(systemName: "chevron.right").font(.caption)
                                    }.padding(.vertical, 6)
                                }
                            }
                        }
                        Button("Начать просмотр заново") { reset = true }
                    }
                }
            }
            .navigationTitle("RazSwipe")
            .toolbar { Button("Обновить") { reload() }.disabled(loading) }
            .alert("Сбросить историю просмотра?", isPresented: $reset) {
                Button("Сбросить", role: .destructive) {
                    UserDefaults.standard.removeObject(forKey: "seen")
                    reload()
                }
                Button("Отмена", role: .cancel) {}
            } message: { Text("Фото и избранное не изменятся.") }
            .fullScreenCover(item: $deck, onDismiss: { reload() }) { Review(deck: $0) }
        }.onAppear { reload() }
        .onChange(of: phase) { if $0 == .active { reload() } }
    }
}

enum Pick: String, CaseIterable {
    case trash = "Корзина", star = "Избранное", keep = "Оставить"
    var color: Color { self == .trash ? .red : self == .star ? .pink : .green }
    var icon: String { self == .trash ? "trash" : self == .star ? "heart.fill" : "checkmark" }
    static func from(_ d: CGSize) -> Pick? {
        if abs(d.width) > abs(d.height) && abs(d.width) >= 70 { return d.width < 0 ? .trash : .keep }
        if -d.height >= max(70, abs(d.width)) { return .star }
        return nil
    }
}

struct Review: View {
    let deck: Deck
    @Environment(\.dismiss) var dismiss
    @State private var picks = [Pick]()
    @State private var ready: String?
    @State private var confirm = false
    @State private var discard = false
    @State private var busy = false
    @State private var error = ""
    var current: PHAsset? { picks.count < deck.photos.count ? deck.photos[picks.count] : nil }
    func choose(_ pick: Pick) {
        guard !busy, let asset = current, ready == asset.localIdentifier else { return }
        if pick == .trash && !asset.canPerform(.delete) || pick == .star && !asset.isFavorite && !asset.canPerform(.properties) {
            error = "iOS не разрешает это действие для данного снимка."
            return
        }
        ready = nil
        picks.append(pick)
    }
    func apply() {
        guard !busy else { return }
        busy = true
        let pairs = Array(zip(deck.photos, picks))
        let trash = pairs.filter { $0.1 == .trash }.map { $0.0 }
        let stars = pairs.filter { $0.1 == .star && !$0.0.isFavorite }.map { $0.0 }
        Task { @MainActor in
            defer { busy = false }
            do {
                if !trash.isEmpty || !stars.isEmpty {
                    try await PHPhotoLibrary.shared().performChanges {
                        if !trash.isEmpty { PHAssetChangeRequest.deleteAssets(trash as NSArray) }
                        for photo in stars { PHAssetChangeRequest(for: photo).isFavorite = true }
                    }
                }
                var seen = Set(UserDefaults.standard.stringArray(forKey: "seen") ?? [])
                seen.formUnion(pairs.map { $0.0.localIdentifier })
                UserDefaults.standard.set(Array(seen), forKey: "seen")
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }
    var body: some View {
        VStack(spacing: 16) {
            HStack {
                Button("Выйти") { if picks.isEmpty { dismiss() } else { discard = true } }
                Spacer()
                Text("\(min(picks.count + 1, deck.photos.count))/\(deck.photos.count)").monospacedDigit().bold()
                Spacer()
                Button("Готово") { confirm = true }.bold().disabled(picks.isEmpty)
            }
            ProgressView(value: Double(picks.count), total: Double(deck.photos.count))
            Text(deck.title).font(.headline)
            if let asset = current {
                Card(asset: asset, ready: $ready, choose: choose).id(asset.localIdentifier)
            } else {
                Spacer()
                Label("Все фото просмотрены", systemImage: "checkmark.circle").font(.headline)
                Text("Нажми «Готово», чтобы применить выбор.")
                Spacer()
            }
            HStack {
                ForEach(Pick.allCases, id: \.self) { p in
                    Button { choose(p) } label: {
                        VStack {
                            Image(systemName: p.icon).font(.title2).frame(width: 56, height: 56)
                                .background(p.color.opacity(0.15), in: Circle())
                            Text(p.rawValue).font(.caption)
                            Text("\(picks.filter { $0 == p }.count)").bold()
                        }.frame(maxWidth: .infinity).foregroundColor(p.color)
                    }.disabled(ready == nil || current == nil)
                }
            }
            Button { ready = nil; _ = picks.popLast() } label: {
                Label("Отменить свайп", systemImage: "arrow.uturn.backward")
            }.disabled(picks.isEmpty)
        }.padding().disabled(busy).overlay { if busy { ProgressView("Сохранение…").padding().background(.regularMaterial) } }
        .alert("Применить выбор?", isPresented: $confirm) {
            Button("Применить") { apply() }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("В «Недавно удалённые» — \(picks.filter { $0 == .trash }.count)\nВ избранное — \(picks.filter { $0 == .star }.count)\nОставить — \(picks.filter { $0 == .keep }.count)")
        }
        .alert("Выйти без сохранения?", isPresented: $discard) {
            Button("Сбросить выбор", role: .destructive) { dismiss() }
            Button("Назад", role: .cancel) {}
        }
        .alert("Действие не выполнено", isPresented: Binding(get: { !error.isEmpty }, set: { if !$0 { error = "" } })) {
            Button("ОК") { error = "" }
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
            if let p = Pick.from(delta) {
                Label(p.rawValue, systemImage: p.icon).bold().padding().background(p.color, in: Capsule()).foregroundColor(.white)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 24))
        .rotationEffect(.degrees(Double(delta.width / 30))).offset(delta)
        .gesture(DragGesture().updating($delta) { v, state, _ in state = v.translation }
            .onEnded { v in if image != nil, let p = Pick.from(v.translation) { choose(p) } })
        .onAppear { load() }.onDisappear {
            token = UUID()
            if let request { PHImageManager.default().cancelImageRequest(request) }
        }
    }
}

import SwiftUI
import UIKit
import PhotosUI

/// The Home shelf (build 27, Daniel, 2026-12-01): a Home
/// category for homeowners, with an Appliance tab and a
/// Gadget tab. Log an item once — a photo of it and a
/// photo of its sticker (the plate: make, model, serial)
/// — and from then on you just tap it and ask. "Log it
/// once and done." The shelf itself lives on the server
/// per account (so Torque knows it in every chat, Brain
/// Code §14); the photos stay on this phone, keyed by the
/// item's server id.
struct HomeView: View {
    private let api = APIClient()

    @State private var items: [MechHomeItem] = []
    @State private var tab = "appliance"
    @State private var showLogSheet = false
    @State private var selected: MechHomeItem?
    @State private var errorText: String?
    @State private var loaded = false

    private var shownItems: [MechHomeItem] {
        items.filter { $0.tab == tab }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Shelf", selection: $tab) {
                    Text("Appliances").tag("appliance")
                    Text("Gadgets").tag("gadget")
                }
                .pickerStyle(.segmented)
                .padding()

                if shownItems.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: tab == "appliance"
                              ? "washer" : "tv")
                            .font(.largeTitle)
                            .foregroundStyle(Theme.inkSoft)
                        Text(loaded
                             ? "Nothing logged here yet."
                             : "Loading your shelf…")
                            .foregroundStyle(Theme.inkSoft)
                        Text("Log it once — a photo of it and a "
                             + "photo of its sticker — and it's "
                             + "here whenever you need help.")
                            .font(.footnote)
                            .foregroundStyle(Theme.inkSoft)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 32)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        ForEach(shownItems) { item in
                            Button {
                                selected = item
                            } label: {
                                HomeItemRow(item: item)
                            }
                            .listRowBackground(Theme.paper)
                        }
                    }
                    .scrollContentBackground(.hidden)
                }

                Text("Powered by Meta Muse Ember 1.0")
                    .font(.caption2)
                    .foregroundStyle(Theme.inkSoft)
                    .padding(.bottom, 6)
            }
            .background(Theme.cream)
            .navigationTitle("My Home")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        showLogSheet = true
                    } label: {
                        Label("Log an item", systemImage: "plus")
                    }
                }
            }
            .sheet(isPresented: $showLogSheet) {
                LogHomeItemView(tab: tab) {
                    Task { await reload() }
                }
            }
            .sheet(item: $selected) { item in
                HomeItemDetailView(item: item)
            }
            .task { await reload() }
        }
        .tint(Theme.accent)
    }

    private func reload() async {
        do {
            let response = try await api.homeList()
            items = response.items
            loaded = true
        } catch {
            loaded = true
            errorText = (error as? LocalizedError)?.errorDescription
        }
    }
}

/// One shelf row: the item's own photo when the phone
/// has it, its name, and its plate facts in one line.
private struct HomeItemRow: View {
    let item: MechHomeItem

    var body: some View {
        HStack(spacing: 12) {
            if let data = HomePhotoStore.photos(itemId: item.id).first,
               let ui = UIImage(data: data) {
                Image(uiImage: ui)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 52, height: 52)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            } else {
                Image(systemName: item.tab == "appliance"
                      ? "washer" : "tv")
                    .font(.title3)
                    .foregroundStyle(Theme.inkSoft)
                    .frame(width: 52, height: 52)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                    .font(.headline)
                    .foregroundStyle(Theme.steel)
                let facts = [item.facts?.make, item.facts?.model]
                    .compactMap { $0 }
                    .filter { !$0.isEmpty }
                    .joined(separator: " ")
                if !facts.isEmpty {
                    Text(facts)
                        .font(.subheadline)
                        .foregroundStyle(Theme.inkSoft)
                }
                if let serial = item.facts?.serial, !serial.isEmpty {
                    Text("Serial \(serial)")
                        .font(.caption)
                        .foregroundStyle(Theme.inkSoft)
                }
            }
        }
        .padding(.vertical, 4)
    }
}

/// The item up close: its photos, its plate facts, and
/// the ask box — tap the item, ask the question, Torque
/// answers already knowing exactly which machine it is
/// (the plate facts ride in pinned, FF30's rule at home).
private struct HomeItemDetailView: View {
    let item: MechHomeItem
    private let api = APIClient()

    @Environment(\.dismiss) private var dismiss
    @State private var question = ""
    @State private var reply: String?
    @State private var isAsking = false
    @State private var errorText: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    let photos = HomePhotoStore.photos(itemId: item.id)
                    if !photos.isEmpty {
                        ScrollView(.horizontal,
                                   showsIndicators: false) {
                            HStack(spacing: 10) {
                                ForEach(Array(photos.enumerated()),
                                        id: \.offset) { _, data in
                                    if let ui = UIImage(data: data) {
                                        Image(uiImage: ui)
                                            .resizable()
                                            .scaledToFill()
                                            .frame(width: 150,
                                                   height: 150)
                                            .clipShape(RoundedRectangle(
                                                cornerRadius: 10))
                                    }
                                }
                            }
                        }
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        if let make = item.facts?.make, !make.isEmpty {
                            factLine("Make", make)
                        }
                        if let model = item.facts?.model, !model.isEmpty {
                            factLine("Model", model)
                        }
                        if let serial = item.facts?.serial,
                           !serial.isEmpty {
                            factLine("Serial", serial)
                        }
                        if let notes = item.facts?.notes, !notes.isEmpty {
                            factLine("Notes", notes)
                        }
                    }
                    .padding()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.paper)
                    .clipShape(RoundedRectangle(cornerRadius: 12))

                    Text("Ask Torque about this \(item.name)")
                        .font(.headline)
                        .foregroundStyle(Theme.steel)
                    HStack(alignment: .bottom, spacing: 8) {
                        TextField("What's it doing?",
                                  text: $question, axis: .vertical)
                            .lineLimit(1...4)
                            .padding(10)
                            .background(Theme.paper)
                            .clipShape(RoundedRectangle(
                                cornerRadius: 10))
                        Button {
                            ask()
                        } label: {
                            if isAsking {
                                ProgressView()
                            } else {
                                Image(systemName: "arrow.up.circle.fill")
                                    .font(.title2)
                            }
                        }
                        .disabled(isAsking
                                  || question.trimmingCharacters(
                                    in: .whitespacesAndNewlines).isEmpty)
                    }
                    if let reply {
                        MarkdownReply(text: reply)
                            .font(.body)
                            .foregroundStyle(Theme.steel)
                            .padding()
                            .frame(maxWidth: .infinity,
                                   alignment: .leading)
                            .background(Theme.paper)
                            .clipShape(RoundedRectangle(
                                cornerRadius: 12))
                    }
                    if let errorText {
                        Text(errorText)
                            .font(.caption)
                            .foregroundStyle(Theme.warnAmber)
                    }
                }
                .padding()
            }
            .background(Theme.cream)
            .navigationTitle(item.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .tint(Theme.accent)
    }

    private func factLine(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(label)
                .font(.subheadline)
                .foregroundStyle(Theme.inkSoft)
                .frame(width: 52, alignment: .leading)
            Text(value)
                .font(.subheadline)
                .foregroundStyle(Theme.steel)
        }
    }

    private func ask() {
        let text = question.trimmingCharacters(
            in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        isAsking = true
        errorText = nil
        Task {
            do {
                let result = try await api.ask(
                    text: text,
                    machine: item.machineInfo,
                    symptom: text,
                    photos: [],
                    obd: nil,
                    mode: "info")
                reply = result.reply
            } catch {
                errorText = (error as? LocalizedError)?.errorDescription
                    ?? "That ask didn't go through."
            }
            isAsking = false
        }
    }
}

/// Log it once: name it, pick its shelf, snap the item
/// and its sticker, copy the plate facts off the sticker.
/// After this, the item is on the shelf for good.
private struct LogHomeItemView: View {
    let initialTab: String
    let onSaved: () -> Void
    private let api = APIClient()

    @Environment(\.dismiss) private var dismiss
    @State private var tab: String
    @State private var name = ""
    @State private var make = ""
    @State private var model = ""
    @State private var serial = ""
    @State private var itemImage: UIImage?
    @State private var plateImage: UIImage?
    @State private var itemPickerItem: PhotosPickerItem?
    @State private var platePickerItem: PhotosPickerItem?
    @State private var showItemCamera = false
    @State private var showPlateCamera = false
    @State private var isSaving = false
    @State private var errorText: String?

    init(tab: String, onSaved: @escaping () -> Void) {
        self.initialTab = tab
        self.onSaved = onSaved
        _tab = State(initialValue: tab)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Shelf", selection: $tab) {
                        Text("Appliance").tag("appliance")
                        Text("Gadget").tag("gadget")
                    }
                    .pickerStyle(.segmented)
                    TextField("Name — e.g. Dryer, Fridge, TV",
                              text: $name)
                }
                Section("Photos") {
                    photoRow(title: "The item itself",
                             image: itemImage,
                             camera: { showItemCamera = true },
                             pickerItem: $itemPickerItem)
                    photoRow(title: "Its sticker (the plate)",
                             image: plateImage,
                             camera: { showPlateCamera = true },
                             pickerItem: $platePickerItem)
                }
                Section("Off the sticker") {
                    TextField("Make", text: $make)
                    TextField("Model", text: $model)
                    TextField("Serial number", text: $serial)
                }
                if let errorText {
                    Section {
                        Text(errorText)
                            .font(.caption)
                            .foregroundStyle(Theme.warnAmber)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.cream)
            .navigationTitle("Log an item")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        save()
                    } label: {
                        if isSaving {
                            ProgressView()
                        } else {
                            Text("Log it")
                        }
                    }
                    .disabled(isSaving
                              || name.trimmingCharacters(
                                in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .fullScreenCover(isPresented: $showItemCamera) {
                CameraPicker { image in itemImage = image }
                    .ignoresSafeArea()
            }
            .fullScreenCover(isPresented: $showPlateCamera) {
                CameraPicker { image in plateImage = image }
                    .ignoresSafeArea()
            }
            .onChange(of: itemPickerItem) { _, newItem in
                Task {
                    if let raw = try? await newItem?
                        .loadTransferable(type: Data.self),
                       let image = UIImage(data: raw) {
                        itemImage = image
                    }
                }
            }
            .onChange(of: platePickerItem) { _, newItem in
                Task {
                    if let raw = try? await newItem?
                        .loadTransferable(type: Data.self),
                       let image = UIImage(data: raw) {
                        plateImage = image
                    }
                }
            }
        }
        .tint(Theme.accent)
    }

    private func photoRow(title: String, image: UIImage?,
                          camera: @escaping () -> Void,
                          pickerItem: Binding<PhotosPickerItem?>)
        -> some View {
        HStack(spacing: 12) {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 52, height: 52)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            } else {
                Image(systemName: "camera")
                    .foregroundStyle(Theme.inkSoft)
                    .frame(width: 52, height: 52)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                    .font(.subheadline)
                    .foregroundStyle(Theme.steel)
                HStack(spacing: 14) {
                    Button("Take photo") { camera() }
                        .font(.caption)
                    PhotosPicker(selection: pickerItem,
                                 matching: .images,
                                 photoLibrary: .shared()) {
                        Text("Choose")
                            .font(.caption)
                    }
                }
            }
        }
    }

    private func save() {
        isSaving = true
        errorText = nil
        let facts = MechHomeFacts(
            make: make.trimmingCharacters(in: .whitespacesAndNewlines),
            model: model.trimmingCharacters(in: .whitespacesAndNewlines),
            serial: serial.trimmingCharacters(
                in: .whitespacesAndNewlines),
            notes: "")
        let itemJPEG = itemImage.flatMap { PhotoPrep.jpegForUpload($0) }
        let plateJPEG = plateImage.flatMap { PhotoPrep.jpegForUpload($0) }
        Task {
            do {
                let response = try await api.homeAdd(
                    tab: tab,
                    name: name.trimmingCharacters(
                        in: .whitespacesAndNewlines),
                    facts: facts,
                    hasItemPhoto: itemJPEG != nil,
                    hasPlatePhoto: plateJPEG != nil)
                HomePhotoStore.save(itemId: response.item.id,
                                    itemPhoto: itemJPEG,
                                    platePhoto: plateJPEG)
                onSaved()
                dismiss()
            } catch {
                errorText = (error as? LocalizedError)?.errorDescription
                    ?? "That didn't save. Try again."
            }
            isSaving = false
        }
    }
}

/// The phone's half of the shelf: the photos themselves,
/// keyed by the server item id. The server keeps the
/// shelf (names + plate facts); the pictures live here.
enum HomePhotoStore {
    private static let key = "mechanicapp.home.photos.v1"

    static func loadAll() -> [String: [Data]] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let decoded = try? JSONDecoder().decode(
                [String: [Data]].self, from: data) else {
            return [:]
        }
        return decoded
    }

    static func photos(itemId: String) -> [Data] {
        loadAll()[itemId] ?? []
    }

    static func save(itemId: String, itemPhoto: Data?,
                     platePhoto: Data?) {
        var all = loadAll()
        all[itemId] = [itemPhoto, platePhoto].compactMap { $0 }
        if let data = try? JSONEncoder().encode(all) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}

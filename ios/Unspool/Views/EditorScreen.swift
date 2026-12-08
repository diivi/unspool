import UnspoolCore
#if canImport(JournalingSuggestions)
import JournalingSuggestions
#endif
import PhotosUI
import SwiftUI

/// The page: the UIKit editor with the entry's name and word count on top and its menus.
struct EditorScreen: View {
    @Environment(Store.self) private var store
    @Environment(Router.self) private var router
    @State private var model: EditorModel
    @State private var renaming = false
    @State private var newName = ""
    @State private var confirmDelete = false
    @State private var photoItems: [PhotosPickerItem] = []

    init(route: Route) {
        _model = State(initialValue: EditorModel.make(for: route, store: Store.shared))
    }

    private var subtitle: String {
        var parts: [String] = []
        if let created = model.created, model.kind == .journal {
            parts.append(created.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)) + ", "
                + created.formatted(date: .omitted, time: .shortened))
        }
        if model.words > 0 { parts.append(model.words == 1 ? "1 word" : "\(model.words.formatted()) words") }
        if model.kind == .journal, let streak = store.activity?.log.streak(), streak > 1 { parts.append("\(streak)-day streak") }
        _ = store.revision
        return parts.joined(separator: " · ")
    }

    var body: some View {
        EditorRepresentable(model: model, store: store)
            .ignoresSafeArea(.container, edges: .bottom)
            .background(Color(Theme.background))
            .navigationTitle(model.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // The name opens the note's menu; the date line under it changes the date.
                ToolbarItem(placement: .principal) { titleView }
                    .sharedBackgroundVisibility(.hidden)
                ToolbarItem(placement: .topBarTrailing) {
                    if model.inking {
                        Button("Done", systemImage: "checkmark") { model.controller?.finishInk() }
                            .buttonStyle(.glassProminent)
                    } else if model.busy {
                        ProgressView()
                    } else {
                        menu
                    }
                }
            }
            .modifier(SuggestionsPicker(model: model))
            .photosPicker(isPresented: $model.showPhotos, selection: $photoItems, maxSelectionCount: 12, matching: .any(of: [.images, .videos]))
            .onChange(of: photoItems) { _, items in
                guard !items.isEmpty else { return }
                photoItems = []
                Task { await insert(items) }
            }
            .sheet(item: $model.sheet) { sheet in
                switch sheet {
                case .mood: MoodView(model: model)
                case .voice: VoiceView(model: model)
                case .memories: MemoriesView(model: model)
                case .camera: CameraView { image in model.controller?.insertImages([image]) }.ignoresSafeArea()
                case .settings: SettingsView()
                case .date: DateSheet(date: model.controller?.date ?? Date()) { model.controller?.changeDate(to: $0) }
                }
            }
            .alert("Rename", isPresented: $renaming) {
                TextField("Name", text: $newName)
                Button("Rename") { model.controller?.rename(to: newName) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Links to it in other notes are updated too.")
            }
            .confirmationDialog("Delete “\(model.name)”?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) {
                    model.controller?.delete()
                    if !router.path.isEmpty { router.path.removeLast() }
                }
            } message: {
                Text("It moves to Recently Deleted in iCloud Drive.")
            }
            .overlay(alignment: .top) {
                if let toast = model.toast {
                    Text(toast)
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .glassEffect(.regular, in: .capsule)
                        .padding(.top, 8)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(.snappy, value: model.toast)
            .onAppear {
                model.router = router
                model.store = store
                if router.pendingSuggestion {
                    router.pendingSuggestion = false
                    model.suggestionID = router.suggestionID
                    model.showSuggestions = true
                }
            }
    }

    private var titleView: some View {
        VStack(spacing: 1) {
            Menu {
                Button("Rename…", systemImage: "pencil") { newName = model.name; renaming = true }
                if model.kind == .journal {
                    Button("Change Date…", systemImage: "calendar") { model.present(.date) }
                }
                if model.url != nil {
                    ShareLink(item: model.url!) { Label("Share", systemImage: "square.and.arrow.up") }
                    Button("Delete", systemImage: "trash", role: .destructive) { confirmDelete = true }
                }
            } label: {
                HStack(spacing: 5) {
                    Text(model.name)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Image(systemName: "chevron.down.circle.fill")
                        .font(.subheadline)
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.secondary, Color(.tertiarySystemFill))
                }
            }
            .accessibilityHint("Rename, change the date, share or delete")
            if !subtitle.isEmpty {
                Button { model.present(.date) } label: {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .disabled(model.kind != .journal)
                .accessibilityHint("Change the date")
            }
        }
        .frame(maxWidth: 300)
    }

    private var menu: some View {
        Menu {
            Section {
                Button("Journaling Suggestions", systemImage: "sparkles") { model.suggestionID = nil; model.showSuggestions = true }
                Button("Memories of This Day", systemImage: "calendar") { model.present(.memories) }
            }
            Section {
                Button("Photo", systemImage: "photo") { model.showPhotos = true }
                Button("Handwriting", systemImage: "pencil.tip") { model.controller?.writeByHand() }
                Button("Mood", systemImage: "face.smiling") { model.present(.mood) }
                Button("Voice Note", systemImage: "mic") { model.present(.voice) }
                Button("Where I Am", systemImage: "location") { model.insertPlace() }
            }
            Section {
                Button("Settings", systemImage: "gearshape") { model.present(.settings) }
            }
        } label: {
            Image(systemName: "plus")
        }
        .accessibilityLabel("Add")
    }


    private func insert(_ items: [PhotosPickerItem]) async {
        model.busy = true
        var lines: [String] = []
        for item in items {
            guard let data = try? await item.loadTransferable(type: Data.self) else { continue }
            let type = item.supportedContentTypes.first
            var ext = type?.preferredFilenameExtension ?? "jpg"
            if ext == "jpeg" { ext = "jpg" }
            let label = type?.conforms(to: .movie) == true ? "Video" : nil
            if let name = model.controller?.saveAttachment(data, ext: ext, label: label) { lines.append("![[\(name)]]") }
        }
        model.busy = false
        if !lines.isEmpty { model.insertBlock(lines.joined(separator: "\n")) }
    }
}

/// Apple's journaling-suggestions picker (iPhone only: the framework isn't in the simulator).
struct SuggestionsPicker: ViewModifier {
    @Bindable var model: EditorModel

    func body(content: Content) -> some View {
        #if canImport(JournalingSuggestions)
        content.journalingSuggestionsPicker(
            isPresented: $model.showSuggestions,
            journalingSuggestionToken: model.suggestionID.map { JournalingSuggestionPresentationToken(suggestionIdentifier: $0) }
        ) { suggestion in
            await insert(suggestion)
        }
        #else
        content.onChange(of: model.showSuggestions) { _, on in
            if on { model.showSuggestions = false; model.flash("Journaling suggestions need an iPhone") }
        }
        #endif
    }

    #if canImport(JournalingSuggestions)
    private func insert(_ suggestion: JournalingSuggestion) async {
        model.busy = true
        let text = await SuggestionWriter.markdown(for: suggestion) { url, label in
            guard let data = try? Data(contentsOf: url) else { return nil }
            let ext = url.pathExtension.isEmpty ? "jpg" : url.pathExtension.lowercased()
            return model.controller?.saveAttachment(data, ext: ext, label: label)
        }
        model.busy = false
        if text.isEmpty { model.flash("Nothing in that moment could be added"); return }
        // Like Journal: a new entry takes the moment's title ("Media on Repeat") as its heading.
        let empty = model.controller?.markdown().trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? false
        model.insertBlock(empty && !suggestion.title.isEmpty ? "# \(suggestion.title)\n\n" + text : text)
    }
    #endif
}

struct EditorRepresentable: UIViewControllerRepresentable {
    let model: EditorModel
    let store: Store

    func makeUIViewController(context: Context) -> EditorController { EditorController(store: store, model: model) }
    func updateUIViewController(_ controller: EditorController, context: Context) {}
}

/// The camera, for "Take Photo".
struct CameraView: UIViewControllerRepresentable {
    let onImage: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = UIImagePickerController.isSourceTypeAvailable(.camera) ? .camera : .photoLibrary
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraView
        init(_ parent: CameraView) { self.parent = parent }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let image = info[.originalImage] as? UIImage { parent.onImage(image) }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { parent.dismiss() }
    }
}

/// A calendar with the time under it, for moving a note to another day.
struct DateSheet: View {
    @State var date: Date
    let onDone: (Date) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            DatePicker("Date", selection: $date, in: ...Date.distantFuture, displayedComponents: [.date, .hourAndMinute])
                .datePickerStyle(.graphical)
                .padding(.horizontal)
                .navigationTitle("Date")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel", systemImage: "xmark") { dismiss() }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done", systemImage: "checkmark") { onDone(date); dismiss() }
                    }
                }
        }
        .presentationDetents([.height(560), .large])
    }
}

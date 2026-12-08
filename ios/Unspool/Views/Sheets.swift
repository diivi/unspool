import UnspoolCore
import HealthKit
import Photos
import SwiftUI

// MARK: Mood

/// How you feel, Health-style: a five-step scale and a few words. Goes in as #mood tags,
/// and into Apple Health if that's on.
struct MoodView: View {
    let model: EditorModel
    @Environment(\.dismiss) private var dismiss
    @State private var step = 2
    @State private var labels: [HKStateOfMind.Label] = []
    @State private var toHealth = Health.saveMoods

    private var valence: Double { Health.valences[step].1 }
    private var choices: [HKStateOfMind.Label] { valence >= 0 ? Health.pleasantLabels : Health.unpleasantLabels }
    private var color: Color {
        let t = (valence + 1) / 2
        return Color(hue: 0.08 + 0.42 * t, saturation: 0.55, brightness: 0.9)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 28) {
                    Circle()
                        .fill(color.gradient)
                        .frame(width: 120, height: 120)
                        .overlay { Circle().stroke(.white.opacity(0.4), lineWidth: 2) }
                        .shadow(color: color.opacity(0.5), radius: 24)
                        .animation(.smooth, value: step)
                        .padding(.top, 12)
                    Text(Health.valences[step].0).font(.title2.weight(.semibold)).contentTransition(.numericText())
                    Slider(value: Binding(get: { Double(step) }, set: { step = Int($0.rounded()) }), in: 0...Double(Health.valences.count - 1), step: 1)
                        .tint(color)
                        .padding(.horizontal)
                    VStack(alignment: .leading, spacing: 10) {
                        Text("What describes it?").font(.subheadline).foregroundStyle(.secondary)
                        FlowLayout(spacing: 8) {
                            ForEach(choices, id: \.self) { label in
                                let on = labels.contains(label)
                                Button(Health.name(label).capitalized) {
                                    if on { labels.removeAll { $0 == label } } else { labels.append(label) }
                                }
                                .buttonStyle(.bordered)
                                .buttonBorderShape(.capsule)
                                .tint(on ? color : .secondary)
                            }
                        }
                    }
                    .padding(.horizontal)
                    if Health.available {
                        Toggle("Also save to Apple Health", isOn: $toHealth).padding(.horizontal)
                    }
                    Text(Health.tags(valence: valence, labels: labels))
                        .font(.footnote.monospaced())
                        .foregroundStyle(Color(Theme.tag))
                        .padding(.horizontal)
                }
            }
            .navigationTitle("Mood")
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: step) { _, _ in labels.removeAll { !choices.contains($0) } }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add", systemImage: "checkmark") {
                        Health.saveMoods = toHealth
                        model.insertBlock(Health.tags(valence: valence, labels: labels))
                        if toHealth { let v = valence, l = labels; Task { _ = await Health.save(valence: v, labels: l) } }
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.large])
    }
}

/// Lays chips out in rows, wrapping.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 320
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x + size.width > width, x > 0 { x = 0; y += row + spacing; row = 0 }
            x += size.width + spacing
            row = max(row, size.height)
        }
        return CGSize(width: width, height: y + row)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, row: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x + size.width > bounds.maxX, x > bounds.minX { x = bounds.minX; y += row + spacing; row = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: .unspecified)
            x += size.width + spacing
            row = max(row, size.height)
        }
    }
}

// MARK: Voice

struct VoiceView: View {
    let model: EditorModel
    @Environment(\.dismiss) private var dismiss
    @State private var recorder = VoiceRecorder()
    @State private var keepAudio = true

    var body: some View {
        NavigationStack {
            VStack(spacing: 28) {
                Spacer()
                Text(Duration.seconds(recorder.elapsed).formatted(.time(pattern: .minuteSecond)))
                    .font(.system(size: 54, weight: .light, design: .rounded).monospacedDigit())
                    .contentTransition(.numericText())
                Capsule()
                    .fill(Color.red.opacity(0.25 + 0.75 * Double(recorder.level)))
                    .frame(width: 60 + 140 * CGFloat(recorder.level), height: 6)
                    .animation(.easeOut(duration: 0.1), value: recorder.level)
                    .opacity(recorder.phase == .recording ? 1 : 0)
                switch recorder.phase {
                case .idle:
                    Button { Task { await recorder.start() } } label: {
                        Image(systemName: "mic.fill").font(.system(size: 34)).frame(width: 84, height: 84)
                    }
                    .buttonStyle(.glassProminent).buttonBorderShape(.circle).tint(.red)
                    Text("Tap to record").foregroundStyle(.secondary)
                case .recording:
                    Button { Task { await finish() } } label: {
                        Image(systemName: "stop.fill").font(.system(size: 30)).frame(width: 84, height: 84)
                    }
                    .buttonStyle(.glassProminent).buttonBorderShape(.circle).tint(.red)
                    Text("Recording").foregroundStyle(.secondary)
                case .transcribing:
                    ProgressView("Writing it down…")
                case .failed(let message):
                    Text(message).multilineTextAlignment(.center).foregroundStyle(.secondary).padding()
                }
                Spacer()
                Toggle("Keep the recording", isOn: $keepAudio).padding(.horizontal, 32)
                Text("Transcribed on this iPhone.").font(.footnote).foregroundStyle(.secondary).padding(.bottom)
            }
            .navigationTitle("Voice Note")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark") { recorder.cancel(); dismiss() }
                }
            }
        }
        .interactiveDismissDisabled(recorder.phase == .recording)
    }

    private func finish() async {
        let text = await recorder.stop()
        var lines: [String] = []
        if keepAudio, let data = try? Data(contentsOf: recorder.file),
           let name = model.controller?.saveAttachment(data, ext: "m4a", label: "Voice") {
            lines.append("![[\(name)]]")
        }
        if !text.isEmpty { lines.append(text) }
        if lines.isEmpty { model.flash("Nothing was heard") } else { model.insertBlock(lines.joined(separator: "\n")) }
        dismiss()
    }
}

// MARK: Memories

/// The Mac's Memories panel: the entry's day in photos, places, events, songs and moods.
struct MemoriesView: View {
    let model: EditorModel
    @Environment(\.dismiss) private var dismiss
    @State private var memories: DayMemories
    @State private var adding = Set<String>()

    init(model: EditorModel) {
        self.model = model
        _memories = State(initialValue: DayMemories(day: model.created ?? Date()))
    }

    var body: some View {
        NavigationStack {
            List {
                if memories.loading { HStack { Spacer(); ProgressView(); Spacer() }.listRowBackground(Color.clear) }
                if !memories.photos.isEmpty {
                    Section("Photos") {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 4)], spacing: 4) {
                            ForEach(memories.photos, id: \.localIdentifier) { asset in
                                Button { Task { await add(asset) } } label: {
                                    Thumbnail(asset: asset)
                                        .overlay { if adding.contains(asset.localIdentifier) { ProgressView() } }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .listRowInsets(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8))
                    }
                } else if memories.photosDenied {
                    Section("Photos") { Text("Allow Photos in Settings ▸ Unspool to see the day's photos.").foregroundStyle(.secondary) }
                }
                if !memories.places.isEmpty {
                    Section("Places") {
                        ForEach(memories.places) { p in row(p.place.name, symbol: "mappin.and.ellipse", insert: p.place.markdown) }
                    }
                }
                if !memories.events.isEmpty {
                    Section("Calendar") {
                        ForEach(memories.events) { e in
                            row("📅 \(e.title)", detail: e.time, symbol: "calendar")
                        }
                    }
                }
                if !memories.plays.isEmpty {
                    Section("Listened to") {
                        ForEach(Array(memories.plays.enumerated()), id: \.offset) { _, play in
                            let line = play.id.map { Song(id: $0, kind: "track", title: play.title, artist: play.artist).markdown }
                                ?? "🎵 \(play.title) — \(play.artist)"
                            row(play.title, detail: "\(play.artist) · \(play.at.formatted(date: .omitted, time: .shortened))", symbol: "music.note", insert: line)
                        }
                    }
                }
                if !memories.moods.isEmpty {
                    Section("Moods in Health") {
                        ForEach(memories.moods, id: \.uuid) { m in
                            let tags = Health.tags(valence: m.valence, labels: m.labels)
                            row(Health.valenceName(m.valence), detail: m.startDate.formatted(date: .omitted, time: .shortened), symbol: "face.smiling", insert: tags)
                        }
                    }
                }
                if !memories.loading, memories.photos.isEmpty, memories.places.isEmpty, memories.events.isEmpty,
                   memories.plays.isEmpty, memories.moods.isEmpty {
                    ContentUnavailableView("A quiet day", systemImage: "leaf", description: Text("No photos, events, songs or moods for this day."))
                }
            }
            .navigationTitle(memories.day.formatted(.dateTime.weekday(.wide).day().month(.wide)))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done", systemImage: "checkmark") { dismiss() } } }
            .task { await memories.load() }
        }
    }

    private func row(_ title: String, detail: String? = nil, symbol: String, insert: String? = nil) -> some View {
        Button {
            model.insertBlock(insert ?? title + (detail.map { " · \($0)" } ?? ""))
            model.flash("Added")
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(.primary)
                    if let detail { Text(detail).font(.footnote).foregroundStyle(.secondary) }
                }
                Spacer()
                Image(systemName: "plus.circle").foregroundStyle(.tint)
            }
        }
    }

    private func add(_ asset: PHAsset) async {
        adding.insert(asset.localIdentifier)
        defer { adding.remove(asset.localIdentifier) }
        guard let (data, ext) = await DayMemories.data(for: asset),
              let name = model.controller?.saveAttachment(data, ext: ext, label: asset.mediaType == .video ? "Video" : "Photo") else {
            model.flash("Couldn't add that photo")
            return
        }
        model.insertBlock("![[\(name)]]")
        model.flash("Added")
    }
}

private struct Thumbnail: View {
    let asset: PHAsset
    @State private var image: UIImage?

    var body: some View {
        Color(Theme.card)
            .aspectRatio(1, contentMode: .fit)
            .overlay { if let image { Image(uiImage: image).resizable().scaledToFill() } }
            .clipShape(.rect(cornerRadius: 6))
            .overlay(alignment: .bottomTrailing) {
                if asset.mediaType == .video { Image(systemName: "video.fill").font(.caption2).foregroundStyle(.white).padding(4) }
            }
            .task {
                let o = PHImageRequestOptions()
                o.deliveryMode = .opportunistic
                o.isNetworkAccessAllowed = true
                PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 240, height: 240), contentMode: .aspectFill, options: o) { img, _ in
                    if let img { image = img }
                }
            }
    }
}

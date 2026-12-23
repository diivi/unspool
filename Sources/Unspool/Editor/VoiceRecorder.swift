import AppKit
import AVFoundation
import Speech

/// Record Audio (⌘⇧R): records from the microphone while a small pill at the bottom of the note
/// shows the time, then adds the recording as an audio card at the caret and writes what was said
/// under it as a quote. The transcript is made on the Mac (on-device speech recognition); if the
/// Mac can't do that for your language, there's no transcript rather than sending audio anywhere.
@MainActor
final class VoiceRecorder: NSObject {
    private weak var host: MainWindowController?
    private var recorder: AVAudioRecorder?
    private var file: URL?
    private var pill: RecordingPill?
    private var timer: Timer?
    private var task: SFSpeechRecognitionTask?

    init(host: MainWindowController) {
        self.host = host
    }

    var isRecording: Bool { recorder != nil }

    func toggle() { isRecording ? finish() : start() }

    func start() {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: begin()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { ok in
                DispatchQueue.main.async { MainActor.assumeIsolated { ok ? self.begin() : self.denied() } }
            }
        default: denied()
        }
    }

    private func denied() {
        host?.editor.flash("Unspool can't use the microphone. Allow it in System Settings › Privacy & Security › Microphone.")
    }

    private func begin() {
        guard recorder == nil, let host else { return }
        let stamp = Date().formatted(.iso8601.year().month().day().dateSeparator(.dash)) + " "
            + Date().formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits)).replacingOccurrences(of: ":", with: "")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("Recording \(stamp).m4a")
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 64000, AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
        ]
        guard let r = try? AVAudioRecorder(url: url, settings: settings) else { host.editor.flash("Couldn't start recording"); return }
        r.isMeteringEnabled = true
        guard r.record() else { host.editor.flash("Couldn't start recording"); return }
        recorder = r
        file = url
        let p = RecordingPill(onDone: { [weak self] in self?.finish() }, onCancel: { [weak self] in self?.cancel() })
        host.editor.view.addSubview(p)
        p.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            p.centerXAnchor.constraint(equalTo: host.editor.view.centerXAnchor),
            p.bottomAnchor.constraint(equalTo: host.editor.view.bottomAnchor, constant: -64),
        ])
        pill = p
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func tick() {
        guard let r = recorder else { return }
        r.updateMeters()
        pill?.update(seconds: r.currentTime, level: CGFloat(max(0, min(1, (r.averagePower(forChannel: 0) + 50) / 50))))
    }

    private func stop() -> URL? {
        timer?.invalidate()
        timer = nil
        recorder?.stop()
        recorder = nil
        pill?.removeFromSuperview()
        pill = nil
        defer { file = nil }
        return file
    }

    func cancel() {
        if let url = stop() { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    }

    func finish() {
        guard let url = stop(), let host else { return }
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        guard let name = try? host.model.vault.importAttachment(from: url) else { host.editor.flash("Couldn't save the recording"); return }
        let editor = host.editor
        editor.insertAttachments([name], at: editor.textView.selectedRange().location)
        transcribe(host.model.vault.attachmentURL(named: name), name: name)
    }

    /// Writes what was said under the recording, on the Mac only.
    func transcribe(_ url: URL, name: String) {
        SFSpeechRecognizer.requestAuthorization { status in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard status == .authorized else { return }
                    self.recognize(url, name: name)
                }
            }
        }
    }

    private func recognize(_ url: URL, name: String) {
        guard let recognizer = SFSpeechRecognizer() ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US")),
              recognizer.isAvailable, recognizer.supportsOnDeviceRecognition else {
            host?.editor.flash("No transcript: this Mac can't transcribe your language offline")
            return
        }
        let request = SFSpeechURLRecognitionRequest(url: url)
        request.requiresOnDeviceRecognition = true
        request.addsPunctuation = true
        request.shouldReportPartialResults = false
        host?.editor.flash("Transcribing…")
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let final = result?.isFinal ?? (error != nil)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard final else { return }
                    self?.task = nil
                    if let text, !text.isEmpty { self?.host?.editor.insertTranscript(text, after: name) }
                }
            }
        }
    }
}

/// The pill shown while recording: a pulsing red dot, the time, Done and ✕.
final class RecordingPill: NSView {
    private let dot = NSView()
    private let time = NSTextField(labelWithString: "0:00")
    private let onDone: () -> Void
    private let onCancel: () -> Void

    init(onDone: @escaping () -> Void, onCancel: @escaping () -> Void) {
        self.onDone = onDone
        self.onCancel = onCancel
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 19
        layer?.borderWidth = 1
        dot.wantsLayer = true
        dot.layer?.backgroundColor = NSColor.systemRed.cgColor
        dot.layer?.cornerRadius = 5
        time.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        time.textColor = Theme.text
        let done = NSButton(title: "Done", target: self, action: #selector(doneClicked))
        done.bezelStyle = .rounded
        done.controlSize = .small
        done.keyEquivalent = "\r"
        let cancel = NSButton(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: "Cancel recording") ?? NSImage(),
                              target: self, action: #selector(cancelClicked))
        cancel.isBordered = false
        cancel.toolTip = "Throw this recording away"
        let label = NSTextField(labelWithString: "Recording")
        label.font = .systemFont(ofSize: 13)
        label.textColor = Theme.secondary
        let stack = NSStackView(views: [dot, label, time, done, cancel])
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 14, bottom: 0, right: 12)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            dot.widthAnchor.constraint(equalToConstant: 10), dot.heightAnchor.constraint(equalToConstant: 10),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor), stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            heightAnchor.constraint(equalToConstant: 38),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = Theme.card.cgColor
        layer?.borderColor = Theme.cardBorder.cgColor
    }

    func update(seconds: TimeInterval, level: CGFloat) {
        let s = Int(seconds)
        time.stringValue = String(format: "%d:%02d", s / 60, s % 60)
        dot.alphaValue = 0.45 + 0.55 * level
    }

    @objc private func doneClicked() { onDone() }
    @objc private func cancelClicked() { onCancel() }
}

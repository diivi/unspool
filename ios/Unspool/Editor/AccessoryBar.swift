import UIKit

/// The bar above the keyboard. Tools: suggestions, photos, format, # @ [[, more.
/// While `[[`, `@` or `#` is being typed it shows matching names instead.
final class AccessoryBar: UIInputView {
    weak var editor: EditorController?
    private let scroll = UIScrollView()
    private let stack = UIStackView()
    private let done = UIButton(type: .system)
    private var showingTools = false
    private(set) var suggestions: [Suggestion] = []

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 320, height: 50), inputViewStyle: .keyboard)
        allowsSelfSizing = true
        translatesAutoresizingMaskIntoConstraints = false
        scroll.showsHorizontalScrollIndicator = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .horizontal
        stack.spacing = 4
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)
        addSubview(scroll)

        done.setImage(UIImage(systemName: "keyboard.chevron.compact.down"), for: .normal)
        done.tintColor = Theme.secondary
        done.accessibilityLabel = "Hide keyboard"
        done.translatesAutoresizingMaskIntoConstraints = false
        done.addAction(UIAction { [weak self] _ in self?.editor?.textView.resignFirstResponder() }, for: .touchUpInside)
        addSubview(done)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 50),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            scroll.trailingAnchor.constraint(equalTo: done.leadingAnchor, constant: -4),
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            stack.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            stack.heightAnchor.constraint(equalToConstant: 40),
            done.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            done.centerYAnchor.constraint(equalTo: centerYAnchor),
            done.widthAnchor.constraint(equalToConstant: 40),
            done.heightAnchor.constraint(equalToConstant: 40),
        ])
        showTools()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func tool(_ symbol: String, _ label: String, action: @escaping () -> Void) -> UIButton {
        let b = UIButton(type: .system)
        var config = UIButton.Configuration.plain()
        config.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .regular))
        config.baseForegroundColor = Theme.text
        config.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 9, bottom: 8, trailing: 9)
        b.configuration = config
        b.accessibilityLabel = label
        b.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return b
    }

    private func menuTool(_ symbol: String, _ label: String, menu: UIMenu) -> UIButton {
        let b = tool(symbol, label) {}
        b.menu = menu
        b.showsMenuAsPrimaryAction = true
        return b
    }

    private func textTool(_ title: String, _ label: String, action: @escaping () -> Void) -> UIButton {
        let b = UIButton(type: .system)
        var config = UIButton.Configuration.plain()
        var t = AttributedString(title)
        t.font = .monospacedSystemFont(ofSize: 17, weight: .medium)
        config.attributedTitle = t
        config.baseForegroundColor = Theme.text
        config.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 9, bottom: 8, trailing: 9)
        b.configuration = config
        b.accessibilityLabel = label
        b.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return b
    }

    func showTools() {
        guard !showingTools else { return }
        showingTools = true
        clear()
        let format = UIMenu(title: "", children: [
            UIMenu(title: "", options: .displayInline, children: [EditorController.Format.h1, .h2, .h3, .body].map(action)),
            UIMenu(title: "", options: .displayInline, children: [EditorController.Format.bold, .italic, .strike, .code].map(action)),
            UIMenu(title: "", options: .displayInline, children: [EditorController.Format.quote, .list, .checklist].map(action)),
        ])
        let more = UIMenu(title: "", children: [
            UIAction(title: "Mood", image: UIImage(systemName: "face.smiling")) { [weak self] _ in self?.editor?.model.present(.mood) },
            UIAction(title: "Voice Note", image: UIImage(systemName: "mic")) { [weak self] _ in self?.editor?.model.present(.voice) },
            UIAction(title: "Where I Am", image: UIImage(systemName: "location")) { [weak self] _ in self?.editor?.model.insertPlace() },
            UIAction(title: "Memories of This Day", image: UIImage(systemName: "calendar")) { [weak self] _ in self?.editor?.model.present(.memories) },
        ])
        let photo = UIMenu(title: "", children: [
            UIAction(title: "Photo Library", image: UIImage(systemName: "photo.on.rectangle")) { [weak self] _ in self?.editor?.model.showPhotos = true },
            UIAction(title: "Take Photo", image: UIImage(systemName: "camera")) { [weak self] _ in self?.editor?.model.present(.camera) },
        ])
        for v in [
            tool("sparkles", "Journaling suggestions") { [weak self] in self?.editor?.model.showSuggestions = true },
            menuTool("photo", "Add photo", menu: photo),
            menuTool("textformat", "Format", menu: format),
            textTool("#", "Tag") { [weak self] in self?.editor?.typeTrigger("#") },
            textTool("@", "Person") { [weak self] in self?.editor?.typeTrigger("@") },
            textTool("[[", "Link to a note") { [weak self] in self?.editor?.typeTrigger("[[") },
            menuTool("ellipsis", "More", menu: more),
        ] { stack.addArrangedSubview(v) }
        scroll.contentOffset = .zero
    }

    private func action(_ f: EditorController.Format) -> UIAction {
        UIAction(title: f.title, image: UIImage(systemName: f.symbol)) { [weak self] _ in self?.editor?.apply(f) }
    }

    func showSuggestions(_ items: [Suggestion]) {
        showingTools = false
        suggestions = items
        clear()
        if items.isEmpty {
            let l = UILabel()
            l.text = "No matches"
            l.textColor = Theme.secondary
            l.font = .systemFont(ofSize: 15)
            stack.addArrangedSubview(l)
        }
        for item in items {
            let b = UIButton(type: .system)
            var config = UIButton.Configuration.gray()
            config.cornerStyle = .capsule
            var t = AttributedString(item.title)
            t.font = .systemFont(ofSize: 15, weight: item.isNew ? .regular : .medium)
            config.attributedTitle = t
            if let sub = item.subtitle {
                var s = AttributedString(sub)
                s.font = .systemFont(ofSize: 12)
                config.attributedSubtitle = s
                config.titleAlignment = .center
            }
            if item.isNew { config.image = UIImage(systemName: "plus", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)) }
            config.imagePadding = 4
            config.baseForegroundColor = item.title.hasPrefix("#") ? Theme.tag : Theme.text
            config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12)
            b.configuration = config
            b.addAction(UIAction { _ in item.accept() }, for: .touchUpInside)
            stack.addArrangedSubview(b)
        }
        scroll.contentOffset = .zero
    }

    private func clear() {
        for v in stack.arrangedSubviews { stack.removeArrangedSubview(v); v.removeFromSuperview() }
    }
}

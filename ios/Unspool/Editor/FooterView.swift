import UnspoolCore
import UIKit

/// Under the text: "Linked from" (or "Mentioned in" for people), each with the line that
/// mentions this note; then "Related": notes sharing tags, links or people.
final class FooterView: UIView {
    struct Row { let name: String; let detail: String; let url: URL }
    struct Section { let title: String; let rows: [Row] }

    var onOpen: ((URL) -> Void)?
    private let stack = UIStackView()
    private(set) var isEmpty = true

    override init(frame: CGRect) {
        super.init(frame: frame)
        stack.axis = .vertical
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func height(for width: CGFloat) -> CGFloat {
        stack.systemLayoutSizeFitting(CGSize(width: width, height: 0), withHorizontalFittingPriority: .required,
                                      verticalFittingPriority: .fittingSizeLevel).height
    }

    func update(_ sections: [Section]) {
        for v in stack.arrangedSubviews { stack.removeArrangedSubview(v); v.removeFromSuperview() }
        isEmpty = sections.isEmpty
        isHidden = isEmpty
        for (i, section) in sections.enumerated() {
            let rule = UIView()
            rule.backgroundColor = Theme.divider
            rule.heightAnchor.constraint(equalToConstant: 1).isActive = true
            if i == 0 { stack.addArrangedSubview(rule); stack.setCustomSpacing(18, after: rule) }
            let header = UILabel()
            header.text = section.title.uppercased()
            header.font = .systemFont(ofSize: 12, weight: .semibold)
            header.textColor = Theme.secondary
            stack.addArrangedSubview(header)
            stack.setCustomSpacing(8, after: header)
            for row in section.rows { stack.addArrangedSubview(button(row)) }
            if let last = stack.arrangedSubviews.last { stack.setCustomSpacing(22, after: last) }
        }
    }

    private func button(_ row: Row) -> UIView {
        let b = UIButton(type: .system)
        var config = UIButton.Configuration.plain()
        var title = AttributedString(row.name)
        title.font = .systemFont(ofSize: 16, weight: .medium)
        title.foregroundColor = Theme.link
        config.attributedTitle = title
        if !row.detail.isEmpty {
            var sub = AttributedString(row.detail)
            sub.font = .systemFont(ofSize: 14)
            sub.foregroundColor = Theme.secondary
            config.attributedSubtitle = sub
        }
        config.titleAlignment = .leading
        config.titleLineBreakMode = .byTruncatingTail
        config.subtitleLineBreakMode = .byTruncatingTail
        config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0)
        b.configuration = config
        b.contentHorizontalAlignment = .leading
        b.addAction(UIAction { [weak self] _ in self?.onOpen?(row.url) }, for: .touchUpInside)
        return b
    }

    /// The first line of `url` that links to `target`.
    static func snippet(in url: URL, mentioning target: String) -> String {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return "" }
        let body = FrontmatterCodec.split(text).1
        let key = LinkParser.key(target)
        for line in body.split(separator: "\n") {
            let s = String(line)
            guard s.contains("[[") else { continue }
            if LinkParser.links(in: s).contains(where: { $0.key == key && !$0.isEmbed }) { return TextStats.preview(s, limit: 160) }
        }
        return ""
    }
}

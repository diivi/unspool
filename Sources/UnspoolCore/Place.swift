import Foundation

/// A place in a note: `📍 [Blue Tokai, Bengaluru](https://maps.apple.com/?ll=12.97160,77.59460&q=Blue%20Tokai)`.
/// The iPhone draws it as a map tile; elsewhere it's a link that opens Maps.
public struct Place: Sendable, Equatable {
    /// "Blue Tokai, Bengaluru": the place, then where it is.
    public let name: String
    public let latitude: Double
    public let longitude: Double

    public init(name: String, latitude: Double, longitude: Double) {
        self.name = name
        self.latitude = latitude
        self.longitude = longitude
    }

    /// "Blue Tokai".
    public var title: String {
        name.components(separatedBy: ", ").first ?? name
    }

    /// "Bengaluru", or nil when the name is one part.
    public var subtitle: String? {
        let parts = name.components(separatedBy: ", ")
        return parts.count > 1 ? parts.dropFirst().joined(separator: ", ") : nil
    }

    public var link: URL {
        var c = URLComponents(string: "https://maps.apple.com/")!
        c.queryItems = [
            URLQueryItem(name: "ll", value: String(format: "%.5f,%.5f", latitude, longitude)),
            URLQueryItem(name: "q", value: title),
        ]
        // Brackets would end the markdown link early.
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "(", with: "%28").replacingOccurrences(of: ")", with: "%29")
        return c.url!
    }

    public var markdown: String {
        let label = name.replacingOccurrences(of: "[", with: "(").replacingOccurrences(of: "]", with: ")")
            .replacingOccurrences(of: "\n", with: " ")
        return "📍 [\(label)](\(link.absoluteString))"
    }

    nonisolated(unsafe) static let lineRegex = try! NSRegularExpression(
        pattern: #"(?:^|(?<=[ \t]))📍 \[([^\]\n]+)\]\((https://maps\.apple\.com/[^)\s]+)\)(?=[ \t]|$)"#, options: [.anchorsMatchLines])

    /// Place lines in a markdown body, each with the range of the whole line (without its newline).
    public static func lines(in body: String) -> [(NSRange, Place)] {
        guard body.contains("📍") else { return [] }
        let ns = body as NSString
        return lineRegex.matches(in: body, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            guard let url = URLComponents(string: ns.substring(with: m.range(at: 2))) else { return nil }
            // ?ll=lat,lon, or the newer ?coordinate=lat,lon.
            let value = url.queryItems?.first { $0.name == "ll" || $0.name == "coordinate" }?.value ?? ""
            let parts = value.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            guard parts.count == 2, (-90...90).contains(parts[0]), (-180...180).contains(parts[1]) else { return nil }
            return (m.range, Place(name: ns.substring(with: m.range(at: 1)), latitude: parts[0], longitude: parts[1]))
        }
    }

    /// Joins a place's name parts once each: ["Sangam Road, Kanakapura", "Kanakapura"] → "Sangam Road, Kanakapura".
    public static func label(_ parts: [String?]) -> String {
        var out: [String] = []
        for part in parts.compactMap({ $0 }) {
            for piece in part.components(separatedBy: ",") {
                let p = piece.trimmingCharacters(in: .whitespacesAndNewlines)
                if !p.isEmpty, !out.contains(where: { $0.caseInsensitiveCompare(p) == .orderedSame }) { out.append(p) }
            }
        }
        return out.joined(separator: ", ")
    }
}

import Foundation

struct WebAvatarBadge: Codable, Equatable, Sendable {
    let initials: String
    let color: String

    init?(initials: String, color: String) {
        let text = initials.trimmingCharacters(in: .whitespacesAndNewlines)
        let letters = CharacterSet.alphanumerics.union(.nonBaseCharacters)
        let hex = color.dropFirst()
        guard (1...3).contains(text.count), text.utf8.count <= 32,
              text.unicodeScalars.contains(where: CharacterSet.alphanumerics.contains),
              text.unicodeScalars.allSatisfy(letters.contains),
              color.first == "#", hex.utf8.count == 6,
              hex.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) })
        else { return nil }
        self.initials = text
        self.color = color.uppercased()
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let text = try values.decode(String.self, forKey: .initials)
        let color = try values.decode(String.self, forKey: .color)
        guard let badge = Self(initials: text, color: color) else {
            throw DecodingError.dataCorruptedError(forKey: .initials, in: values, debugDescription: "Invalid avatar badge")
        }
        self = badge
    }
}

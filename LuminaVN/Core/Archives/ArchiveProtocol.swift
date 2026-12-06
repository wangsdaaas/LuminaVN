import Foundation

protocol VNArchive: AnyObject {
    var sourceURL: URL { get }
    var allNormalizedPaths: [String] { get }
    func readData(normalizedPath: String) -> Data?
}

enum VNPathNormalizer {
    static func normalize(_ raw: String) -> String {
        var path = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\", with: "/")
        while path.hasPrefix("./") {
            path.removeFirst(2)
        }
        while path.hasPrefix("/") {
            path.removeFirst()
        }
        while path.contains("//") {
            path = path.replacingOccurrences(of: "//", with: "/")
        }
        return path.lowercased()
    }
}

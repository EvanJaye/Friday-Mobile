import Foundation

public enum MarkdownBlock: Equatable, Sendable {
  case line(String)
  case heading(Int, String)
  case quote(String)
  case code(String, String)
  case divider
  public static func parse(_ source: String) -> [Self] {
    var result = [Self]()
    var fence = ""
    var language = ""
    var code = [String]()
    for line in source.components(separatedBy: "\n") {
      let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
      if !fence.isEmpty {
        if trimmed.hasPrefix(fence) && trimmed.allSatisfy({ $0 == fence.first }) {
          result.append(.code(language, code.joined(separator: "\n")))
          code = []
          fence = ""
        } else {
          code.append(line)
        }
      } else if trimmed.hasPrefix("~~~") || trimmed.hasPrefix(String(repeating: "\u{60}", count: 3))
      {
        fence = String(trimmed.prefix { $0 == trimmed.first })
        language = trimmed.dropFirst(fence.count).split(separator: " ").first.map(String.init) ?? ""
      } else if let n = trimmed.firstIndex(of: " "), (1...6).contains(trimmed[..<n].count),
        trimmed[..<n].allSatisfy({ $0 == "#" })
      {
        result.append(.heading(trimmed[..<n].count, String(trimmed[n...].dropFirst())))
      } else if trimmed.hasPrefix(">") {
        result.append(.quote(String(trimmed.dropFirst())))
      } else if ["---", "***"].contains(trimmed) {
        result.append(.divider)
      } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
        result.append(.line("• " + trimmed.dropFirst(2)))
      } else if !trimmed.isEmpty {
        result.append(.line(line))
      }
    }
    if !fence.isEmpty { result.append(.code(language, code.joined(separator: "\n"))) }
    return result
  }
}

public enum Syntax {
  public enum Kind: Int, Sendable { case comment = 1, string, number, keyword }
  private static let regex = try! NSRegularExpression(
    pattern:
      #"(//[^\n]*|/\*[\s\S]*?\*/|(?m:^[ \t]*#[^\n]*))|("(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*')|(\b(?:0x[\da-fA-F]+|\d+(?:\.\d+)?)\b)|(\b(?:import|from|as|class|struct|enum|public|private|static|func|function|def|let|var|const|if|else|guard|for|while|in|of|return|case|switch|try|catch|throw|throws|async|await|new|true|false|null|nil|self|this|print|echo|export|type|interface|SELECT|FROM|WHERE|AND|ORDER|BY)\b)"#
  )
  public static func tokens(_ code: String) -> [(Range<String.Index>, Kind)] {
    regex.matches(in: code, range: NSRange(code.startIndex..., in: code)).compactMap { match in
      guard let range = Range(match.range, in: code),
        let i = (1..<match.numberOfRanges).first(where: {
          match.range(at: $0).location != NSNotFound
        }), let kind = Kind(rawValue: i)
      else { return nil }
      return (range, kind)
    }
  }
}

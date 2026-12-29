import Foundation

public enum TableAlignment: Equatable, Sendable {
  case leading, center, trailing
}

public struct MarkdownTable: Equatable, Sendable {
  public let headers: [String]
  public let alignments: [TableAlignment]
  public let rows: [[String]]

  public init(headers: [String], alignments: [TableAlignment], rows: [[String]]) {
    self.headers = headers
    self.alignments = alignments
    self.rows = rows
  }

  /// Suggested point widths for columns based on visible (markup-stripped) text length.
  /// Keeps short columns compact while capping wide columns so prose wraps cleanly on mobile.
  public func suggestedColumnWidths(minWidth: Double = 68, maxWidth: Double = 216) -> [Double] {
    guard !headers.isEmpty else { return [] }
    return headers.indices.map { col in
      var maxUnits = Self.visualWidthUnits(headers[col])
      for row in rows where col < row.count {
        maxUnits = max(maxUnits, Self.visualWidthUnits(row[col]))
      }
      let estimated = maxUnits * 8.0 + 26
      return min(max(estimated, minWidth), maxWidth)
    }
  }

  public static func visualWidthUnits(_ raw: String) -> Double {
    let lines = raw.components(separatedBy: "\n")
    var best = 0.0
    for line in lines {
      let plain = stripInlineMarkdown(line)
      var units = 0.0
      for scalar in plain.unicodeScalars {
        if (scalar.value >= 0x2E80 && scalar.value <= 0x9FFF)
          || (scalar.value >= 0xF900 && scalar.value <= 0xFAFF)
          || (scalar.value >= 0xFE30 && scalar.value <= 0xFE4F)
          || (scalar.value >= 0xFF00 && scalar.value <= 0xFF60)
          || (scalar.value >= 0x20000 && scalar.value <= 0x2FA1F)
        {
          units += 1.9
        } else {
          units += 1.0
        }
      }
      best = max(best, units)
    }
    return best
  }

  static func stripInlineMarkdown(_ input: String) -> String {
    var text = input
    text = text.replacingOccurrences(
      of: #"\[([^\]]+)\]\([^\)]+\)"#, with: "$1", options: .regularExpression)
    text = text.replacingOccurrences(
      of: #"\*\*|__|~~|`"#, with: "", options: .regularExpression)
    text = text.replacingOccurrences(
      of: #"(?<!\*)\*(?!\*)"#, with: "", options: .regularExpression)
    return text.trimmingCharacters(in: .whitespacesAndNewlines)
  }
}

public enum MarkdownListMarker: Equatable, Sendable {
  case bullet
  case ordered(Int)
  case task(checked: Bool)
}

public enum MarkdownBlock: Equatable, Sendable {
  case line(String)
  case heading(Int, String)
  case quote(String)
  case listItem(indent: Int, marker: MarkdownListMarker, text: String)
  case table(MarkdownTable)
  case image(alt: String, url: String)
  case code(String, String)
  case divider

  public static func parse(_ source: String) -> [Self] {
    let normalized =
      source
      .replacingOccurrences(of: "\r\n", with: "\n")
      .replacingOccurrences(of: "\r", with: "\n")
    let lines = normalized.components(separatedBy: "\n")

    var result = [Self]()
    var fence = ""
    var language = ""
    var code = [String]()
    var paragraph = [String]()
    var quoteLines = [String]()

    func flushParagraph() {
      guard !paragraph.isEmpty else { return }
      result.append(.line(paragraph.joined(separator: "\n")))
      paragraph = []
    }

    func flushQuote() {
      guard !quoteLines.isEmpty else { return }
      result.append(.quote(quoteLines.joined(separator: "\n")))
      quoteLines = []
    }

    var i = 0
    while i < lines.count {
      let line = lines[i]
      let trimmed = line.trimmingCharacters(in: .whitespaces)

      if !fence.isEmpty {
        if let fenceChar = fence.first,
          trimmed.count >= fence.count,
          trimmed.hasPrefix(fence),
          trimmed.allSatisfy({ $0 == fenceChar })
        {
          result.append(.code(language, code.joined(separator: "\n")))
          code = []
          fence = ""
          language = ""
        } else {
          code.append(line)
        }
        i += 1
        continue
      }

      if trimmed.isEmpty {
        flushParagraph()
        flushQuote()
        i += 1
        continue
      }

      // Fenced code block (``` or ~~~)
      if let first = trimmed.first, first == "`" || first == "~" {
        let marker = trimmed.prefix { $0 == first }
        if marker.count >= 3 {
          flushParagraph()
          flushQuote()
          fence = String(marker)
          language =
            trimmed.dropFirst(fence.count).split(separator: " ").first.map(String.init) ?? ""
          i += 1
          continue
        }
      }

      // GFM pipe table: header line + delimiter row
      if i + 1 < lines.count,
        let headerCells = parseTableHeader(headerLine: line, delimiterLine: lines[i + 1])
      {
        flushParagraph()
        flushQuote()
        var rows: [[String]] = []
        i += 2
        while i < lines.count {
          let rowLine = lines[i]
          let rowTrimmed = rowLine.trimmingCharacters(in: .whitespaces)
          if rowTrimmed.isEmpty || !rowTrimmed.contains("|") { break }
          // Stop if another delimiter/rule appears unexpectedly
          if isDivider(rowTrimmed) { break }
          let cells = splitTableCells(rowLine).map(normalizeCellText)
          if !cells.isEmpty {
            rows.append(padOrMergeCells(cells, to: headerCells.headers.count))
          }
          i += 1
        }
        result.append(
          .table(
            MarkdownTable(
              headers: headerCells.headers.map(normalizeCellText),
              alignments: headerCells.alignments,
              rows: rows)))
        continue
      }

      // ATX heading (# ... ######)
      if let heading = parseHeading(trimmed) {
        flushParagraph()
        flushQuote()
        result.append(.heading(heading.level, heading.text))
        i += 1
        continue
      }

      // Blockquote (> ...)
      if trimmed.hasPrefix(">") {
        flushParagraph()
        var body = String(trimmed.dropFirst())
        if body.hasPrefix(" ") { body.removeFirst() }
        quoteLines.append(body)
        i += 1
        continue
      }

      // Horizontal rule
      if isDivider(trimmed) {
        flushParagraph()
        flushQuote()
        result.append(.divider)
        i += 1
        continue
      }

      // Standalone Markdown image (`![alt](url)`)
      if let img = parseStandaloneImage(trimmed) {
        flushParagraph()
        flushQuote()
        result.append(.image(alt: img.alt, url: img.url))
        i += 1
        continue
      }

      // List items (task, unordered, ordered)
      if let item = parseListItem(line) {
        flushParagraph()
        flushQuote()
        result.append(.listItem(indent: item.indent, marker: item.marker, text: item.text))
        i += 1
        continue
      }

      flushQuote()
      paragraph.append(line)
      i += 1
    }

    flushParagraph()
    flushQuote()
    if !fence.isEmpty {
      result.append(.code(language, code.joined(separator: "\n")))
    }
    return result
  }

  private static func parseHeading(_ trimmed: String) -> (level: Int, text: String)? {
    guard let space = trimmed.firstIndex(of: " ") else { return nil }
    let prefix = trimmed[..<space]
    guard (1...6).contains(prefix.count), prefix.allSatisfy({ $0 == "#" }) else { return nil }
    var text = trimmed[space...].trimmingCharacters(in: .whitespaces)
    // Strip optional closing ATX hashes (`## Title ##`).
    if let lastNonHash = text.lastIndex(where: { $0 != "#" }) {
      let trailing = text[text.index(after: lastNonHash)...]
      if !trailing.isEmpty && text[lastNonHash] == " " {
        text = String(text[...lastNonHash]).trimmingCharacters(in: .whitespaces)
      }
    }
    return (prefix.count, text)
  }

  private static func parseStandaloneImage(_ trimmed: String) -> (alt: String, url: String)? {
    guard trimmed.hasPrefix("!["), trimmed.hasSuffix(")") else { return nil }
    guard let closeBracket = trimmed.range(of: "](") else { return nil }
    let altStart = trimmed.index(trimmed.startIndex, offsetBy: 2)
    guard altStart <= closeBracket.lowerBound else { return nil }
    let alt = String(trimmed[altStart..<closeBracket.lowerBound])
    let urlStart = closeBracket.upperBound
    let urlEnd = trimmed.index(before: trimmed.endIndex)
    guard urlStart < urlEnd else { return nil }
    let rawURL = String(trimmed[urlStart..<urlEnd]).trimmingCharacters(in: .whitespaces)
    let cleanURL: String
    if rawURL.hasPrefix("<"), rawURL.hasSuffix(">"), rawURL.count >= 2 {
      cleanURL = String(rawURL.dropFirst().dropLast())
    } else {
      cleanURL = rawURL
    }
    guard !cleanURL.isEmpty, !cleanURL.contains("\n") else { return nil }
    // Avoid swallowing lines like `![a](u1) and ![b](u2)`.
    if !rawURL.hasPrefix("<"), cleanURL.contains(")") { return nil }
    return (alt, cleanURL)
  }

  private static func isDivider(_ trimmed: String) -> Bool {
    let compact = trimmed.filter { $0 != " " && $0 != "\t" }
    guard compact.count >= 3, let ch = compact.first, ch == "-" || ch == "*" || ch == "_" else {
      return false
    }
    return compact.allSatisfy { $0 == ch }
  }

  private static func parseListItem(_ line: String)
    -> (indent: Int, marker: MarkdownListMarker, text: String)?
  {
    var spaces = 0
    var idx = line.startIndex
    while idx < line.endIndex {
      let ch = line[idx]
      if ch == " " {
        spaces += 1
      } else if ch == "\t" {
        spaces += 2
      } else {
        break
      }
      idx = line.index(after: idx)
    }
    let indent = min(spaces / 2, 4)
    let rest = line[idx...]

    // Unordered & task list: `- `, `* `, `+ `
    if let first = rest.first, first == "-" || first == "*" || first == "+" {
      let afterBullet = rest.index(after: rest.startIndex)
      if afterBullet < rest.endIndex, rest[afterBullet] == " " {
        let content = String(rest[rest.index(after: afterBullet)...])
        if content.hasPrefix("[ ] ") {
          return (indent, .task(checked: false), String(content.dropFirst(4)))
        }
        if content.hasPrefix("[x] ") || content.hasPrefix("[X] ") {
          return (indent, .task(checked: true), String(content.dropFirst(4)))
        }
        return (indent, .bullet, content)
      }
    }

    // Ordered list: `1. `, `12. `, `1) `
    let digits = rest.prefix { $0.isNumber }
    if !digits.isEmpty, digits.count <= 6, let number = Int(digits) {
      let afterDigits = rest.index(rest.startIndex, offsetBy: digits.count)
      if afterDigits < rest.endIndex, rest[afterDigits] == "." || rest[afterDigits] == ")" {
        let afterPunct = rest.index(after: afterDigits)
        if afterPunct < rest.endIndex, rest[afterPunct] == " " {
          let content = String(rest[rest.index(after: afterPunct)...])
          return (indent, .ordered(number), content)
        }
      }
    }

    return nil
  }

  private static func parseTableHeader(headerLine: String, delimiterLine: String)
    -> (headers: [String], alignments: [TableAlignment])?
  {
    let hTrim = headerLine.trimmingCharacters(in: .whitespaces)
    let dTrim = delimiterLine.trimmingCharacters(in: .whitespaces)
    guard hTrim.contains("|"), dTrim.contains("|") else { return nil }

    let headers = splitTableCells(hTrim)
    let delims = splitTableCells(dTrim)
    guard headers.count >= 1, delims.count == headers.count else { return nil }

    var alignments: [TableAlignment] = []
    alignments.reserveCapacity(delims.count)
    for cell in delims {
      guard let align = parseAlignmentCell(cell) else { return nil }
      alignments.append(align)
    }
    // Single-column tables still need leading or trailing pipe to avoid matching prose.
    if headers.count == 1 && !(hTrim.hasPrefix("|") || hTrim.hasSuffix("|")) {
      return nil
    }
    return (headers, alignments)
  }

  private static func parseAlignmentCell(_ raw: String) -> TableAlignment? {
    let cell = raw.trimmingCharacters(in: .whitespaces)
    guard !cell.isEmpty else { return nil }
    let hasLeft = cell.hasPrefix(":")
    let hasRight = cell.hasSuffix(":")
    var core = cell[...]
    if hasLeft { core = core.dropFirst() }
    if hasRight && !core.isEmpty { core = core.dropLast() }
    guard !core.isEmpty, core.allSatisfy({ $0 == "-" }) else { return nil }
    if hasLeft && hasRight { return .center }
    if hasRight { return .trailing }
    return .leading
  }

  static func splitTableCells(_ line: String) -> [String] {
    var trimmed = line.trimmingCharacters(in: .whitespaces)
    if trimmed.hasPrefix("|") {
      trimmed.removeFirst()
    }
    if trimmed.hasSuffix("|") && !isTrailingCharEscaped(trimmed) {
      trimmed.removeLast()
    }

    var cells: [String] = []
    var current = ""
    var inCodeTicks = 0
    let chars = Array(trimmed)
    var i = 0

    while i < chars.count {
      let ch = chars[i]
      if ch == "\\" && i + 1 < chars.count && chars[i + 1] == "|" && inCodeTicks == 0 {
        current.append("|")
        i += 2
        continue
      }
      if ch == "`" {
        var tickCount = 0
        while i < chars.count && chars[i] == "`" {
          tickCount += 1
          current.append("`")
          i += 1
        }
        if inCodeTicks == 0 {
          inCodeTicks = tickCount
        } else if inCodeTicks == tickCount {
          inCodeTicks = 0
        }
        continue
      }
      if ch == "|" && inCodeTicks == 0 {
        cells.append(current.trimmingCharacters(in: .whitespaces))
        current = ""
        i += 1
        continue
      }
      current.append(ch)
      i += 1
    }
    cells.append(current.trimmingCharacters(in: .whitespaces))
    return cells
  }

  private static func isTrailingCharEscaped(_ text: String) -> Bool {
    guard text.hasSuffix("|") else { return false }
    var backslashes = 0
    var idx = text.index(before: text.endIndex)
    while idx > text.startIndex {
      idx = text.index(before: idx)
      if text[idx] == "\\" {
        backslashes += 1
      } else {
        break
      }
    }
    return backslashes % 2 == 1
  }

  private static func normalizeCellText(_ raw: String) -> String {
    raw.replacingOccurrences(
      of: #"<br\s*/?>"#, with: "\n", options: [.regularExpression, .caseInsensitive]
    )
    .trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private static func padOrMergeCells(_ cells: [String], to count: Int) -> [String] {
    if cells.count == count { return cells }
    if cells.count < count {
      return cells + Array(repeating: "", count: count - cells.count)
    }
    var result = Array(cells.prefix(count - 1))
    result.append(cells[(count - 1)...].joined(separator: " | "))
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

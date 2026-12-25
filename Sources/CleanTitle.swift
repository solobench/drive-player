import Foundation

// cleanTitle: turn a Drive file name (plus its parent folder name) into a readable title.
// Foundation only, no top-level code. Never returns an empty or letterless title:
// when the file name gives nothing usable it tries the folder, and otherwise it keeps the
// original stem (extension removed) rather than guessing.

private let videoExtensions: Set<String> = ["mp4", "mkv", "avi", "m4v", "mov", "wmv", "ts", "webm", "mpg", "mpeg", "flv"]

private let qualityWords: [String: String] = [
    "2160p": "2160p", "4k": "2160p", "uhd": "2160p",
    "1080p": "1080p", "1080i": "1080p",
    "720p": "720p", "480p": "480p",
]

private let sourceWords: Set<String> = [
    "webrip", "webdl", "web-dl", "bluray", "blu-ray", "bdrip", "brrip", "hdtv", "dvdrip",
    "hdrip", "remux", "amzn", "dsnp", "hmax", "atvp", "hulu",
]

private let sampleWords: Set<String> = ["sample", "trailer", "teaser"]

// Names that say nothing about the title on their own; the folder name is used instead.
private let genericWords: Set<String> = ["sample", "trailer", "teaser", "video", "movie", "clip", "untitled", "episode", "new", "copy"]

// Codec and audio tags. Dotted forms are protected before splitting (see protectDottedTags).
private let techTagRegex = try! NSRegularExpression(
    pattern: "^(x26[45]|h26[45]|hevc|avc|xvid|10bit|ddp?|dd|eac3|ac3|aac|dts(hd)?|flac|truehd|atmos|\\d{1,2}ch)\\d*(\\d?ch)?$",
    options: [])

// Leading "www.site.com - " or "[site.com] - " style prefixes.
private let sitePrefixRegex = try! NSRegularExpression(
    pattern: "^\\s*\\[?(www\\.)?[a-z0-9-]+\\.(com|net|org|to|ws|io|me|cc|xyz|tv|ru)\\]?\\s*[-\u{2013}\u{2014}|]\\s*",
    options: [.caseInsensitive])

/// A rule compiled once. Compiling these for every name was most of the time the app took to open.
struct Rule: @unchecked Sendable {
    private let r: NSRegularExpression
    init(_ p: String, _ o: NSRegularExpression.Options = [.caseInsensitive]) { r = try! NSRegularExpression(pattern: p, options: o) }
    func replace(in s: inout String, _ with: String) {
        let all = NSRange(location: 0, length: s.utf16.count)
        guard r.firstMatch(in: s, range: all) != nil else { return }
        s = r.stringByReplacingMatches(in: s, range: all, withTemplate: with); s.makeContiguousUTF8()
    }
}

private enum TokenKind {
    case year(Int)
    case episode(String)
    case quality(String)
    case tag
    case sample        // sample / trailer / teaser: ends the title, never leads it
}

private func isYearKind(_ k: TokenKind) -> Bool {
    if case .year = k { return true }
    return false
}

private func isSampleKind(_ k: TokenKind) -> Bool {
    if case .sample = k { return true }
    return false
}

private func isDigits(_ s: Substring, _ lo: Int, _ hi: Int) -> Bool {
    s.count >= lo && s.count <= hi && s.allSatisfy { ("0"..."9").contains($0) }
}

private let wordEdges = CharacterSet(charactersIn: "[](){}.,;:!?'\"*")
private func bareWord(_ raw: String) -> String { raw.trimmingCharacters(in: wordEdges).lowercased() }

// "s01e02", "s01e02e03", "1x02" -> S01E02 / S01E02E03. Anything else is nil.
private func episodeCode(_ b: String) -> String? {
    if b.hasPrefix("s") {
        let parts = b.dropFirst().split(separator: "e", omittingEmptySubsequences: false)
        guard parts.count >= 2, isDigits(parts[0], 1, 2) else { return nil }
        guard parts.dropFirst().allSatisfy({ isDigits($0, 1, 3) }) else { return nil }
        var out = String(format: "S%02d", Int(parts[0]) ?? 0)
        for p in parts.dropFirst() { out += String(format: "E%02d", Int(p) ?? 0) }
        return out
    }
    let parts = b.split(separator: "x", omittingEmptySubsequences: false)
    if parts.count == 2, isDigits(parts[0], 1, 2), isDigits(parts[1], 2, 3) {
        return String(format: "S%02dE%02d", Int(parts[0]) ?? 0, Int(parts[1]) ?? 0)
    }
    return nil
}

private func classify(_ raw: String) -> TokenKind? {
    let b = bareWord(raw)
    if b.isEmpty { return nil }
    if isDigits(Substring(b), 4, 4), let y = Int(b), (1900...2099).contains(y) { return .year(y) }
    if let e = episodeCode(b) { return .episode(e) }
    if let q = qualityWords[b] { return .quality(q) }
    if sampleWords.contains(b) { return .sample }
    if videoExtensions.contains(b) { return .tag }   // a stray extension is not a title
    if sourceWords.contains(b) { return .tag }
    // Every such tag starts with one of these letters or a digit, so most words skip the slower test.
    guard let c = b.utf8.first, c > 127 || (48...57).contains(c) || "xhadeft".utf8.contains(c) else { return nil }
    if techTagRegex.firstMatch(in: b, range: NSRange(b.startIndex..., in: b)) != nil { return .tag }
    return nil
}

// Dotted release tags become single tokens so the dot-to-space step does not split them.
private let dottedTags: [(Rule, String)] = [
    ("h.264", "h264"), ("h.265", "h265"), ("x.264", "x264"), ("x.265", "x265"),
    ("web.dl", "web-dl"), ("ddp5.1", "ddp51ch"), ("dd5.1", "dd51ch"),
    ("5.1", "51ch"), ("2.0", "20ch"), ("7.1", "71ch"),
].map { (Rule("(?<![0-9])" + NSRegularExpression.escapedPattern(for: $0) + "(?![0-9])"), $1) }   // not inside a longer number: "2015.1080p" must not read as "5.1"
private func protectDottedTags(_ s: String) -> String {
    var out = s
    for (rule, to) in dottedTags { rule.replace(in: &out, to) }
    return out
}

// Bracket and paren groups. A group that is itself a marker (year, quality, codec...) is kept
// as a token so the cut logic sees it. Leading non-marker groups are release tags and are dropped.
// Later non-marker groups keep their words, unless they look like a site or tag (dots or dashes).
private func expandGroups(_ s: String) -> String {
    guard s.contains(where: { $0 == "[" || $0 == "(" }) else { return s }
    let chars = Array(s)
    var out = ""
    var seenText = false
    var i = 0
    while i < chars.count {
        let c = chars[i]
        if c == "[" || c == "(" {
            let close: Character = c == "[" ? "]" : ")"
            if let j = chars[(i + 1)...].firstIndex(of: close) {
                let content = String(chars[(i + 1)..<j])
                if classify(content) != nil {
                    out += " \(content) "
                } else if seenText && !content.contains(".") && !content.contains("-") {
                    out += " \(content) "
                } else {
                    out += " "
                }
                i = j + 1
                continue
            }
        }
        if !c.isWhitespace { seenText = true }
        out.append(c)
        i += 1
    }
    return out
}

private func removeExtension(_ name: String) -> String {
    guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return name }
    let ext = name[name.index(after: dot)...].lowercased()
    return videoExtensions.contains(ext) ? String(name[..<dot]) : name
}

private let titleEdges = CharacterSet(charactersIn: " -\u{2013}\u{2014}|:,;")
func analyse(_ raw: String) -> (title: String, year: Int?, episode: String?, quality: String?) {
    var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if s.utf8.contains(46) { s = sitePrefixRegex.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: ""); s.makeContiguousUTF8() }

    let dots = s.filter { $0 == "." }.count
    let spaces = s.filter { $0 == " " }.count
    let dotMode = (spaces == 0 && dots >= 1) || (dots >= 2 && dots > spaces)   // release-style names
    if dotMode { s = protectDottedTags(s) }

    s = expandGroups(s)
    s = s.replacingOccurrences(of: "_", with: " ")
    if dotMode { s = s.replacingOccurrences(of: ".", with: " ") }

    let tokens = s.split(separator: " ").map(String.init)
    let kinds: [TokenKind?] = tokens.map(classify)

    // Leading quality/episode/tag tokens carry no title; a leading year stays in the title.
    var start = 0
    while start < tokens.count, let k = kinds[start], !isYearKind(k), !isSampleKind(k) { start += 1 }

    func hasYear(from idx: Int) -> Bool {
        guard idx < kinds.count else { return false }
        return kinds[idx...].contains { $0.map(isYearKind) ?? false }
    }

    // The title ends at the first marker. A year is part of the title when it is the first
    // token, or when a later year exists (so "Title 2049 (2017)" keeps 2049 in the title).
    var cut = tokens.count
    var i = start
    while i < tokens.count {
        if let k = kinds[i] {
            if isYearKind(k), i == start || hasYear(from: i + 1) {
                i += 1
                continue
            }
            if isSampleKind(k), i == start {
                i += 1
                continue
            }
            cut = i
            break
        }
        i += 1
    }

    var year: Int? = nil
    if cut < tokens.count, let k = kinds[cut], case .year(let y) = k {
        year = y
    } else if cut < tokens.count {
        for j in (cut + 1)..<max(cut + 1, tokens.count) {
            if let k = kinds[j], case .year(let y) = k { year = y; break }
        }
    }

    var episode: String? = nil
    var quality: String? = nil
    for k in kinds {
        guard let k = k else { continue }
        switch k {
        case .episode(let e): if episode == nil { episode = e }
        case .quality(let q): if quality == nil { quality = q }
        default: break
        }
    }

    var titleTokens = Array(tokens[start..<cut])
    while let last = titleTokens.last,
          last == "-" || last == "\u{2013}" || last == "\u{2014}" || last == "|"
            || (last.hasPrefix("-") && last.count <= 12) {
        titleTokens.removeLast()
    }
    let title = titleTokens.joined(separator: " ").trimmingCharacters(in: titleEdges)
    return (title, year, episode, quality)
}

// A title needs two letters, or be a bare four-digit title such as 1917 or 2012.
func isUsable(_ title: String) -> Bool {
    let t = title.trimmingCharacters(in: .whitespaces)
    if genericWords.contains(t.lowercased()) { return false }
    if t.count == 4, t.allSatisfy({ ("0"..."9").contains($0) }) { return true }
    return t.filter { $0.isLetter }.count >= 2
}

func cleanTitle(file: String, folder: String?) -> (title: String, year: Int?, episode: String?, quality: String?) {
    let stem = removeExtension(file)
    let fromFile = analyse(stem)
    if isUsable(fromFile.title) {
        return (fromFile.title, fromFile.year, fromFile.episode, fromFile.quality)
    }
    if let folder = folder {
        let fromFolder = analyse(removeExtension(folder))
        if isUsable(fromFolder.title) {
            return (fromFolder.title, fromFile.year, fromFile.episode, fromFile.quality)
        }
    }
    // Unsure: keep the original stem rather than invent a title.
    return (stem, fromFile.year, fromFile.episode, fromFile.quality)
}

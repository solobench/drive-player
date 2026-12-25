import Foundation

/// The title shown on a card. `cleanTitle` stops at the year, which is right for films but drops the part that
/// tells clips apart ("Name - [site.com] - [2014] - What It Is - 1080p"). This keeps every meaningful word.
func displayTitle(file: String, folder: String?) -> (title: String, year: Int?, episode: String?, quality: String?) {
    let ext = (file as NSString).pathExtension, name = tidied((file as NSString).deletingPathExtension)
    // A name that was nothing but an advert says nothing, so the folder's name is better.
    let useful = name.contains { $0.isLetter || $0.isNumber }
    let t = plainTitle(file: useful ? (ext.isEmpty ? name : name + "." + ext) : (folder ?? file), folder: folder.map(tidied))
    let e = episodeNumbers(name).map { String(format: "S%02dE%02d", $0.season, $0.episode) }
    return (t.title, t.year, t.episode ?? e, t.quality)
}
/// Season and episode from names like "S02E05" or "2x05".
func episodeNumbers(_ s: String) -> (season: Int, episode: Int)? {
    // Both forms need a digit straight after an "s" or around an "x"; most names have neither, and looking is much quicker than matching.
    var a: UInt8 = 0, b: UInt8 = 0, plain = true, maybe = false
    for c in s.utf8 {
        let digit = (48...57).contains(c); if c > 127 { plain = false; break }
        if digit, b | 32 == 115 || (b == 120 && (48...57).contains(a)) { maybe = true }
        a = b; b = c
    }
    guard maybe || !plain else { return nil }
    for p in [#/(?i)(?:^|[^a-z0-9])s(\d{1,2})[\s._-]*e(\d{1,3})(?!\d)/#, #/(?:^|[^A-Za-z0-9])(\d{1,2})x(\d{2,3})(?!\d)/#] {
        if let m = s.firstMatch(of: p), let a = Int(m.1), let b = Int(m.2) { return (a, b) }
    }
    return nil
}
/// Takes out invisible characters and advert lines ("Visit site.com FOR MORE") that hide the real words.
private func tidied(_ s: String) -> String {
    if s.utf8.allSatisfy({ $0 < 128 }) { return withoutAdvert(s) }
    // The joiners matter in Indian scripts, so they stay there.
    let indian = s.unicodeScalars.contains { (0x900...0xDFF).contains($0.value) }
    let gone: Set<UInt32> = indian ? [0x200B, 0x2060, 0xFEFF, 0xAD] : [0x200B, 0x200C, 0x200D, 0x2060, 0xFEFF, 0xAD]
    let t = String(String.UnicodeScalarView(s.unicodeScalars.filter { !gone.contains($0.value) })).precomposedStringWithCanonicalMapping
    return withoutAdvert(t)
}
private func withoutAdvert(_ s: String) -> String {
    guard s.range(of: "visit", options: .caseInsensitive) != nil else { return s }
    var t = s; Rules.advert.replace(in: &t, " "); Rules.spaces.replace(in: &t, " "); return t.trimmingCharacters(in: .whitespaces)
}
private enum Rules {
    static let advert = Rule(#"\bvisit\s+\S+\s+for\s+more\s*\d*\b"#), spaces = Rule(#"\s+"#)
    static let siteInBrackets = Rule(#"\[[^\]]*\.(com|net|org|tv|xxx|mx|to|cc|me|co|io)[^\]]*\]"#)            // [site.com]
    static let siteInFront = Rule(#"^\s*(www\.)?[\w-]+\.(com|net|org)\s*[-–_]\s*"#)                          // site.com -
    static let dots = Rule(#"[._]+"#), lines = Rule(#"_+"#), innerDot = Rule(#"(?<=[A-Za-z0-9])\.(?=[A-Za-z0-9])"#)
    /// Everything from the first technical word on describes the file, not the video.
    static let technical = Rule(#"[\s\[(\-]*\b(2160p|1440p|1080p|1080i|720p|576p|480p|540p|360p|216p|4k|uhd|web[ -]?dl|web[ -]?rip|bluray|blu-ray|brrip|bdrip|hdtv|hdrip|dvdrip|x ?26[45]|h ?26[45]|hevc|av1|xvid)\b.*$"#)
    static let xxx = Rule(#"\bxxx\b"#), emptyBrackets = Rule(#"\[\s*\]|\(\s*\)"#), dashes = Rule(#"(\s*[-–]\s*){2,}"#), edges = Rule(#"^[\s\-–]+|[\s\-–\[(]+$"#)
    private static let lock = NSLock(); nonisolated(unsafe) private static var years: [Int: (Rule, Rule)] = [:]
    /// The year in brackets, and the year at the end.
    static func year(_ y: Int) -> (Rule, Rule) {
        lock.withLock { if let r = years[y] { return r }; let r = (Rule(#"[\[(]\s*\#(y)\s*[\])]"#), Rule(#"\s*\b\#(y)\s*$"#)); years[y] = r; return r }
    }
}
private func plainTitle(file: String, folder: String?) -> (title: String, year: Int?, episode: String?, quality: String?) {
    let c = cleanTitle(file: file, folder: folder)
    let stem = (file as NSString).deletingPathExtension
    var s = stem
    func sub(_ r: Rule, _ to: String) { r.replace(in: &s, to) }
    if s.utf8.contains(46) { sub(Rules.siteInBrackets, " "); sub(Rules.siteInFront, "") }
    if !s.contains(" ") { sub(Rules.dots, " ") } else { sub(Rules.lines, " "); sub(Rules.innerDot, " ") }
    sub(Rules.technical, ""); sub(Rules.xxx, " ")
    if let y = c.year { let (inside, last) = Rules.year(y); sub(inside, " "); sub(last, "") }
    sub(Rules.emptyBrackets, " "); sub(Rules.spaces, " "); sub(Rules.dashes, " - "); sub(Rules.edges, "")

    func words(_ t: String) -> [String] { t.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init) }
    let have = Set(words(c.title)), full = words(s)
    let extra = full.filter { !have.contains($0) && $0 != c.year.map(String.init) }
    guard full.count >= 2, !extra.isEmpty else { return c }
    // The file name was useless and the folder's name was used instead: keep that.
    guard have.isSubset(of: Set(words(stem))) || full.count >= 3 else { return c }
    return (s, c.year, nil, c.quality)
}

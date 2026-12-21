//
//  YerushalmiSefariaLink.swift
//  Rabbi Ovadiah Yosef Calendar
//

import Foundation

/// Sefaria numbers the Jerusalem Talmud by chapter, halacha and segment, not by daf. Its index has a "Vilna" map from each
/// Vilna amud to a range of segments, so the link for a daf is looked up there: from the start of amud a to the end of amud b.
enum YerushalmiSefariaLink {

    /// Calls completion on the main thread with the link for the daf, or the masechta's link if the lookup fails.
    static func link(masechta: String, daf: Int, completion: @escaping (URL?) -> Void) {
        let book = "Jerusalem_Talmud_" + masechta
        let fallback = URL(string: "https://www.sefaria.org/" + book)
        guard let indexURL = URL(string: "https://www.sefaria.org/api/v2/index/" + book) else {
            completion(fallback)
            return
        }
        var request = URLRequest(url: indexURL)
        request.timeoutInterval = 10
        URLSession.shared.dataTask(with: request) { data, _, _ in
            let range = data.flatMap { segmentRange(indexJSON: $0, daf: daf) }
            let url = range.flatMap { URL(string: "https://www.sefaria.org/" + book + "." + $0) } ?? fallback
            DispatchQueue.main.async {
                completion(url)
            }
        }.resume()
    }

    /// E.g. "1.1.1-1.6.11" for the daf, from the index's Vilna map.
    static func segmentRange(indexJSON: Data, daf: Int) -> String? {
        guard let index = try? JSONSerialization.jsonObject(with: indexJSON) as? [String: Any],
              let title = index["title"] as? String,
              let alts = index["alts"] as? [String: Any],
              let vilna = alts["Vilna"] as? [String: Any],
              let nodes = vilna["nodes"] as? [[String: Any]] else {
            return nil
        }
        let amudim = [(daf - 1) * 2, (daf - 1) * 2 + 1]
        var refs: [String] = []
        for node in nodes {
            guard let start = (node["startingAddress"] as? String).flatMap(amudIndex), let nodeRefs = node["refs"] as? [String] else {
                continue
            }
            for (offset, ref) in nodeRefs.enumerated() where amudim.contains(start + offset) {
                refs.append(ref)
            }
        }
        guard let first = refs.first.flatMap({ segments(of: $0, title: title) }),
              let last = refs.last.flatMap({ segments(of: $0, title: title) }) else {
            return nil
        }
        return first.start.map(String.init).joined(separator: ".") + "-" + last.end.map(String.init).joined(separator: ".")
    }

    /// "12a" is amud 22 (counting from 1a = 0).
    private static func amudIndex(_ address: String) -> Int? {
        guard let side = address.last, side == "a" || side == "b", let page = Int(address.dropLast()) else {
            return nil
        }
        return (page - 1) * 2 + (side == "b" ? 1 : 0)
    }

    /// "Jerusalem Talmud Berakhot 1:1:31-2:7" is from [1, 1, 31] to [1, 2, 7].
    private static func segments(of ref: String, title: String) -> (start: [Int], end: [Int])? {
        guard ref.hasPrefix(title + " ") else { return nil }
        let parts = ref.dropFirst(title.count + 1).split(separator: "-")
        let start = parts.first.map { $0.split(separator: ":").compactMap { Int($0) } } ?? []
        guard start.count == 3 else { return nil }
        guard parts.count == 2 else { return (start, start) }
        let endPart = parts[1].split(separator: ":").compactMap { Int($0) }
        guard (1...3).contains(endPart.count) else { return nil }
        return (start, Array(start.prefix(3 - endPart.count)) + endPart)
    }
}

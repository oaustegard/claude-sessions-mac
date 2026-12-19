import Foundation

/// The popup's search box: every word typed must appear (any case) in the text a row or history entry shows.
public enum PopupSearch {
    public static func terms(_ query: String) -> [String] {
        query.lowercased().split(whereSeparator: { $0.isWhitespace }).map(String.init)
    }

    public static func matches(_ query: String, in fields: [String]) -> Bool {
        let wanted = terms(query)
        if wanted.isEmpty { return true }
        let haystack = fields.joined(separator: "\n").lowercased()
        return wanted.allSatisfy { haystack.contains($0) }
    }
}

public extension PopupModel {
    /// The model with only the rows and history entries matching `query`; the same model for an empty query.
    func filtered(by query: String) -> PopupModel {
        if PopupSearch.terms(query).isEmpty { return self }
        var m = self
        m.rows = rows.filter {
            PopupSearch.matches(query, in: [$0.where, $0.name, $0.alias, $0.project, $0.line, $0.cwd, $0.state.rawValue])
        }
        m.history = history.filter {
            PopupSearch.matches(query, in: [$0.where, $0.name, $0.reason])
        }
        return m
    }
}

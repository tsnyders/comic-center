/// Search filters a source offers. Values are copied and edited by the filter sheet,
/// then passed back to `MangaSource.search`.
public enum SourceFilter: Sendable, Hashable {
    case text(name: String, value: String)
    case select(SelectFilter)
    case triState(TriStateFilter)
    case sort(SortFilter)
    /// A named set of tri-state items (tags, statuses, ratings).
    case group(GroupFilter)

    public var name: String {
        switch self {
        case .text(let name, _): name
        case .select(let f): f.name
        case .triState(let f): f.name
        case .sort(let f): f.name
        case .group(let f): f.name
        }
    }
}

public enum TriState: String, Sendable, Hashable, Codable {
    case ignore, include, exclude
}

public struct TriStateFilter: Sendable, Hashable {
    public var name: String
    /// Source-native value; defaults to `name`.
    public var value: String
    public var state: TriState

    public init(name: String, value: String? = nil, state: TriState = .ignore) {
        self.name = name
        self.value = value ?? name
        self.state = state
    }
}

public struct SelectFilter: Sendable, Hashable {
    public var name: String
    public var options: [String]
    /// Source-native value per option; defaults to the labels.
    public var values: [String]?
    public var selectedIndex: Int

    public init(name: String, options: [String], values: [String]? = nil, selectedIndex: Int = 0) {
        self.name = name
        self.options = options
        self.values = values
        self.selectedIndex = selectedIndex
    }

    public var value: String { pick(values ?? options, selectedIndex) }
}

public struct SortFilter: Sendable, Hashable {
    public var name: String
    public var options: [String]
    public var values: [String]?
    public var selectedIndex: Int
    public var ascending: Bool
    /// False when the source has no asc/desc switch.
    public var directional: Bool

    public init(
        name: String, options: [String], values: [String]? = nil, selectedIndex: Int = 0,
        ascending: Bool = false, directional: Bool = true
    ) {
        self.name = name
        self.options = options
        self.values = values
        self.selectedIndex = selectedIndex
        self.ascending = ascending
        self.directional = directional
    }

    public var value: String { pick(values ?? options, selectedIndex) }
}

public struct GroupFilter: Sendable, Hashable {
    public var name: String
    public var items: [TriStateFilter]
    /// False when the source only supports "include".
    public var excludable: Bool

    public init(name: String, items: [TriStateFilter], excludable: Bool = true) {
        self.name = name
        self.items = items
        self.excludable = excludable
    }

    public var included: [String] { items.filter { $0.state == .include }.map(\.value) }
    public var excluded: [String] { items.filter { $0.state == .exclude }.map(\.value) }
}

private func pick(_ list: [String], _ index: Int) -> String {
    list.indices.contains(index) ? list[index] : (list.first ?? "")
}

/// A per-source setting shown on the source settings screen; stored in `source_setting`.
public enum SourcePreference: Sendable, Hashable {
    case toggle(key: String, title: String, defaultValue: Bool)
    case text(key: String, title: String, defaultValue: String)
    case select(key: String, title: String, options: [String], values: [String], defaultValue: String)
    case multiSelect(key: String, title: String, options: [String], values: [String], defaultValue: [String])

    public var key: String {
        switch self {
        case .toggle(let key, _, _), .text(let key, _, _),
             .select(let key, _, _, _, _), .multiSelect(let key, _, _, _, _): key
        }
    }
}

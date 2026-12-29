import Foundation

/// The keyboard behaviour of the ring with no UI or system calls, so it can be tested directly.
public struct RingMachine: Equatable {
    public enum Input: Equatable {
        case trigger(reverse: Bool), next, previous, modifierReleased
        case tools, details, snippets, ai, keys
        case setQuery(String)
        case togglePreview, delete, pin, beginSearch, type(String), backspace, confirm, cancel
    }
    public enum Effect: Equatable { case none, open, refresh, close, paste(Int), delete(Int), pin(Int), apply(Pane, Int) }
    public enum Pane: Equatable { case list, tools, details, snippets, ai, keys }

    public private(set) var isOpen = false
    public private(set) var index = 0
    public private(set) var query: String?
    /// Tools and details are a second list. `option` is the row selected in it.
    public private(set) var pane = Pane.list
    public private(set) var option = 0
    public private(set) var enlarged = false
    public var isSearching: Bool { query != nil }

    public init() {}

    /// `count` is the number of items shown, `options` the number of rows in the open pane.
    public mutating func handle(_ input: Input, count: Int, options: Int = 0) -> Effect {
        guard isOpen else {
            guard case .trigger = input else { return .none }
            self = RingMachine()
            isOpen = true
            return .open
        }
        if pane != .list { return handlePane(input, count, options) }
        switch input {
        case .tools, .details, .snippets, .ai, .keys:
            guard !isSearching, count > 0 || input == .snippets || input == .keys else { return .none }
            pane = Self.pane(for: input)
            option = 0
            return .refresh
        case .trigger(let reverse): return move(reverse ? -1 : 1, count)
        case .next: return move(1, count)
        case .previous: return move(-1, count)
        // Search needs free hands, so releasing the modifier must not paste.
        case .modifierReleased: return isSearching ? .none : commit(count)
        case .confirm: return commit(count)
        case .cancel: return close()
        case .togglePreview: enlarged.toggle(); return .refresh
        case .delete: return count > 0 ? .delete(index) : .none
        case .pin: return count > 0 ? .pin(index) : .none
        case .beginSearch: if query == nil { query = "" }; return .refresh
        case .type(let s):
            guard let q = query else { return .none }
            query = q + s; index = 0; return .refresh
        case .setQuery(let s):
            guard query != nil else { return .none }
            query = s; index = 0; return .refresh
        case .backspace:
            guard let q = query, !q.isEmpty else { return .none }
            query = String(q.dropLast()); index = 0; return .refresh
        }
    }

    public mutating func clamp(count: Int) { index = max(0, min(index, count - 1)) }
    /// Points at a row of the open side list.
    public mutating func choose(_ i: Int) { if pane != .list { option = i } }
    public mutating func select(_ i: Int, count: Int) { index = i; clamp(count: count) }

    private static func pane(for input: Input) -> Pane {
        switch input {
        case .tools: .tools
        case .details: .details
        case .snippets: .snippets
        case .ai: .ai
        case .keys: .keys
        default: .list
        }
    }

    private mutating func handlePane(_ input: Input, _ count: Int, _ options: Int) -> Effect {
        func step(_ by: Int) -> Effect {
            guard options > 0 else { return .none }
            option = (option + by + options) % options
            return .refresh
        }
        switch input {
        // The key that opened the list goes back to it, already on the next item, so there is no key just for going back.
        case .trigger(let reverse):
            pane = .list; option = 0
            _ = move(reverse ? -1 : 1, count)
            return .refresh
        case .next: return step(1)
        case .previous: return step(-1)
        case .tools, .details, .snippets, .ai, .keys:
            let wanted = Self.pane(for: input)
            if pane == wanted { return step(1) }
            pane = wanted; option = 0
            return .refresh
        case .cancel: pane = .list; return .refresh
        case .modifierReleased, .confirm:
            // The list of keys is only for reading.
            let result = pane == .keys ? Effect.close : .apply(pane, option)
            _ = close()
            return options > 0 ? result : .close
        default: return .none
        }
    }

    private mutating func move(_ step: Int, _ count: Int) -> Effect {
        guard count > 0 else { return .none }
        index = (index + step + count) % count
        return .refresh
    }
    private mutating func commit(_ count: Int) -> Effect {
        let i = index
        _ = close()
        return i < count ? .paste(i) : .close
    }
    private mutating func close() -> Effect { self = RingMachine(); return .close }
}

/// Items picked for a combined paste, in the order they were picked.
public struct Marks: Equatable {
    public private(set) var order: [UUID] = []
    public init() {}
    public mutating func add(_ id: UUID) { if !order.contains(id) { order.append(id) } }
    public mutating func remove(_ id: UUID) { order.removeAll { $0 == id } }
    public mutating func toggle(_ id: UUID) { order.contains(id) ? remove(id) : add(id) }
    public func position(_ id: UUID) -> Int? { order.firstIndex(of: id).map { $0 + 1 } }
}

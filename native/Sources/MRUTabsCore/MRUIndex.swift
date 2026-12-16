public enum MRUIndex {
    /// Positive modulo: maps any signed press count into [0, count - 1].
    public static func resolve(presses: Int, count: Int) -> Int? {
        guard count > 0 else { return nil }
        return ((presses % count) + count) % count
    }
}

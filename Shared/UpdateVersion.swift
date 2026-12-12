struct UpdateVersion: Comparable {
    private let components: [UInt]

    init?(_ string: String) {
        let parts = string.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        var values = [UInt]()
        for part in parts {
            guard let value = UInt(part), String(value) == part else { return nil }
            values.append(value)
        }
        components = values
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.components.lexicographicallyPrecedes(rhs.components)
    }

    static func isNewer(_ version: String, than current: String) -> Bool {
        guard let next = Self(version), let installed = Self(current) else { return false }
        return next > installed
    }
}

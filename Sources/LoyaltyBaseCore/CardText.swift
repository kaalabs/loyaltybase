public func fittedMemberName(_ name: String, width: (String) -> Double, limit: Double) -> String {
    if width(name) <= limit { return name }
    let ellipsis = "…"
    var count = name.count
    while count > 0 {
        var prefix = name.prefix(count)
        while let last = prefix.last, last.isWhitespace {
            prefix = prefix.dropLast()
        }
        let candidate = String(prefix) + ellipsis
        if width(candidate) <= limit { return candidate }
        count = prefix.count - 1
    }
    return ellipsis
}

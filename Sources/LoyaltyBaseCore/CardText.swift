public func fittedMemberName(_ name: String, width: (String) -> Double, limit: Double) -> String {
    if width(name) <= limit { return name }
    let ellipsis = "…"
    var count = name.count
    while count > 0 {
        let candidate = String(name.prefix(count)) + ellipsis
        if width(candidate) <= limit { return candidate }
        count -= 1
    }
    return ellipsis
}

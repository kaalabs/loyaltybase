public func points(fromMillimetres mm: Double) -> Double {
    mm * 72 / 25.4
}

public func millimetres(fromPoints points: Double) -> Double {
    points * 25.4 / 72
}

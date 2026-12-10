import CoreGraphics
import CoreImage
import Foundation

public struct QRCodeMatrix: Equatable, Sendable {
    public var size: Int
    /// Row-major top-down dark module flags (`row = 0` is the top row, `col = 0` is the left column).
    public var modules: [Bool]

    public init(size: Int, modules: [Bool]) {
        self.size = size
        self.modules = modules
    }

    public func isDark(row: Int, column: Int) -> Bool {
        guard row >= 0, row < size, column >= 0, column < size else { return false }
        return modules[row * size + column]
    }
}

public struct QRCodePlacement: Equatable, Sendable {
    public var moduleWidthMillimetres: Double
    public var quietZoneMillimetres: Double
    public var symbolSideMillimetres: Double

    public init(
        moduleWidthMillimetres: Double,
        quietZoneMillimetres: Double,
        symbolSideMillimetres: Double
    ) {
        self.moduleWidthMillimetres = moduleWidthMillimetres
        self.quietZoneMillimetres = quietZoneMillimetres
        self.symbolSideMillimetres = symbolSideMillimetres
    }
}

public let qrCodeQuietModules = 4
public let qrCodeMaxModuleWidthMillimetres = 1.2

private let qrEncoderCIContext = CIContext(options: [.cacheIntermediates: false])

public func qrCodeMatrix(_ payload: String, correctionLevel: String = "M") -> QRCodeMatrix? {
    guard !payload.isEmpty,
          let data = payload.data(using: .utf8),
          let filter = CIFilter(name: "CIQRCodeGenerator") else {
        return nil
    }
    filter.setValue(data, forKey: "inputMessage")
    filter.setValue(correctionLevel, forKey: "inputCorrectionLevel")
    guard let output = filter.outputImage else { return nil }
    let width = Int(output.extent.width.rounded())
    let height = Int(output.extent.height.rounded())
    guard width > 0, width == height else { return nil }

    var bitmap = [UInt8](repeating: 255, count: width * height)
    qrEncoderCIContext.render(
        output,
        toBitmap: &bitmap,
        rowBytes: width,
        bounds: output.extent,
        format: .L8,
        colorSpace: CGColorSpaceCreateDeviceGray()
    )

    // `CIContext.render(_:toBitmap:...)` outputs rows top-down (`row 0` = visual top).
    // Trim any built-in all-white quiet border (CIQRCodeGenerator emits a 1-module white border)
    // so `size` is the exact ISO/IEC 18004 symbol module count.
    var minRow = height
    var maxRow = -1
    var minCol = width
    var maxCol = -1
    for row in 0..<height {
        let srcOffset = row * width
        for col in 0..<width where bitmap[srcOffset + col] < 128 {
            if row < minRow { minRow = row }
            if row > maxRow { maxRow = row }
            if col < minCol { minCol = col }
            if col > maxCol { maxCol = col }
        }
    }
    guard maxRow >= minRow, maxCol >= minCol else { return nil }
    let trimmedHeight = maxRow - minRow + 1
    let trimmedWidth = maxCol - minCol + 1
    guard trimmedWidth == trimmedHeight, trimmedWidth > 0 else { return nil }

    var modules = [Bool](repeating: false, count: trimmedWidth * trimmedHeight)
    for row in 0..<trimmedHeight {
        let srcOffset = (minRow + row) * width
        let dstOffset = row * trimmedWidth
        for col in 0..<trimmedWidth {
            modules[dstOffset + col] = bitmap[srcOffset + minCol + col] < 128
        }
    }
    return QRCodeMatrix(size: trimmedWidth, modules: modules)
}

public func qrCodePlacement(
    symbolModuleCount: Int,
    availableSideMillimetres: Double
) -> QRCodePlacement? {
    guard symbolModuleCount > 0, availableSideMillimetres.isFinite, availableSideMillimetres > 0 else {
        return nil
    }
    let totalModules = symbolModuleCount + 2 * qrCodeQuietModules
    let rawModuleMM = availableSideMillimetres / Double(totalModules)
    let cappedModuleMM = min(rawModuleMM, qrCodeMaxModuleWidthMillimetres)

    let moduleMM: Double
    if cappedModuleMM >= minimumPrintableModuleWidthMillimetres {
        let snapped300 = floor(cappedModuleMM / dot300Millimetres) * dot300Millimetres
        if snapped300 >= minimumPrintableModuleWidthMillimetres {
            moduleMM = snapped300
        } else {
            let snapped600 = floor(cappedModuleMM / dot600Millimetres) * dot600Millimetres
            moduleMM = snapped600 >= minimumPrintableModuleWidthMillimetres ? snapped600 : cappedModuleMM
        }
    } else {
        moduleMM = cappedModuleMM
    }

    return QRCodePlacement(
        moduleWidthMillimetres: moduleMM,
        quietZoneMillimetres: Double(qrCodeQuietModules) * moduleMM,
        symbolSideMillimetres: Double(symbolModuleCount) * moduleMM
    )
}

public struct BarcodePlacement: Equatable, Sendable {
    public var moduleWidthMillimetres: Double
    public var leftQuietMillimetres: Double
    public var barsWidthMillimetres: Double
    public var rightQuietMillimetres: Double

    public init(
        moduleWidthMillimetres: Double,
        leftQuietMillimetres: Double,
        barsWidthMillimetres: Double,
        rightQuietMillimetres: Double
    ) {
        self.moduleWidthMillimetres = moduleWidthMillimetres
        self.leftQuietMillimetres = leftQuietMillimetres
        self.barsWidthMillimetres = barsWidthMillimetres
        self.rightQuietMillimetres = rightQuietMillimetres
    }
}

public let minimumPrintableModuleWidthMillimetres = 0.25
public let ean13MaxModuleWidthMillimetres = 0.66
public let code128MaxModuleWidthMillimetres = 0.60
public let defaultBarWidthReductionMillimetres = 0.02

private let dot300Millimetres = 25.4 / 300.0
private let dot600Millimetres = 25.4 / 600.0

public func barcodePlacement(
    kind: BarcodeKind,
    symbolModuleCount: Int,
    cardWidthMillimetres: Double
) -> BarcodePlacement? {
    guard symbolModuleCount > 0, cardWidthMillimetres.isFinite, cardWidthMillimetres > 0 else {
        return nil
    }
    let leftQuietModules: Int
    let rightQuietModules: Int
    let maxModuleMM: Double
    switch kind {
    case .ean13:
        leftQuietModules = 11
        rightQuietModules = 7
        maxModuleMM = ean13MaxModuleWidthMillimetres
    case .code128:
        leftQuietModules = 10
        rightQuietModules = 10
        maxModuleMM = code128MaxModuleWidthMillimetres
    case .qrCode:
        return nil
    }

    let totalModules = symbolModuleCount + leftQuietModules + rightQuietModules
    let rawModuleMM = cardWidthMillimetres / Double(totalModules)
    let cappedModuleMM = min(rawModuleMM, maxModuleMM)

    let moduleMM: Double
    if cappedModuleMM >= minimumPrintableModuleWidthMillimetres {
        // Snap down to an integer multiple of 1/300 in (exact dot multiple at 300/600/1200/2400 DPI)
        // when doing so stays above the 0.25 mm scanner floor; otherwise try 1/600 in.
        let snapped300 = floor(cappedModuleMM / dot300Millimetres) * dot300Millimetres
        if snapped300 >= minimumPrintableModuleWidthMillimetres {
            moduleMM = snapped300
        } else {
            let snapped600 = floor(cappedModuleMM / dot600Millimetres) * dot600Millimetres
            moduleMM = snapped600 >= minimumPrintableModuleWidthMillimetres ? snapped600 : cappedModuleMM
        }
    } else {
        moduleMM = cappedModuleMM
    }

    let footprintMM = Double(totalModules) * moduleMM
    let extraMarginMM = max(0, (cardWidthMillimetres - footprintMM) / 2)
    let leftQuietMM = extraMarginMM + Double(leftQuietModules) * moduleMM
    let rightQuietMM = extraMarginMM + Double(rightQuietModules) * moduleMM
    let barsWidthMM = Double(symbolModuleCount) * moduleMM

    return BarcodePlacement(
        moduleWidthMillimetres: moduleMM,
        leftQuietMillimetres: leftQuietMM,
        barsWidthMillimetres: barsWidthMM,
        rightQuietMillimetres: rightQuietMM
    )
}

public func ean13Modules(_ payload: String) -> [Bool]? {
    guard payload.count == 13 else { return nil }
    var digits: [Int] = []
    digits.reserveCapacity(13)
    for scalar in payload.unicodeScalars {
        guard (48...57).contains(scalar.value) else { return nil }
        digits.append(Int(scalar.value - 48))
    }

    // L-codes for digits 0...9 (7 modules each, MSB to LSB)
    let lCodes: [UInt8] = [
        0b0001101, 0b0011001, 0b0010011, 0b0111101, 0b0100011,
        0b0110001, 0b0101111, 0b0111011, 0b0110111, 0b0001011,
    ]
    // Bitmask of G-parity positions for first digit 0...9 across left digits 1...6 (MSB = digit 1)
    let parityPatterns: [UInt8] = [
        0b000000, // 0: LLLLLL
        0b001011, // 1: LLGLGG
        0b001101, // 2: LLGGLG
        0b001110, // 3: LLGGGL
        0b010011, // 4: LGLLGG
        0b011001, // 5: LGGLLG
        0b011100, // 6: LGGGLL
        0b010101, // 7: LGLGLG
        0b010110, // 8: LGLGGL
        0b011010, // 9: LGGLGL
    ]

    var modules: [Bool] = []
    modules.reserveCapacity(95)

    // Start guard: 101
    modules.append(contentsOf: [true, false, true])

    let parity = parityPatterns[digits[0]]
    for position in 0..<6 {
        let digit = digits[position + 1]
        let useG = ((parity >> (5 - position)) & 1) == 1
        let lCode = lCodes[digit]
        if useG {
            for bit in 0..<7 {
                modules.append(((lCode >> bit) & 1) == 0)
            }
        } else {
            for bit in stride(from: 6, through: 0, by: -1) {
                modules.append(((lCode >> bit) & 1) == 1)
            }
        }
    }

    // Center guard: 01010
    modules.append(contentsOf: [false, true, false, true, false])

    // Right digits 7...12 use R-code (bitwise invert of L-code)
    for index in 7..<13 {
        let lCode = lCodes[digits[index]]
        for bit in stride(from: 6, through: 0, by: -1) {
            modules.append(((lCode >> bit) & 1) == 0)
        }
    }

    // End guard: 101
    modules.append(contentsOf: [true, false, true])
    return modules
}

/// Optimal ISO/IEC 15417 Code 128 encoder (Subset B + Subset C) for printable ASCII payloads.
public func code128Modules(_ payload: String) -> [Bool]? {
    guard let symbols = code128SymbolValues(payload) else { return nil }
    var modules: [Bool] = []
    modules.reserveCapacity((symbols.count - 1) * 11 + 13)
    for value in symbols {
        guard code128Patterns.indices.contains(value) else { return nil }
        let pattern = code128Patterns[value]
        var isBar = true
        for width in pattern {
            for _ in 0..<width {
                modules.append(isBar)
            }
            isBar.toggle()
        }
    }
    return modules
}

func code128SymbolValues(_ payload: String) -> [Int]? {
    guard !payload.isEmpty else { return nil }
    var bytes: [UInt8] = []
    bytes.reserveCapacity(payload.unicodeScalars.count)
    for scalar in payload.unicodeScalars {
        guard (32...126).contains(scalar.value) else { return nil }
        bytes.append(UInt8(scalar.value))
    }

    let n = bytes.count
    let inf = Int.max / 4
    let startB = 104
    let startC = 105
    let latchC = 99
    let latchB = 100
    let stopCode = 106

    // Dynamic programming for minimum symbol count across Code B (state 0) and Code C (state 1).
    var costB = [Int](repeating: inf, count: n + 1)
    var costC = [Int](repeating: inf, count: n + 1)
    var seqB = [[Int]](repeating: [], count: n + 1)
    var seqC = [[Int]](repeating: [], count: n + 1)

    costB[0] = 1
    seqB[0] = [startB]
    costC[0] = 1
    seqC[0] = [startC]

    for i in 0...n {
        // Relax mode switches at position i
        if costB[i] + 1 < costC[i] {
            costC[i] = costB[i] + 1
            seqC[i] = seqB[i] + [latchC]
        }
        if costC[i] + 1 < costB[i] {
            costB[i] = costC[i] + 1
            seqB[i] = seqC[i] + [latchB]
        }

        // Advance in Code B (1 printable ASCII character)
        if i < n, costB[i] + 1 < costB[i + 1] {
            costB[i + 1] = costB[i] + 1
            seqB[i + 1] = seqB[i] + [Int(bytes[i] - 32)]
        }

        // Advance in Code C (2 ASCII digits)
        if i + 2 <= n,
           bytes[i] >= 48 && bytes[i] <= 57,
           bytes[i + 1] >= 48 && bytes[i + 1] <= 57,
           costC[i] + 1 < costC[i + 2] {
            let pairValue = Int(bytes[i] - 48) * 10 + Int(bytes[i + 1] - 48)
            costC[i + 2] = costC[i] + 1
            seqC[i + 2] = seqC[i] + [pairValue]
        }
    }

    var symbols = costC[n] < costB[n] ? seqC[n] : seqB[n]
    guard !symbols.isEmpty else { return nil }

    var checksum = symbols[0]
    for index in 1..<symbols.count {
        checksum += index * symbols[index]
    }
    symbols.append(checksum % 103)
    symbols.append(stopCode)
    return symbols
}

// ISO/IEC 15417 Code 128 bar/space width patterns for symbol values 0...106.
let code128Patterns: [[Int]] = [
    [2, 1, 2, 2, 2, 2], // 0
    [2, 2, 2, 1, 2, 2], // 1
    [2, 2, 2, 2, 2, 1], // 2
    [1, 2, 1, 2, 2, 3], // 3
    [1, 2, 1, 3, 2, 2], // 4
    [1, 3, 1, 2, 2, 2], // 5
    [1, 2, 2, 2, 1, 3], // 6
    [1, 2, 2, 3, 1, 2], // 7
    [1, 3, 2, 2, 1, 2], // 8
    [2, 2, 1, 2, 1, 3], // 9
    [2, 2, 1, 3, 1, 2], // 10
    [2, 3, 1, 2, 1, 2], // 11
    [1, 1, 2, 2, 3, 2], // 12
    [1, 2, 2, 1, 3, 2], // 13
    [1, 2, 2, 2, 3, 1], // 14
    [1, 1, 3, 2, 2, 2], // 15
    [1, 2, 3, 1, 2, 2], // 16
    [1, 2, 3, 2, 2, 1], // 17
    [2, 2, 3, 2, 1, 1], // 18
    [2, 2, 1, 1, 3, 2], // 19
    [2, 2, 1, 2, 3, 1], // 20
    [2, 1, 3, 2, 1, 2], // 21
    [2, 2, 3, 1, 1, 2], // 22
    [3, 1, 2, 1, 3, 1], // 23
    [3, 1, 1, 2, 2, 2], // 24
    [3, 2, 1, 1, 2, 2], // 25
    [3, 2, 1, 2, 2, 1], // 26
    [3, 1, 2, 2, 1, 2], // 27
    [3, 2, 2, 1, 1, 2], // 28
    [3, 2, 2, 2, 1, 1], // 29
    [2, 1, 2, 1, 2, 3], // 30
    [2, 1, 2, 3, 2, 1], // 31
    [2, 3, 2, 1, 2, 1], // 32
    [1, 1, 1, 3, 2, 3], // 33
    [1, 3, 1, 1, 2, 3], // 34
    [1, 3, 1, 3, 2, 1], // 35
    [1, 1, 2, 3, 1, 3], // 36
    [1, 3, 2, 1, 1, 3], // 37
    [1, 3, 2, 3, 1, 1], // 38
    [2, 1, 1, 3, 1, 3], // 39
    [2, 3, 1, 1, 1, 3], // 40
    [2, 3, 1, 3, 1, 1], // 41
    [1, 1, 2, 1, 3, 3], // 42
    [1, 1, 2, 3, 3, 1], // 43
    [1, 3, 2, 1, 3, 1], // 44
    [1, 1, 3, 1, 2, 3], // 45
    [1, 1, 3, 3, 2, 1], // 46
    [1, 3, 3, 1, 2, 1], // 47
    [3, 1, 3, 1, 2, 1], // 48
    [2, 1, 1, 3, 3, 1], // 49
    [2, 3, 1, 1, 3, 1], // 50
    [2, 1, 3, 1, 1, 3], // 51
    [2, 1, 3, 3, 1, 1], // 52
    [2, 1, 3, 1, 3, 1], // 53
    [3, 1, 1, 1, 2, 3], // 54
    [3, 1, 1, 3, 2, 1], // 55
    [3, 3, 1, 1, 2, 1], // 56
    [3, 1, 2, 1, 1, 3], // 57
    [3, 1, 2, 3, 1, 1], // 58
    [3, 3, 2, 1, 1, 1], // 59
    [3, 1, 4, 1, 1, 1], // 60
    [2, 2, 1, 4, 1, 1], // 61
    [4, 3, 1, 1, 1, 1], // 62
    [1, 1, 1, 2, 2, 4], // 63
    [1, 1, 1, 4, 2, 2], // 64
    [1, 2, 1, 1, 2, 4], // 65
    [1, 2, 1, 4, 2, 1], // 66
    [1, 4, 1, 1, 2, 2], // 67
    [1, 4, 1, 2, 2, 1], // 68
    [1, 1, 2, 2, 1, 4], // 69
    [1, 1, 2, 4, 1, 2], // 70
    [1, 2, 2, 1, 1, 4], // 71
    [1, 2, 2, 4, 1, 1], // 72
    [1, 4, 2, 1, 1, 2], // 73
    [1, 4, 2, 2, 1, 1], // 74
    [2, 4, 1, 2, 1, 1], // 75
    [2, 2, 1, 1, 1, 4], // 76
    [4, 1, 3, 1, 1, 1], // 77
    [2, 4, 1, 1, 1, 2], // 78
    [1, 3, 4, 1, 1, 1], // 79
    [1, 1, 1, 2, 4, 2], // 80
    [1, 2, 1, 1, 4, 2], // 81
    [1, 2, 1, 2, 4, 1], // 82
    [1, 1, 4, 2, 1, 2], // 83
    [1, 2, 4, 1, 1, 2], // 84
    [1, 2, 4, 2, 1, 1], // 85
    [4, 1, 1, 2, 1, 2], // 86
    [4, 2, 1, 1, 1, 2], // 87
    [4, 2, 1, 2, 1, 1], // 88
    [2, 1, 2, 1, 4, 1], // 89
    [2, 1, 4, 1, 2, 1], // 90
    [4, 1, 2, 1, 2, 1], // 91
    [1, 1, 1, 1, 4, 3], // 92
    [1, 1, 1, 3, 4, 1], // 93
    [1, 3, 1, 1, 4, 1], // 94
    [1, 1, 4, 1, 1, 3], // 95
    [1, 1, 4, 3, 1, 1], // 96
    [4, 1, 1, 1, 1, 3], // 97
    [4, 1, 1, 3, 1, 1], // 98
    [1, 1, 3, 1, 4, 1], // 99
    [1, 1, 4, 1, 3, 1], // 100
    [3, 1, 1, 1, 4, 1], // 101
    [4, 1, 1, 1, 3, 1], // 102
    [2, 1, 1, 4, 1, 2], // 103 Start A
    [2, 1, 1, 2, 1, 4], // 104 Start B
    [2, 1, 1, 2, 3, 2], // 105 Start C
    [2, 3, 3, 1, 1, 1, 2] // 106 Stop
]

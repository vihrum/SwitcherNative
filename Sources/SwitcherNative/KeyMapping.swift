import Foundation

public struct KeyMapping {

    // MARK: - EN → UA (Apple Ukrainian PC layout)
    public static let enToUaMap: [Character: Character] = [
        // Lowercase
        "q": "й", "w": "ц", "e": "у", "r": "к", "t": "е", "y": "н", "u": "г",
        "i": "ш", "o": "щ", "p": "з", "[": "х", "]": "ї", "a": "ф", "s": "і",
        "d": "в", "f": "а", "g": "п", "h": "р", "j": "о", "k": "л", "l": "д",
        ";": "ж", "'": "є", "z": "я", "x": "ч", "c": "с", "v": "м", "b": "и",
        "n": "т", "m": "ь", ",": "б", ".": "ю", "/": ".", "`": "'", "\\": "ґ",
        // Uppercase
        "Q": "Й", "W": "Ц", "E": "У", "R": "К", "T": "Е", "Y": "Н", "U": "Г",
        "I": "Ш", "O": "Щ", "P": "З", "{": "Х", "}": "Ї", "A": "Ф", "S": "І",
        "D": "В", "F": "А", "G": "П", "H": "Р", "J": "О", "K": "Л", "L": "Д",
        ":": "Ж", "\"": "Є", "Z": "Я", "X": "Ч", "C": "С", "V": "М", "B": "И",
        "N": "Т", "M": "Ь", "<": "Б", ">": "Ю", "?": ",", "~": "Ґ", "|": "Ґ",
        // Number row shifted symbols (Ukrainian-PC layout)
        "@": "\"", "#": "№", "$": ";", "^": ":", "&": "?",
        // Mac Option-key symbols when typed in US layout instead of Ukrainian
        "ß": "ы", "Í": "Ы",
        "æ": "э", "Æ": "Э"
    ]

    // MARK: - UA → EN (inverted + Russian Option-key symbols)
    public static let uaToEnMap: [Character: Character] = {
        var map = [Character: Character]()
        // Invert main table
        for (en, ua) in enToUaMap {
            map[ua] = en
        }
        // Explicitly set deterministic reverse mappings for multi-mapped characters
        map["ґ"] = "\\"
        map["Ґ"] = "|"
        map["'"] = "`"
        map["’"] = "`"
        map["ʼ"] = "`"
        map["№"] = "#"
        map["\""] = "@"   // Shift+2 on Ukrainian-PC layout corresponds to Shift+2 (@) on US layout
        map["Є"] = "\""  // Shift+' on Ukrainian-PC layout corresponds to Shift+' (") on US layout
        map["є"] = "'"   // ' on Ukrainian-PC layout corresponds to ' on US layout
        map["ж"] = ";"   // ; on Ukrainian-PC layout
        map["Ж"] = ":"   // Shift+; on Ukrainian-PC layout
        map[";"] = "$"   // Shift+4 on Ukrainian-PC layout
        map[":"] = "^"   // Shift+6 on Ukrainian-PC layout
        map["?"] = "&"   // Shift+7 on Ukrainian-PC layout
        map["."] = "/"   // / key on Ukrainian-PC layout
        map[","] = "?"   // Shift+/ on Ukrainian-PC layout
        map["б"] = ","   // , key on Ukrainian-PC layout
        map["Б"] = "<"   // Shift+, on Ukrainian-PC layout
        map["ю"] = "."   // . key on Ukrainian-PC layout
        map["Ю"] = ">"   // Shift+. on Ukrainian-PC layout
        map["₴"] = "|"   // Shift+\ on Ukrainian-PC layout
        // Russian letters accessible via Option in Apple Ukrainian layout
        map["ы"] = "s";  map["Ы"] = "S"
        map["э"] = "'";  map["Э"] = "\""
        map["ъ"] = "]";  map["Ъ"] = "}"
        map["ё"] = "`";  map["Ё"] = "~"
        return map
    }()

    // MARK: - Direct 1:1 letter-punctuation key mapping for physical Mac keyboard keys
    // These keys produce punctuation in US layout but full alphabetic letters in Ukrainian-PC layout.
    public static let letterPunctuationEnToUa: [Character: Character] = [
        ".": "ю", ">": "Ю",
        ",": "б", "<": "Б",
        ";": "ж", ":": "Ж",
        "'": "є", "\"": "Є",
        "[": "х", "{": "Х",
        "]": "ї", "}": "Ї",
        "\\": "ґ", "|": "Ґ",
        "/": "."   // US slash key produces period in Ukrainian-PC layout
    ]

    public static let letterPunctuationUaToEn: [Character: Character] = [
        "ю": ".", "Ю": ">",
        "б": ",", "Б": "<",
        "ж": ";", "Ж": ":",
        "є": "'", "Є": "\"",
        "х": "[", "Х": "{",
        "ї": "]", "Ї": "}",
        "ґ": "\\", "Ґ": "|",
        "’": "`", "ʼ": "`"
    ]

    // MARK: - Conversion

    public static func enToUa(_ text: String) -> String {
        if text == "@" { return "\"" }
        if text == "#" { return "№" }
        if text == "\"" { return "Є" }
        if text.count >= 2 && text.hasPrefix("\"") && text.hasSuffix("\"") {
            let inner = String(text.dropFirst().dropLast())
            return "\"" + enToUa(inner) + "\""
        }
        return String(text.map { enToUaMap[$0] ?? $0 })
    }

    public static func uaToEn(_ text: String) -> String {
        if text == "№" { return "#" }
        if text == "\"" { return "@" }
        if text.count >= 2 && text.hasPrefix("\"") && text.hasSuffix("\"") {
            let inner = String(text.dropFirst().dropLast())
            return "\"" + uaToEn(inner) + "\""
        }
        return String(text.map { uaToEnMap[$0] ?? $0 })
    }

    // MARK: - Script detection

    /// Returns true if ALL letters in text are Latin (ASCII letters, known EN→UA keys, or US Option keys like ß, æ, Í, Æ)
    public static func isLatin(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        return text.allSatisfy { ch in
            if ch.isLetter {
                return ch.isASCII || ch == "ß" || ch == "Í" || ch == "æ" || ch == "Æ"
            }
            return true
        }
    }

    /// Returns true if text contains at least one Cyrillic character
    public static func isCyrillic(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            (0x0400...0x04FF).contains(scalar.value) || scalar.value == 0x2116 // 0x2116 is '№'
        }
    }
}

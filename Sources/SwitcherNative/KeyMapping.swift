import Foundation
import Carbon

public struct KeyMapping {

    // Dynamic layout mapping (generated via UCKeyTranslate from active system sources)
    private static var dynamicEnToUa: [Character: Character] = [:]
    private static var dynamicUaToEn: [Character: Character] = [:]
    private static var dynamicLetterPunctEnToUa: [Character: Character] = [:]
    private static var dynamicLetterPunctUaToEn: [Character: Character] = [:]
    private static var dynamicLock = os_unfair_lock_s()

    public static func updateDynamicMapping(enSource: TISInputSource, uaSource: TISInputSource) {
        func getChar(source: TISInputSource, keyCode: UInt16, shift: Bool, option: Bool) -> Character? {
            guard let layoutDataRef = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
            let layoutData = unsafeBitCast(layoutDataRef, to: CFData.self)
            guard let layoutPtr = unsafeBitCast(CFDataGetBytePtr(layoutData), to: UnsafePointer<UCKeyboardLayout>?.self) else { return nil }

            var deadKeyState: UInt32 = 0
            var actualLength: Int = 0
            var chars = [UniChar](repeating: 0, count: 4)

            var modifierKeyState: UInt32 = 0
            if shift { modifierKeyState |= UInt32((shiftKey >> 8) & 0xFF) }
            if option { modifierKeyState |= UInt32((optionKey >> 8) & 0xFF) }

            let err = UCKeyTranslate(
                layoutPtr,
                keyCode,
                UInt16(kUCKeyActionDown),
                modifierKeyState,
                UInt32(LMGetKbdType()),
                UInt32(kUCKeyTranslateNoDeadKeysBit),
                &deadKeyState,
                chars.count,
                &actualLength,
                &chars
            )
            if err == noErr && actualLength == 1, let scalar = UnicodeScalar(chars[0]) {
                return Character(scalar)
            }
            return nil
        }

        var newEnToUa = [Character: Character]()
        var newUaToEn = [Character: Character]()
        var newLetterPunctEnToUa = [Character: Character]()
        var newLetterPunctUaToEn = [Character: Character]()

        for code: UInt16 in 0...127 {
            // Normal (unshifted)
            if let cEn = getChar(source: enSource, keyCode: code, shift: false, option: false),
               let cUa = getChar(source: uaSource, keyCode: code, shift: false, option: false) {
                if cEn != cUa {
                    newEnToUa[cEn] = cUa
                    newUaToEn[cUa] = cEn
                    if cUa.isLetter && !cEn.isLetter {
                        newLetterPunctEnToUa[cEn] = cUa
                        newLetterPunctUaToEn[cUa] = cEn
                    }
                }
            }
            // Shifted
            if let sEn = getChar(source: enSource, keyCode: code, shift: true, option: false),
               let sUa = getChar(source: uaSource, keyCode: code, shift: true, option: false) {
                if sEn != sUa {
                    newEnToUa[sEn] = sUa
                    newUaToEn[sUa] = sEn
                    if sUa.isLetter && !sEn.isLetter {
                        newLetterPunctEnToUa[sEn] = sUa
                        newLetterPunctUaToEn[sUa] = sEn
                    }
                }
            }
            // Option modifier (e.g. Russian letters in Apple Ukrainian layout)
            if let oEn = getChar(source: enSource, keyCode: code, shift: false, option: true),
               let oUa = getChar(source: uaSource, keyCode: code, shift: false, option: true) {
                if oEn != oUa {
                    if newEnToUa[oEn] == nil { newEnToUa[oEn] = oUa }
                    if newUaToEn[oUa] == nil { newUaToEn[oUa] = oEn }
                }
            }
            // Shift + Option
            if let soEn = getChar(source: enSource, keyCode: code, shift: true, option: true),
               let soUa = getChar(source: uaSource, keyCode: code, shift: true, option: true) {
                if soEn != soUa {
                    if newEnToUa[soEn] == nil { newEnToUa[soEn] = soUa }
                    if newUaToEn[soUa] == nil { newUaToEn[soUa] = soEn }
                }
            }
        }

        os_unfair_lock_lock(&dynamicLock)
        dynamicEnToUa = newEnToUa
        dynamicUaToEn = newUaToEn
        dynamicLetterPunctEnToUa = newLetterPunctEnToUa
        dynamicLetterPunctUaToEn = newLetterPunctUaToEn
        os_unfair_lock_unlock(&dynamicLock)
        print("[KeyMapping] Dynamically updated mappings via UCKeyTranslate (\(newEnToUa.count) characters)")
    }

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

    public static func mapLetterPunctuationEnToUa(_ char: Character) -> Character? {
        os_unfair_lock_lock(&dynamicLock)
        let dynamic = dynamicLetterPunctEnToUa[char]
        os_unfair_lock_unlock(&dynamicLock)
        return dynamic ?? letterPunctuationEnToUa[char]
    }

    public static func mapLetterPunctuationUaToEn(_ char: Character) -> Character? {
        os_unfair_lock_lock(&dynamicLock)
        let dynamic = dynamicLetterPunctUaToEn[char]
        os_unfair_lock_unlock(&dynamicLock)
        return dynamic ?? letterPunctuationUaToEn[char]
    }

    public static func mapCharEnToUa(_ char: Character) -> Character {
        os_unfair_lock_lock(&dynamicLock)
        let dynamic = dynamicEnToUa[char]
        os_unfair_lock_unlock(&dynamicLock)
        return dynamic ?? enToUaMap[char] ?? char
    }

    public static func mapCharUaToEn(_ char: Character) -> Character {
        os_unfair_lock_lock(&dynamicLock)
        let dynamic = dynamicUaToEn[char]
        os_unfair_lock_unlock(&dynamicLock)
        return dynamic ?? uaToEnMap[char] ?? char
    }

    // MARK: - Conversion

    public static func enToUa(_ text: String) -> String {
        if text == "@" { return "\"" }
        if text == "#" { return "№" }
        if text == "\"" { return "Є" }
        if text.count >= 2 && text.hasPrefix("\"") && text.hasSuffix("\"") {
            let inner = String(text.dropFirst().dropLast())
            return "\"" + enToUa(inner) + "\""
        }
        return String(text.map { mapCharEnToUa($0) })
    }

    public static func uaToEn(_ text: String) -> String {
        if text == "№" { return "#" }
        if text == "\"" { return "@" }
        if text.count >= 2 && text.hasPrefix("\"") && text.hasSuffix("\"") {
            let inner = String(text.dropFirst().dropLast())
            return "\"" + uaToEn(inner) + "\""
        }
        return String(text.map { mapCharUaToEn($0) })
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

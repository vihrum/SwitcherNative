import Foundation
import AppKit

public enum SupportedLanguage: String, CaseIterable {
    case english   = "en"
    case ukrainian = "uk"

    public var localeIdentifier: String {
        switch self {
        case .english:   return "en_US"
        case .ukrainian: return "uk_UA"
        }
    }

    public var displayName: String {
        switch self {
        case .english:   return "English"
        case .ukrainian: return "Українська"
        }
    }
}

public struct SwitchDecision {
    public let targetLanguage: SupportedLanguage
    public let convertedText:  String
}

public final class ThreeWayEngine {
    public static let shared = ThreeWayEngine()

    private let spellChecker = NSSpellChecker.shared
    private let lock = NSLock()

    // Resolved locale identifiers supported by the system
    private var resolvedUkLocale: String = "uk"
    private var resolvedEnLocale: String = "en"
    private var resolvedRuLocale: String = "ru"

    // In-memory cache to avoid repeated spell-check calls
    private var cache = [String: Bool]()
    private let cacheMaxSize = 1000

    private init() {
        resolveAvailableLanguages()

        // Pre-warm spell checker on a background thread
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            _ = self.isValidWord("test", locale: self.resolvedEnLocale)
            _ = self.isValidWord("передумова", locale: self.resolvedUkLocale)
            _ = self.isValidWord("привет", locale: self.resolvedRuLocale)
        }
    }

    private func resolveAvailableLanguages() {
        let available = spellChecker.availableLanguages
        print("[ThreeWayEngine] Available spellcheck languages: \(available)")

        if let match = available.first(where: { $0 == "uk" || $0.hasPrefix("uk_") || $0.hasPrefix("uk-") }) {
            resolvedUkLocale = match
        }
        if let match = available.first(where: { $0 == "en" || $0 == "en_US" || $0.hasPrefix("en_") }) {
            resolvedEnLocale = match
        }
        if let match = available.first(where: { $0 == "ru" || $0.hasPrefix("ru_") || $0.hasPrefix("ru-") }) {
            resolvedRuLocale = match
        }
        print("[ThreeWayEngine] Active locales: EN=\(resolvedEnLocale), UK=\(resolvedUkLocale), RU=\(resolvedRuLocale)")
    }

    public static let commonEnglish2LetterWords: Set<String> = [
        "to", "in", "it", "is", "on", "of", "at", "by", "as", "or", "an", "if",
        "be", "we", "he", "me", "my", "do", "go", "so", "no", "up", "us", "am",
        "ok", "hi", "ha", "ah", "oh", "eh", "uh", "ex", "ad", "id", "ai",
        "ui", "pi", "pm", "re", "mr", "ms", "dr", "tv", "pc", "pr", "hr", "qa",
        "io", "os", "ip", "eu", "uk", "em", "ox", "ax", "pa", "ma", "cv", "vr",
        "dj", "yo", "ya", "la", "ti", "fa", "mi", "um", "mm", "lo",
        "wo", "jo", "ho"
    ]

    public static let commonUkrainian2LetterWords: Set<String> = [
        "до", "на", "за", "по", "із", "зі", "од", "не", "ні", "ще", "це", "ця",
        "ці", "те", "ті", "ту", "та", "то", "чи", "бо", "де", "ми", "ви", "ти",
        "їх", "їй", "їм", "її", "як", "же", "би", "от", "он", "ох", "ах", "ух",
        "ех", "іх", "ой", "ай", "ей", "гм", "ну", "ба", "ха", "хе", "хі", "хо",
        "см", "кг", "хв", "гр", "ок", "ам", "га", "їж", "пе", "ір", "ім", "що",
        "шу", "сю", "ся", "ва", "во", "су", "юр", "му", "чу", "ян", "лю", "об",
        "уж", "ум", "ас", "ар", "ад", "ел", "ер",
        "ре", "мі", "фа", "ля", "сі", "бі",
        "мы", "вы", "бы", "ты", "да", "но"
    ]

    public static let commonUkrainianWords: Set<String> = [
        // Сполучники (сурядні та підрядні)
        "і", "й", "та", "а", "але", "проте", "зате", "однак", "або", "чи",
        "хоч", "хоча", "бо", "тому", "оскільки", "позаяк", "як", "мов",
        "неначе", "немов", "наче", "ніби", "буцім", "щоб", "аби", "що",
        "якщо", "якби", "коли", "дарма", "хай", "нехай", "то",

        // Прийменники
        "в", "у", "до", "з", "із", "зі", "від", "од", "для", "на", "за",
        "по", "про", "без", "через", "під", "над", "перед", "при", "біля",
        "коло", "серед", "проти", "між", "поміж", "посеред", "скрізь",
        "крізь", "задля", "поза", "понад", "попід", "щодо",

        // Частки
        "не", "ні", "ані", "ще", "вже", "аж", "навіть", "ось", "он", "от",
        "ото", "отож", "лише", "тільки", "ж", "же", "би", "б", "хіба",
        "невже", "так", "авжеж",

        // Короткі займенники та прислівники
        "це", "ця", "ці", "той", "те", "ті", "цей", "хто", "де", "теж",
        "тут", "там", "ми", "ви", "ти", "він", "вона", "воно", "вони",
        "їх", "її", "їм", "їй", "його", "йому", "мене", "тебе", "себе",
        "нам", "вам", "ким", "чим", "куди", "туди", "сюди", "поки", "доки",
        "потім", "знову", "тепер", "зараз", "добре", "гаразд", "привіт",
        "дякую", "будь-ласка", "бувай", "смс", "ок",
        "чому", "чомусь", "навіщо", "звідки", "скільки", "давай", "автоматично", "автоматом",
        "перемикання", "перемикається", "перемикає", "перемикають", "перемикаєш", "перемикач",
        "виправ", "виправити", "виправлення", "мову", "мові", "мова", "мовою",
        "знов", "знову", "всі", "всіх", "всім", "всіма", "усі", "усіх", "усім", "усіма",
        "розкладка", "розкладку", "розкладки", "розкладкою",
        "розберись", "розібратись", "розібратися",
        "причина", "причини", "причинами", "причиною",
        "також", "такоже", "може", "можуть", "буде", "будуть", "треба", "потрібно",
        "мы", "вы", "бы", "ты", "да", "но",
        // Common Ukrainian tech and IT slang words
        "сорс", "сорси", "сорсах", "сорсами", "сорсів", "сорсу",
        "репа", "репи", "репо", "мердж", "мерджу", "пуш", "пушу",
        "коміт", "коміти", "піар", "піари", "таска", "таски", "таску",
        "фіча", "фічі", "фічу", "деплой", "деплою", "стейджинг", "прод", "проду",
        "роут", "роути", "роутер", "роутери", "роутинг", "роутингу", "вайфай"
    ]

    public static let commonEnglishWords: Set<String> = [
        // Greetings and polite phrases
        "hey", "hi", "hello", "bye", "goodbye", "thanks", "thank", "thx", "pls", "please",
        "sorry", "welcome", "cheers", "yeah", "yep", "nope", "sure", "cool",

        // Question words and pronouns
        "who", "what", "when", "where", "why", "how",
        "you", "your", "yours", "yourself",
        "they", "them", "their", "theirs", "themselves",
        "this", "that", "these", "those",
        "some", "someone", "somebody", "something",
        "any", "anyone", "anybody", "anything",
        "every", "everyone", "everybody", "everything",
        "none", "nobody", "nothing",

        // Common auxiliary and modal verbs
        "are", "was", "were", "been", "being",
        "have", "has", "had", "having",
        "does", "did", "doing",
        "can", "could", "will", "would", "shall", "should", "may", "might", "must",

        // High-frequency verbs
        "say", "says", "said", "saying",
        "get", "gets", "got", "getting",
        "make", "makes", "made", "making",
        "go", "goes", "went", "gone", "going",
        "know", "knows", "knew", "known", "knowing",
        "take", "takes", "took", "taken", "taking",
        "see", "sees", "saw", "seen", "seeing",
        "come", "comes", "came", "coming",
        "think", "thinks", "thought", "thinking",
        "look", "looks", "looked", "looking",
        "want", "wants", "wanted", "wanting",
        "give", "gives", "gave", "given", "giving",
        "use", "uses", "used", "using",
        "find", "finds", "found", "finding",
        "tell", "tells", "told", "telling",
        "ask", "asks", "asked", "asking",
        "work", "works", "worked", "working",
        "seem", "seems", "seemed", "seeming",
        "feel", "feels", "felt", "feeling",
        "try", "tries", "tried", "trying",
        "leave", "leaves", "left", "leaving",
        "call", "calls", "called", "calling",
        "need", "needs", "needed", "needing",
        "help", "helps", "helped", "helping",
        "show", "shows", "showed", "shown", "showing",
        "hear", "hears", "heard", "hearing",
        "play", "plays", "played", "playing",
        "run", "runs", "ran", "running",
        "move", "moves", "moved", "moving",
        "live", "lives", "lived", "living",
        "believe", "believes", "believed", "believing",
        "bring", "brings", "brought", "bringing",
        "happen", "happens", "happened", "happening",
        "write", "writes", "wrote", "written", "writing",
        "provide", "provides", "provided", "providing",
        "sit", "sits", "sat", "sitting",
        "stand", "stands", "stood", "standing",
        "lose", "loses", "lost", "losing",
        "pay", "pays", "paid", "paying",
        "meet", "meets", "met", "meeting",
        "include", "includes", "included", "including",
        "continue", "continues", "continued", "continuing",
        "set", "sets", "setting",
        "learn", "learns", "learned", "learning",
        "change", "changes", "changed", "changing",
        "lead", "leads", "led", "leading",
        "understand", "understands", "understood", "understanding",
        "watch", "watches", "watched", "watching",
        "follow", "follows", "followed", "following",
        "stop", "stops", "stopped", "stopping",
        "create", "creates", "created", "creating",
        "speak", "speaks", "spoke", "spoken", "speaking",
        "read", "reads", "reading",
        "spend", "spends", "spent", "spending",
        "grow", "grows", "grew", "grown", "growing",
        "open", "opens", "opened", "opening",
        "walk", "walks", "walked", "walking",
        "win", "wins", "won", "winning",
        "teach", "teaches", "taught", "teaching",
        "offer", "offers", "offered", "offering",
        "remember", "remembers", "remembered", "remembering",
        "consider", "considers", "considered", "considering",
        "appear", "appears", "appeared", "appearing",
        "buy", "buys", "bought", "buying",
        "serve", "serves", "served", "serving",
        "die", "dies", "died", "dying",
        "send", "sends", "sent", "sending",
        "build", "builds", "built", "building",
        "stay", "stays", "stayed", "staying",
        "fall", "falls", "fell", "fallen", "falling",
        "cut", "cuts", "cutting",
        "reach", "reaches", "reached", "reaching",
        "kill", "kills", "killed", "killing",
        "remain", "remains", "remained", "remaining",
        "check", "checks", "checked", "checking",

        // Common prepositions, conjunctions, adverbs
        "with", "from", "into", "during", "including", "until", "against", "among",
        "throughout", "despite", "towards", "upon", "concerning",
        "about", "above", "across", "after", "along", "around", "before", "behind",
        "below", "beneath", "beside", "between", "beyond", "down", "inside", "near",
        "outside", "over", "through", "under", "within", "without",
        "and", "but", "because", "while", "although", "though", "even",
        "also", "very", "often", "always", "never", "sometimes",
        "already", "soon", "still", "just", "now", "then", "there", "here",
        "today", "tomorrow", "yesterday", "tonight", "again", "together",
        "almost", "enough", "really", "quite", "probably", "perhaps",
        "maybe", "well", "back", "away", "much", "more", "most",

        // Common adjectives & nouns
        "good", "better", "best", "bad", "worse", "worst",
        "new", "old", "first", "last", "long", "great", "little", "own", "other",
        "right", "big", "high", "different", "small", "large", "next",
        "early", "young", "important", "few", "public", "same", "able",
        "time", "person", "year", "way", "day", "thing", "man", "world",
        "life", "hand", "part", "child", "eye", "woman", "place", "work",
        "week", "case", "point", "government", "company", "number", "group",
        "problem", "fact", "mail", "email"
    ]

    public static let ukrainianSpecificChars: Set<Character> = [
        "і", "ї", "є", "ґ", "І", "Ї", "Є", "Ґ", "'", "’", "ʼ"
    ]

    private static let commonTechWords: Set<String> = [
        "github", "gitlab", "bitbucket", "google", "youtube", "facebook", "meta",
        "instagram", "telegram", "whatsapp", "viber", "twitter", "tiktok", "linkedin",
        "chatgpt", "openai", "gemini", "claude", "apple", "microsoft", "amazon",
        "netflix", "spotify", "docker", "kubernetes", "linux", "macos", "ubuntu",
        "windows", "android", "ios", "swift", "python", "javascript", "typescript",
        "react", "vue", "angular", "node", "npm", "yarn", "rust", "golang",
        "figma", "slack", "zoom", "notion", "jira", "confluence", "trello",
        "online", "offline", "login", "logout", "signin", "signup", "email",
        "gmail", "mail", "outlook", "icloud", "yahoo", "inbox", "proton", "protonmail",
        "wifi", "bluetooth", "vpn", "proxy", "server", "client", "api", "json",
        "meld", "vita", "rev", "telecall", "route", "router", "routes", "routing",
        "usdt", "btc", "eth", "trx", "sol", "bnb", "xrp", "ton", "usd", "eur", "euro", "uah", "pln"
    ]

    public static let knownAcronyms: Set<String> = [
        "ai", "id", "ok", "tv", "pc", "pr", "hr", "ceo", "cto", "cfo", "coo",
        "vpn", "url", "uri", "html", "css", "js", "ts", "ui", "ux", "qa", "io",
        "os", "ip", "dns", "ssh", "ssl", "tls", "cpu", "gpu", "ram", "ssd", "usb",
        "sdk", "cli", "gui", "ide", "orm", "crud", "jwt", "rest", "soap", "rpc",
        "grpc", "aws", "gcp", "azure", "ci", "cd", "mr", "usa", "uk"
    ]

    // MARK: - Code & Technical Token Filtering

    public static func isCodeOrTechnicalToken(_ word: String) -> Bool {
        let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        // 1. Snake case (contains '_')
        if trimmed.contains("_") { return true }

        // 2. Paths, URLs, and web links
        if trimmed.contains("://") || trimmed.hasPrefix("/") || trimmed.hasPrefix("~/") || trimmed.hasPrefix("./") || trimmed.hasPrefix("../") || trimmed.hasPrefix("www.") {
            return true
        }

        // 3. Email addresses (e.g. "name@domain.com")
        if trimmed.contains("@") {
            return true
        }

        // 4. Technical file extensions and common web domain endings
        let techExtensions = [
            ".com", ".org", ".net", ".io", ".ua", ".dev", ".app", ".ai", ".me", ".info",
            ".edu", ".gov", ".mil", ".uk", ".de", ".co", ".xyz",
            ".swift", ".ts", ".js", ".py", ".json", ".yaml", ".yml", ".md", ".sh", ".cpp",
            ".h", ".c", ".go", ".rs", ".java", ".kt", ".css", ".html", ".sql", ".xml", ".plist"
        ]
        let lower = trimmed.lowercased()
        for ext in techExtensions {
            if lower.hasSuffix(ext) { return true }
        }

        // 5. CamelCase, PascalCase, or mixed-case identifiers (e.g. "isWordValid", "ViewController", "APIClient", "iPhone")
        // In natural human language, words can be lowercase, Titlecase, or ALL-CAPS (e.g. "ФІК", "ASR", "USA", "ЗСУ").
        // An identifier is only CamelCase/mixed-case if it contains BOTH lowercase and uppercase letters,
        // with an uppercase letter occurring after the first character.
        if trimmed.count >= 2 {
            let afterFirst = trimmed.dropFirst()
            if trimmed.contains(where: { $0.isLowercase }) && afterFirst.contains(where: { $0.isUppercase }) {
                return true
            }
        }

        // 5. Code operators and programming symbols
        let codeSymbols = ["->", "=>", "::", "!=", "==", "===", "&&", "||", "$", "0x"]
        for sym in codeSymbols {
            if trimmed.contains(sym) { return true }
        }

        // 6. Number mixed with unit (e.g. "100px", "12rem", "500ms", "100mb", "4k", "1080p")
        if let first = trimmed.first, first.isNumber {
            let digits = trimmed.prefix(while: { $0.isNumber })
            let rest = trimmed.dropFirst(digits.count).lowercased()
            let units: Set<String> = [
                "px", "em", "rem", "pt", "vh", "vw", "%", "ms", "s", "min", "h",
                "kb", "mb", "gb", "tb", "hz", "khz", "mhz", "ghz", "k", "p", "fps", "dpi", "deg"
            ]
            if units.contains(String(rest)) { return true }
        }

        return false
    }

    // MARK: - N-Gram & Impossible Letter Sequences

    public static func hasImpossibleCyrillicSequences(_ word: String) -> Bool {
        let lower = word.lowercased()
        guard lower.count >= 2 else { return false }

        // Starts with ь or ъ
        if lower.hasPrefix("ь") || lower.hasPrefix("ъ") { return true }

        // ь or ъ after vowel, or double soft signs
        let vowels: Set<Character> = ["а", "е", "є", "и", "і", "ї", "о", "у", "ю", "я", "ы", "э"]
        var prev: Character? = nil
        for ch in lower {
            if let p = prev {
                if (ch == "ь" || ch == "ъ") && vowels.contains(p) { return true }
                if (p == "ь" || p == "ъ") && (ch == "ь" || ch == "ъ") { return true }
            }
            prev = ch
        }

        // Impossible clusters in Cyrillic
        let impossible = ["ддщ", "пткщ", "вф", "гх", "хг", "чщ", "жш", "шж"]
        for imp in impossible {
            if lower.contains(imp) { return true }
        }

        // Й at word start followed by consonant
        if lower.hasPrefix("й") && lower.count > 1 {
            let second = lower[lower.index(after: lower.startIndex)]
            let consonants: Set<Character> = ["б", "в", "г", "ґ", "д", "ж", "з", "к", "л", "м", "н", "п", "р", "с", "т", "ф", "х", "ц", "ч", "ш", "щ"]
            if consonants.contains(second) { return true }
        }
        return false
    }

    public static func hasImpossibleLatinSequences(_ word: String) -> Bool {
        let lower = word.lowercased()
        guard lower.count >= 2 else { return false }

        let vowels: Set<Character> = ["a", "e", "i", "o", "u", "y"]

        // 5 or more consecutive consonants (excluding legitimate suffixes like -ngths, -ngsts)
        var consonantStreak = 0
        for ch in lower {
            if ch.isLetter && !vowels.contains(ch) {
                consonantStreak += 1
                if consonantStreak >= 5 {
                    if !lower.hasSuffix("ngths") && !lower.hasSuffix("ngsts") {
                        return true
                    }
                }
            } else {
                consonantStreak = 0
            }
        }

        // Impossible Latin bigrams
        let impossibleBigrams = ["vj", "zk", "yq", "xq", "jx", "vf", "wz", "zq", "qj", "qx", "qz", "qk"]
        for imp in impossibleBigrams {
            if lower.contains(imp) { return true }
        }

        return false
    }

    // MARK: - Spell check with script safety check

    public func isValidWord(_ word: String, locale: String) -> Bool {
        guard !word.isEmpty else { return false }

        let lower = word.lowercased()
        if locale.hasPrefix("en") && ThreeWayEngine.commonTechWords.contains(lower) {
            return true
        }
        if (locale.hasPrefix("uk") || locale.hasPrefix("ru")) && ThreeWayEngine.commonUkrainianWords.contains(lower) {
            return true
        }

        // Ukrainian-specific letters can NEVER be valid in Russian
        if locale.hasPrefix("ru") && word.contains(where: { ThreeWayEngine.ukrainianSpecificChars.contains($0) }) {
            return false
        }

        // Apple's spell checker returns valid=true for foreign scripts and punctuation-prefixed tokens!
        let isEnLocale = locale.hasPrefix("en")
        if isEnLocale {
            guard let first = word.first, first.isLetter,
                  let last = word.last, last.isLetter,
                  KeyMapping.isLatin(word),
                  word.allSatisfy({ ($0.isLetter && $0.isASCII) || $0 == "'" || $0 == "-" }) else {
                return false
            }
        }
        let isCyrillicLocale = locale.hasPrefix("uk") || locale.hasPrefix("ru")
        if isCyrillicLocale {
            guard let first = word.first, first.isLetter,
                  let last = word.last, last.isLetter,
                  KeyMapping.isCyrillic(word),
                  word.allSatisfy({ $0.isLetter || $0 == "'" || $0 == "’" || $0 == "ʼ" || $0 == "-" }) else {
                return false
            }
        }

        let normalizedWord = word.replacingOccurrences(of: "’", with: "'").replacingOccurrences(of: "ʼ", with: "'")
        let cacheKey = "\(normalizedWord)|\(locale)"

        lock.lock()
        if let cached = cache[cacheKey] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        // Apple's Russian and English dictionaries treat ANY all-uppercase string as a valid acronym.
        // For words that are all-uppercase, verify against lowercase dictionary unless they are in known tech words/acronyms.
        // This prevents false positives like NN, TT, BB, УГКЩ, ГІВЕ from being recognized as valid English words.
        let isAllCaps = normalizedWord.count > 1 && normalizedWord.allSatisfy { !$0.isLetter || $0.isUppercase }
        let isKnownAcronym = ThreeWayEngine.commonTechWords.contains(lower) || ThreeWayEngine.knownAcronyms.contains(lower)
        let wordToCheck = (isAllCaps && !isKnownAcronym) ? normalizedWord.lowercased() : normalizedWord

        let range = spellChecker.checkSpelling(
            of: wordToCheck,
            startingAt: 0,
            language: locale,
            wrap: false,
            inSpellDocumentWithTag: 0,
            wordCount: nil
        )
        let valid = (range.location == NSNotFound)

        lock.lock()
        if cache.count >= cacheMaxSize {
            // Batch purge oldest 25% of entries to avoid per-word eviction overhead
            let toRemove = Array(cache.keys.prefix(cacheMaxSize / 4))
            for k in toRemove { cache.removeValue(forKey: k) }
        }
        cache[cacheKey] = valid
        lock.unlock()

        return valid
    }

    public func isWordValidInLanguage(_ word: String, language: SupportedLanguage) -> Bool {
        if language == .english {
            if word.count >= 2 && ThreeWayEngine.hasImpossibleLatinSequences(word) && !ThreeWayEngine.knownAcronyms.contains(word.lowercased()) {
                return false
            }
            return isValidWord(word, locale: resolvedEnLocale)
        } else {
            if word.count >= 2 && ThreeWayEngine.hasImpossibleCyrillicSequences(word) {
                return false
            }
            if isValidWord(word, locale: resolvedUkLocale) {
                return true
            }
            if !word.contains(where: { ThreeWayEngine.ukrainianSpecificChars.contains($0) }) {
                return isValidWord(word, locale: resolvedRuLocale)
            }
            return false
        }
    }

    // MARK: - Auto-switch evaluation based on characters and dictionary

    /// Returns a conversion decision if the word is in the wrong layout, otherwise nil.
    public func evaluateWord(_ word: String, currentLanguage: SupportedLanguage) -> SwitchDecision? {
        let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Block auto-switch on code, URLs, variables, camelCase, snake_case, etc.
        if ThreeWayEngine.isCodeOrTechnicalToken(trimmed) {
            return nil
        }

        // 1-letter standalone words / characters:
        if trimmed.count == 1 {
            // 1. Cyrillic single characters:
            if KeyMapping.isCyrillic(trimmed) {
                // Only convert characters that correspond to punctuation keys on US keyboard
                // or authentic standalone English words ("a", "A", "I", "i", "O", "o").
                // Normal letters (like "и", "к", "с", "м", "т") are NOT converted because
                // Latin single letters ("b", "r", "c", "v", "n") are not English words.
                switch trimmed {
                case "ю": return SwitchDecision(targetLanguage: .english, convertedText: ".")
                case "Ю": return SwitchDecision(targetLanguage: .english, convertedText: ">")
                case "х": return SwitchDecision(targetLanguage: .english, convertedText: "[")
                case "Х": return SwitchDecision(targetLanguage: .english, convertedText: "{")
                case "ї": return SwitchDecision(targetLanguage: .english, convertedText: "]")
                case "Ї": return SwitchDecision(targetLanguage: .english, convertedText: "}")
                case "ґ": return SwitchDecision(targetLanguage: .english, convertedText: "\\")
                case "Ґ": return SwitchDecision(targetLanguage: .english, convertedText: "|")
                case "Ш": return SwitchDecision(targetLanguage: .english, convertedText: "I")
                case "ш": return SwitchDecision(targetLanguage: .english, convertedText: "i")
                case "ф": return SwitchDecision(targetLanguage: .english, convertedText: "a")
                case "Ф": return SwitchDecision(targetLanguage: .english, convertedText: "A")
                case "Щ": return SwitchDecision(targetLanguage: .english, convertedText: "O")
                case "щ": return SwitchDecision(targetLanguage: .english, convertedText: "o")
                default:
                    return nil
                }
            }

            // 2. Latin / punctuation single characters:
            // Must be an actual letter (A-Z). Punctuation marks (like ',', ';', '\'', '.') must NEVER convert to Ukrainian words!
            guard let ch = trimmed.first, ch.isLetter else {
                return nil
            }

            // Authentic English standalone 1-letter words: "a", "A", "I", "i", "O", "o"
            let enSingleLetterWords: Set<String> = ["a", "A", "I", "i", "O", "o"]
            if enSingleLetterWords.contains(trimmed) {
                return nil
            }

            // Latin single letters that correspond to Ukrainian standalone words:
            // s->і, q->й, d->в, e->у, p->з, f->а, z->я, j->о, b->и
            let uaCandidate = KeyMapping.enToUa(trimmed)
            let singleLetterUaWords: Set<Character> = ["і", "й", "в", "у", "з", "а", "я", "о", "и"]
            if let first = uaCandidate.first, singleLetterUaWords.contains(Character(first.lowercased())) {
                return SwitchDecision(targetLanguage: .ukrainian, convertedText: uaCandidate)
            }
            return nil
        }

        // 2-letter standalone words:
        if trimmed.count == 2 {
            // User-defined excluded words check
            if SettingsManager.shared.isWordExcluded(trimmed) {
                return nil
            }
            let enCandidate = KeyMapping.uaToEn(trimmed)
            let uaCandidate = KeyMapping.enToUa(trimmed)
            if SettingsManager.shared.isWordExcluded(enCandidate) || SettingsManager.shared.isWordExcluded(uaCandidate) {
                return nil
            }

            let trimmedLower = trimmed.lowercased()
            let enLower = enCandidate.lowercased()
            let uaLower = uaCandidate.lowercased()

            // 1. Typed in Cyrillic (e.g. "шт" for "in", "ещ" for "to", "ше" for "it", "цу" for "we", etc.)
            if KeyMapping.isCyrillic(trimmed) {
                // If it's a known common Ukrainian 2-letter word (e.g. "до", "на", "за", "по", "не", "ні", "це", "ми", "ви", "ти", "ре"),
                // keep it in Ukrainian!
                if ThreeWayEngine.commonUkrainian2LetterWords.contains(trimmedLower) {
                    return nil
                }

                // If word is valid in Ukrainian and the converted text is not a common English 2-letter word, keep Ukrainian!
                if isWordValidInLanguage(trimmed, language: .ukrainian) && !ThreeWayEngine.commonEnglish2LetterWords.contains(enLower) {
                    return nil
                }

                // If converted candidate is an authentic common English 2-letter word, immediately switch to English!
                // (Bypasses NSSpellChecker false positives where Russian dictionary accepts "шт", "ща", "ин", "цу", "ру", "уч", etc.)
                if ThreeWayEngine.commonEnglish2LetterWords.contains(enLower) {
                    return SwitchDecision(targetLanguage: .english, convertedText: enCandidate)
                }
                return nil
            }

            // 2. Typed in Latin / punctuation keys (e.g. "yt" for "не", "wt" for "це", "db" for "ви", "][ " for "їх", etc.)
            // If current language is English and this is an authentic English 2-letter word, keep it in English!
            if currentLanguage == .english && ThreeWayEngine.commonEnglish2LetterWords.contains(trimmedLower) {
                return nil
            }

            // If converted candidate is a common Ukrainian 2-letter word, immediately switch to Ukrainian!
            if trimmed == "]p" {
                return SwitchDecision(targetLanguage: .ukrainian, convertedText: "їх")
            }
            if ThreeWayEngine.commonUkrainian2LetterWords.contains(uaLower) {
                return SwitchDecision(targetLanguage: .ukrainian, convertedText: uaCandidate)
            }
            if !trimmed.allSatisfy({ $0.isUppercase }) && isWordValidInLanguage(uaCandidate, language: .ukrainian) {
                return SwitchDecision(targetLanguage: .ukrainian, convertedText: uaCandidate)
            }

            // If current language was Ukrainian but user typed a valid English 2-letter word
            if ThreeWayEngine.commonEnglish2LetterWords.contains(trimmedLower) || (!trimmed.allSatisfy({ $0.isUppercase }) && isValidWord(trimmed, locale: resolvedEnLocale)) {
                return SwitchDecision(targetLanguage: .english, convertedText: trimmed)
            }

            return nil
        }

        // User-defined excluded words check
        if SettingsManager.shared.isWordExcluded(trimmed) {
            return nil
        }
        let enEquiv = KeyMapping.uaToEn(trimmed)
        let uaEquiv = KeyMapping.enToUa(trimmed)
        if SettingsManager.shared.isWordExcluded(enEquiv) || SettingsManager.shared.isWordExcluded(uaEquiv) {
            return nil
        }

        // Skip words with numbers or strange characters, but allow all keys that correspond to letters in both layouts
        guard trimmed.allSatisfy({ $0.isLetter || $0 == "'" || $0 == "-" || $0 == "’" || $0 == "ʼ" || KeyMapping.enToUaMap[$0] != nil || KeyMapping.uaToEnMap[$0] != nil }) else {
            return nil
        }

        // 1. Text is typed in Latin characters (e.g. "gthtlevjdf")
        if KeyMapping.isLatin(trimmed) {
            var uaCandidate = KeyMapping.enToUa(trimmed)
            let uaLower = uaCandidate.lowercased()

            // Handle common typing slip corrections (e.g. swapped e-r and duplicated me)
            if uaLower == "премемикає" {
                uaCandidate = (uaCandidate.first?.isUppercase == true) ? "Перемикає" : "перемикає"
            } else if uaLower == "премемикається" {
                uaCandidate = (uaCandidate.first?.isUppercase == true) ? "Перемикається" : "перемикається"
            }

            // If the Ukrainian candidate is a high-confidence common word (e.g. "по", "смс", "так", "ще", "чи", "та"),
            // prefer Ukrainian conversion even if the Latin sequence happens to match an obscure English dictionary word (like "cvc", "wt", "db", "pf")
            if ThreeWayEngine.commonUkrainianWords.contains(uaLower) {
                return SwitchDecision(targetLanguage: .ukrainian, convertedText: uaCandidate)
            }

            // If current language is English and this is a valid English word, don't switch
            if currentLanguage == .english && isValidWord(trimmed, locale: resolvedEnLocale) {
                return nil
            }
            // Even if current layout was Ukrainian, check if it's valid English
            if isValidWord(trimmed, locale: resolvedEnLocale) {
                return nil
            }

            // Convert to Ukrainian
            if isWordValidInLanguage(uaCandidate, language: .ukrainian) {
                return SwitchDecision(targetLanguage: .ukrainian, convertedText: uaCandidate)
            }
            return nil
        }

        // 2. Text is typed in Cyrillic characters (e.g. "руддщ")
        if KeyMapping.isCyrillic(trimmed) {
            let enCandidate = KeyMapping.uaToEn(trimmed)
            let enLower = enCandidate.lowercased()

            // If the English candidate is a high-confidence common word (e.g. "hey", "hello", "what", "how", "yes", "please", "thanks"),
            // and the typed Cyrillic is NOT a high-confidence common Ukrainian word (e.g. "рун" -> "hey", where "рун" is not in commonUkrainianWords),
            // prefer English conversion even if the Cyrillic sequence happens to match a rare dictionary word (like "рун" from "руна")!
            if ThreeWayEngine.commonEnglishWords.contains(enLower) && !ThreeWayEngine.commonUkrainianWords.contains(trimmed.lowercased()) {
                return SwitchDecision(targetLanguage: .english, convertedText: enCandidate)
            }

            // If word is already valid in Ukrainian (or Russian without UA-specific letters), don't switch
            if isWordValidInLanguage(trimmed, language: .ukrainian) {
                return nil
            }

            // Convert to English
            if isValidWord(enCandidate, locale: resolvedEnLocale) {
                return SwitchDecision(targetLanguage: .english, convertedText: enCandidate)
            }
            return nil
        }

        return nil
    }

    // MARK: - Hotkey conversion (instant script toggling)

    public func cycleText(_ text: String, currentLanguage: SupportedLanguage) -> SwitchDecision {
        // 1. Single character conversion for letter-punctuation keys (e.g. '.' <-> 'ю', ',' <-> 'б', '"' <-> '@')
        if text.count == 1, let ch = text.first {
            // Number row shifted symbols (US keyboard <-> Ukrainian-PC layout)
            if currentLanguage == .ukrainian {
                switch ch {
                case "№": return SwitchDecision(targetLanguage: .english, convertedText: "#")
                case ";": return SwitchDecision(targetLanguage: .english, convertedText: "$")
                case "%": return SwitchDecision(targetLanguage: .english, convertedText: "%")
                case ":": return SwitchDecision(targetLanguage: .english, convertedText: "^")
                case "?": return SwitchDecision(targetLanguage: .english, convertedText: "&")
                case "\"": return SwitchDecision(targetLanguage: .english, convertedText: "@")
                case "@": return SwitchDecision(targetLanguage: .ukrainian, convertedText: "\"")
                case "#": return SwitchDecision(targetLanguage: .ukrainian, convertedText: "№")
                case "$": return SwitchDecision(targetLanguage: .ukrainian, convertedText: ";")
                case "^": return SwitchDecision(targetLanguage: .ukrainian, convertedText: ":")
                case "&": return SwitchDecision(targetLanguage: .ukrainian, convertedText: "?")
                default: break
                }
            } else {
                switch ch {
                case "#": return SwitchDecision(targetLanguage: .ukrainian, convertedText: "№")
                case "$": return SwitchDecision(targetLanguage: .ukrainian, convertedText: ";")
                case "%": return SwitchDecision(targetLanguage: .ukrainian, convertedText: "%")
                case "^": return SwitchDecision(targetLanguage: .ukrainian, convertedText: ":")
                case "&": return SwitchDecision(targetLanguage: .ukrainian, convertedText: "?")
                case "@": return SwitchDecision(targetLanguage: .ukrainian, convertedText: "\"")
                case "№": return SwitchDecision(targetLanguage: .english, convertedText: "#")
                default: break
                }
            }

            if let ua = KeyMapping.mapLetterPunctuationEnToUa(ch) {
                return SwitchDecision(targetLanguage: .ukrainian, convertedText: String(ua))
            } else if let en = KeyMapping.mapLetterPunctuationUaToEn(ch) {
                return SwitchDecision(targetLanguage: .english, convertedText: String(en))
            }
        }

        // Multi-character sequence of number row shifted symbols (e.g. "###", "$$$", "№№№", ";;;", ":::")
        let numberRowUaToEn: [Character: Character] = [
            "№": "#", ";": "$", "%": "%", ":": "^", "?": "&", "\"": "@"
        ]
        let numberRowEnToUa: [Character: Character] = [
            "#": "№", "$": ";", "%": "%", "^": ":", "&": "?", "@": "\""
        ]
        if currentLanguage == .ukrainian && text.allSatisfy({ numberRowUaToEn[$0] != nil }) {
            let converted = String(text.map { numberRowUaToEn[$0]! })
            return SwitchDecision(targetLanguage: .english, convertedText: converted)
        } else if currentLanguage == .english && text.allSatisfy({ numberRowEnToUa[$0] != nil }) {
            let converted = String(text.map { numberRowEnToUa[$0]! })
            return SwitchDecision(targetLanguage: .ukrainian, convertedText: converted)
        }

        var cyrillicCount = 0
        var latinCount = 0

        for char in text {
            if (char.isASCII && char.isLetter) || char == "ß" || char == "Í" || char == "æ" || char == "Æ" {
                latinCount += 1
            } else if char.unicodeScalars.contains(where: { (0x0400...0x04FF).contains($0.value) }) || char == "№" || char == "₴" || char == "ʼ" {
                cyrillicCount += 1
            }
        }

        // 2. Cyrillic word with trailing ASCII punctuation key (e.g. "зна." -> "знаю", "дума." -> "думаю", "ходь," -> "ходьба")
        // The user was typing a Ukrainian word and typed the final letter key while in English layout!
        if cyrillicCount > 0,
           let first = text.first, !first.isASCII,
           let last = text.last, KeyMapping.mapLetterPunctuationEnToUa(last) != nil {
            var converted = ""
            for ch in text {
                if ch.unicodeScalars.contains(where: { (0x0400...0x04FF).contains($0.value) }) {
                    converted.append(ch)
                } else if let ua = KeyMapping.mapLetterPunctuationEnToUa(ch) {
                    converted.append(ua)
                } else {
                    converted.append(ch)
                }
            }
            return SwitchDecision(targetLanguage: .ukrainian, convertedText: converted)
        }

        if cyrillicCount > 0 && cyrillicCount >= latinCount {
            return SwitchDecision(targetLanguage: .english, convertedText: KeyMapping.uaToEn(text))
        } else if latinCount > 0 && latinCount > cyrillicCount {
            return SwitchDecision(targetLanguage: .ukrainian, convertedText: KeyMapping.enToUa(text))
        } else {
            // Tie-break or symbols/numbers: toggle based on current layout
            if currentLanguage == .english {
                return SwitchDecision(targetLanguage: .ukrainian, convertedText: KeyMapping.enToUa(text))
            } else {
                return SwitchDecision(targetLanguage: .english, convertedText: KeyMapping.uaToEn(text))
            }
        }
    }
}

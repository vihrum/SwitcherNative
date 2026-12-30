import Foundation
import AppKit
import Carbon
import IOKit

public final class KeyboardMonitor {
    public static let shared = KeyboardMonitor()

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?

    // Word tracking — accessed ONLY from main thread (CGEventTap runs on main RunLoop)
    private var currentWordBuffer = ""
    private var lastCompletedWord = ""
    private var lastDelimiter = ""
    private var lastCompletedWordTimestamp: TimeInterval = 0
    private var wasAutoSwitched = false

    // Left Command tracking
    private var leftCmdDownTimestamp: TimeInterval = 0
    private var leftCmdAlone = false
    private var lastLeftCmdReleaseTimestamp: TimeInterval = 0

    // Double-modifier tracking (Option / Shift)
    private var lastModifierTimestamp: TimeInterval = 0
    private var lastModifierKeyCode: CGKeyCode = 0

    // Excluded bundle IDs — cached on main thread, refreshed on app switch
    private var cachedFrontBundle: String? = nil
    private var isFrontAppExcluded = false

    // Cached secure input PID and check time
    private var cachedSecurePid: pid_t? = nil
    private var lastSecurePidCheckTime: TimeInterval = 0

    private func getSecureInputPID() -> pid_t? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOConsoleUsers"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }

        guard let property = IORegistryEntryCreateCFProperty(service, "IOConsoleUsers" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [[String: Any]] else {
            return nil
        }

        for session in property {
            if let onConsole = session["kCGSSessionOnConsoleKey"] as? Bool, onConsole,
               let pid = session["kCGSSessionSecureInputPID"] as? pid_t {
                return pid
            }
        }
        return nil
    }

    private func isSecureInputActiveForFrontApp() -> Bool {
        guard IsSecureEventInputEnabled() else {
            cachedSecurePid = nil
            return false
        }
        let now = CACurrentMediaTime()
        if now - lastSecurePidCheckTime > 0.5 {
            cachedSecurePid = getSecureInputPID()
            lastSecurePidCheckTime = now
        }
        guard let securePid = cachedSecurePid, securePid > 0 else { return false }
        let frontPid = NSWorkspace.shared.frontmostApplication?.processIdentifier
        return frontPid == securePid
    }

    public func secureInputOwnerInfo() -> (enabled: Bool, pid: pid_t?, appName: String?) {
        guard IsSecureEventInputEnabled() else {
            return (false, nil, nil)
        }
        let pid = getSecureInputPID()
        let appName = pid.flatMap { NSRunningApplication(processIdentifier: $0)?.localizedName }
        return (true, pid, appName)
    }

    // Accessibility secure field check cache
    private var isCurrentElementSecureTextField = false
    private var lastSecureAXCheckTime: TimeInterval = 0

    private func checkFocusedElementSecure() -> Bool {
        let now = CACurrentMediaTime()
        if now - lastSecureAXCheckTime < 0.5 {
            return isCurrentElementSecureTextField
        }
        lastSecureAXCheckTime = now

        let system = AXUIElementCreateSystemWide()
        var rawApp: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedApplicationAttribute as CFString, &rawApp) == .success,
              let app = rawApp else {
            isCurrentElementSecureTextField = false
            return false
        }
        var rawElement: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app as! AXUIElement, kAXFocusedUIElementAttribute as CFString, &rawElement) == .success,
              let element = rawElement else {
            isCurrentElementSecureTextField = false
            return false
        }
        let focused = element as! AXUIElement
        var rawSubrole: CFTypeRef?
        if AXUIElementCopyAttributeValue(focused, kAXSubroleAttribute as CFString, &rawSubrole) == .success,
           let subrole = rawSubrole as? String, subrole == "AXSecureTextField" {
            isCurrentElementSecureTextField = true
            return true
        }
        var rawRole: CFTypeRef?
        if AXUIElementCopyAttributeValue(focused, kAXRoleAttribute as CFString, &rawRole) == .success,
           let role = rawRole as? String, role == "AXSecureTextField" {
            isCurrentElementSecureTextField = true
            return true
        }
        isCurrentElementSecureTextField = false
        return false
    }

    // Buffered user events during word replacement to prevent dropped/mangled keystrokes
    private var bufferedKeyEvents: [CGEvent] = []
    private let bufferedEventsLock = NSLock()
    private static var replacementStartTime: TimeInterval = 0

    public func flushBufferedEvents() {
        bufferedEventsLock.lock()
        let eventsToReplay = bufferedKeyEvents
        bufferedKeyEvents.removeAll()
        bufferedEventsLock.unlock()

        guard !eventsToReplay.isEmpty else { return }

        print("[KeyboardMonitor] Replaying \(eventsToReplay.count) buffered user events after replacement")
        for ev in eventsToReplay {
            ev.setIntegerValueField(.eventSourceUserData, value: kReplayedEventMarker)
            ev.post(tap: .cghidEventTap)
        }
    }

    private let switchQueue = DispatchQueue(label: "ua.switcher.native.switchQueue", qos: .userInteractive)

    public var isStarted: Bool { eventTap != nil }

    private init() {
        if let frontApp = NSWorkspace.shared.frontmostApplication {
            let id = frontApp.bundleIdentifier
            self.cachedFrontBundle = id
            self.isFrontAppExcluded = id.map { SettingsManager.shared.isAppExcluded($0) } ?? false
        }

        // Update exclusion cache whenever the frontmost app changes, and reset word state
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let id = app?.bundleIdentifier ?? NSWorkspace.shared.frontmostApplication?.bundleIdentifier
            self?.cachedFrontBundle = id
            self?.isFrontAppExcluded = id.map { SettingsManager.shared.isAppExcluded($0) } ?? false
            self?.resetWordState()
        }
    }

    // MARK: - Start / Stop

    public func start() -> Bool {
        guard eventTap == nil else { return true }

        let mask: CGEventMask = (1 << CGEventType.keyDown.rawValue) |
                                (1 << CGEventType.flagsChanged.rawValue) |
                                (1 << CGEventType.leftMouseDown.rawValue) |
                                (1 << CGEventType.rightMouseDown.rawValue) |
                                (1 << CGEventType.otherMouseDown.rawValue)

        let callback: CGEventTapCallBack = { _, type, event, refcon -> Unmanaged<CGEvent>? in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            let monitor = Unmanaged<KeyboardMonitor>.fromOpaque(refcon).takeUnretainedValue()
            return monitor.handleEvent(type: type, event: event)
        }

        let refcon = Unmanaged.passUnretained(self).toOpaque()

        guard let tap = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: refcon
        ) else {
            print("[KeyboardMonitor] Failed to create CGEventTap — check Accessibility permission.")
            return false
        }

        eventTap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        print("[KeyboardMonitor] Event tap started.")
        return true
    }

    public func stop() {
        guard let tap = eventTap else { return }
        CGEvent.tapEnable(tap: tap, enable: false)
        if let src = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), src, .commonModes)
            runLoopSource = nil
        }
        eventTap = nil
        print("[KeyboardMonitor] Event tap stopped.")
    }

    // Thread-safe barrier flag: true when TextReplacer is actively deleting and typing
    private static var _isReplacing = false
    private static var isReplacingLock = os_unfair_lock_s()

    public static var isReplacing: Bool {
        get {
            os_unfair_lock_lock(&isReplacingLock)
            defer { os_unfair_lock_unlock(&isReplacingLock) }
            return _isReplacing
        }
        set {
            os_unfair_lock_lock(&isReplacingLock)
            _isReplacing = newValue
            if newValue {
                replacementStartTime = CACurrentMediaTime()
            }
            os_unfair_lock_unlock(&isReplacingLock)
        }
    }

    // MARK: - Core event handler (called on main RunLoop)

    private func handleEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        // Re-enable tap if system disabled it
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }

        // Cancel solo command tap and reset word buffer on mouse clicks (cursor moved or focus changed)
        if type == .leftMouseDown || type == .rightMouseDown || type == .otherMouseDown {
            leftCmdAlone = false
            resetWordState()
            return Unmanaged.passUnretained(event)
        }

        // Watchdog: auto-recover if isReplacing remained stuck for > 0.4s
        if KeyboardMonitor.isReplacing {
            let now = CACurrentMediaTime()
            if now - KeyboardMonitor.replacementStartTime > 0.4 {
                print("[KeyboardMonitor] Watchdog: isReplacing stuck for > 0.4s, releasing barrier")
                KeyboardMonitor.isReplacing = false
                KeyboardMonitor.shared.flushBufferedEvents()
            }
        }

        let userMarker = event.getIntegerValueField(.eventSourceUserData)

        // Pass synthetic events generated by TextReplacer unconditionally
        if userMarker == kSyntheticEventMarker {
            return Unmanaged.passUnretained(event)
        }

        // Intercept and buffer all user keystrokes during replacement so they don't interleave with Backspaces!
        if KeyboardMonitor.isReplacing {
            if type == .keyDown || type == .keyUp || type == .flagsChanged {
                bufferedEventsLock.lock()
                if let copy = event.copy() {
                    bufferedKeyEvents.append(copy)
                }
                bufferedEventsLock.unlock()
            }
            return nil
        }

        // If this is a replayed event from our buffer after replacement
        if userMarker == kReplayedEventMarker {
            event.setIntegerValueField(.eventSourceUserData, value: 0)
            switch type {
            case .flagsChanged: handleFlagsChanged(event: event)
            case .keyDown:      handleKeyDown(event: event)
            default: break
            }
            return Unmanaged.passUnretained(event)
        }

        // Pause in password fields if active frontmost app owns secure input session OR focused element is AXSecureTextField
        if isSecureInputActiveForFrontApp() || checkFocusedElementSecure() {
            resetWordState()
            return Unmanaged.passUnretained(event)
        }

        // Pause in excluded apps (cached — no AppKit call per event)
        if isFrontAppExcluded {
            resetWordState()
            return Unmanaged.passUnretained(event)
        }

        switch type {
        case .flagsChanged: handleFlagsChanged(event: event)
        case .keyDown:      handleKeyDown(event: event)
        default: break
        }

        return Unmanaged.passUnretained(event)
    }

    // MARK: - Modifier key handler

    private func handleFlagsChanged(event: CGEvent) {
        let keyCode = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
        let flags   = event.flags
        let now     = CACurrentMediaTime()           // faster than Date()
        let mode    = SettingsManager.shared.hotkeyMode

        // ── Left Command (keyCode 55) ──────────────────────────────────────
        if keyCode == 55 {
            let isDown = flags.contains(.maskCommand)
            if isDown {
                leftCmdDownTimestamp = now
                leftCmdAlone = true
            } else {
                defer {
                    leftCmdAlone = false
                    leftCmdDownTimestamp = 0
                }
                guard leftCmdAlone else { return }
                let duration = now - leftCmdDownTimestamp
                guard duration > 0.01 && duration < 0.65 else { return }

                switch mode {
                case .leftCommand:
                    triggerForceSwitchAndConvert()
                case .doubleCommand:
                    let gap = now - lastLeftCmdReleaseTimestamp
                    if gap < 0.4 {
                        triggerForceSwitchAndConvert()
                        lastLeftCmdReleaseTimestamp = 0
                    } else {
                        lastLeftCmdReleaseTimestamp = now
                    }
                default:
                    break
                }
            }
            return
        }

        // ── Option keys (58 = left, 61 = right) ────────────────────────────
        if (keyCode == 58 || keyCode == 61), mode == .doubleOption {
            // Option press cancels leftCmdAlone (Option can co-occur with Cmd)
            leftCmdAlone = false
            if flags.contains(.maskAlternate) {
                let gap = now - lastModifierTimestamp
                if gap < 0.4 && lastModifierKeyCode == keyCode {
                    triggerForceSwitchAndConvert()
                    lastModifierTimestamp = 0
                } else {
                    lastModifierTimestamp = now
                    lastModifierKeyCode   = keyCode
                }
            }
            return
        }

        // ── Shift keys (56 = left, 60 = right) ─────────────────────────────
        if (keyCode == 56 || keyCode == 60), mode == .doubleShift {
            leftCmdAlone = false
            if flags.contains(.maskShift) {
                let gap = now - lastModifierTimestamp
                if gap < 0.4 && lastModifierKeyCode == keyCode {
                    triggerForceSwitchAndConvert()
                    lastModifierTimestamp = 0
                } else {
                    lastModifierTimestamp = now
                    lastModifierKeyCode   = keyCode
                }
            }
            return
        }

        // Any OTHER modifier pressed → not a solo Command tap
        if keyCode != 55 {
            leftCmdAlone = false
        }
    }

    // MARK: - Key down handler

    private func handleKeyDown(event: CGEvent) {
        let keyCode = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
        let flags   = event.flags

        // Cmd+anything or Ctrl+anything = shortcut/control sequence, cancel solo Cmd tap and reset buffer
        if flags.contains(.maskCommand) || flags.contains(.maskControl) {
            leftCmdAlone = false
            resetWordState()
            return
        }

        // Option+anything = special character (e.g. Russian via Option in UA layout),
        // still append to buffer but don't cancel leftCmdAlone
        // (Option alone sets leftCmdAlone = false already in flagsChanged)

        // F12 / Pause-Break dedicated hotkey
        if SettingsManager.shared.hotkeyMode == .f12OrBreak && (keyCode == 111 || keyCode == 0x71) {
            triggerForceSwitchAndConvert()
            return
        }

        // Return / Enter (36) — commit line: auto-switch last word if needed, then reset word state so hotkey doesn't delete across lines
        if keyCode == 36 {
            if !currentWordBuffer.isEmpty {
                let word = currentWordBuffer
                lastCompletedWord          = word
                lastDelimiter              = ""
                lastCompletedWordTimestamp = CACurrentMediaTime()
                wasAutoSwitched            = false

                if SettingsManager.shared.autoSwitchEnabled && !word.allSatisfy({ $0.isPunctuation || $0.isSymbol }) {
                    checkAndAutoSwitch(word: word, delimiter: "")
                }
            }
            currentWordBuffer = ""
            return
        }

        // Tab (48) — delimiter between fields
        if keyCode == 48 {
            if !currentWordBuffer.isEmpty {
                let word = currentWordBuffer
                lastCompletedWord          = word
                lastDelimiter              = "\t"
                lastCompletedWordTimestamp = CACurrentMediaTime()
                wasAutoSwitched            = false

                if SettingsManager.shared.autoSwitchEnabled && !word.allSatisfy({ $0.isPunctuation || $0.isSymbol }) {
                    checkAndAutoSwitch(word: word, delimiter: "\t")
                }
                currentWordBuffer = ""
            } else {
                lastDelimiter = "\t"
            }
            return
        }

        // Space (49)
        if keyCode == 49 {
            if !currentWordBuffer.isEmpty {
                let word = currentWordBuffer
                lastCompletedWord          = word
                lastDelimiter              = " "
                lastCompletedWordTimestamp = CACurrentMediaTime()
                wasAutoSwitched            = false

                if SettingsManager.shared.autoSwitchEnabled && !word.allSatisfy({ $0.isPunctuation || $0.isSymbol }) {
                    checkAndAutoSwitch(word: word, delimiter: " ")
                }
                currentWordBuffer = ""
            } else {
                lastDelimiter = " "
            }
            return
        }

        // Backspace (51)
        if keyCode == 51 {
            if !currentWordBuffer.isEmpty {
                currentWordBuffer.removeLast()
            } else if !lastCompletedWord.isEmpty && (CACurrentMediaTime() - lastCompletedWordTimestamp < 4.0) {
                if !lastDelimiter.isEmpty {
                    // User deleted the trailing delimiter on screen — restore the completed word to buffer!
                    currentWordBuffer = lastCompletedWord
                    lastCompletedWord = ""
                    lastDelimiter = ""
                } else {
                    // Trailing delimiter was empty (e.g. mid-word conversion or already deleted).
                    // Backspace deleted the last character of lastCompletedWord on screen!
                    currentWordBuffer = String(lastCompletedWord.dropLast())
                    lastCompletedWord = ""
                    lastDelimiter = ""
                }
            }
            return
        }

        // Escape (53) — clear everything
        if keyCode == 53 {
            resetWordState()
            return
        }

        // Navigation / cursor keys — cursor moved, reset word state
        if keyCode == 123 || keyCode == 124 || keyCode == 125 || keyCode == 126 {  // ← → ↓ ↑
            resetWordState()
            return
        }
        if keyCode == 115 || keyCode == 119 || keyCode == 116 || keyCode == 121 { // Home/End/PgUp/PgDn
            resetWordState()
            return
        }

        // Extract typed Unicode character
        var length = 0
        var chars  = [UniChar](repeating: 0, count: 4)
        event.keyboardGetUnicodeString(maxStringLength: 4, actualStringLength: &length, unicodeString: &chars)
        guard length > 0, let scalar = UnicodeScalar(chars[0]) else { return }

        // Ignore ASCII control characters (0x00...0x1F, 0x7F)
        if scalar.value < 0x20 || scalar.value == 0x7F {
            return
        }

        let char = Character(scalar)

        if char.isWhitespace {
            if !currentWordBuffer.isEmpty {
                let word = currentWordBuffer
                lastCompletedWord          = word
                lastDelimiter              = String(char)
                lastCompletedWordTimestamp = CACurrentMediaTime()
                wasAutoSwitched            = false

                if SettingsManager.shared.autoSwitchEnabled && !word.allSatisfy({ $0.isPunctuation || $0.isSymbol }) {
                    checkAndAutoSwitch(word: word, delimiter: String(char))
                }
                currentWordBuffer = ""
            } else {
                lastDelimiter = String(char)
            }
            return
        }

        let currentLang = LayoutManager.shared.currentLanguage()

        // Check if character should act as a punctuation delimiter for an already typed word
        var isPunctuationDelimiter = false
        if !currentWordBuffer.isEmpty {
            if char == "-" {
                // Hyphen connects compound words (e.g. будь-ласка, по-перше, full-time); do not split!
                isPunctuationDelimiter = false
            } else if char == ")" || char == "(" || char == "!" || char == "?" || char == "&" || char == "^" || char == "$" || char == "@" || char == "%" || char == "#" || char == "№" {
                // Parentheses, exclamation, question marks, and Ukrainian-PC shifted punctuation keys always delimit a completed word
                isPunctuationDelimiter = true
            } else if currentLang == .ukrainian {
                // In Ukrainian layout, punctuation keys are pure punctuation delimiters, never letters
                if char == "." || char == "," || char == ":" || char == ";" || char == "\"" || char == "]" {
                    isPunctuationDelimiter = true
                }
            } else if currentLang == .english {
                // In English layout:
                // Keys like ',', '.', '[', ']', ';', '\'', '"' correspond to Ukrainian letters ('б', 'ю', 'х', 'ї', 'ж', 'є', 'Є').
                // If the user has typed an authentic valid English word (e.g. "hello", "good", "is", "we"),
                // then punctuation delimits it normally.
                // BUT if the buffer is NOT a valid English word (e.g. "lj" for "до", "pyf" for "зна", "[ks" for "хлі"),
                // the user is typing a Ukrainian word with that letter! It must NOT delimit the word.
                let isEnWord = ThreeWayEngine.shared.isWordValidInLanguage(currentWordBuffer, language: .english)
                    || ThreeWayEngine.commonEnglish2LetterWords.contains(currentWordBuffer.lowercased())
                    || (currentWordBuffer.count == 1 && (currentWordBuffer == "a" || currentWordBuffer == "A" || currentWordBuffer == "I"))

                if isEnWord && (char == "." || char == "," || char == ":" || char == ";" || char == "\"" || char == "]") {
                    isPunctuationDelimiter = true
                } else {
                    isPunctuationDelimiter = false
                }
            }
        }

        if isPunctuationDelimiter {
            let word = currentWordBuffer
            lastCompletedWord          = word
            lastDelimiter              = String(char)
            lastCompletedWordTimestamp = CACurrentMediaTime()
            wasAutoSwitched            = false

            if SettingsManager.shared.autoSwitchEnabled && !word.allSatisfy({ $0.isPunctuation || $0.isSymbol }) {
                checkAndAutoSwitch(word: word, delimiter: String(char))
            }
            currentWordBuffer = ""
        } else {
            currentWordBuffer.append(char)
            // Safety cap — shouldn't happen but prevents unbounded growth
            if currentWordBuffer.count > 80 {
                currentWordBuffer = String(currentWordBuffer.suffix(80))
            }
        }
    }

    // MARK: - Auto-switch on completed word

    private func checkAndAutoSwitch(word: String, delimiter: String) {
        let currentLang = LayoutManager.shared.currentLanguage()

        guard let decision = ThreeWayEngine.shared.evaluateWord(word, currentLanguage: currentLang) else {
            return
        }

        let convertedDelimiter: String
        if decision.targetLanguage == .ukrainian {
            convertedDelimiter = KeyMapping.enToUa(delimiter)
        } else {
            convertedDelimiter = KeyMapping.uaToEn(delimiter)
        }

        let backspaceCount = word.count + delimiter.count
        let replacementText = decision.convertedText + convertedDelimiter

        print("[AutoSwitch] '\(word)\(delimiter)' -> '\(decision.convertedText)\(convertedDelimiter)' (switched to \(decision.targetLanguage.displayName))")

        // Synchronously update buffer state so subsequent keystrokes and hotkey work seamlessly
        self.lastCompletedWord = decision.convertedText
        self.lastDelimiter = convertedDelimiter
        self.lastCompletedWordTimestamp = CACurrentMediaTime()
        self.wasAutoSwitched = true

        TextReplacer.shared.replaceLastWord(
            backspaceCount: backspaceCount,
            newText: replacementText,
            targetLanguage: decision.targetLanguage
        )
    }

    // Debounce to prevent key bounce or accidental double triggering within milliseconds
    private var lastForceSwitchTimestamp: TimeInterval = 0

    // MARK: - Force switch (Left Command hotkey)

    public func triggerForceSwitchAndConvert() {
        let now = CACurrentMediaTime()
        guard now - lastForceSwitchTimestamp > 0.28 else { return }
        lastForceSwitchTimestamp = now

        let currentLang = LayoutManager.shared.currentLanguage()

        // 1. Currently mid-word in buffer (Highest priority: user is actively typing a word or symbol)
        if !currentWordBuffer.isEmpty {
            let text = currentWordBuffer
            let decision = ThreeWayEngine.shared.cycleText(text, currentLanguage: currentLang)
            print("[ForceSwitch ⌘ mid-word] '\(text)' -> '\(decision.convertedText)' (\(decision.targetLanguage.displayName))")

            // Allow repeated Command tap to undo/toggle back
            currentWordBuffer = ""
            lastCompletedWord = decision.convertedText
            lastDelimiter = ""
            lastCompletedWordTimestamp = CACurrentMediaTime()
            wasAutoSwitched = true

            TextReplacer.shared.replaceLastWord(
                backspaceCount: text.count,
                newText: decision.convertedText,
                targetLanguage: decision.targetLanguage
            )
            return
        }

        // 2. Selected text conversion via Accessibility API (only when NOT typing mid-word)
        if let context = TextReplacer.shared.getSelectedContext(), !context.text.isEmpty {
            print("[ForceSwitch ⌘ selection] '\(context.text)'")
            if let decision = TextReplacer.shared.convertSelectedText(context.text, focusedElement: context.element) {
                lastCompletedWord = decision.convertedText
                lastCompletedWordTimestamp = CACurrentMediaTime()
                lastDelimiter = ""
                currentWordBuffer = ""
                wasAutoSwitched = true
            } else {
                resetWordState()
            }
            return
        }

        // 3. Just finished a word (within last 4.0 seconds)
        if !lastCompletedWord.isEmpty && (now - lastCompletedWordTimestamp < 4.0) {
            // If the word was followed by a shifted number-row symbol (e.g. "100;", "сума;", "tag№")
            // and the user tapped Command, convert that symbol specifically (e.g. ";" -> "$", "№" -> "#") and switch layout!
            if !lastDelimiter.isEmpty {
                let delimDecision = ThreeWayEngine.shared.cycleText(lastDelimiter, currentLanguage: currentLang)
                if delimDecision.convertedText != lastDelimiter {
                    print("[ForceSwitch ⌘ delimiter] '\(lastDelimiter)' -> '\(delimDecision.convertedText)' (\(delimDecision.targetLanguage.displayName))")
                    let oldDelim = lastDelimiter
                    lastDelimiter = delimDecision.convertedText
                    lastCompletedWordTimestamp = now
                    wasAutoSwitched = true

                    TextReplacer.shared.replaceLastWord(
                        backspaceCount: oldDelim.count,
                        newText: delimDecision.convertedText,
                        targetLanguage: delimDecision.targetLanguage
                    )
                    return
                }
            }

            let isCurrentValid = ThreeWayEngine.shared.isWordValidInLanguage(lastCompletedWord, language: currentLang)

            // If the user typed a valid word in the current language and it wasn't auto-switched,
            // pressing Command means the user simply wants to toggle the layout for the NEXT word.
            // Do NOT touch the completed word or delete the space before the upcoming word!
            if !wasAutoSwitched && isCurrentValid {
                let next = LayoutManager.shared.toggleLanguage()
                print("[ForceSwitch ⌘ toggle-only (previous word was valid)] Switched layout to \(next.displayName)")
                resetWordState()
                return
            }

            let text  = lastCompletedWord
            let delim = lastDelimiter
            let decision = ThreeWayEngine.shared.cycleText(text, currentLanguage: currentLang)
            print("[ForceSwitch ⌘ last-word] '\(text)' -> '\(decision.convertedText)' (\(decision.targetLanguage.displayName))")

            // Keep updated so repeated Command tap flips it back immediately
            lastCompletedWord = decision.convertedText
            lastCompletedWordTimestamp = now
            wasAutoSwitched = true

            // backspaces = word chars + delimiter (if delimiter is non-empty)
            let delimCount = delim.count
            TextReplacer.shared.replaceLastWord(
                backspaceCount: text.count + delimCount,
                newText: decision.convertedText + delim,
                targetLanguage: decision.targetLanguage
            )
            return
        }

        // 4. No active word in buffer: try clipboard capture for selected text in apps where AX is disabled/unsupported (e.g. WhatsApp, Chrome, Electron), or toggle layout if no selection.
        switchQueue.async { [weak self] in
            guard let self else { return }

            if let selectedText = TextReplacer.shared.captureSelectedTextViaClipboard(), !selectedText.isEmpty {
                print("[ForceSwitch ⌘ selection Clipboard] '\(selectedText)'")
                if let decision = TextReplacer.shared.convertSelectedText(selectedText) {
                    DispatchQueue.main.async {
                        self.lastCompletedWord = decision.convertedText
                        self.lastCompletedWordTimestamp = CACurrentMediaTime()
                        self.lastDelimiter = ""
                        self.currentWordBuffer = ""
                        self.wasAutoSwitched = true
                    }
                    return
                }
            }

            // No selection found: cleanly toggle layout
            DispatchQueue.main.async {
                let next = LayoutManager.shared.toggleLanguage()
                print("[ForceSwitch ⌘ toggle-only] Switched layout to \(next.displayName)")
                self.resetWordState()
            }
        }
    }

    // MARK: - Helpers

    private func resetWordState() {
        currentWordBuffer     = ""
        lastCompletedWord     = ""
        lastDelimiter         = ""
        lastCompletedWordTimestamp = 0
        wasAutoSwitched       = false
        isCurrentElementSecureTextField = false
        lastSecureAXCheckTime = 0
    }
}

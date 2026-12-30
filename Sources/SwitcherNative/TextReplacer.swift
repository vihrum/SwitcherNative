import Foundation
import AppKit
import Carbon

// Unique marker so our own CGEventTap ignores synthetic events
let kSyntheticEventMarker: Int64 = 0x5357_4954_4348  // "SWITCH"
let kReplayedEventMarker:  Int64 = 0x5245_504C_4159  // "REPLAY"

public final class TextReplacer {
    public static let shared = TextReplacer()

    // Use privateState so synthetic events are clean, isolated, and do not inherit hardware modifier flags (Cmd/Option)
    private let eventSource = CGEventSource(stateID: .privateState)

    private init() {}

    // MARK: - Word replacement

    /// Deletes `backspaceCount` characters in CURRENT layout, THEN types `newText`, THEN switches layout asynchronously, THEN replays buffered keystrokes.
    /// Emitting the replacement text immediately prevents transposing keystrokes typed by the user during layout switching.
    public func replaceLastWord(
        backspaceCount: Int,
        newText: String,
        targetLanguage: SupportedLanguage
    ) {
        guard backspaceCount > 0, !newText.isEmpty else { return }

        // Set barrier immediately so any incoming hardware events during replacement are buffered
        KeyboardMonitor.isReplacing = true

        DispatchQueue.global(qos: .userInteractive).async { [weak self] in
            guard let self else {
                KeyboardMonitor.isReplacing = false
                return
            }

            // 1. Delete the incorrect word FIRST
            self.emitBackspaces(count: backspaceCount)

            // 2. Small settling delay after deleting
            usleep(3_000)

            // 3. Type the clean, converted text immediately via direct Unicode string
            self.emitString(newText)

            // 4. Switch layout on the main thread, replay any buffered keystrokes, and release barrier
            DispatchQueue.main.async {
                LayoutManager.shared.switchTo(language: targetLanguage)
                usleep(4_000)
                KeyboardMonitor.shared.flushBufferedEvents()
                KeyboardMonitor.isReplacing = false
            }
        }
    }

    // MARK: - Selected text conversion

    /// Gets selected text via Accessibility, converts it, pastes it back.
    /// Falls back to plain layout toggle if nothing is selected.
    public func convertSelectedTextOrToggle() {
        if let selected = getSelectedText(), !selected.isEmpty {
            convertSelectedText(selected)
        } else {
            _ = LayoutManager.shared.toggleLanguage()
        }
    }

    // MARK: - Private helpers

    private func emitBackspaces(count: Int) {
        let src = eventSource
        for _ in 0..<count {
            guard let down = CGEvent(keyboardEventSource: src, virtualKey: 51, keyDown: true),
                  let up   = CGEvent(keyboardEventSource: src, virtualKey: 51, keyDown: false)
            else { continue }
            // Explicitly clear all modifier flags so macOS doesn't interpret as Cmd+Backspace or Option+Backspace
            down.flags = []
            up.flags   = []
            down.setIntegerValueField(.eventSourceUserData, value: kSyntheticEventMarker)
            up.setIntegerValueField(.eventSourceUserData, value: kSyntheticEventMarker)
            
            // Post keyDown, hold briefly, then post keyUp
            down.post(tap: .cghidEventTap)
            usleep(2_500)  // 2.5 ms key hold time
            up.post(tap: .cghidEventTap)
            usleep(3_500)  // 3.5 ms gap between strokes (total 6ms per backspace)
        }
    }

    private func emitString(_ text: String) {
        guard !text.isEmpty else { return }
        let src = eventSource
        var utf16 = Array(text.utf16)

        // Atomic text insertion: send the entire word in a SINGLE CGEvent!
        // This eliminates letter-by-letter lag and completely prevents macOS predictive engine from inserting phantom '1' or '2' digits.
        guard let down = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: true),
              let up   = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: false)
        else { return }

        down.flags = []
        up.flags   = []
        down.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: &utf16)
        up.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: &utf16)
        down.setIntegerValueField(.eventSourceUserData, value: kSyntheticEventMarker)
        up.setIntegerValueField(.eventSourceUserData, value: kSyntheticEventMarker)

        down.post(tap: .cghidEventTap)
        usleep(4_000)
        up.post(tap: .cghidEventTap)
    }

    public func getSelectedContext() -> (text: String, element: AXUIElement?)? {
        getSelectedContextViaAX()
    }

    public func getSelectedText() -> String? {
        getSelectedContext()?.text
    }

    private func getSelectedContextViaAX() -> (text: String, element: AXUIElement?)? {
        var appAx: AXUIElement? = nil
        if let frontApp = NSWorkspace.shared.frontmostApplication {
            appAx = AXUIElementCreateApplication(frontApp.processIdentifier)
        }
        if appAx == nil {
            let system = AXUIElementCreateSystemWide()
            var rawApp: CFTypeRef?
            if AXUIElementCopyAttributeValue(system, kAXFocusedApplicationAttribute as CFString, &rawApp) == .success,
               let app = rawApp {
                appAx = (app as! AXUIElement)
            }
        }
        guard let app = appAx else { return nil }

        var rawElement: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &rawElement) == .success,
              let element = rawElement else { return nil }

        let focusedElement = (element as! AXUIElement)

        // Verify selection length if range attribute is supported by the application
        var rawRange: CFTypeRef?
        if AXUIElementCopyAttributeValue(focusedElement, kAXSelectedTextRangeAttribute as CFString, &rawRange) == .success,
           let rangeValue = rawRange {
            var range = CFRange()
            if AXValueGetValue(rangeValue as! AXValue, .cfRange, &range) {
                if range.length == 0 {
                    return nil
                }
            }
        }

        var rawText: CFTypeRef?
        guard AXUIElementCopyAttributeValue(focusedElement, kAXSelectedTextAttribute as CFString, &rawText) == .success,
              let text = rawText as? String, !text.isEmpty else { return nil }

        return (text, focusedElement)
    }

    public func captureSelectedTextViaClipboard() -> String? {
        KeyboardMonitor.isReplacing = true
        defer {
            KeyboardMonitor.isReplacing = false
        }

        let pasteboard = NSPasteboard.general
        let initialChangeCount = pasteboard.changeCount

        emitCopyShortcut()

        // Poll for pasteboard change (up to 55ms in 5ms intervals)
        for _ in 0..<11 {
            usleep(5_000) // 5ms
            if pasteboard.changeCount != initialChangeCount {
                if let text = pasteboard.string(forType: .string), !text.isEmpty {
                    return text
                }
                return nil
            }
        }

        return nil
    }

    @discardableResult
    public func convertSelectedText(_ selectedText: String, focusedElement: AXUIElement? = nil) -> SwitchDecision? {
        guard !selectedText.isEmpty else { return nil }

        let currentLang = LayoutManager.shared.currentLanguage()
        let decision    = ThreeWayEngine.shared.cycleText(selectedText, currentLanguage: currentLang)

        print("[TextReplacer] Converting selection '\(selectedText)' -> '\(decision.convertedText)' (\(decision.targetLanguage.displayName))")

        // 1. Direct Accessibility replacement:
        // Replaces the selected text directly in the document.
        // This is instant, atomic, and NEVER triggers macOS Smart Delete that eats adjacent spaces!
        if let element = focusedElement {
            var settable: DarwinBoolean = false
            if AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString, &settable) == .success, settable.boolValue {
                let err = AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, decision.convertedText as CFTypeRef)
                if err == .success {
                    print("[TextReplacer] Direct AX replacement succeeded without keystrokes!")
                    DispatchQueue.main.async {
                        LayoutManager.shared.switchTo(language: decision.targetLanguage)
                    }
                    return decision
                }
            }
        }

        // 2. Fallback for elements where AXSelectedText is not directly settable:
        // Use clipboard paste (Cmd+V) over the selection instead of Backspace + emitString.
        let doPaste = { [weak self] in
            guard let self else { return }

            KeyboardMonitor.isReplacing = true
            defer {
                usleep(15_000)
                KeyboardMonitor.isReplacing = false
            }

            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(decision.convertedText, forType: .string)

            self.emitPasteShortcut()

            DispatchQueue.main.async {
                LayoutManager.shared.switchTo(language: decision.targetLanguage)
            }
        }

        if Thread.isMainThread {
            DispatchQueue.global(qos: .userInteractive).async(execute: doPaste)
        } else {
            doPaste()
        }

        return decision
    }

    private func emitCopyShortcut() {
        let src = eventSource
        guard let down = CGEvent(keyboardEventSource: src, virtualKey: 8, keyDown: true), // 8 = 'c'
              let up   = CGEvent(keyboardEventSource: src, virtualKey: 8, keyDown: false)
        else { return }
        down.flags = .maskCommand
        up.flags   = .maskCommand
        down.setIntegerValueField(.eventSourceUserData, value: kSyntheticEventMarker)
        up.setIntegerValueField(.eventSourceUserData, value: kSyntheticEventMarker)
        down.post(tap: .cghidEventTap)
        usleep(4_000)
        up.post(tap: .cghidEventTap)
    }

    private func emitPasteShortcut() {
        let src = eventSource
        guard let down = CGEvent(keyboardEventSource: src, virtualKey: 9, keyDown: true), // 9 = 'v'
              let up   = CGEvent(keyboardEventSource: src, virtualKey: 9, keyDown: false)
        else { return }
        down.flags = .maskCommand
        up.flags   = .maskCommand
        down.setIntegerValueField(.eventSourceUserData, value: kSyntheticEventMarker)
        up.setIntegerValueField(.eventSourceUserData, value: kSyntheticEventMarker)
        down.post(tap: .cghidEventTap)
        usleep(4_000)
        up.post(tap: .cghidEventTap)
    }
}

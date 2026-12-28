#if !APP_STORE
import AppKit
import SwiftUI

/// Offscreen key checks for「照苹果系统 App 的直觉来」(owner-standard rule 6): the same key does the same thing.
/// Every key is sent as a key event down the path a keystroke takes and has to end in the one function the
/// button or the menu item calls:
///   Return in the playback-speed field → the settings window's first responder → `TempoBasics.saveSpeed`
///   ⌘R                                 → the main menu's key equivalents       → `TempoBasics.refresh` → main window
/// Called from `TempoBasics.selfTest` once the settings window exists. Nothing is ordered in, nothing becomes key,
/// and Safari is not asked: the main window gets its answer from here.
/// Not checked here, because no offscreen window can be the key window: that Return in the field stays away from
/// the settings window's own Return button (「升级到新版…」 while an update is waiting). A probe button for it
/// stayed unpressed with and without the field's action, so it proved nothing and was taken out.
enum TempoGestureSelfTest {
    static func key(_ characters: String, code: UInt16, modifiers: NSEvent.ModifierFlags = [], window: NSWindow? = nil) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                         windowNumber: window?.windowNumber ?? 0, context: nil, characters: characters,
                         charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
    }

    private static func spin(_ seconds: TimeInterval = 0.2) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

    private static func picture(_ view: NSView) -> Data? {
        view.layoutSubtreeIfNeeded(); view.needsDisplay = true; view.displayIfNeeded()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        return bitmap.representation(using: .png, properties: [:])
    }

    static func run(_ b: TempoBasics) -> [String: Bool] {
        var checks: [String: Bool] = [:]
        checks.merge(returnSaves(b)) { $1 }
        checks.merge(commandRRefreshes(b)) { $1 }
        checks["gestures.never_visible_or_key"] = NSApp.windows.allSatisfy { !$0.isVisible && !$0.isKeyWindow }
        return checks
    }

    /// Return in the speed field, in the real settings window (built offscreen by the shared snapshot).
    private static func returnSaves(_ b: TempoBasics) -> [String: Bool] {
        var checks: [String: Bool] = [:]
        guard let window = b.speed.window else { return ["gestures.return_field_in_settings_window": false] }
        checks["gestures.return_field_in_settings_window"] = true
        defer { window.makeFirstResponder(nil) }

        func stored() -> Double? { (try? b.settings())?["speed"] as? Double }
        /// Puts the caret in the field and types, the way typed characters arrive (insertText), then presses a key.
        func type(_ text: String, then event: NSEvent?) -> Bool {
            guard window.makeFirstResponder(b.speed), let editor = window.firstResponder as? NSTextView else { return false }
            editor.selectAll(nil)
            editor.insertText(text, replacementRange: editor.selectedRange())
            if let event { window.sendEvent(event) }
            return true
        }

        _ = try? CLI.execute(["speed", "2", "--json"]); b.refresh()
        let typed = type("1.25", then: key("\r", code: 36, window: window))
        checks["gestures.return_saves_speed"] = typed && stored() == 1.25
        checks["gestures.return_shows_saved_value"] = b.speed.stringValue == "1.25"

        // The keypad's Enter is the same key to a text field.
        checks["gestures.keypad_enter_saves_speed"] = type("1.5", then: key("\u{3}", code: 76, window: window)) && stored() == 1.5

        // Out of range or not a number: nothing is written and the row says why.
        let before = try? b.settings() as NSDictionary
        let calm = b.message.stringValue
        let bad = type("bad", then: key("\r", code: 36, window: window))
        checks["gestures.return_bad_value_keeps_settings"] = bad && before != nil && (try? b.settings() as NSDictionary) == before
            && b.message.stringValue != calm && !b.message.stringValue.isEmpty
        let far = type("99", then: key("\r", code: 36, window: window))
        checks["gestures.return_out_of_range_keeps_settings"] = far && (try? b.settings() as NSDictionary) == before

        // Return only: leaving the field (Tab, a click elsewhere) is not a save.
        let left = type("3", then: nil) && window.makeFirstResponder(nil)
        checks["gestures.leaving_field_does_not_save"] = left && stored() == 1.5

        // The button beside it is still the same action.
        b.speed.stringValue = "1.75"; b.save.performClick(nil)
        checks["gestures.button_still_saves"] = stored() == 1.75
        return checks
    }

    /// ⌘R through the main menu, with the main window's view alive offscreen.
    private static func commandRRefreshes(_ b: TempoBasics) -> [String: Bool] {
        var checks: [String: Bool] = [:]
        var asked = 0
        var answer: Bool? = false
        let real = ExtensionState.ask
        ExtensionState.ask = { done in asked += 1; done(answer, false) }
        defer { ExtensionState.ask = real }

        let host = NSHostingView(rootView: ContentView())
        let size = host.fittingSize
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.setContentSize(size)
        host.layoutSubtreeIfNeeded()
        spin()
        defer { window.close() }

        func press(_ letter: String, code: UInt16) -> Bool {
            let handled = NSApp.mainMenu?.performKeyEquivalent(with: key(letter, code: code, modifiers: .command)) ?? false
            spin()
            return handled
        }

        // Safari now says "enabled"; only a refresh can bring that into the window.
        let shown = picture(host)
        var (wasAsked, wasRefreshed) = (asked, b.refreshCount)
        answer = true
        checks["gestures.cmd_r_is_the_menu_key"] = press("r", code: 15)
        checks["gestures.cmd_r_refreshes_settings_window"] = b.refreshCount == wasRefreshed + 1
        checks["gestures.cmd_r_asks_safari_again"] = asked == wasAsked + 1
        let redrawn = picture(host)
        checks["gestures.cmd_r_redraws_main_window"] = shown != nil && redrawn != nil && shown != redrawn

        // Switched off in Settings, the key does nothing; the menu item itself still works.
        (wasAsked, wasRefreshed) = (asked, b.refreshCount)
        b.shortcuts.setEnabled(false)
        let offHandled = press("r", code: 15)
        checks["gestures.cmd_r_off_when_switched_off"] = !offHandled && asked == wasAsked && b.refreshCount == wasRefreshed
        b.shortcuts.performAction(); spin()
        checks["gestures.menu_item_refreshes_main_window"] = asked == wasAsked + 1
        b.shortcuts.setEnabled(true)

        // Re-bound, the new key refreshes both and ⌘R is free again.
        (wasAsked, wasRefreshed) = (asked, b.refreshCount)
        let rebound = (try? b.shortcuts.setBinding(.init(key: "k", modifiers: .command))) != nil
        let oldKey = press("r", code: 15)
        let newKey = press("k", code: 40)
        checks["gestures.rebound_key_refreshes_main_window"] = rebound && !oldKey && newKey && asked == wasAsked + 1
        try? b.shortcuts.setBinding(.init(key: "r", modifiers: .command))
        checks["gestures.cmd_r_restored"] = b.shortcuts.menuItem?.keyEquivalent == "r" && b.shortcuts.enabled
        return checks
    }
}
#endif

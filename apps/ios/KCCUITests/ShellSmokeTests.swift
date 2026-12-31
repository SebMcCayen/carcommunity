import XCTest
import UIKit

/// Exercises the shipping SwiftUI shell without Firebase config or credentials.
/// A provisioned build deliberately fails the initial shell assertion: these
/// smoke tests must not sign in to or modify the production Firebase project.
@MainActor
final class ShellSmokeTests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    #if DEBUG
    private func launchRoadAlert(night: Bool) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-KCCUITestRoadAlert", "-map.layers.trafficAlerts", "YES",
                               "-KCCUITestTextSize", "Large", "-AppleLanguages", "(sv)", "-AppleLocale", "sv_SE"]
        app.launchArguments += ["-KCCUITestTheme", night ? "Dark" : "Light",
                                "-map.layers.mode", night ? "Night" : "Day"]
        app.launch()
        XCTAssertTrue(app.buttons["shell.menu"].waitForExistence(timeout: 15))
        return app
    }

    func testNightRoadAlertClosesWithoutOpeningDetails() {
        let app = launchRoadAlert(night: true)
        let close = app.buttons["roadAlert.close"]
        XCTAssertTrue(close.waitForExistence(timeout: 20))
        attach(app, name: "road-alert-night")
        close.tap()
        XCTAssertFalse(close.exists)
        XCTAssertFalse(app.staticTexts["E6 · Fjärås"].exists)
    }

    func testRoadAlertShowsExactReportOnMap() {
        let app = launchRoadAlert(night: false)
        let show = app.buttons["roadAlert.showPlace"]
        XCTAssertTrue(show.waitForExistence(timeout: 20))
        XCTAssertTrue(show.isHittable)
        attach(app, name: "road-alert-day")
        show.tap()
        XCTAssertTrue(app.staticTexts["E6 · Fjärås"].waitForExistence(timeout: 8))
        XCTAssertFalse(show.exists)
        attach(app, name: "road-alert-place")
    }

    func testNewMessageKeepsFriendsLoadedAcrossInboxRedrawsAndReopening() {
        let app = XCUIApplication()
        app.launchArguments = ["-KCCUITestNewDialogue", "-AppleLanguages", "(sv)", "-AppleLocale", "sv_SE"]
        app.launch()
        let compose = app.buttons["conversations.newDialogue"]
        XCTAssertTrue(compose.waitForExistence(timeout: 15))
        for _ in 0..<2 {
            compose.tap()
            let friend = app.buttons["newDialogue.friend.fixture-friend"]
            XCTAssertTrue(friend.waitForExistence(timeout: 5))
            XCTAssertTrue(friend.isHittable)
            XCTAssertEqual(friend.label, "Testvän")
            friend.tap()
            let selected = app.staticTexts["newDialogue.fixture.selected"]
            XCTAssertTrue(selected.waitForExistence(timeout: 5))
            XCTAssertEqual(selected.label, "fixture-friend")
            XCTAssertTrue(compose.waitForExistence(timeout: 5))
        }
        app.terminate()
    }
    #endif

    func testCrownHuntInstructionHeadingsAreLocalized() {
        let translations = [
            (language: "en", intro: "What is Crown Hunt?", collect: "How to collect a crown"),
            (language: "sv", intro: "Vad är Kronjakten?", collect: "Så samlar du en krona")
        ]
        for translation in translations {
            let app = launch(language: translation.language)
            app.buttons["shell.tab.social"].tap()

            let crownHunt = app.buttons["shell.social.crownHunt"]
            XCTAssertTrue(crownHunt.wait(for: \.isHittable, toEqual: true, timeout: 5))
            crownHunt.tap()

            let instructions = app.buttons["crown.instructions.open"]
            XCTAssertTrue(instructions.wait(for: \.isHittable, toEqual: true, timeout: 10))
            instructions.tap()

            XCTAssertTrue(app.staticTexts[translation.intro].waitForExistence(timeout: 5))
            XCTAssertTrue(app.staticTexts[translation.collect].exists)
            app.terminate()
        }
    }

    func testClubsMenuRemainsDiscoverableWithoutBackendActivation() {
        for largeText in [false, true] {
            let app = launch(language: "en", largeText: largeText, theme: "Dark")
            app.buttons["shell.tab.social"].tap()
            let social = element("shell.socialHub", in: app)
            let socialReady = social.waitForExistence(timeout: 5)
            if !socialReady { chatProof(app, name: "social-hub-missing", tree: true) }
            XCTAssertTrue(socialReady)
            let clubs = app.buttons["shell.social.clubs"]
            XCTAssertTrue(clubs.waitForExistence(timeout: 5))
            for _ in 0..<4 {
                if clubs.isHittable { break }
                social.swipeUp()
            }
            XCTAssertTrue(clubs.isHittable)
            XCTAssertGreaterThanOrEqual(clubs.frame.height + 0.001, 48)
            clubs.tap()
            XCTAssertTrue(element("clubs.screen", in: app).waitForExistence(timeout: 5))
            XCTAssertTrue(app.staticTexts["Clubs are unavailable right now."].exists)
            XCTAssertFalse(app.buttons["Create club"].exists)
            XCTAssertFalse(app.buttons["Join"].exists)
            attach(app, name: largeText ? "clubs-unavailable-en-accessibility" : "clubs-unavailable-en")
            app.buttons["Back"].firstMatch.tap()
            XCTAssertTrue(social.waitForExistence(timeout: 5))
            app.buttons["shell.tab.map"].tap()
            XCTAssertTrue(app.buttons["shell.mapLayers"].isHittable)
            app.terminate()
        }
    }

    func testCommunityOpensAtLatestWithAccessibleText() {
        for largeText in [false, true] {
            let app = launch(language: "sv", largeText: largeText, theme: "Dark", chatFixture: true)
            app.buttons["shell.tab.chat"].tap()
            let latest = app.staticTexts["Fixture message 39"]
            let latestExists = latest.waitForExistence(timeout: 15)
            if !latestExists || !latest.isHittable { chatProof(app, name: "latest-message-failure", tree: true) }
            XCTAssertTrue(latestExists)
            XCTAssertTrue(latest.isHittable, "Opening a channel must show its newest message")
            app.terminate()
        }
    }

    func testCommunitySpamSeriesExpandsWithoutHidingTheNewestMessage() {
        for largeText in [false, true] {
            let app = launch(language: "sv", largeText: largeText, theme: "Dark", chatFixture: true, chatFloodFixture: true)
            app.buttons["shell.tab.chat"].tap()
            XCTAssertTrue(app.staticTexts["chat.message.text.fixture-39"].waitForExistence(timeout: 15))
            XCTAssertFalse(app.staticTexts["chat.message.text.fixture-37"].exists)
            let thread = element("chat.thread.messages", in: app)
            // The scroll view's AX frame extends behind the safe-area composer.
            // Keep touch coordinates above that overlay, inside readable rows.
            let emojiRow = app.scrollViews["chat.quickEmojiRow"]
            let footerReady = emojiRow.waitForExistence(timeout: 15)
            if !footerReady { chatProof(app, name: "community-series-footer-missing", tree: true) }
            XCTAssertTrue(footerReady)
            let threadFrame = thread.frame
            let footerTop = emojiRow.frame.minY
            let visibleHeight = min(threadFrame.maxY, footerTop) - threadFrame.minY
            let readableViewport = CGRect(x: threadFrame.minX, y: threadFrame.minY,
                width: threadFrame.width, height: visibleHeight)
            print("CHAT_SERIES_VIEWPORT accessibility=\(largeText) thread=\(threadFrame) footerTop=\(footerTop) visibleHeight=\(visibleHeight)")
            if visibleHeight <= 44 { chatProof(app, name: "community-series-viewport-failure", tree: true) }
            XCTAssertGreaterThan(visibleHeight, 44)
            // XCUI coordinates remain relative to their referenced element.
            // Resolve the readable viewport once, then anchor gestures to the
            // stable application window. Re-resolving the lazy scroll view
            // during each drag can reposition it before the event is injected.
            let appFrame = app.frame
            let origin = app.coordinate(withNormalizedOffset: .zero)
            // Message rows own long-press menus. A slow drag starting in a
            // large message can open that menu and consume later scrolls.
            // Use the scroll view's padding gutter, outside the message rows.
            let scrollX = threadFrame.minX + 6 - appFrame.minX
            let lower = origin.withOffset(CGVector(dx: scrollX,
                dy: threadFrame.minY + visibleHeight * 0.8 - appFrame.minY))
            let upper = origin.withOffset(CGVector(dx: scrollX,
                dy: threadFrame.minY + visibleHeight * 0.25 - appFrame.minY))
            let toggle = app.buttons["community-group-toggle-fixture-31"]
            XCTAssertTrue(toggle.waitForExistence(timeout: 15))
            var toggleReady = false
            for _ in 0..<16 {
                if toggle.exists && toggle.isHittable {
                    let frame = toggle.frame
                    if frame.midY > threadFrame.minY + 8 && frame.midY < footerTop - 8 {
                        toggleReady = true
                        break
                    }
                }
                upper.press(forDuration: 0.1, thenDragTo: lower, withVelocity: .slow, thenHoldForDuration: 0.2)
            }
            if !toggleReady { chatProof(app, name: "community-series-toggle-failure", tree: true) }
            XCTAssertTrue(toggleReady)
            print("CHAT_SERIES_TOGGLE accessibility=\(largeText) frame=\(toggle.frame) label=\(toggle.label)")
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            // The toggle can leave the visible AX tree when a tall group opens.
            // Verify the content instead: reach the newest row, read the formerly
            // hidden row above it, then return to the newest. A collapsed group
            // can never satisfy the fixture-37 assertion in either font size.
            for (visit, target) in [("fixture-39", false), ("fixture-37", true), ("fixture-39", false)].enumerated() {
                let (id, older) = target
                let message = app.staticTexts["chat.message.text." + id]
                if message.exists {
                    print("CHAT_SERIES_TARGET accessibility=\(largeText) visit=\(visit) id=\(id) before=\(message.frame)")
                }
                for attempt in 0..<16 {
                    let frame = message.exists ? message.frame : .null
                    let readable = !frame.isNull && !frame.isEmpty && readableViewport.contains(frame)
                    if readable && message.isHittable { break }
                    // Follow the actual row position, including after a pan
                    // passes the middle target. Hittable alone can accept a
                    // row partly hidden behind the safe-area composer.
                    let towardOlder = frame.isNull ? older : frame.minY < readableViewport.minY
                    print("CHAT_SERIES_SCROLL accessibility=\(largeText) visit=\(visit) attempt=\(attempt) frame=\(frame) towardOlder=\(towardOlder)")
                    if towardOlder {
                        upper.press(forDuration: 0.1, thenDragTo: lower, withVelocity: .slow, thenHoldForDuration: 0.2)
                    } else {
                        // fixture-39 is the final row: let a natural fast pan
                        // coast to the newest bound, even with maximum text.
                        // Middle rows still use overlapping, held steps.
                        lower.press(forDuration: 0.1, thenDragTo: upper,
                            withVelocity: id == "fixture-39" ? .fast : .slow,
                            thenHoldForDuration: id == "fixture-39" ? 0 : 0.2)
                    }
                }
                let exists = message.waitForExistence(timeout: 15)
                let finalFrame = exists ? message.frame : .null
                let readable = !finalFrame.isNull && !finalFrame.isEmpty && readableViewport.contains(finalFrame)
                print("CHAT_SERIES_RESULT accessibility=\(largeText) visit=\(visit) id=\(id) frame=\(finalFrame) readable=\(readable)")
                if !exists || !readable || !message.isHittable {
                    chatProof(app, name: "community-series-\(id)-failure", tree: true)
                }
                XCTAssertTrue(exists)
                XCTAssertTrue(readable, "Expanded \(id) must fit inside the readable conversation viewport")
                XCTAssertTrue(message.isHittable,
                    "Expanded \(id) must be readable on visit \(visit), accessibility=\(largeText)")
            }
            attach(app, name: largeText ? "community-series-accessibility" : "community-series")
            app.terminate()
        }
    }

    func testSnapshotSelectionRequiresTheRequestedSelectedIdentifier() {
        typealias Node = ChatViewportEvidence.Element
        let frame = CGRect(x: 20, y: 80, width: 180, height: 48)
        let window = CGRect(x: 0, y: 0, width: 402, height: 874)
        let selected = Node(identifier: "chatHub.channel.3", type: .button, frame: frame, selected: true)
        let evidence = ChatViewportEvidence(window: window, elements: [selected])
        XCTAssertTrue(evidence.isSelected("chatHub.channel.3"))
        XCTAssertFalse(evidence.isSelected("chatHub.channel.0"), "Another selected channel is not proof of the requested selection")
        XCTAssertFalse(evidence.isSelected(""))
        var unselected = selected
        unselected.selected = false
        XCTAssertFalse(ChatViewportEvidence(window: window, elements: [unselected]).isSelected("chatHub.channel.3"))
        XCTAssertFalse(ChatViewportEvidence(window: window, elements: []).isSelected("chatHub.channel.3"))
    }

    func testCrownReactionEvidenceRequiresTheActualReadableMessageAndWritingState() {
        typealias Node = ChatViewportEvidence.Element
        let window = CGRect(x: 0, y: 0, width: 402, height: 874)
        // Actual maximum-text crown failure: acquisition timed out, but the
        // fresh diagnostic tree already proved the complete accepted UI state.
        let writing: [Node] = [
            Node(identifier: "chat.thread.messages", type: .scrollView, frame: CGRect(x: 0, y: 63, width: 402, height: 811)),
            Node(identifier: "chat.quickEmojiRow", type: .scrollView, frame: CGRect(x: 0, y: 403.7, width: 402, height: 48)),
            Node(identifier: "chat.composer.input", type: .textField,
                frame: CGRect(x: 20, y: 463.7, width: 210, height: 63.3), value: "Fixture reply"),
            Node(identifier: "chat.composer.send", type: .button, frame: CGRect(x: 250, y: 464.3, width: 92, height: 62)),
            Node(identifier: "chat.keyboard.dismiss", type: .button, frame: CGRect(x: 350, y: 471.3, width: 44, height: 48)),
            Node(identifier: "", type: .keyboard, frame: CGRect(x: 0, y: 583, width: 402, height: 233)),
        ]
        let crown = Node(identifier: "chat.message.text.sent-crown", label: "👑", type: .staticText,
            frame: CGRect(x: 321, y: 254.7, width: 57, height: 63.3), inMessageThread: true)
        let beforeSend = ChatViewportEvidence(window: window, elements: writing)
        let afterSend = ChatViewportEvidence(window: window, elements: writing + [crown])
        let accepted: (ChatViewportEvidence) -> Bool = { $0.keyboardPresented && $0.fullyReadable(label: "👑") }
        XCTAssertFalse(accepted(beforeSend), "A stale pre-send snapshot cannot prove that the crown was delivered")
        XCTAssertTrue(accepted(afterSend))
        let clipped = Node(identifier: crown.identifier, label: crown.label, type: .staticText,
            frame: CGRect(x: 321, y: 390, width: 57, height: 63.3), inMessageThread: true)
        XCTAssertFalse(accepted(ChatViewportEvidence(window: window, elements: writing + [clipped])))
        let navigation = Node(identifier: "shell.tab.chat", type: .button,
            frame: CGRect(x: 85.3, y: 776, width: 77, height: 56), selected: true)
        XCTAssertFalse(accepted(ChatViewportEvidence(window: window, elements: writing + [crown, navigation])),
            "A readable crown alone cannot substitute for navigation remaining hidden while writing")
        XCTAssertFalse(accepted(ChatViewportEvidence(window: window,
            elements: writing.filter { $0.type != .keyboard } + [crown])), "The real keyboard is still required")
    }

    func testComposerDraftEvidenceUsesActualEditableValueAndNativeEmptyState() {
        typealias Node = ChatViewportEvidence.Element
        let window = CGRect(x: 0, y: 0, width: 402, height: 874)
        // Actual maximum-text CI tree: the native field was focused, fully
        // visible above the keyboard and already contained the complete draft.
        let frame = CGRect(x: 20, y: 463.7, width: 210, height: 63.3)
        let keyboard = Node(identifier: "", type: .keyboard, frame: CGRect(x: 0, y: 583, width: 402, height: 233))
        let draft = "Fixture reply"
        for type in [XCUIElement.ElementType.textField, .textView] {
            let editor = Node(identifier: "chat.composer.input", type: type, frame: frame,
                value: draft, placeholder: "Skriv ett meddelande")
            let typed = ChatViewportEvidence(window: window, elements: [editor, keyboard])
            XCTAssertTrue(typed.composerDraft(draft, present: true))
            XCTAssertFalse(typed.composerDraft(draft, present: false))
            let retired = Node(identifier: "chat.composer.input", type: type,
                frame: CGRect(x: 0, y: 900, width: 402, height: 300), value: "Old draft")
            XCTAssertTrue(ChatViewportEvidence(window: window, elements: [retired, editor, keyboard])
                .composerDraft(draft, present: true), "A fully offscreen retired editor is not the visible field")
            for value in ["Fixture", "Different draft", draft + " extra"] {
                var incomplete = editor
                incomplete.value = value
                let evidence = ChatViewportEvidence(window: window, elements: [incomplete, keyboard])
                XCTAssertFalse(evidence.composerDraft(draft, present: true))
                XCTAssertFalse(evidence.composerDraft(draft, present: false), "A different or partial draft is not a cleared editor")
            }
            // Empty native fields can expose nil value plus placeholderValue,
            // or represent their empty value as an empty/placeholder string.
            for value in [nil, "", "Skriv ett meddelande"] as [String?] {
                var empty = editor
                empty.value = value
                let evidence = ChatViewportEvidence(window: window, elements: [empty, keyboard])
                XCTAssertFalse(evidence.composerDraft(draft, present: true))
                XCTAssertTrue(evidence.composerDraft(draft, present: false))
            }
            var placeholderOnly = editor
            placeholderOnly.value = nil
            placeholderOnly.placeholder = draft
            XCTAssertFalse(ChatViewportEvidence(window: window, elements: [placeholderOnly])
                .composerDraft(draft, present: true), "Placeholder text is not an entered draft")
            for placeholder in [nil, ""] as [String?] {
                var unknown = editor
                unknown.value = nil
                unknown.placeholder = placeholder
                XCTAssertFalse(ChatViewportEvidence(window: window, elements: [unknown])
                    .composerDraft(draft, present: false), "Incomplete value evidence cannot prove clearing")
            }
            var nonString = editor
            nonString.value = nil
            nonString.nonStringValue = true
            for present in [false, true] {
                XCTAssertFalse(ChatViewportEvidence(window: window, elements: [nonString])
                    .composerDraft(draft, present: present), "Unsupported raw values are unknown, not empty")
            }
            // A smaller matching measuring widget must not overrule the live
            // editor, including when its draft was cleared after Send.
            let measuring = Node(identifier: "chat.composer.input", type: type,
                frame: CGRect(x: 20, y: 463.7, width: 10, height: 10), value: draft)
            var empty = editor
            empty.value = nil
            let cleared = ChatViewportEvidence(window: window, elements: [measuring, empty, keyboard])
            XCTAssertFalse(cleared.composerDraft(draft, present: true))
            XCTAssertTrue(cleared.composerDraft(draft, present: false))
            let unrelated = Node(identifier: "search.input", type: type, frame: frame, value: draft)
            XCTAssertFalse(ChatViewportEvidence(window: window, elements: [unrelated]).composerDraft(draft, present: true))
            XCTAssertFalse(ChatViewportEvidence(window: window, elements: [unrelated]).composerDraft(draft, present: false))
        }
    }

    func testComposerDraftEvidenceRejectsMissingClippedOrCoveredEditors() {
        typealias Node = ChatViewportEvidence.Element
        let window = CGRect(x: 0, y: 0, width: 402, height: 874)
        let draft = "Fixture reply"
        for frame in [CGRect.zero, .null, .infinite, CGRect(x: CGFloat.nan, y: 463.7, width: 210, height: 63.3),
                      CGRect(x: 20, y: 900, width: 210, height: 63.3), CGRect(x: 390, y: 463.7, width: 210, height: 63.3)] {
            for value in [nil, draft] as [String?] {
                let editor = Node(identifier: "chat.composer.input", type: .textField, frame: frame,
                    value: value, placeholder: "Skriv ett meddelande")
                for present in [false, true] {
                    XCTAssertFalse(ChatViewportEvidence(window: window, elements: [editor]).composerDraft(draft, present: present))
                }
            }
        }
        let editor = Node(identifier: "chat.composer.input", type: .textField,
            frame: CGRect(x: 20, y: 463.7, width: 210, height: 63.3), value: draft, placeholder: "Skriv ett meddelande")
        for type in [XCUIElement.ElementType.alert, .sheet, .keyboard] {
            let overlay = Node(identifier: "", type: type, frame: CGRect(x: 0, y: 450, width: 402, height: 424))
            XCTAssertFalse(ChatViewportEvidence(window: window, elements: [editor, overlay]).composerDraft(draft, present: true))
        }
        let nonEditable = Node(identifier: "chat.composer.input", type: .staticText, frame: editor.frame, value: draft)
        XCTAssertFalse(ChatViewportEvidence(window: window, elements: [nonEditable]).composerDraft(draft, present: true))
        XCTAssertFalse(ChatViewportEvidence(window: window, elements: [nonEditable]).composerDraft(draft, present: false))
        XCTAssertFalse(ChatViewportEvidence(window: window, elements: []).composerDraft(draft, present: false))
        XCTAssertFalse(ChatViewportEvidence(window: .null, elements: [editor]).composerDraft(draft, present: true))
    }

    func testChatViewportEvidenceRequiresFullReadableMessageAndNoOccludingModal() {
        typealias Node = ChatViewportEvidence.Element
        // Derived from the maximum-text CI failure's message/footer geometry:
        // the complete message was readable while its separate AX hit-test stalled.
        // The AX Keyboard frame excludes the predictive bar above its key rows.
        let window = CGRect(x: 0, y: 0, width: 402, height: 874)
        let chrome: [Node] = [
            Node(identifier: "chat.thread.messages", type: .scrollView,
                frame: CGRect(x: 0, y: 63, width: 402, height: 811)),
            Node(identifier: "chat.quickEmojiRow", type: .scrollView,
                frame: CGRect(x: 0, y: 403.7, width: 402, height: 48)),
            Node(identifier: "chat.composer.input", type: .textField,
                frame: CGRect(x: 20, y: 463.7, width: 210, height: 63.3)),
            Node(identifier: "chat.composer.send", type: .button,
                frame: CGRect(x: 250, y: 464.3, width: 92, height: 62)),
            Node(identifier: "chat.keyboard.dismiss", type: .button,
                frame: CGRect(x: 350, y: 471.3, width: 44, height: 48)),
            Node(identifier: "", type: .keyboard,
                frame: CGRect(x: 0, y: 583, width: 402, height: 233)),
        ]
        let id = "chat.message.text.fixture-39"
        let message = Node(identifier: id, label: "Fixture message 39", type: .staticText,
            frame: CGRect(x: 68, y: 214, width: 280, height: 125.3), inMessageThread: true)
        let readable = ChatViewportEvidence(window: window, elements: chrome + [message])
        XCTAssertTrue(readable.keyboardPresented)
        XCTAssertTrue(readable.fullyReadable(identifier: id))
        XCTAssertEqual(readable.historyAnchorCandidate(maximumTextHeight: 200)?.identifier, id)
        XCTAssertNil(readable.historyAnchorCandidate(maximumTextHeight: 120),
            "History setup must not choose a label too tall for the writing viewport")
        XCTAssertNil(readable.historyAnchorCandidate(maximumTextHeight: .nan))
        for frame in [CGRect.zero, .null, .infinite,
                      CGRect(x: CGFloat.nan, y: 214, width: 280, height: 125.3),
                      CGRect(x: 68, y: 600, width: 280, height: 125.3),
                      CGRect(x: 68, y: 390, width: 280, height: 125.3),
                      CGRect(x: 68, y: -20, width: 280, height: 125.3),
                      CGRect(x: 380, y: 214, width: 280, height: 125.3)] {
            let hidden = Node(identifier: id, type: .staticText, frame: frame, inMessageThread: true)
            XCTAssertFalse(ChatViewportEvidence(window: window, elements: chrome + [hidden])
                .fullyReadable(identifier: id), "Empty, offscreen or clipped text cannot satisfy visibility")
        }
        for type in [XCUIElement.ElementType.alert, .sheet] {
            let covered = ChatViewportEvidence(window: window, elements: chrome + [message,
                Node(identifier: "modal", type: type, frame: window)])
            XCTAssertFalse(covered.fullyReadable(identifier: id))
            XCTAssertFalse(covered.keyboardPresented)
        }
        for missing in ["chat.thread.messages", "chat.composer.input"] {
            let incomplete = ChatViewportEvidence(window: window,
                elements: chrome.filter { $0.identifier != missing } + [message])
            XCTAssertFalse(incomplete.fullyReadable(identifier: id))
            XCTAssertFalse(incomplete.keyboardPresented)
            XCTAssertFalse(incomplete.readsHistory(hiding: "Fixture reply"))
        }
        for id in ["shell.tab.chat", "chatHub.source.chats", "chatHub.channel.0", "chatHub.events"] {
            let retainedNavigation = Node(identifier: id, type: .button,
                frame: CGRect(x: 0, y: 1_000, width: 48, height: 48))
            XCTAssertFalse(ChatViewportEvidence(window: window,
                elements: chrome + [message, retainedNavigation]).keyboardPresented,
                "Hidden navigation must leave the accessibility tree, not just move offscreen")
        }
        let unrelated = Node(identifier: id, type: .staticText, frame: message.frame)
        XCTAssertFalse(ChatViewportEvidence(window: window, elements: chrome + [unrelated])
            .fullyReadable(identifier: id), "A matching label outside the thread is not message evidence")
        let nonMessage = Node(identifier: "chat.sender.profile.fixture-39", label: "😊", type: .staticText,
            frame: message.frame, inMessageThread: true)
        XCTAssertFalse(ChatViewportEvidence(window: window, elements: chrome + [nonMessage])
            .fullyReadable(label: "😊"), "A reaction label on a non-message node cannot prove that a message was sent")

        // A real old message must remain visible. Merely failing to find the
        // newest label (or showing a blank viewport) is not proof of history.
        let hiddenReply = Node(identifier: "chat.message.text.reply", label: "Fixture reply", type: .staticText,
            frame: CGRect(x: 68, y: -100, width: 100, height: 40), inMessageThread: true)
        XCTAssertTrue(ChatViewportEvidence(window: window, elements: chrome + [message, hiddenReply])
            .readsHistory(hiding: "Fixture reply"))
        XCTAssertFalse(ChatViewportEvidence(window: window, elements: chrome + [hiddenReply])
            .readsHistory(hiding: "Fixture reply"))
        let partiallyVisibleReply = Node(identifier: "chat.message.text.reply", label: "Fixture reply", type: .staticText,
            frame: CGRect(x: 68, y: 400, width: 100, height: 40), inMessageThread: true)
        XCTAssertFalse(ChatViewportEvidence(window: window, elements: chrome + [message, partiallyVisibleReply])
            .readsHistory(hiding: "Fixture reply"), "Even a partially reappearing newest message violates history position")

        // Captured maximum-text history geometry: the reply stayed hidden,
        // but neither old label fitted after the keyboard reduced the viewport.
        let clippedHistory = [
            Node(identifier: "chat.message.text.fixture-37", type: .staticText,
                frame: CGRect(x: 68, y: 12.7, width: 280, height: 125.3), inMessageThread: true),
            Node(identifier: "chat.message.text.fixture-38", type: .staticText,
                frame: CGRect(x: 68, y: 280, width: 280, height: 125.3), inMessageThread: true),
        ]
        XCTAssertFalse(ChatViewportEvidence(window: window, elements: chrome + clippedHistory + [hiddenReply])
            .readsHistory(hiding: "Fixture reply"), "Even slight clipping cannot substitute for a fully readable old message")
    }

    func testChatViewportEvidenceRequiresRealKeyboardAbsenceAndRestoredNavigation() {
        typealias Node = ChatViewportEvidence.Element
        let window = CGRect(x: 0, y: 0, width: 402, height: 874)
        let dismissed: [Node] = [
            Node(identifier: "chat.thread.messages", type: .scrollView,
                frame: CGRect(x: 0, y: 237, width: 402, height: 550)),
            Node(identifier: "chat.quickEmojiRow", type: .scrollView,
                frame: CGRect(x: 0, y: 650, width: 402, height: 48)),
            Node(identifier: "chat.composer.input", type: .textField,
                frame: CGRect(x: 20, y: 710, width: 280, height: 48)),
            Node(identifier: "chat.composer.send", type: .button,
                frame: CGRect(x: 310, y: 710, width: 80, height: 48)),
            Node(identifier: "shell.tab.chat", type: .button,
                frame: CGRect(x: 80, y: 785, width: 60, height: 60)),
            Node(identifier: "chatHub.source.chats", type: .button,
                frame: CGRect(x: 20, y: 80, width: 180, height: 48)),
        ]
        XCTAssertTrue(ChatViewportEvidence(window: window, elements: dismissed).keyboardDismissed)
        let visibleKeyboard = Node(identifier: "", type: .keyboard,
            frame: CGRect(x: 0, y: 583, width: 402, height: 233))
        XCTAssertFalse(ChatViewportEvidence(window: window, elements: dismissed + [visibleKeyboard]).keyboardDismissed,
            "Navigation alone cannot prove keyboard dismissal")
        let offscreenKeyboard = Node(identifier: "", type: .keyboard,
            frame: CGRect(x: 0, y: 874, width: 402, height: 233))
        XCTAssertTrue(ChatViewportEvidence(window: window, elements: dismissed + [offscreenKeyboard]).keyboardDismissed,
            "An offscreen stale keyboard node does not cover the conversation")
        let zeroAreaKeyboard = Node(identifier: "", type: .keyboard, frame: .zero)
        XCTAssertTrue(ChatViewportEvidence(window: window, elements: dismissed + [zeroAreaKeyboard]).keyboardDismissed)
        for unknownFrame in [CGRect.null, .infinite, CGRect(x: CGFloat.nan, y: 583, width: 402, height: 233)] {
            let unknownKeyboard = Node(identifier: "", type: .keyboard, frame: unknownFrame)
            let evidence = ChatViewportEvidence(window: window, elements: dismissed + [unknownKeyboard])
            XCTAssertFalse(evidence.keyboardDismissed, "Unknown keyboard geometry is not proof of dismissal")
            XCTAssertNil(evidence.readableViewport, "Unknown keyboard coverage cannot prove readable content")
        }
        XCTAssertFalse(ChatViewportEvidence(window: window,
            elements: dismissed.filter { $0.identifier != "shell.tab.chat" }).keyboardDismissed,
            "A missing keyboard alone cannot prove that navigation was restored")
    }

    func testKeyboardEntryEvidenceRequiresTheNativeHeaderAndReadableFixture() {
        typealias Node = ChatViewportEvidence.Element
        let window = CGRect(x: 0, y: 0, width: 402, height: 874)
        // Captured native entry geometry from CI: this header has Back to Map,
        // source selection and channels. The retired Events shortcut is absent.
        let nodes: [Node] = [
            Node(identifier: "chatHub.opaqueScreen", type: .other, frame: CGRect(x: 0, y: 0, width: 402, height: 768)),
            Node(identifier: "shell.tab.chat", type: .button, frame: CGRect(x: 85.3, y: 776, width: 77, height: 56), selected: true),
            Node(identifier: "chatHub.source.chats", type: .button, frame: CGRect(x: 20, y: 82, width: 181, height: 48), selected: true),
            Node(identifier: "chatHub.source.driver", type: .button, frame: CGRect(x: 201, y: 82, width: 181, height: 48)),
            Node(identifier: "chatHub.channel.0", type: .button, frame: CGRect(x: 68, y: 162, width: 105.3, height: 63.3), selected: true),
            Node(identifier: "chatHub.backToMap", type: .button, frame: CGRect(x: 8, y: 169.7, width: 48, height: 48)),
            Node(identifier: "chat.thread.messages", type: .scrollView, frame: CGRect(x: 0, y: 237.7, width: 402, height: 530.3)),
            Node(identifier: "chat.quickEmojiRow", type: .scrollView, frame: CGRect(x: 0, y: 642, width: 402, height: 48)),
            Node(identifier: "chat.quickEmoji.happy", type: .button, frame: CGRect(x: 8, y: 642, width: 48, height: 48)),
            Node(identifier: "chat.composer.input", type: .textField, frame: CGRect(x: 20, y: 718, width: 277.7, height: 22)),
            Node(identifier: "chat.composer.send", type: .button, frame: CGRect(x: 317.7, y: 698, width: 76.3, height: 62)),
            Node(identifier: "chat.message.text.fixture-39", type: .staticText,
                frame: CGRect(x: 68, y: 595, width: 150, height: 20.3), inMessageThread: true),
        ]
        XCTAssertTrue(ChatViewportEvidence(window: window, elements: nodes).keyboardFixtureReady,
            "The actual native header must be accepted without a retired Events shortcut")
        for missing in ["chatHub.opaqueScreen", "chatHub.source.driver", "chatHub.backToMap",
                        "chat.thread.messages", "chat.composer.input", "chat.message.text.fixture-39"] {
            XCTAssertFalse(ChatViewportEvidence(window: window,
                elements: nodes.filter { $0.identifier != missing }).keyboardFixtureReady,
                "Entry needs the actual Chat fixture, not a selected tab or recovery screen alone")
        }
        for unselected in ["shell.tab.chat", "chatHub.source.chats", "chatHub.channel.0"] {
            let wrongSelection = nodes.map { node -> Node in
                var node = node
                if node.identifier == unselected { node.selected = false }
                return node
            }
            XCTAssertFalse(ChatViewportEvidence(window: window, elements: wrongSelection).keyboardFixtureReady)
        }
        let keyboard = Node(identifier: "", type: .keyboard, frame: CGRect(x: 0, y: 583, width: 402, height: 233))
        XCTAssertFalse(ChatViewportEvidence(window: window, elements: nodes + [keyboard]).keyboardFixtureReady,
            "The initial fixture must be settled before focusing the composer")
    }

    func testCommunityComposerStaysVisibleWithKeyboard() throws {
        for largeText in [false, true] {
            // Navigation has its own physical Map → Chat acceptance coverage.
            // This contract starts in an explicitly guarded config-less fixture.
            let app = launch(language: "sv", largeText: largeText, theme: "Dark",
                chatFixture: true, chatKeyboardFixture: true)
            _ = try requireChatEvidence(in: app, name: "chat-keyboard-entry-failure",
                message: "The keyboard fixture must start in the selected Chat thread with readable content") {
                $0.keyboardFixtureReady
            }
            XCTAssertTrue(app.buttons["chat.quickEmoji.happy"].isEnabled,
                "Quick reactions must work with an empty draft")
            // SwiftUI's vertical TextField may expose a measuring TextField
            // as well as the real TextView. Require a tappable editable widget.
            let input = composerInput(in: app)
            XCTAssertTrue(input.waitForExistence(timeout: 5))
            if !input.isHittable {
                chatProof(app, name: "composer-not-hittable", tree: true)
                print("CHAT_COMPOSER_GEOMETRY input=\(input.frame) footer=\(app.buttons["shell.tab.chat"].frame) screen=\(app.frame)")
            }
            XCTAssertTrue(input.isHittable)
            XCTAssertLessThanOrEqual(input.frame.maxY, app.buttons["shell.tab.chat"].frame.minY)
            XCTAssertTrue(focusComposerKeyboard(in: app), "The composer must open the software keyboard")
            let writing = try requireChatEvidence(in: app, name: "chat-keyboard-latest-failure",
                message: "Resizing for the keyboard must keep the latest message fully readable") {
                $0.keyboardPresented && $0.fullyReadable(identifier: "chat.message.text.fixture-39")
            }
            // Require usable conversation space, not merely a visible composer.
            XCTAssertGreaterThan(try XCTUnwrap(writing.readableViewport).height, 200)
            let emojiRow = app.scrollViews["chat.quickEmojiRow"]
            // SwiftUI can replace the editor's native accessibility element.
            // Keep typing into the focused responder through the application.
            app.typeText("Fixture reply")
            assertComposerDraft("Fixture reply", present: true, in: app)
            let send = app.buttons["chat.composer.send"]
            XCTAssertTrue(send.isHittable)
            let typed = try ChatViewportEvidence(capturing: app)
            XCTAssertTrue(typed.keyboardPresented && typed.fullyReadable(identifier: "chat.message.text.fixture-39"),
                "Typing must preserve the latest message and keep Send above the keyboard")
            app.buttons["chat.quickEmoji.happy"].tap()
            _ = try requireChatEvidence(in: app, name: "chat-happy-reaction-failure", timeout: 5,
                message: "Quick reaction must send a readable message while the keyboard stays open") {
                $0.keyboardPresented && $0.fullyReadable(label: "😊")
            }
            assertComposerDraft("Fixture reply", present: true, in: app)
            emojiRow.swipeLeft()
            XCTAssertTrue(try ChatViewportEvidence(capturing: app).keyboardPresented,
                "Browsing quick reactions must keep the keyboard open")
            let crownButton = app.buttons["chat.quickEmoji.crown"]
            XCTAssertTrue(crownButton.isHittable, "The horizontal row must expose Android's final crown reaction")
            crownButton.tap()
            _ = try requireChatEvidence(in: app, name: "chat-crown-reaction-failure", timeout: 5,
                message: "The final reaction must send a readable crown message with the keyboard open") {
                $0.keyboardPresented && $0.fullyReadable(label: "👑")
            }
            assertComposerDraft("Fixture reply", present: true, in: app)
            chatProof(app, name: largeText ? "chat-writing-sv-accessibility" : "chat-writing-sv")
            app.buttons["chat.keyboard.dismiss"].tap()
            _ = try requireChatEvidence(in: app, name: "chat-first-dismiss-failure", timeout: 5,
                message: "Dismiss must remove the software keyboard and restore navigation") { $0.keyboardDismissed }
            assertComposerDraft("Fixture reply", present: true, in: app)
            // Dismissal can replace SwiftUI's native editor. Re-resolve focus
            // with the same bounded setup used on entry; start at the editing
            // surface for accessibility layouts, then use fresh AX activation.
            XCTAssertTrue(focusComposerKeyboard(in: app, centered: true),
                "The composer must regain software-keyboard focus after dismissal")
            _ = try requireChatEvidence(in: app, name: "chat-reopen-failure", timeout: 5,
                message: "The composer must reopen the real keyboard with navigation hidden") { $0.keyboardPresented }
            assertComposerDraft("Fixture reply", present: true, in: app)
            // Reopening the vertical editor replaces native AX geometry. A CI
            // failure showed the default Send activation selecting draft text
            // instead. Resolve the visible button again and tap its center;
            // the sent-message and cleared-draft assertions remain mandatory.
            let reopenedSend = app.buttons["chat.composer.send"]
            XCTAssertTrue(reopenedSend.isEnabled)
            XCTAssertTrue(reopenedSend.isHittable)
            print("CHAT_COMPOSER_SEND frame=\(reopenedSend.frame) editor=\(composerInput(in: app).frame)")
            reopenedSend.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            _ = try requireChatEvidence(in: app, name: "chat-sent-reply-failure", timeout: 5,
                message: "Send must produce a fully readable reply in the actual conversation") {
                $0.fullyReadable(label: "Fixture reply")
            }
            assertComposerDraft("Fixture reply", present: false, in: app)
            // Keyboard resizing must also respect a deliberate history read.
            // Clearing SwiftUI's vertical editor can already close the keyboard.
            // Dismiss it if needed, then require the same keyboard-free history
            // starting state before exercising the next keyboard transition.
            let afterSend = try ChatViewportEvidence(capturing: app)
            if afterSend.visible("chat.keyboard.dismiss") { app.buttons["chat.keyboard.dismiss"].tap() }
            _ = try requireChatEvidence(in: app, name: "chat-history-dismiss-failure",
                message: "The history-read starting state must have no keyboard and restored navigation") {
                $0.keyboardDismissed
            }
            // Two inertial swipes can leave every old label at a viewport edge
            // at maximum text size. Prepare a real old row near the top before
            // focusing; the final assertion still requires that SAME full row.
            let historyAnchor = try prepareHistoryForKeyboard(in: app,
                keyboardViewportHeight: XCTUnwrap(writing.readableViewport).height)
            let history = try ChatViewportEvidence(capturing: app)
            XCTAssertTrue(history.keyboardDismissed && history.fullyReadable(identifier: historyAnchor) &&
                history.readsHistory(hiding: "Fixture reply"),
                "Reading older history must show older messages and move the sent reply out of view")
            XCTAssertTrue(focusComposerKeyboard(in: app),
                "The history-read transition must focus the real composer")
            _ = try requireChatEvidence(in: app, name: "chat-history-keyboard-failure", timeout: 5,
                message: "Opening the keyboard must preserve older history without revealing the sent reply") {
                $0.keyboardPresented && $0.fullyReadable(identifier: historyAnchor) &&
                    $0.readsHistory(hiding: "Fixture reply")
            }
            app.terminate()
        }
    }

    func testSearchSelectionOffersExplicitNavigationAndKeepsTheMap() {
        for largeText in [false, true] {
            let app = launch(language: "sv", largeText: largeText,
                theme: largeText ? "Dark" : "Light", placeSearchFixture: true)
            let map = app.staticTexts["shell.mapPlaceholder"]
            let identity = map.value as? String
            let mapFrame = map.frame
            app.buttons["shell.search"].tap()
            if largeText {
                let hide = app.buttons["addressSearch.keyboard.dismiss"]
                XCTAssertTrue(hide.waitForExistence(timeout: 5))
                hide.tap()
                let hidden = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"),
                    object: app.keyboards.firstMatch)
                XCTAssertEqual(XCTWaiter.wait(for: [hidden], timeout: 5), .completed)
            }
            let saved = app.buttons["addressSearch.saved.home"]
            XCTAssertTrue(saved.waitForExistence(timeout: 5))
            saved.tap()
            let name = app.staticTexts["place.navigation.name"]
            XCTAssertTrue(name.waitForExistence(timeout: 5))
            XCTAssertEqual(name.label, "Göteborg Centralstation")
            XCTAssertFalse(app.staticTexts["place.fixture.openedURL"].exists,
                "Selecting a result must not start navigation automatically")
            XCTAssertEqual(map.frame.height, mapFrame.height, accuracy: 1)
            XCTAssertEqual(map.value as? String, identity)
            app.buttons["map.reading.close"].tap()

            app.buttons["shell.search"].tap()
            let query = app.textFields["addressSearch.query"]
            XCTAssertTrue(query.waitForExistence(timeout: 5))
            query.tap()
            query.typeText(largeText ? "station\n" : "station")
            if largeText {
                let hidden = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"),
                    object: app.keyboards.firstMatch)
                XCTAssertEqual(XCTWaiter.wait(for: [hidden], timeout: 5), .completed)
            }
            let result = app.buttons["addressSearch.result.fixture-varberg"]
            let results = element("addressSearch.results", in: app)
            XCTAssertTrue(results.waitForExistence(timeout: 10))
            // List virtualizes large offscreen rows. Scroll the actual list
            // before requiring the second row's accessibility node to exist.
            for _ in 0..<8 {
                if result.exists && result.isHittable && !result.frame.isInfinite { break }
                results.swipeUp()
            }
            if !result.exists || !result.isHittable { chatProof(app, name: "search-result-unreachable", tree: true) }
            XCTAssertTrue(result.exists)
            XCTAssertTrue(result.isHittable)
            result.tap()
            XCTAssertTrue(name.waitForExistence(timeout: 5))
            XCTAssertEqual(name.label, "Varberg station")
            XCTAssertFalse(query.exists)
            let keyboardGone = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "exists == false"), object: app.keyboards.firstMatch)
            XCTAssertEqual(XCTWaiter.wait(for: [keyboardGone], timeout: 5), .completed)
            let start = app.buttons["place.navigation.start"]
            reveal(start, in: app.scrollViews["map.reading.content"], minimumHeight: 48)
            XCTAssertTrue(app.buttons["map.reading.close"].isHittable)
            XCTAssertLessThanOrEqual(start.frame.maxY, app.buttons["shell.tab.map"].frame.minY)
            chatProof(app, name: largeText ? "search-navigation-sv-accessibility" : "search-navigation-sv")
            start.tap()
            let guidedDestination = app.staticTexts["navigation.fixture.destination"]
            XCTAssertTrue(guidedDestination.waitForExistence(timeout: 10))
            XCTAssertEqual(guidedDestination.label, "In-app guidance: Varberg station")
            XCTAssertFalse(app.staticTexts["place.fixture.openedURL"].exists,
                "Navigate must never hand off to the phone's Maps app")
            chatProof(app, name: largeText ? "in-app-navigation-sv-accessibility" : "in-app-navigation-sv")
            app.buttons["navigation.fixture.stop"].tap()
            XCTAssertTrue(name.waitForExistence(timeout: 5))
            app.buttons["shell.tab.chat"].tap()
            assertSelected(app.buttons["shell.tab.chat"])
            app.buttons["shell.tab.map"].tap()
            assertSelected(app.buttons["shell.tab.map"])
            XCTAssertFalse(name.exists, "Returning to the map must not reopen the old destination")
            XCTAssertEqual(map.value as? String, identity)
            app.terminate()
        }
    }

    func testInAppRouteFailureCanBeDismissedBackToTheDestination() {
        let app = launch(language: "en", placeSearchFixture: true, rejectMaps: true)
        app.buttons["shell.search"].tap()
        let saved = app.buttons["addressSearch.saved.home"]
        XCTAssertTrue(saved.waitForExistence(timeout: 5))
        saved.tap()
        let start = app.buttons["place.navigation.start"]
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        start.tap()
        XCTAssertTrue(app.staticTexts["Could not calculate a route. Check your connection and try again."].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Try again"].isHittable)
        XCTAssertFalse(app.staticTexts["place.fixture.openedURL"].exists)
        app.buttons["navigation.cancel"].tap()
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        XCTAssertTrue(start.isHittable)
        XCTAssertEqual(app.staticTexts["place.navigation.name"].label, "Göteborg Centralstation")
        app.buttons["map.reading.close"].tap()
        XCTAssertTrue(start.wait(for: \.exists, toEqual: false, timeout: 2),
            "Closing must remove the destination after its bounded fade")
        XCTAssertTrue(app.buttons["shell.search"].isHittable)
        app.terminate()
    }

    func testInAppNavigationPreservesTheLiveSessionAndRecordedRoute() {
        let app = launch(language: "en", placeSearchFixture: true, liveFixture: true)
        let bar = app.buttons["map.session.bar"]
        let recordingReady = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            let fields = (bar.value as? String ?? "").components(separatedBy: "|")
            return fields.count == 4 && (Int(fields[3]) ?? 0) >= 3
        }, object: bar)
        XCTAssertEqual(XCTWaiter.wait(for: [recordingReady], timeout: 15), .completed)
        let before = (bar.value as? String ?? "").components(separatedBy: "|")
        app.buttons["shell.search"].tap()
        let place = app.buttons["addressSearch.saved.home"]
        XCTAssertTrue(place.waitForExistence(timeout: 5)); place.tap()
        app.buttons["place.navigation.start"].tap()
        let end = app.buttons["navigation.fixture.stop"]
        XCTAssertTrue(end.waitForExistence(timeout: 10))
        XCTAssertFalse(bar.exists && bar.isHittable, "Guidance must cover the footer and its controls")
        chatProof(app, name: "in-app-navigation-keeps-live-recording")
        end.tap()
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        let after = (bar.value as? String ?? "").components(separatedBy: "|")
        XCTAssertEqual(Array(before.prefix(3)), Array(after.prefix(3)),
            "Guidance must preserve session, start time and recording coordinator identity")
        XCTAssertEqual(after.count, 4)
        if before.count == 4 && after.count == 4 {
            XCTAssertGreaterThanOrEqual(Int(after[3]) ?? 0, Int(before[3]) ?? 0,
                "Opening and closing guidance must not reset the recorded points")
        }
        XCTAssertTrue(app.buttons["shell.tab.create"].isHittable)
        app.terminate()
    }

    func testConvoyDockOrderControlsAndChatMatchAndroid() {
        for (language, largeText, theme) in [("sv", false, "Light"), ("en", true, "Dark")] {
            let app = launch(language: language, largeText: largeText, theme: theme,
                liveFixture: true, convoyDockFixture: true)
            let live = app.buttons["map.session.bar"]
            let keys = ["members", "focus", "chat", "invite", "exit"]
            let controls = keys.map { app.buttons["convoy.bar.\($0)"] }
            for control in controls { XCTAssertTrue(control.waitForExistence(timeout: 15)) }
            let frames = controls.map(\.frame)
            for (index, frame) in frames.enumerated() {
                // AX frame subtraction can represent 48pt as 47.999999999999986.
                // Allow only floating-point noise, not a smaller touch target.
                XCTAssertGreaterThanOrEqual(frame.width, 48 - 0.000001)
                XCTAssertGreaterThanOrEqual(frame.height, 48 - 0.000001)
                XCTAssertGreaterThanOrEqual(frame.minY, live.frame.maxY + 3)
                XCTAssertLessThanOrEqual(frame.maxY, app.buttons["shell.tab.create"].frame.minY)
                XCTAssertTrue(app.frame.contains(frame))
                if index > 0 {
                    XCTAssertLessThanOrEqual(frames[index - 1].maxX, frame.minX + 1)
                    XCTAssertEqual(frame.midY, frames[0].midY, accuracy: 1)
                }
            }
            XCTAssertTrue(controls[0].staticTexts["3"].exists, "Keep the numeric member count at large text sizes")
            if !largeText { XCTAssertEqual(frames[0].height, 48, accuracy: 1) }
            let focusLabel = controls[1].label
            controls[1].tap()
            XCTAssertNotEqual(controls[1].label, focusLabel)
            controls[1].tap()
            XCTAssertEqual(controls[1].label, focusLabel)
            let unread = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", "9"), object: controls[2])
            XCTAssertEqual(XCTWaiter.wait(for: [unread], timeout: 10), .completed)
            chatProof(app, name: "convoy-dock-\(language)-\(theme)")

            controls[0].tap()
            XCTAssertTrue(app.staticTexts["Convoy driver 1"].waitForExistence(timeout: 10))
            dismissSheet(app, title: language == "sv" ? "I den här konvojen" : "In this convoy")
            controls[2].tap()
            XCTAssertTrue(app.navigationBars["Dock test convoy"].waitForExistence(timeout: 10))
            XCTAssertTrue(app.staticTexts["Message for fixture-convoy"].waitForExistence(timeout: 10),
                "The dock must open the active convoy directly")
            dismissSheet(app, title: "Dock test convoy")
            let read = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@",
                language == "sv" ? "Konvojchatt" : "Convoy chat"), object: controls[2])
            XCTAssertEqual(XCTWaiter.wait(for: [read], timeout: 10), .completed)
            controls[4].tap()
            XCTAssertTrue(app.buttons[language == "sv" ? "Lämna konvojen" : "Leave the convoy"].waitForExistence(timeout: 5))
            XCTAssertTrue(app.buttons[language == "sv" ? "Avsluta för alla" : "End for everyone"].exists)
            let cancel = app.buttons[language == "sv" ? "Avbryt" : "Cancel"]
            if cancel.exists {
                cancel.tap()
            } else {
                // Native confirmation popovers omit the cancel row: tapping
                // outside dismisses them without invoking a convoy action.
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.2)).tap()
            }
            let leave = app.buttons[language == "sv" ? "Lämna konvojen" : "Leave the convoy"]
            let dismissed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: leave)
            XCTAssertEqual(XCTWaiter.wait(for: [dismissed], timeout: 5), .completed)
            XCTAssertTrue(live.exists)
            XCTAssertTrue(controls[4].isHittable)
            app.terminate()
        }
    }

    func testChatBackLiveMetricsProfileAndStopMatchAndroid() {
        for largeText in [false, true] {
            let app = launch(language: "en", largeText: largeText,
                theme: largeText ? "Dark" : "Light", chatFixture: !largeText, liveFixture: true,
                mapGestureFixture: true)
            let map = app.staticTexts["shell.mapPlaceholder"]
            let identity = map.value as? String
            let bar = app.buttons["map.session.bar"]
            XCTAssertTrue(bar.waitForExistence(timeout: 15))
            assertMapReceivesGestures(app)
            let initialVisit = openNearbyMarkerWithPhysicalTap(app, stage: "before-chat")
            app.buttons["map.reading.close"].tap()
            XCTAssertTrue(initialVisit.wait(for: \.exists, toEqual: false, timeout: 5),
                "The initial nearby card must close before opening Chat")
            let speedReady = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", "36 km/h"), object: bar)
            XCTAssertEqual(XCTWaiter.wait(for: [speedReady], timeout: 10), .completed)
            let stop = app.buttons["shell.tab.create"]
            XCTAssertEqual(stop.label, "Stop sharing")
            XCTAssertEqual(stop.staticTexts.count, 0, "The Stop disc must contain only its icon")
            XCTAssertLessThanOrEqual(bar.frame.maxY, stop.frame.minY)
            XCTAssertFalse(app.staticTexts["Live location active"].exists)
            XCTAssertFalse(app.buttons["map.session.hide"].exists)
            chatProof(app, name: largeText ? "live-session-bar-en-accessibility" : "live-session-bar-en")

            app.buttons["shell.tab.chat"].tap()
            let chats = app.buttons["chatHub.source.chats"]
            let back = app.buttons["chatHub.backToMap"]
            let community = app.buttons["chatHub.channel.0"]
            XCTAssertTrue(chats.waitForExistence(timeout: 10))
            XCTAssertTrue(back.waitForExistence(timeout: 5))
            XCTAssertTrue(back.isHittable)
            XCTAssertLessThanOrEqual(back.frame.maxX, community.frame.minX)
            XCTAssertLessThan(chats.frame.minY, 140, "The source selector belongs at the top without a Chat title")
            XCTAssertFalse(app.navigationBars["Chat"].exists)
            XCTAssertFalse(app.buttons["chatHub.events"].exists)
            chatProof(app, name: largeText ? "chat-header-en-accessibility" : "chat-header-en")

            if !largeText {
                let avatar = app.buttons["chat.sender.profile.fixture-39"]
                XCTAssertTrue(avatar.wait(for: \.isHittable, toEqual: true, timeout: 10))
                avatar.tap()
                XCTAssertTrue(element("memberProfile.screen", in: app).waitForExistence(timeout: 10))
                app.buttons["Back"].firstMatch.tap()
                XCTAssertTrue(avatar.wait(for: \.isHittable, toEqual: true, timeout: 10))
            }

            // Android's fourth chat destination is Club. Notifications is
            // reached from Profile, never a chat channel.
            let club = app.buttons["chatHub.channel.3"]
            let channels = element("chatHub.channels", in: app)
            for _ in 0..<4 {
                let bounds = channels.frame.intersection(app.frame)
                if club.exists, !club.frame.isEmpty, bounds.contains(club.frame) { break }
                channels.swipeLeft()
            }
            XCTAssertTrue(club.isHittable)
            XCTAssertEqual(club.label, "Club")
            club.tap()
            XCTAssertTrue(element("clubChat.screen", in: app).waitForExistence(timeout: 10))
            XCTAssertTrue(app.staticTexts["Join a club in Social → Club to chat. Chat requires a verified connection."].exists)
            XCTAssertFalse(app.buttons["notifications.settings"].exists)
            XCTAssertFalse(app.navigationBars["Chat"].exists)
            chatProof(app, name: largeText ? "chat-club-en-accessibility" : "chat-club-en")
            XCTAssertTrue(back.isHittable)
            back.tap()
            assertSelected(app.buttons["shell.tab.map"])
            XCTAssertEqual(map.value as? String, identity)
            XCTAssertTrue(bar.isHittable, "Back must not stop the session")

            let visit = openNearbyMarkerWithPhysicalTap(app, stage: "after-chat")
            let visitReady = visit.waitForExistence(timeout: 10)
            if !visitReady { chatProof(app, name: "live-profile-card-missing-after-chat", tree: true) }
            XCTAssertTrue(visitReady, "The nearby marker must open its profile card after returning from Chat")
            reveal(visit, in: app.scrollViews["map.reading.content"], minimumHeight: 48)
            XCTAssertTrue(visit.isHittable)
            XCTAssertLessThanOrEqual(visit.frame.maxY, app.buttons["shell.tab.map"].frame.minY)
            chatProof(app, name: largeText ? "live-profile-card-en-accessibility" : "live-profile-card-en")
            visit.tap()
            XCTAssertTrue(element("memberProfile.screen", in: app).waitForExistence(timeout: 10))
            app.buttons["Back"].firstMatch.tap()
            XCTAssertTrue(bar.waitForExistence(timeout: 10))
            stop.tap()
            assertLiveStopPanel(app, language: "en")
            chatProof(app, name: largeText ? "live-stop-panel-en-accessibility" : "live-stop-panel-en")
            app.buttons["map.session.stop"].tap()
            let stopped = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: bar)
            XCTAssertEqual(XCTWaiter.wait(for: [stopped], timeout: 10), .completed)
            XCTAssertEqual(stop.label, "Create")
            XCTAssertEqual(stop.staticTexts.count, 0, "The restored plus disc must contain only its icon")
            XCTAssertFalse(app.buttons["shell.postDriveHistory"].exists,
                "Saved drives belong under Profile, not in the map dock after stopping")
            XCTAssertEqual(map.value as? String, identity)
            assertDriveSavedWithoutPrompt(app)
            chatProof(app, name: largeText ? "map-after-stop-en-accessibility" : "map-after-stop-en")

            if !largeText {
                stop.tap()
                let start = app.buttons["shell.createChooser.single"]
                XCTAssertTrue(start.wait(for: \.isHittable, toEqual: true, timeout: 5))
                start.tap()
                XCTAssertTrue(bar.waitForExistence(timeout: 5), "Metrics must appear before the delayed response")
                XCTAssertFalse(bar.isEnabled, "Session management is available after confirmation")
                XCTAssertTrue(bar.wait(for: \.isEnabled, toEqual: true, timeout: 15))
            }
            app.terminate()
        }
    }

    func testSwedishLiveStopPanelCanBeDismissedAndSavesWithoutAnotherDialog() {
        for largeText in [false, true] {
            let app = launch(language: "sv", largeText: largeText,
                theme: largeText ? "Dark" : "Light", liveFixture: true)
            let bar = app.buttons["map.session.bar"]
            let stop = app.buttons["shell.tab.create"]
            let identity = app.staticTexts["shell.mapPlaceholder"].value as? String
            stop.tap()
            assertLiveStopPanel(app, language: "sv")
            chatProof(app, name: largeText ? "live-stop-panel-sv-accessibility" : "live-stop-panel-sv")

            app.buttons["map.reading.close"].tap()
            XCTAssertTrue(app.buttons["map.session.stop"].wait(for: \.exists, toEqual: false, timeout: 2),
                "Closing must remove the Stop panel after its bounded fade")
            XCTAssertTrue(bar.isHittable, "Closing the panel must leave the live session running")
            XCTAssertFalse(element("map.fixture.savedDrive", in: app).exists)

            stop.tap()
            assertLiveStopPanel(app, language: "sv")
            app.buttons["shell.tab.chat"].tap()
            app.buttons["shell.tab.map"].tap()
            XCTAssertFalse(app.buttons["map.session.stop"].exists,
                "Leaving Map must dismiss the Stop panel without stopping sharing")
            XCTAssertTrue(bar.wait(for: \.isHittable, toEqual: true, timeout: 5))

            app.buttons["shell.search"].tap()
            let query = app.textFields["addressSearch.query"]
            XCTAssertTrue(query.waitForExistence(timeout: 5))
            let hideKeyboard = app.buttons["addressSearch.keyboard.dismiss"]
            XCTAssertTrue(hideKeyboard.waitForExistence(timeout: 5))
            hideKeyboard.tap()
            XCTAssertTrue(app.keyboards.firstMatch.wait(for: \.exists, toEqual: false, timeout: 5))
            XCTAssertTrue(query.exists, "The search overlay stays open after hiding its keyboard")
            XCTAssertTrue(stop.isHittable)
            stop.tap()
            XCTAssertTrue(query.wait(for: \.exists, toEqual: false, timeout: 5),
                "Stop must close address search before opening the docked panel")
            assertLiveStopPanel(app, language: "sv")
            app.buttons["map.session.stop"].tap()
            assertDriveSavedWithoutPrompt(app)
            XCTAssertFalse(bar.exists)
            XCTAssertFalse(app.buttons["map.session.stop"].exists)
            XCTAssertEqual(app.staticTexts["shell.mapPlaceholder"].value as? String, identity)
            XCTAssertTrue(stop.isHittable)
            app.terminate()
        }
    }

    private func assertLiveStopPanel(_ app: XCUIApplication, language: String) {
        let panel = element("map.reading.panel", in: app)
        XCTAssertTrue(panel.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts[language == "sv" ? "Liveplats" : "Live location"].exists)
        XCTAssertTrue(app.staticTexts[language == "sv" ? "Liveposition aktiv" : "Live location active"].exists)
        let stop = app.buttons["map.session.stop"]
        let stopExists = stop.waitForExistence(timeout: 5)
        if !stopExists { chatProof(app, name: "live-stop-button-missing-\(language)", tree: true) }
        XCTAssertTrue(stopExists, "The Stop button must retain its own accessibility identifier")
        reveal(stop, in: app.scrollViews["map.reading.content"], minimumHeight: 48)
        if !stop.isHittable { chatProof(app, name: "live-stop-button-obscured-\(language)", tree: true) }
        XCTAssertTrue(stop.isHittable)
        XCTAssertEqual(stop.label, language == "sv" ? "Stoppa delning" : "Stop sharing")
        XCTAssertGreaterThanOrEqual(stop.frame.height, 48)
        XCTAssertLessThanOrEqual(panel.frame.maxY, app.buttons["map.session.bar"].frame.minY + 1)
        XCTAssertGreaterThan(panel.frame.maxY, app.frame.midY, "The Stop panel belongs at the bottom of Map")
        XCTAssertLessThanOrEqual(panel.frame.minX, 1)
        XCTAssertGreaterThanOrEqual(panel.frame.maxX, app.frame.width - 1)
        XCTAssertTrue(app.buttons["shell.tab.map"].isHittable, "The dock must leave primary navigation available")
        XCTAssertTrue(app.buttons["map.reading.close"].isHittable)
        XCTAssertFalse(app.buttons["map.session.hide"].exists)
        XCTAssertEqual(app.sheets.count, 0, "Stop uses the map dock, not a modal confirmation")
        XCTAssertEqual(app.alerts.count, 0)
    }

    private func assertDriveSavedWithoutPrompt(_ app: XCUIApplication) {
        let saved = element("map.fixture.savedDrive", in: app)
        XCTAssertTrue(saved.waitForExistence(timeout: 10), "Stopping must auto-save and keep the recorded drive")
        XCTAssertEqual(saved.value as? String, "fixture-saved-drive")
        XCTAssertEqual(app.sheets.count, 0, "A successful save must not present a summary sheet")
        XCTAssertEqual(app.alerts.count, 0)
    }

    func testSocialAndGarageDragHandlesReturnToTheRetainedMap() {
        for largeText in [false, true] {
            let app = launch(language: "sv", largeText: largeText, theme: largeText ? "Dark" : "Light")
            let identity = app.staticTexts["shell.mapPlaceholder"].value as? String
            XCTAssertNotNil(identity)
            for tab in ["social", "garage"] {
                app.buttons["shell.tab.\(tab)"].tap()
                let handle = element("shell.panel.dragHandle", in: app)
                let handleReady = handle.waitForExistence(timeout: 5)
                if !handleReady { chatProof(app, name: "panel-handle-missing-\(tab)", tree: true) }
                XCTAssertTrue(handleReady)
                XCTAssertTrue(handle.isHittable)
                XCTAssertGreaterThanOrEqual(handle.frame.height + 0.001, 44)
                chatProof(app, name: "panel-\(tab)-\(largeText ? "accessibility" : "regular")")
                let start = handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85))
                start.press(forDuration: 0.1, thenDragTo: end)
                let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: handle)
                XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 5), .completed)
                assertSelected(app.buttons["shell.tab.map"])
                XCTAssertEqual(app.staticTexts["shell.mapPlaceholder"].value as? String, identity)
                XCTAssertTrue(app.buttons["shell.mapLayers"].isHittable)
            }
            app.terminate()
        }
    }

    func testCrownTilePaletteFollowsMapAppearanceOverride() {
        for theme in ["Light", "Dark"] {
            let app = launch(language: "sv", theme: theme, markerPoints: [CGPoint(x: -100, y: -100)])
            for (choice, expected) in [("day", "Day"), ("night", "Night")] {
                app.buttons["shell.mapLayers"].tap()
                let button = app.buttons["shell.layersAppearance.\(choice)"]
                reveal(button, in: app.scrollViews["shell.layers.content"], minimumHeight: 48)
                button.tap()
                assertSelected(button)
                dismissSheet(app, title: "Kartlager")
                let mode = app.staticTexts["map.fixture.crown-mode"]
                let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", expected), object: mode)
                XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 5), .completed)
                chatProof(app, name: "map-crowns-app-\(theme.lowercased())-map-\(choice)")
            }
            // Do not leak a manual map-mode override to subsequent smoke tests.
            app.buttons["shell.mapLayers"].tap()
            let system = app.buttons["shell.layersAppearance.system"]
            reveal(system, in: app.scrollViews["shell.layers.content"], minimumHeight: 48)
            system.tap()
            assertSelected(system)
            dismissSheet(app, title: "Kartlager")
            app.terminate()
        }
    }

    func testTrafficMarkersStayBelowMapControlsInBothThemes() {
        for theme in ["Light", "Dark"] {
            let baseline = launch(language: "sv", theme: theme)
            let controlIDs = ["shell.menu", "shell.mapLayers"]
            let points = controlIDs.map { id in
                let frame = baseline.buttons[id].frame
                return CGPoint(x: frame.midX, y: frame.midY)
            }
            baseline.terminate()
            let app = launch(language: "sv", theme: theme, markerPoints: points)
            XCTAssertTrue(app.buttons["map.fixture.covered.0"].exists)
            XCTAssertTrue(app.buttons["map.fixture.covered.1"].exists)
            chatProof(app, name: "map-controls-markers-\(theme.lowercased())")
            // These exact centres also contain tappable incident markers.
            // The controls must draw and receive touches above those markers.
            app.buttons["shell.menu"].tap()
            let settings = app.buttons["shell.settings"]
            XCTAssertTrue(settings.waitForExistence(timeout: 5))
            XCTAssertFalse(app.staticTexts["map.fixture.wrongTarget"].exists)
            settings.tap()
            XCTAssertTrue(app.navigationBars["Inställningar"].waitForExistence(timeout: 5))
            app.buttons["Tillbaka"].firstMatch.tap()
            app.buttons["shell.mapLayers"].tap()
            XCTAssertTrue(app.navigationBars["Kartlager"].waitForExistence(timeout: 5))
            XCTAssertFalse(app.staticTexts["map.fixture.wrongTarget"].exists)
            app.terminate()
        }
    }

    func testPinchingAcrossTrafficMarkersReachesMapAndSingleTapSelects() {
        let baseline = launch(language: "en")
        let screen = baseline.frame
        baseline.terminate()
        // Cover the middle of the map so both fingers can start on badges.
        let points = (-2...2).flatMap { row in
            (-3...3).map { column in
                CGPoint(x: screen.midX + CGFloat(column) * 44, y: screen.midY + CGFloat(row) * 44)
            }
        }
        let app = launch(language: "en", markerPoints: points, mapGestureFixture: true)
        let center = app.buttons["map.fixture.covered.17"]
        XCTAssertTrue(center.waitForExistence(timeout: 5))
        let zoom = app.staticTexts["shell.mapZoomProbe"]
        let selected = app.staticTexts["map.fixture.wrongTarget"]
        let field = app.descendants(matching: .any)["map.fixture.markerField"].firstMatch
        XCTAssertTrue(field.exists)
        XCTAssertEqual(field.frame.midX, screen.midX, accuracy: 1)
        XCTAssertEqual(field.frame.midY, screen.midY, accuracy: 1)
        XCTAssertEqual(field.frame.size, CGSize(width: 312, height: 224))
        field.pinch(withScale: 2, velocity: 1)
        XCTAssertTrue(zoom.wait(for: \.label, toEqual: "in", timeout: 5))
        XCTAssertFalse(selected.exists)
        field.pinch(withScale: 0.5, velocity: -1)
        XCTAssertTrue(zoom.wait(for: \.label, toEqual: "out", timeout: 5))
        XCTAssertFalse(selected.exists)
        center.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(selected.waitForExistence(timeout: 5))
    }

    func testMapBackdropRemainsVisibleAfterTabAndSettingsRoundTrip() {
        let app = launch(language: "en", mapGestureFixture: true)
        let placeholder = app.staticTexts["shell.mapPlaceholder"]
        XCTAssertTrue(placeholder.waitForExistence(timeout: 5))
        assertMapReceivesGestures(app)
        app.buttons["shell.tab.social"].tap()
        app.buttons["shell.tab.map"].tap()
        assertSelected(app.buttons["shell.tab.map"])
        assertMapReceivesGestures(app)
        openSettings(app)
        app.buttons["Back"].firstMatch.tap()
        XCTAssertTrue(placeholder.waitForExistence(timeout: 5))
        assertMapReceivesGestures(app)
    }

    private func assertMapReceivesGestures(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let map = app.staticTexts["shell.mapPlaceholder"]
        let probe = app.staticTexts["shell.mapGestureProbe"]
        XCTAssertTrue(probe.waitForExistence(timeout: 5), file: file, line: line)
        let counts = (probe.value as? String)?.split(separator: "|").compactMap { Int($0) } ?? []
        guard counts.count == 2 else {
            XCTFail("Map touch probe must expose tap and pan counts", file: file, line: line)
            return
        }
        print("MAP_GESTURE_PROBE labelHittable=\(map.isHittable) labelFrame=\(map.frame) before=\(counts)")
        // Use physical coordinates, not an AX activation action. A full-map
        // overlay that steals taps or pans must prevent these counters moving.
        let center = map.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        center.tap()
        let tapDelivered = NSPredicate(format: "value == %@", "\(counts[0] + 1)|\(counts[1])")
        let tapReady = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: tapDelivered, object: probe)], timeout: 5)
        if tapReady != .completed { chatProof(app, name: "map-tap-blocked", tree: true) }
        XCTAssertEqual(tapReady, .completed, "Blank map space must receive taps through marker and chrome layers", file: file, line: line)
        center.withOffset(CGVector(dx: -70, dy: 40)).press(forDuration: 0.05,
            thenDragTo: center.withOffset(CGVector(dx: 70, dy: 40)))
        let panDelivered = NSPredicate(format: "value == %@", "\(counts[0] + 1)|\(counts[1] + 1)")
        let panReady = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: panDelivered, object: probe)], timeout: 5)
        if panReady != .completed { chatProof(app, name: "map-pan-blocked", tree: true) }
        XCTAssertEqual(panReady, .completed, "Blank map space must receive drags through marker and chrome layers", file: file, line: line)
    }

    private func openNearbyMarkerWithPhysicalTap(
        _ app: XCUIApplication, stage: String, file: StaticString = #filePath, line: UInt = #line
    ) -> XCUIElement {
        let marker = app.buttons["map.fixture.liveSharer"]
        XCTAssertTrue(marker.waitForExistence(timeout: 10), file: file, line: line)
        XCTAssertTrue(marker.wait(for: \.isEnabled, toEqual: true, timeout: 10), file: file, line: line)
        let frame = marker.frame
        XCTAssertGreaterThanOrEqual(frame.width, 48 - 0.001, file: file, line: line)
        XCTAssertGreaterThanOrEqual(frame.height, 48 - 0.001, file: file, line: line)
        XCTAssertTrue(app.frame.contains(frame), "The nearby marker must be entirely onscreen", file: file, line: line)
        let probe = app.staticTexts["shell.mapGestureProbe"]
        XCTAssertTrue(probe.exists, file: file, line: line)
        let counts = probe.value as? String
        XCTAssertNotNil(counts, file: file, line: line)
        print("NEARBY_MARKER_PROBE stage=\(stage) axHittable=\(marker.isHittable) frame=\(frame) mapCounts=\(counts ?? "missing")")
        // The interactive placeholder can affect AX hit-point reporting. Test
        // actual event delivery once, without activating an accessibility action.
        marker.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let visit = app.buttons["nearby.visitProfile"]
        let opened = visit.waitForExistence(timeout: 10)
        if !opened { chatProof(app, name: "nearby-physical-tap-\(stage)-failed", tree: true) }
        XCTAssertTrue(opened, "One nearby-marker press must open its profile card", file: file, line: line)
        XCTAssertEqual(probe.value as? String, counts,
            "A nearby-marker press must not reach the map's background gestures", file: file, line: line)
        return visit
    }

    func testMapToolsAppearOnRightAndWorkWithoutBackend() {
        let app = launch(language: "en")
        let layers = app.buttons["shell.mapLayers"]
        let compass = app.buttons["shell.compass"]
        XCTAssertTrue(layers.waitForExistence(timeout: 5))
        XCTAssertTrue(compass.isHittable)
        XCTAssertGreaterThan(layers.frame.midX, app.frame.midX)
        XCTAssertGreaterThan(compass.frame.minY, layers.frame.maxY)
        // VoiceOver announces the localized current state as the value and
        // the next available action as the label.
        XCTAssertEqual(compass.value as? String, "North up")
        XCTAssertEqual(compass.label, "Switch to direction of travel up")
        for (mode, action) in [
            ("Direction of travel up", "Switch to north up"),
            ("North up", "Switch to direction of travel up")
        ] {
            compass.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            let updated = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                compass.exists && (compass.value as? String) == mode
            }, object: nil)
            let result = XCTWaiter.wait(for: [updated], timeout: 15)
            if result != .completed {
                chatProof(app, name: "compass-\(mode)-center-tap-failure", tree: true)
            }
            XCTAssertEqual(result, .completed, "One tap at the center of Compass must switch to \(mode)")
            XCTAssertEqual(compass.label, action)
        }
        layers.tap()
        XCTAssertTrue(app.navigationBars["Map layers"].waitForExistence(timeout: 5))
    }

    func testSavedPlacesDockKeepsCloseToolsAndPrimaryNavigationReachable() {
        let app = launch(language: "en", largeText: true, theme: "Dark")
        let mapIdentity = app.staticTexts["shell.mapPlaceholder"].value as? String
        let mapFrame = app.staticTexts["shell.mapPlaceholder"].frame
        XCTAssertNotNil(mapIdentity)
        let saved = app.buttons["shell.savedPlaces"]
        XCTAssertFalse(saved.exists, "Saved places belongs in the avatar menu")
        app.buttons["shell.menu"].tap()
        XCTAssertTrue(saved.waitForExistence(timeout: 15))
        saved.tap()
        let panel = element("map.reading.panel", in: app)
        let close = app.buttons["map.reading.close"]
        XCTAssertTrue(panel.waitForExistence(timeout: 5))
        let readingMapFrame = app.staticTexts["shell.mapPlaceholder"].frame
        XCTAssertEqual(readingMapFrame.minY, mapFrame.minY, accuracy: 1,
            "Reading a marker must keep the map's full viewport behind its panel")
        XCTAssertEqual(readingMapFrame.height, mapFrame.height, accuracy: 1)
        XCTAssertTrue(close.isHittable)
        // CGRect conversion can report 48 as 47.99999999999994.
        XCTAssertGreaterThanOrEqual(close.frame.height + 0.001, 48)
        XCTAssertLessThanOrEqual(panel.frame.maxY, app.buttons["shell.tab.map"].frame.minY)
        XCTAssertTrue(app.buttons["shell.mapLayers"].isHittable)
        let closeFrame = close.frame
        app.scrollViews["map.reading.content"].swipeUp()
        XCTAssertTrue(close.isHittable)
        XCTAssertEqual(close.frame.minY, closeFrame.minY, accuracy: 1,
            "Close must stay pinned when the reading content scrolls")
        attach(app, name: "map-saved-places-dock-en-dark-accessibility")
        // Real OS-injected navigation tap while the panel is open, without
        // dismissing it first: a modal sheet would intercept this tap.
        app.buttons["shell.tab.chat"].tap()
        XCTAssertTrue(element("chatHub.opaqueScreen", in: app).waitForExistence(timeout: 15))
        assertSelected(app.buttons["shell.tab.chat"])
        app.buttons["shell.tab.map"].tap()
        XCTAssertFalse(panel.exists, "A reading panel must not reopen after a tab round trip")
        XCTAssertEqual(app.staticTexts["shell.mapPlaceholder"].value as? String, mapIdentity,
            "Opening/closing a dock must retain the same map host")
        app.buttons["shell.menu"].tap()
        saved.tap()
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        close.tap()
        XCTAssertTrue(panel.wait(for: \.exists, toEqual: false, timeout: 2),
            "Closing must remove the saved-places panel after its bounded fade")
        XCTAssertTrue(app.buttons["shell.mapLayers"].isHittable)
    }

    func testCrownHubTabsHistoryAndInstructionsWithLargeSwedishText() {
        let app = launch(language: "sv", largeText: true, theme: "Dark")
        app.buttons["shell.tab.social"].tap()
        let social = element("shell.socialHub", in: app)
        XCTAssertTrue(social.waitForExistence(timeout: 5))
        social.buttons["Kronjakt"].tap()
        let overview = app.buttons["crown.tab.overview"]
        let statistics = app.buttons["crown.tab.statistics"]
        XCTAssertTrue(overview.waitForExistence(timeout: 15))
        assertSelected(overview)
        XCTAssertFalse(app.buttons["crown.tab.shop"].exists, "Config-less tests cannot enable the shop")
        let tabs = app.scrollViews["crown.tabs"]
        for _ in 0..<4 {
            if statistics.isHittable { break }
            tabs.swipeLeft()
        }
        statistics.tap()
        assertSelected(statistics)
        XCTAssertTrue(element("crown.statistics", in: app).exists)
        app.buttons["crown.history.open"].tap()
        XCTAssertTrue(element("crown.history", in: app).waitForExistence(timeout: 5))
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(statistics.waitForExistence(timeout: 5))
        for _ in 0..<4 {
            if overview.isHittable { break }
            tabs.swipeRight()
        }
        overview.tap()
        assertSelected(overview)
        let instructions = app.buttons["crown.instructions.open"]
        for _ in 0..<6 {
            if instructions.exists && instructions.isHittable { break }
            app.scrollViews["crown.overview"].swipeUp()
        }
        XCTAssertTrue(instructions.isHittable)
        instructions.tap()
        XCTAssertTrue(element("crown.instructions", in: app).waitForExistence(timeout: 5))
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(overview.waitForExistence(timeout: 5))
        attach(app, name: "crown-hub-sv-dark-accessibility-configless")
        app.buttons["crown.back"].tap()
        XCTAssertTrue(social.waitForExistence(timeout: 5))
    }

    func testMapLayersAppearanceChoicesAndFocusControl() {
        let app = launch(language: "en")
        app.buttons["shell.mapLayers"].tap()
        XCTAssertTrue(app.navigationBars["Map layers"].waitForExistence(timeout: 5))
        let scroll = app.scrollViews["shell.layers.content"]
        let crowns = app.switches["shell.layersCrownHunt"]
        reveal(crowns, in: scroll, minimumHeight: 0)
        XCTAssertTrue(crowns.isHittable)
        let crownSwitch = crowns.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5))
        let initialValue = crowns.value as? String
        XCTAssertTrue(initialValue == "1" || initialValue == "0")
        crownSwitch.tap()
        XCTAssertEqual(crowns.value as? String, initialValue == "1" ? "0" : "1")
        crownSwitch.tap()
        XCTAssertEqual(crowns.value as? String, initialValue)
        for id in ["night", "day", "system"] {
            let choice = app.buttons["shell.layersAppearance.\(id)"]
            reveal(choice, in: scroll, minimumHeight: 48)
            XCTAssertTrue(choice.isHittable)
            choice.tap()
            assertSelected(choice)
        }
        let expand = app.buttons["Show map focus distance"]
        reveal(expand, in: scroll, minimumHeight: 48)
        XCTAssertTrue(expand.isHittable)
        expand.tap()
        XCTAssertTrue(app.buttons["Hide map focus distance"].waitForExistence(timeout: 5))
        // Expansion increases the scrollable content; the slider can be below
        // the medium detent and absent from the accessibility snapshot until scrolled.
        let zoom = app.sliders["shell.layersZoom"]
        reveal(zoom, in: scroll, minimumHeight: 0)
        XCTAssertTrue(zoom.waitForExistence(timeout: 5), "Expanded slider tree: \(app.sliders.debugDescription)")
        XCTAssertTrue(zoom.isHittable)
        dismissSheet(app, title: "Map layers")
        app.buttons["shell.mapLayers"].tap()
        let system = app.buttons["shell.layersAppearance.system"]
        reveal(system, in: app.scrollViews["shell.layers.content"], minimumHeight: 48)
        assertSelected(system)
    }

    func testSwedishMapLayersWithAccessibilityText() {
        let app = launch(language: "sv", largeText: true, theme: "Dark")
        app.buttons["shell.mapLayers"].tap()
        XCTAssertTrue(app.navigationBars["Kartlager"].waitForExistence(timeout: 5))
        let scroll = app.scrollViews["shell.layers.content"]
        for (id, label) in [("day", "Dag"), ("night", "Natt"), ("system", "System")] {
            let choice = app.buttons["shell.layersAppearance.\(id)"]
            reveal(choice, in: scroll, minimumHeight: 48)
            XCTAssertTrue(choice.isHittable)
            XCTAssertEqual(choice.label, label)
            XCTAssertGreaterThanOrEqual(choice.frame.height, 48,
                "Choice \(id) frame=\(choice.frame), viewport=\(scroll.frame)")
            choice.tap()
            assertSelected(choice)
        }
        let screenshot = XCTAttachment(screenshot: captureScreen(app))
        screenshot.name = "map-layers-sv-dark-accessibility"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        XCTAssertFalse(app.buttons["Stäng kartlager"].exists)
        dismissSheet(app, title: "Kartlager")
        XCTAssertTrue(app.buttons["shell.mapLayers"].waitForExistence(timeout: 5))
    }

    func testRedesignedFeaturePagesRetainNativeNavigationWithLargeText() {
        let app = launch(language: "en", largeText: true, theme: "Dark")
        app.buttons["shell.tab.chat"].tap()
        XCTAssertTrue(element("chatHub.opaqueScreen", in: app).waitForExistence(timeout: 5))
        attach(app, name: "feature-design-chat-en-dark-accessibility")
        app.buttons["shell.tab.garage"].tap()
        XCTAssertTrue(element("garage.screen", in: app).waitForExistence(timeout: 5))
        attach(app, name: "feature-design-garage-configless-en-dark-accessibility")
        app.buttons["shell.tab.social"].tap()
        let social = element("shell.socialHub", in: app)
        XCTAssertTrue(social.waitForExistence(timeout: 5))
        social.buttons["Events"].tap()
        XCTAssertTrue(app.navigationBars["Events"].waitForExistence(timeout: 5))
        XCTAssertTrue(element("events.screen", in: app).exists)
        attach(app, name: "feature-design-events-configless-en-dark-accessibility")
        app.buttons["Back"].firstMatch.tap()
        XCTAssertTrue(social.waitForExistence(timeout: 5))
        app.buttons["shell.tab.map"].tap()
        XCTAssertTrue(app.buttons["shell.mapLayers"].isHittable)
    }

    func testSwedishShellNavigation() {
        checkShell(language: "sv", labels: ["Karta", "Chatt", "Social", "Garage"])
    }

    func testEnglishShellNavigation() {
        checkShell(language: "en", labels: ["Map", "Chat", "Social", "Garage"])
    }

    func testMyDrivesTitleSharesNavigationBarWithBackAndStatistics() {
        let app = launch(language: "en")
        app.buttons["shell.menu"].tap()
        let myDrives = app.buttons["shell.myDrives"]
        XCTAssertTrue(myDrives.waitForExistence(timeout: 5))
        myDrives.tap()

        let navigationBar = app.navigationBars["My drives"]
        XCTAssertTrue(navigationBar.waitForExistence(timeout: 5))
        let back = navigationBar.buttons["Back"]
        XCTAssertTrue(back.wait(for: \.isHittable, toEqual: true, timeout: 5))
        let statistics = navigationBar.buttons["myDrives.stats"]
        XCTAssertTrue(statistics.wait(for: \.isHittable, toEqual: true, timeout: 5))
        back.tap()
        XCTAssertTrue(app.buttons["profile.myDrives"].waitForExistence(timeout: 5))
    }

    func testSettingsAndNestedBackNavigation() {
        let app = launch(language: "en")
        openSettings(app)
        let privacy = element("settings.privacyPolicy", in: app)
        let terms = element("settings.terms", in: app)
        XCTAssertTrue(privacy.waitForExistence(timeout: 5))
        XCTAssertEqual(privacy.label, "Privacy Policy")
        XCTAssertEqual(terms.label, "Terms of Service")
        XCTAssertGreaterThanOrEqual(privacy.frame.height + 0.001, 48)
        XCTAssertGreaterThanOrEqual(terms.frame.height + 0.001, 48)
        // Backend-only account actions must stay absent in this config-less build.
        XCTAssertFalse(app.buttons["settings.accountDeletion"].exists)
        XCTAssertFalse(app.buttons["settings.notificationSettings"].exists)

        let whatsNew = app.buttons["settings.whatsNew"]
        XCTAssertTrue(whatsNew.waitForExistence(timeout: 5))
        whatsNew.tap()
        XCTAssertTrue(app.navigationBars["What’s new"].waitForExistence(timeout: 5))
        app.buttons["Back"].firstMatch.tap()
        XCTAssertTrue(privacy.waitForExistence(timeout: 5), "Back must return to Settings")
        app.buttons["Back"].firstMatch.tap()
        XCTAssertTrue(app.buttons["shell.menu"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["shell.tab.map"].isSelected)
    }

    func testSettingsControlsRemainAccessibleWithLargeText() {
        let app = launch(language: "en", largeText: true)
        openSettings(app)
        // These are accessibility-tree smoke checks, not a full VoiceOver audit.
        for id in ["settings.privacyPolicy", "settings.terms"] {
            let button = element(id, in: app)
            // SwiftUI List virtualizes rows. At accessibility XXXL, a single
            // swipe need not instantiate the legal section below account rows.
            for _ in 0..<6 {
                if button.exists && button.isHittable { break }
                app.swipeUp()
            }
            XCTAssertTrue(button.waitForExistence(timeout: 5))
            XCTAssertFalse(button.label.isEmpty)
            XCTAssertTrue(button.isHittable, "\(id) must remain reachable with large text")
        }
        let back = app.buttons["Back"].firstMatch
        XCTAssertTrue(back.isHittable)
        back.tap()
        XCTAssertTrue(app.buttons["shell.menu"].waitForExistence(timeout: 5))
    }

    func testChatChromeAndRecoveryRemainReadableAtAccessibilityXXXL() {
        let app = launch(language: "en", largeText: true, theme: "Dark")
        // Geometry, not just existence: the previous render had hittable tabs
        // while their labels wrapped into a roughly 200-point navigation bar.
        for id in ["map", "chat", "create", "social", "garage"] {
            let tab = app.buttons["shell.tab.\(id)"]
            XCTAssertTrue(tab.isHittable)
            XCTAssertFalse(tab.label.isEmpty)
            XCTAssertGreaterThanOrEqual(tab.frame.height, 44)
            XCTAssertLessThanOrEqual(tab.frame.height, 64)
            XCTAssertGreaterThanOrEqual(tab.frame.width, 44)
            XCTAssertTrue(app.frame.contains(tab.frame))
        }
        for id in ["social", "garage", "map", "chat"] {
            let tab = app.buttons["shell.tab.\(id)"]
            // The center can fall between the icon and caption at this size.
            tab.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            if id == "social" {
                guard element("shell.socialHub", in: app).waitForExistence(timeout: 15) else {
                    chatProof(app, name: "social-center-tap-failure", tree: true)
                    XCTFail("One tap at the center of Social must open its panel")
                    return
                }
            } else if id == "chat" {
                // The first cold chat render can outlive XCUITest's idle wait.
                // Wait for the actual destination, without retrying the tap.
                XCTAssertTrue(element("chatHub.opaqueScreen", in: app).waitForExistence(timeout: 15))
            }
            assertSelected(tab)
        }
        for id in ["driver", "chats"] {
            let source = app.buttons["chatHub.source.\(id)"]
            XCTAssertTrue(source.wait(for: \.isHittable, toEqual: true, timeout: 15))
            XCTAssertGreaterThanOrEqual(source.frame.height, 44)
            XCTAssertLessThanOrEqual(source.frame.height, 80)
            // Exercise the same physical center tap as the footer and channel
            // controls, after the newly opened chat surface becomes hittable.
            source.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            assertSelected(source)
        }

        let message = app.staticTexts["chatHub.unavailable.message"]
        XCTAssertTrue(message.waitForExistence(timeout: 5))
        XCTAssertEqual(message.label, "This isn't available right now.")
        // Independently estimate full, uncapped body text height. The old
        // accessibility label contained all words even when pixels ellipsized.
        let font = UIFont.preferredFont(forTextStyle: .body, compatibleWith:
            UITraitCollection(preferredContentSizeCategory: .accessibilityExtraExtraExtraLarge))
        let fullText = (message.label as NSString).boundingRect(
            with: CGSize(width: message.frame.width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font], context: nil)
        XCTAssertGreaterThan(message.frame.height, 90, "Reading text must not inherit the chrome size cap")
        XCTAssertGreaterThanOrEqual(message.frame.height, fullText.height - font.lineHeight * 0.25,
            "The recovery message must reserve its full rendered line height")
        let recovery = element("chatHub.unavailable.scroll", in: app)
        XCTAssertTrue(recovery.exists)
        recovery.swipeUp()
        XCTAssertLessThanOrEqual(message.frame.maxY, recovery.frame.maxY + 1)
        XCTAssertGreaterThan(message.frame.maxY, recovery.frame.minY)
        attach(app, name: "configless-en-Dark-AXXXL-S29-readable-recovery")

        let channels = element("chatHub.channels", in: app)
        XCTAssertLessThanOrEqual(channels.frame.height, 110)
        // Club is intentionally reached by horizontal scrolling, not
        // by removing or shrinking away one of the existing channel routes.
        for index in 0..<4 {
            let channel = app.buttons["chatHub.channel.\(index)"]
            for _ in 0..<4 {
                if channel.isHittable && channels.frame.contains(channel.frame) { break }
                channels.swipeLeft()
            }
            XCTAssertTrue(channel.isHittable)
            XCTAssertTrue(channels.frame.contains(channel.frame))
            channel.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            assertSelected(channel)
        }
        attach(app, name: "configless-en-Dark-AXXXL-S29-club-reachable")
        app.buttons["shell.tab.create"].tap()
        assertSelected(app.buttons["shell.tab.map"])
    }

    private func checkShell(language: String, labels: [String]) {
        let app = launch(language: language)
        let ids = ["map", "chat", "social", "garage"]
        assertSelected(app.buttons["shell.tab.map"])
        let create = app.buttons["shell.tab.create"]
        XCTAssertEqual(create.label, language == "sv" ? "Skapa" : "Create")
        XCTAssertEqual(create.staticTexts.count, 0, "Create must keep an accessible name without visible text")
        for (index, label) in labels.enumerated().dropFirst() {
            let tab = app.buttons["shell.tab.\(ids[index])"]
            XCTAssertTrue(tab.isHittable)
            XCTAssertEqual(tab.label, label)
            tab.tap()
            assertSelected(tab)
            if index == 2 {
                let social = element("shell.socialHub", in: app)
                XCTAssertTrue(social.waitForExistence(timeout: 5))
                let socialLabels = language == "sv"
                    ? ["Event", "Kronjakt", "Topplista"]
                    : ["Events", "Crown Hunt", "Leaderboard"]
                for socialLabel in socialLabels {
                    XCTAssertTrue(social.buttons[socialLabel].waitForExistence(timeout: 5))
                }
                XCTAssertFalse(social.buttons[language == "sv" ? "Konvojer" : "Convoys"].exists,
                               "Convoys must not be offered in the Social menu")
                // Partners remains hidden without its Firebase-backed coordinator.
                XCTAssertFalse(social.buttons["Partners"].exists)
                attach(app, name: "configless-\(language)-Social-menu")
            }
            if index == 1 {
                XCTAssertTrue(element("chatHub.opaqueScreen", in: app).waitForExistence(timeout: 5))
                XCTAssertFalse(app.buttons["shell.search"].exists)
            } else {
                let heading = index == 3 ? (language == "sv" ? "Mitt garage" : "My Garage") : label
                XCTAssertTrue(app.staticTexts[heading].firstMatch.waitForExistence(timeout: 5))
            }
        }
        app.buttons["shell.tab.map"].tap()
        assertSelected(app.buttons["shell.tab.map"])
        XCTAssertTrue(app.buttons["shell.menu"].isHittable)
    }

    func testRedesignScreenshotsEnglishLight() {
        captureRedesign(language: "en", theme: "Light")
    }

    func testRedesignScreenshotsSwedishDark() {
        captureRedesign(language: "sv", theme: "Dark")
    }

    func testRedesignScreenshotsEnglishDarkLargeText() {
        captureRedesign(language: "en", theme: "Dark", largeText: true)
    }

    private func captureRedesign(language: String, theme: String, largeText: Bool = false) {
        let app = launch(language: language, largeText: largeText, theme: theme)
        let prefix = "configless-\(language)-\(theme)-\(largeText ? "AXXXL" : "default")"
        let map = app.staticTexts["shell.mapPlaceholder"]
        XCTAssertTrue(map.waitForExistence(timeout: 5))
        let mapIdentity = map.value as? String
        XCTAssertNotNil(mapIdentity)
        XCTAssertTrue(mapIdentity?.hasSuffix("|\(theme)") == true,
            "Capture names must match the actual SwiftUI color scheme")
        XCTAssertFalse(app.textFields["addressSearch.query"].exists)
        let search = app.buttons["shell.search"]
        XCTAssertTrue(search.isHittable)
        let layers = app.buttons["shell.mapLayers"]
        let avatar = app.buttons["shell.menu"]
        XCTAssertTrue(layers.isHittable)
        XCTAssertGreaterThanOrEqual(layers.frame.minY, avatar.frame.maxY)
        XCTAssertLessThanOrEqual(layers.frame.minY, avatar.frame.maxY + 32,
            "S01 rail must start just below top chrome, not at map center")
        attach(app, name: "\(prefix)-S01-map-collapsed-search")

        let chatFrameBeforeSearch = app.buttons["shell.tab.chat"].frame
        search.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let field = app.textFields["addressSearch.query"]
        guard field.waitForExistence(timeout: 5) else {
            chatProof(app, name: "\(prefix)-search-open-failure", tree: true)
            XCTFail("One tap at the center of Search must open the address field")
            return
        }
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        field.typeText("Kungsbacka")
        attach(app, name: "\(prefix)-S02-search-keyboard")
        app.buttons["addressSearch.close"].tap()
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        XCTAssertFalse(field.exists)
        // The search launcher returns before UIKit finishes dismissing the
        // keyboard. Wait for the real keyboard to leave before targeting the
        // footer at its restored screen position; do not retry a failed tap.
        let keyboardDismissed = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"), object: app.keyboards.firstMatch
        )
        XCTAssertEqual(XCTWaiter.wait(for: [keyboardDismissed], timeout: 5), .completed)
        let footerRestored = XCTNSPredicateExpectation(
            predicate: NSPredicate { object, _ in
                guard let button = object as? XCUIElement else { return false }
                return button.isHittable
                    && abs(button.frame.minY - chatFrameBeforeSearch.minY) < 1
                    && abs(button.frame.height - chatFrameBeforeSearch.height) < 1
            }, object: app.buttons["shell.tab.chat"]
        )
        XCTAssertEqual(XCTWaiter.wait(for: [footerRestored], timeout: 5), .completed)

        for _ in 0..<2 {
            app.buttons["shell.tab.chat"].tap()
            assertSelected(app.buttons["shell.tab.chat"])
            XCTAssertTrue(element("chatHub.opaqueScreen", in: app).waitForExistence(timeout: 5))
            XCTAssertTrue(app.buttons["chatHub.source.chats"].waitForExistence(timeout: 5))
            XCTAssertFalse(app.navigationBars[language == "sv" ? "Chatt" : "Chat"].exists)
            XCTAssertFalse(app.buttons["shell.search"].exists)
            attach(app, name: "\(prefix)-S29-chat-opaque")
            let driver = app.buttons["chatHub.source.driver"]
            XCTAssertTrue(driver.waitForExistence(timeout: 5))
            XCTAssertTrue(driver.isHittable)
            driver.tap()
            assertSelected(driver)
            attach(app, name: "\(prefix)-S37-driver-restricted-configless")
            let chats = app.buttons["chatHub.source.chats"]
            chats.tap()
            // The source switch publishes a new SwiftUI accessibility tree.
            // Observe the completed transition before targeting the footer;
            // keep the map selection assertion and never retry either tap.
            assertSelected(chats)
            app.buttons["shell.tab.map"].tap()
            assertSelected(app.buttons["shell.tab.map"])
            XCTAssertEqual(map.value as? String, mapIdentity, "Tab changes must retain the map host")
        }

        app.buttons["shell.menu"].tap()
        XCTAssertTrue(app.buttons["shell.myDrives"].waitForExistence(timeout: 5))
        attach(app, name: "\(prefix)-S61-my-drives-entry")
        app.buttons["shell.myDrives"].tap()
        XCTAssertTrue(app.buttons["myDrives.stats"].waitForExistence(timeout: 5))
        attach(app, name: "\(prefix)-S53-my-drives-unavailable")
        app.buttons["myDrives.stats"].tap()
        XCTAssertTrue(element("myDrives.stats.unavailable", in: app).waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["myDrives.stats.close"].exists)
        dismissSheet(app, title: nil)
        XCTAssertTrue(app.buttons["myDrives.stats"].waitForExistence(timeout: 5))
        app.buttons[language == "sv" ? "Tillbaka" : "Back"].firstMatch.tap()
        XCTAssertTrue(app.buttons["profile.myDrives"].waitForExistence(timeout: 5))
        app.buttons[language == "sv" ? "Tillbaka" : "Back"].firstMatch.tap()
        XCTAssertTrue(app.buttons["shell.menu"].waitForExistence(timeout: 5))
        XCTAssertEqual(map.value as? String, mapIdentity)
        openSettings(app, language: language)
        attach(app, name: "\(prefix)-S69-settings")
    }

    /// Only config-less synthetic fixtures call this. Keep the actual screenshot
    /// in XCTest attachments; duplicate image payloads truncate live CI logs.
    private func chatProof(_ app: XCUIApplication, name: String, tree: Bool = false) {
        if tree { print("CHAT_FIXTURE_TREE \(app.debugDescription)") }
        let screenshot = captureScreen(app)
        attachScreenshot(screenshot, name: name)
        print("KCC_CHAT_PROOF_ATTACHMENT \(name)")
    }

    /// Resolve keyboard, messages and footer from the SAME fresh AX snapshot.
    /// Separate isHittable/exists/frame requests can each re-snapshot SwiftUI's
    /// changing hierarchy and consume the entire existing wait deadline.
    private func requireChatEvidence(in app: XCUIApplication, name: String, timeout: TimeInterval = 15, message: String,
                                     condition: @escaping (ChatViewportEvidence) -> Bool,
                                     file: StaticString = #filePath, line: UInt = #line) throws -> ChatViewportEvidence {
        let evidence = waitForChatEvidence(in: app, timeout: timeout, condition: condition)
        if evidence == nil { chatProof(app, name: name, tree: true) }
        return try XCTUnwrap(evidence, message, file: file, line: line)
    }

    /// Acquire the first fresh tree before starting the state-convergence budget.
    /// A remote XCTest snapshot can itself exceed that budget even when the UI
    /// is already correct. These are state assertions, not latency guarantees.
    /// Wrong/unavailable initial evidence still requires fresh, bounded sampling.
    private func waitForChatEvidence(in app: XCUIApplication, timeout: TimeInterval,
                                     condition: @escaping (ChatViewportEvidence) -> Bool) -> ChatViewportEvidence? {
        if let initial = try? ChatViewportEvidence(capturing: app), condition(initial) { return initial }
        var accepted: ChatViewportEvidence?
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard let snapshot = try? ChatViewportEvidence(capturing: app), condition(snapshot) else { return false }
            accepted = snapshot
            return true
        }, object: nil)
        let result = XCTWaiter.wait(for: [expectation], timeout: timeout)
        return result == .completed ? accepted : nil
    }

    /// SwiftUI's vertical field can replace its measuring UITextField with a
    /// UITextView after input/layout changes. Re-query the visible editor;
    /// retaining the original element can read a retired measuring widget.
    private func visibleComposerInput(in app: XCUIApplication) -> XCUIElement? {
        for fields in [app.textViews, app.textFields] {
            let candidates = fields.matching(identifier: "chat.composer.input").allElementsBoundByIndex
            if let editor = candidates.first(where: { $0.isHittable }) { return editor }
        }
        return nil
    }

    private func composerInput(in app: XCUIApplication) -> XCUIElement {
        visibleComposerInput(in: app)
            ?? app.descendants(matching: .any).matching(identifier: "chat.composer.input").firstMatch
    }

    /// Set up history with bounded physical drags while the keyboard is absent.
    /// Use the already-observed writing height to keep a complete old label
    /// away from the part of the conversation the keyboard will cover.
    private func prepareHistoryForKeyboard(in app: XCUIApplication, keyboardViewportHeight: CGFloat) throws -> String {
        let margin: CGFloat = 24
        for attempt in 0..<8 {
            let evidence = try ChatViewportEvidence(capturing: app)
            let viewport = try XCTUnwrap(evidence.readableViewport)
            XCTAssertTrue(evidence.keyboardDismissed)
            let availableHeight = min(viewport.height, keyboardViewportHeight)
            let candidate = evidence.historyAnchorCandidate(maximumTextHeight: availableHeight - 2 * margin)
            let targetTop = viewport.minY + margin
            let readsHistory = evidence.readsHistory(hiding: "Fixture reply")
            if let candidate, readsHistory,
               viewport.contains(candidate.frame), candidate.frame.minY >= targetTop,
               candidate.frame.minY <= targetTop + margin {
                print("CHAT_HISTORY_ANCHOR id=\(candidate.identifier) frame=\(candidate.frame) viewport=\(viewport)")
                return candidate.identifier
            }
            let limit = min(viewport.height * 0.4, 240)
            // Hide the sent reply before fine alignment. A nearly aligned
            // old row alone is not a history-read starting state.
            var distance = limit
            if !evidence.messageIntersectsViewport(label: "Fixture reply"), let candidate {
                let correction = targetTop + margin / 2 - candidate.frame.minY
                // CI consumed 10pt recognizing a pan. A 24pt minimum crosses
                // that threshold without jumping across the 24pt setup band.
                distance = correction >= 0 ? max(margin, correction) : min(-margin, correction)
            }
            distance = max(-limit, min(limit, distance))
            let startY = viewport.minY + viewport.height * (distance > 0 ? 0.25 : 0.75)
            let origin = app.coordinate(withNormalizedOffset: .zero)
            // The gutter avoids long-pressing a message bubble. The window
            // origin comes from this same snapshot, in screen coordinates.
            let x = viewport.minX + 6 - evidence.window.minX
            let start = origin.withOffset(CGVector(dx: x, dy: startY - evidence.window.minY))
            let end = origin.withOffset(CGVector(dx: x, dy: startY + distance - evidence.window.minY))
            print("CHAT_HISTORY_SETUP attempt=\(attempt) drag=\(distance) viewport=\(viewport)")
            start.press(forDuration: 0.1, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        chatProof(app, name: "chat-history-setup-failure", tree: true)
        return try XCTUnwrap(nil as String?, "History setup must align a readable old message before keyboard focus")
    }

    /// Keyboard focus is setup for the viewport assertions below. SwiftUI can
    /// replace the vertical field's measuring editor during the first tap,
    /// leaving a hittable but unfocused field at accessibility text sizes.
    /// Re-resolve once if needed; still require the real software keyboard.
    private func focusComposerKeyboard(in app: XCUIApplication, centered: Bool = false) -> Bool {
        for attempt in 0..<2 {
            guard let editor = visibleComposerInput(in: app) else { break }
            print("CHAT_COMPOSER_FOCUS attempt=\(attempt) type=\(editor.elementType.rawValue) frame=\(editor.frame)")
            if centered && attempt == 0 {
                editor.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            } else {
                editor.tap()
            }
            // A dismissed keyboard can retain an offscreen AX node. Require
            // real keyboard coverage and the writing layout before accepting focus.
            if waitForChatEvidence(in: app, timeout: 10, condition: { $0.keyboardPresented }) != nil {
                return true
            }
        }
        chatProof(app, name: "chat-composer-keyboard-focus-failure", tree: true)
        return false
    }

    private func assertComposerDraft(_ text: String, present: Bool, in app: XCUIApplication,
                                     file: StaticString = #filePath, line: UInt = #line) {
        // Read identity, geometry and value from one fresh tree. Separate typed
        // queries/hit-tests can consume this deadline before reading the value.
        let evidence = waitForChatEvidence(in: app, timeout: 30) { $0.composerDraft(text, present: present) }
        if evidence == nil { chatProof(app, name: "chat-draft-value-failure", tree: true) }
        let message = present ? "Visible editor must preserve the draft until Send" : "Send must clear the visible draft"
        XCTAssertNotNil(evidence, message, file: file, line: line)
    }

    private func attach(_ app: XCUIApplication, name: String) {
        // Reached only after launch verifies the config-less Settings identity.
        // Every capture is an actual simulator render; no production fixtures.
        attachScreenshot(captureScreen(app), name: name)
    }

    private func captureScreen(_ app: XCUIApplication) -> XCUIScreenshot {
        XCTAssertEqual(app.state, .runningForeground, "Capture the config-less app in the foreground")
        return XCUIScreen.main.screenshot()
    }

    private func attachScreenshot(_ screenshot: XCUIScreenshot, name: String) {
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func dismissSheet(_ app: XCUIApplication, title: String?) {
        let bar = title.map { app.navigationBars[$0] }
            ?? app.navigationBars.allElementsBoundByIndex.first(where: { $0.isHittable })
            ?? app.navigationBars.firstMatch
        let exists = bar.waitForExistence(timeout: 5)
        XCTAssertTrue(exists)
        guard exists else { return }
        // Freeze the sheet's title: a firstMatch query could resolve to the
        // underlying navigation bar once this sheet has disappeared.
        let sheetTitle = title ?? (bar.identifier.isEmpty ? bar.label : bar.identifier)
        let sheetBar = app.navigationBars[sheetTitle]
        // A drag from the large detent may first settle at medium. Require
        // dismissal before the caller taps controls behind the modal surface.
        for _ in 0..<2 {
            let start = sheetBar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95))
            start.press(forDuration: 0.1, thenDragTo: end)
            let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: sheetBar)
            if XCTWaiter.wait(for: [gone], timeout: 5) == .completed { return }
        }
        chatProof(app, name: "sheet-dismissal-failure", tree: true)
        XCTAssertFalse(sheetBar.exists, "Dismissal must remove the sheet before using the screen behind it")
    }

    private func launch(language: String, largeText: Bool = false, theme: String = "Light", chatFixture: Bool = false, chatKeyboardFixture: Bool = false, chatFloodFixture: Bool = false, markerPoints: [CGPoint] = [], placeSearchFixture: Bool = false, rejectMaps: Bool = false, liveFixture: Bool = false, convoyDockFixture: Bool = false, mapGestureFixture: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(\(language))", "-AppleLocale", language]
        app.launchArguments += ["-KCCUITestTheme", theme]
        // Resolve the SwiftUI fixture before the first frame. UIKit's launch
        // default can retain/transition the preceding test's category.
        app.launchArguments += ["-KCCUITestTextSize", largeText ? "AccessibilityXXXL" : "Large"]
        if chatFixture { app.launchArguments += ["-KCCUITestChatThread"] }
        if chatKeyboardFixture { app.launchArguments += ["-KCCUITestChatKeyboard"] }
        if chatFloodFixture { app.launchArguments += ["-KCCUITestChatFlood"] }
        if placeSearchFixture { app.launchArguments += ["-KCCUITestPlaceSearch"] }
        if rejectMaps { app.launchArguments += ["-KCCUITestNavigationFailure"] }
        if liveFixture { app.launchArguments += ["-KCCUITestLiveSession"] }
        if mapGestureFixture { app.launchArguments += ["-KCCUITestMapGestures"] }
        if convoyDockFixture { app.launchArguments += ["-KCCUITestConvoyDock"] }
        if !markerPoints.isEmpty {
            app.launchArguments += ["-KCCUITestMapMarkers", markerPoints.map { "\($0.x),\($0.y)" }.joined(separator: ";")]
        }
        app.launch()
        // The keyboard contract immediately verifies stronger Chat-specific
        // readiness from one fresh snapshot, rather than querying Map controls.
        if chatKeyboardFixture { return app }
        XCTAssertTrue(
            app.buttons["shell.menu"].waitForExistence(timeout: 15),
            "Build without GoogleService-Info.plist to test the config-less shell"
        )
        XCTAssertEqual(app.buttons["shell.menu"].label, language == "sv" ? "Inställningar" : "Settings")
        if liveFixture {
            // The fixture publishes its active session asynchronously. Let the
            // session dock settle before querying footer activation points;
            // otherwise its first insertion can retire the sampled AX frame.
            let bar = app.buttons["map.session.bar"]
            let dockReady = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                guard bar.exists else { return false }
                let frame = bar.frame
                return !frame.isEmpty && !frame.isNull && !frame.isInfinite && app.frame.intersects(frame)
            }, object: bar)
            XCTAssertEqual(XCTWaiter.wait(for: [dockReady], timeout: 15), .completed,
                "The active-session dock must be laid out before footer interaction")
        }
        // Existence can precede the first usable accessibility snapshot. On a
        // cold hosted simulator that snapshot can itself take over 15 seconds;
        // wait for interactive controls before checking their exact geometry.
        // Re-read the window as well: its first launch frame can still change.
        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 15))
        for id in ["map", "chat", "create", "social", "garage"] {
            let button = app.buttons["shell.tab.\(id)"]
            XCTAssertTrue(button.wait(for: \.isHittable, toEqual: true, timeout: 30),
                "Primary action \(id) must become interactive after launch")
            let layout = XCTNSPredicateExpectation(
                predicate: NSPredicate { _, _ in
                    let frame = button.frame
                    let windowFrame = window.frame
                    return frame.width >= 44 && frame.height >= 44 && windowFrame.contains(frame)
                },
                object: nil
            )
            let layoutResult = XCTWaiter.wait(for: [layout], timeout: 30)
            if layoutResult != .completed { chatProof(app, name: "primary-\(id)-layout-failure", tree: true) }
            XCTAssertEqual(layoutResult, .completed, "Primary action \(id) must be laid out after launch")
        }
        return app
    }

    private func assertSelected(_ tab: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        // Copy the requested identity once. Each decision then uses one fresh
        // tree, rather than separate exists/isSelected requests to retired nodes.
        let identifier = tab.identifier
        let app = XCUIApplication()
        let evidence = waitForChatEvidence(in: app, timeout: 15) { $0.isSelected(identifier) }
        if evidence == nil {
            chatProof(app, name: "\(identifier)-selection-failure", tree: true)
            diagnosePrimaryControls(app)
        }
        XCTAssertNotNil(evidence, "Selection did not settle for \(identifier)", file: file, line: line)
    }

    private func reveal(_ target: XCUIElement, in scroll: XCUIElement, minimumHeight: CGFloat) {
        // Hittable can mean only a clipped sliver is visible. Inspect the full
        // control before measuring/tapping, in this sheet's actual scroll view.
        for _ in 0..<12 {
            let viewport = scroll.frame
            let frame = target.exists ? target.frame : .zero
            if frame.height >= minimumHeight
                && viewport.insetBy(dx: 0, dy: 1).contains(frame)
                && target.isHittable { return }
            let above = !frame.isEmpty && frame.midY < viewport.midY
            // A press-and-drag can grab a switch/slider instead of scrolling.
            // Use the native scroll gesture, which also negotiates sheet detents.
            if above { scroll.swipeDown(velocity: .slow) }
            else { scroll.swipeUp(velocity: .slow) }
        }
    }

    private func diagnosePrimaryControls(_ app: XCUIApplication) {
        // Fixed control IDs, geometry and booleans only: never user content.
        for id in ["map", "chat", "create", "social", "garage"] {
            let button = app.buttons["shell.tab.\(id)"]
            if button.exists {
                print("Shell diagnostic \(id): selected=\(button.isSelected) hittable=\(button.isHittable) frame=\(button.frame)")
            } else { print("Shell diagnostic \(id): absent") }
        }
        print("Shell diagnostic alertCount=\(app.alerts.count)")
    }

    private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        // SwiftUI Link can expose a link or button trait across iOS versions.
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func openSettings(_ app: XCUIApplication, language: String = "en") {
        app.buttons["shell.menu"].tap()
        let settings = app.buttons["shell.settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.tap()
        XCTAssertTrue(app.navigationBars[language == "sv" ? "Inställningar" : "Settings"].waitForExistence(timeout: 5))
    }
}

/// Immutable evidence from one accessibility snapshot. Static text visibility is
/// full geometric containment, not an input hit-test against a retired AX node.
/// This helper is test-only; no shipping focus or scrolling behavior changes.
private struct ChatViewportEvidence {
    struct Element {
        let identifier: String
        var label = ""
        let type: XCUIElement.ElementType
        let frame: CGRect
        var inMessageThread = false
        var selected = false
        var value: String? = nil
        var placeholder: String? = nil
        var nonStringValue = false
    }

    let window: CGRect
    let elements: [Element]

    @MainActor
    init(capturing app: XCUIApplication) throws {
        let root = try app.snapshot()
        window = root.frame
        var captured: [Element] = []
        @MainActor func visit(_ snapshot: any XCUIElementSnapshot, inThread: Bool) {
            // Read the non-Sendable snapshot synchronously on the main actor.
            // Boolean autoclosures must never capture the snapshot object.
            let identifier = snapshot.identifier
            let selected = snapshot.isSelected
            let rawValue = snapshot.value
            let value = rawValue as? String
            let hasValue = rawValue != nil
            let nonStringValue = hasValue && value == nil
            let placeholder = snapshot.placeholderValue
            var withinThread = inThread
            if identifier == "chat.thread.messages" { withinThread = true }
            captured.append(Element(identifier: identifier, label: snapshot.label,
                type: snapshot.elementType, frame: snapshot.frame, inMessageThread: withinThread, selected: selected,
                value: value, placeholder: placeholder, nonStringValue: nonStringValue))
            for child in snapshot.children { visit(child, inThread: withinThread) }
        }
        visit(root, inThread: false)
        elements = captured
    }

    init(window: CGRect, elements: [Element]) {
        self.window = window
        self.elements = elements
    }

    private func usable(_ frame: CGRect) -> Bool {
        !frame.isNull && !frame.isInfinite && !frame.isEmpty &&
            [frame.minX, frame.minY, frame.maxX, frame.maxY].allSatisfy(\.isFinite)
    }

    private func intersectsWindow(_ frame: CGRect) -> Bool {
        usable(window) && usable(frame) && !window.intersection(frame).isEmpty &&
            !window.intersection(frame).isNull
    }

    private func contains(_ identifier: String) -> Bool {
        elements.contains { $0.identifier == identifier }
    }

    func visible(_ identifier: String) -> Bool {
        elements.contains { $0.identifier == identifier && intersectsWindow($0.frame) }
    }

    func isSelected(_ identifier: String) -> Bool {
        !identifier.isEmpty && elements.contains { $0.identifier == identifier && $0.selected }
    }

    var keyboardFixtureReady: Bool {
        guard keyboardDismissed, let hub = frame("chatHub.opaqueScreen"),
              let viewport = readableViewport, hub.contains(viewport),
              isSelected("shell.tab.chat"), isSelected("chatHub.source.chats"),
              isSelected("chatHub.channel.0"), visible("chatHub.channel.0"),
              visible("chatHub.source.driver"), visible("chatHub.backToMap"),
              visible("chat.quickEmoji.happy"), visible("chat.composer.send") else { return false }
        return fullyReadable(identifier: "chat.message.text.fixture-39")
    }

    private func frame(_ identifier: String) -> CGRect? {
        elements.first { $0.identifier == identifier && intersectsWindow($0.frame) }?.frame
    }

    private var keyboardGeometryKnown: Bool {
        elements.filter { $0.type == .keyboard }.allSatisfy {
            // Empty/offscreen finite frames explicitly cover no content. Null,
            // infinite or NaN geometry gives no trustworthy coverage evidence.
            !$0.frame.isNull && !$0.frame.isInfinite &&
                [$0.frame.minX, $0.frame.minY, $0.frame.maxX, $0.frame.maxY].allSatisfy(\.isFinite)
        }
    }

    private var keyboardFrames: [CGRect] {
        elements.filter { $0.type == .keyboard && intersectsWindow($0.frame) }.map(\.frame)
    }

    private var composerFrame: CGRect? {
        elements.filter {
            $0.identifier == "chat.composer.input" && ($0.type == .textField || $0.type == .textView) &&
                intersectsWindow($0.frame)
        }.map(\.frame).max { $0.width * $0.height < $1.width * $1.height }
    }

    func composerDraft(_ text: String, present: Bool) -> Bool {
        // SwiftUI may retain a smaller measuring editor. Choose the largest
        // actual editable geometry before inspecting its value, so a matching
        // measuring copy cannot override a missing/mismatched live value.
        guard !text.isEmpty, usable(window), keyboardGeometryKnown,
              let editor = elements.filter({
                  $0.identifier == "chat.composer.input" && ($0.type == .textField || $0.type == .textView) &&
                      intersectsWindow($0.frame)
              }).max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }),
              window.contains(editor.frame), !editor.nonStringValue,
              keyboardFrames.allSatisfy({ editor.frame.maxY <= $0.minY + 1 }),
              !elements.contains(where: {
                  ($0.type == .alert || $0.type == .sheet) && intersectsWindow($0.frame) &&
                      !$0.frame.intersection(editor.frame).isNull && !$0.frame.intersection(editor.frame).isEmpty
              }) else { return false }
        if let value = editor.value {
            if present { return value != editor.placeholder && value == text }
            return value.isEmpty || value == editor.placeholder
        }
        // UIKit can expose an empty field with only placeholderValue and no
        // raw value. A known nonempty placeholder proves that native empty
        // state; missing editor/value evidence alone never proves clearing.
        guard let placeholder = editor.placeholder, !placeholder.isEmpty else { return false }
        return !present
    }

    var readableViewport: CGRect? {
        guard keyboardGeometryKnown, let thread = frame("chat.thread.messages"),
              let emoji = frame("chat.quickEmojiRow"),
              let composer = composerFrame,
              window.contains(emoji), window.contains(composer),
              emoji.maxY <= composer.minY + 1 else { return nil }
        let clippedThread = window.intersection(thread)
        let bottom = min(min(clippedThread.maxY, emoji.minY), keyboardFrames.map(\.minY).min() ?? .infinity)
        guard bottom > clippedThread.minY else { return nil }
        let result = CGRect(x: clippedThread.minX, y: clippedThread.minY,
            width: clippedThread.width, height: bottom - clippedThread.minY)
        // Alerts/sheets can geometrically cover text while leaving its old frame
        // in the tree. Never count that underlying content as readable.
        guard !elements.contains(where: {
            ($0.type == .alert || $0.type == .sheet) && intersectsWindow($0.frame) &&
                !$0.frame.intersection(result).isNull && !$0.frame.intersection(result).isEmpty
        }) else { return nil }
        return result
    }

    var keyboardPresented: Bool {
        guard let keyboardTop = keyboardFrames.map(\.minY).min(),
              let composer = composerFrame, let send = frame("chat.composer.send"),
              readableViewport != nil, visible("chat.keyboard.dismiss"),
              composer.maxY <= keyboardTop + 1, send.maxY <= keyboardTop + 1 else { return false }
        // Writing removes this navigation from accessibility, rather than
        // merely moving still-accessible controls outside the visible window.
        return !contains("shell.tab.chat") && !contains("chatHub.source.chats") &&
            !contains("chatHub.channel.0") && !contains("chatHub.events")
    }

    var keyboardDismissed: Bool {
        keyboardFrames.isEmpty && !visible("chat.keyboard.dismiss") &&
            visible("shell.tab.chat") && visible("chatHub.source.chats") && readableViewport != nil
    }

    func fullyReadable(identifier: String? = nil, label: String? = nil) -> Bool {
        guard let viewport = readableViewport else { return false }
        return elements.contains {
            $0.inMessageThread && $0.type == .staticText &&
                $0.identifier.hasPrefix("chat.message.text.") && usable($0.frame) &&
                (identifier == nil || $0.identifier == identifier) &&
                (label == nil || $0.label == label) && viewport.contains($0.frame)
        }
    }

    func readsHistory(hiding label: String) -> Bool {
        guard let viewport = readableViewport else { return false }
        let hasVisibleOlderMessage = elements.contains {
            $0.inMessageThread && $0.type == .staticText &&
                $0.identifier.hasPrefix("chat.message.text.fixture-") &&
                usable($0.frame) && viewport.contains($0.frame)
        }
        return hasVisibleOlderMessage && !messageIntersectsViewport(label: label)
    }

    func messageIntersectsViewport(label: String) -> Bool {
        guard let viewport = readableViewport else { return false }
        return elements.contains {
            $0.inMessageThread && $0.type == .staticText && $0.label == label &&
                usable($0.frame) && !$0.frame.intersection(viewport).isNull &&
                !$0.frame.intersection(viewport).isEmpty
        }
    }

    func historyAnchorCandidate(maximumTextHeight: CGFloat) -> Element? {
        guard maximumTextHeight.isFinite, maximumTextHeight > 0,
              let viewport = readableViewport else { return nil }
        return elements.filter {
            $0.inMessageThread && $0.type == .staticText &&
                $0.identifier.hasPrefix("chat.message.text.fixture-") && usable($0.frame) &&
                $0.frame.height <= maximumTextHeight &&
                !$0.frame.intersection(viewport).isNull && !$0.frame.intersection(viewport).isEmpty
        }.min { $0.frame.minY < $1.frame.minY }
    }
}

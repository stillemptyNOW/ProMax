import XCTest
import UIKit

final class PreviewCaptureTests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    @MainActor private func launch(_ scenario: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--promax-preview", scenario, "--promax-preview-theme", "oled", "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
        app.launch()
        return app
    }

    @MainActor private func wait(_ element: XCUIElement) {
        XCTAssertTrue(element.waitForExistence(timeout: 20), "Expected element: \(element)")
    }

    @MainActor private func waitForConversation(_ name: String,on app: XCUIApplication) {
        let header = app.descendants(matching:.any).matching(identifier:"conversation-header-title").firstMatch
        wait(header)
        XCTAssertEqual(header.label,name)
    }

    @MainActor private func waitForHistoryTail(_ id:Int,on app:XCUIApplication) -> XCUIElement? {
        let tail=element("message-\(id)",on:app)
        if tail.waitForExistence(timeout:12) { return tail }
        // A lazy list can initially be at a different scroll position.
        // Make one genuine move to the bottom, not repeated empty swipes.
        let scroll=app.scrollViews.matching(identifier:"conversation-scroll").firstMatch
        if scroll.exists { scroll.swipeUp() }
        if tail.waitForExistence(timeout:8) { return tail }
        // Fixture-only diagnostics: actual accessible hierarchy, no fake
        // screenshot/markers. Failing early avoids losing an entire result
        // bundle to 8 blind swipes per missing card, as in #32.
        let detail=String(app.debugDescription.prefix(16000))
        let attachment=XCTAttachment(string:detail)
        attachment.name="Diagnostic-MissingMessage-\(id)"
        attachment.lifetime = .keepAlways
        add(attachment)
        print("Synthetic conversation AX hierarchy (missing \(id)):\n\(detail)")
        XCTFail("Actual authenticated message tail missing: message-\(id)")
        return nil
    }

    @MainActor private func capture(_ name: String,screenshot:XCUIScreenshot?=nil) {
        let attachment = XCTAttachment(screenshot:screenshot ?? XCUIScreen.main.screenshot())
        attachment.name = "Preview-" + name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor private func assertGlassTranscriptUnderlay(_ screenshot:XCUIScreenshot,
                                                            header:XCUIElement,on app:XCUIApplication) {
        // Sample real rendered pixels, not a debug property. In the exact
        // overflowing synthetic conversation the underlapping transcript casts a soft
        // backdrop into the central strip immediately above the title. Avoid
        // the title, left/right system indicators, and bright glyphs.
        guard let image = screenshot.image.cgImage, !app.frame.isEmpty else {
            return XCTFail("No actual simulator pixels for glass underlay")
        }
        let screen = app.frame
        let strip = CGRect(x:screen.minX+screen.width*0.25,y:header.frame.minY-20,
                           width:screen.width*0.50,height:16)
        guard screen.contains(strip), !strip.intersects(header.frame) else {
            return XCTFail("Glass backdrop sample overlaps the toolbar or screen edge")
        }
        let sx=CGFloat(image.width)/screen.width, sy=CGFloat(image.height)/screen.height
        let pixels = CGRect(x:(strip.minX-screen.minX)*sx,y:(strip.minY-screen.minY)*sy,
                            width:strip.width*sx,height:strip.height*sy).integral
        guard let crop=image.cropping(to:pixels), crop.width > 0, crop.height > 0,
              crop.width <= 4000, crop.height <= 400 else {
            return XCTFail("Invalid glass backdrop pixel bounds: \(pixels)")
        }
        let width=crop.width, height=crop.height
        var rgba=[UInt8](repeating:0,count:width*height*4)
        let visibleFraction=rgba.withUnsafeMutableBytes { (bytes:UnsafeMutableRawBufferPointer) -> Double? in
            guard let pointer=bytes.baseAddress,
                  let context=CGContext(data:pointer,width:width,height:height,bitsPerComponent:8,
                                        bytesPerRow:width*4,space:CGColorSpaceCreateDeviceRGB(),
                                        bitmapInfo:CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return nil }
            context.interpolationQuality = .none
            context.draw(crop,in:CGRect(x:0,y:0,width:width,height:height))
            var softlyLit=0
            for i in stride(from:0,to:bytes.count,by:4) {
                let light=(Int(bytes[i])+Int(bytes[i+1])+Int(bytes[i+2]))/3
                if (3...96).contains(light) { softlyLit += 1 }
            }
            return Double(softlyLit)/Double(width*height)
        }
        guard let visibleFraction else { return XCTFail("Could not sample actual glass backdrop") }
        // A broad non-black visual witness, not an exact reference-color or
        // pixel-by-pixel golden assertion. #37 shows ~39% diffuse pixels here;
        // beta11's clipped transcript has none. Keep the authentic attachment
        // even if this assertion fails on a future simulator/runtime.
        XCTAssertGreaterThan(visibleFraction,0.05,"Glass header has no visible transcript underlay (softly lit fraction \(visibleFraction))")
    }

    @MainActor private func row(_ app: XCUIApplication, _ name: String) -> XCUIElement {
        let button = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
        if button.waitForExistence(timeout: 5) { return button }
        return app.staticTexts[name].firstMatch
    }

    @MainActor private func element(_ identifier:String,on app:XCUIApplication) -> XCUIElement {
        app.descendants(matching:.any).matching(identifier:identifier).firstMatch
    }

    @MainActor private func scrollViewport(_ scroll:XCUIElement,on app:XCUIApplication,composer:Bool) -> CGRect {
        let bounds = scroll.frame.intersection(app.frame)
        guard !bounds.isNull && !bounds.isEmpty else { return .zero }
        let nav = app.navigationBars.firstMatch
        let tab = app.tabBars.firstMatch
        var top = bounds.minY + 4
        var bottom = bounds.maxY - 4
        if nav.exists && nav.frame.intersects(bounds) { top = max(top,nav.frame.maxY+4) }
        if tab.exists && tab.isHittable && tab.frame.intersects(bounds) { bottom = min(bottom,tab.frame.minY-4) }
        if composer {
            let search = app.searchFields.firstMatch
            if search.exists && search.isHittable && search.frame.intersects(bounds) && search.frame.minY < bounds.minY+100 {
                top = max(top,search.frame.maxY+4)
            }
            // Measure actual interactive composer controls; never rely on the
            // send button in an empty draft or an AX layout container.
            for id in ["composer-input","composer-attachments"] {
                let control = element(id,on:app)
                if control.exists && control.frame.intersects(bounds) && control.frame.midY > bounds.midY {
                    bottom = min(bottom,control.frame.minY-4)
                }
            }
        }
        return CGRect(x:bounds.minX+1,y:top,width:max(0,bounds.width-2),height:max(0,bottom-top))
    }

    @MainActor private func fullFrame(_ element:XCUIElement,in viewport:CGRect) -> Bool {
        guard element.exists, !viewport.isNull, !viewport.isEmpty else { return false }
        let frame = element.frame
        return !frame.isNull && !frame.isEmpty && viewport.contains(frame)
    }

    @MainActor private func profileCoverViewport(_ scroll:XCUIElement,on app:XCUIApplication) -> CGRect {
        let edges = scroll.frame.intersection(app.frame)
        let content = scrollViewport(scroll,on:app,composer:false)
        guard !edges.isNull && !content.isEmpty else { return .zero }
        // The cover intentionally reaches both horizontal edges. Unlike
        // message cards it has no 1pt side gutter; only sub-point rounding
        // is tolerated. Keep the same strict vertical safe-area checks.
        return CGRect(x:edges.minX-0.5,y:content.minY,width:edges.width+1,height:content.height)
    }

    @MainActor private func profileCoverVisible(_ cover:XCUIElement,toggle:XCUIElement,
                                                  scroll:XCUIElement,on app:XCUIApplication) -> Bool {
        let viewport = profileCoverViewport(scroll,on:app)
        guard fullFrame(cover,in:viewport),fullFrame(toggle,in:viewport),toggle.isHittable else { return false }
        let visual = cover.frame
        let hit = toggle.frame
        return hit.width >= 44 && hit.height >= 44 &&
               visual.insetBy(dx:-0.5,dy:-0.5).contains(hit) &&
               abs(visual.midX-hit.midX) <= 1 && abs(visual.minY-hit.minY) <= 1
    }

    @MainActor private func popNativeNavigation(on app:XCUIApplication) {
        let nav=app.navigationBars.firstMatch
        wait(nav)
        guard let back=nav.buttons.allElementsBoundByIndex.first(where:{
            $0.isHittable && $0.frame.midX < app.frame.minX+app.frame.width*0.23
        }) else { return XCTFail("Native leading back button is unavailable") }
        back.tap()
    }

    @MainActor private func assertAvatarGeometry(_ contact:XCUIElement,header:XCUIElement) {
        let measurement = XCTNSPredicateExpectation(predicate:NSPredicate { object,_ in
            guard let element=object as? XCUIElement,let value=element.value as? String else { return false }
            return value.hasPrefix("avatar-disk:")
        },object:contact)
        XCTAssertEqual(XCTWaiter.wait(for:[measurement],timeout:6),.completed)
        guard let value=contact.value as? String else { return XCTFail("No measured avatar disk geometry") }
        let parts=value.split(separator:":")
        let values=parts.dropFirst().compactMap { Int($0) }.map { Double($0)/10.0 }
        guard parts.first == "avatar-disk",parts.count == 7,values.count == 6 else {
            return XCTFail("Invalid measured avatar geometry: \(value)")
        }
        // The actual disk remains a single 40pt circle inside a 44pt
        // centered label. The platform may pad the invisible link target.
        XCTAssertEqual(values[0],40,accuracy:1)
        XCTAssertEqual(values[1],40,accuracy:1)
        XCTAssertEqual(values[2],44,accuracy:1)
        XCTAssertEqual(values[3],44,accuracy:1)
        XCTAssertEqual(values[4],0,accuracy:1)
        XCTAssertEqual(values[5],0,accuracy:1)
        XCTAssertGreaterThanOrEqual(contact.frame.width,44,"The real toolbar profile control must have a 44pt hit width")
        XCTAssertGreaterThanOrEqual(contact.frame.height,44,"The real toolbar profile control must have a 44pt hit height")
        XCTAssertLessThanOrEqual(contact.frame.width,68)
        XCTAssertLessThanOrEqual(contact.frame.height,68)
        XCTAssertEqual(contact.frame.midY,header.frame.midY,accuracy:8)
        XCTAssertTrue(contact.isHittable)
    }

    @MainActor private func revealCard(_ title:String,messageID:Int,cardID:String,on app:XCUIApplication,preferCentered:Bool = false) -> XCUIScreenshot? {
        let bubble = element("message-\(messageID)",on:app)
        let card = element(cardID,on:app)
        let scroll = app.scrollViews.matching(identifier:"conversation-scroll").firstMatch
        guard scroll.waitForExistence(timeout:10) else { XCTFail("Conversation scroll missing for \(title)"); return nil }
        var candidate:(image:XCUIScreenshot,distance:CGFloat)?
        var recentFrame=CGRect.zero
        var recentViewport=CGRect.zero
        for attempt in 0..<8 {
            // Skip the expensive full AX viewport walk if this lazy row is
            // not instantiated. Move a bounded distance inside the middle
            // of the actual scroll area; the next iteration still measures
            // every geometry, label and hit condition before capture.
            if !bubble.exists {
                if let candidate { return candidate.image }
                let bounds=scroll.frame.intersection(app.frame)
                guard !bounds.isNull,bounds.height>160 else { break }
                let start=scroll.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.52))
                let step=messageID==208 ? -bounds.height*0.32 : bounds.height*0.32
                start.press(forDuration:0.08,thenDragTo:start.withOffset(CGVector(dx:0,dy:step)))
                continue
            }
            let viewport = scrollViewport(scroll,on:app,composer:true)
            recentViewport=viewport
            if bubble.exists && !bubble.frame.isEmpty && viewport.height > 100 {
                let frame = bubble.frame
                recentFrame=frame
                let visible = viewport.contains(frame)
                if frame.height > viewport.height || frame.width > viewport.width {
                    XCTFail("Bubble cannot fit whole in viewport: \(title), \(frame), \(viewport)")
                    return nil
                }
                if visible {
                    // A real, separately identifiable card must be inside the
                    // actual bubble, entirely visible and semantically correct.
                    guard card.waitForExistence(timeout:3) else {
                        XCTFail("Visible bubble has no media element \(cardID): \(title)")
                        return nil
                    }
                    guard card.label.contains(title), fullFrame(card,in:viewport),
                          frame.insetBy(dx:-1,dy:-1).contains(card.frame),
                          bubble.isHittable || card.isHittable else {
                        XCTFail("Card label/geometry/hit check failed: \(title), \(card.label), \(card.frame), \(viewport)")
                        return nil
                    }
                    if messageID == 208 {
                        let accept = app.buttons["Принять"].firstMatch
                        let decline = app.buttons["Отклонить"].firstMatch
                        guard accept.exists,decline.exists,!accept.isEnabled,!decline.isEnabled else {
                            XCTFail("Synthetic E2EE consent must remain visibly disabled")
                            return nil
                        }
                    }
                    // Capture the real validated frame BEFORE optionally
                    // centering it. A native fling can overshoot; never lose
                    // a previously whole image or keep oscillating.
                    let distance=abs(viewport.midY-frame.midY)
                    let screenshot=XCUIScreen.main.screenshot()
                    if let prior=candidate {
                        return distance < prior.distance ? screenshot:prior.image
                    }
                    // Once the whole card has passed every real geometry, label and hit
                    // check, do not introduce a composition-only gesture. Only the
                    // consent/header underlay pixel witness requests closer framing.
                    if !preferCentered || distance < 34 || attempt == 7 { return screenshot }
                    candidate=(image:screenshot,distance:distance)
                } else if let candidate {
                    // Exactly one optional framing move, not a second
                    // visibility search. The saved frame passed every guard.
                    return candidate.image
                }
                let delta = viewport.midY-frame.midY
                let step = max(-viewport.height*0.36,min(viewport.height*0.36,delta))
                let start = app.coordinate(withNormalizedOffset:.zero).withOffset(
                    CGVector(dx:viewport.midX-app.frame.minX,dy:viewport.midY-app.frame.minY))
                start.press(forDuration:0.08,thenDragTo:start.withOffset(CGVector(dx:0,dy:step)))
            } else {
                if let candidate { return candidate.image }
                // Older messages are above the initial bottom anchor.
                // For the newest card, first approach the bottom instead.
                if messageID == 208 { scroll.swipeUp() } else { scroll.swipeDown() }
            }
        }
        // No validated screenshot exists; report the real last geometry
        // instead of letting the exporter silently substitute another frame.
        XCTFail("Whole card not visible: \(title), bubble exists: \(bubble.exists), card exists: \(card.exists), last bubble \(recentFrame), viewport \(recentViewport)")
        return nil
    }

    @MainActor func testRichMediaConversation() {
        let app = launch("chats")
        let rich = row(app, "Саша")
        wait(rich)
        rich.tap()
        waitForConversation("Саша",on:app)
        wait(element("composer-attachments",on:app))
        guard waitForHistoryTail(208,on:app) != nil else { return }
        let tab=app.tabBars.firstMatch
        if tab.exists { XCTAssertFalse(tab.isHittable,"Rich conversation must not overlap the native tab bar") }
        // Preserve meaningful independent captures when another card fails;
        // every failed card still fails this XCTest and never gets a PNG.
        continueAfterFailure = true
        defer { continueAfterFailure = false }
        if let screenshot=revealCard("Запрос E2EE",messageID:208,cardID:"rich-card-consent",on:app,preferCentered:true) {
            capture("10-RichChat-Consent",screenshot:screenshot)
            // The validated tail frame of this existing, overflowing media
            // transcript has real messages behind the native glass header.
            // This witness does not depend on compact text wrapping or a
            // particular iPhone height; keep the original pixel threshold.
            let header=element("conversation-header-title",on:app)
            wait(header)
            assertGlassTranscriptUnderlay(screenshot,header:header,on:app)
        }
        if let screenshot=revealCard("Пропущенный звонок",messageID:207,cardID:"rich-card-missedCall",on:app) { capture("11-RichChat-MissedCall",screenshot:screenshot) }
        if let screenshot=revealCard("example.invalid",messageID:206,cardID:"message-link-206",on:app) { capture("12-RichChat-Link",screenshot:screenshot) }
        if let screenshot=revealCard("Планы_на_неделю.pdf",messageID:205,cardID:"rich-card-file",on:app) { capture("13-RichChat-File",screenshot:screenshot) }
        if let screenshot=revealCard("Видеокружок",messageID:204,cardID:"rich-card-video",on:app) { capture("14-RichChat-Video",screenshot:screenshot) }
        if let screenshot=revealCard("Стикер лисы",messageID:203,cardID:"rich-card-sticker",on:app) { capture("15-RichChat-Sticker",screenshot:screenshot) }
        if let screenshot=revealCard("Голосовое сообщение",messageID:202,cardID:"rich-card-voice",on:app) { capture("16-RichChat-Voice",screenshot:screenshot) }
        if let screenshot=revealCard("Иллюстрация гор и озера",messageID:201,cardID:"rich-card-photo",on:app) { capture("17-RichChat-Photo",screenshot:screenshot) }
    }

    @MainActor private func registration(on app:XCUIApplication,id:Int,scroll:XCUIElement) -> XCUIElement {
        let date = element("profile-registration-date",on:app)
        wait(date)
        XCTAssertEqual(date.label,"Дата регистрации")
        // The fixture's exact server response (1750000000000), not an
        // inferred date or placeholder. The capture locale is Russian/UTC.
        XCTAssertEqual(date.value as? String,"15.06.2025")
        let copy = element("profile-id-copy",on:app)
        wait(copy)
        XCTAssertEqual(copy.label,"Скопировать ID MAX \(id)")
        for _ in 0..<4 {
            if fullFrame(date,in:scrollViewport(scroll,on:app,composer:false)) && date.isHittable { break }
            scroll.swipeUp()
        }
        XCTAssertTrue(fullFrame(date,in:scrollViewport(scroll,on:app,composer:false)) && date.isHittable,
                      "Real registration-date row must be reachable and not covered by a toolbar")
        let tab = app.tabBars.firstMatch
        if tab.exists { XCTAssertFalse(tab.isHittable,"Pushed profile must not overlap the tab bar") }
        return date
    }

    @MainActor func testLocalArchiveAndRestore() {
        let app = launch("chats")
        let archive=element("native-chat-archive",on:app)
        let archivedChat=element("native-chat-row-47",on:app)
        let search=element("native-chat-search",on:app)
        wait(archive)
        wait(search)
        XCTAssertFalse(archivedChat.exists,"Local archive must be excluded from the normal list")
        search.tap()
        search.typeText("Старые проекты")
        let empty=element("native-chat-empty",on:app)
        wait(empty)
        XCTAssertFalse(archivedChat.exists,"Normal search must not reveal a locally archived chat")
        let initialClear=app.buttons["native-chat-search-clear"]
        wait(initialClear)
        initialClear.tap()
        search.tap()
        search.typeText("5")
        let lookup = app.buttons["Найти пользователя MAX по ID 5"]
        wait(lookup)
        XCTAssertFalse(element("native-chat-row-48",on:app).exists,
                       "Numeric ordinary search must not reveal the archived dialog")
        lookup.tap()
        let proceed=app.buttons["Открыть профиль MAX"]
        wait(proceed)
        XCTAssertFalse(element("profile-id-copy",on:app).exists,
                       "A known archived dialog needs explicit confirmation before directory profile navigation")
        proceed.tap()
        let warning=element("native-archived-lookup-warning",on:app)
        wait(warning)
        let copy=element("profile-id-copy",on:app)
        wait(copy)
        XCTAssertEqual(copy.label,"Скопировать ID MAX 5")
        let close=app.buttons["Закрыть"].firstMatch
        wait(close)
        close.tap()
        let closedProfile=XCTNSPredicateExpectation(predicate:NSPredicate { object,_ in
            guard let element=object as? XCUIElement else { return false }
            return !element.exists
        },object:warning)
        XCTAssertEqual(XCTWaiter.wait(for:[closedProfile],timeout:20),.completed,
                       "Archived lookup profile must dismiss before clearing search")
        let returnedSearch=app.textFields["native-chat-search"]
        wait(returnedSearch)
        XCTAssertEqual(returnedSearch.value as? String,"5","Returned search must retain the actual ID")
        let returnedClear=app.buttons["native-chat-search-clear"]
        wait(returnedClear)
        XCTAssertFalse(element("native-chat-row-48",on:app).exists)
        returnedClear.tap()
        let emptySearch=XCTNSPredicateExpectation(predicate:NSPredicate { object,_ in
            guard let field=object as? XCUIElement,field.exists,
                  let value=field.value as? String else { return false }
            // UIKit may expose an empty text field through its actual placeholder.
            // Do not accept any other value or an unavailable AX snapshot.
            return value.isEmpty || (field.placeholderValue == "Поиск по чатам или ID" &&
                                     value == "Поиск по чатам или ID")
        },object:returnedSearch)
        XCTAssertEqual(XCTWaiter.wait(for:[emptySearch],timeout:20),.completed,
                       "One real clear-button tap must empty the search field")
        XCTAssertFalse(returnedClear.exists,"Clear control must disappear when the query is empty")
        wait(archive)
        archive.tap()
        let title=element("native-chat-list-title",on:app)
        wait(title)
        XCTAssertEqual(title.label,"Архив чатов")
        wait(archivedChat)
        XCTAssertTrue(archivedChat.label.contains("Старые проекты"))
        let keyboard=app.keyboards.firstMatch
        let dismissed=XCTNSPredicateExpectation(predicate:NSPredicate { object,_ in
            guard let element=object as? XCUIElement else { return false }
            return !element.exists
        },object:keyboard)
        XCTAssertEqual(XCTWaiter.wait(for:[dismissed],timeout:6),.completed)
        // Keep the historical artifact label; this is now the actual
        // locally scoped archive, using only synthetic account/chat data.
        capture("18-ArchiveMock")

        let edit=element("native-chat-list-edit",on:app)
        wait(edit)
        edit.tap()
        archivedChat.tap()
        let restore=element("native-chat-list-archive-selection",on:app)
        wait(restore)
        XCTAssertTrue(restore.isEnabled && restore.isHittable)
        restore.tap()
        let removed=XCTNSPredicateExpectation(predicate:NSPredicate { object,_ in
            guard let item=object as? XCUIElement else { return false }
            return !item.exists
        },object:archivedChat)
        XCTAssertEqual(XCTWaiter.wait(for:[removed],timeout:8),.completed)
        let back=element("native-chat-list-back",on:app)
        wait(back)
        back.tap()
        wait(search)
        search.tap()
        search.typeText("Старые проекты")
        wait(archivedChat)
        XCTAssertTrue(archivedChat.label.contains("Старые проекты"))
    }

    @MainActor func testRichContactProfile() {
        let app = launch("chats")
        let tab = app.tabBars.buttons["Контакты"]
        wait(tab)
        tab.tap()
        let person = row(app,"Саша")
        wait(person)
        person.tap()
        wait(app.staticTexts["Тестовая сцена"])
        let scroll = app.scrollViews.matching(identifier:"profile-scroll").firstMatch
        wait(scroll)
        _ = registration(on:app,id:4,scroll:scroll)
        let hero = app.buttons.matching(identifier:"profile-hero-toggle").firstMatch
        let cover = element("profile-hero-cover",on:app)
        wait(hero)
        wait(cover)
        XCTAssertTrue(profileCoverVisible(cover,toggle:hero,scroll:scroll,on:app),
                      "Compact cover \(cover.frame), toggle \(hero.frame), viewport \(profileCoverViewport(scroll,on:app))")
        capture("19-ContactProfile")
        // Exercise the gesture actually requested, not just the accessible tap.
        // Begin on the avatar; its compact geometry is too small for a useful
        // canned element swipe. Endpoints are deltas in the screen viewport.
        // Snapshot fixed screen coordinates before a moving element is dragged.
        // Never derive an end point from its potentially expanding AX frame.
        func dragAvatar(y:CGFloat,dx:CGFloat,dy:CGFloat) {
            let frame=hero.frame, screen=app.frame
            XCTAssertTrue(hero.isHittable && !frame.isEmpty && screen.contains(frame))
            let point=CGPoint(x:frame.midX,y:frame.minY+frame.height*y)
            let end=CGPoint(x:point.x+dx,y:point.y+dy)
            XCTAssertTrue(screen.contains(point) && screen.contains(end))
            let origin=app.coordinate(withNormalizedOffset:CGVector(dx:0,dy:0))
            let from=origin.withOffset(CGVector(dx:point.x-screen.minX,dy:point.y-screen.minY))
            let to=origin.withOffset(CGVector(dx:end.x-screen.minX,dy:end.y-screen.minY))
            from.press(forDuration:0.08,thenDragTo:to)
        }
        // A missing AX button used to abort the value lookup before any
        // failure evidence was emitted. Record only on failure; a missing
        // button must still fail the original compact/expanded gate.
        func avatarFailure(_ stage:String,detail:String) {
            let screenshot = XCTAttachment(screenshot:XCUIScreen.main.screenshot())
            screenshot.name = "Diagnostic-Avatar-" + stage + "-Screen"
            screenshot.lifetime = .keepAlways
            add(screenshot)
            let anyHero = element("profile-hero-toggle",on:app)
            func state(_ element:XCUIElement) -> String {
                guard element.exists else { return "missing" }
                return "frame=\(element.frame), hittable=\(element.isHittable)"
            }
            let description = detail + "\nprofile nav=\(app.navigationBars["Профиль MAX"].exists), scroll=\(state(scroll)), cover=\(state(cover)), button=\(state(hero)), anyRole=\(state(anyHero))\n"
                + app.debugDescription
            let hierarchy = XCTAttachment(string:String(description.prefix(16000)))
            hierarchy.name = "Diagnostic-Avatar-" + stage + "-AX"
            hierarchy.lifetime = .keepAlways
            add(hierarchy)
        }
        let sidewaysStart=hero.frame
        dragAvatar(y:0.74,dx:84,dy:-9)
        let sidewaysValue=hero.exists ? hero.value as? String : nil
        if sidewaysValue != "Свёрнуто" {
            avatarFailure("Sideways",detail:"start=\(sidewaysStart), dx=84, dy=-9, value=\(String(describing:sidewaysValue))")
        }
        XCTAssertEqual(sidewaysValue,"Свёрнуто","A sideways drag must not open the avatar")
        let upwardStart=hero.frame
        dragAvatar(y:0.74,dx:0,dy:-90)
        let expanded = XCTNSPredicateExpectation(predicate:NSPredicate(format:"value == %@", "Развёрнуто"),object:hero)
        let outcome=XCTWaiter.wait(for:[expanded],timeout:5)
        if outcome != .completed {
            avatarFailure("Upward",detail:"start=\(upwardStart), dx=0, dy=-90, outcome=\(outcome)")
        }
        XCTAssertEqual(outcome,.completed,"Actual avatar gesture did not expand")
        let expandedWidth = app.frame.width * 0.82
        let geometry = XCTNSPredicateExpectation(predicate:NSPredicate { object,_ in
            guard let element = object as? XCUIElement else { return false }
            return element.frame.width > expandedWidth && element.frame.height > 180
        },object:cover)
        XCTAssertEqual(XCTWaiter.wait(for:[geometry],timeout:5),.completed)
        _ = registration(on:app,id:4,scroll:scroll)
        // Reach the cover again without dragging its own upper toggle.
        // Validate the actual full-bleed artwork and separate usable hit area.
        for _ in 0..<3 {
            if profileCoverVisible(cover,toggle:hero,scroll:scroll,on:app) { break }
            let start = scroll.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.64))
            let end = scroll.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.92))
            start.press(forDuration:0.08,thenDragTo:end)
        }
        XCTAssertTrue(profileCoverVisible(cover,toggle:hero,scroll:scroll,on:app),
                      "Expanded cover \(cover.frame), toggle \(hero.frame), viewport \(profileCoverViewport(scroll,on:app))")
        XCTAssertGreaterThan(cover.frame.height,hero.frame.height+1,
                             "Lower artwork must leave the profile actions independently tappable")
        capture("21-ContactProfileExpanded")
        // Reverse the direct gesture without dragging the actions below it.
        dragAvatar(y:0.5,dx:0,dy:100)
        let compact = XCTNSPredicateExpectation(predicate:NSPredicate(format:"value == %@", "Свёрнуто"),object:hero)
        XCTAssertEqual(XCTWaiter.wait(for:[compact],timeout:5),.completed)
        let compactWidth = app.frame.width * 0.55
        let compactGeometry = XCTNSPredicateExpectation(predicate:NSPredicate { object,_ in
            guard let element = object as? XCUIElement else { return false }
            return element.frame.width < compactWidth
        },object:cover)
        XCTAssertEqual(XCTWaiter.wait(for:[compactGeometry],timeout:5),.completed)
        // Keep the native accessible tap path covered independently of dragging.
        hero.tap()
        let tappedOpen = XCTNSPredicateExpectation(predicate:NSPredicate(format:"value == %@", "Развёрнуто"),object:hero)
        XCTAssertEqual(XCTWaiter.wait(for:[tappedOpen],timeout:5),.completed)
        hero.tap()
        let tappedClosed = XCTNSPredicateExpectation(predicate:NSPredicate(format:"value == %@", "Свёрнуто"),object:hero)
        XCTAssertEqual(XCTWaiter.wait(for:[tappedClosed],timeout:5),.completed)
        let title = app.buttons.matching(identifier:"profile-collapsed-title").firstMatch
        // Scroll until the real pinned action is visible and enabled. A
        // passive, hidden Text with matching identifier is not enough.
        for _ in 0..<3 {
            if title.exists && title.isHittable && title.isEnabled { break }
            let start = scroll.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.83))
            let end = scroll.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.24))
            start.press(forDuration:0.08,thenDragTo:end)
        }
        let pinned = XCTNSPredicateExpectation(predicate:NSPredicate { object,_ in
            guard let element=object as? XCUIElement else { return false }
            return element.exists && element.isHittable && element.isEnabled
        },object:title)
        XCTAssertEqual(XCTWaiter.wait(for:[pinned],timeout:6),.completed,app.debugDescription)
        _ = registration(on:app,id:4,scroll:scroll)
        XCTAssertTrue(title.isHittable && title.isEnabled)
        XCTAssertEqual(title.label,"Саша")
        let nav = app.navigationBars.firstMatch
        wait(nav)
        XCTAssertTrue(nav.frame.intersects(title.frame),"Pinned title must actually be on the visible navigation bar")
        XCTAssertLessThan(abs(title.frame.midX-app.frame.midX),26)
        capture("22-ContactProfileCollapsed")
        title.tap()
        let returnedViewport = profileCoverViewport(scroll,on:app)
        let returned = XCTNSPredicateExpectation(predicate:NSPredicate { object,_ in
            guard let item=object as? XCUIElement, item.exists, hero.exists else { return false }
            return returnedViewport.contains(item.frame) && hero.isHittable && (hero.value as? String) == "Свёрнуто"
        },object:cover)
        XCTAssertEqual(XCTWaiter.wait(for:[returned],timeout:8),.completed)
        XCTAssertTrue(profileCoverVisible(cover,toggle:hero,scroll:scroll,on:app),
                      "Tapping the pinned title must scroll to the actual compact cover")
        if title.exists { XCTAssertFalse(title.isHittable) }
        _ = registration(on:app,id:4,scroll:scroll)
        // The new content-pan arbitration must not suppress the separate
        // leading-screen-edge system back gesture. Finish the profile test
        // by returning to the same actual contacts navigation stack.
        if #available(iOS 26.0,*) {
            let frame = app.frame
            let origin = app.coordinate(withNormalizedOffset:CGVector(dx:0,dy:0))
            let from = origin.withOffset(CGVector(dx:2,dy:frame.height*0.55))
            let to = origin.withOffset(CGVector(dx:frame.width*0.8,dy:frame.height*0.55))
            from.press(forDuration:0.08,thenDragTo:to)
            XCTAssertTrue(app.navigationBars["Контакты"].waitForExistence(timeout:5),
                          "Leading-edge navigation must still return to contacts")
            XCTAssertFalse(scroll.exists)
        }
    }

    @MainActor func testCallHistory() {
        let app = launch("chats")
        let tab = app.tabBars.buttons["Звонки"]
        wait(tab)
        tab.tap()
        wait(app.staticTexts["Пропущенный"])
        capture("20-CallHistory")
    }

    @MainActor func testLogin() {
        let app = launch("login")
        wait(element("promax-brand-capsule",on:app))
        wait(app.staticTexts["Вход в MAX"])
        wait(app.buttons["Получить код"])
        capture("01-Login")
    }

    @MainActor func testChatListAndConversation() {
        let app = launch("chats")
        // The list must wait for the real synthetic GET272 response, not a
        // screenshot-only row. Verify one actual folder filter and restore All.
        let groups=element("native-folder-preview-groups",on:app)
        let all=element("native-folder-all",on:app)
        let alice = row(app, "Алиса")
        wait(groups)
        wait(all)
        groups.tap()
        let team=element("native-chat-row-42",on:app)
        wait(team)
        XCTAssertTrue(team.label.contains("Команда"))
        XCTAssertFalse(element("native-chat-row-41",on:app).exists)
        all.tap()
        wait(alice)
        XCTAssertFalse(element("native-chat-row-47",on:app).exists)
        wait(element("promax-brand-capsule",on:app))
        capture("02-ChatList")
        alice.tap()
        waitForConversation("Алиса",on:app)
        guard let last=waitForHistoryTail(115,on:app) else { return }
        // The real bubble must still expose the actual message body, not
        // just an invisible identifier or a row-width marker.
        let actualText=last.label.contains("До встречи!") || last.descendants(matching:.staticText)
            .matching(NSPredicate(format:"label CONTAINS %@","До встречи!")).firstMatch.exists
        XCTAssertTrue(actualText,"Actual message-115 text is missing from its accessible bubble")
        let header = element("conversation-header-title",on:app)
        XCTAssertLessThan(abs(header.frame.midX-app.frame.midX),18,"Conversation title should be centered")
        XCTAssertGreaterThanOrEqual(header.frame.width,app.frame.width*0.37)
        XCTAssertLessThanOrEqual(header.frame.width,app.frame.width*0.63)
        let chatTab = app.tabBars.firstMatch
        if chatTab.exists { XCTAssertFalse(chatTab.isHittable,"Conversation must not overlap the tab bar") }
        wait(app.staticTexts.matching(NSPredicate(format:"label CONTAINS %@", "Прочитано собеседником")).firstMatch)
        wait(app.staticTexts.matching(NSPredicate(format:"label CONTAINS %@", "Отправлено, подтверждено MAX")).firstMatch)
        let contact = app.descendants(matching:.any).matching(identifier:"conversation-contact-profile").firstMatch
        wait(contact)
        assertAvatarGeometry(contact,header:header)
        XCTAssertTrue(contact.label.contains("Профиль пользователя"))
        let input = element("composer-input",on:app)
        let attachments = element("composer-attachments",on:app)
        wait(input)
        wait(attachments)
        XCTAssertTrue(input.isHittable && attachments.isHittable)
        let chatScroll=app.scrollViews.matching(identifier:"conversation-scroll").firstMatch
        wait(chatScroll)
        XCTAssertTrue(fullFrame(last,in:scrollViewport(chatScroll,on:app,composer:true)),
                      "The latest actual text bubble must fit above the composer")
        let conversationScreenshot=XCUIScreen.main.screenshot()
        capture("03-Conversation",screenshot:conversationScreenshot)
        // This compact-text history can fit below the header on larger
        // devices. Preserve bottom alignment and all geometry checks here;
        // the mandatory pixel-underlay witness is in the overflowing rich
        // transcript test, using its authentic validated tail frame.
        // Exercise the real control near its top edge instead of merely
        // accepting a measured label or tapping the center of the disk.
        contact.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.08)).tap()
        wait(element("profile-contact-name",on:app))
        let scroll = app.scrollViews.matching(identifier:"profile-scroll").firstMatch
        wait(scroll)
        _ = registration(on:app,id:2,scroll:scroll)
        popNativeNavigation(on:app)
        waitForConversation("Алиса",on:app)
        if chatTab.exists { XCTAssertFalse(chatTab.isHittable,"Nested profile pop must not revive conversation tabs") }
        popNativeNavigation(on:app)
        wait(all)
        wait(alice)
        let restoredTab=app.tabBars.firstMatch
        wait(restoredTab)
        XCTAssertTrue(restoredTab.isHittable,"Native tab bar must restore when popping back to the chat list")
        XCTAssertFalse(element("native-chat-row-47",on:app).exists)
    }

    @MainActor func testComposerKeyboardKeepsControlsVisible() {
        let app = launch("chats")
        let alice = row(app,"Алиса")
        wait(alice)
        alice.tap()
        waitForConversation("Алиса",on:app)
        let input = element("composer-input",on:app)
        let attachments = element("composer-attachments",on:app)
        wait(input)
        wait(attachments)
        XCTAssertTrue(input.isHittable && input.isEnabled)
        input.tap()
        wait(app.keyboards.firstMatch)
        let draft = "Уже почти на месте"
        input.typeText(draft)
        let typed = XCTNSPredicateExpectation(predicate: NSPredicate(format:"value == %@", draft), object: input)
        XCTAssertEqual(XCTWaiter.wait(for:[typed],timeout:8), .completed, "Composer value: \(String(describing: input.value))")
        let send = element("composer-send",on:app)
        wait(send)
        let keyboard = app.keyboards.firstMatch
        wait(keyboard)
        for (identifier,control) in [("composer-send",send),("composer-input",input),("composer-attachments",attachments)] {
            // Measure once, before a failing assertion aborts this test. Never
            // use diagnostic attachments as the required passing screenshot.
            let hittable = control.isHittable
            let frame = control.frame
            let keyboardFrame = keyboard.frame
            let detail = "\(identifier): hittable=\(hittable), control=\(frame), keyboard=\(keyboardFrame)"
            if !hittable || !(frame.maxY <= keyboardFrame.minY+6) {
                let screen = XCTAttachment(screenshot:XCUIScreen.main.screenshot())
                screen.name = "Diagnostic-ComposerKeyboard-Screen"
                screen.lifetime = .keepAlways
                add(screen)
                let hierarchy = XCTAttachment(string:String(app.debugDescription.prefix(16000)))
                hierarchy.name = "Diagnostic-ComposerKeyboard-AX"
                hierarchy.lifetime = .keepAlways
                add(hierarchy)
            }
            XCTAssertTrue(hittable,detail)
            XCTAssertLessThanOrEqual(frame.maxY,keyboardFrame.minY+6,detail)
        }
        capture("23-ComposerKeyboard")
        // Do not send: this is a fixture-only typing and safe-area check.
    }

    @MainActor private func nativeControl(_ app: XCUIApplication, _ suffix: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: "promax.nativeCall." + suffix).firstMatch
    }

    @MainActor func testNativeCallIncomingSurface() {
        let app = launch("nativeCallIncoming")
        let identity = nativeControl(app, "identity")
        wait(identity)
        XCTAssertEqual(identity.label, "Алекс Мельников")
        let answer = nativeControl(app, "answer")
        let decline = nativeControl(app, "decline")
        wait(answer); wait(decline)
        XCTAssertTrue(answer.isHittable && decline.isHittable)
        XCTAssertFalse(nativeControl(app, "elapsed").exists)
        XCTAssertFalse(nativeControl(app, "mic").exists)
        capture("24-NativeCallIncoming")
    }

    @MainActor func testNativeCallOutgoingSurface() {
        let app = launch("nativeCallOutgoing")
        wait(nativeControl(app, "identity"))
        let cancel = nativeControl(app, "cancel")
        wait(cancel)
        XCTAssertTrue(cancel.isHittable)
        XCTAssertFalse(nativeControl(app, "answer").exists)
        XCTAssertFalse(nativeControl(app, "elapsed").exists)
        capture("25-NativeCallOutgoing")
    }

    @MainActor func testNativeCallActiveSurface() {
        let app = launch("nativeCallActive")
        wait(nativeControl(app, "identity"))
        wait(nativeControl(app, "elapsed"))
        let mic = nativeControl(app, "mic")
        let speaker = nativeControl(app, "speaker")
        let end = nativeControl(app, "end")
        wait(mic); wait(speaker); wait(end)
        XCTAssertTrue(mic.isHittable && speaker.isHittable && end.isHittable)
        XCTAssertFalse(nativeControl(app, "answer").exists)
        XCTAssertFalse(nativeControl(app, "voiceEffect").exists)
        capture("26-NativeCallActive")
    }

    @MainActor func testIncomingCall() {
        let app = launch("incomingCall")
        let alert = app.alerts["Входящий звонок"]
        wait(alert)
        wait(alert.buttons["Закрыть"])
        wait(alert.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Нативный ответ пока недоступен.")).firstMatch)
        XCTAssertFalse(alert.buttons["Принять"].exists)
        capture("04-IncomingCall")
    }

    @MainActor func testOfflineAndError() {
        let app = launch("offline")
        let alert = app.alerts["ProMax"]
        wait(alert)
        wait(alert.buttons["Закрыть"])
        capture("05-OfflineError")
        alert.buttons["Закрыть"].tap()
        wait(app.staticTexts["Нет соединения"])
        wait(app.buttons["Повторить подключение"])
        capture("06-Offline")
    }

    @MainActor func testContacts() {
        let app = launch("chats")
        let tab = app.tabBars.buttons["Контакты"]
        wait(tab)
        tab.tap()
        wait(app.navigationBars["Контакты"])
        wait(row(app, "Алиса"))
        capture("07-Contacts")
    }

    @MainActor func testSettingsAndLocalProfile() {
        let app = launch("chats")
        let tab = app.tabBars.buttons["Настройки"]
        wait(tab)
        tab.tap()
        wait(element("settings-open-search",on:app))
        let profile = row(app, "Мой профиль")
        wait(profile)
        let marker = element("preview-settings-appearance",on:app)
        wait(marker)
        XCTAssertEqual(marker.value as? String,"OLED Black (#000000)")
        XCTAssertFalse(app.staticTexts["Снимок: OLED Black (#000000)"].exists)
        let appearanceRow = row(app,"Оформление")
        wait(appearanceRow)
        XCTAssertTrue(appearanceRow.isHittable)
        let tabBar = app.tabBars.firstMatch
        wait(tabBar)
        XCTAssertLessThanOrEqual(appearanceRow.frame.maxY,tabBar.frame.minY+2,
                                 "First settings group must fit above the tab bar")
        capture("08-Settings")
        profile.tap()
        wait(app.navigationBars["Мой профиль MAX"])
        wait(app.staticTexts["Алекс"])
        let date = element("profile-registration-date",on:app)
        wait(date)
        XCTAssertEqual(date.label,"Дата регистрации")
        XCTAssertEqual(date.value as? String,"15.06.2025")
        let copy = element("profile-id-copy",on:app)
        wait(copy)
        XCTAssertEqual(copy.label,"Скопировать ID MAX 1")
        let profileNav = app.navigationBars["Мой профиль MAX"]
        XCTAssertTrue(date.isHittable && app.frame.contains(date.frame))
        XCTAssertGreaterThanOrEqual(date.frame.minY,profileNav.frame.maxY)
        let pushedTab = app.tabBars.firstMatch
        if pushedTab.exists { XCTAssertFalse(pushedTab.isHittable,"MAX profile must not overlap the tab bar") }
        XCTAssertFalse(app.staticTexts["Локальная подпись"].exists)
        XCTAssertFalse(app.staticTexts["Имя пользователя"].exists)
        let local = row(app,"Локальный профиль iPhone")
        wait(local)
        capture("09-Profile")
        local.tap()
        wait(app.staticTexts["Локальный профиль iPhone"])
        wait(app.staticTexts["Только на этом iPhone, не аккаунт MAX."])
        XCTAssertFalse(element("profile-registration-date",on:app).exists)
        XCTAssertFalse(element("profile-id-copy",on:app).exists)
    }
    @MainActor func testProMaxBadgeConsentAndRevocation() {
        let app = XCUIApplication()
        app.launchArguments = ["--promax-preview","chats","--promax-preview-theme","oled",
                               "--promax-badge-fixture","-AppleLanguages","(ru)","-AppleLocale","ru_RU"]
        app.launch()
        let tab = app.tabBars.buttons["Настройки"]
        wait(tab); tab.tap()
        let brand = element("preview-settings-appearance",on:app)
        wait(brand); brand.tap()
        let open = element("promax-badge-open",on:app)
        wait(open); open.tap()
        wait(element("promax-badge-fixture-marker",on:app))
        let consent = app.switches.matching(identifier:"promax-badge-consent").firstMatch
        wait(consent)
        XCTAssertEqual(consent.value as? String,"0")
        XCTAssertFalse(element("promax-badge-relationship",on:app).exists)
        capture("27-BadgeConsentOff")
        consent.tap()
        let accept = element("promax-badge-preview-accept",on:app)
        wait(accept); accept.tap()
        let badge = element("promax-badge-relationship",on:app)
        wait(badge)
        XCTAssertEqual(badge.label,"Значок ProMax, не проверка личности MAX")
        XCTAssertTrue(badge.isHittable && app.frame.contains(badge.frame))
        capture("28-BadgeRelationship")
        let revoke = element("promax-badge-preview-revoke",on:app)
        wait(revoke); revoke.tap()
        wait(element("promax-badge-hidden",on:app))
        XCTAssertFalse(badge.exists)
        capture("29-BadgeRevoked")
        consent.tap()
        XCTAssertEqual(consent.value as? String,"0")
        XCTAssertFalse(badge.exists)
    }

}

import AppKit
@testable import Nekox
import XCTest

@MainActor
final class TemplateTests: XCTestCase {
    private let host = HostConfig(id: "ffl", label: "ffl", local: false)
    private let place = AgentTemplatePlace(sessionId: "s-2", sessionName: "review", cwd: "/home/me/code/api")

    private func launcher(hasPlace: Bool = true, isOnline: Bool = true) -> AgentLauncherModel {
        let model = AgentLauncherModel(
            host: host, sessionName: "sprint", cwd: "/home/me/code/web", isAxon: true,
            axonHostID: "ffl", hasPlace: hasPlace, isOnline: isOnline
        )
        model.sessionID = "s-1"
        return model
    }

    private var review: AgentTemplate {
        AgentTemplate(id: "1", name: "Review PR", command: "clt", prompt: "/review-pr {pr}", params: ["pr"])
    }

    private var fixed: AgentTemplate { AgentTemplate(id: "2", name: "API", command: "clt", place: place) }

    func testOnlyNamesInBracesAreParameters() {
        XCTAssertEqual(TemplateText.params(in: "{分支} to {base-1}, {分支}"), ["分支", "base-1"])
        XCTAssertEqual(TemplateText.params(in: "{{pr}}"), ["pr"])
        for text in ["", "{}", "{ pr }", "{1}", "{\"a\":1}", "{pr", "pr}", "{-x}"] {
            XCTAssertEqual(TemplateText.params(in: text), [], text)
        }
        XCTAssertEqual(TemplateText.pieces(of: "a {b} c"), [.text("a "), .param("b"), .text(" c")])
    }

    func testDirectoriesAreShortened() {
        XCTAssertEqual(AgentTemplatePlace.abbreviated("/Users/me/x"), "~/x")
        XCTAssertEqual(AgentTemplatePlace.abbreviated("/home/me"), "~")
        XCTAssertEqual(AgentTemplatePlace.abbreviated("/srv/app"), "/srv/app")
        XCTAssertEqual(AgentTemplatePlace.abbreviated("~"), "~")
        XCTAssertEqual(place.shortLabel, "review · api")
    }

    func testTemplatesComeFirstAndTheirKeysWaitForThem() {
        let model = launcher()
        XCTAssertEqual(model.templates, .loading)
        XCTAssertNil(model.entry(at: 0), "1 would be Claude now and a template a moment later")
        model.setTemplates(.loaded([review, fixed]))
        XCTAssertEqual(model.entry(at: 0), .template(review))
        XCTAssertEqual(model.entries.count, 2 + model.presets.count)
        XCTAssertEqual(model.entry(at: 2), .preset(model.presets[0]))
        model.setTemplates(.failed("x"))
        XCTAssertEqual(model.entry(at: 0), .preset(model.presets[0]))
    }

    func testReloadKeepsTheSelection() {
        let model = launcher()
        model.setTemplates(.loaded([review, fixed]))
        model.moveDown()
        model.deletingID = "2"
        model.setTemplates(.loaded([fixed]))
        XCTAssertEqual(model.selectedTemplate, fixed)
        XCTAssertEqual(model.deletingID, "2")
        model.moveDown()
        XCTAssertNil(model.deletingID)
        model.setTemplates(.loaded([review, fixed]))
        XCTAssertNil(model.selectedTemplate)
        model.select(templateID: "1")
        XCTAssertEqual(model.selectedTemplate, review)
    }

    func testOnlyAMouseThatMovesSelects() {
        let model = launcher()
        let rest = CGPoint(x: 10, y: 10)
        model.restMouse(at: rest)
        model.hover(2, mouse: rest)
        XCTAssertEqual(model.selectedIndex, 0, "the list came up under the mouse")
        model.hover(2, mouse: CGPoint(x: 11, y: 10))
        XCTAssertEqual(model.selectedIndex, 2)
        model.deletingID = "x"
        model.hover(2, mouse: CGPoint(x: 12, y: 10))
        XCTAssertEqual(model.deletingID, "x", "still on the same row")
        model.moveUp()
        XCTAssertNil(model.deletingID)
        model.hover(2, mouse: CGPoint(x: 12, y: 10))
        XCTAssertEqual(model.selectedIndex, 1, "the list scrolled under the mouse")
    }

    func testFormLearnsTheSessionLater() {
        let launcher = launcher()
        let here = launcher.here
        launcher.sessionID = nil
        let form = TemplateFormModel(launcher: launcher)
        XCTAssertEqual(form.placeOptions, [.follow])
        launcher.sessionID = here?.sessionId
        XCTAssertEqual(form.placeOption, .follow)
        form.movePlace(by: 1)
        XCTAssertEqual(form.placeOption.place, here)
        XCTAssertNotNil(here)
    }

    func testOnAHostOnlyFixedTemplatesStart() {
        let model = launcher(hasPlace: false)
        model.setTemplates(.loaded([review, fixed]))
        XCTAssertNil(model.entry(at: 0))
        XCTAssertEqual(model.selectedTemplate, fixed)
        XCTAssertNil(model.here)
        let offline = launcher(isOnline: false)
        XCTAssertEqual(offline.templates, .unavailable)
        XCTAssertNil(offline.entry(at: 0))
    }

    func testStartNeedsEveryParameter() {
        let template = AgentTemplate(id: "1", name: "x", command: "c", prompt: "{a} {b}", params: ["a", "b"])
        let model = TemplateStartModel(template: template, launcher: launcher())
        model.values = ["1", " "]
        XCTAssertNil(model.filled)
        model.focusFirstMissing()
        XCTAssertEqual(model.focusedIndex, 1)
        model.values[1] = " 2 "
        XCTAssertEqual(model.filled, ["a": "1", "b": "2"])
        model.moveFocus(by: 1)
        XCTAssertEqual(model.focusedIndex, 0)
        XCTAssertEqual(model.placeLabel, "ffl · sprint · ~/code/web")
    }

    func testFormKeepsOrChangesThePlace() {
        let new = TemplateFormModel(launcher: launcher())
        XCTAssertEqual(new.placeOption, .follow)
        XCTAssertNil(new.checkedInput())
        new.name = " API "
        XCTAssertNil(new.checkedInput())
        XCTAssertEqual(new.field, .command)
        new.command = "clt"
        new.movePlace(by: 1)
        let input = new.checkedInput()
        XCTAssertEqual(input?.name, "API")
        XCTAssertEqual(input?.place, launcher().here)

        let edited = TemplateFormModel(editing: fixed, launcher: launcher())
        XCTAssertEqual(edited.placeOptions.count, 3)
        XCTAssertEqual(edited.placeOption, .keep(place))
        XCTAssertEqual(edited.checkedInput()?.place, place)
        let onHost = TemplateFormModel(launcher: launcher(hasPlace: false))
        XCTAssertEqual(onHost.placeOptions, [.follow])
    }

    func testKeys() {
        func route(_ code: UInt16, _ char: String, _ kind: OverlayKind, _ mods: NSEvent.ModifierFlags = []) -> FocusAction? {
            FocusRouter.route(
                KeyEventSnapshot(keyCode: code, modifierFlags: mods, charactersIgnoringModifiers: char),
                zone: .overlay(kind)
            )
        }
        XCTAssertEqual(route(45, "n", .agentLauncher), .overlayNewTemplate)
        XCTAssertEqual(route(14, "e", .agentLauncher), .overlayEditTemplate)
        XCTAssertEqual(route(2, "d", .agentLauncher), .overlayDeleteTemplate)
        XCTAssertNotEqual(route(2, "d", .attentionQueue), .overlayDeleteTemplate)
        for kind in [OverlayKind.templateStart, .templateForm, .templateFormPlace] {
            XCTAssertEqual(route(48, "\t", kind), .overlayNextField)
            XCTAssertEqual(route(48, "\t", kind, .shift), .overlayPreviousField)
            XCTAssertEqual(route(36, "\r", kind), .overlayConfirm)
            XCTAssertEqual(route(53, "\u{1b}", kind), .overlayDismiss)
        }
        XCTAssertNil(route(45, "n", .templateForm), "text goes to the field")
        XCTAssertNil(route(123, "", .templateForm), "the arrow moves the caret")
        XCTAssertEqual(route(124, "", .templateFormPlace), .overlayMoveRight)
    }

    func testInputForAxon() throws {
        let input = AgentTemplateInput(name: "n", command: "c", prompt: "p", place: nil)
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(input)) as? [String: String]
        XCTAssertEqual(json, ["name": "n", "command": "c", "prompt": "p"])
        let reply = #"{"id":"t","name":"n","command":"c","prompt":"{pr}","params":["pr"]}"#
        XCTAssertNil(try JSONDecoder().decode(AgentTemplate.self, from: Data(reply.utf8)).place)
    }
}

#if os(iOS)
import SwiftUI
import XCTest

@testable import Harbor

/// The app in the two sizes of an iPhone Duo, and changing between them while it runs.
@MainActor final class FoldTests: XCTestCase {
    static let outside = CGSize(width: 466, height: 678)
    static let inside = CGSize(width: 951, height: 669)
    static let turned = CGSize(width: 669, height: 951)
    private var window: UIWindow!
    private var host: UIHostingController<Dashboard>!
    private func open(_ model: Monitor, _ ui: Workspace, _ size: CGSize) async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        window = UIWindow(windowScene: scene)
        host = UIHostingController(rootView: Dashboard(model: model, ui: ui))
        window.rootViewController = host
        try await fold(size)
        window.makeKeyAndVisible()
        try await Task.sleep(for: .seconds(1.2))
    }
    private func fold(_ size: CGSize) async throws {
        window.traitOverrides.horizontalSizeClass = size.width < 600 ? .compact : .regular
        window.frame = CGRect(origin: .zero, size: size)
        window.layoutIfNeeded()
        try await Task.sleep(for: .seconds(1))
    }
    private func save(_ name: String) throws {
        guard let folder = ProcessInfo.processInfo.environment["FOLD_SHOTS"] else { return }
        let image = UIGraphicsImageRenderer(size: window.bounds.size).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        try XCTUnwrap(image.pngData()).write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
    }
    override func tearDown() async throws {
        window?.isHidden = true
        window = nil
    }
    func testDetailsSurviveFolding() async throws {
        let (model, ui) = (Monitor(), Workspace())
        try await open(model, ui, Self.inside)
        try save("open-overview")
        ui.go(.devices)
        try await Task.sleep(for: .milliseconds(500))
        ui.inspect(.devices, Demo.devices[0])
        try await Task.sleep(for: .seconds(1))
        try save("open-details")
        try await fold(Self.outside)
        XCTAssertEqual(ui.section, .devices)
        XCTAssertNotNil(ui.inspected, "Closing the phone keeps the open device")
        try save("closed-details")
        try await fold(Self.inside)
        XCTAssertEqual(ui.section, .devices)
        XCTAssertNotNil(ui.inspected, "Opening the phone keeps the open device")
        try await fold(Self.turned)
        XCTAssertNotNil(ui.inspected, "Turning the phone keeps the open device")
        try save("turned-details")
        try await fold(Self.inside)
        try await Task.sleep(for: .seconds(1))
        try save("back-details")
        ui.inspected = nil
        try await Task.sleep(for: .seconds(1))
        try save("open-devices")
    }
    func testPageAndSheetSurviveFolding() async throws {
        let (model, ui) = (Monitor(), Workspace())
        try await open(model, ui, Self.outside)
        try save("closed-overview")
        ui.go(.tunnels)
        try await Task.sleep(for: .seconds(1))
        try save("closed-vpn")
        try await fold(Self.inside)
        XCTAssertEqual(ui.section, .tunnels)
        try save("open-vpn")
        ui.edit(EditRequest(intent: .edit, row: Demo.rules[0]))
        try await Task.sleep(for: .seconds(1.5))
        let sheet = host.presentedViewController
        XCTAssertNotNil(sheet)
        try save("open-editor")
        try await fold(Self.outside)
        XCTAssertNotNil(ui.sheet)
        XCTAssertTrue(host.presentedViewController === sheet, "An unfinished edit stays open")
        try save("closed-editor")
        ui.sheet = nil
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(ui.section, .tunnels)
    }
    func testAssistantSurvivesFolding() async throws {
        let (model, ui) = (Monitor(), Workspace())
        try await open(model, ui, Self.outside)
        ui.ask()
        try await Task.sleep(for: .seconds(1.5))
        let conversation = try XCTUnwrap(host.presentedViewController, "A sheet on the closed phone")
        ui.edit(EditRequest(intent: .edit, row: Demo.rules[0]))
        try await Task.sleep(for: .seconds(1.5))
        XCTAssertTrue(host.presentedViewController === conversation)
        let review = try XCTUnwrap(conversation.presentedViewController, "A review opens on top of the conversation")
        try await fold(Self.inside)
        XCTAssertTrue(conversation.presentedViewController === review, "An unfinished review stays open")
        ui.sheet = nil
        try await Task.sleep(for: .seconds(2))
        XCTAssertNil(host.presentedViewController, "The conversation moves beside the page")
        XCTAssertTrue(ui.assistant)
        try save("open-assistant")
        try await fold(Self.turned)
        try save("turned-assistant")
        try await fold(Self.outside)
        try await Task.sleep(for: .seconds(1))
        XCTAssertNotNil(host.presentedViewController)
        ui.assistant = false
        try await Task.sleep(for: .seconds(1.5))
        XCTAssertNil(host.presentedViewController)
        // Settings makes way for the assistant.
        ui.sheet = .settings
        try await Task.sleep(for: .seconds(1.5))
        ui.sheet = nil
        ui.ask()
        ui.choosingAI = true
        try await Task.sleep(for: .seconds(2))
        XCTAssertNotNil(host.presentedViewController)
        XCTAssertTrue(ui.assistant)
        try save("closed-chooser")
    }
    func testRoom() {
        var room = Room(size: Self.inside)
        XCTAssertTrue(room.tight)
        XCTAssertFalse(room.bent)
        room.folded = true
        XCTAssertTrue(room.bent)
        XCTAssertEqual(room.half, 476)
        room.size = Self.turned
        XCTAssertFalse(room.bent)
        XCTAssertFalse(Room(size: CGSize(width: 1376, height: 1032)).tight)
        XCTAssertFalse(Room().tight)
    }
}
#endif

import XCTest
@testable import SessionsCore

final class LabelsTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("cs-labels-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testLabelsReadARepoALinkedWorktreeADetachedHeadAndAPlainFolder() throws {
        let fm = FileManager.default
        let repo = root.appendingPathComponent("shop")
        let linked = repo.appendingPathComponent(".git/worktrees/checkout")
        try fm.createDirectory(at: linked, withIntermediateDirectories: true)
        try fm.createDirectory(at: repo.appendingPathComponent("src/core"), withIntermediateDirectories: true)
        try "ref: refs/heads/main\n".write(to: repo.appendingPathComponent(".git/HEAD"), atomically: true, encoding: .utf8)
        XCTAssertEqual(Labels.labelsFor(cwd: repo.appendingPathComponent("src/core").path),
                       SessionLabel(project: "shop", branch: "main"))

        let wt = root.appendingPathComponent("wt-checkout")
        try fm.createDirectory(at: wt, withIntermediateDirectories: true)
        try "gitdir: \(linked.path)\n".write(to: wt.appendingPathComponent(".git"), atomically: true, encoding: .utf8)
        try "ref: refs/heads/checkout\n".write(to: linked.appendingPathComponent("HEAD"), atomically: true, encoding: .utf8)
        try "../..\n".write(to: linked.appendingPathComponent("commondir"), atomically: true, encoding: .utf8)
        XCTAssertEqual(Labels.labelsFor(cwd: wt.path), SessionLabel(project: "shop", branch: "checkout"))

        try "abc12340123456789abcdef0123456789abcdef0\n".write(to: repo.appendingPathComponent(".git/HEAD"), atomically: true, encoding: .utf8)
        XCTAssertEqual(Labels.labelsFor(cwd: repo.path), SessionLabel(project: "shop", branch: "abc1234"))

        let plain = root.appendingPathComponent("notes folder")
        try fm.createDirectory(at: plain, withIntermediateDirectories: true)
        XCTAssertEqual(Labels.labelsFor(cwd: plain.path).project, "notes folder")
    }
}

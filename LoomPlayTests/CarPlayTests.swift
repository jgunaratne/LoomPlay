import CarPlay
import XCTest

@testable import LoomPlay

final class CarPlayTests: XCTestCase {
  @MainActor
  func testCarPlayShowsTheSamePagesAsThePhone() async throws {
    let library = MusicLibrary()
    let scene = CarPlaySceneDelegate()
    scene.library = library
    scene.showLibrary()
    // Only the choice of source is left without music.
    XCTAssertEqual(scene.libraryTab.sections.count, 1)
    await library.add([try fixture("tone", "m4a")])
    let song = try XCTUnwrap(library.local.first)
    scene.showLibrary()
    func titles(_ template: CPListTemplate, _ section: Int) -> [String?] {
      template.sections[section].items.map { ($0 as? CPListItem)?.text }
    }
    XCTAssertEqual(titles(scene.libraryTab, 0), ["Play all", "Shuffle"])
    XCTAssertEqual(titles(scene.libraryTab, 1), ["Albums", "Artists", "Songs", "Genres"])
    XCTAssertEqual(titles(scene.libraryTab, 2), ["On this iPhone"])
    library.playlists.create(name: "Drive", songs: [song])
    scene.showLibrary()
    XCTAssertTrue(titles(scene.playlistsTab, 0).contains("Drive"))
    await library.remove(song)
  }
}

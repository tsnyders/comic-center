import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import YomiCore

private func thunder(_ routes: [FixtureTransport.Route]) -> (MangaThemesiaSource, FixtureTransport) {
    let transport = FixtureTransport(routes)
    var source = MangaThemesiaSource(site: .thunderScans, client: transport.client)
    source.now = { Date(timeIntervalSince1970: 1_797_589_800) }
    return (source, transport)
}

/// Serves a fixture for the site root, where WordPress answers searches. (`URL.path` drops trailing slashes,
/// so the other routes match without one.)
private func root(_ fixture: String) -> FixtureTransport.Route {
    { request in
        guard let path = request.url?.path, path.isEmpty || path == "/" else { return nil }
        return (200, [:], try Fixture.data(fixture))
    }
}

@Test func themesiaListingsReadCatalogueCards() async throws {
    let (source, transport) = thunder([route("/comics", "thunderscans/catalogue.html")])
    let popular = try await source.popular(page: 2)
    // The novel card is outside the catalogue path and the repeated card is dropped.
    #expect(popular.items.map(\.id) == ["comics/demonic-emperor", "comics/0086250808-i-got-the-weakest-class-dragon-tamer"])
    #expect(popular.items[0].title == "Demonic Emperor")
    #expect(popular.items[0].url?.absoluteString == "https://en-thunderscans.com/comics/demonic-emperor/")
    #expect(popular.items[0].coverURL?.absoluteString
        == "https://en-thunderscans.com/wp-content/uploads/2024/09/2026-05-16-01-38-06-1778938686956-210x300.jpg")
    // No title attribute: the .tt text; lazy cover from data-src.
    #expect(popular.items[1].title == "I Got The Weakest Class, Dragon Tamer!?")
    #expect(popular.items[1].coverURL?.absoluteString == "https://en-thunderscans.com/wp-content/uploads/2025/01/dragon-tamer-210x300.webp")
    #expect(popular.hasNextPage)

    _ = try await source.latest(page: 1)
    _ = try await source.byGenre(GenreOption(id: "29", name: "Action"), page: 3)
    let requests = transport.requests
    #expect(requests[0].url?.absoluteString.hasPrefix("https://en-thunderscans.com/comics/?") == true)
    #expect(requests[0].query("page") == ["2"] && requests[0].query("order") == ["popular"])
    #expect(requests[1].query("order") == ["update"])
    #expect(requests[2].query("genre[]") == ["29"] && requests[2].query("page") == ["3"])
    #expect(requests[0].value(forHTTPHeaderField: "Referer") == "https://en-thunderscans.com/")
}

@Test func themesiaSearchAndGenres() async throws {
    let (source, transport) = thunder([root("thunderscans/search.html"), route("/comics", "thunderscans/catalogue.html")])
    let page = try await source.search("rebirth", page: 1, filters: [])
    #expect(page.items.map(\.id) == ["comics/rebirth-my-vengeance-through-the-mirror"])
    #expect(!page.hasNextPage)
    #expect(transport.requests[0].query("s") == ["rebirth"] && transport.requests[0].query("paged") == ["1"])

    let genres = try await source.genres()
    #expect(genres == [
        GenreOption(id: "228", name: "Academy"), GenreOption(id: "29", name: "Action"), GenreOption(id: "41", name: "Fantasy"),
    ])
}

@Test func themesiaDetailAndChapters() async throws {
    let (source, transport) = thunder([route("/comics/rebirth-my-vengeance-through-the-mirror", "thunderscans/detail.html")])
    let id = "comics/rebirth-my-vengeance-through-the-mirror"
    let detail = try await source.detail(mangaID: id)
    #expect(detail.title == "Rebirth: My Vengeance Through The Mirror")
    #expect(detail.coverURL?.absoluteString
        == "https://en-thunderscans.com/wp-content/uploads/2025/07/2026-12-12-05-36-54-1797097014649.webp")
    #expect(detail.url?.absoluteString == "https://en-thunderscans.com/comics/rebirth-my-vengeance-through-the-mirror/")
    #expect(detail.author == "多拉格" && detail.artist == "多拉格")
    #expect(detail.status == .ongoing)
    #expect(detail.genres == ["Action", "Drama", "Fantasy"])
    let description = try #require(detail.description)
    #expect(description.hasPrefix("Fifty years after"))
    #expect(description.contains("\n") && !description.contains("not text"))

    let chapters = try await source.chapters(mangaID: id)
    // The coin-locked chapter 80 has no link and is skipped; ascending order.
    #expect(chapters.map(\.id) == [
        "after-rebirth-i-used-mirror-reversal-to-take-revenge-chapter-1",
        "after-rebirth-i-used-mirror-reversal-to-take-revenge-chapter-2-5",
        "rebirth-my-vengeance-through-the-mirror-chapter-77",
    ])
    #expect(chapters.map(\.number) == [1, 2.5, 77])
    #expect(chapters[0].title == "Chapter 1")
    #expect(chapters[0].uploadDate == Date(timeIntervalSince1970: 1_752_710_400))
    #expect(chapters[1].uploadDate == Date(timeIntervalSince1970: 1_752_796_800))
    #expect(chapters[2].uploadDate == Date(timeIntervalSince1970: 1_797_589_800 - 3 * 3600))
    #expect(chapters[0].url?.absoluteString
        == "https://en-thunderscans.com/after-rebirth-i-used-mirror-reversal-to-take-revenge-chapter-1/")
    #expect(transport.requests.allSatisfy {
        $0.url?.absoluteString == "https://en-thunderscans.com/comics/rebirth-my-vengeance-through-the-mirror/"
    })
}

@Test func themesiaPagesFromReaderScriptOrMarkup() async throws {
    let (source, transport) = thunder([
        route("/after-rebirth-i-used-mirror-reversal-to-take-revenge-chapter-1", "thunderscans/chapter.html"),
        route("/old-chapter-1", "thunderscans/chapter-rendered.html"),
    ])
    let pages = try await source.pageURLs(chapterID: "after-rebirth-i-used-mirror-reversal-to-take-revenge-chapter-1")
    #expect(pages.map(\.lastPathComponent) == ["01.webp", "02.webp", "03.webp"])
    #expect(pages[0].absoluteString == "https://en-thunderscans.com/wp-content/uploads/manga/1466cb03/01.webp")

    // An empty script image list falls back to the rendered reader.
    let rendered = try await source.pageURLs(chapterID: "old-chapter-1")
    #expect(rendered.map(\.absoluteString) == [
        "https://en-thunderscans.com/wp-content/uploads/manga/old/01.jpg",
        "https://en-thunderscans.com/wp-content/uploads/manga/old/02.jpg",
    ])
    #expect(source.imageHeaders == ["Referer": "https://en-thunderscans.com/"])

    for bad in ["", "../wp-admin", "comics//x", "x?y=1", "/comics/x"] {
        await #expect(throws: SourceError.self) { try await source.pageURLs(chapterID: bad) }
    }
    #expect(transport.requests.count == 2)
}

@Test func themesiaDatesAndNumbers() {
    let now = Date(timeIntervalSince1970: 1_797_589_800)
    #expect(MangaThemesiaSource.date("July 17, 2025", now: now) == Date(timeIntervalSince1970: 1_752_710_400))
    #expect(MangaThemesiaSource.date("2 days ago", now: now) == now.addingTimeInterval(-2 * 86400))
    #expect(MangaThemesiaSource.date("5 mins ago", now: now) == now.addingTimeInterval(-300))
    #expect(MangaThemesiaSource.date("soon", now: now) == nil)
    #expect(MangaThemesiaSource.number("Chapter 12.5") == 12.5)
    #expect(MangaThemesiaSource.number("x-chapter-3-1") == 3.1)
    #expect(MangaThemesiaSource.number("Prologue") == nil)
}

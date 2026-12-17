import SwiftUI
import YomiCore

/// The banner (.g-detail__banner): the cover blurred behind the sharp cover and a
/// strong-glass panel with the title, metadata, synopsis, actions and tags.
struct TitleHeader: View {
    let page: TitleDetailPage
    let detail: TitleDetailModel
    let read: (ChapterRecord) -> Void

    var body: some View {
        HStack(alignment: .bottom, spacing: 22) {
            cover
            TitleInfoPanel(page: page, detail: detail, read: read)
        }
        .padding(22)
        // Grows past the design's 250pt when the synopsis is expanded.
        .frame(maxWidth: .infinity, minHeight: 250, alignment: .bottomLeading)
        .background { banner }
        .clipShape(RoundedRectangle(cornerRadius: YomiTheme.Radius.lg, style: .continuous))
    }

    private var cover: some View {
        let shape = RoundedRectangle(cornerRadius: YomiTheme.Radius.cover, style: .continuous)
        return CoverImage(url: page.manga.coverURL, sourceID: page.manga.sourceID)
            .frame(width: 136, height: 204)
            .clipShape(shape)
            // A shape's shadow is cheap; a shadow on the image would render offscreen.
            .background(shape.fill(YomiTheme.Palette.surface2.color).shadow(color: .black.opacity(0.35), radius: 18, y: 10))
    }

    private var banner: some View {
        CoverImage(url: page.manga.coverURL, sourceID: page.manga.sourceID)
            .blur(radius: 40, opaque: true)
            .overlay {
                LinearGradient(
                    colors: [YomiTheme.Palette.canvas.color.opacity(0.1), YomiTheme.Palette.canvas.color.opacity(0.6)],
                    startPoint: .top, endPoint: .bottom)
            }
    }
}

private struct TitleInfoPanel: View {
    let page: TitleDetailPage
    let detail: TitleDetailModel
    let read: (ChapterRecord) -> Void
    @State private var showsFullSynopsis = false

    /// "AUTHOR · 263 CH · ASURA SCANS" (the style uppercases it).
    private var metaLine: String {
        let manga = page.manga
        var parts: [String] = []
        for name in [manga.author, manga.artist] {
            if let name, !name.isEmpty, !parts.contains(name) { parts.append(name) }
        }
        parts.append("\(page.chapterCount) ch")
        parts.append(SourceRegistry.name(of: manga.sourceID))
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(page.manga.title)
                .yomiText(YomiTheme.displayS)
                .foregroundStyle(YomiTheme.Palette.text1.color)
                .lineLimit(2)
            Text(metaLine)
                .yomiText(YomiTheme.meta)
                .foregroundStyle(YomiTheme.Palette.text2.color)
                .lineLimit(1)
            synopsis
            TitleActionRow(page: page, detail: detail, read: read)
            TagRow(status: page.manga.status, genres: page.manga.genres)
        }
        .padding(.vertical, 16)
        .padding(.horizontal, 18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(
            .regular.tint(YomiTheme.Palette.glassFillStrong.color),
            in: RoundedRectangle(cornerRadius: YomiTheme.Radius.md, style: .continuous))
    }

    @ViewBuilder
    private var synopsis: some View {
        if let text = page.manga.description, !text.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                Text(text)
                    .yomiText(YomiTheme.bodyS)
                    .foregroundStyle(YomiTheme.Palette.text2.color)
                    .lineLimit(showsFullSynopsis ? nil : 3)
                    .textSelection(.enabled)
                if text.count > 240 {
                    Button(showsFullSynopsis ? "Less" : "More") { showsFullSynopsis.toggle() }
                        .buttonStyle(.link)
                        .controlSize(.small)
                }
            }
        }
    }
}

/// Continue or Start, Download (not yet) and the library control.
private struct TitleActionRow: View {
    let page: TitleDetailPage
    let detail: TitleDetailModel
    let read: (ChapterRecord) -> Void

    private var continueTitle: String {
        guard let resume = page.resume else { return "Start" }
        let verb = resume.isStart ? "Start" : "Continue"
        return resume.chapter.numberText.map { "\(verb) · Ch \($0)" } ?? verb
    }

    var body: some View {
        HStack(spacing: 8) {
            Button {
                if let chapter = page.resume?.chapter { read(chapter) }
            } label: {
                Label(continueTitle, image: YomiIcon.play.rawValue)
            }
            .buttonStyle(.glassProminent)
            .tint(YomiTheme.Palette.signal.color)
            .disabled(page.resume == nil)

            // Downloads arrive in a later step.
            Button {} label: {
                Label("Download", image: YomiIcon.download.rawValue)
            }
            .buttonStyle(.glass)
            .disabled(true)
            .help("Coming soon")

            LibraryControl(page: page, detail: detail)
        }
    }
}

/// "Add to Library", or "In Library" with the categories, a new category and Remove.
private struct LibraryControl: View {
    @Environment(AppModel.self) private var app
    let page: TitleDetailPage
    let detail: TitleDetailModel
    @State private var isNamingCategory = false
    @State private var categoryName = ""
    @State private var confirmsRemoval = false

    var body: some View {
        Group {
            if page.manga.inLibrary {
                menu
            } else {
                Button {
                    Task {
                        await detail.addToLibrary()
                        app.refreshLibraryCount()
                    }
                } label: {
                    Label("Add to Library", image: YomiIcon.plus.rawValue)
                }
                .buttonStyle(.glass)
            }
        }
        .alert("New Category", isPresented: $isNamingCategory) {
            TextField("Name", text: $categoryName)
            Button("Add") { detail.addToNewCategory(named: categoryName) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("\(page.manga.title) is added to it.")
        }
        .confirmationDialog("Remove \(page.manga.title) from your library?", isPresented: $confirmsRemoval) {
            Button("Remove", role: .destructive) {
                Task {
                    await detail.removeFromLibrary()
                    app.refreshLibraryCount()
                }
            }
        } message: {
            Text("Its chapters and reading progress are kept.")
        }
    }

    private var menu: some View {
        Menu {
            if !page.categories.isEmpty {
                Section("Categories") {
                    ForEach(page.categories, id: \.id) { category in
                        toggle(category)
                    }
                }
            }
            Button("New Category…") {
                categoryName = ""
                isNamingCategory = true
            }
            Divider()
            Button("Remove from Library…", role: .destructive) { confirmsRemoval = true }
        } label: {
            Label("In Library", image: YomiIcon.check.rawValue)
        }
        .menuStyle(.button)
        .buttonStyle(.glass)
        .fixedSize()
    }

    private func toggle(_ category: CategoryRecord) -> some View {
        let id = category.id ?? 0
        let isOn = Binding(
            get: { page.categoryIDs.contains(id) },
            set: { detail.setCategory(id, contains: $0) })
        return Toggle(category.name, isOn: isOn)
    }
}

/// The status, then the genres, as uppercase pills; scrolls sideways when there are many.
private struct TagRow: View {
    let status: MangaStatus
    let genres: [String]

    var body: some View {
        if status != .unknown || !genres.isEmpty {
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    if status != .unknown {
                        pill(status.rawValue, color: YomiTheme.Palette.signal.color)
                    }
                    ForEach(genres, id: \.self) { genre in
                        pill(genre, color: YomiTheme.Palette.text2.color)
                    }
                }
            }
            .scrollIndicators(.hidden)
        }
    }

    private func pill(_ text: String, color: Color) -> some View {
        Text(text)
            .yomiText(YomiTheme.metaSm)
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Capsule().strokeBorder(color.opacity(0.35)))
    }
}

import TVServices

/**
 * The Top Shelf over AIOStreams' icon on the home screen: Continue Watching
 * and Next Up, from the list the app saved when the page last sent it, or
 * one Continue Watching row where the page merges them, as its home page does.
 * Set to a carousel, the same titles full screen, as the TV app shows its own.
 * Selecting a title opens its page in the app; Play plays it from where it
 * stopped. With nothing to show, tvOS shows the app's Top Shelf image.
 */
final class ContentProvider: TVTopShelfContentProvider {
    override func loadTopShelfContent(completionHandler: @escaping (TVTopShelfContent?) -> Void) {
        // The app writes a list, even an empty one, whenever the page sends it. With none where this
        // extension can read it (the app not opened since it was installed, or a signing that gave
        // the two no App Group in common), tvOS shows the Top Shelf image; the app menu's Top Shelf
        // lines list both sides' groups, and what this extension noted here and why (`noteAsked`), which
        // reaches the app only through a group they share.
        // Off in the page's Top Shelf setting (patches/web/0104): the Top Shelf image, as with nothing to show.
        // With no list in any group, the extension's own copy of the last one it read stands in, as after an
        // update that left the App Groups empty until the app runs.
        let groups = "\(TopShelfStore.entitled.count) App Groups, \(TopShelfStore.folders.count) containers"
        let snapshot: TopShelfStore.Snapshot
        let from: String
        if TopShelfStore.hasList {
            snapshot = TopShelfStore.remember()
            from = "the app's list (\(groups))"
        } else if let kept = TopShelfStore.remembered() {
            snapshot = kept
            from = "its own copy, no list in its \(groups)"
        } else {
            TopShelfStore.noteAsked(shown: 0, why: "no list in its \(groups) and no copy of its own")
            return completionHandler(nil)
        }
        let style = TopShelfStyle(rawValue: snapshot.style) ?? .thumbnails
        guard style != .off else {
            TopShelfStore.noteAsked(shown: 0, why: "off in the Top Shelf setting; from \(from)")
            return completionHandler(nil)
        }
        let items = snapshot.items
        posters = style == .posters
        // The rows' titles in the page's language, as its home page words them.
        let text = TopShelfText.text(for: snapshot.language)
        if style == .carousel {
            return completionHandler(carousel(items, text: text, from: from))
        }
        // With the page's "Merge Continue Watching and Next Up" on, one row in the home page's order.
        let sections = (snapshot.merged
            ? [section(text.continueWatching, items)]
            : [
                section(text.continueWatching, items.filter(\.resumes)),
                section(text.nextUp, items.filter { !$0.resumes }),
            ]).compactMap { $0 }
        let shown = sections.reduce(0) { $0 + $1.items.count }
        let pictured = items.filter { item in
            let address: String? = (posters ? item.poster : nil) ?? item.image
            return address.flatMap(URL.init(string:)) != nil
        }.count
        let unlinked = items.filter { $0.playURL == nil }.count
        var why = "\(items.count) in \(from), \(style.rawValue)"
        why += snapshot.merged ? ", one row" : ", \(sections.count) rows"
        why += ", \(pictured) with a picture"
        if unlinked > 0 { why += ", \(unlinked) without a link" }
        if items.isEmpty { why += "; the list is empty (nothing in Continue Watching or Next Up)" }
        TopShelfStore.noteAsked(shown: shown, why: why)
        completionHandler(sections.isEmpty ? nil : TVTopShelfSectionedContent(sections: sections))
    }

    /**
     * The carousel: the list in the page's order, newest first, one title per page of the carousel. Each shows
     * the picture the app drew of its movie or show (`TopShelfCarousel`), else its landscape poster or backdrop
     * (`TopShelfItem.art`), never an episode's still; without such art, a movie keeps its thumbnail and an episode
     * its show's poster. Above the title, the row it's from and the episode; under it, its overview and running time.
     */
    private func carousel(_ items: [TopShelfItem], text: TopShelfText, from: String) -> TVTopShelfContent? {
        let shown = items.compactMap { carouselItem($0, text: text) }
        let drawn = items.filter { $0.carouselFileName.flatMap(TopShelfStore.carouselFile(named:)) != nil }.count
        let unlinked = items.filter { $0.playURL == nil }.count
        var why = "\(items.count) in \(from), carousel, \(drawn) with their drawn picture"
        if unlinked > 0 { why += ", \(unlinked) without a link" }
        if items.isEmpty { why += "; the list is empty (nothing in Continue Watching or Next Up)" }
        TopShelfStore.noteAsked(shown: shown.count, why: why)
        // The details style, as NuvioTVOS uses: tvOS lays no buttons over the picture, as it does in the
        // actions style.
        return shown.isEmpty ? nil : TVTopShelfCarouselContent(style: .details, items: shown)
    }

    private func carouselItem(_ item: TopShelfItem, text: TopShelfText) -> TVTopShelfCarouselItem? {
        guard let play = item.playURL else { return nil }
        let shelf = TVTopShelfCarouselItem(identifier: item.id)
        shelf.title = item.title
        // "Continue watching · S1 E3": why it's here, and which episode.
        let row = item.resumes ? text.continueWatching : text.nextUp
        shelf.contextTitle = [row, item.episodeLabel].compactMap { $0 }.joined(separator: " · ")
        shelf.summary = item.overview
        if let durationMs = item.durationMs, durationMs > 0 { shelf.duration = durationMs / 1000 }
        if let file = item.carouselFileName.flatMap(TopShelfStore.carouselFile(named:)) {
            // The app's own picture (`TopShelfCarousel`): the backdrop with the logo, drawn for a 4K screen.
            shelf.setImageURL(file, for: .screenScale1x)
            shelf.setImageURL(file, for: .screenScale2x)
        } else if let art = item.art {
            // Until it's drawn: the landscape poster, which carries the title. The page asks for 1920 wide;
            // twice that for a 4K screen, where the server has it.
            if let url = URL(string: art) { shelf.setImageURL(url, for: .screenScale1x) }
            if let url = URL(string: TopShelfStore.sized(art, width: TopShelfStore.artWidth * 2)) {
                shelf.setImageURL(url, for: .screenScale2x)
            }
        } else if let url = (item.episode ? item.poster : item.image).flatMap(URL.init(string:)) {
            // An episode's picture here is its still, so its show's poster instead.
            shelf.setImageURL(url, for: .screenScale1x)
            shelf.setImageURL(url, for: .screenScale2x)
        }
        // Two buttons: Play, from where it stopped, and More Info, the title's page, which a click opens
        // in the other styles.
        shelf.playAction = TVTopShelfAction(url: play)
        if let details = item.detailsURL { shelf.displayAction = TVTopShelfAction(url: details) }
        return shelf
    }

    private func section(_ title: String, _ items: [TopShelfItem]) -> TVTopShelfItemCollection<TVTopShelfSectionedItem>? {
        let shown = items.compactMap(shelfItem)
        guard !shown.isEmpty else { return nil }
        let section = TVTopShelfItemCollection(items: shown)
        section.title = title
        return section
    }

    /// The page's Top Shelf setting is posters: each title's movie or show poster, for those that have one.
    private var posters = false

    private func shelfItem(_ item: TopShelfItem) -> TVTopShelfSectionedItem? {
        guard let play = item.playURL else { return nil }
        let shelf = TVTopShelfSectionedItem(identifier: item.id)
        shelf.title = item.label
        // A title without a poster keeps its picture, in the poster's shape so the row lines up.
        let poster = posters ? item.poster : nil
        shelf.imageShape = posters ? .poster : .hdtv
        if let image = (poster ?? item.image).flatMap(URL.init(string:)) {
            shelf.setImageURL(image, for: .screenScale1x)
            shelf.setImageURL(image, for: .screenScale2x)
        }
        if let progress = item.progress { shelf.playbackProgress = progress }
        shelf.playAction = TVTopShelfAction(url: play)
        shelf.displayAction = TVTopShelfAction(url: item.detailsURL ?? play)
        return shelf
    }
}

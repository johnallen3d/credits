import Foundation

// The subset of the credits JSON API (openapi.json) the launcher shows.

enum Kind: String, Decodable {
    case movie, tv, person
    /// Pages inside a show, which the API never sends as a kind: a season and
    /// an episode.
    case season, episode
    /// A movie's or show's full cast and crew; `SearchHit.of` says which.
    case credits
}

struct SearchResults: Decodable {
    let results: [SearchHit]
}

struct SearchHit: Decodable, Identifiable, Hashable {
    let kind: Kind
    let id: Int
    let title: String?
    let name: String?
    let year: String?
    let overview: String?
    let inTheaters: Bool?
    let posterUrl: String?
    let profileUrl: String?
    let knownForDepartment: String?
    let knownFor: [KnownFor]?
    /// A list entry's own line under its name, in place of `summary`.
    var info: String? = nil
    /// For a season or episode, its season number; `id` is the show's.
    var season: Int? = nil
    /// For an episode, its number within the season.
    var episode: Int? = nil
    /// For a cast and crew page, whether it's a movie's or a show's.
    var of: Kind? = nil

    var displayName: String { title ?? name ?? "Untitled" }
    var imageUrl: String? { posterUrl ?? profileUrl }
    /// A movie or show, which can go on lists.
    var isTitle: Bool { kind == .movie || kind == .tv }

    /// The type badge, as on the web's search results.
    var kindLabel: String {
        switch kind {
        case .movie: return "Movie"
        case .tv: return "TV show"
        case .person: return "Person"
        case .season: return "TV season"
        case .episode: return "Episode"
        case .credits: return "Cast & crew"
        }
    }

    /// A title's overview, or a person's department and best-known titles, as on the web.
    var summary: String? {
        if let info { return info.isEmpty ? nil : info }
        switch kind {
        case .movie, .tv, .season, .episode, .credits: return overview.flatMap { $0.isEmpty ? nil : $0 }
        case .person:
            let titles = (knownFor ?? []).map { k in k.year.map { "\(k.title) (\($0))" } ?? k.title }
                .joined(separator: ", ")
            switch (knownForDepartment, titles.isEmpty) {
            case (let d?, false): return "\(d) · known for \(titles)"
            case (let d?, true): return d
            case (nil, false): return "Known for \(titles)"
            case (nil, true): return nil
            }
        }
    }

    /// A credit on a detail page, to open as a page of its own.
    init(kind: Kind, id: Int, title: String? = nil, name: String? = nil, year: String? = nil,
         posterUrl: String? = nil, info: String? = nil, season: Int? = nil, episode: Int? = nil,
         of: Kind? = nil) {
        self.kind = kind
        self.id = id
        self.title = title
        self.name = name
        self.year = year
        self.posterUrl = posterUrl
        self.info = info
        self.season = season
        self.episode = episode
        self.of = of
        overview = nil
        inTheaters = nil
        profileUrl = nil
        knownForDepartment = nil
        knownFor = nil
    }

    static func == (a: SearchHit, b: SearchHit) -> Bool {
        a.kind == b.kind && a.id == b.id && a.season == b.season && a.episode == b.episode && a.of == b.of
    }
    func hash(into h: inout Hasher) {
        h.combine(kind); h.combine(id); h.combine(season); h.combine(episode); h.combine(of)
    }
}

struct KnownFor: Decodable {
    let title: String
    let year: String?
}

struct Metadata: Decodable {
    let state: String
    let fetchedAt: String
}

struct TitleDetail: Decodable {
    let kind: Kind
    let id: Int
    let title: String
    let tagline: String?
    let overview: String?
    let year: String?
    let status: String?
    let genres: [String]
    let runtimeMinutes: Int?
    let seasons: Int?
    let episodes: Int?
    let releases: Releases?
    let posterUrl: String?
    /// A wide still from the title, shown above its page.
    let backdropUrl: String?
    let ratings: Ratings?
    let whereToWatch: WhereToWatch?
    /// Movies in theaters only: where to look up showtimes.
    let showtimesUrl: String?
    let keyCrew: [KeyCrew]
    /// Top-billed cast only; the rest are on the cast and crew page.
    let cast: [Credit]
    /// Everyone on the cast and crew page.
    let castTotal: Int?
    let crewTotal: Int?
    let metadata: Metadata
    let marks: TitleMarks?
    /// On To watch only: tags naming who or what recommended it.
    var sources: [String]?
    /// TV only: regular seasons first, specials (season 0) last.
    let seasonList: [SeasonSummary]?
    /// TV only. Replaced by the server's reply when something in the show is
    /// marked here.
    var watched: WatchedMarks?
}

extension TitleDetail {
    /// Whether the cast and crew page lists more than this page does, as the web
    /// offers it.
    var hasMoreCredits: Bool {
        (castTotal ?? cast.count) > min(cast.count, Detail.castShown) || (crewTotal ?? 0) > 0
    }

    var creditsHit: SearchHit { SearchHit(kind: .credits, id: id, title: title, year: year, of: kind) }
}

/// Everyone credited on a title, crew grouped by department.
struct TitleCredits: Decodable {
    let kind: Kind
    let id: Int
    let title: String
    let year: String?
    let cast: [Credit]
    let crew: [CrewDepartment]
    let metadata: Metadata
}

struct CrewDepartment: Decodable, Hashable {
    let name: String
    let people: [Credit]
}

struct SeasonSummary: Decodable, Hashable {
    let number: Int
    let name: String
    let year: String?
    let episodeCount: Int?
}

/// A show's watched marks, for hiding spoilers as the web does. Marks cover
/// what's under them: a watched show its seasons, a watched season its episodes.
struct WatchedMarks: Decodable {
    let state: String
    let show: Bool
    let seasons: [Int]
    let episodes: [EpisodeMark]

    func season(_ n: Int) -> Bool { show || seasons.contains(n) }

    func episode(_ season: Int, _ n: Int) -> Bool {
        self.season(season) || episodes.contains { $0.season == season && $0.number == n }
    }

    /// Whether the episode's own mark came from what played on the Apple TV.
    func fromAppleTV(_ season: Int, _ n: Int) -> Bool {
        episodes.contains { $0.season == season && $0.number == n && $0.appleTv }
    }

    /// The share of a season in progress watched, as the web shows it: nil when
    /// none or all of it is.
    func percent(_ season: Int, of count: Int?) -> Int? {
        guard let total = count, total > 0, !self.season(season) else { return nil }
        let seen = episodes.filter { $0.season == season && $0.number <= total }.count
        return seen > 0 && seen < total ? seen * 100 / total : nil
    }
}

struct EpisodeMark: Decodable {
    let season: Int
    let number: Int
    let appleTv: Bool
}

struct SeasonDetail: Decodable {
    let showId: Int
    let showTitle: String
    let number: Int
    let name: String
    let overview: String?
    let airDate: String?
    let posterUrl: String?
    let episodes: [Episode]
    let episodeRatings: EpisodeRatings
    let previous: SeasonSummary?
    let next: SeasonSummary?
    let metadata: Metadata
    /// Replaced by the server's reply when something in the show is marked here.
    var watched: WatchedMarks?
}

struct Episode: Decodable, Hashable {
    let number: Int
    let title: String
    let airDate: String?
    let overview: String?
    let runtimeMinutes: Int?
    let stillUrl: String?
    let rating: Rating?
}

/// An episode's page: its facts, crew, guest stars and series cast, and the
/// episodes either side (numbers in the same season).
struct EpisodeDetail: Decodable {
    let showId: Int
    let showTitle: String
    let seasonNumber: Int
    let seasonName: String
    let number: Int
    let title: String
    let airDate: String?
    let overview: String?
    let runtimeMinutes: Int?
    let stillUrl: String?
    let rating: Rating?
    let episodeRatings: EpisodeRatings
    let keyCrew: [KeyCrew]
    /// Series regulars credited on it.
    let cast: [Credit]
    let guestStars: [Credit]
    let previous: Int?
    let next: Int?
    let metadata: Metadata
    /// Replaced by the server's reply when something in the show is marked here.
    var watched: WatchedMarks?

    var seen: Bool { watched?.episode(seasonNumber, number) ?? false }
}

struct EpisodeRatings: Decodable {
    let state: String
    let unavailableReason: String?
    let fetchedAt: String?

    /// Why scores are missing or old, worded as on the web; nil when they're fresh.
    var note: String? {
        switch state {
        case "unavailable":
            switch unavailableReason {
            case "not_configured": return "Ratings aren't configured on this server."
            case "no_imdb_id": return "No IMDb entry is linked to this show."
            default: return "Episode ratings couldn't be loaded right now."
            }
        case "stale":
            return "Couldn't refresh episode ratings" + (fetchedAt.map { "; showing scores from \(shortDate($0))" } ?? "") + "."
        default: return nil
        }
    }
}

/// Whether a title is on To watch and Favorites and marked watched. Each is
/// nil when the server couldn't read it.
struct TitleMarks: Decodable, Equatable {
    var toWatch: Bool?
    var favorite: Bool?
    var watched: Bool?

    subscript(list: ListAction) -> Bool? {
        switch list {
        case .toWatch: return toWatch
        case .favorite: return favorite
        case .watched: return watched
        }
    }
}

private struct TitleMarksUpdate: Decodable { let marks: TitleMarks }

/// The lists the launcher can change, and their ⌘ shortcuts.
enum ListAction: CaseIterable {
    case toWatch, favorite, watched

    var name: String {
        switch self {
        case .toWatch: return "To watch"
        case .favorite: return "Favorites"
        case .watched: return "Watched"
        }
    }

    var key: String {
        switch self {
        case .toWatch: return "t"
        case .favorite: return "f"
        case .watched: return "w"
        }
    }

    var icon: String {
        switch self {
        case .toWatch: return "bookmark"
        case .favorite: return "heart"
        case .watched: return "eye"
        }
    }

    fileprivate var path: String {
        switch self {
        case .toWatch: return "watchlist"
        case .favorite: return "favorite"
        case .watched: return "watched"
        }
    }

    fileprivate var bodyKey: String { self == .watched ? "watched" : "listed" }

    /// What happened, for the confirmation line.
    func done(_ on: Bool) -> String {
        switch self {
        case .toWatch, .favorite: return on ? "Added to \(name)" : "Removed from \(name)"
        case .watched: return on ? "Marked watched" : "Unmarked watched"
        }
    }
}

/// When a movie comes out in the server's region.
struct Releases: Decodable {
    let certification: String?
    /// In theaters, digital, then physical, each its earliest date; or just
    /// TMDB's primary date when the region has none of those.
    let dates: [ReleaseDate]?
}

struct ReleaseDate: Decodable, Hashable {
    /// `theatrical`, `digital`, `physical` or `primary`.
    let kind: String
    /// "2010-07-16".
    let date: String
    let upcoming: Bool

    /// As the web labels it.
    var label: String {
        switch kind {
        case "theatrical": return "In theaters"
        case "digital": return "Digital"
        case "physical": return "Physical"
        default: return upcoming ? "Release" : "Released"
        }
    }

    /// "Jul 16, 2010", or "Coming Oct 16" for a date still to come, as on the web.
    var display: String {
        guard upcoming else { return shortDate(date) }
        let day = ISO8601DateFormatter()
        day.formatOptions = [.withFullDate]
        day.timeZone = .current
        guard let d = day.date(from: date) else { return date }
        let thisYear = Calendar.current.isDate(d, equalTo: .now, toGranularity: .year)
        return "Coming " + d.formatted(thisYear ? .dateTime.month(.abbreviated).day()
                                                : .dateTime.month(.abbreviated).day().year())
    }
}

struct Ratings: Decodable {
    let state: String
    let preferred: Rating?
    let others: [Rating]
}

struct Rating: Decodable, Hashable {
    let source: String
    let score: Double
    let scale: Int

    var label: String {
        switch source {
        case "imdb": return "IMDb \(String(format: "%.1f", score))"
        case "rotten_tomatoes": return "RT \(Int(score.rounded()))%"
        default: return "\(source) \(score)/\(scale)"
        }
    }
}

struct WhereToWatch: Decodable {
    let state: String
    let offers: [OfferGroup]
}

struct OfferGroup: Decodable, Hashable {
    let kind: String
    let providers: [Provider]
}

struct Provider: Decodable, Hashable {
    let name: String
    let logoUrl: String?
    let mine: Bool
}

struct KeyCrew: Decodable, Hashable {
    let role: String
    let people: [Credit]
}

struct Credit: Decodable, Hashable {
    let personId: Int
    let name: String
    /// A character for cast, job titles for crew.
    let role: String?
    /// TV only: episodes they're credited on.
    let episodeCount: Int?
}

struct PersonDetail: Decodable {
    let id: Int
    let name: String
    let knownFor: String?
    let biography: String?
    let birthday: String?
    let deathday: String?
    let placeOfBirth: String?
    let profileUrl: String?
    let knownForTitles: [PersonCredit]
    /// By department, the main one first, each in `sort` order.
    let filmography: [FilmographyGroup]
    /// `date` (newest first) or `rating`.
    let sort: String
    /// How complete the credits' scores are.
    let sortRatings: SortRatings?
    let metadata: Metadata

    /// The departments' credits of one kind (nil for all), leaving out departments with none.
    func groups(_ kind: Kind?) -> [FilmographyGroup] {
        filmography.map { FilmographyGroup(department: $0.department, entries: $0.entries.filter { kind == nil || $0.kind == kind }) }
            .filter { !$0.entries.isEmpty }
    }

    /// How many credits of a kind (nil for all) there are, as the web's Show filter counts them.
    func count(_ kind: Kind?) -> Int {
        filmography.reduce(0) { $0 + $1.entries.filter { kind == nil || $0.kind == kind }.count }
    }
}

struct FilmographyGroup: Decodable, Hashable {
    let department: String
    let entries: [PersonCredit]

    var isActing: Bool { department == "Acting" }
}

struct PersonCredit: Decodable, Hashable {
    let kind: Kind
    let id: Int
    let title: String
    let year: String?
    /// Characters for acting credits, job titles otherwise.
    let role: String?
    let episodeCount: Int?
    let posterUrl: String?
    /// When sorted by rating: the score it was sorted by.
    let rating: Rating?

    var hit: SearchHit { SearchHit(kind: kind, id: id, title: title, year: year, posterUrl: posterUrl) }
}

/// How a person's filmography is ordered, which the server does.
enum FilmographySort: String, CaseIterable {
    case date, rating

    var name: String { self == .date ? "Date" : "Rating" }
}

enum Detail {
    case title(TitleDetail)
    case person(PersonDetail)
    case season(SeasonDetail)
    case episode(EpisodeDetail)
    case credits(TitleCredits)

    /// How many cast members a title's page lists.
    static let castShown = 8

    /// The rows a page lists, in order: a title's key crew, seasons, cast and
    /// its cast and crew page; a cast and crew page's cast, then crew by department;
    /// a person's known-for titles, then their credits of `kind` (nil for all) by
    /// department; a season's neighbours and episodes; or an episode's
    /// neighbours, key crew, guest stars and series cast. Each opens a page of
    /// its own.
    func rows(kind: Kind? = nil) -> [SearchHit] {
        switch self {
        case .title(let t):
            let person = { (c: Credit) in SearchHit(kind: .person, id: c.personId, name: c.name) }
            return t.keyCrew.flatMap(\.people).map(person)
                + (t.seasonList ?? []).map { SearchHit(kind: .season, id: t.id, title: $0.name, season: $0.number) }
                + t.cast.prefix(Self.castShown).map(person)
                + (t.hasMoreCredits ? [t.creditsHit] : [])
        case .credits(let c):
            let person = { (c: Credit) in SearchHit(kind: .person, id: c.personId, name: c.name) }
            return c.cast.map(person) + c.crew.flatMap(\.people).map(person)
        case .person(let p):
            return p.knownForTitles.map(\.hit) + p.groups(kind).flatMap(\.entries).map(\.hit)
        case .season(let s):
            return [s.previous, s.next].compactMap { $0 }
                .map { SearchHit(kind: .season, id: s.showId, title: $0.name, season: $0.number) }
                + s.episodes.map {
                    SearchHit(kind: .episode, id: s.showId, title: $0.title, season: s.number, episode: $0.number)
                }
        case .episode(let e):
            let person = { (c: Credit) in SearchHit(kind: .person, id: c.personId, name: c.name) }
            return [e.previous, e.next].compactMap { $0 }
                .map { SearchHit(kind: .episode, id: e.showId, season: e.seasonNumber, episode: $0) }
                + e.keyCrew.flatMap(\.people).map(person) + e.guestStars.map(person) + e.cast.map(person)
        }
    }
}

// The lists the empty panel shows.

struct RecentViews: Decodable {
    let recent: [RecentView]
}

struct RecentView: Decodable {
    let kind: Kind
    let id: Int
    let name: String
    let year: String?
    let imageUrl: String?
}

struct Watchlist: Decodable {
    let titles: [ListEntry]
    let services: ListServices?
    /// Only when sorted by rating: how complete the scores behind the order are.
    let sortRatings: SortRatings?
    /// Titles whose release dates couldn't be loaded, so they have no `releaseStatus`.
    let releaseUnknown: Int?
}

/// How To watch is ordered, which the server does.
enum WatchlistSort: String, CaseIterable {
    case added, rating

    var name: String { self == .added ? "Added" : "Rating" }
}

struct ListEntry: Decodable {
    let kind: Kind
    let id: Int
    let title: String
    let year: String?
    let posterUrl: String?
    /// When sorted by rating: the score it was sorted by.
    let rating: Rating?
    /// `out_now` or `coming_soon`; none when its release dates couldn't be loaded.
    let releaseStatus: String?
    let availability: Availability?
    let marks: TitleMarks?
    /// On To watch only: tags naming who or what recommended it.
    let sources: [String]?
}

struct Availability: Decodable {
    let services: [Service]
}

struct Service: Decodable {
    let name: String
}

struct ListServices: Decodable {
    let state: String
    let unknown: Int
    let staleSince: String?
}

/// Every title with a watched mark, however it was made.
struct WatchedList: Decodable {
    let titles: [WatchedTitle]
    /// Titles whose name, year and poster couldn't be loaded from TMDB.
    let unavailable: Int
    let staleSince: String?
}

struct WatchedTitle: Decodable {
    let kind: Kind
    let id: Int
    /// Nil when TMDB couldn't be reached and nothing was cached.
    let title: String?
    let year: String?
    let posterUrl: String?
    let lastWatchedAt: String
    /// TV only: what is marked.
    let progress: ShowProgress?
    /// `manual` and/or `apple_tv`: how its marks were made.
    let sources: [String]

    /// "TV show #1420" when its details couldn't be loaded, as on the web.
    var displayTitle: String { title ?? "\(kind == .tv ? "TV show" : "Movie") #\(id)" }
}

/// What of a show is marked watched.
struct ShowProgress: Decodable {
    let show: Bool
    let seasons: [Int]
    let episodes: Int

    /// "Whole show", "Seasons 1–6 · 141 episodes", "1 episode", as on the web.
    var label: String {
        if show { return "Whole show" }
        var parts: [String] = []
        if let s = seasonsLabel(seasons) { parts.append(s) }
        if episodes > 0 { parts.append(episodes == 1 ? "1 episode" : "\(episodes) episodes") }
        return parts.joined(separator: " · ")
    }
}

/// Ascending seasons with runs collapsed and season 0 as specials, as the web
/// words them: "Season 2", "Seasons 1–3, 5", "Seasons 1–9, specials", "Specials".
func seasonsLabel(_ seasons: [Int]) -> String? {
    var runs: [(Int, Int)] = []
    for n in seasons where n > 0 {
        if let last = runs.last, last.1 + 1 == n { runs[runs.count - 1].1 = n } else { runs.append((n, n)) }
    }
    var parts = runs.map { start, end in
        end == start ? "\(start)" : end == start + 1 ? "\(start), \(end)" : "\(start)–\(end)"
    }
    let numbered = !parts.isEmpty
    let specials = seasons.contains(0)
    if specials { parts.append(numbered ? "specials" : "Specials") }
    guard numbered else { return specials ? parts.joined(separator: ", ") : nil }
    let one = runs.count == 1 && runs[0].0 == runs[0].1
    return (one ? "Season " : "Seasons ") + parts.joined(separator: ", ")
}

/// How Watched is ordered, which the server does.
enum WatchedSort: String, CaseIterable {
    case recent, title

    var name: String { self == .recent ? "Last watched" : "Title" }
}

/// The services page: your chosen streaming services and every one to choose
/// from in the region, grouped `mine`, `popular` and `more`.
struct ServicesPage: Decodable {
    let region: String
    let chosen: [ServiceChoice]
    let options: [ServiceChoice]
    /// Of TMDB's list: `fresh`, `stale` or `unavailable`.
    let state: String
    /// False when only one of TMDB's movie and TV lists could be loaded.
    let complete: Bool
    let fetchedAt: String?
}

struct ServiceChoice: Decodable, Identifiable, Hashable {
    let id: Int
    let name: String
    let logoUrl: String?
    /// Options only.
    var chosen: Bool? = nil
    var group: String? = nil
}

/// Apple TV playback seen through Home Assistant: how following it is going,
/// shows waiting on a match, and what played lately.
struct Playback: Decodable {
    let live: LiveStatus
    /// The last read of Home Assistant's history.
    let status: SyncStatus
    /// Players read, by Home Assistant entity ID.
    let players: [String]
    let pending: [PendingShow]
    let recent: [Detection]
    /// Time spent playing untracked apps since the server started, most first.
    let other: [OtherApp]
    /// `recent` couldn't be read.
    let unreadable: Bool
}

/// The live feed from Home Assistant: `not_configured`, `connecting`,
/// `connected` (since) or `disconnected` (since, with the error).
struct LiveStatus: Decodable {
    let state: String
    let since: String?
    let error: String?
}

/// Reading Home Assistant's history: `not_configured`, `starting`, `ok` (at)
/// or `failed` (at, with the error and when it last worked).
struct SyncStatus: Decodable {
    let state: String
    let at: String?
    let error: String?
    let lastOk: String?
}

/// A show whose episodes, or a movie, wait for its TMDB show or movie to be picked.
struct PendingShow: Decodable, Hashable {
    /// `infuse`, `tv` or `youtube`.
    let app: String
    /// `.episode` for a show, or `.movie`.
    let kind: Kind
    let showKey: String
    let showTitle: String
    /// Why it wasn't matched.
    let note: String?
    /// "S1 E3" for each waiting episode; empty for a movie.
    let episodes: [String]
    /// TMDB shows or movies found by name; nil if TMDB couldn't be searched.
    let candidates: [Candidate]?

    var isMovie: Bool { kind == .movie }
    var noun: String { isMovie ? "movie" : "show" }
}

/// A TMDB show or movie a pending one might be.
struct Candidate: Decodable, Hashable {
    let id: Int
    let name: String
    let year: String?
    let overview: String?
}

/// An episode or movie seen playing.
struct Detection: Decodable {
    let app: String
    let itemKey: String
    /// `.episode` or `.movie`.
    let kind: Kind
    let showTitle: String
    let title: String
    let season: Int
    let episode: Int
    let duration: Int?
    let playingSeconds: Int
    let maxPosition: Int?
    let lastSeen: String
    /// `watching`, `marked`, `needs_confirmation`, `no_match` or `ignored`.
    let status: String
    /// The TMDB show or movie it was matched to.
    let tmdbId: Int?
    let note: String?

    /// "Dark Matter S1 E3", or a movie's title as the app reported it.
    var label: String { kind == .movie ? title : "\(showTitle) S\(season) E\(episode)" }

    /// The share played, as the web works it out: time spent or furthest reached.
    var percent: Int? {
        guard let d = duration, d > 0 else { return nil }
        return min(100, max(playingSeconds, maxPosition ?? 0) * 100 / d)
    }

    var statusLabel: String {
        switch status {
        case "watching": return "Watching"
        case "marked": return "Marked watched"
        case "needs_confirmation": return "Needs confirmation"
        case "no_match": return "No TMDB match"
        case "ignored": return "Ignored"
        default: return status
        }
    }

    /// The matched episode's or movie's page.
    var hit: SearchHit? {
        tmdbId.map { id in
            kind == .movie ? SearchHit(kind: .movie, id: id, title: title)
                : SearchHit(kind: .episode, id: id, title: label, season: season, episode: episode)
        }
    }
}

/// An untracked app and the seconds spent playing it, sent as `[name, seconds]`.
struct OtherApp: Decodable, Hashable {
    let name: String
    let seconds: Int

    init(from decoder: Decoder) throws {
        var pair = try decoder.unkeyedContainer()
        name = try pair.decode(String.self)
        seconds = try pair.decode(Int.self)
    }

    /// "YouTube 1 h 05 min", as the web words it.
    var label: String {
        let minutes = seconds / 60
        return "\(name) " + (minutes >= 60 ? String(format: "%d h %02d min", minutes / 60, minutes % 60) : "\(minutes) min")
    }
}

/// Infuse, Apple's TV app or YouTube, as the web names them.
func appLabel(_ app: String) -> String {
    switch app {
    case "infuse": return "Infuse"
    case "tv": return "TV app"
    case "youtube": return "YouTube"
    default: return app
    }
}

/// A page of Now playing or Coming soon: movies with a theatrical date in the region.
struct ReleasesPage: Decodable {
    /// From 1; a page past the end gives the last one.
    let page: Int
    let totalPages: Int
    /// Movies on the whole list.
    let total: Int
    let titles: [ReleaseEntry]
    let ratings: SortRatings
    let unchecked: Int
}

struct ReleaseEntry: Decodable {
    let id: Int
    let title: String
    let releaseDate: String?
    let posterUrl: String?
    let rating: Rating?
}

struct SortRatings: Decodable {
    /// Titles without a score, listed last when sorted by rating.
    let unrated: Int?
    let staleSince: String?
    let unavailableReason: String?
}

private struct ErrorBody: Decodable { let error: String }
private struct SourcesBody: Decodable { let sources: [String] }

struct APIError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

struct CreditsAPI {
    let base: URL

    /// The server in the config file, else the hosted one.
    static func fromConfig() -> CreditsAPI {
        let fallback = URL(string: "https://credits.jallen7usa.com")!
        return CreditsAPI(base: CreditsConfig.value("url").flatMap(URL.init(string:)) ?? fallback)
    }

    /// A page's path under the site, which the API mirrors under `api/`.
    private func path(_ hit: SearchHit) -> String {
        switch hit.kind {
        case .movie, .tv, .person: return "\(hit.kind.rawValue)/\(hit.id)"
        case .season: return "tv/\(hit.id)/season/\(hit.season ?? 0)"
        case .credits: return "\((hit.of ?? .movie).rawValue)/\(hit.id)/credits"
        case .episode: return "tv/\(hit.id)/season/\(hit.season ?? 0)/episode/\(hit.episode ?? 0)"
        }
    }

    func webURL(_ hit: SearchHit) -> URL {
        base.appendingPathComponent(path(hit))
    }

    func search(_ query: String) async throws -> [SearchHit] {
        var url = URLComponents(url: base.appendingPathComponent("api/search"), resolvingAgainstBaseURL: false)!
        url.queryItems = [URLQueryItem(name: "q", value: query)]
        let results: SearchResults = try await get(url.url!)
        return results.results
    }

    /// A person's page with their filmography in `sort` order, or without
    /// credit ratings when `ratings` is false so the page can render at once.
    func person(_ id: Int, sort: FilmographySort = .date, ratings: Bool = true) async throws -> PersonDetail {
        var url = URLComponents(url: base.appendingPathComponent("api/person/\(id)"), resolvingAgainstBaseURL: false)!
        url.queryItems = ratings
            ? [URLQueryItem(name: "sort", value: sort.rawValue)]
            : [URLQueryItem(name: "ratings", value: "false")]
        return try await get(url.url!)
    }

    func detail(_ hit: SearchHit) async throws -> Detail {
        let url = base.appendingPathComponent("api/" + path(hit))
        switch hit.kind {
        case .person: return .person(try await person(hit.id, sort: .date, ratings: false))
        case .movie, .tv: return .title(try await get(url))
        case .season: return .season(try await get(url))
        case .credits: return .credits(try await get(url))
        case .episode: return .episode(try await get(url))
        }
    }

    func recent() async throws -> RecentViews {
        try await get(base.appendingPathComponent("api/recent"))
    }

    /// Records that a movie's, show's or person's page was opened, as opening
    /// its web page does; answers with the new Recently viewed list.
    func recordView(_ kind: Kind, _ id: Int) async throws -> RecentViews {
        var request = URLRequest(url: base.appendingPathComponent("api/recent"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["kind": kind.rawValue, "id": id])
        return try await send(request)
    }

    func favorites(sort: WatchlistSort = .added) async throws -> Watchlist {
        var url = URLComponents(url: base.appendingPathComponent("api/favorites"), resolvingAgainstBaseURL: false)!
        url.queryItems = [URLQueryItem(name: "sort", value: sort.rawValue)]
        return try await get(url.url!)
    }

    func watched(sort: WatchedSort) async throws -> WatchedList {
        var url = URLComponents(url: base.appendingPathComponent("api/watched"), resolvingAgainstBaseURL: false)!
        url.queryItems = [URLQueryItem(name: "sort", value: sort.rawValue)]
        return try await get(url.url!)
    }

    func watchlist(sort: WatchlistSort) async throws -> Watchlist {
        var url = URLComponents(url: base.appendingPathComponent("api/watchlist"), resolvingAgainstBaseURL: false)!
        url.queryItems = [URLQueryItem(name: "sort", value: sort.rawValue)]
        return try await get(url.url!)
    }

    /// Tags used on To watch so far, most recently used first.
    func watchlistSources() async throws -> [String] {
        let body: SourcesBody = try await get(base.appendingPathComponent("api/watchlist/sources"))
        return body.sources
    }

    /// Replaces a To watch title's recommended-by tags; returns them as saved.
    func setSources(_ kind: Kind, _ id: Int, _ sources: [String]) async throws -> [String] {
        var request = URLRequest(url: base.appendingPathComponent("api/\(kind.rawValue)/\(id)/watchlist/sources"))
        request.httpMethod = "PUT"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["sources": sources])
        let body: SourcesBody = try await send(request)
        return body.sources
    }

    /// A page of Now playing, 20 movies each, from 1.
    func nowPlaying(page: Int) async throws -> ReleasesPage {
        try await releases("api/now-playing", page: page)
    }

    /// A page of Coming soon, soonest first, 20 movies each, from 1.
    func comingSoon(page: Int) async throws -> ReleasesPage {
        try await releases("api/coming-soon", page: page)
    }

    private func releases(_ path: String, page: Int) async throws -> ReleasesPage {
        var url = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        url.queryItems = [URLQueryItem(name: "page", value: String(page))]
        return try await get(url.url!)
    }

    func services() async throws -> ServicesPage {
        try await get(base.appendingPathComponent("api/services"))
    }

    /// Chooses a streaming service or unchooses it; returns the services page after.
    func chooseService(_ id: Int, _ chosen: Bool) async throws -> ServicesPage {
        var request = URLRequest(url: base.appendingPathComponent("api/services"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["id": id, "chosen": chosen])
        return try await send(request)
    }

    func playback() async throws -> Playback {
        try await get(base.appendingPathComponent("api/playback"))
    }

    /// Says which TMDB show or movie a pending one is, or ignores it with a nil
    /// ID; its waiting episodes are then marked. Returns playback after.
    func decidePlayback(_ show: PendingShow, tmdbId: Int?) async throws -> Playback {
        var request = URLRequest(url: base.appendingPathComponent("api/playback/decide"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "app": show.app, "kind": show.kind.rawValue, "show_key": show.showKey,
            "tmdb_id": tmdbId.map { $0 as Any } ?? NSNull(),
        ])
        return try await send(request)
    }

    /// Puts a movie or show on a list or takes it off; returns its marks after.
    func setList(_ list: ListAction, _ kind: Kind, _ id: Int, _ on: Bool) async throws -> TitleMarks {
        var request = URLRequest(url: base.appendingPathComponent("api/\(kind.rawValue)/\(id)/\(list.path)"))
        request.httpMethod = "PUT"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [list.bodyKey: on])
        let update: TitleMarksUpdate = try await send(request)
        return update.marks
    }

    /// Marks an episode watched or not; returns the show's watched marks after.
    func setEpisodeWatched(_ showId: Int, _ season: Int, _ episode: Int, _ on: Bool) async throws -> WatchedMarks {
        var request = URLRequest(url: base.appendingPathComponent("api/tv/\(showId)/season/\(season)/episode/\(episode)/watched"))
        request.httpMethod = "PUT"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["watched": on])
        return try await send(request)
    }

    /// Marks a season watched or not; returns the show's watched marks after.
    func setSeasonWatched(_ showId: Int, _ season: Int, _ on: Bool) async throws -> WatchedMarks {
        var request = URLRequest(url: base.appendingPathComponent("api/tv/\(showId)/season/\(season)/watched"))
        request.httpMethod = "PUT"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["watched": on])
        return try await send(request)
    }

    private func get<T: Decodable>(_ url: URL) async throws -> T {
        try await send(URLRequest(url: url))
    }

    private func send<T: Decodable>(_ request: URLRequest) async throws -> T {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw APIError(message: "Can't reach \(base.host() ?? base.absoluteString): \(error.localizedDescription)")
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            let message = (try? decoder.decode(ErrorBody.self, from: data))?.error ?? "HTTP \(http.statusCode)"
            throw APIError(message: message)
        }
        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw APIError(message: "Unexpected response from the server")
        }
    }
}

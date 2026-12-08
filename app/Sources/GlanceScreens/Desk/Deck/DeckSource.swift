import Foundation

/// The deck in effect: the user's `deck.json` when there is one, else the
/// built-in deck for this platform. The file is checked every two seconds
/// (one `stat`) and re-read when its size or date changes. A broken file
/// keeps the last good deck on screen and shows why.
final class DeckSource {
    let file: URL?
    let defaults: DeckDocument
    private(set) var document: DeckDocument
    /// The document came from the file (its code-running keys need approval).
    private(set) var fromFile = false
    /// Why the file could not be read, if it could not.
    private(set) var error: String?
    /// Why the file may not run anything (permissions), if so.
    private(set) var trustProblem: String?
    private var stamp: String?
    private var checkedAt = -Double.infinity
    static let checkInterval = 2.0
    private var seenGeneration = 0
    /// Bumped by `DeckScreen.fileChanged()`: re-read at the next draw.
    nonisolated(unsafe) static var generation = 0

    init(file: URL?, defaults: DeckDocument) {
        self.file = file
        self.defaults = defaults
        document = defaults
    }

    /// A fixed deck that is treated as if it came from a file (gallery, tests).
    init(fixed: DeckDocument, error: String? = nil, trustProblem: String? = nil) {
        file = nil
        defaults = fixed
        document = fixed
        fromFile = true
        self.error = error
        self.trustProblem = trustProblem
    }

    /// Re-reads the file if it changed. `time` is the deck clock.
    func refresh(at time: Double) {
        if seenGeneration != DeckSource.generation {
            seenGeneration = DeckSource.generation
            checkedAt = -Double.infinity
            stamp = nil
        }
        guard let file, time - checkedAt >= DeckSource.checkInterval || time < checkedAt else { return }
        checkedAt = time
        let attrs = try? FileManager.default.attributesOfItem(atPath: file.path)
        guard let attrs else {
            if stamp != nil || fromFile || error != nil {
                stamp = nil
                fromFile = false
                error = nil
                trustProblem = nil
                document = defaults
            }
            return
        }
        let modified = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let size = (attrs[.size] as? NSNumber)?.intValue ?? 0
        let newStamp = "\(modified)/\(size)"
        guard newStamp != stamp else { return }
        stamp = newStamp
        trustProblem = DeckFileTrust.problem(with: file)
        do {
            let data = try Data(contentsOf: file)
            document = try DeckParser.parse(data)
            fromFile = true
            error = nil
        } catch {
            self.error = "deck.json: \(error)"
            if !fromFile { document = defaults }
        }
    }

    /// Forces a check on the next `refresh` (tests).
    func invalidate() { checkedAt = -Double.infinity }
}

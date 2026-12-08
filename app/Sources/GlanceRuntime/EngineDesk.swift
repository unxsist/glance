import Foundation
import GlanceScreens

extension GlanceEngine {
    /// The environment a page on board `boardID` is built with: the shared
    /// one plus `showPage`, so a deck key can change this board's page or,
    /// by name or id, another board's.
    func boardEnvironment(_ base: ScreenEnvironment, board boardID: String) -> ScreenEnvironment {
        var env = base
        env.showPage = { [weak self] page, target in
            guard let self else { return false }
            guard let target, !target.isEmpty else { return self.showPage(boardID, page: page) }
            let wanted = target.lowercased()
            if wanted == "wall" { return self.showWallPage(page) }
            guard let board = self.boards.first(where: { $0.id.lowercased() == wanted || $0.name.lowercased() == wanted }) else { return false }
            return self.showPage(board.id, page: page)
        }
        return env
    }
}

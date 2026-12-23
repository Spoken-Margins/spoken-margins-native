import Foundation

/// How the on-device voice player keeps the rendered chunks it still plans to play (#6423).
///
/// 1. No cache trim removes a chunk the player still needs: every chunk rendered ahead, the one playing, and the one
///    taken off the rendered list to play but not yet playing (the moment between a seam and its new player, when a
///    render-ahead store or a lowered limit could otherwise trim it).
/// 2. A chunk whose file is gone anyway (Clear Audio) renders again in the chosen voice before its seam, starting with
///    the nearest one ahead of the playhead, so a seam with the app away finds it rendered and never hands the item
///    to another voice for want of it. A render chain already working from that chunk carries on through the rest.
public enum RenderedChunkKeeping {
    /// The files to pin in the disk cache.
    public static func pinnedFiles(renderedAhead: some Sequence<URL>, playing: URL?, starting: URL?) -> [URL] {
        Array(renderedAhead) + [playing, starting].compactMap { $0 }
    }

    /// Where the player stands for `firstToRenderAgain`: past the playing chunk, or waiting for a chunk that has not
    /// started yet (a seam's next chunk, or the first chunk of a start).
    public enum Playhead<Key: Comparable> {
        case playing(Key)
        case waitingFor(Key)
    }

    /// The chunk to render again after rendered chunks lost their files: the first in render order at or past the
    /// playhead with no rendered audio. Chunks already played are not rendered again. Nil when none is missing, or when
    /// the nearest missing one is already rendering: that render's chain carries on through the rest in order, and a
    /// second chain beside it would only slow the chunk the listener reaches first.
    public static func firstToRenderAgain<Key: Comparable>(
        renderOrder: [Key],
        playhead: Playhead<Key>,
        isRendered: (Key) -> Bool,
        isRendering: (Key) -> Bool
    ) -> Key? {
        let ahead: (Key) -> Bool
        switch playhead {
        case .playing(let key): ahead = { $0 > key }
        case .waitingFor(let key): ahead = { $0 >= key }
        }
        guard let nearest = renderOrder.first(where: { ahead($0) && !isRendered($0) }), !isRendering(nearest) else {
            return nil
        }
        return nearest
    }
}

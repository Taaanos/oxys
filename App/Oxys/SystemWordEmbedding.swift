import Commands
import NaturalLanguage
import Synchronization

/// Lazily loads the system English word embedding on first semantic query.
final class SystemWordEmbedding: WordEmbeddingProvider {
    private enum LoadState {
        case unloaded
        case loaded(NLEmbedding)
        case unavailable
    }

    private let state = Mutex<LoadState>(.unloaded)

    func vector(for word: String) -> [Double]? {
        state.withLock { current in
            let embedding: NLEmbedding?
            switch current {
            case .unloaded:
                if let loaded = NLEmbedding.wordEmbedding(for: .english) {
                    current = .loaded(loaded)
                    embedding = loaded
                } else {
                    current = .unavailable
                    embedding = nil
                }
            case .loaded(let loaded):
                embedding = loaded
            case .unavailable:
                embedding = nil
            }
            return embedding?.vector(for: word)
        }
    }
}

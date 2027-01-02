/// The primary task on the board. Mac can keep the conversation next to it.
enum GameDetailPanel: Hashable {
    case playerInfo
    case chat
    case analyze
}

/// Game Detail reopens the Chat panel the user last left open at regular
/// width, once per route, once it has measured its width. Until then, what
/// follows the panel counts that Chat panel as open, so the first frames
/// already agree with the ones after it opens.
struct GameDetailChatRestore: Equatable {
    /// The route has restored already, or measured a compact width.
    var hasRestored: Bool
    /// The Chat panel was open when the user last left a regular layout.
    var remembersChat: Bool
    /// The layout it would open into is compact: the measured width's, or,
    /// before Game Detail has measured, the size class's.
    var isCompact: Bool

    /// Chat opens, from Play, once Game Detail has measured its width.
    func opensChat(from panel: GameDetailPanel) -> Bool {
        !hasRestored && remembersChat && !isCompact && panel == .playerInfo
    }
}

struct GameDetailInteraction: Equatable {
    let allowsConcurrentPanels: Bool
    private(set) var isAnalyzing = false
    private(set) var isChatVisible = false
    var panel: GameDetailPanel {
        isAnalyzing ? .analyze : (isChatVisible ? .chat : .playerInfo)
    }
    // Context changes reset retained work even when Analyze is not visible.
    private(set) var analysisResetRevision = 0

    init(panel: GameDetailPanel = .playerInfo, allowsConcurrentPanels: Bool = false) {
        self.allowsConcurrentPanels = allowsConcurrentPanels
        selectPanel(panel)
    }

    static func forGame(panel: GameDetailPanel = .playerInfo) -> Self {
        #if targetEnvironment(macCatalyst)
        Self(panel: panel, allowsConcurrentPanels: true)
        #else
        Self(panel: panel)
        #endif
    }

    mutating func selectPanel(_ panel: GameDetailPanel) {
        switch panel {
        case .analyze: setAnalyzing(true)
        case .chat: setChatVisible(true)
        case .playerInfo:
            isAnalyzing = false
            isChatVisible = false
        }
    }

    mutating func setAnalyzing(_ analyzing: Bool) {
        isAnalyzing = analyzing
        if analyzing && !allowsConcurrentPanels { isChatVisible = false }
    }

    mutating func setChatVisible(_ visible: Bool) {
        isChatVisible = visible
        if visible && !allowsConcurrentPanels { isAnalyzing = false }
    }

    /// Reset presentation intent on account or game-speed transitions. Preserve
    /// a monotonic revision so the retained game owner observes the reset.
    mutating func resetPanels() {
        selectPanel(.playerInfo)
        analysisResetRevision += 1
    }

    mutating func beginChatInteraction() {
        setChatVisible(true)
    }

    mutating func beginChatPreview() {
        setChatVisible(true)
    }
}

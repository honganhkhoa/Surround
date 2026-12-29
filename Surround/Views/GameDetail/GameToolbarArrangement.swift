//  GameToolbarArrangement.swift — which of its four toolbar arrangements Game
//  Detail uses, and where each puts the Active games slot. Pure, so
//  SurroundTests can check both.
//
//  Every arrangement keeps one order: Active games, the modes (Conditional
//  moves, Analyze, Chat), then the utilities (Zen, Options). Compact portrait
//  splits it over its two bars.

import Foundation

enum GameToolbarArrangement: Equatable {
    case vertical          // Duo's vertical toolbar
    case bottomBar         // compact portrait: Active games, a spacer and the modes at the bottom
    case compactLandscape  // Active games, the modes and the utilities at the top
    case wide              // wide windows and the Mac: the same order at the top

    /// A narrow iPad window arranges its controls like a portrait iPhone:
    /// modes and Active Games in the bottom bar, leaving the top bar room so
    /// nothing moves into its More menu. The Mac keeps them at the top.
    static func placesActiveGamesAtTop(isVerticalToolbar: Bool, compact: Bool,
                                       compactLandscape: Bool, isCatalyst: Bool) -> Bool {
        isCatalyst || (!isVerticalToolbar && (!compact || compactLandscape))
    }

    init(isVerticalToolbar: Bool, compact: Bool, compactLandscape: Bool, isCatalyst: Bool) {
        let placesActiveGamesAtTop = Self.placesActiveGamesAtTop(
            isVerticalToolbar: isVerticalToolbar, compact: compact,
            compactLandscape: compactLandscape, isCatalyst: isCatalyst)
        if isVerticalToolbar {
            self = .vertical
        } else if compact && !compactLandscape && !placesActiveGamesAtTop {
            self = .bottomBar
        } else if compactLandscape {
            self = .compactLandscape
        } else {
            self = .wide
        }
    }

    /// Where this arrangement puts the slot. Closed (`compact`) and the wide
    /// poses have a place each, though they look the same, so that folding
    /// the Duo closes the control's popover.
    func activeGamesPlacement(compact: Bool) -> GameActiveGamesPlacement {
        switch self {
        case .vertical: return compact ? .compactRail : .wideRail
        case .bottomBar: return .bottomBar
        case .compactLandscape: return .compactTopBar
        case .wide: return .wideTopBar
        }
    }
}

/// Where an arrangement puts Game Detail's Active games slot.
enum GameActiveGamesPlacement: Equatable {
    /// Duo's vertical bar: the slot in its own circle above the controls,
    /// then a flexible spacer. The spacer is the slot's, emitted even when it
    /// is hidden, so the controls stay at the bottom of the rail either way.
    case compactRail    // Closed
    case wideRail       // Book and Open wide
    case bottomBar      // the bottom bar's leading item, before the spacer and the modes
    case compactTopBar  // compact landscape's top bar, before the modes
    case wideTopBar     // a wide window's top bar, before the modes

    /// The in-game control's drawn forms (canvas AGameForms).
    enum Form: Equatable { case bottomBar, topBar, rail }

    var form: Form {
        switch self {
        case .compactRail, .wideRail: return .rail
        case .bottomBar: return .bottomBar
        case .compactTopBar, .wideTopBar: return .topBar
        }
    }
}

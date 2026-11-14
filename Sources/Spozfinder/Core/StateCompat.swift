import SwiftUI

/// Die Command Line Tools enthalten kein SwiftUIMacros-Plugin, daher kann `@State`
/// (in neueren SDKs ein Makro) nicht expandiert werden. `@ViewState` verweist direkt
/// auf den klassischen Property-Wrapper und funktioniert identisch.
typealias ViewState = SwiftUI.State

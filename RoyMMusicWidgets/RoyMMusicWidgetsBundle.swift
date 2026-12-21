import SwiftUI
import WidgetKit

/// WidgetKit entry point for the app extension. It only exposes the Live
/// Activity for Lock Screen / Dynamic Island lyrics; no Home Screen widget is
/// registered.
@main
struct RoyMMusicWidgetsBundle: WidgetBundle {
    var body: some Widget {
        LiveLyricsWidget()
    }
}

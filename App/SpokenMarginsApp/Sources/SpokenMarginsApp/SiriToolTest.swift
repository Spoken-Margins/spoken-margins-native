#if SM_SIRI_TOOLS
import AppIntents

/// In the owner's own TestFlight builds (#6858) and `scripts/phone-build --siri-test` builds only (#4814): offers both Margin actions to Siri AI as tools, so
/// "add a Margin" may work without the app's name while Spoken Margins is in front or its Live Activity shows. Needs
/// iOS 27.3 and a phone with Apple Intelligence.
///
/// Both, because an app with any tool loses all its App Shortcut phrases in Siri ("Bringing custom actions and content
/// to Siri", Apple): with only Add Margin here, "Record a Margin" would have no voice route. This is what
/// `@AppIntent(.tool)` expands to, written out so nothing outside this file changes when the switch is off.
@available(iOS 27.3, *)
extension AddMarginToSpokenMarginsIntent: ToolIntent {}

@available(iOS 27.3, *)
extension RecordMarginShortcutIntent: ToolIntent {}
#endif

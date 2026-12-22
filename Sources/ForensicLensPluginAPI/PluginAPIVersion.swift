import CForensicLensPlugin

/// The version of the plugin API.
///
/// Every plugin declares the version it was written against, in its
/// manifest and in its binary table. ForensicLens checks both before it
/// runs any of the plugin's code, so a change to this interface can never
/// silently break a plugin built for an older one: the plugin is skipped
/// with a message saying which version it needs.
///
/// The version only goes up for incompatible changes (a field removed, a
/// meaning changed). Additions that old plugins can ignore -- a new optional
/// metadata key, say -- keep it.
public enum PluginAPIVersion {
    /// The version this build implements and builds plugins against.
    public static let current = Int(FL_PLUGIN_API_VERSION)

    /// The versions this build of ForensicLens can load.
    public static let supported: ClosedRange<Int> = 1...1

    /// The C function a plugin library exports for this version
    /// (`FL_PLUGIN_ENTRY_SYMBOL` in the C header).
    public static let entrySymbol = "forensiclens_plugin_v1"
}

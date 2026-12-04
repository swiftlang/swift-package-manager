import SharedT

public enum TraitsTwoTracing {
    /// Which major of SharedT this library was compiled against.
    public static var sharedMajor: Int { SharedTInfo.major }
    /// The traits that major of SharedT was compiled with.
    public static var traitsSeen: [String] { SharedTInfo.enabledTraits }
}

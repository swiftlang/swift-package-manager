import LibOne
import LibTwo

public enum Mid12 {
    public static var report: String { "Mid12 sees LibOne=\(LibOne.sharedMajor) LibTwo=\(LibTwo.sharedMajor)" }
    public static func touch() -> [String] {
        _ = LibOne.registerAndDump()
        return LibTwo.registerAndDump()
    }
}

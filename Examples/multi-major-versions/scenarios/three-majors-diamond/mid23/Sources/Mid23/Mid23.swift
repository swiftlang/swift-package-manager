import LibTwo
import LibThree

public enum Mid23 {
    public static var report: String { "Mid23 sees LibTwo=\(LibTwo.sharedMajor) LibThree=\(LibThree.sharedMajor)" }
    public static func touch() -> [String] {
        _ = LibThree.registerAndDump()
        return LibTwo.registerAndDump()
    }
}

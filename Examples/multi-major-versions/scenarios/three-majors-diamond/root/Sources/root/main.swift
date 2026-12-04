import Mid12
import Mid23
// First run: `import Shared` failed ("unable to resolve module dependency: 'Shared'") because the root's compile got
// no `-module-alias` at all once it could see several buckets through Mid12 / Mid23, so its own bucket (the highest
// major of 1..<4, i.e. 3.x) is only reachable by its renamed name.
import Shared_v3

print(Mid12.report)
print(Mid23.report)
print("root's own Shared major = \(Shared_v3.SharedInfo.major)   (expected 3)")

print("Mid12 touch -> \(Mid12.touch())")
print("Mid23 touch -> \(Mid23.touch())   (expected the 2.x log to now hold two v2:LibTwo entries)")

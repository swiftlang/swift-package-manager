import ReOne
#if BOTH
import ReTwo
#endif

// Token reaches the root only through ReOne's `@_exported import Shared` (1.x).
let token = Token("via re-export")
print("token type: \(String(reflecting: type(of: token)))")

#if BOTH
// With ReTwo imported as well, both Shared_v1.Token and Shared_v2.Token are visible unqualified.
// Qualifying by the renamed module is the only way out: `Shared_v1.Token` / `Shared_v2.Token`.
#endif

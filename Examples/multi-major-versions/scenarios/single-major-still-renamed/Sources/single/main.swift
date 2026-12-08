import LibOne

// The module-qualified name is visible at runtime: it ends up in String(reflecting:), Mirror, error descriptions,
// Codable/NSKeyedArchiver type names and Objective-C class names.
print("token type: \(LibOne.tokenTypeName)")

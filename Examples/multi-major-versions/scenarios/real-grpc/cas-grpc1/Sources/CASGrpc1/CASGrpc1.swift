import GRPC

public enum CASGrpc1 {
    /// Module-qualified type name: shows which (possibly aliased) copy of grpc-swift this target linked.
    public static func describe() -> String { "cas-grpc1 -> \(String(reflecting: ClientConnection.self))" }
}

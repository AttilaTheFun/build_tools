import Foundation

/// What stopped a record or a check, said so that whoever reads the build's log can act on it.
public struct ImageLayerError: Error, CustomStringConvertible, Equatable {
    public var description: String
    public init(_ description: String) { self.description = description }
}

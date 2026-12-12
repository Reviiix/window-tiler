import Foundation
import AppKit

public protocol TilerAny {}

extension TilerAny {
    @discardableResult
    @inlinable
    public func apply(_ block: (Self) -> Void) -> Self {
        block(self)
        return self
    }

    @discardableResult
    @inlinable
    public func also(_ block: (Self) -> Void) -> Self {
        block(self)
        return self
    }

    @inlinable public func takeIf(_ predicate: (Self) -> Bool) -> Self? { predicate(self) ? self : nil }
    @inlinable public func then<R>(_ body: (Self) -> R) -> R { body(self) }

    var noopKeyPath: () {
        get { () }
        set {} // swiftlint:disable:this unused_setter_value
    }
}

extension Int: TilerAny {}
extension String: TilerAny {}
extension Character: TilerAny {}
extension Regex: TilerAny {}
extension Array: TilerAny {}
extension URL: TilerAny {}
extension CGFloat: TilerAny {}
extension AXUIElement: TilerAny {}
extension CGPoint: TilerAny {}

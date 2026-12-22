#if canImport(Combine)
@_exported import Combine
#else
/// Linux has no Combine. These stand-ins let the observable classes compile there, for the tests.
public protocol ObservableObject: AnyObject {}

@propertyWrapper
public struct Published<Value> {
    public var wrappedValue: Value
    public init(wrappedValue: Value) { self.wrappedValue = wrappedValue }
}
#endif

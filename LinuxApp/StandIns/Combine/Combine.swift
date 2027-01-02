// Combine on Linux is OpenCombine, a real implementation with the same API, not a stand-in. The few operators it lacks are here.
@_exported import OpenCombine
@_exported import OpenCombineDispatch
@_exported import OpenCombineFoundation
import Foundation
private final class State<T>: @unchecked Sendable { let lock = NSRecursiveLock(); var value: T; init(_ v: T) { value = v } }
public enum _Side<A, B> { case a(A), b(B) }
extension Publishers {
    public struct MergeMany<Upstream: Publisher>: Publisher {
        public typealias Output = Upstream.Output; public typealias Failure = Upstream.Failure
        let all: [Upstream]
        public init<S: Swift.Sequence>(_ s: S) where S.Element == Upstream { all = Array(s) }
        public init(_ s: Upstream...) { all = s }
        public func receive<S: Subscriber>(subscriber: S) where S.Input == Output, S.Failure == Failure {
            let subject = PassthroughSubject<Output, Failure>(), left = State(all.count)
            var bag: [AnyCancellable] = []
            subject.handleEvents(receiveCancel: { withExtendedLifetime(bag) {}; bag = [] }).receive(subscriber: subscriber)
            for p in all { p.sink(receiveCompletion: { c in if case .failure = c { subject.send(completion: c) } else { left.value -= 1; if left.value == 0 { subject.send(completion: .finished) } } }, receiveValue: { subject.send($0) }).store(in: &bag) }
        }
    }
}
extension Publisher {
    public func merge<P: Publisher>(with p: P...) -> Publishers.MergeMany<AnyPublisher<Output, Failure>> where P.Output == Output, P.Failure == Failure { .init([eraseToAnyPublisher()] + p.map { $0.eraseToAnyPublisher() }) }
    public func merge<P: Publisher, Q: Publisher>(with p: P, _ q: Q) -> Publishers.MergeMany<AnyPublisher<Output, Failure>> where P.Output == Output, P.Failure == Failure, Q.Output == Output, Q.Failure == Failure { .init([eraseToAnyPublisher(), p.eraseToAnyPublisher(), q.eraseToAnyPublisher()]) }
    public func merge<P: Publisher, Q: Publisher, R: Publisher>(with p: P, _ q: Q, _ r: R) -> Publishers.MergeMany<AnyPublisher<Output, Failure>> where P.Output == Output, P.Failure == Failure, Q.Output == Output, Q.Failure == Failure, R.Output == Output, R.Failure == Failure { .init([eraseToAnyPublisher(), p.eraseToAnyPublisher(), q.eraseToAnyPublisher(), r.eraseToAnyPublisher()]) }
    public func merge<Q: Publisher, R: Publisher, S: Publisher, T: Publisher>(with q: Q, _ r: R, _ s: S, _ t: T) -> Publishers.MergeMany<AnyPublisher<Output, Failure>> where Q.Output == Output, Q.Failure == Failure, R.Output == Output, R.Failure == Failure, S.Output == Output, S.Failure == Failure, T.Output == Output, T.Failure == Failure { .init([eraseToAnyPublisher(), q.eraseToAnyPublisher(), r.eraseToAnyPublisher(), s.eraseToAnyPublisher(), t.eraseToAnyPublisher()]) }
    public func merge<Q: Publisher, R: Publisher, S: Publisher, T: Publisher, U: Publisher>(with q: Q, _ r: R, _ s: S, _ t: T, _ u: U) -> Publishers.MergeMany<AnyPublisher<Output, Failure>> where Q.Output == Output, Q.Failure == Failure, R.Output == Output, R.Failure == Failure, S.Output == Output, S.Failure == Failure, T.Output == Output, T.Failure == Failure, U.Output == Output, U.Failure == Failure { .init([eraseToAnyPublisher(), q.eraseToAnyPublisher(), r.eraseToAnyPublisher(), s.eraseToAnyPublisher(), t.eraseToAnyPublisher(), u.eraseToAnyPublisher()]) }
    public func merge<Q: Publisher, R: Publisher, S: Publisher, T: Publisher, U: Publisher, V: Publisher>(with q: Q, _ r: R, _ s: S, _ t: T, _ u: U, _ v: V) -> Publishers.MergeMany<AnyPublisher<Output, Failure>> where Q.Output == Output, Q.Failure == Failure, R.Output == Output, R.Failure == Failure, S.Output == Output, S.Failure == Failure, T.Output == Output, T.Failure == Failure, U.Output == Output, U.Failure == Failure, V.Output == Output, V.Failure == Failure { .init([eraseToAnyPublisher(), q.eraseToAnyPublisher(), r.eraseToAnyPublisher(), s.eraseToAnyPublisher(), t.eraseToAnyPublisher(), u.eraseToAnyPublisher(), v.eraseToAnyPublisher()]) }
    public func merge<Q: Publisher, R: Publisher, S: Publisher, T: Publisher, U: Publisher, V: Publisher, W: Publisher>(with q: Q, _ r: R, _ s: S, _ t: T, _ u: U, _ v: V, _ w: W) -> Publishers.MergeMany<AnyPublisher<Output, Failure>> where Q.Output == Output, Q.Failure == Failure, R.Output == Output, R.Failure == Failure, S.Output == Output, S.Failure == Failure, T.Output == Output, T.Failure == Failure, U.Output == Output, U.Failure == Failure, V.Output == Output, V.Failure == Failure, W.Output == Output, W.Failure == Failure { .init([eraseToAnyPublisher(), q.eraseToAnyPublisher(), r.eraseToAnyPublisher(), s.eraseToAnyPublisher(), t.eraseToAnyPublisher(), u.eraseToAnyPublisher(), v.eraseToAnyPublisher(), w.eraseToAnyPublisher()]) }
    public func combineLatest<P: Publisher>(_ p: P) -> AnyPublisher<(Output, P.Output), Failure> where P.Failure == Failure {
        let first = map { _Side<Output, P.Output>.a($0) }.eraseToAnyPublisher(), second = p.map { _Side<Output, P.Output>.b($0) }.eraseToAnyPublisher()
        return Publishers.MergeMany<AnyPublisher<_Side<Output, P.Output>, Failure>>([first, second]).scan((Output?.none, P.Output?.none)) { held, next in switch next { case .a(let v): (v, held.1); case .b(let v): (held.0, v) } }
            .compactMap { a, b in if let a, let b { (a, b) } else { nil } }.eraseToAnyPublisher()
    }
}

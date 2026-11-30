import Foundation
import Testing

@Suite(.timeLimit(.minutes(1)))
struct ModTerminationTests {
  @Test func deadlineCanReplyWhileCleanupIsStillPending() async {
    let (waiting, started) = AsyncStream<Void>.makeStream()
    let (timer, expire) = AsyncStream<Void>.makeStream()
    let (cleanup, complete) = AsyncStream<Void>.makeStream()
    let (finished, didFinish) = AsyncStream<Void>.makeStream()
    let (replies, reply) = AsyncStream<Void>.makeStream()
    var count = 0
    ModTermination.waitForCleanup(waitForDeadline: { limit in
      #expect(limit == .seconds(2))
      await next(timer)
    }, shutdown: {
      started.yield(())
      await next(cleanup)
      didFinish.yield(())
    }, reply: {
      count += 1
      reply.yield(())
    })
    await next(waiting)
    expire.yield(())
    await next(replies)
    #expect(count == 1)
    complete.yield(())
    await next(finished)
    #expect(count == 1)
  }

  @Test func completedCleanupRepliesBeforeTheDeadline() async {
    let (timer, unused) = AsyncStream<Void>.makeStream()
    let (replies, reply) = AsyncStream<Void>.makeStream()
    defer { unused.finish() }
    var finished = false
    ModTermination.waitForCleanup(waitForDeadline: { _ in
      await next(timer)
    }, shutdown: {
      finished = true
    }, reply: {
      #expect(finished)
      reply.yield(())
    })
    await next(replies)
  }

  private func next(_ stream: AsyncStream<Void>) async {
    var iterator = stream.makeAsyncIterator()
    _ = await iterator.next()
  }
}

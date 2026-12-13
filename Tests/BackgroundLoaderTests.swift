//
//  BackgroundLoaderTests.swift
//  Fabric
//

import XCTest
@testable import Fabric

final class BackgroundLoaderTests: XCTestCase
{
    /// Waits until `loader` has no load running, up to 2 s.
    private func waitIdle<T>(_ loader: BackgroundLoader<T>, file: StaticString = #filePath, line: UInt = #line)
    {
        let deadline = Date().addingTimeInterval(2)
        while loader.isLoading && Date() < deadline { Thread.sleep(forTimeInterval: 0.005) }
        XCTAssertFalse(loader.isLoading, "load still running", file: file, line: line)
    }

    func testResultIsTakenOnce() throws
    {
        let loader = BackgroundLoader<Int>()
        loader.start { 42 }
        waitIdle(loader)

        XCTAssertEqual(try loader.takeFinished()?.get(), 42)
        XCTAssertNil(loader.takeFinished())
    }

    func testRestartDropsEarlierResult() throws
    {
        let loader = BackgroundLoader<Int>()
        let release = DispatchSemaphore(value: 0)
        let firstFinished = DispatchSemaphore(value: 0)
        loader.start {
            release.wait()
            firstFinished.signal()
            return 1
        }
        loader.start { 2 }
        waitIdle(loader)
        release.signal()
        firstFinished.wait()
        // Give the first task's completion time to try to publish.
        Thread.sleep(forTimeInterval: 0.05)

        XCTAssertEqual(try loader.takeFinished()?.get(), 2)
        XCTAssertNil(loader.takeFinished())
    }

    func testCancelDropsResult()
    {
        let loader = BackgroundLoader<Int>()
        let release = DispatchSemaphore(value: 0)
        loader.start {
            release.wait()
            return 1
        }
        loader.cancel()
        release.signal()
        Thread.sleep(forTimeInterval: 0.05)

        XCTAssertFalse(loader.isLoading)
        XCTAssertNil(loader.takeFinished())
    }

    func testErrorIsReported()
    {
        struct Failure: Error {}
        let loader = BackgroundLoader<Int>()
        loader.start { throw Failure() }
        waitIdle(loader)

        guard case .failure(let error)? = loader.takeFinished() else { return XCTFail("expected a failure") }
        XCTAssertTrue(error is Failure)
    }

    func testRunFinishesBeforeReturningAndDropsEarlierWork() throws
    {
        let loader = BackgroundLoader<Int>()
        let release = DispatchSemaphore(value: 0)
        loader.start {
            release.wait()
            return 1
        }
        loader.run { 2 }
        release.signal()
        Thread.sleep(forTimeInterval: 0.05)

        XCTAssertFalse(loader.isLoading)
        XCTAssertEqual(try loader.takeFinished()?.get(), 2)
        XCTAssertNil(loader.takeFinished())
    }
}

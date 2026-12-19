import Testing
@testable import Rastro

struct NavigationHistoryTests {
    @Test func startsEmpty() {
        let history = NavigationHistory<Int>()
        #expect(history.current == nil)
        #expect(!history.canGoBack)
        #expect(!history.canGoForward)
    }

    @Test func backAndForward() {
        var history = NavigationHistory<Int>()
        history.visit(1)
        history.visit(2)
        history.visit(3)
        #expect(history.goBack() == 2)
        #expect(history.goBack() == 1)
        #expect(history.goBack() == nil)
        #expect(history.goForward() == 2)
        #expect(history.current == 2)
        #expect(history.canGoForward)
    }

    @Test func visitingDiscardsForwardEntries() {
        var history = NavigationHistory<Int>()
        history.visit(1)
        history.visit(2)
        _ = history.goBack()
        history.visit(3)
        #expect(history.entries == [1, 3])
        #expect(!history.canGoForward)
    }

    @Test func replaceCurrentKeepsPosition() {
        var history = NavigationHistory<Int>()
        history.visit(1)
        history.visit(2)
        _ = history.goBack()
        history.replaceCurrent(10)
        #expect(history.entries == [10, 2])
        #expect(history.current == 10)
    }

    @Test func boundedByLimit() {
        var history = NavigationHistory<Int>(limit: 3)
        for value in 1...5 { history.visit(value) }
        #expect(history.entries == [3, 4, 5])
        #expect(history.current == 5)
        #expect(history.goBack() == 4)
    }
}

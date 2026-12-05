import Testing
@testable import LimaKit

struct ConsoleTabListTests {
    @Test func startsWithOneTabThatCantBeClosed() {
        var tabs = ConsoleTabList()
        #expect(tabs.numbers == [1] && tabs.selected == 1)
        tabs.close(1)
        #expect(tabs.numbers == [1])
    }

    @Test func addsUpToTheLimit() {
        var tabs = ConsoleTabList()
        for _ in 1..<ConsoleTabList.limit { #expect(tabs.add() != nil) }
        #expect(tabs.numbers == Array(1...ConsoleTabList.limit))
        #expect(tabs.selected == ConsoleTabList.limit)
        #expect(!tabs.canAdd)
        #expect(tabs.add() == nil)
        #expect(tabs.numbers.count == ConsoleTabList.limit)
    }

    @Test func closingSelectsTheRightNeighbourThenTheLeft() {
        var tabs = ConsoleTabList()
        tabs.add(); tabs.add()           // 1 2 3, 3 selected
        tabs.select(2)
        tabs.close(2)
        #expect(tabs.numbers == [1, 3] && tabs.selected == 3)
        tabs.close(3)
        #expect(tabs.numbers == [1] && tabs.selected == 1)
    }

    @Test func closingAnotherTabKeepsTheSelection() {
        var tabs = ConsoleTabList()
        tabs.add(); tabs.add()
        tabs.select(1)
        tabs.close(3)
        #expect(tabs.selected == 1)
    }

    @Test func reusesTheSmallestFreeNumberAtTheEnd() {
        var tabs = ConsoleTabList()
        tabs.add(); tabs.add()           // 1 2 3
        tabs.close(2)
        #expect(tabs.add() == 2)
        #expect(tabs.numbers == [1, 3, 2])
    }

    @Test func selectingAMissingTabDoesNothing() {
        var tabs = ConsoleTabList()
        tabs.select(5)
        #expect(tabs.selected == 1)
    }
}

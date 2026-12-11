import XCTest

extension XCUIApplication {
    /// "Start interview", "Start sales call" or "Start meeting" (it follows the session type), with
    /// " (listening only)" when speech is unavailable — present only on Neverblank's home.
    var startInterviewButton: XCUIElement {
        buttons.matching(NSPredicate(format: "label BEGINSWITH 'Start interview' OR label BEGINSWITH 'Start sales call' OR label BEGINSWITH 'Start meeting'")).firstMatch
    }

    /// Neverblank opens directly on its home screen, with no entry step. True once it is showing.
    @discardableResult
    func waitForNeverblankHome(timeout: TimeInterval = 20) -> Bool {
        startInterviewButton.waitForExistence(timeout: timeout)
    }

    /// Scrolls the home screen until `element` can be tapped.
    func scrollTo(_ element: XCUIElement, maxSwipes: Int = 8) {
        var swipes = 0
        while !element.isHittable && swipes < maxSwipes {
            swipeUp()
            swipes += 1
        }
    }
}

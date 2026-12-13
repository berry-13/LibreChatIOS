import DesignKit
import LibreChatDomain
import SwiftUI

/// The classic LibreChat-web landing greeting: a slot schedule (time of day,
/// weekday variants) with a per-calendar-day rotation, and a personalized
/// variant when the account name is known. Mirrors web's
/// `greeting.ts` + `useGreeting` so the phrases and their selection behavior
/// match the reference client exactly.
enum LibreChatGreeting {
    struct Option {
        let plain: String
        let named: String
    }

    private static let lateNight: [Option] = [
        Option(plain: "Up late?", named: "Up late, %@?"),
        Option(plain: "Still up?", named: "Still up, %@?"),
        Option(plain: "What shall we think through?", named: "What shall we think through, %@?"),
    ]
    private static let dawn: [Option] = [
        Option(plain: "Early bird or night owl?", named: "Early bird or night owl, %@?"),
        Option(plain: "Still up, or up already?", named: "Still up, or up already, %@?"),
        Option(plain: "Up before the sun", named: "Up before the sun, %@?"),
        Option(plain: "Hey, early bird", named: "Up early, %@?"),
    ]
    private static let morning: [Option] = [
        Option(plain: "Good morning", named: "Good morning, %@"),
        Option(plain: "What's the first move?", named: "What's the first move, %@?"),
        Option(plain: "Ready when you are", named: "Ready when you are, %@"),
    ]
    private static let afternoon: [Option] = [
        Option(plain: "Good afternoon", named: "Good afternoon, %@"),
        Option(plain: "How's the day going?", named: "How's the day going, %@?"),
        Option(plain: "What are we working on?", named: "What are we working on, %@?"),
    ]
    private static let evening: [Option] = [
        Option(plain: "Good evening", named: "Good evening, %@"),
        Option(plain: "Winding down?", named: "Winding down, %@?"),
        Option(plain: "What's left on the list?", named: "What's left on the list, %@?"),
    ]

    private static let cooking = Option(plain: "What's cooking?", named: "What's cooking, %@?")
    private static let welcomeBack = Option(plain: "Welcome back!", named: "Welcome back, %@!")
    private static let newWeek = Option(plain: "New week, fresh page", named: "New week, fresh page, %@")
    private static let backAtIt = Option(plain: "Back at it", named: "Back at it, %@")
    private static let eveningShift = Option(plain: "The evening shift begins", named: "Evening shift, %@?")
    private static let happyThursday = Option(plain: "Happy Thursday", named: "Happy Thursday, %@")
    private static let coffee = Option(plain: "Coffee and a plan?", named: "Coffee and a plan, %@?")
    private static let tackle = Option(plain: "What are we tackling?", named: "What are we tackling, %@?")

    /// One slot: options apply strictly before this hour of day.
    private struct Slot {
        let until: Int
        let options: [Option]
    }

    private static let defaultSlots: [Slot] = [
        Slot(until: 4, options: lateNight),
        Slot(until: 7, options: dawn),
        Slot(until: 12, options: morning),
        Slot(until: 17, options: afternoon),
        Slot(until: 22, options: evening),
        Slot(until: 24, options: lateNight),
    ]

    private static func slots(forWeekday weekday: Int) -> [Slot] {
        switch weekday {
        case 1: // Sunday
            [
                Slot(until: 4, options: lateNight),
                Slot(until: 7, options: dawn),
                Slot(until: 12, options: morning + [cooking]),
                Slot(until: 17, options: afternoon),
                Slot(until: 22, options: evening + [welcomeBack]),
                Slot(until: 24, options: lateNight),
            ]
        case 2: // Monday
            [
                Slot(until: 4, options: lateNight),
                Slot(until: 7, options: dawn),
                Slot(until: 12, options: morning + [newWeek]),
                Slot(until: 17, options: afternoon + [backAtIt]),
                Slot(until: 22, options: evening + [eveningShift]),
                Slot(until: 24, options: lateNight),
            ]
        case 4: // Wednesday
            [
                Slot(until: 4, options: lateNight),
                Slot(until: 7, options: dawn),
                Slot(until: 12, options: morning),
                Slot(until: 17, options: afternoon),
                Slot(until: 22, options: evening + [welcomeBack]),
                Slot(until: 24, options: lateNight),
            ]
        case 5: // Thursday
            [
                Slot(until: 4, options: lateNight),
                Slot(until: 7, options: dawn),
                Slot(until: 12, options: morning + [happyThursday]),
                Slot(until: 17, options: afternoon),
                Slot(until: 22, options: evening),
                Slot(until: 24, options: lateNight),
            ]
        case 6: // Friday
            [
                Slot(until: 4, options: lateNight),
                Slot(until: 7, options: dawn),
                Slot(until: 12, options: morning),
                Slot(until: 17, options: afternoon),
                Slot(until: 22, options: evening + [eveningShift]),
                Slot(until: 24, options: lateNight),
            ]
        case 7: // Saturday
            [
                Slot(until: 4, options: lateNight),
                Slot(until: 7, options: dawn),
                Slot(until: 12, options: morning + [coffee]),
                Slot(until: 17, options: afternoon + [tackle]),
                Slot(until: 22, options: evening),
                Slot(until: 24, options: lateNight),
            ]
        default: // Tuesday and any fallback
            defaultSlots
        }
    }

    static func resolved(userName: String?, date: Date = Date()) -> String {
        let calendar = Calendar.current
        let components = calendar.dateComponents([.weekday, .hour, .day], from: date)
        let slots = slots(forWeekday: components.weekday ?? 3)
        let hour = components.hour ?? 12
        let slotIndex = slots.firstIndex { hour < $0.until } ?? slots.count - 1
        let options = slots[slotIndex].options
        // Variant rotates by calendar day so it holds steady within a slot
        // but differs across days, the web's exact selection behavior.
        let dayNumber = components.day ?? 1
        let option = options[(dayNumber + slotIndex) % options.count]
        if let userName, !userName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return String(format: option.named, userName)
        }
        return option.plain
    }
}

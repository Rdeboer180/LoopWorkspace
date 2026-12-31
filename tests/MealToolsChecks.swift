// Standalone checks for the meal-tools code and the 🥜 delayed-metabolic curve.
// Run from the workspace root (see tests/review-verification.md):
//
//   swiftc -parse-as-library -o /tmp/mealtools-checks \
//     tests/MealToolsChecks.swift tests/CarbAbsorptionShim.swift \
//     LoopKit/LoopKit/CarbKit/MealTools.swift \
//     LoopKit/LoopKit/CarbKit/DelayedMetabolicResponseAbsorption.swift && /tmp/mealtools-checks
//
// These are math/format checks only. They do not exercise Core Data, the UI,
// notifications, or Loop's dosing pipeline.

import Foundation

@main
struct MealToolsChecks {
    static var checks = 0
    static func require(_ condition: @autoclosure () throws -> Bool, _ message: String) rethrows {
        let ok = try condition()
        precondition(ok, message); checks += 1
    }
    static func rejects(_ text: String) {
        do { _ = try FavoriteFoodCSV.decode(text); fatalError("Invalid CSV accepted") }
        catch { checks += 1 }
    }
    static func near(_ a: Double, _ b: Double, _ tol: Double = 1e-9) -> Bool { abs(a - b) <= tol }

    static func main() throws {
        try csvChecks()
        try reminderChecks()
        try curveChecks()
        print("Passed \(checks) meal-tools checks")
    }

    // MARK: - CSV

    static func csvChecks() throws {
        let rows = [
            FavoriteCSVRecord(id: UUID().uuidString, name: "Apple, \"dessert\"\nsecond line 🥜", grams: 350,
                              foodType: "🥜 nuts", absorptionMinutes: 720, patternIdentifier: MealAbsorptionPattern.delayedMetabolicV1),
            FavoriteCSVRecord(id: UUID().uuidString, name: "=HYPERLINK(\"example\")", grams: 1.5,
                              foodType: "'quoted", absorptionMinutes: 30, patternIdentifier: nil)
        ]
        let csv = FavoriteFoodCSV.encode(rows)
        let decoded = try FavoriteFoodCSV.decode(csv)
        require(decoded == rows, "Unicode, quoting, newlines, formulas and IDs must round trip")
        require(csv.contains("'=HYPERLINK"), "Formula-like text must be escaped")
        try require(try FavoriteFoodCSV.decode("\u{FEFF}" + csv) == rows, "UTF-8 BOM must be accepted")
        try require(try FavoriteFoodCSV.decode(csv.replacingOccurrences(of: "\r\n", with: "\n")) == rows, "LF CSV must be accepted")
        let standardRow = csv.replacingOccurrences(of: MealAbsorptionPattern.delayedMetabolicV1, with: MealAbsorptionPattern.standard)
        try require(try FavoriteFoodCSV.decode(standardRow)[0].patternIdentifier == MealAbsorptionPattern.standard, "Standard pattern must import")
        rejects(csv.replacingOccurrences(of: "350.0", with: "350.1"))
        rejects(csv.replacingOccurrences(of: "350.0", with: "nan"))
        rejects(csv.replacingOccurrences(of: "350.0", with: "inf"))
        rejects(csv.replacingOccurrences(of: "350.0", with: "0"))
        rejects(csv.replacingOccurrences(of: "720.0", with: "721"))
        rejects(csv.replacingOccurrences(of: "30.0", with: "29"))
        rejects(csv.replacingOccurrences(of: MealAbsorptionPattern.delayedMetabolicV1, with: "future-unknown-v9"))
        rejects(csv.replacingOccurrences(of: MealAbsorptionPattern.delayedMetabolicV1, with: "delayed-metabolic-preview-v1"))
        rejects(FavoriteFoodCSV.encode([rows[0], rows[0]]))
        rejects("schema_version,id\n1,abc\n")
        rejects("\"unfinished")
        rejects(csv.replacingOccurrences(of: "\"carbs_g\"", with: "\"grams\""))
        rejects(String(repeating: "a", count: FavoriteFoodCSV.maximumBytes + 1))
        rejects(FavoriteFoodCSV.encode(Array(repeating: rows[0], count: 1001)))
    }

    // MARK: - Reminders

    static func reminderChecks() throws {
        let reminder = RecurringPresetReminder(presetID: UUID(), weekdays: [2, 4, 6], hour: 9, minute: 30)
        require(reminder.isValid, "Weekday schedule should validate")
        require(reminder.calendarComponents.map(\.weekday) == [2, 4, 6], "Every selected weekday needs one trigger")
        require(reminder.calendarComponents.allSatisfy { $0.timeZone == nil && $0.hour == 9 && $0.minute == 30 }, "Reminders must follow local wall time")
        var invalid = reminder; invalid.weekdays = []
        require(!invalid.isValid && invalid.calendarComponents.isEmpty, "Empty schedules should be rejected")
        invalid = reminder; invalid.hour = 24
        require(!invalid.isValid, "Invalid hours must be rejected")
        invalid = reminder; invalid.weekdays = [0, 8]
        require(!invalid.isValid, "Invalid weekdays must be rejected")
        invalid = reminder; invalid.enabled = false
        require(invalid.calendarComponents.isEmpty, "Disabled reminders must schedule nothing")
        let restored = try JSONDecoder().decode(RecurringPresetReminder.self, from: JSONEncoder().encode(reminder))
        require(restored == reminder, "Schedule identity and timing must survive relaunch")

        // Auto-start: on by default, and reminders saved before the field existed decode as auto-start.
        require(reminder.startsAutomatically, "New reminders start their preset automatically")
        var legacy = try JSONSerialization.jsonObject(with: JSONEncoder().encode(reminder)) as! [String: Any]
        legacy.removeValue(forKey: "startsAutomatically")
        let upgraded = try JSONDecoder().decode(RecurringPresetReminder.self, from: JSONSerialization.data(withJSONObject: legacy))
        require(upgraded.startsAutomatically && upgraded.presetID == reminder.presetID, "Older saved reminders upgrade to auto-start")
        var manual = reminder; manual.startsAutomatically = false
        try require(try JSONDecoder().decode(RecurringPresetReminder.self, from: JSONEncoder().encode(manual)) == manual, "Reminder-only choice must survive relaunch")

        // Latest occurrence, local wall time (Mon/Wed/Fri 09:30), in a DST zone.
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "America/Indiana/Indianapolis")!
        func at(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int) -> Date {
            cal.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi))!
        }
        // 2026-11-16 is a Monday.
        require(reminder.latestOccurrence(atOrBefore: at(2026, 11, 16, 9, 30), calendar: cal) == at(2026, 11, 16, 9, 30), "Occurrence counts at the exact minute")
        require(reminder.latestOccurrence(atOrBefore: at(2026, 11, 16, 9, 44), calendar: cal) == at(2026, 11, 16, 9, 30), "Later the same day returns today's time")
        require(reminder.latestOccurrence(atOrBefore: at(2026, 11, 16, 9, 29), calendar: cal) == at(2026, 11, 13, 9, 30), "Before the time on Monday returns Friday's")
        require(reminder.latestOccurrence(atOrBefore: at(2026, 11, 17, 23, 0), calendar: cal) == at(2026, 11, 16, 9, 30), "Tuesday returns Monday's")
        require(reminder.latestOccurrence(atOrBefore: at(2026, 11, 22, 12, 0), calendar: cal) == at(2026, 11, 20, 9, 30), "Sunday returns Friday's")
        // DST: 2026-11-01 (Sun) falls back; 2026-03-08 (Sun) springs forward at 02:00.
        let sunday = RecurringPresetReminder(presetID: UUID(), weekdays: [1], hour: 9, minute: 30)
        require(sunday.latestOccurrence(atOrBefore: at(2026, 11, 1, 10, 0), calendar: cal) == at(2026, 11, 1, 9, 30), "Fall-back day keeps 09:30 local")
        let early = RecurringPresetReminder(presetID: UUID(), weekdays: [1], hour: 2, minute: 30)
        if let skipped = early.latestOccurrence(atOrBefore: at(2026, 3, 8, 4, 0), calendar: cal) {
            require(cal.isDate(skipped, inSameDayAs: at(2026, 3, 8, 12, 0)) && skipped <= at(2026, 3, 8, 4, 0), "Skipped 02:30 moves later the same day")
        } else { require(false, "Spring-forward day still has an occurrence") }
        var off = reminder; off.enabled = false
        require(off.latestOccurrence(atOrBefore: at(2026, 11, 16, 10, 0), calendar: cal) == nil, "Disabled reminders never occur")

        // Insulin needs by weekday (patch 14). 2026-11-16 is a Monday (2), 2026-11-20 a Friday (6).
        require(reminder.insulinNeedsByWeekday.isEmpty, "New reminders start the preset as saved")
        require(upgraded.insulinNeedsByWeekday.isEmpty && upgraded.insulinNeeds(for: at(2026, 11, 20, 9, 30), calendar: cal) == nil, "Older saved reminders keep starting the preset as saved")
        var byDay = reminder; byDay.insulinNeedsByWeekday = [6: 0.6]
        require(byDay.isValid && byDay.insulinNeeds(for: at(2026, 11, 20, 9, 30), calendar: cal) == 0.6, "Friday uses its own number")
        require(byDay.insulinNeeds(for: at(2026, 11, 16, 9, 30), calendar: cal) == nil, "Monday stays as saved")
        try require(try JSONDecoder().decode(RecurringPresetReminder.self, from: JSONEncoder().encode(byDay)) == byDay, "By-day numbers must survive relaunch")
        var late = byDay; late.weekdays = [6]; late.hour = 23; late.minute = 55
        let lateTime = late.latestOccurrence(atOrBefore: at(2026, 11, 21, 0, 4), calendar: cal)!
        require(late.insulinNeeds(for: lateTime, calendar: cal) == 0.6, "A start just after midnight uses the scheduled day")
        for bad in [0.29, 1.31, 0, -1, Double.nan, Double.infinity] {
            var wrong = byDay; wrong.insulinNeedsByWeekday = [6: bad]
            require(!wrong.isValid && wrong.insulinNeeds(for: at(2026, 11, 20, 9, 30), calendar: cal) == nil, "Out-of-range needs are rejected and never used")
        }
        var wrongDay = byDay; wrongDay.insulinNeedsByWeekday = [8: 0.6]
        require(!wrongDay.isValid, "Only calendar weekdays can carry a number")
        typealias R = RecurringPresetReminder
        require(near(R.steppedInsulinNeeds(nil, preset: 0.8, up: false)!, 0.75), "First step down is 5 points below the preset")
        require(R.steppedInsulinNeeds(0.75, preset: 0.8, up: true) == nil, "Stepping back to the preset clears the day")
        require(near(R.steppedInsulinNeeds(0.31, preset: 0.8, up: false)!, 0.3) && near(R.steppedInsulinNeeds(1.28, preset: 0.8, up: true)!, 1.3), "Steps stop at the limits")
    }

    // MARK: - 🥜 Delayed metabolic response curve

    static func curveChecks() throws {
        // v3 (2026-12-11) = 70% v2 + 30% v1 on the cumulative curve.
        let v2: [(t: Double, p: Double)] = [(0, 0), (1.0 / 12, 0.12), (3.0 / 12, 0.46), (5.0 / 12, 0.65), (7.0 / 12, 0.83), (8.0 / 12, 0.91), (10.0 / 12, 0.98), (1, 1)]
        let v1: [(t: Double, p: Double)] = [(0, 0), (0.125, 0.05), (0.25, 0.13), (0.36, 0.23), (0.43, 0.33), (0.57, 0.60), (0.64, 0.70), (0.80, 0.86), (1, 1)]
        func lerp(_ k: [(t: Double, p: Double)], _ t: Double) -> Double {
            for i in 1..<k.count where t <= k[i].t {
                return k[i - 1].p + (t - k[i - 1].t) / (k[i].t - k[i - 1].t) * (k[i].p - k[i - 1].p)
            }
            return 1
        }
        let blend = { (t: Double) in 0.7 * lerp(v2, t) + 0.3 * lerp(v1, t) }

        let model = DelayedMetabolicResponseAbsorption()
        let knees = DelayedMetabolicResponseAbsorption.knees

        // Every knee is the blend, to the 3 decimals written in the source.
        for k in knees {
            require(near(k.p, blend(k.t), 0.0006), "Knee at \(k.t) = 0.7·v2 + 0.3·v1 (\(blend(k.t)))")
        }
        // Between knees the shipped curve stays within 0.002 of the exact blend.
        for i in 0...1200 {
            let t = Double(i) / 1200
            require(abs(model.percentAbsorptionAtPercentTime(t) - blend(t)) < 0.0006, "Curve tracks the blend at \(t)")
        }

        // Shape invariants.
        require(knees.first!.t == 0 && knees.first!.p == 0 && knees.last!.t == 1 && knees.last!.p == 1, "Curve spans 0→1")
        for i in 1..<knees.count {
            require(knees[i].t > knees[i - 1].t && knees[i].p > knees[i - 1].p, "Knees strictly increasing (invertible)")
        }
        func rate(_ a: Double, _ b: Double) -> Double { (model.percentAbsorptionAtPercentTime(b) - model.percentAbsorptionAtPercentTime(a)) / (b - a) }
        let fastest = DelayedMetabolicResponseAbsorption.peakRateWindow
        let late = DelayedMetabolicResponseAbsorption.lateRiseWindow
        let early = rate(fastest.lowerBound, fastest.upperBound)
        let dip = rate(0.25, 0.36)
        let rise = rate(late.lowerBound, late.upperBound)
        require(near(early, 1.6, 0.01), "Fastest segment 1–3 h at 1.6× the mean")
        require(rise > dip * 1.2, "Late rise (\(rise)) is faster than the 3–4.3 h dip (\(dip))")
        require(rise < early, "Late rise stays smaller than the early peak")
        for i in 1..<knees.count {
            let r = (knees[i].p - knees[i - 1].p) / (knees[i].t - knees[i - 1].t)
            require(r <= early * 1.03, "No segment meaningfully faster than the advertised fastest window")
        }

        // Pointwise: monotone, bounded, inverse consistent, totals conserved.
        var last = -1.0
        for i in 0...1000 {
            let t = Double(i) / 1000
            let p = model.percentAbsorptionAtPercentTime(t)
            require(p >= last && p >= 0 && p <= 1, "Monotone and bounded at \(t)")
            if p > 0 && p < 1 { require(near(model.percentTimeAtPercentAbsorption(p), t, 1e-9), "Inverse at \(t)") }
            last = p
        }
        require(model.percentAbsorptionAtPercentTime(-0.1) == 0 && model.percentAbsorptionAtPercentTime(1.5) == 1, "Clamped outside 0…1")
        require(near(model.absorbedCarbs(of: 300, atTime: 12 * 3600, absorptionTime: 12 * 3600), 300), "All 300 g absorbed at the end of a 12 h entry")
        require(near(model.absorbedCarbs(of: 300, atTime: 6 * 3600, absorptionTime: 12 * 3600) + model.unabsorbedCarbs(of: 300, atTime: 6 * 3600, absorptionTime: 12 * 3600), 300), "Absorbed + unabsorbed = total")

        // Numbers quoted in the curve's doc comment, at a 12 h entry.
        func pct(_ h: Double) -> Double { model.percentAbsorptionAtPercentTime(h / 12) }
        require(near(pct(3), 0.361) && near(pct(5), 0.548, 0.001) && near(pct(8), 0.855), "Documented 12 h milestones")
        require(pct(5) < lerp(v2, 5.0 / 12) - 0.09, "About 10 points more on board at 5 h than v2")

        // Preview windows scale with the selected duration.
        for hours in [6.0, 8.0, 9.0, 12.0] {
            let d = hours * 3600
            let p = DelayedMetabolicResponsePreview()
            let w = p.peakAbsorptionWindow(after: d), l = p.lateRiseWindow(after: d)
            require(near(w.lowerBound, d / 12) && near(w.upperBound, d / 4), "Fastest window scales (\(hours) h)")
            require(near(l.lowerBound, 0.43 * d) && near(l.upperBound, 0.57 * d), "Late-rise window scales (\(hours) h)")
            require(near(p.absorbed(0.5, after: d), d * model.percentTimeAtPercentAbsorption(0.5)), "Preview half-absorbed matches the model (\(hours) h)")
        }

        // Identifiers are stable and the retired preview identifier is not accepted.
        require(MealAbsorptionPattern.delayedMetabolicV1 == "delayed-metabolic-v1" && MealAbsorptionPattern.standard == "standard-v1", "Persisted identifiers unchanged")
        require(MealAbsorptionPattern.isSupported(nil) && !MealAbsorptionPattern.isSupported("delayed-metabolic-preview-v1"), "nil is legacy; unknown ids unsupported")
    }
}

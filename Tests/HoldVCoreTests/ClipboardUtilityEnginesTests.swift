import Foundation
import HoldVCore
import Testing

@Suite("Command+V Utility Engines (Markdown<->HTML, JSON<->YAML, Cron, SHA-256)")
struct ClipboardUtilityEnginesTests {

    @Test("Detects Markdown and converts cleanly to styled HTML without script/tag injection")
    func markdownToHTML() {
        let md = """
        # Release Notes

        Check **HoldV** at [官网](https://github.com/bug-origin/HoldV) with `⌘V`.

        - Fast *native* engine
        - Escapes <script>alert(1)</script>

        | Tool | License |
        | --- | --- |
        | HoldV | MIT |

        ```swift
        let x = 1 < 2
        ```
        """
        #expect(MarkdownRichTextEngine.looksLikeMarkdown(md))
        #expect(!MarkdownRichTextEngine.looksLikeMarkdown(#"{"key":"value"}"#))
        #expect(!MarkdownRichTextEngine.looksLikeMarkdown("just a plain sentence"))

        let html = MarkdownRichTextEngine.markdownToCleanHTML(md)
        #expect(html.contains("<h1"))
        #expect(html.contains("<strong>HoldV</strong>"))
        #expect(html.contains("<a href=\"https://github.com/bug-origin/HoldV\""))
        #expect(html.contains("<code"))
        #expect(html.contains("<ul"))
        #expect(html.contains("<table"))
        #expect(html.contains("&lt;script&gt;alert(1)&lt;/script&gt;"))
        #expect(html.contains("let x = 1 &lt; 2"))
    }

    @Test("Converts rich HTML back into clean Markdown preserving headings, links, lists, and tables")
    func htmlToMarkdown() {
        let html = """
        <html><head><style>body{color:red;}</style></head><body>
        <h2>Weekly Update</h2>
        <p>Visit <a href="https://example.com">Example</a> and check <strong>status</strong> &amp; <code>v1.3</code>.</p>
        <ul><li>Item A</li><li>Item B</li></ul>
        <table><tr><th>Name</th><th>Score</th></tr><tr><td>Alice</td><td>98</td></tr></table>
        </body></html>
        """
        let md = MarkdownRichTextEngine.htmlToMarkdown(html)
        #expect(md.contains("## Weekly Update"))
        #expect(md.contains("[Example](https://example.com)"))
        #expect(md.contains("**status** & `v1.3`"))
        #expect(md.contains("- Item A"))
        #expect(md.contains("- Item B"))
        #expect(md.contains("| Name | Score |"))
        #expect(md.contains("| Alice | 98 |"))
    }

    @Test("Round-trips JSON <-> YAML cleanly across nested maps, lists, booleans, numbers, and comments")
    func jsonYAMLConversion() {
        let rawJSON = """
        {
          "app": "HoldV",
          "version": 1.3,
          "pro": true,
          "tags": ["clipboard", "macos"],
          "config": {
            "port": 8080,
            "note": "true"
          }
        }
        """
        let yaml = JSONYAMLConverter.jsonToYAML(rawJSON)
        #expect(yaml != nil)
        guard let yaml else { return }
        #expect(JSONYAMLConverter.looksLikeYAML(yaml))
        #expect(yaml.contains("app: HoldV"))
        #expect(yaml.contains("pro: true"))
        #expect(yaml.contains("note: \"true\""))

        let backJSON = JSONYAMLConverter.yamlToJSON(yaml, pretty: false)
        #expect(backJSON != nil)
        if let data = backJSON?.data(using: .utf8),
           let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            #expect(parsed["app"] as? String == "HoldV")
            #expect(parsed["pro"] as? Bool == true)
            #expect((parsed["tags"] as? [String]) == ["clipboard", "macos"])
            let cfg = parsed["config"] as? [String: Any]
            #expect(cfg?["port"] as? Int == 8080)
            #expect(cfg?["note"] as? String == "true")
        } else {
            Issue.record("Failed to parse converted JSON back from YAML")
        }

        // Verify YAML with comments and nested list-of-objects
        let yamlWithComments = """
        # deployment config
        service: holdv-sync
        replicas: 3
        endpoints:
          - host: api.holdv.app
            tls: true
        """
        #expect(JSONYAMLConverter.looksLikeYAML(yamlWithComments))
        #expect(!JSONYAMLConverter.looksLikeYAML("https://holdv.app/docs"))
        let converted = JSONYAMLConverter.yamlToJSON(yamlWithComments, pretty: true)
        #expect(converted?.contains("\"service\" : \"holdv-sync\"") == true)
        #expect(converted?.contains("\"replicas\" : 3") == true)
    }

    @Test("Parses 5-field Cron expressions, computes next 5 runs accurately, and emits a LiveSmartChip")
    func cronScheduleAndSmartChip() {
        var cal = Calendar(identifier: .gregorian)
        let utc = TimeZone(secondsFromGMT: 0)!
        cal.timeZone = utc
        // Fixed reference: Friday, 2026-01-02 08:30:00 UTC
        let refDate = cal.date(from: DateComponents(year: 2026, month: 1, day: 2, hour: 8, minute: 30))!

        let weekdayCron = CronExpressionEngine.parse("0 9 * * 1-5", now: refDate, timeZone: utc)
        #expect(weekdayCron != nil)
        #expect(weekdayCron?.nextRuns.count == 5)
        if let runs = weekdayCron?.nextRuns {
            // Run 1: Fri Jan 2 09:00; Run 2: Mon Jan 5 09:00 (skips Sat Jan 3 & Sun Jan 4!)
            let c1 = cal.dateComponents([.year, .month, .day, .hour, .minute], from: runs[0])
            let c2 = cal.dateComponents([.year, .month, .day, .hour, .minute], from: runs[1])
            #expect(c1.day == 2 && c1.hour == 9 && c1.minute == 0)
            #expect(c2.day == 5 && c2.hour == 9 && c2.minute == 0)
        }

        let every15 = CronExpressionEngine.parse("*/15 * * * *", now: refDate, timeZone: utc)
        #expect(every15?.nextRuns.count == 5)

        let dailyPreset = CronExpressionEngine.parse("@daily", now: refDate, timeZone: utc)
        #expect(dailyPreset?.nextRuns.count == 5)

        // Reject ordinary text / dates / IPs
        #expect(CronExpressionEngine.parse("2026 01 02 08 30", now: refDate, timeZone: utc) == nil)
        #expect(CronExpressionEngine.parse("hello world foo bar baz", now: refDate, timeZone: utc) == nil)

        // LiveSmartChip integration
        let chips = LiveSmartChipEngine.analyze("0 9 * * 1-5", now: refDate, localTimeZone: utc)
        #expect(chips.count == 1)
        #expect(chips.first?.kind == .cron)
    }

    @Test("Extracts SHA-256 digests across standard formats and verifies match vs mismatch cleanly")
    func sha256ChecksumMatching() {
        let realDigest = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        let wrongDigest = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"

        #expect(FileChecksumMatcher.extractDigest(from: realDigest)?.hex == realDigest)
        #expect(FileChecksumMatcher.extractDigest(from: "SHA256 (HoldV.dmg) = \(realDigest.uppercased())")?.hex == realDigest)
        #expect(FileChecksumMatcher.extractDigest(from: "\(realDigest)  HoldV-1.3.0-arm64.zip")?.hex == realDigest)
        #expect(FileChecksumMatcher.extractDigest(from: "https://example.com/\(realDigest)") == nil)
        #expect(FileChecksumMatcher.extractDigest(from: String(repeating: "9", count: 64)) == nil)

        let matched = FileChecksumMatcher.verify(
            fileSHA256: realDigest,
            againstRecentCandidates: [
                ("Notes", "just text"),
                ("Checksum", "\(realDigest)  HoldV.dmg")
            ]
        )
        #expect(matched == .matched(algorithm: .sha256, digest: realDigest, sourceTitle: "Checksum"))

        let mismatched = FileChecksumMatcher.verify(
            fileSHA256: realDigest,
            againstRecentCandidates: [
                ("Official Hash", wrongDigest)
            ]
        )
        #expect(mismatched == .mismatched(
            algorithm: .sha256,
            actualDigest: realDigest,
            expectedDigest: wrongDigest,
            sourceTitle: "Official Hash"
        ))
    }
}

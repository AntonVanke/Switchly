import Foundation

@main
struct RemoteQuestionLabelChecks {
    static func main() {
        typealias Card = DesktopQuestionControl
        let title = "如果明天放假，你最想做什么？可以点选一项，也可以自己输入答案。"
        let options = ["🌊 去海边散步", "⛰️ 去爬山", "🎬 在家看电影", "😴 睡到自然醒"]
        precondition(Card.hasQuestion(title, lines:["问题", "如果明天放假，你最想做什么？", "可以点选一项，也可以自己输入答案。"] + options))
        precondition(Card.hasQuestion("选择 **第二项** 吗？", lines:["选择", "第二项", "吗？"]))
        precondition(Card.hasQuestion("选 `A` 还是 B？", lines:["选 A 还是 B？"]))
        precondition(!Card.hasQuestion(title, lines:["历史消息 " + title] + options))
        precondition(!Card.hasQuestion(title, lines:["如果明天放假，你最想做什么？"]))
        precondition(Card.matchOptions(options, expected:options))
        precondition(Card.matchOptions(["🌊 去海边散步（推荐）","⛰ 去爬山","🎬  在家看电影","😴\n睡到自然醒"], expected:options))
        precondition(!Card.matchOptions(Array(options.reversed()), expected:options))
        precondition(!Card.matchOptions(Array(options.dropLast()), expected:options))
        precondition(!Card.matchOptions(["😃 睡到自然醒"], expected:["😴 睡到自然醒"]))
        precondition(!Card.matchOptions(["睡到自然醒"], expected:["😴 睡到自然醒"]))
        precondition(!Card.matchOptions(["⛰","⛰️"], expected:["⛰","⛰️"]))
        precondition(!Card.matchOptions(["👨‍💻","👩‍💻"], expected:["👨‍💻","👩"]))
        precondition(Card.matchOptions([], expected:[]))
        let digest = RemoteQueueEntry.digest
        precondition(digest("甲\n") == digest("甲"))
        precondition(digest("\r\n甲\r\n乙\n") == digest("甲\n乙"))
        precondition(digest("e\u{301}") == digest("é"))
        precondition(digest("甲\n乙") != digest("甲\n\n乙"))
        precondition(digest("甲 乙") != digest("甲乙"))
        precondition(digest("🌊") != digest("😴"))
        print("Question titles, ordered option labels and receipt text normalization passed")
    }
}

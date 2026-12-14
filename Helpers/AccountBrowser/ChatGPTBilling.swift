import WebKit

enum ChatGPTBilling {
    static let accountURL = URL(string: "https://chatgpt.com/settings/account")!

    // Stay in the account's isolated settings view. Never visit the payment portal.
    static let billingTab = #"""
    \#(ChatGPTProfileControl.settingsIdentity)
    const email = accountSettingsEmail();
    if (!email || email.length > 320) return null;
    const tabs = [...document.querySelectorAll('nav button,[role="navigation"] button,[role="tablist"] button')]
        .filter(b => /^(?:账单|帳單|帐单|Billing)$/i.test(b.innerText.trim()) && b.getClientRects().length &&
            !b.disabled && !b.closest('a,form,article,[contenteditable]'));
    if (tabs.length !== 1) return null;
    tabs[0].click();
    return email;
    """#

    static let periodScript = #"""
    if (location.origin !== 'https://chatgpt.com' ||
        !(location.pathname.replace(/\/$/, '') === '/settings/billing' ||
          (location.pathname === '/' && /^#settings\/billing\/?$/i.test(location.hash)))) return null;
    const omit = 'nav,aside,header,footer,article,button,a,form,input,table,[role="table"],[role="row"],[contenteditable],[data-message-id],[data-message-author-role]';
    const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
    let plan = null;
    for (let node = walker.nextNode(); node; node = walker.nextNode()) {
        const el = node.parentElement;
        const text = node.textContent.trim();
        if (!text || !el || el.closest(omit) || !el.getClientRects().length || getComputedStyle(el).visibility === 'hidden') continue;
        if (/^(?:ChatGPT\s+)?(?:Pro(?:\s+(?:100|200|10x|20x))?|Plus|Go)$/i.test(text)) plan = text;
        if (!plan || !/(?:renew|expir|until|ends? on|续订|續訂|续费|續費|到期|截至|直至|使用至|有效期|有效至|使用到|結束|结束)/i.test(text)) continue;
        for (let block = el, i = 0; block && i < 3; block = block.parentElement, i++) {
            const sentence = block.innerText.trim();
            if (sentence.length > 260 || block.querySelector('table,form,input,button,[role="row"]')) break;
            if (/20\d\d/.test(sentence)) return {plan, sentence};
        }
    }
    return null;
    """#

    @MainActor
    static func read(from web: WKWebView) async -> (String, BillingPeriod)? {
        var email: String?
        while !Task.isCancelled {
            guard let page = web.url, WebSignInEvidence.accepts(page), page.host == "chatgpt.com" else { return nil }
            if !web.isLoading {
                if let email {
                    if let value = try? await web.callAsyncJavaScript(periodScript, arguments: [:], in: nil,
                        contentWorld: .defaultClient) as? [String: String], web.url == page,
                       let title = value["plan"], let sentence = value["sentence"],
                       let period = parse(title: title, sentence: sentence) {
                        return (email, period)
                    }
                } else {
                    email = try? await web.callAsyncJavaScript(billingTab, arguments: [:], in: nil,
                                                              contentWorld: .defaultClient) as? String
                }
            }
            do { try await Task.sleep(for: .milliseconds(400)) } catch { return nil }
        }
        return nil
    }

    static func parse(title: String, sentence: String) -> BillingPeriod? {
        let plan: String
        switch title.lowercased().replacingOccurrences(of: "chatgpt ", with: "") {
        case "pro", "pro 200", "pro 20x": plan = "pro"
        case "pro 100", "pro 10x": plan = "prolite"
        case "plus": plan = "plus"
        case "go": plan = "go"
        default: return nil
        }
        let text = sentence.lowercased().replacingOccurrences(of: "\u{00a0}", with: " ")
        let kind: SubscriptionDateRecord.Kind
        if text.contains(/直至|截至|有效至|使用至|使用到|到期|有效期|\b(?:until|expires?|ends? on|access through)\b/) {
            kind = .expiration
        } else if text.contains(/续订|續訂|续费|續費|\b(?:auto[- ]?)?renew(?:s|al)?\b/),
                  !text.contains(/取消|不再|不会|不會|cancel|won't|will not|not renew/) {
            kind = .renewal
        } else { return nil }
        let dates = text.matches(of: /20\d{2}\s*[-\/年]\s*\d{1,2}\s*[-\/月]\s*\d{1,2}日?|[a-z]{3,9}\.?\s+\d{1,2},?\s+20\d{2}|\d{1,2}\s+[a-z]{3,9}\.?\s+20\d{2}/)
        guard dates.count == 1 else { return nil }
        let raw = String(dates[0].output)
        let parts = raw.split(whereSeparator: { !$0.isLetter && !$0.isNumber || "年月日".contains($0) })
        guard parts.count == 3 else { return nil }
        let year: Int?, month: Int?, day: Int?
        if parts[0].count == 4, Int(parts[0]) != nil {
            year = Int(parts[0]); month = Int(parts[1]); day = Int(parts[2])
        } else {
            let names = ["january","february","march","april","may","june","july","august","september","october","november","december"]
            let monthIndex = Int(parts[0]) == nil ? 0 : 1
            year = Int(parts[2])
            month = names.firstIndex { $0 == parts[monthIndex] || $0.prefix(3) == parts[monthIndex] }.map { $0 + 1 }
            day = Int(parts[1 - monthIndex])
        }
        guard let year, let month, let day else { return nil }
        let calendar = Calendar(identifier: .gregorian)
        let components = DateComponents(year: year, month: month, day: day, hour: 12)
        guard components.isValidDate(in: calendar), let date = calendar.date(from: components) else { return nil }
        return BillingPeriod(plan: plan, day: SubscriptionDateRecord(date: date, kind: kind, source: .billing))
    }
}

import WebKit

@MainActor
enum WebOTPField {
    struct Target: Equatable {
        fileprivate let view: ObjectIdentifier
        fileprivate let url: URL
        fileprivate let email: String
        fileprivate let fieldID: String
    }

    static func allows(_ url: URL?) -> Bool {
        if AccountQRCode.allows(url) { return true }
        guard let url, let u = URLComponents(url: url, resolvingAgainstBaseURL: false),
              u.scheme?.lowercased() == "https", u.user == nil, u.password == nil, u.port == nil || u.port == 443,
              let host = u.host?.lowercased(), ["auth.openai.com", "auth0.openai.com", "auth.chatgpt.com"].contains(host)
        else { return false }
        let path = u.percentEncodedPath.lowercased()
        guard !path.contains("%"), !path.contains("..") else { return false }
        let segments = path.split(separator: "/").map(String.init)
        let routes = ["mfa", "mfa-challenge", "mfa-verification", "mfa-setup", "mfa-otp-challenge", "mfa-otp-enrollment",
                      "log-in", "login", "authorize"]
        let first = segments.first == "u" ? segments.dropFirst().first : segments.first
        return first.map(routes.contains) == true
    }

    static func detect(in web: WKWebView, email: String) async -> Target? {
        let email = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard email.contains("@"), let url = web.url, allows(url), !web.isLoading else { return nil }
        let result = try? await web.callAsyncJavaScript(fieldScript,
            arguments: ["page": url.absoluteString, "settings": AccountQRCode.allows(url), "email": email,
                        "expected": "", "code": ""], in: nil, contentWorld: .defaultClient)
        guard web.url == url, !web.isLoading, let fieldID = result as? String, !fieldID.isEmpty else { return nil }
        return Target(view: ObjectIdentifier(web), url: url, email: email, fieldID: fieldID)
    }

    static func fill(_ code: String, into target: Target, in web: WKWebView, email: String) async -> Bool {
        guard ObjectIdentifier(web) == target.view, !web.isLoading, web.url == target.url,
              target.email == email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              [6, 8].contains(code.utf8.count), code.utf8.allSatisfy({ (48...57).contains($0) }) else { return false }
        let result = try? await web.callAsyncJavaScript(fieldScript,
            arguments: ["page": target.url.absoluteString, "settings": AccountQRCode.allows(target.url),
                        "email": target.email, "expected": target.fieldID, "code": code],
            in: nil, contentWorld: .defaultClient)
        return result as? Bool == true
    }

    // The isolated world retains only element references. A navigation, replaced form or changed
    // account invalidates the token that the native button captured before asking for a code.
    private static let fieldScript = #"""
        if (self !== top || location.href !== new URL(page).href || location.protocol !== 'https:') return false;
        const visible = el => {
            if (!el?.isConnected || el.closest('[hidden],[inert],[aria-hidden="true"]')) return false;
            if (el.checkVisibility && !el.checkVisibility({checkOpacity:true, checkVisibilityCSS:true})) return false;
            if (!el.getClientRects().length || getComputedStyle(el).visibility !== 'visible') return false;
            for (let node = el; node; node = node.parentElement)
                if (getComputedStyle(node).opacity === '0') return false;
            const r = el.getBoundingClientRect();
            const cx = Math.min(r.right, innerWidth) / 2 + Math.max(r.left, 0) / 2;
            const cy = Math.min(r.bottom, innerHeight) / 2 + Math.max(r.top, 0) / 2;
            return r.width > 0 && r.height > 0 && r.right > 0 && r.bottom > 0 &&
                   r.left < innerWidth && r.top < innerHeight && document.elementFromPoint(cx, cy) === el;
        };
        const conversation = 'article,[data-message-id],[data-message-author-role],[data-testid^="conversation-turn"]';
        const settingsSurface = 'dialog[open],[role="dialog"],[aria-modal="true"],[role="tabpanel"][id$="-content-Security" i],[role="tabpanel"][aria-labelledby$="-trigger-Security" i]';
        const contexts = new Map();
        const controlSelector = 'h1,h2,h3,[role="heading"],legend,label,p,[role="note"],[data-testid="auth-user-email"]';
        const contextText = el => [...el.querySelectorAll(controlSelector)].filter(node =>
            node.getClientRects().length && getComputedStyle(node).visibility === 'visible' &&
            !node.closest(conversation + ',[hidden],[inert],[aria-hidden="true"],a,button'))
            .map(node => node.innerText || '').join('\n');
        const authenticator = /authenticator|authentication app|two.factor app|TOTP|身份验证器|身份驗證器|验证器|驗證器|动态口令|动态令牌|認証アプリ/i;
        const otherMethod = /check your (?:email|inbox|phone|text messages)|(?:code|message) (?:was )?sent (?:to|via) (?:your )?(?:email|phone|mobile|inbox|SMS)|(?:we(?:'ve| have)? (?:emailed|texted))|(?:email|sms|text message|backup|recovery) (?:verification )?code|recovery key|检查.{0,4}(?:邮箱|收件箱|手机)|(?:短信|邮箱|邮件|备用|恢复|簡訊|電郵)(?:验证|驗證)?[码碼]|(?:验证码|驗證碼).{0,12}(?:已发送|已傳送).{0,15}(?:邮箱|手机|電郵|手機)/i;
        const otpHint = /one.time.code|otp|totp|verification.?code|authenticator|passcode|验证码|驗證碼/i;
        for (const field of document.querySelectorAll('input')) {
            if (field.disabled || field.readOnly || !visible(field) || field.closest(conversation)) continue;
            const details = [field.name, field.id, field.autocomplete, field.getAttribute('aria-label'), field.placeholder,
                ...[...(field.labels || [])].map(l => l.innerText)].join(' ');
            const digit = field.maxLength === 1;
            if (!['text','tel','number','password'].includes(field.type) ||
                (field.type === 'password' && field.autocomplete !== 'one-time-code') ||
                !(otpHint.test(details) || /^(code|pin)$/i.test(field.name) || field.inputMode === 'numeric' || digit)) continue;
            const surface = settings ? field.closest(settingsSurface) : field.closest('main,[role="main"],dialog,[role="dialog"]') || document.body;
            if (!surface || surface.closest(conversation)) continue;
            const group = field.closest('form') || surface;
            if (field.form && new URL(field.form.action || page, page).origin !== location.origin) continue;
            if (!contexts.has(group)) contexts.set(group, {surface, fields:[]});
            contexts.get(group).fields.push(field);
        }
        const matches = [];
        for (const [group, {surface,fields}] of contexts) {
            const local = contextText(group);
            const surrounding = contextText(surface);
            const message = authenticator.test(local) || otherMethod.test(local) ? local : surrounding;
            if (!authenticator.test(message) || otherMethod.test(message)) continue;
            const accountLabels = [...surface.querySelectorAll('input[type="email"],input[type="text"][autocomplete="username"]')]
                .filter(visible).map(node => node.value);
            const addresses = [(surface.innerText || ''), ...accountLabels].join(' ').match(/[\w.+%*•…-]+@[\w.-]+\.[a-z]{2,}/ig) || [];
            const matchesAccount = address => {
                const [name, domain] = address.toLowerCase().split('@');
                const [selected, host] = email.split('@');
                if (domain !== host) return false;
                if (!/[*•…]/.test(name)) return name === selected;
                const parts = name.split(/[*•…]+/);
                return selected.startsWith(parts[0]) && selected.endsWith(parts[parts.length - 1]);
            };
            if (!addresses.every(matchesAccount)) continue;
            if (fields.some(f => f.value !== '')) continue;
            if (fields.length === 1 ? fields[0].maxLength === 1 :
                !([6,8].includes(fields.length) && fields.every(f => f.maxLength === 1))) continue;
            matches.push({group, surface, fields});
        }
        if (matches.length !== 1) { delete globalThis.__switchlyTOTPTarget; return false; }
        const {group, surface, fields} = matches[0];
        let state = globalThis.__switchlyTOTPTarget;
        const same = state && state.email === email && state.page === page && state.group === group &&
                     state.surface === surface && state.fields.length === fields.length &&
                     fields.every((f,i) => f === state.fields[i]);
        if (!expected) {
            if (!same) {
                state = {id:crypto.randomUUID(), email, page, group, surface, fields};
                globalThis.__switchlyTOTPTarget = state;
            }
            return state.id;
        }
        if (!same || state.id !== expected || !/^(?:[0-9]{6}|[0-9]{8})$/.test(code)) return false;
        if (fields.length > 1 && fields.length !== code.length) return false;
        if (fields.length === 1 && fields[0].maxLength > 0 && fields[0].maxLength < code.length) return false;
        delete globalThis.__switchlyTOTPTarget;
        const setValue = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set;
        for (let i = 0; i < fields.length; i++) {
            const f = fields[i];
            if (location.href !== state.page || !visible(f) || f.disabled || f.readOnly || f.value !== '') return false;
            setValue.call(f, fields.length === 1 ? code : code[i]);
            f.dispatchEvent(new Event('input', {bubbles:true}));
            f.dispatchEvent(new Event('change', {bubbles:true}));
        }
        return true;
        """#
}

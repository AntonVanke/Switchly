import Foundation

enum ChatGPTProfileControl {
    static let settingsIdentity = #"""
    function accountSettingsEmail() {
        const route = location.pathname.replace(/\/$/, '').toLowerCase();
        if (location.origin !== 'https://chatgpt.com' ||
            (route !== '/settings/account' && !(route === '' && /^#settings\/account\/?$/i.test(location.hash)))) return null;
        const visible = el => el.getClientRects().length && getComputedStyle(el).visibility !== 'hidden';
        const email = /[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}/ig;
        const addresses = new Set();
        const collect = value => {
            for (const address of ((value || '').match(email) || [])) addresses.add(address.toLowerCase());
        };
        const scope = document.querySelector('[role="dialog"],dialog[open]') || document.querySelector('main,[role="main"]') || document.body;
        if (!scope) return null;
        const unrelated = 'nav,aside,header,footer,[role="navigation"],[role="menu"],[contenteditable="true"],article,[data-message-id],[data-message-author-role]';
        const allowed = el => visible(el) && !el.closest(unrelated);
        for (const el of scope.querySelectorAll('[aria-label],input[type="email"]')) {
            if (!allowed(el)) continue;
            const label = el.getAttribute('aria-label') || '';
            if (/^(?:(?:change|edit|update) (?:your )?e-?mail(?: address)?|(?:更改|修改|变更|變更)(?:你的|您的)?(?:电子邮箱|电子邮件|电邮|邮箱|電子郵件|電子郵箱|電子信箱))\s*[:：]/i.test(label)) collect(label);
            if (el.matches('input[type="email"]') && (el.readOnly || el.disabled)) collect(el.value);
        }
        const label = /^(?:e-?mail(?: address)?|电子邮箱(?:地址)?|电子邮件(?:地址)?|邮箱(?:地址)?|電子郵件(?:地址)?|電子信箱|電子郵箱)$/i;
        const labels = document.createTreeWalker(scope, NodeFilter.SHOW_TEXT);
        for (let text = labels.nextNode(); text; text = labels.nextNode()) {
            if (!label.test(text.textContent.trim()) || !allowed(text.parentElement)) continue;
            let group = text.parentElement;
            for (let i = 0; i < 4 && group && group !== scope; i++, group = group.parentElement) {
                if (group.querySelector('nav,aside,[role="navigation"],article,[contenteditable="true"]')) break;
                const value = group.innerText || '';
                if (value.length > 520) break;
                if (value.includes('@')) { collect(value); break; }
            }
        }
        return addresses.size === 1 ? addresses.values().next().value : null;
    }
    """#

    static let lookup = #"""
    function accountControl() {
        const outsideAccount = 'article,[data-message-id],[data-message-author-role],[data-testid^="conversation-turn"],[contenteditable="true"]';
        const chrome = 'nav,aside,header,footer,[role="navigation"],[role="banner"],#stage-slideover-sidebar';
        const visible = element => element && element.getClientRects().length && getComputedStyle(element).visibility !== 'hidden';
        function accountRow(button) {
            const parent = button.parentElement;
            if (parent && button.children.length === 0 && !button.textContent.trim() &&
                parent.childElementCount <= 4 && !parent.matches(chrome) &&
                parent.querySelectorAll('button,[role="button"]').length === 1) return parent;
            return button;
        }
        const exact = '[data-testid="accounts-profile-button"],[data-testid="profile-button"],[data-testid="sidebar-item-profile"],[data-testid="sidebar-profile-button"],[data-testid="profile-menu-button"]';
        for (const button of document.querySelectorAll(exact)) {
            if (visible(button) && !button.closest(outsideAccount) && (button.closest(chrome) || !button.closest('main'))) {
                return {button, row: accountRow(button)};
            }
        }
        for (const button of document.querySelectorAll('button[aria-haspopup="menu"],[role="button"][aria-haspopup="menu"]')) {
            if (!visible(button) || button.closest(outsideAccount) || !button.closest(chrome)) continue;
            const label = button.getAttribute('aria-label') || '';
            if (!/(?:profile|account) menu|(?:user|account) profile|^(?:my )?profile$|个人资料|個人資料|个人档案|個人檔案|(?:帐户|账户|账号|帳戶|帳號)(?:选项|選項|菜单|選單)|プロフィール|프로필/i.test(label)) continue;
            const row = accountRow(button);
            if (row.querySelector('img,[data-testid*="avatar"],[class*="avatar"],[class*="rounded-full"]') ||
                /^(?:Pro|Plus|Free|Go|Business|Enterprise|Team|免费|免費)$/im.test((row.innerText || '').trim())) {
                return {button, row};
            }
        }
        return null;
    }
    """#

    static let presentationScript = #"""
    (() => {
        if (location.origin !== 'https://chatgpt.com' || /^\/(?:auth|api)(?:\/|$)/i.test(location.pathname)) return null;
        \#(lookup)
        const control = accountControl();
        if (!control) return null;
        const {button, row} = control;
        const info = {};
        const visible = node => node && node.getClientRects().length && getComputedStyle(node).visibility !== 'hidden';
        const images = [...row.querySelectorAll('img')].filter(visible);
        if (images.length === 1 && /^https:\/\//.test(images[0].currentSrc)) info.avatar = images[0].currentSrc;
        const badges = row.querySelectorAll('[class*="rounded-full"],[class*="avatar" i],[data-testid*="avatar"],[style*="background"]');
        for (const badge of badges) {
            if (!visible(badge)) continue;
            const initials = (badge.innerText || badge.textContent || '').trim();
            if (!/^[\p{L}\p{N}][\p{L}\p{N}\p{M}]{0,3}$/u.test(initials) || /^(?:pro|go)$/i.test(initials)) continue;
            const bounds = badge.getBoundingClientRect();
            if (bounds.width < 12 || bounds.height < 12 || bounds.width > 100 ||
                bounds.width / bounds.height < 0.7 || bounds.width / bounds.height > 1.5) continue;
            const canvas = document.createElement('canvas');
            canvas.width = canvas.height = 1;
            const ctx = canvas.getContext('2d');
            ctx.fillStyle = getComputedStyle(badge).backgroundColor;
            ctx.fillRect(0, 0, 1, 1);
            const rgba = ctx.getImageData(0, 0, 1, 1).data;
            if (rgba[3] < 200) continue;
            info.initials = initials;
            info.color = '#' + Array.from(rgba.slice(0, 3), byte => byte.toString(16).padStart(2, '0')).join('');
            break;
        }
        let identity = '';
        const labels = document.createTreeWalker(row, NodeFilter.SHOW_TEXT);
        for (let text = labels.nextNode(); text; text = labels.nextNode()) {
            if (visible(text.parentElement)) identity += ' ' + text.textContent;
        }
        if (button.getAttribute('aria-expanded') === 'true') {
            const target = button.getAttribute('aria-controls');
            const menu = target && document.getElementById(target);
            if (visible(menu) && menu.getAttribute('role') === 'menu') {
                const walker = document.createTreeWalker(menu, NodeFilter.SHOW_TEXT);
                for (let text = walker.nextNode(); text; text = walker.nextNode()) {
                    const el = text.parentElement;
                    if (visible(el) && !el.closest('[role^="menuitem"],button,a,input')) identity += ' ' + text.textContent;
                }
            }
        }
        const emails = [...new Set((identity.match(/[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}/ig) || []).map(value => value.toLowerCase()))];
        if (emails.length === 1) info.email = emails[0];
        if (emails.length > 1 || (!info.email && !info.avatar && !info.initials)) return null;
        return info;
    })()
    """#
}

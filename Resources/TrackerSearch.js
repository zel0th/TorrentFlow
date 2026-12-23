/* App-authored read-only DOM extraction, no extension code or network requests. */
(function () {
    "use strict";
    const text = (e) => e ? (e.textContent || "").replace(/\s+/gu, " ").trim() : "";
    const find = (e, selectors) => { for (const selector of selectors) { const result = e.querySelector(selector); if (result) return result; } return null; };
    const number = (v) => {
        if (v == null) return null;
        const clean = String(v).trim().replace(/[\s\u00a0\u202f]/gu, "");
        if (!/^\d+$/u.test(clean)) return null;
        const n = Number(clean);
        return Number.isSafeInteger(n) && n >= 0 ? n : null;
    };
    const url = (link) => {
        try {
            const u = new URL(link.getAttribute("href"), document.baseURI);
            if (u.protocol !== "https:" || u.hostname !== "rutracker.org" || (u.port && u.port !== "443") || u.username || u.password) return null;
            return u;
        } catch { return null; }
    };
    const topic = (link, pathname) => {
        if (!link || !link.hasAttribute("href")) return null;
        const u = url(link);
        if (!u || u.pathname !== pathname || u.hash) return null;
        const ids = u.searchParams.getAll("t");
        return ids.length === 1 && /^[1-9]\d{0,11}$/u.test(ids[0]) ? {url: u.href, id: ids[0]} : null;
    };
    const size = (element) => {
        if (!element) return null;
        const hidden = element.querySelector("u");
        const explicit = number(element.getAttribute("data-bytes") || element.getAttribute("data-size") || text(hidden));
        if (explicit != null) return explicit;
        const m = text(element).match(/(\d+(?:[.,]\d+)?)\s*(B|KiB|MiB|GiB|TiB|KB|MB|GB|TB|КБ|МБ|ГБ|ТБ|Б)(?:$|[^\p{L}])/iu);
        if (!m) return null;
        const units = {"b":0,"б":0,"kb":1,"kib":1,"кб":1,"mb":2,"mib":2,"мб":2,"gb":3,"gib":3,"гб":3,"tb":4,"tib":4,"тб":4};
        const bytes = Math.round(Number(m[1].replace(",", ".")) * Math.pow(1024, units[m[2].toLowerCase()]));
        return Number.isSafeInteger(bytes) && bytes >= 0 ? bytes : null;
    };
    const timestamp = (element) => {
        if (!element) return null;
        const hidden = element.querySelector("u");
        const explicit = number(element.getAttribute("data-ts") || element.getAttribute("data-time") || text(hidden));
        if (explicit != null) {
            const seconds = explicit > 100_000_000_000 ? explicit / 1000 : explicit;
            return seconds >= 0 && seconds <= 8_000_000_000 ? seconds : null;
        }
        const time = element.matches("time[datetime]") ? element : element.querySelector("time[datetime]");
        if (time) {
            const epoch = Date.parse(time.getAttribute("datetime")) / 1000;
            return Number.isFinite(epoch) ? epoch : null;
        }
        // Do not infer the time zone from an arbitrary localized visible date.
        return null;
    };
    const root = document.querySelector("#tor-tbl") || document.querySelector("table.tracker-tbl");
    const rows = [];
    if (root) for (const row of root.querySelectorAll("tr")) {
        const a = find(row, ["a.t-title", ".t-title a", "a[href*='viewtopic.php?t=']"]);
        const t = topic(a, "/forum/viewtopic.php");
        const title = text(a).slice(0, 400);
        if (!t || !title) continue;
        const d = topic(find(row, ["a[href*='dl.php?t=']"]), "/forum/dl.php");
        const sizeEl = find(row, ["td[data-bytes]", "td[data-size]", "td.tor-size", ".tor-size", "td:has(a[href*='dl.php?t='])"]);
        const seedsEl = find(row, ["td[data-seeds]", "td.seedmed", ".seedmed", ".seed", ".tor-seeds"]);
        const leechesEl = find(row, ["td[data-leechers]", "td[data-leeches]", "td.leechmed", ".leechmed", ".leech", ".tor-leechers"]);
        const dateEl = find(row, ["td[data-ts]", "td[data-time]", ".tor-date", "td.row4", "time[datetime]"]);
        rows.push({title, topicURL:t.url, downloadURL:d && d.id === t.id ? d.url : null,
            sizeBytes:size(sizeEl), seeds:number(seedsEl && (seedsEl.getAttribute("data-seeds") || text(seedsEl))),
            leeches:number(leechesEl && (leechesEl.getAttribute("data-leechers") || leechesEl.getAttribute("data-leeches") || text(leechesEl))),
            dateEpoch:timestamp(dateEl)});
        if (rows.length >= 250) break;
    }
    let previous = null, next = null;
    const here = new URL(document.baseURI);
    const start = number(here.searchParams.get("start")) || 0;
    let low = -1, high = Infinity;
    for (const a of document.querySelectorAll("a[href*='tracker.php']")) {
        const u = url(a);
        if (!u || u.pathname !== "/forum/tracker.php" || u.hash) continue;
        const offsets = u.searchParams.getAll("start");
        const offset = offsets.length === 1 ? number(offsets[0]) : null;
        if (offset == null || offset > 100_000) continue;
        if (offset < start && offset > low) { low = offset; previous = u.href; }
        if (offset > start && offset < high) { high = offset; next = u.href; }
    }
    const login = document.querySelector("form[action*='login.php'] input[type='password']") ||
        document.querySelector("input[name='login_password']");
    const challenge = document.querySelector("input[name*='captcha'], img[src*='captcha'], #captcha, .captcha, iframe[src*='captcha']");
    const bodyText = text(document.body).slice(0, 100000);
    const explicitEmpty = /ничего не найдено|по вашему запросу ничего не найдено|no results found/iu.test(bodyText);
    return JSON.stringify({rows, previous, next, loginRequired: Boolean(login) && rows.length === 0,
        recognised: Boolean(root), explicitEmpty, challenge: Boolean(challenge)});
})();

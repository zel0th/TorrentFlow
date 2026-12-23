/* Standards-based hints only: do not read field values, save, submit or inject credentials. */
(function () {
    "use strict";
    const canonicalLogin = (value) => {
        try {
            const u = new URL(value, document.baseURI);
            return u.protocol === "https:" && u.hostname === "rutracker.org" &&
                (!u.port || u.port === "443") && !u.username && !u.password &&
                u.pathname === "/forum/login.php";
        } catch { return false; }
    };
    if (!canonicalLogin(document.URL)) return;
    for (const form of document.querySelectorAll("form")) {
        // Only the canonical RuTracker POST form in the main document.
        if (form.method.toLowerCase() !== "post" || !canonicalLogin(form.action)) continue;
        const user = form.querySelector('input[name="login_username"]');
        const pass = form.querySelector('input[name="login_password"][type="password"]');
        if (!user || !pass || user.form !== form || pass.form !== form ||
            !["text", "email"].includes(user.type) || user.disabled || pass.disabled ||
            user.readOnly || pass.readOnly) continue;
        user.setAttribute("autocomplete", "username");
        pass.setAttribute("autocomplete", "current-password");
    }
})();

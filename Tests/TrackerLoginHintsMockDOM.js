/* Exercise the exact bundled attribute-only script without credentials or network. */
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");
const code = fs.readFileSync(path.resolve(__dirname, "../Resources/TrackerLoginHints.js"), "utf8");
const canonical = "https://rutracker.org/forum/login.php";
let checks = 0;
function fixtureForm(action = canonical, method = "post", userType = "text") {
    const form = { action, method };
    const field = (type) => ({
        type, form, disabled: false, readOnly: false, attrs: {},
        get value() { throw Error("The hint script must not read credential values"); },
        set value(_) { throw Error("The hint script must not insert credentials"); },
        setAttribute(name, val) { this.attrs[name] = val; }
    });
    const username = field(userType), password = field("password");
    form.querySelector = s => s.includes("login_username") ? username : password;
    form.submit = () => { throw Error("The hint script must not submit login forms"); };
    return { form, username, password };
}
function run(page, forms, expected) {
    const document = { URL: page, baseURI: page, querySelectorAll: () => forms.map(f=>f.form) };
    vm.runInNewContext(code, { URL, document });
    forms.forEach((f,i)=>{
        assert.equal(f.username.attrs.autocomplete, expected[i] ? "username" : undefined);
        assert.equal(f.password.attrs.autocomplete, expected[i] ? "current-password" : undefined);
        checks += 2;
    });
}
run(canonical, [
    fixtureForm(), fixtureForm("/forum/login.php"), fixtureForm(canonical,"POST","email"),
    fixtureForm("http://rutracker.org/forum/login.php"),
    fixtureForm("https://rutracker.org.evil.invalid/forum/login.php"),
    fixtureForm("https://user@rutracker.org/forum/login.php"),
    fixtureForm("https://rutracker.org:444/forum/login.php"),
    fixtureForm("https://rutracker.org/forum/other.php"),
    fixtureForm(canonical,"get"), fixtureForm(canonical,"post","hidden")
], [true,true,true,false,false,false,false,false,false,false]);
run("https://rutracker.org/forum/tracker.php", [fixtureForm()], [false]);
run("https://evil.invalid/forum/login.php", [fixtureForm()], [false]);
const disabled = fixtureForm(); disabled.password.disabled = true;
const foreignOwned = fixtureForm(); foreignOwned.username.form = {};
run(canonical,[disabled,foreignOwned],[false,false]);
console.log("PASS " + checks + " AutoFill fixture assertions; no values read or inserted, no login submission");

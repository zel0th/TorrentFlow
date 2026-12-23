/* Independent lightweight fixture-tree traversal for the offline parser logic.
 * This is NOT a native DOM/CSS/WebKit conformance test; the Xcode suite covers that. */
const assert=require("node:assert/strict");
const fs=require("node:fs");
const path=require("node:path");
const vm=require("node:vm");
const cp=require("node:child_process");
const root=path.resolve(__dirname,"..");
const code=fs.readFileSync(path.join(root,"Resources/TrackerSearch.js"),"utf8");
class Element {
    constructor(node) {
        this.tag=node.tag; this.attrs=node.attrs;
        this.parts=node.children.map(x=>typeof x==="string"?x:new Element(x));
        this.children=this.parts.filter(x=>typeof x!=="string");
    }
    get textContent(){return this.parts.map(x=>typeof x==="string"?x:x.textContent).join("");}
    getAttribute(k){return this.attrs[k]??null;}
    hasAttribute(k){return Object.prototype.hasOwnProperty.call(this.attrs,k);}
    all(){return this.children.flatMap(x=>[x,...x.all()]);}
    matches(selector){
        const has=selector.match(/:has\((.*)\)$/);
        if(has){selector=selector.slice(0,has.index);if(!this.querySelector(has[1]))return false;}
        const attr=selector.match(/\[([^\]=*]+)(\*=\x27([^\x27]*)\x27)?\]$/);
        if(attr){
            selector=selector.slice(0,attr.index);
            if(!this.hasAttribute(attr[1]) || (attr[2] && !this.getAttribute(attr[1]).includes(attr[3])))return false;
        }
        const id=selector.match(/#([\w-]+)/);
        if(id && this.getAttribute("id")!==id[1])return false;
        const cls=selector.match(/\.([\w-]+)/);
        if(cls && !(this.getAttribute("class")||"").split(/\s+/).includes(cls[1]))return false;
        const tag=selector.match(/^[a-zA-Z]+/);
        return !tag || tag[0]===this.tag;
    }
    querySelectorAll(selector){
        const selectors=selector.split(",").map(x=>x.trim());
        let res=[];
        for(const s of selectors){
            // Only whitespace between simple selectors, not inside quoted attr/has.
            const words=s.split(/ (?![^\[]*\])(?![^\(]*\))/);
            let nodes=this.all().filter(x=>x.matches(words[0]));
            for(const word of words.slice(1))nodes=nodes.flatMap(x=>x.all().filter(y=>y.matches(word)));
            res.push(...nodes);
        }
        return [...new Set(res)];
    }
    querySelector(s){return this.querySelectorAll(s)[0]??null;}
}
function parse(name){
    const fixture=path.join(root,"Tests/TrackerFixtures",name+".html");
    const tree=JSON.parse(cp.execFileSync("python3",[path.join(root,"Tests/TrackerParserFixture.py"),fixture],{encoding:"utf8"}));
    const document=new Element(tree);
    document.baseURI="https://rutracker.org/forum/tracker.php?nm=linux&start=50";
    document.body=document;
    return JSON.parse(vm.runInNewContext(code,{document,URL}));
}
        const data = parse("results");
        assert.equal(data.recognised, true);
        assert.equal(data.rows.length, 3);
        assert.equal(data.rows[0].sizeBytes, 4294967296);
        assert.equal(data.rows[0].seeds, 25);
        assert.equal(data.rows[0].leeches, 3);
        assert.equal(data.rows[0].dateEpoch, 1797878400);
        assert.equal(data.rows[0].downloadURL, "https://rutracker.org/forum/dl.php?t=101");
        assert.equal(data.rows[1].sizeBytes, 1610612736);
        assert.equal(data.rows[1].seeds, 0);
        assert.equal(data.rows[1].leeches, 10);
        assert.equal(data.rows[1].downloadURL, null);
        assert.equal(data.rows[2].downloadURL, null);
        assert.equal(data.rows[2].sizeBytes, 8388608);
        assert.equal(data.rows[2].seeds, null);
        assert.equal(data.rows[2].leeches, null);
        assert.equal(data.rows[2].dateEpoch, null);
        assert.ok(data.previous.endsWith("start=0"));
        assert.ok(data.next.endsWith("start=100"));
        assert.equal((parse("login")).loginRequired,true);
        assert.equal((parse("challenge")).challenge,true);
        assert.equal((parse("empty")).explicitEmpty,true);
        console.log("PASS 21 synthetic HTML tree/parser assertions (mock DOM; native WebKit not run)");

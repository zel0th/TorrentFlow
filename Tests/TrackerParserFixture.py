"""Convert synthetic HTML into a DOM-tree fixture (no network or third-party modules)."""
import json
import sys
from html.parser import HTMLParser
class Fixture(HTMLParser):
    def __init__(self):
        super().__init__()
        self.root = {"tag":"document","attrs":{},"children":[]}
        self.stack = [self.root]
    def handle_starttag(self, tag, attrs):
        node = {"tag":tag,"attrs":dict(attrs),"children":[]}
        self.stack[-1]["children"].append(node)
        if tag not in {"meta","link","img","input","br","hr","area","base"}:
            self.stack.append(node)
    def handle_endtag(self, tag):
        for i in range(len(self.stack)-1,0,-1):
            if self.stack[i]["tag"] == tag:
                del self.stack[i:]
                return
    def handle_data(self, data):
        self.stack[-1]["children"].append(data)
parser=Fixture()
with open(sys.argv[1], encoding="utf-8") as file:
    parser.feed(file.read())
print(json.dumps(parser.root,ensure_ascii=False))

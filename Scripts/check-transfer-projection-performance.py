#!/usr/bin/env python3
"""Native A/B test of the actual transfer-list projection code (no engine).

Extracts production class declarations, observers, computed properties and
selection reconciliation unchanged into a disposable MainActor facade. Only
engine/persistence/polling closures are omitted. Uses real business models,
locale configuration and transfer-category helpers, not mock sort/filter code.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import statistics
import subprocess
import sys
import tempfile

ROOT=Path(__file__).resolve().parent.parent
BASE="8530f8bf237654ba802e8bb526ddfa3a49b10031"
SOURCE="Sources/TorrentFlow/"
PAIRS=5


def prior(name):
    return subprocess.check_output(["git","show",f"{BASE}:{SOURCE}{name}"],cwd=ROOT).decode()


def facade(source):
    # Fail closed if a future Store edit changes the single-line declarations;
    # the benchmark may not silently substitute its own filtering or invalidation.
    names=("transfers","filter","categoryFilter","sortByQueue","showQueuedOnly","categories","search")
    properties=[]
    for name in names:
        matches=re.findall(r"^    @Published(?: private\(set\))? var "+name+r"\b[^\n]*$",source,re.M)
        if len(matches)!=1: raise RuntimeError(f"Production property not found: {name}")
        properties.append(matches[0])
    memo=re.findall(r"^    private let \w+Memo = SnapshotMemo[^\n]*$",source,re.M)
    projection_start=source.index("    func refreshLocalization()")
    projection_end=source.index("    var effectiveQuiet:",projection_start)
    reconcile_start=source.index("    private func reconcileSelection()")
    reconcile_end=source.index("    private func updateSleepPrevention()",reconcile_start)
    language_hook=re.findall(r"^\s*if oldValue.language != preferences.language \{[^\n]*\}$",source,re.M)
    if len(language_hook)!=1: raise RuntimeError("Missing exact production localization invalidation")
    return ("import Foundation\nimport Combine\n@MainActor final class ProjectionStore: ObservableObject {\n"
            +"\n".join(properties+memo)+"\n"
            +"    @Published var selectedID: String?\n"
            +"    @Published var preferences = Preferences() { didSet { "+language_hook[0].strip()+" } }\n"
            +source[projection_start:projection_end]+source[reconcile_start:reconcile_end]
            +"    func replaceCategories(_ value: TransferCategories) { categories = value; reconcileSelection() }\n"
            +"    func reconcile() { reconcileSelection() }\n"
            +"    func setLanguage(_ value: String) { preferences.language = value }\n}\n")


def compile_probes(folder):
    common=[]
    for name in ("Models.swift","Workload.swift","Localization.swift"):
        path=ROOT/SOURCE/name
        if path.read_text()!=prior(name): raise RuntimeError(f"Unrelated model delta: {name}")
        common.append(str(path))
    result={}
    fingerprints={}
    for label in ("before","after"):
        store=prior("Store.swift") if label=="before" else (ROOT/SOURCE/"Store.swift").read_text()
        selection=prior("TransferSelection.swift") if label=="before" else (ROOT/SOURCE/"TransferSelection.swift").read_text()
        target=folder/label; target.mkdir()
        projected=target/"ProjectionStore.swift"; projected.write_text(facade(store))
        selection_path=target/"TransferSelection.swift"; selection_path.write_text(selection)
        fingerprints[label]={"store_sha256":hashlib.sha256(store.encode()).hexdigest(),
                             "exact_extracted_facade_sha256":hashlib.sha256(projected.read_bytes()).hexdigest(),
                             "selection_sha256":hashlib.sha256(selection.encode()).hexdigest()}
        binary=target/"benchmark"
        subprocess.run(["xcrun","swiftc","-swift-version","6","-parse-as-library","-O","-module-cache-path",str(folder/"modules"),
                        *common,str(projected),str(selection_path),str(ROOT/"Performance/TransferProjectionBenchmark.swift"),
                        "-o",str(binary)],check=True,timeout=180)
        result[label]=binary
    return result,fingerprints


def time_stat(stderr,label):
    m=re.search(r"^\s*(\d+)\s+"+re.escape(label)+r"\s*$",stderr,re.M)
    return int(m.group(1)) if m else None


def run(folder,binary,count,locale,tag):
    result=folder/(tag+".json")
    # Per-process language arguments, not global defaults. Report actual
    # Foundation Locale.current (a requested locale is not proof of application).
    completed=subprocess.run(["/usr/bin/time","-l",str(binary),str(count),str(result),
                              "-AppleLocale",locale,"-AppleLanguages","("+locale.split("_")[0]+")"],
                             capture_output=True,text=True,check=True,timeout=150,env={**os.environ,"LC_ALL":"C"})
    metrics=json.loads(completed.stdout)
    data=result.read_bytes(); result.unlink()
    metrics.update({"projection_sha256":hashlib.sha256(data).hexdigest(),
                    "max_rss_bytes_time_l":time_stat(completed.stderr,"maximum resident set size"),
                    "peak_footprint_bytes_time_l":time_stat(completed.stderr,"peak memory footprint")})
    return metrics,data


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--report",type=Path,required=True)
    args=parser.parse_args()
    if sys.platform!="darwin": parser.error("Requires native macOS")
    if args.report.exists(): parser.error("Refusing to overwrite benchmark evidence")
    output={"baseline":BASE,"candidate":subprocess.check_output(["git","rev-parse","HEAD"],cwd=ROOT,text=True).strip(),
            "swift":subprocess.check_output(["xcrun","swift","--version"],text=True).strip(),
            "sw_vers":subprocess.check_output(["sw_vers"],text=True).strip(),
            "arch":subprocess.check_output(["uname","-m"],text=True).strip(),"pairs":PAIRS,"scenarios":[]}
    with tempfile.TemporaryDirectory(prefix="torrentflow-projections-") as tmp:
        folder=Path(tmp)
        binaries, fingerprints=compile_probes(folder); output["source_fingerprints"]=fingerprints
        for count,locale in [(300,"en_US"),(1000,"en_US"),(1000,"ru_RU")]:
            scenario={"count":count,"requested_system_locale":locale,"trials":[]}
            a,reference=run(folder,binaries["before"],count,locale,"warmup-before")
            b,data=run(folder,binaries["after"],count,locale,"warmup-after")
            if reference!=data or a["checksum"]!=b["checksum"]: raise RuntimeError("Warmup projection mismatch")
            for i in range(PAIRS):
                order=("before","after") if i%2==0 else ("after","before")
                pair={"order":list(order)}
                for label in order:
                    metrics,result=run(folder,binaries[label],count,locale,f"{i}-{label}")
                    if result!=reference: raise RuntimeError(f"Exact row/rank/selection/locale mismatch: {count} {locale} {label}")
                    pair[label]=metrics
                for key in ("projection_sha256","reads","checksum","checkpoints","effective_system_locale"):
                    if pair["before"][key]!=pair["after"][key]: raise RuntimeError(f"Metric parity failed: {key}")
                scenario["trials"].append(pair)
            for key in ("wall_s","cpu_s","max_rss_bytes_time_l","peak_footprint_bytes_time_l"):
                scenario[key]={}
                for label in ("before","after"):
                    values=[trial[label][key] for trial in scenario["trials"]]
                    scenario[key][label]=({"median":statistics.median(values),"min":min(values),"max":max(values)}
                                           if all(value is not None for value in values) else None)
            output["scenarios"].append(scenario)
    args.report.parent.mkdir(parents=True,exist_ok=True)
    args.report.write_text(json.dumps(output,ensure_ascii=False,indent=2)+"\n",encoding="utf-8")
    print("PASS exact ordered rows, ranks, selection and locale parity for every synthetic snapshot")
    for scenario in output["scenarios"]:
        print(json.dumps({key:value for key,value in scenario.items() if key!="trials"},ensure_ascii=False))


if __name__=="__main__":
    main()

#!/bin/bash
# 使用统计 v2 自检脚本：只做编译/语法检查与离线单元测试，不联网、不构建 App、不改数据。
# 用法：在「流量看板」项目根目录执行  bash 构建资源/tests/run_usage_tests.sh
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
RES="$ROOT/构建资源"
TMP="$(mktemp -d /tmp/usage-v2-check.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT
fail=0
step() { printf '\n== %s ==\n' "$1"; }

step "1/5 UsageCore.swift + tests/usage_v2_test.swift 离线单元测试"
if swiftc -swift-version 5 -O -o "$TMP/usage_v2_test" "$RES/UsageCore.swift" "$RES/tests/usage_v2_test.swift"; then
    "$TMP/usage_v2_test" || fail=1
else
    echo "FAIL: swiftc unit tests compile error"; fail=1
fi

step "2/5 main.swift 语法检查 (swiftc -parse)"
if swiftc -parse "$RES/main.swift"; then echo "OK: main.swift syntax"; else echo "FAIL: main.swift syntax"; fail=1; fi

step "3/5 monitor.py 语法检查 (py_compile, 不生成 .pyc)"
if python3 -c "import py_compile,sys; py_compile.compile(sys.argv[1], cfile=sys.argv[2], doraise=True)" "$RES/monitor.py" "$TMP/monitor.pyc"; then
    echo "OK: monitor.py syntax"
else
    echo "FAIL: monitor.py syntax"; fail=1
fi

step "4/5 template.html 内联脚本语法检查 (node --check)"
python3 - "$RES/template.html" "$TMP/template.js" <<'PY'
import re, sys
html = open(sys.argv[1], encoding="utf-8").read()
scripts = re.findall(r"<script(?![^>]*\bsrc=)[^>]*>(.*?)</script>", html, re.S | re.I)
js = "\n".join(scripts).replace("__I18N_JSON__", "{}")
open(sys.argv[2], "w", encoding="utf-8").write(js)
print("inline scripts:", len(scripts), "bytes:", len(js))
PY
# 可用 NODE_BIN=/path/to/node 指定解释器；没有 node 时跳过（不算失败）
NODE="${NODE_BIN:-}"
[ -n "$NODE" ] || NODE="$(command -v node 2>/dev/null || true)"
if [ -n "$NODE" ]; then
    if "$NODE" --check "$TMP/template.js"; then echo "OK: template.html inline JS syntax ($("$NODE" --version 2>/dev/null))"; else echo "FAIL: template.html inline JS syntax"; fail=1; fi
else
    echo "SKIP: node 未安装（可用 NODE_BIN=... 指定），未检查模板 JS"
fi

step "5/5 i18n JSON 合法性 + 双语文案键一致性"
python3 - "$RES/i18n/zh-CN.json" "$RES/i18n/en-US.json" <<'PY'
import json, sys
zh = json.load(open(sys.argv[1], encoding="utf-8"))
en = json.load(open(sys.argv[2], encoding="utf-8"))
kz, ke = set(zh["strings"]), set(en["strings"])
ok = True
if kz != ke:
    ok = False
    print("FAIL: strings key mismatch; zh-only:", sorted(kz - ke)[:10], "en-only:", sorted(ke - kz)[:10])
for k in ("set.privacy.on", "set.privacy.off", "set.privacy.fail", "set.privacy.title", "lang.usageDesc"):
    if k not in kz:
        ok = False; print("FAIL: missing key", k)
print("strings keys:", len(kz), "OK" if ok else "FAIL")
sys.exit(0 if ok else 1)
PY
[ $? -eq 0 ] || fail=1

echo
if [ "$fail" -eq 0 ]; then echo "ALL CHECKS PASSED"; else echo "SOME CHECKS FAILED"; fi
exit $fail

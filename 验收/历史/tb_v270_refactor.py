#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""v2.7.0 口径重构：撤掉不可信的「走 VPN / 代理」维度，主口径改为「哪个软件用了多少」。

底层 app_daily.via / meta.proxy_ports 继续采集，不做任何删除。
"""
import os

SUP = os.path.expanduser("~/Library/Application Support/流量看板/构建资源")
M = os.path.join(SUP, "monitor.py")
T = os.path.join(SUP, "template.html")


def read(p):
    return open(p, encoding="utf-8").read()


def write(p, s):
    open(p, "w", encoding="utf-8").write(s)


def rep(p, old, new, tag, count=1):
    s = read(p)
    n = s.count(old)
    assert n == count, "%s: 期望 %d 处，实际 %d 处" % (tag, count, n)
    write(p, s.replace(old, new))
    print("  [OK] " + tag)


def cut(p, a, b, new, tag):
    s = read(p)
    i = s.index(a)
    j = s.index(b, i)
    write(p, s[:i] + new + s[j:])
    print("  [OK] " + tag)


print("=== monitor.py · 数据组装层 ===")

rep(M,
'''        key_app = SYS_PREFIX + "后台服务" if app.startswith(SYS_PREFIX) else app
        e = apps_raw[day][key_app]''',
'''        # v2.7：先按真实名字聚合系统进程，不再揉成一个笼统的「后台服务」。
        # 真正的大户（例如 nsurlsessiond 系统下载）必须能在排行榜里被看见。
        key_app = app
        e = apps_raw[day][key_app]''',
    "系统进程不再笼统合并")

rep(M,
'''        lst = []
        for app, e in apps_raw[day].items():
            via = max(e["via"].items(), key=lambda x: x[1])[0] if e["via"] else "direct"
            lst.append({"name": app, "down": e["down"], "up": e["up"],
                        "total": e["down"] + e["up"], "via": via})
        lst.sort(key=lambda x: -x["total"])
        # 代理软件自身是转发通道，它的字节已包含在「走代理」的应用里，不重复计入。
        # 剩下的差额是两条统计口径没对上的部分，列成「未识别流量」；它是估算值，不是具体程序。
        identified = sum(a["total"] for a in lst if a["via"] != "core")
        unattributed = max(0, total - identified)''',
'''        # v2.7：以「哪个软件用了多少」为唯一主口径。
        # 系统大项按真实名字单独列；只有零碎小项才合并成「其他系统服务」。
        # 转发通道(core) 和两条口径的差额都不是软件，单独返回，由看板放榜尾灰色小字，
        # 不参与排名、不画进度条、不与软件字节相加。
        lst, cores = [], []
        sys_floor = max(20 * 1048576, int(total * 0.01))
        small_sys, small_n = 0, 0
        for app, e in apps_raw[day].items():
            t = e["down"] + e["up"]
            via = max(e["via"].items(), key=lambda x: x[1])[0] if e["via"] else "direct"
            if via == "core":
                cores.append({"name": app, "total": t,
                              "down": e["down"], "up": e["up"]})
                continue
            if app.startswith(SYS_PREFIX) and t < sys_floor:
                small_sys += t
                small_n += 1
                continue
            lst.append({"name": app, "down": e["down"], "up": e["up"],
                        "total": t, "via": via, "kind": "app"})
        if small_sys > 0:
            lst.append({"name": SYS_PREFIX + "其他系统服务", "down": 0, "up": 0,
                        "total": small_sys, "via": "sys", "kind": "sysgroup",
                        "count": small_n})
        lst.sort(key=lambda x: -x["total"])
        cores.sort(key=lambda x: -x["total"])
        cores_by_day[day] = cores
        # 应用侧字节含本机回环，与网卡总量不是一条口径；差额只作提示，不是软件
        identified = sum(a["total"] for a in lst)
        unattributed = max(0, total - identified)
        app_count = sum(1 for a in lst if a["kind"] == "app")''',
    "应用列表拆出真实软件 / 合并项 / 转发通道")

rep(M,
'''            "identified": identified, "unattributed": unattributed,
        })''',
'''            "identified": identified, "unattributed": unattributed,
            "appCount": app_count,
        })''',
    "days 增加 appCount")

rep(M,
'''    days, apps_by_day, hours_by_day, sys_by_day = [], {}, {}, {}''',
'''    days, apps_by_day, hours_by_day, sys_by_day, cores_by_day = [], {}, {}, {}, {}''',
    "初始化 cores_by_day")

rep(M,
'''        "sysDetail": sys_by_day,
        "meta": meta,''',
'''        "sysDetail": sys_by_day,
        # 转发通道单独带出，看板只放榜尾小字；底层 app_daily.via 仍完整保留
        "cores": dict(cores_by_day),
        "meta": meta,''',
    "返回结构增加 cores")

print("\n=== template.html · 文案与结构 ===")

rep(T, "<title>流量看板 · 每天 / 每个应用 / VPN</title>",
    "<title>流量看板 · 每天 / 每个软件</title>", "页面标题")
rep(T, "<p>每天用了多少 · 哪个应用在用 · 走了多少 VPN</p>",
    "<p>每天用了多少 · 哪个软件用了多少 · 什么时候用的</p>", "页头副标题")
rep(T, ".card.accent{background:linear-gradient(160deg,#fffdf8 0%,#fff 60%);border-color:#f6e7cb}",
    ".card.top{background:linear-gradient(160deg,#f7faff 0%,#fff 60%);border-color:#dbe6fb}",
    "强调卡改蓝色系")
rep(T,
'''.donut{position:absolute;right:18px;bottom:14px;width:74px;height:74px;opacity:.95}
.donut-bg{fill:none;stroke:#f2e6d0;stroke-width:8}
.donut-fg{fill:none;stroke:var(--amber);stroke-width:8;stroke-linecap:round;
  transform:rotate(-90deg);transform-origin:50% 50%;transition:stroke-dasharray .5s}
.donut-txt{position:absolute;inset:0;display:grid;place-items:center;
  font-size:13px;font-weight:700;color:var(--amber)}

''', "", "删除环形图 CSS")
rep(T,
    ".bar .vpn{position:absolute;bottom:0;left:0;right:0;background:var(--amber);border-radius:0 0 2px 2px}\n",
    "", "删除柱状图橙色分段 CSS")
rep(T,
'''.tag.proxy{background:var(--amber-soft);color:#c77b0c}
.tag.direct{background:#eef3fb;color:#7184a3}
.tag.core{background:var(--purple-soft);color:#7646d8}
.tag.sys{background:#f1f3f7;color:#98a2b3}
.tag.residual{background:#fdf1dc;color:#b57a1f}
.rank-row.isfaded{opacity:.72}
.rank-row.isresidual .track .fill{background:repeating-linear-gradient(45deg,#e8c88c,#e8c88c 4px,#f7e6c6 4px,#f7e6c6 8px)}''',
'''.tag.app{background:#eef3fb;color:#5b7bb8}
.tag.sys{background:#f1f3f7;color:#98a2b3}
.rank-row.isfaded{opacity:.72}
.ns-note{margin-top:14px;border-top:1px dashed var(--line);padding-top:10px;
  font-size:11.5px;color:var(--muted);line-height:1.8}
.ns-note .ns-title{font-size:11.5px;color:#8a94a8;margin-bottom:3px}
.ns-note .ns-row{display:flex;justify-content:space-between;gap:10px}
.ns-note .ns-row b{font-weight:600;color:var(--ink2)}''',
    "替换标签样式并增加榜尾小字样式")
rep(T,
'''/* VPN 明细 */
.vpn-row{display:flex;align-items:center;justify-content:space-between;
  padding:9px 0;border-bottom:1px solid #f1f4f9;font-size:13px}
.vpn-row:last-child{border-bottom:0}
.vpn-row span{color:var(--ink2)}
.vpn-row b{font-weight:700;color:var(--ink)}
.vpn-note{font-size:12px;color:var(--muted);line-height:1.7;margin-top:12px;
  background:var(--amber-soft);border-radius:10px;padding:11px 13px}

''', "", "删除 VPN 明细 CSS")

cut(T, '  <section class="cards">', '  <section class="panel">',
'''  <section class="cards">
    <div class="card">
      <div class="stat-label" id="labTotal">当天总流量</div>
      <div class="stat-value num" id="vTotal">—</div>
      <div class="stat-sub" id="vDownUp">—</div>
      <div class="mini"><span class="d" id="miniD"></span><span class="u" id="miniU"></span></div>
    </div>
    <div class="card top">
      <div class="stat-label">这天最费流量的软件</div>
      <div class="stat-value app" id="vTopApp">—</div>
      <div class="stat-sub" id="vTopSub">—</div>
    </div>
    <div class="card">
      <div class="stat-label">这天识别到的软件</div>
      <div class="stat-value num" id="vAppCount">—</div>
      <div class="stat-sub" id="vAppSum">—</div>
      <div class="stat-sub" id="vAppNote">含本机通信，不与总流量相加</div>
    </div>
  </section>

''', "三张卡片改为软件优先")

rep(T,
    '<div class="desc">蓝色是当天总量，橙色是其中走 VPN / 代理的部分。点某根柱子，下面会切换成那一天的应用排行。</div>',
    '<div class="desc">每根柱子是当天的网卡总量。点某根柱子，下面会切换成那一天的软件排行。</div>',
    "趋势图说明")
rep(T,
'''    <div class="legend">
      <span><i style="background:var(--blue)"></i>当天总流量</span>
      <span><i style="background:var(--amber)"></i>其中走 VPN / 代理</span>
      <span><i style="background:#36b9e6"></i>上传</span>
    </div>''',
'''    <div class="legend">
      <span><i style="background:var(--blue)"></i>当天网卡总量（唯一准确口径）</span>
    </div>''',
    "趋势图图例")
rep(T,
'''        <p>按进程自身收发字节统计，同一软件多个进程合并。橙色＝走代理；紫色＝代理软件自身，字节已算在别的应用里，<b>不重复计入</b>。</p>
        <p>排行末尾斜纹的「<b>未识别流量</b>」不是某个软件，而是「网卡总量 − 已识别应用」的差额，来自短命进程、合盖后台、代理出口和内核流量。它是两条口径的固有差额，每天都会有。</p>
        <p>「系统·后台服务」是能展开明细的实测进程，已计入已识别，和上面那条不是一回事。</p>
        <p>应用侧统计含本机内部通信，合计可能大于或小于网卡总量；<b>看总量以卡片为准，看大户以排行为准</b>。</p>''',
'''        <p>按进程自身收发字节统计，同一软件的多个进程合并。系统里流量大的进程会按真实名字单独列出（例如「系统·系统下载」），只有零碎小项才合并成「其他系统服务」。</p>
        <p>榜尾灰色小字里的两项<b>不是软件</b>：转发通道（代理软件内核，字节与上面的软件流量重复）和两条口径的差额。它们不参与排名、不画进度条，也不与软件字节相加。</p>
        <p>应用侧字节含本机内部通信，合计可能大于或小于网卡总量；<b>看总量以卡片为准，看大户以排行为准，两条口径不能相加</b>。</p>''',
    "重写应用榜口径说明")
rep(T,
'''      <h2 class="mt">走代理 / VPN 的应用 <button class="hbtn" data-h="helpVpn" title="点开看口径说明" aria-expanded="false">?</button></h2>
      <div class="desc">这些应用的流量经过本机代理或 VPN 通道。</div>
      <div class="hbox" id="helpVpn">
        <p>开了 TUN / 全局模式时读 VPN 虚拟网卡计数，是精确值；没开时按连接本机代理端口的应用估算，<b>合盖后台流量抓不到，会偏小</b>。</p>
        <p>两种口径取较大值，不相加；估算只用来看大概比例。</p>
      </div>
      <div id="vpnList" style="margin-top:10px"></div>
      <div class="vpn-note" id="vpnNote"></div>
''', "", "删除「走代理 / VPN 的应用」整个区块")
rep(T, '<h2>哪个应用在用 <button class="hbtn" data-h="helpApps"',
    '<h2>哪个软件用了多少 <button class="hbtn" data-h="helpApps"', "应用榜标题")
rep(T, '      <div id="appRank"></div>\n',
    '      <div id="appRank"></div>\n      <div class="ns-note" id="appNonSoftware"></div>\n',
    "增加榜尾小字容器")
rep(T, '>展开系统后台明细 ▾</button>', '>展开系统进程明细 ▾</button>',
    "系统明细按钮改名")
rep(T, '"收起系统后台明细 ▴" : "展开系统后台明细 ▾"',
    '"收起系统进程明细 ▴" : "展开系统进程明细 ▾"', "系统明细按钮文案")

print("\n=== template.html · 渲染逻辑 ===")

cut(T, "function renderCards(){", "function renderDays(){",
'''function renderCards(){
  const d = D(selected);
  const down = d ? d.down : 0, up = d ? d.up : 0, total = d ? d.total : 0;
  $("#labTotal").textContent = (selected === DATA.today ? "今天" : shortDate(selected)) + "总流量";
  $("#vTotal").textContent = fmt(total);
  $("#vDownUp").innerHTML = "下载 <b>" + fmt(down) + "</b>　上传 <b>" + fmt(up) + "</b>";
  const p = total > 0 ? down / total * 100 : 50;
  $("#miniD").style.width = p + "%"; $("#miniU").style.width = (100 - p) + "%";

  // 榜首直接取排行榜第一名，不再过滤系统项 —— 卡片和排行榜必须说同一件事
  const apps = (DATA.apps[selected] || []).slice().sort((a,b) => b.total - a.total);
  if(apps.length){
    $("#vTopApp").textContent = apps[0].name;
    $("#vTopSub").textContent = fmt(apps[0].total) + " · 进程自身收发字节";
  } else {
    $("#vTopApp").textContent = "暂无数据";
    $("#vTopSub").textContent = "这一天还没有记录到软件流量";
  }
  $("#vAppCount").textContent = apps.length + " 项";
  $("#vAppSum").textContent = "应用侧合计 " + fmt(apps.reduce((s,a) => s + a.total, 0));
  $("#vAppNote").textContent = "含本机通信，不与总流量相加";
}

''', "重写 renderCards")

cut(T, "function renderDays(){", "function dotColor(",
'''function renderDays(){
  const all = visibleDays();
  const max = Math.max(1, ...all.map(d => d.total));
  $("#axis").innerHTML = [1,.75,.5,.25].map(f =>
    '<span style="top:' + ((1-f)*100) + '%"><i>' + fmt(max*f) + '</i></span>').join("");
  const chart = $("#dayChart"), labs = $("#dayLabs");
  chart.innerHTML = ""; labs.innerHTML = "";
  all.forEach(d => {
    const h = Math.max(2, d.total / max * 100);
    const col = document.createElement("div");
    col.className = "col" + (d.date === selected ? " on" : "");
    col.innerHTML = '<div class="tip">' + d.date + ' · 共 ' + fmt(d.total) + '</div>' +
        '<div class="bar" style="height:' + h + '%"></div>';
    col.onclick = () => { selected = d.date; $("#daySel").value = d.date;
                          renderScope(); renderAll(); };
    chart.appendChild(col);
    const lab = document.createElement("div");
    lab.className = "xlab" + (d.date === selected ? " on" : "");
    lab.style.cssText = "flex:1;min-width:0;text-align:center";
    lab.textContent = shortDate(d.date);
    labs.appendChild(lab);
  });
}

''', "重写 renderDays（纯总量）")

cut(T, "function dotColor(", "function renderApps(){",
'''function dotColor(name){
  const palette = ["#4f6ef7","#36b9e6","#f0a028","#8b5cf6","#ef6b8c","#26b8a8","#5b8def"];
  let s = 0; for(let i=0;i<name.length;i++) s += name.charCodeAt(i);
  return palette[s % palette.length];
}

''', "简化 dotColor")

cut(T, "function renderApps(){", "function renderHours(){",
'''function renderApps(){
  const base = (DATA.apps[selected] || []).slice().sort((a,b) => b.total - a.total);
  const d = D(selected);
  const un = d && d.unattributed > 0 ? d.unattributed : 0;
  const cores = (DATA.cores || {})[selected] || [];
  const box = $("#appRank");
  if(!base.length){
    box.innerHTML = '<div class="empty">这一天还没有软件流量记录。<br>等采集跑一会儿，或者换一天看看。</div>';
    $("#appDesc").textContent = "按软件合并统计，同一软件的多个辅助进程算在一起。";
    $("#sysBox").style.display = "none";
  } else {
    const max = Math.max(1, ...base.map(a => a.total));
    box.innerHTML = base.slice(0, 14).map(a => {
      const sysgroup = a.kind === "sysgroup";
      const sysitem = a.name.startsWith("系统·");
      const label = a.name;
      return '<div class="rank-row' + (sysgroup ? " isfaded" : "") + '">' +
        '<div class="rank-name"><div class="dot" style="background:' + dotColor(a.name) + '">' +
          esc((label[0] || "?").toUpperCase()) + '</div>' +
          '<div style="min-width:0"><span title="' + esc(label) + '">' + esc(label) + '</span>' +
          '<div class="tags"><span class="tag ' + (sysitem ? "sys" : "app") + '">' +
            (sysgroup ? "系统小项合并" : sysitem ? "系统服务" : "软件") +
          '</span></div></div></div>' +
        '<div class="track"><div class="fill" style="width:' +
          (a.total/max*100).toFixed(1) + '%"></div></div>' +
        '<div class="rank-val num">' + fmt(a.total) + '</div></div>';
    }).join("");
    const sum = base.reduce((s,a) => s + a.total, 0);
    $("#appDesc").textContent = "共 " + base.length + " 项 · 应用侧合计 " + fmt(sum) +
      "（与网卡总量口径不同，不相加）";
    const sys = (DATA.sysDetail || {})[selected] || [];
    if(sys.length){
      $("#sysBox").style.display = "block";
      $("#sysList").innerHTML = sys.slice(0,12).map(s =>
        '<div><span>' + esc(s.name) + '</span><b class="num">' + fmt(s.total) + '</b></div>').join("");
    } else $("#sysBox").style.display = "none";
  }
  // 不是软件的两项：只留灰色小字，不参与排名、不画进度条、不参与合计
  const notes = cores.map(c =>
    '<div class="ns-row"><span>' + esc(c.name) + ' · 转发通道</span><b class="num">' +
      fmt(c.total) + '</b></div>');
  if(un > 0) notes.push('<div class="ns-row"><span>两条口径的差额 · 不是软件</span>' +
    '<b class="num">' + fmt(un) + '</b></div>');
  $("#appNonSoftware").innerHTML = notes.length
    ? '<div class="ns-title">下面这些不是软件，不参与排名，也不与上面的字节相加</div>' + notes.join("")
    : "";
}

''', "重写 renderApps（软件优先 + 榜尾小字）")

rep(T,
'''  const merged = {};
  gaps.forEach(g => (g.procs || []).forEach(p => {
    const k = p.name + "|" + p.via;
    if(!merged[k]) merged[k] = {name:p.name, via:p.via, total:0};
    merged[k].total += p.total;
  }));''',
'''  const merged = {};
  gaps.forEach(g => (g.procs || []).forEach(p => {
    if(!merged[p.name]) merged[p.name] = {name:p.name, total:0};
    merged[p.name].total += p.total;
  }));''',
    "合盖榜按软件名合并")
rep(T,
'''  const lbl = {proxy:"走代理", direct:"直连", core:"代理软件"};
  $("#gapList").innerHTML = rows.slice(0, 8).map(r =>
    '<div class="gap-row"><span>' + esc(r.name) +
      '<i class="tagmini">' + (lbl[r.via] || "") + '</i></span>' +
      '<b class="num">' + fmt(r.total) + '</b></div>').join("");''',
'''  $("#gapList").innerHTML = rows.slice(0, 8).map(r =>
    '<div class="gap-row"><span>' + esc(r.name) +
      '</span><b class="num">' + fmt(r.total) + '</b></div>').join("");''',
    "合盖榜去掉代理标签")

cut(T, "function renderVpn(){", "function renderStatus(){", "", "删除 renderVpn")
rep(T,
'''  renderGapProcs(); renderVpn(); renderStatus();''',
'''  renderGapProcs(); renderStatus();''',
    "renderAll 去掉 renderVpn")

cut(T, "function exportCsv(){", '$("#stamp")',
'''function exportCsv(){
  let s = "日期,名称,类别,下载字节,上传字节,合计字节\\n";
  DATA.days.forEach(d => {
    (DATA.apps[d.date] || []).forEach(a => {
      s += d.date + ',"' + a.name.replace(/"/g,"'") + '",' +
           (a.kind === "sysgroup" ? "系统小项合并" : "软件") + "," +
           a.down + "," + a.up + "," + a.total + "\\n";
    });
    ((DATA.cores || {})[d.date] || []).forEach(c => {
      s += d.date + ',"' + c.name.replace(/"/g,"'") + '",转发通道,' +
           (c.down || 0) + "," + (c.up || 0) + "," + c.total + "\\n";
    });
    if(d.unattributed > 0){
      s += d.date + ',"两条口径的差额",不是软件,0,0,' + d.unattributed + "\\n";
    }
  });
  const blob = new Blob(["\\ufeff" + s], {type:"text/csv;charset=utf-8"});
  const a = document.createElement("a");
  a.href = URL.createObjectURL(blob);
  a.download = "流量明细_" + DATA.today + ".csv";
  a.click(); URL.revokeObjectURL(a.href);
}

''', "重写 CSV 导出")

print("\n完成。")

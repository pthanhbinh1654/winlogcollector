(function () {
  const TOKEN = window.__WINLOG_TOKEN__ || "";
  let stateData = null;
  let currentScan = null;
  let lastCaseMode = "";
  let caseRecord = { analyst: "", disposition: "Open", notes: "", completedKeys: [], updatedAtLocal: "" };
  let lastPersistenceData = null;
  let persistOnlyRisky = false;
  let loadedRules = [];
  let loadedAllowlist = [];
  let sourceMode = "live"; // live | evtx | demo
  let scanHours = 24;      // number or "custom"
  let sevFilter = "ALL";
  let mitreFilter = "";
  let browserAutoTimer = null;
  let nextAutoAt = null;
  let scanSeq = 0;

  const $ = (id) => document.getElementById(id);
  const asArr = (x) => {
    if (Array.isArray(x)) return x.filter((item) => item !== null && item !== undefined);
    if (!x) return [];
    if (typeof x === "object") {
      if (Array.isArray(x.value)) return x.value.filter((item) => item !== null && item !== undefined);
      if (Object.keys(x).length === 0) return [];
      return [x];
    }
    return [x];
  };

  function esc(str) {
    if (str === null || str === undefined) return "";
    return String(str).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;").replace(/'/g, "&#39;");
  }

  function toast(msg, kind = "ok") {
    const el = document.createElement("div");
    el.className = `toast ${kind}`;
    el.textContent = msg;
    $("toastWrap").appendChild(el);
    setTimeout(() => el.remove(), 4000);
  }

  async function apiGet(path) {
    const r = await fetch(path, { cache: "no-store" });
    return await r.json();
  }

  async function apiPost(path, body = {}) {
    const r = await fetch(path, {
      method: "POST",
      headers: { "Content-Type": "application/json", "X-WinLog-Token": TOKEN },
      body: JSON.stringify(body)
    });
    return await r.json();
  }

  // Default custom datetime range (last 24h)
  function initDefaultCustomRange() {
    const pad = (n) => String(n).padStart(2, "0");
    const fmtLocal = (d) => `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}T${pad(d.getHours())}:${pad(d.getMinutes())}`;
    const now = new Date();
    const prev = new Date(now.getTime() - 24 * 3600 * 1000);
    $("inpStartTime").value = fmtLocal(prev);
    $("inpEndTime").value = fmtLocal(now);
  }
  initDefaultCustomRange();

  function validateCustomRange() {
    const errEl = $("lblRangeErr");
    if (scanHours !== "custom") {
      if (errEl) { errEl.textContent = ""; errEl.classList.add("hidden"); }
      return { ok: true };
    }
    const sVal = $("inpStartTime").value;
    const eVal = $("inpEndTime").value;
    if (!sVal || !eVal) {
      const msg = "Hãy chọn đủ cả thời gian Từ và Đến.";
      if (errEl) { errEl.textContent = msg; errEl.classList.remove("hidden"); }
      return { ok: false, error: msg };
    }
    const sDate = new Date(sVal);
    const eDate = new Date(eVal);
    if (isNaN(sDate.getTime()) || isNaN(eDate.getTime())) {
      const msg = "Định dạng ngày giờ không hợp lệ.";
      if (errEl) { errEl.textContent = msg; errEl.classList.remove("hidden"); }
      return { ok: false, error: msg };
    }
    if (sDate.getTime() >= eDate.getTime()) {
      const msg = "Thời gian Từ phải nhỏ hơn thời gian Đến.";
      if (errEl) { errEl.textContent = msg; errEl.classList.remove("hidden"); }
      return { ok: false, error: msg };
    }
    if ((eDate.getTime() - sDate.getTime()) > 90 * 86400000) {
      const msg = "Khoảng thời gian tùy chỉnh tối đa là 90 ngày.";
      if (errEl) { errEl.textContent = msg; errEl.classList.remove("hidden"); }
      return { ok: false, error: msg };
    }
    if (errEl) { errEl.textContent = ""; errEl.classList.add("hidden"); }
    return { ok: true, startIso: sDate.toISOString(), endIso: eDate.toISOString() };
  }
  ["inpStartTime", "inpEndTime"].forEach((id) => {
    const el = $(id);
    if (el) el.addEventListener("change", () => validateCustomRange());
  });

  // ---- Navigation ----
  document.querySelectorAll(".nav-btn").forEach((btn) => {
    btn.addEventListener("click", () => {
      document.querySelectorAll(".nav-btn").forEach((b) => b.classList.remove("active"));
      document.querySelectorAll(".tab-page").forEach((p) => p.classList.remove("active"));
      btn.classList.add("active");
      $("tab-" + btn.dataset.tab).classList.add("active");
      if (btn.dataset.tab === "settings") loadRulesAndAllowlist();
    });
  });

  document.querySelectorAll("#invSubtabs .seg-btn").forEach((btn) => {
    btn.addEventListener("click", () => {
      document.querySelectorAll("#invSubtabs .seg-btn").forEach((b) => b.classList.remove("active"));
      document.querySelectorAll(".sub-pane").forEach((p) => p.classList.remove("active"));
      btn.classList.add("active");
      $("sub-" + btn.dataset.sub).classList.add("active");
    });
  });

  document.querySelectorAll("#cfgSubtabs .seg-btn").forEach((btn) => {
    btn.addEventListener("click", () => {
      document.querySelectorAll("#cfgSubtabs .seg-btn").forEach((b) => b.classList.remove("active"));
      document.querySelectorAll(".csub-pane").forEach((p) => p.classList.remove("active"));
      btn.classList.add("active");
      $("csub-" + btn.dataset.csub).classList.add("active");
      if (btn.dataset.csub === "rules") loadRulesAndAllowlist();
    });
  });

  // ---- Step 1: Source & Time Controls ----
  document.querySelectorAll("#sourceModeGroup .seg-btn").forEach((btn) => {
    btn.addEventListener("click", () => {
      document.querySelectorAll("#sourceModeGroup .seg-btn").forEach((b) => b.classList.remove("active"));
      btn.classList.add("active");
      sourceMode = btn.dataset.source;
      $("liveTimeRow").classList.toggle("hidden", sourceMode !== "live");
      $("evtxInputRow").classList.toggle("hidden", sourceMode !== "evtx");
      $("demoHintRow").classList.toggle("hidden", sourceMode !== "demo");
      $("btnRunPrimary").textContent = sourceMode === "demo"
        ? "Chạy thử mẫu tấn công"
        : (sourceMode === "evtx" ? "Phân tích file .evtx" : "Bắt đầu kiểm tra");
      if (sourceMode !== "live") {
        const errEl = $("lblRangeErr");
        if (errEl) { errEl.textContent = ""; errEl.classList.add("hidden"); }
      } else {
        validateCustomRange();
      }
      if (currentScan && currentScan.IsDemo && sourceMode !== "demo") {
        $("valScanMeta").textContent = `${currentScan.SourceLabel || "Demo"} · Kết quả Demo cũ (bấm "${$("btnRunPrimary").textContent}" để quét nguồn đã chọn)`;
      } else if (currentScan) {
        $("valScanMeta").textContent = `${currentScan.SourceLabel || "Máy này"} · Cập nhật lúc ${currentScan.ScannedAtLocal || "--"}`;
      }
    });
  });

  document.querySelectorAll("#scanHoursGroup .seg-btn").forEach((btn) => {
    btn.addEventListener("click", () => {
      document.querySelectorAll("#scanHoursGroup .seg-btn").forEach((b) => b.classList.remove("active"));
      btn.classList.add("active");
      const val = btn.dataset.hours;
      scanHours = val === "custom" ? "custom" : (parseInt(val, 10) || 24);
      $("customRangeWrap").classList.toggle("hidden", scanHours !== "custom");
      validateCustomRange();
    });
  });

  document.querySelectorAll("#sevFilterGroup .seg-btn").forEach((btn) => {
    btn.addEventListener("click", () => {
      document.querySelectorAll("#sevFilterGroup .seg-btn").forEach((b) => b.classList.remove("active"));
      btn.classList.add("active");
      sevFilter = btn.dataset.sev;
      renderEventsTable();
    });
  });
  $("inpSearch").addEventListener("input", renderEventsTable);
  $("selChannelFilter").addEventListener("change", renderEventsTable);
  $("inpRuleSearch").addEventListener("input", renderRulesTable);

  $("btnClearMitreFilter").addEventListener("click", () => {
    mitreFilter = "";
    $("btnClearMitreFilter").classList.add("hidden");
    renderFindings(asArr(currentScan && currentScan.Findings));
  });

  // ---- Slide-Over Drawer ----
  function openDrawer(title, htmlContent) {
    $("drawerTitle").textContent = title;
    $("drawerBody").innerHTML = htmlContent;
    $("drawerBackdrop").classList.remove("hidden");
    $("inspectorDrawer").classList.remove("hidden");
  }
  function closeDrawer() {
    $("drawerBackdrop").classList.add("hidden");
    $("inspectorDrawer").classList.add("hidden");
  }
  $("btnCloseDrawer").addEventListener("click", closeDrawer);
  $("drawerBackdrop").addEventListener("click", closeDrawer);

  function openEntityPivot(type, value) {
    if (!currentScan) return;
    const valLow = String(value || "").toLowerCase();
    const relFindings = asArr(currentScan.Findings).filter((f) =>
      `${f.Title} ${f.Evidence} ${f.DecodedCommand || ""}`.toLowerCase().includes(valLow)
    );
    const relEvents = asArr(currentScan.Events).filter((e) =>
      `${e.User || ""} ${e.IpAddress || ""} ${e.ProcessName || ""} ${e.Summary || ""}`.toLowerCase().includes(valLow)
    );
    const fHtml = relFindings.length
      ? relFindings.map((f) => `<div class="sub-box"><div><span class="pill ${sevPill(f.Severity)}">${esc(f.Severity)}</span> <strong>${esc(f.Title)}</strong></div><div class="muted small" style="margin-top:4px">${esc(f.Evidence)}</div></div>`).join("")
      : '<div class="muted small">Không có cảnh báo trực tiếp cho thực thể này.</div>';
    const eHtml = relEvents.slice(0, 30).map((e) => `<tr><td>${esc(e.TimeLocal)}</td><td><strong>${e.EventId}</strong></td><td>${esc(e.Summary)}</td></tr>`).join("");
    openDrawer(`${type}: ${value}`, `
      <div class="muted small">Liên quan tới <strong>${relFindings.length}</strong> cảnh báo và <strong>${relEvents.length}</strong> sự kiện.</div>
      ${fHtml}
      <table class="kv-table"><tbody>${eHtml || '<tr><td colspan="3" class="muted">Không có sự kiện</td></tr>'}</tbody></table>
    `);
  }

  function sevPill(sev) {
    const s = String(sev || "").toLowerCase();
    if (s === "critical" || s === "high") return "danger";
    if (s === "medium") return "warn";
    return "neutral";
  }

  // ---- Render Status & Config ----
  function renderStatus(data) {
    stateData = data;
    $("lblVersion").textContent = `v${data.version || "1.5.0"}`;
    $("lblHost").textContent = data.computer || "--";

    const admBadge = $("badgeAdmin");
    if (data.isAdmin) {
      admBadge.textContent = "Admin";
      admBadge.className = "pill ok";
      $("btnElevateSide").classList.add("hidden");
    } else {
      admBadge.textContent = "User thường";
      admBadge.className = "pill warn";
      $("btnElevateSide").classList.remove("hidden");
    }

    const qArr = asArr(data.queue).filter((x) => x && x.FileName);
    const quarArr = asArr(data.quarantine).filter((x) => x && x.FileName);
    $("lblQueueMeta").textContent = `Queue: ${qArr.length} gói (${data.queueSizeMB || 0} MB) · Cách ly: ${quarArr.length} gói`;

    if (data.task) {
      $("lblTaskState").textContent = data.task.State;
      $("lblTaskLast").textContent = data.task.LastRunLocal;
      $("lblTaskRes").textContent = data.task.LastResultText;
      $("lblTaskNext").textContent = data.task.NextRunLocal;
    }

    const cfg = data.config || {};
    const rem = cfg.Remote || {};
    const al = cfg.Alerting || {};
    const ui = cfg.Ui || {};

    if (document.activeElement !== $("inpElkUrl")) $("inpElkUrl").value = rem.EndpointUrl || "http://127.0.0.1:8080";
    if (document.activeElement !== $("inpElkUser")) $("inpElkUser").value = rem.User || "winlog";
    if (document.activeElement !== $("inpElkApiKey")) $("inpElkApiKey").value = rem.ApiKey || "";
    if (document.activeElement !== $("inpElkTimeout")) $("inpElkTimeout").value = rem.TimeoutSeconds || 15;
    if (document.activeElement !== $("inpKibanaUrl")) $("inpKibanaUrl").value = ui.KibanaUrl || "http://127.0.0.1:5601";
    const kibBase = (ui.KibanaUrl || "http://127.0.0.1:5601").replace(/\/+$/, "");
    $("btnOpenKibana").href = `${kibBase}/app/dashboards#/view/winlogcollector-soc-overview`;

    $("chkAlertEnabled").checked = !!al.Enabled;
    $("selAlertSeverity").value = al.MinSeverity || "High";
    $("inpBruteThreshold").value = al.BruteForceThreshold || 5;
    if (document.activeElement !== $("inpDiscordUrl")) $("inpDiscordUrl").value = al.DiscordWebhookUrl || "";
    if (document.activeElement !== $("inpTgToken")) $("inpTgToken").value = al.TelegramBotToken || "";
    if (document.activeElement !== $("inpTgChatId")) $("inpTgChatId").value = al.TelegramChatId || "";

    renderSubscriptions(asArr(data.subscriptions));
    renderQueueTable(qArr, quarArr);
    renderHistoryTable(asArr(data.history));
    renderLiveLogs(asArr(data.logs));

    if (data.lastScan && !currentScan) renderScan(data.lastScan);
  }

  // ---- Render Full Scan into Calm 3-Step Flow ----
  function renderScan(scan) {
    currentScan = scan;
    mitreFilter = "";
    $("btnClearMitreFilter").classList.add("hidden");

    const v = scan.Verdict || {};
    const hr = scan.HostReality || {};
    const health = hr.Health || {};
    const posture = hr.Posture || {};

    $("valScanMeta").textContent = `${scan.SourceLabel || "Máy này"} · Cập nhật lúc ${scan.ScannedAtLocal || "--"}`;

    // Verdict badge & text
    const lv = String(v.Level || "OK").toUpperCase();
    const vb = $("verdictBadge");
    if (lv === "CRITICAL" || lv === "HIGH") {
      vb.textContent = lv === "CRITICAL" ? "Nguy hiểm — Cần xử lý ngay" : "Cần kiểm tra gấp";
      vb.className = "pill danger";
    } else if (lv === "MEDIUM" || lv === "BLINDSPOT") {
      vb.textContent = lv === "BLINDSPOT" ? "Chưa đủ dữ liệu" : "Có mục cần chú ý";
      vb.className = "pill warn";
    } else {
      vb.textContent = "Ổn định";
      vb.className = "pill ok";
    }
    $("verdictHeadline").textContent = v.Headline || "Hoàn tất kiểm tra";
    $("verdictExplanation").textContent = v.Explanation || "";

    // 4 Quiet Numbers
    const activeAlerts = asArr(scan.Findings).filter((f) => f.Status !== "FalsePositive" && f.Status !== "Resolved").length;
    $("valAlertCount").textContent = activeAlerts;
    $("valAlertCount").style.color = activeAlerts > 0 ? "var(--danger)" : "var(--ok)";
    $("valErrorCount").textContent = health.ErrorCount ?? 0;
    const visPct = posture.VisibilityPct ?? 0;
    $("valVisPct").textContent = `${visPct}%`;
    $("valVisPct").style.color = visPct >= 75 ? "var(--ok)" : "var(--warn)";
    $("valEventCount").textContent = scan.TotalEvents ?? 0;

    renderHostRealityCompact(hr, v);
    renderFindings(asArr(scan.Findings));
    renderActions(asArr(v.Actions));
    renderAdvancedPanel(scan, v);

    // Tab 2 views
    populateChannelFilter(asArr(scan.ChannelBreakdown));
    renderEventsTable();
    renderProcessTree(asArr(scan.ProcessTree));
    renderEntitiesAndRarity(scan.Entities || {}, asArr(scan.RarityStack));
  }

  function renderHostRealityCompact(hr, verdict) {
    const box = $("hostRealityTable");
    const h = hr.Health || {};
    const o = hr.Privilege || {};
    const p = hr.Posture || {};
    const statePill = (st, txt) => `<span class="pill ${st === "ok" ? "ok" : (st === "bad" ? "danger" : "warn")}">${esc(txt)}</span>`;

    const admins = asArr(o.AdminNames);
    const admTxt = o.AdminReadable ? `${admins.length} tài khoản (${admins.slice(0, 3).join(", ")})` : "Không đọc được";
    const riskyCount = Number(o.RiskyStartupCount || 0);
    const startupPill = riskyCount > 0
      ? `<button type="button" id="btnJumpPersistence" class="pill danger pill-link" title="Bấm để xem danh sách mục tự khởi động rủi ro">${riskyCount} mục chạy từ thư mục rủi ro ↗</button>`
      : `<span class="pill ok">Không có mục rủi ro (${o.RunKeysCount || 0} Startup · ${o.NonSystemSvcsCount || 0} Services)</span>`;

    const topIss = asArr(h.TopIssues);
    const healthTxt = topIss.length
      ? `${h.ErrorCount || 0} lỗi, ${h.WarningCount || 0} cảnh báo — nhiều nhất: ${topIss.slice(0, 2).map((i) => `${i.Provider} (${i.Count}x)`).join(", ")}`
      : `Ổn định (${h.ErrorCount || 0} lỗi, ${h.UnexpectedShutdownCount || 0} lần tắt đột ngột)`;

    const bs = asArr(verdict && verdict.BlindSpots);
    const bsShort = bs.map((x) => x.split("->")[0].trim()).join(" · ");
    const blindSummary = bs.length
      ? `<span class="pill warn" title="${esc(bs.join("\n"))}">${bs.length} điểm mù</span> <span class="muted small" title="${esc(bs.join("\n"))}">${esc(bsShort)}</span>`
      : `<span class="pill ok">Đầy đủ nguồn log chính</span>`;

    box.innerHTML = `
      <div class="reality-row"><span class="reality-k">Phòng vệ Windows</span><div class="reality-v">Defender ${statePill(p.DefenderState, p.DefenderStatus || "Không rõ")} · Firewall ${statePill(p.FirewallState, p.FirewallStatus || "Không rõ")}</div></div>
      <div class="reality-row"><span class="reality-k">Quyền Admin &amp; Tự khởi động</span><div class="reality-v"><span class="small">${esc(admTxt)}</span> ${startupPill}</div></div>
      <div class="reality-row"><span class="reality-k">Sức khỏe hệ thống</span><div class="reality-v small">${esc(healthTxt)}</div></div>
      <div class="reality-row"><span class="reality-k">Khả năng nhìn thấy log</span><div class="reality-v">${blindSummary}</div></div>
    `;
    const jumpBtn = $("btnJumpPersistence");
    if (jumpBtn) {
      jumpBtn.addEventListener("click", () => {
        const navEv = document.querySelector('.nav-btn[data-tab="events"]');
        if (navEv) navEv.click();
        const subP = document.querySelector('#invSubtabs .seg-btn[data-sub="persistence"]');
        if (subP) subP.click();
        persistOnlyRisky = true;
        if (lastPersistenceData) renderPersistenceTables(lastPersistenceData);
        else $("btnRunPersistence").click();
      });
    }
  }

  // ---- Accordion Findings (Compact 1-line rows, click to expand) ----
  function renderFindings(findings) {
    const list = findings.filter((f) => !mitreFilter || f.Mitre === mitreFilter);
    $("lblFindingCount").textContent = list.length;
    const box = $("findingsList");
    box.innerHTML = "";
    if (!list.length) {
      box.innerHTML = '<div class="quiet-note">Không có cảnh báo đáng ngờ nào trong khoảng thời gian đã chọn.</div>';
      return;
    }

    list.forEach((f, idx) => {
      const isInitiallyOpen = idx === 0;
      const item = document.createElement("div");
      item.className = "acc-item" + (isInitiallyOpen ? " open" : "");
      const st = f.Status || "Open";
      const stLabel = st === "FalsePositive" ? " · [Báo động giả]" : (st === "Resolved" ? " · [Đã xử lý]" : "");
      const decHtml = f.DecodedCommand ? `<div class="decoded-box"><strong>Giải mã Base64:</strong> ${esc(f.DecodedCommand)}</div>` : "";
      const fpHtml = (f.WhenNormal || f.WhenDanger) ? `<div class="fp-grid"><div class="fp-card ok"><strong>Bình thường khi:</strong> ${esc(f.WhenNormal || "--")}</div><div class="fp-card danger"><strong>Nguy hiểm thật khi:</strong> ${esc(f.WhenDanger || "--")}</div></div>` : "";
      const chips = asArr(f.Entities).map((en) => `<button type="button" class="entity-chip" data-type="${esc(en.Type)}" data-val="${esc(en.Value)}">${esc(en.Type)}: ${esc(en.Value)}</button>`).join("");

      item.innerHTML = `
        <button type="button" class="acc-summary" aria-expanded="${isInitiallyOpen ? "true" : "false"}">
          <span class="acc-chev">▸</span>
          <span class="pill ${sevPill(f.Severity)}">${esc(f.Severity)}</span>
          <span class="acc-title">${esc(f.Title)}<span class="muted small">${esc(stLabel)}</span></span>
          <span class="acc-time">${esc(f.TimeLocal || "")}</span>
        </button>
        <div class="acc-body">
          <div class="muted">${esc(f.Description)}</div>
          <div><strong>Bằng chứng:</strong> <code>${esc(f.Evidence)}</code></div>
          ${decHtml}
          ${fpHtml}
          <div><strong>Hướng xử lý:</strong> ${esc(f.Remediation)}</div>
          <div class="acc-foot">
            <div class="chip-row">${chips}</div>
            <div class="btn-row-inline">
              <select class="triage-sel">
                <option value="Open" ${st === "Open" ? "selected" : ""}>Mới</option>
                <option value="Investigating" ${st === "Investigating" ? "selected" : ""}>Đang xem</option>
                <option value="Resolved" ${st === "Resolved" ? "selected" : ""}>Đã xử lý</option>
                <option value="FalsePositive" ${st === "FalsePositive" ? "selected" : ""}>Báo động giả</option>
              </select>
              <button type="button" class="btn btn-ghost btn-sm btn-mute-rule">Bỏ qua (Allowlist)</button>
            </div>
          </div>
        </div>
      `;

      const sumBtn = item.querySelector(".acc-summary");
      sumBtn.addEventListener("click", () => {
        const nowOpen = item.classList.toggle("open");
        sumBtn.setAttribute("aria-expanded", String(nowOpen));
      });
      item.querySelectorAll(".entity-chip").forEach((c) => c.addEventListener("click", () => openEntityPivot(c.dataset.type, c.dataset.val)));
      item.querySelector(".triage-sel").addEventListener("change", async (ev) => {
        try {
          const res = await apiPost("/api/triage/status", { fingerprint: f.Fingerprint, status: ev.target.value });
          if (res && res.ok) {
            f.Status = ev.target.value;
            if (res.scan) renderScan(res.scan);
            toast(`Đã cập nhật trạng thái ${f.RuleId}`);
          } else {
            ev.target.value = f.Status || "Open";
            toast((res && res.error) || "Không thể cập nhật trạng thái.", "err");
          }
        } catch (err) {
          ev.target.value = f.Status || "Open";
          toast("Lỗi kết nối khi cập nhật trạng thái.", "err");
          console.warn("triage update error:", err);
        }
      });
      item.querySelector(".btn-mute-rule").addEventListener("click", async () => {
        const sample = (f.Evidence || "").slice(0, 48);
        const tokenStr = prompt(`Bỏ qua cảnh báo ${f.RuleId} khi bằng chứng chứa chuỗi:`, sample);
        if (!tokenStr) return;
        await apiPost("/api/allowlist/add", { ruleId: f.RuleId, contains: tokenStr, note: `Muted from ${f.RuleId}` });
        toast(`Đã thêm vào Allowlist. Chạy kiểm tra lại để áp dụng.`);
      });
      box.appendChild(item);
    });
  }

  function updatePlaybookProgress(actions) {
    const list = asArr(actions);
    const doneSet = new Set(asArr(caseRecord.completedKeys));
    const doneCnt = list.filter((a) => a.ActionKey && doneSet.has(a.ActionKey)).length;
    const badge = $("lblPlaybookProg");
    if (!badge) return;
    badge.textContent = `Hoàn thành ${doneCnt}/${list.length} bước`;
    badge.className = `pill ${list.length > 0 && doneCnt === list.length ? "ok" : (doneCnt > 0 ? "warn" : "neutral")}`;
  }

  async function saveCaseRecord(silent = false) {
    const isDemoNow = Boolean(currentScan && currentScan.IsDemo);
    const payload = {
      analyst: $("inpCaseAnalyst") ? $("inpCaseAnalyst").value.trim() : caseRecord.analyst,
      disposition: $("selCaseDisposition") ? $("selCaseDisposition").value : caseRecord.disposition,
      notes: $("inpCaseNotes") ? $("inpCaseNotes").value.trim() : caseRecord.notes,
      completedKeys: asArr(caseRecord.completedKeys),
      isDemo: isDemoNow
    };
    try {
      const r = await apiPost("/api/case/save", payload);
      if (r && r.ok && r.case) {
        caseRecord = r.case;
        if ($("lblCaseSaved")) $("lblCaseSaved").textContent = r.case.updatedAtLocal ? `Đã lưu ${r.case.updatedAtLocal}${isDemoNow ? " (Demo)" : ""}` : "";
        if (!silent) toast(isDemoNow ? "Đã lưu hồ sơ tạm cho phiên Demo (không ghi đè máy thật)." : "Đã lưu hồ sơ xử lý (sẽ tự đưa vào báo cáo HTML).");
      } else if (!silent) {
        toast((r && r.error) || "Lỗi lưu hồ sơ.", "err");
      }
    } catch (err) {
      if (!silent) toast("Lỗi kết nối khi lưu hồ sơ.", "err");
      console.warn("saveCaseRecord failed:", err);
    }
  }

  async function loadCaseRecord(modeOverride = "") {
    const mode = modeOverride || (currentScan && currentScan.IsDemo ? "demo" : "live");
    try {
      const r = await apiGet(`/api/case?mode=${encodeURIComponent(mode)}`);
      if (r && r.ok && r.case) {
        caseRecord = r.case;
        lastCaseMode = mode;
        if ($("inpCaseAnalyst")) $("inpCaseAnalyst").value = r.case.analyst || "";
        if ($("selCaseDisposition")) $("selCaseDisposition").value = r.case.disposition || "Open";
        if ($("inpCaseNotes")) $("inpCaseNotes").value = r.case.notes || "";
        if ($("lblCaseSaved")) $("lblCaseSaved").textContent = r.case.updatedAtLocal ? `Đã lưu ${r.case.updatedAtLocal}${mode === "demo" ? " (Demo)" : ""}` : "";
        if (currentScan && currentScan.Verdict) renderActions(asArr(currentScan.Verdict.Actions));
      }
    } catch (err) {
      if ($("lblCaseSaved")) $("lblCaseSaved").textContent = "Chưa tải được hồ sơ cũ";
      console.warn("Case record load skipped:", err);
    }
  }

  function renderActions(actions) {
    const box = $("verdictActions");
    const list = asArr(actions);
    const doneSet = new Set(asArr(caseRecord.completedKeys));
    box.innerHTML = list.map((a) => {
      const aKey = a.ActionKey || `step-${a.Step}`;
      const isDone = doneSet.has(aKey);
      const pCls = a.Priority === "KHẨN CẤP" || a.Priority === "CAO" ? "danger" : (a.Priority === "AN TOÀN" ? "ok" : "warn");
      const phaseHtml = a.Phase ? `<span class="phase-tag">${esc(a.Phase)}</span>` : "";
      const cmdHtml = a.Command ? `<div class="cmd-row"><code>${esc(a.Command)}</code><button type="button" class="btn btn-ghost btn-sm btn-copy-cmd" data-cmd="${esc(a.Command)}">Copy lệnh</button></div>` : "";
      const noteHtml = a.Note ? `<div class="muted small">${esc(a.Note)}</div>` : "";
      return `<div class="action-item${isDone ? " done" : ""}" data-akey="${esc(aKey)}">
        <div class="action-head">
          <input type="checkbox" class="action-chk" data-akey="${esc(aKey)}" ${isDone ? "checked" : ""} aria-label="Đánh dấu hoàn thành bước ${a.Step}">
          ${phaseHtml}
          <span class="pill ${pCls}">Bước ${a.Step}</span>
          <strong class="action-title">${esc(a.Title)}</strong>
        </div>
        ${cmdHtml}
        ${noteHtml}
      </div>`;
    }).join("");
    updatePlaybookProgress(list);
    box.querySelectorAll(".action-chk").forEach((chk) => {
      chk.addEventListener("change", () => {
        const key = chk.dataset.akey;
        const set = new Set(asArr(caseRecord.completedKeys));
        if (chk.checked) set.add(key); else set.delete(key);
        caseRecord.completedKeys = Array.from(set);
        chk.closest(".action-item").classList.toggle("done", chk.checked);
        updatePlaybookProgress(list);
        saveCaseRecord(true);
      });
    });
    box.querySelectorAll(".btn-copy-cmd").forEach((b) => {
      b.addEventListener("click", () => {
        if (navigator.clipboard) navigator.clipboard.writeText(b.dataset.cmd).then(() => toast("Đã copy lệnh vào clipboard."));
      });
    });
  }

  function renderAdvancedPanel(scan, verdict) {
    $("verdictStory").innerHTML = asArr(verdict.StorySteps).map((s) =>
      `<div><strong>${esc(s.Stage)}:</strong> <span class="muted">${esc(s.Detail)}</span></div>`
    ).join("");

    const suspects = asArr(verdict.Suspects);
    const susBox = $("verdictSuspects");
    susBox.innerHTML = suspects.map((s) => `<button type="button" class="entity-chip" data-stype="${esc(s.Type)}" data-sval="${esc(s.Value)}">${esc(s.Type)}: ${esc(s.Value)} (${s.Alerts})</button>`).join("");
    susBox.querySelectorAll(".entity-chip").forEach((b) => b.addEventListener("click", () => openEntityPivot(b.dataset.stype, b.dataset.sval)));

    // MITRE Matrix
    const matrix = asArr(scan.MitreMatrix);
    const activeCnt = matrix.filter((c) => Number(c.HitCount || 0) > 0).length;
    const mBox = $("mitreMatrixBox");
    $("mitreEmptyNote").classList.toggle("hidden", activeCnt > 0);
    mBox.classList.toggle("hidden", activeCnt === 0);
    mBox.innerHTML = "";
    matrix.forEach((col) => {
      const div = document.createElement("div");
      div.className = "tactic-col";
      const techs = asArr(col.Techniques).map((t) =>
        `<button type="button" class="tech-pill ${esc(t.Severity || "low").toLowerCase()}" data-tech="${esc(t.Technique)}" title="${esc(t.Sample)}"><span>${esc(t.Technique)}</span><span>${t.Count}</span></button>`
      ).join("");
      div.innerHTML = `<div class="tactic-title">${esc(col.Tactic)}</div>${techs || '<div class="tech-empty">--</div>'}`;
      div.querySelectorAll(".tech-pill").forEach((b) => {
        b.addEventListener("click", () => {
          mitreFilter = b.dataset.tech;
          $("btnClearMitreFilter").textContent = `Đang lọc ${mitreFilter} (Xóa)`;
          $("btnClearMitreFilter").classList.remove("hidden");
          renderFindings(asArr(currentScan && currentScan.Findings));
        });
      });
      mBox.appendChild(div);
    });

    // Timeline SVG
    const tl = asArr(scan.Timeline);
    const tlBox = $("chartTimeline");
    if (!tl.length) {
      tlBox.innerHTML = '<div class="muted small">Chưa có dữ liệu dòng thời gian.</div>';
    } else {
      const maxVal = Math.max(1, ...tl.map((b) => b.Total));
      const barW = Math.max(16, Math.min(38, Math.floor(460 / tl.length) - 5));
      const labelStep = tl.length > 10 ? Math.ceil(tl.length / 8) : 1;
      let x = 6, svg = "";
      tl.forEach((b, idx) => {
        const h = Math.max(5, Math.round((b.Total / maxVal) * 105));
        const y = 115 - h;
        const fill = b.Alerts > 0 ? "#d29922" : "#2f81f7";
        const lbl = String(b.Bucket).split(" ").pop();
        const lblSvg = (idx % labelStep === 0 || idx === tl.length - 1)
          ? `<text x="${x + barW / 2}" y="132" text-anchor="middle" fill="#8b949e" font-size="9.5">${esc(lbl)}</text>`
          : "";
        svg += `<rect x="${x}" y="${y}" width="${barW}" height="${h}" rx="3" fill="${fill}"><title>${esc(b.Bucket)}: ${b.Total} sự kiện (${b.Alerts} cảnh báo)</title></rect>${lblSvg}`;
        x += barW + 6;
      });
      tlBox.innerHTML = `<svg viewBox="0 0 ${Math.max(460, x + 8)} 142" style="width:100%;height:142px">${svg}</svg>`;
    }

    // Channel bars
    const chs = asArr(scan.ChannelBreakdown);
    const total = Math.max(1, Number(scan.TotalEvents || 1));
    $("chartChannels").innerHTML = chs.length
      ? chs.map((c) => {
          const pct = Math.max(3, Math.round((c.Count / total) * 100));
          return `<div class="bar-row"><div class="row-between"><span>${esc(c.Channel)}</span><span class="muted">${c.Count} (${pct}%)</span></div><div class="bar-track"><div class="bar-fill" style="width:${pct}%"></div></div></div>`;
        }).join("")
      : '<div class="muted small">Chưa có dữ liệu.</div>';
  }

  // ---- Tab 2: Events, Process Tree, Entities, Persistence ----
  function populateChannelFilter(chs) {
    const sel = $("selChannelFilter");
    const prev = sel.value;
    sel.innerHTML = '<option value="">Tất cả kênh</option>' + chs.map((c) => `<option value="${esc(c.Channel)}">${esc(c.Channel)} (${c.Count})</option>`).join("");
    sel.value = prev;
  }

  function renderEventsTable() {
    const tb = $("tbodyEvents");
    const events = asArr(currentScan && currentScan.Events);
    const q = ($("inpSearch").value || "").trim().toLowerCase();
    const chF = $("selChannelFilter").value;
    const filtered = events.filter((e) => {
      if (chF && e.Channel !== chF) return false;
      const sv = (e.Severity || "Info").toUpperCase();
      if (sevFilter === "HIGH" && sv !== "CRITICAL" && sv !== "HIGH") return false;
      if (sevFilter === "MEDIUM" && sv !== "MEDIUM") return false;
      if (sevFilter === "LOW" && sv !== "LOW") return false;
      if (q && !`${e.EventId} ${e.Channel} ${e.Title} ${e.Provider} ${e.Summary} ${e.DecodedCommand || ""}`.toLowerCase().includes(q)) return false;
      return true;
    });
    if (!filtered.length) { tb.innerHTML = '<tr><td colspan="6" class="muted">Không có sự kiện nào khớp bộ lọc.</td></tr>'; return; }
    tb.innerHTML = "";
    filtered.slice(0, 200).forEach((ev) => {
      const tr = document.createElement("tr");
      tr.innerHTML = `<td>${esc(ev.TimeLocal)}</td><td><span class="pill ${sevPill(ev.Severity)}">${esc(ev.Severity)}</span></td><td>${esc(ev.Channel)}</td><td><strong>${ev.EventId}</strong></td><td>${esc(ev.Title)}</td><td>${esc(ev.Summary)}</td>`;
      tr.addEventListener("click", () => {
        const dec = ev.DecodedCommand ? `<div class="decoded-box"><strong>Giải mã Base64:</strong> ${esc(ev.DecodedCommand)}</div>` : "";
        openDrawer(`Event ${ev.EventId} — ${ev.Channel}`, `
          <div class="muted small">${esc(ev.TimeLocal)} · ${esc(ev.Provider || "")}</div>
          ${dec}
          <pre class="pre-json">${esc(JSON.stringify(ev.EventData || {}, null, 2))}</pre>
        `);
      });
      tb.appendChild(tr);
    });
  }

  function renderProcessTree(nodes) {
    $("lblTreeCount").textContent = `${nodes.length} tiến trình`;
    const box = $("procTreeBox");
    if (!nodes.length) {
      box.innerHTML = '<div class="muted small">Chưa có sự kiện tạo tiến trình (Event 4688 / Sysmon 1). Chọn "Chạy thử mẫu tấn công" hoặc bật quyền Admin để xem.</div>';
      return;
    }
    box.innerHTML = "";
    nodes.forEach((n) => {
      const flags = asArr(n.Flags).map((fl) => `<span class="pill danger">${esc(fl)}</span>`).join("");
      const dec = n.DecodedCommand ? `<div class="decoded-box">${esc(n.DecodedCommand)}</div>` : "";
      const div = document.createElement("div");
      div.className = "tree-card";
      div.innerHTML = `
        <div class="tree-chain">
          <span class="pill ${sevPill(n.Severity)}">${esc(n.Severity)}</span>
          <span class="muted">${esc(n.TimeLocal)}</span>
          <span>${esc(n.ParentName)} &rarr; <strong>${esc(n.ProcessName)}</strong></span>
          ${flags}
        </div>
        <div class="muted" style="overflow-wrap:anywhere">${esc(n.CommandLine || n.FullPath)}</div>
        ${dec}
      `;
      box.appendChild(div);
    });
  }

  function renderEntitiesAndRarity(entities, rarity) {
    const gBox = $("entityGroupsBox");
    const groups = [
      { label: "Tài khoản", items: asArr(entities.Users), type: "User" },
      { label: "Địa chỉ IP", items: asArr(entities.IPs), type: "IP" },
      { label: "Tiến trình", items: asArr(entities.Processes), type: "Process" },
      { label: "Dịch vụ", items: asArr(entities.Services), type: "Service" }
    ];
    gBox.innerHTML = groups.map((g) => {
      const chips = g.items.length
        ? g.items.slice(0, 12).map((x) => `<button type="button" class="entity-chip" data-type="${g.type}" data-val="${esc(x.Name)}">${esc(x.Name)} · ${x.Count}${x.Alerts > 0 ? ` (${x.Alerts}!)` : ""}</button>`).join("")
        : '<span class="muted small">Trống</span>';
      return `<div><div class="eg-title">${g.label}</div><div class="chip-row">${chips}</div></div>`;
    }).join("");
    gBox.querySelectorAll(".entity-chip").forEach((c) => c.addEventListener("click", () => openEntityPivot(c.dataset.type, c.dataset.val)));

    const tb = $("tbodyRarity");
    if (!rarity.length) { tb.innerHTML = '<tr><td colspan="4" class="muted">Chưa có dữ liệu.</td></tr>'; return; }
    tb.innerHTML = "";
    rarity.forEach((r) => {
      const tr = document.createElement("tr");
      tr.innerHTML = `<td>${esc(r.Category)}</td><td><strong>${esc(r.Name)}</strong></td><td>${r.Count}</td><td>${r.Alerts > 0 ? `<span class="pill danger">${r.Alerts}</span>` : "0"}</td>`;
      tr.addEventListener("click", () => openEntityPivot(r.Category, r.Name));
      tb.appendChild(tr);
    });
  }

  function renderPersistenceTables(p) {
    lastPersistenceData = p;
    const shortReg = (loc) => String(loc || "").replace(/^HKCU:\\Software\\Microsoft\\Windows\\CurrentVersion\\/i, "HKCU\\...\\").replace(/^HKLM:\\Software\\Microsoft\\Windows\\CurrentVersion\\/i, "HKLM\\...\\").replace(/^HKLM:\\Software\\WOW6432Node\\Microsoft\\Windows\\CurrentVersion\\/i, "HKLM(32)\\...\\");
    const sortRiskFirst = (arr) => [...arr].sort((a, b) => (b.Risk === "High" ? 1 : 0) - (a.Risk === "High" ? 1 : 0));
    const filterRisk = (arr) => persistOnlyRisky ? arr.filter((x) => x.Risk === "High") : arr;
    const pAdm = asArr(p.LocalAdmins);
    const pRkAll = sortRiskFirst(asArr(p.RunKeys)), pTkAll = sortRiskFirst(asArr(p.ScheduledTasks)), pSvAll = sortRiskFirst(asArr(p.NonSystemSvcs));
    const totalRisky = [...pRkAll, ...pTkAll, ...pSvAll].filter((x) => x.Risk === "High").length;
    const pRk = filterRisk(pRkAll), pTk = filterRisk(pTkAll), pSv = filterRisk(pSvAll);
    const rkRows = pRk.map((x) => `<tr><td class="col-nowrap"><span class="pill ${x.Risk === "High" ? "danger" : "ok"}">${esc(x.Risk)}</span></td><td class="col-wrap"><strong>${esc(x.Name)}</strong></td><td class="muted col-wrap" title="${esc(x.Location)}">${esc(shortReg(x.Location))}</td><td><code class="path-code">${esc(x.Command)}</code></td></tr>`).join("");
    const tkRows = pTk.map((x) => `<tr><td class="col-nowrap"><span class="pill ${x.Risk === "High" ? "danger" : "ok"}">${esc(x.Risk)}</span></td><td class="col-wrap"><strong>${esc(x.Name)}</strong></td><td class="col-nowrap">${esc(x.State)}</td><td><code class="path-code">${esc(x.Action)}</code></td></tr>`).join("");
    const svRows = pSv.map((x) => `<tr><td class="col-nowrap"><span class="pill ${x.Risk === "High" ? "danger" : "ok"}">${esc(x.Risk)}</span></td><td class="col-wrap"><strong>${esc(x.Name)}</strong></td><td class="col-nowrap">${esc(x.State)}</td><td><code class="path-code">${esc(x.PathName)}</code></td></tr>`).join("");
    $("persistenceBox").innerHTML = `
      <div class="row-between" style="align-items:center;margin-bottom:4px">
        <div class="muted small">Chụp lúc ${esc(p.CapturedAtLocal)} trên ${esc(p.Computer)} · <strong style="color:${totalRisky > 0 ? "#ffa198" : "#7ee787"}">${totalRisky} mục rủi ro</strong> (tự đưa lên đầu bảng)</div>
        <label class="chk-inline small"><input type="checkbox" id="chkPersistRiskyOnly" ${persistOnlyRisky ? "checked" : ""}> Chỉ hiện mục rủi ro (${totalRisky})</label>
      </div>
      <div class="persist-grid">
        <div class="persist-sec"><h3>Thành viên Administrators (${pAdm.length})</h3><div class="chip-row">${pAdm.map((a) => `<span class="pill neutral">${esc(a)}</span>`).join("") || '<span class="muted">Không đọc được</span>'}</div></div>
        <div class="persist-sec"><h3>Startup Run / RunOnce (${pRk.length}/${pRkAll.length})</h3><div class="table-wrap" style="max-height:300px"><table class="data-table persist-table"><colgroup><col style="width:92px"><col style="width:185px"><col style="width:145px"><col></colgroup><thead><tr><th>Rủi ro</th><th>Tên</th><th>Khóa</th><th>Lệnh</th></tr></thead><tbody>${rkRows || '<tr><td colspan="4" class="muted">Trống</td></tr>'}</tbody></table></div></div>
        <div class="persist-sec"><h3>Scheduled Tasks ngoài Microsoft (${pTk.length}/${pTkAll.length})</h3><div class="table-wrap" style="max-height:300px"><table class="data-table persist-table"><colgroup><col style="width:92px"><col style="width:225px"><col style="width:105px"><col></colgroup><thead><tr><th>Rủi ro</th><th>Task</th><th>Trạng thái</th><th>Action</th></tr></thead><tbody>${tkRows || '<tr><td colspan="4" class="muted">Trống</td></tr>'}</tbody></table></div></div>
        <div class="persist-sec"><h3>Services ngoài System32 (${pSv.length}/${pSvAll.length})</h3><div class="table-wrap" style="max-height:320px"><table class="data-table persist-table"><colgroup><col style="width:92px"><col style="width:225px"><col style="width:105px"><col></colgroup><thead><tr><th>Rủi ro</th><th>Service</th><th>Trạng thái</th><th>Đường dẫn</th></tr></thead><tbody>${svRows || '<tr><td colspan="4" class="muted">Trống</td></tr>'}</tbody></table></div></div>
      </div>
    `;
    const chk = $("chkPersistRiskyOnly");
    if (chk) chk.addEventListener("change", () => { persistOnlyRisky = chk.checked; renderPersistenceTables(p); });
  }

  $("btnRunPersistence").addEventListener("click", async () => {
    const btn = $("btnRunPersistence");
    btn.disabled = true; btn.textContent = "Đang quét...";
    try {
      const r = await apiGet("/api/persistence");
      if (r.ok && r.persistence) renderPersistenceTables(r.persistence);
    } catch (err) {
      toast("Lỗi khi quét Persistence.", "err");
      console.warn("persistence error:", err);
    } finally { btn.disabled = false; btn.textContent = "Quét Persistence ngay"; }
  });

  // ---- Tab 3: Rules, Allowlist, Subscriptions, Queue, History ----
  async function loadRulesAndAllowlist() {
    const r = await apiGet("/api/rules");
    if (r.ok) {
      loadedRules = asArr(r.rules).filter((x) => x && x.id);
      loadedAllowlist = asArr(r.allowlist).filter((x) => x && x.contains);
      renderRulesTable();
      renderAllowlistTable();
    }
  }

  function renderRulesTable() {
    const q = ($("inpRuleSearch").value || "").trim().toLowerCase();
    const tb = $("tbodyRules");
    const list = loadedRules.filter((r) => !q || `${r.id} ${r.titleVi} ${r.technique} ${r.tactic}`.toLowerCase().includes(q));
    tb.innerHTML = "";
    list.forEach((r) => {
      const tr = document.createElement("tr");
      tr.innerHTML = `<td><input type="checkbox" ${r.enabled ? "checked" : ""}></td><td><code>${esc(r.id)}</code></td><td><span class="pill ${sevPill(r.level)}">${esc(r.level)}</span></td><td><strong>${esc(r.titleVi || r.title)}</strong><div class="muted small">${esc(r.tactic || "")} · ${esc(r.technique || "")}</div></td>`;
      tr.querySelector("input").addEventListener("change", async (ev) => {
        await apiPost("/api/rules/toggle", { ruleId: r.id, enabled: ev.target.checked });
        r.enabled = ev.target.checked;
        toast(`Rule ${r.id}: ${ev.target.checked ? "Đã bật" : "Đã tắt"}`);
      });
      tb.appendChild(tr);
    });
  }

  function renderAllowlistTable() {
    const tb = $("tbodyAllowlist");
    if (!loadedAllowlist.length) { tb.innerHTML = '<tr><td colspan="4" class="muted">Chưa có mục Allowlist nào.</td></tr>'; return; }
    tb.innerHTML = "";
    loadedAllowlist.forEach((a, idx) => {
      const tr = document.createElement("tr");
      tr.innerHTML = `<td><code>${esc(a.ruleId)}</code></td><td><code>${esc(a.contains)}</code></td><td class="muted">${esc(a.note || "")}</td><td><button type="button" class="btn btn-ghost btn-sm">Xóa</button></td>`;
      tr.querySelector("button").addEventListener("click", async () => {
        await apiPost("/api/allowlist/remove", { index: idx });
        toast("Đã xóa khỏi Allowlist.");
        loadRulesAndAllowlist();
      });
      tb.appendChild(tr);
    });
  }

  $("btnAddAllowlist").addEventListener("click", async () => {
    const contains = $("inpAlContains").value.trim();
    if (!contains) { toast("Nhập chuỗi cần bỏ qua trước.", "err"); return; }
    await apiPost("/api/allowlist/add", { ruleId: $("inpAlRule").value.trim() || "*", contains });
    $("inpAlContains").value = "";
    toast("Đã thêm vào Allowlist.");
    loadRulesAndAllowlist();
  });

  function renderSubscriptions(subs) {
    const tb = $("tbodySubs");
    tb.innerHTML = "";
    subs.forEach((s, idx) => {
      const tr = document.createElement("tr");
      tr.innerHTML = `<td class="col-nowrap"><input type="checkbox" class="sub-en" data-idx="${idx}" ${s.Enabled ? "checked" : ""}></td><td class="col-wrap"><strong>${esc(s.Channel)}</strong></td><td><input type="text" class="input input-sm sub-ids" data-idx="${idx}" value="${esc(asArr(s.EventIDs).join(", "))}"></td><td class="col-nowrap"><code>${s.Checkpoint || 0}</code></td><td class="col-nowrap"><button type="button" class="btn btn-ghost btn-sm btn-reset-ckpt" data-ch="${esc(s.Channel)}">Đặt 0</button></td>`;
      tb.appendChild(tr);
    });
    tb.querySelectorAll(".btn-reset-ckpt").forEach((b) => b.addEventListener("click", async (e) => {
      e.stopPropagation();
      await apiPost("/api/checkpoint/reset", { channel: b.dataset.ch });
      toast(`Đã đặt lại Checkpoint cho ${b.dataset.ch}`);
      refreshStatus();
    }));
  }

  function renderQueueTable(qItems, quarItems) {
    const tb = $("tbodyQueue");
    const all = [...qItems.map((x) => ({ ...x, Area: "Queue" })), ...quarItems.map((x) => ({ ...x, Area: "Quarantine" }))];
    if (!all.length) { tb.innerHTML = '<tr><td colspan="5" class="muted">Hàng chờ trống.</td></tr>'; return; }
    tb.innerHTML = "";
    all.forEach((item) => {
      const tr = document.createElement("tr");
      tr.innerHTML = `<td class="col-wrap"><span class="pill ${item.Area === "Quarantine" ? "danger" : "warn"}">${item.Area}</span> <span>${esc(item.FileName)}</span></td><td class="col-nowrap">${item.SizeKB}</td><td class="col-nowrap">${item.Attempt}</td><td class="muted col-wrap">${esc(item.LastError || "--")}</td><td class="col-nowrap"><button type="button" class="btn btn-ghost btn-sm btn-insp-zip">Xem</button> <button type="button" class="btn btn-ghost btn-sm btn-del-zip">Xóa</button></td>`;
      tr.querySelector(".btn-insp-zip").addEventListener("click", async (e) => {
        e.stopPropagation();
        const r = await apiPost("/api/queue/inspect", { area: item.Area, fileName: item.FileName });
        if (r.ok && r.summary) openDrawer(`Gói ZIP — ${item.FileName}`, `<pre class="pre-json">${esc(JSON.stringify(r.summary.Manifest, null, 2))}</pre><pre class="pre-json">${esc(asArr(r.summary.SampleLines).join("\n\n"))}</pre>`);
      });
      tr.querySelector(".btn-del-zip").addEventListener("click", async (e) => {
        e.stopPropagation();
        await apiPost("/api/queue/delete", { area: item.Area, fileName: item.FileName });
        refreshStatus();
      });
      tb.appendChild(tr);
    });
  }

  function renderHistoryTable(hist) {
    const tb = $("tbodyHistory");
    if (!hist.length) { tb.innerHTML = '<tr><td colspan="6" class="muted">Chưa có lượt đẩy ELK nào.</td></tr>'; return; }
    tb.innerHTML = hist.map((h) => `<tr><td class="col-nowrap">${esc(h.TimeLocal)}</td><td class="col-nowrap">${esc(h.Source)}</td><td class="col-nowrap">${h.Collected ?? 0}</td><td class="col-nowrap">${h.Uploaded ?? 0}</td><td class="col-nowrap">${h.Queued ?? 0}</td><td class="col-nowrap"><span class="pill ${Number(h.ExitCode) === 0 ? "ok" : "warn"}">${esc(h.ResultText)}</span></td></tr>`).join("");
  }

  function renderLiveLogs(logs) {
    $("liveLogList").innerHTML = logs.slice(-40).reverse().map((l) => `<div class="log-line ${esc(l.Level)}">[${esc(l.Time)}] [${esc(l.Level)}] ${esc(l.Message)}</div>`).join("");
  }

  // ---- Primary Scan Dispatcher (Single Clean Entry Point) ----
  async function runLiveScan(silent = false) {
    const chkRange = validateCustomRange();
    if (!chkRange.ok) {
      if ($("inpStartTime")) $("inpStartTime").focus();
      return;
    }
    const mySeq = ++scanSeq;
    const btn = $("btnRunPrimary");
    btn.disabled = true; btn.textContent = "Đang kiểm tra...";
    try {
      const payload = { hours: scanHours === "custom" ? 24 : scanHours };
      if (scanHours === "custom") {
        payload.startTime = chkRange.startIso;
        payload.endTime = chkRange.endIso;
      }
      const r = await apiPost("/api/scan", payload);
      if (mySeq !== scanSeq) return;
      if (r && r.ok && r.scan) {
        if (lastCaseMode !== "live") await loadCaseRecord("live");
        renderScan(r.scan);
        if (!silent) toast(`Kiểm tra xong: ${r.scan.TotalEvents} sự kiện`);
        refreshStatus();
      } else { toast((r && r.error) || "Kiểm tra thất bại", "err"); }
    } catch (err) {
      if (!silent) toast("Lỗi kết nối tới máy chủ WinLogCollector.", "err");
      console.warn("runLiveScan error:", err);
    } finally {
      btn.disabled = false;
      btn.textContent = sourceMode === "demo" ? "Chạy thử mẫu tấn công" : (sourceMode === "evtx" ? "Phân tích file .evtx" : "Bắt đầu kiểm tra");
    }
  }

  $("btnRunPrimary").addEventListener("click", async () => {
    if (sourceMode === "live") { await runLiveScan(false); return; }
    const mySeq = ++scanSeq;
    const btn = $("btnRunPrimary");
    btn.disabled = true; btn.textContent = "Đang phân tích...";
    try {
      if (sourceMode === "demo") {
        const r = await apiPost("/api/scan/demo", {});
        if (mySeq !== scanSeq) return;
        if (r && r.ok && r.scan) {
          await loadCaseRecord("demo");
          renderScan(r.scan);
          toast("Đã nạp kịch bản tấn công mẫu.");
          refreshStatus();
        }
      } else if (sourceMode === "evtx") {
        const p = $("inpEvtxPath").value.trim();
        if (!p) { toast("Hãy dán đường dẫn file hoặc thư mục .evtx trước.", "err"); return; }
        const r = await apiPost("/api/scan/evtx", { path: p });
        if (mySeq !== scanSeq) return;
        if (r && r.ok && r.scan) {
          if (lastCaseMode !== "live") await loadCaseRecord("live");
          renderScan(r.scan);
          toast(`Đã đọc ${r.scan.TotalEvents} sự kiện từ file .evtx.`);
          refreshStatus();
        } else { toast((r && r.error) || "Không đọc được file .evtx", "err"); }
      }
    } catch (err) {
      toast("Lỗi kết nối khi chạy phân tích.", "err");
      console.warn("btnRunPrimary error:", err);
    } finally {
      btn.disabled = false;
      btn.textContent = sourceMode === "demo" ? "Chạy thử mẫu tấn công" : (sourceMode === "evtx" ? "Phân tích file .evtx" : "Bắt đầu kiểm tra");
    }
  });

  async function refreshStatus() {
    try { const d = await apiGet("/api/status"); if (d.ok) renderStatus(d); } catch (err) { console.debug("refreshStatus:", err); }
  }

  $("btnRefreshAll").addEventListener("click", refreshStatus);
  $("btnElevateSide").addEventListener("click", async () => {
    const btn = $("btnElevateSide");
    btn.disabled = true;
    try {
      const r = await apiPost("/api/elevate");
      if (r && r.ok) {
        toast("Đang mở lại ngầm với quyền Admin — trang sẽ tự tải lại sau khi bạn bấm Yes ở UAC...");
        let tries = 0;
        const poll = setInterval(async () => {
          tries++;
          try {
            const st = await apiGet("/api/status");
            if (st && st.ok && st.isAdmin) { clearInterval(poll); location.reload(); return; }
          } catch (pollErr) { console.debug("waiting elevated server:", pollErr); }
          if (tries >= 32) { clearInterval(poll); location.reload(); }
        }, 500);
      } else {
        btn.disabled = false;
        toast((r && r.error) || "Đã hủy nâng quyền Admin", "err");
      }
    } catch (elevErr) {
      btn.disabled = false;
      toast("Không thể gửi yêu cầu nâng quyền Admin.", "err");
      console.warn("elevate error:", elevErr);
    }
  });
  $("btnShutdown").addEventListener("click", async () => { await apiPost("/api/shutdown"); toast("Đã tắt máy chủ WinLogCollector."); });

  // Settings Actions
  $("btnSaveAlerts").addEventListener("click", async () => {
    const r = await apiPost("/api/config/save", { Alerting: { Enabled: $("chkAlertEnabled").checked, MinSeverity: $("selAlertSeverity").value, BruteForceThreshold: parseInt($("inpBruteThreshold").value, 10) || 5, DiscordWebhookUrl: $("inpDiscordUrl").value, TelegramBotToken: $("inpTgToken").value, TelegramChatId: $("inpTgChatId").value } });
    toast(r.ok ? "Đã lưu cấu hình cảnh báo." : (r.error || "Lỗi lưu"), r.ok ? "ok" : "err");
    refreshStatus();
  });
  $("btnTestAlert").addEventListener("click", async () => { const r = await apiPost("/api/alert/test"); toast(r.detail || "Xong", r.ok ? "ok" : "err"); refreshStatus(); });

  $("btnToggleBrowserAuto").addEventListener("click", () => {
    if (browserAutoTimer) {
      clearInterval(browserAutoTimer); browserAutoTimer = null; nextAutoAt = null;
      $("btnToggleBrowserAuto").textContent = "Bật"; $("lblBrowserTimer").textContent = "Đang tắt";
      $("badgeAutoSide").textContent = "Tắt"; $("badgeAutoSide").className = "pill neutral";
    } else {
      const mins = parseInt($("selAutoMin").value, 10) || 3;
      nextAutoAt = Date.now() + mins * 60000;
      $("btnToggleBrowserAuto").textContent = "Dừng"; $("badgeAutoSide").textContent = `Mỗi ${mins}p`; $("badgeAutoSide").className = "pill ok";
      browserAutoTimer = setInterval(() => {
        const rem = Math.max(0, Math.round((nextAutoAt - Date.now()) / 1000));
        $("lblBrowserTimer").textContent = `Quét tiếp sau ${String(Math.floor(rem / 60)).padStart(2, "0")}:${String(rem % 60).padStart(2, "0")}`;
        if (rem <= 0) { nextAutoAt = Date.now() + mins * 60000; runLiveScan(true); }
      }, 1000);
    }
  });

  $("btnTaskRegister").addEventListener("click", async () => { const r = await apiPost("/api/task/register"); toast(r.ok ? "Đã đăng ký Task." : (r.error || "Cần quyền Admin"), r.ok ? "ok" : "err"); refreshStatus(); });
  $("btnTaskRun").addEventListener("click", async () => { const r = await apiPost("/api/task/run"); toast(r.ok ? "Đã chạy thử Task." : (r.error || "Lỗi"), r.ok ? "ok" : "err"); setTimeout(refreshStatus, 2500); });
  $("btnTaskRemove").addEventListener("click", async () => { const r = await apiPost("/api/task/unregister"); toast(r.message || "Đã gỡ Task.", r.ok ? "ok" : "err"); refreshStatus(); });

  document.querySelectorAll(".preset-btn").forEach((b) => b.addEventListener("click", async () => { await apiPost("/api/preset", { preset: b.dataset.preset }); toast(`Đã áp dụng mẫu ${b.textContent}`); refreshStatus(); }));
  $("btnSaveSubs").addEventListener("click", async () => {
    if (!stateData) return;
    const subs = asArr(stateData.subscriptions).map((s, idx) => ({
      Channel: s.Channel,
      Enabled: !!document.querySelector(`.sub-en[data-idx="${idx}"]`).checked,
      EventIDs: (document.querySelector(`.sub-ids[data-idx="${idx}"]`).value || "").split(",").map((x) => parseInt(x.trim(), 10)).filter((n) => !isNaN(n) && n >= 0)
    }));
    const r = await apiPost("/api/config/save", { Collection: { Subscriptions: subs } });
    toast(r.ok ? "Đã lưu danh sách kênh." : (r.error || "Lỗi"), r.ok ? "ok" : "err"); refreshStatus();
  });

  $("btnRevealKey").addEventListener("click", () => { const inp = $("inpElkApiKey"); inp.type = inp.type === "password" ? "text" : "password"; $("btnRevealKey").textContent = inp.type === "password" ? "Hiện" : "Ẩn"; });
  $("btnSyncEnvKey").addEventListener("click", async () => { const r = await apiPost("/api/config/sync-env"); toast(r.ok ? "Đã nạp API Key từ .env." : (r.error || "Lỗi"), r.ok ? "ok" : "err"); refreshStatus(); });
  $("btnGenApiKey").addEventListener("click", async () => { const r = await apiPost("/api/config/gen-key"); toast(r.ok ? "Đã tạo API Key mới." : "Lỗi", r.ok ? "ok" : "err"); refreshStatus(); });
  $("btnReloadCfg").addEventListener("click", async () => { const r = await apiPost("/api/config/reload"); toast(r.ok ? "Đã tải lại config.json." : "Lỗi", r.ok ? "ok" : "err"); refreshStatus(); });
  $("btnSaveElk").addEventListener("click", async () => {
    const epUrl = $("inpElkUrl").value.trim();
    const prevAllow = stateData && stateData.config && stateData.config.Remote ? stateData.config.Remote.AllowInsecureHttp : undefined;
    const allowHttp = /^http:\/\/(127\.0\.0\.1|localhost)(:|\/|$)/i.test(epUrl) ? true : (prevAllow !== undefined ? Boolean(prevAllow) : false);
    const r = await apiPost("/api/config/save", { Remote: { EndpointUrl: epUrl, User: $("inpElkUser").value, ApiKey: $("inpElkApiKey").value, TimeoutSeconds: parseInt($("inpElkTimeout").value, 10) || 15, AllowInsecureHttp: allowHttp }, Ui: { KibanaUrl: $("inpKibanaUrl").value } });
    toast(r.ok ? "Đã lưu cấu hình ELK." : (r.error || "Lỗi"), r.ok ? "ok" : "err"); refreshStatus();
  });
  $("btnTestTcp").addEventListener("click", async () => { const r = await apiPost("/api/elk/test-tcp"); toast(r.ok ? `TCP OK: ${r.endpoint}` : `TCP LỖI: ${r.endpoint}`, r.ok ? "ok" : "err"); refreshStatus(); });
  $("btnTestAuth").addEventListener("click", async () => { const r = await apiPost("/api/elk/test-auth"); toast(r.ok ? `API Key hợp lệ (HTTP ${r.statusCode})` : (r.error || "Lỗi Auth"), r.ok ? "ok" : "err"); refreshStatus(); });
  $("btnElkRunSetup").addEventListener("click", async () => { const r = await apiPost("/api/elk/setup"); toast(r.ok ? "Đã mở trình cài đặt ELK." : (r.error || "Lỗi"), r.ok ? "ok" : "err"); refreshStatus(); });
  $("btnRunElkCycle").addEventListener("click", async () => {
    const btn = $("btnRunElkCycle"); btn.disabled = true; btn.textContent = "Đang đẩy...";
    try { const r = await apiPost("/api/elk/cycle", { mode: "continuous" }); const res = r.result || {}; toast(`Xong chu kỳ ELK: Thu ${res.Collected ?? 0} · Gửi ${res.Uploaded ?? 0}`, r.ok ? "ok" : "err"); refreshStatus(); }
    finally { btn.disabled = false; btn.textContent = "Đẩy log ELK ngay"; }
  });
  $("btnRetryAllQueue").addEventListener("click", async () => { const r = await apiPost("/api/queue/retry-all"); const res = r.result || {}; toast(`Retry Queue: Gửi ${res.Sent ?? 0}, Lỗi ${res.Failed ?? 0}`, r.ok ? "ok" : "err"); refreshStatus(); });
  $("btnRestoreQuar").addEventListener("click", async () => { const r = await apiPost("/api/queue/restore", {}); toast(`Đã khôi phục ${r.count ?? 0} gói.`); refreshStatus(); });

  // Case Handoff & Report Auto-Save (await save safely before opening/downloading HTML)
  $("btnSaveCase").addEventListener("click", () => saveCaseRecord(false));
  $("btnResetCase").addEventListener("click", async () => {
    caseRecord = { analyst: "", disposition: "Open", notes: "", completedKeys: [], updatedAtLocal: "" };
    if ($("inpCaseAnalyst")) $("inpCaseAnalyst").value = "";
    if ($("selCaseDisposition")) $("selCaseDisposition").value = "Open";
    if ($("inpCaseNotes")) $("inpCaseNotes").value = "";
    if ($("lblCaseSaved")) $("lblCaseSaved").textContent = "";
    if (currentScan && currentScan.Verdict) renderActions(asArr(currentScan.Verdict.Actions));
    await saveCaseRecord(true);
    toast("Đã xóa trắng hồ sơ xử lý & bỏ chọn toàn bộ bước.");
  });
  ["btnOpenHtmlReport", "btnDlHtmlReport"].forEach((id) => {
    const el = $(id);
    if (el) {
      el.addEventListener("click", async (ev) => {
        ev.preventDefault();
        const href = el.getAttribute("href");
        const isBlank = el.getAttribute("target") === "_blank";
        // Open tab synchronously before async save to avoid browser popup blockers
        const win = isBlank ? window.open("about:blank", "_blank") : null;
        await saveCaseRecord(true);
        if (win) { win.location.href = href; }
        else { window.location.href = href; }
      });
    }
  });

  // Boot: load case record BEFORE status/scan so Playbook checkboxes never race on reload
  loadCaseRecord("live").then(() => refreshStatus()).then(() => { if (!currentScan) runLiveScan(true); });
})();

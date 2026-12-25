(function () {
  'use strict';

  const $ = (id) => document.getElementById(id);
  const TOKEN = new URLSearchParams(location.search).get('token') || (window.sidecar && window.sidecar.token) || '';

  const FAMILY_COLORS = {
    Gemini: '#60a5fa',
    Claude: '#f59e0b',
    OpenAI: '#34d399',
    Hunyuan: '#38bdf8',
    StepFun: '#fb7185',
    DeepSeek: '#818cf8',
    Qwen: '#c084fc',
    Other: '#94a3b8',
  };

  const PALETTE = [
    '#60a5fa', '#fb923c', '#34d399', '#c084fc', '#38bdf8',
    '#f472b6', '#facc15', '#818cf8', '#fb7185', '#94a3b8',
  ];

  const RANGE_LABELS = {
    today: '今日',
    '7d': '近 7 天',
    month: '本月',
    '30d': '近 30 天',
    '90d': '近 90 天',
    all: '全部历史',
  };

  const _qs = new URLSearchParams(location.search);
  let activeTab = ['overview', 'models', 'trends', 'settings'].includes(_qs.get('tab')) ? _qs.get('tab') : 'overview';
  let activeRange = ['today', '7d', 'month', '30d', '90d', 'all'].includes(_qs.get('range')) ? _qs.get('range') : 'today';
  let activeTool = ['all', 'antigravity', 'claude_code', 'codex', 'workbuddy'].includes(_qs.get('tool')) ? _qs.get('tool') : 'all';
  let modelSearch = '';
  let modelSort = 'total';
  let modelFamilyFilter = 'all';
  let expandedModel = null;
  let trendMetric = 'total';   // total | cost | calls
  let ovMetric = 'total';      // total | cost
  let focusModel = null;       // hover legend spotlight on stacked chart
  let dayDetail = null;
  let showPreview = false;

  let snap = null;
  let snap7d = null;
  let barPayload = null;
  let pollTimer = 0;

  const esc = (s) =>
    String(s == null ? '' : s)
      .replace(/&/g, '&amp;')
      .replace(/</g, '&lt;')
      .replace(/>/g, '&gt;')
      .replace(/"/g, '&quot;');

  const friendlyName = (m) => {
    const lbl = (m && (m.label || m.model)) || 'unknown';
    return lbl.toLowerCase() === 'unknown' ? '其他 / 未标注' : lbl;
  };

  const fmtTok = (n) => {
    n = Number(n) || 0;
    if (n >= 1e9) return (n / 1e9).toFixed(2) + 'B';
    if (n >= 1e6) return (n / 1e6).toFixed(n >= 1e8 ? 0 : 1) + 'M';
    if (n >= 1e3) return (n / 1e3).toFixed(n >= 1e5 ? 0 : 1) + 'K';
    return String(Math.round(n));
  };

  const fmtTokCn = (n) => {
    n = Number(n) || 0;
    if (n >= 1e8) return (n / 1e8).toFixed(2) + '亿';
    if (n >= 1e4) return (n / 1e4).toFixed(n >= 1e6 ? 0 : 1) + '万';
    return Math.round(n).toLocaleString();
  };

  const fmtUsd = (c) => {
    c = Number(c) || 0;
    if (c >= 1000) return '$' + Math.round(c).toLocaleString();
    if (c >= 0.01) return '$' + c.toFixed(2);
    if (c > 0) return '$' + c.toFixed(3);
    return '$0.00';
  };

  const fmtPct = (v, digits = 1) => (v == null ? '—' : (v * 100).toFixed(digits) + '%');

  function modelColor(m, idx) {
    if (typeof idx === 'number' && idx < PALETTE.length) return PALETTE[idx];
    const fam = m && m.family;
    if (fam && FAMILY_COLORS[fam]) return FAMILY_COLORS[fam];
    const key = String((m && m.model) || m || '');
    let h = 0;
    for (let i = 0; i < key.length; i++) h = (h * 31 + key.charCodeAt(i)) >>> 0;
    return PALETTE[h % PALETTE.length];
  }

  function showToast(msg, ms = 2500) {
    const el = $('toast-banner');
    el.textContent = msg;
    el.classList.remove('hidden');
    clearTimeout(el._t);
    el._t = setTimeout(() => el.classList.add('hidden'), ms);
  }

  async function apiGet(path) {
    const res = await fetch(path, { cache: 'no-store' });
    if (!res.ok) throw new Error(`HTTP ${res.status}`);
    return res.json();
  }

  async function apiPost(path, body) {
    const headers = { 'Content-Type': 'application/json' };
    if (TOKEN) headers['X-Sidecar-Token'] = TOKEN;
    const res = await fetch(path, {
      method: 'POST',
      headers,
      body: JSON.stringify(body || {}),
    });
    if (!res.ok) throw new Error(`HTTP ${res.status}`);
    return res.json();
  }

  // ---------------------------------------------------------------- Theme management
  function applyTheme(mode) {
    const t = mode === 'light' ? 'light' : 'dark';
    document.body.setAttribute('data-theme', t);
    document.body.classList.toggle('dark', t === 'dark');
    // Override preload.js inline fallback styles so dark/light theme stays crisp everywhere
    document.body.style.removeProperty('background');
    document.body.style.removeProperty('color');
    const ico = $('ico-theme');
    if (ico) {
      ico.innerHTML =
        t === 'dark'
          ? '<circle cx="10" cy="10" r="3.6"/><path d="M10 2.2v1.8M10 16v1.8M2.2 10H4M16 10h1.8M4.5 4.5l1.3 1.3M14.2 14.2l1.3 1.3M15.5 4.5l-1.3 1.3M5.8 14.2l-1.3 1.3" stroke-linecap="round"/>'
          : '<path d="M16.5 11.8A6.5 6.5 0 0 1 8.2 3.5a6.8 6.8 0 1 0 8.3 8.3Z"/>';
    }
    if (showPreview) renderPreview();
  }

  function initTheme() {
    const saved = localStorage.getItem('cb_theme');
    if (saved === 'light' || saved === 'dark') {
      applyTheme(saved);
      return;
    }
    // Default to obsidian dark; also supports URL ?theme=light for testing
    const qTheme = new URLSearchParams(location.search).get('theme');
    if (qTheme === 'light' || qTheme === 'dark') {
      applyTheme(qTheme);
      return;
    }
    applyTheme('dark');
  }

  // Sync with Antigravity host theme when embedded in AUX_PANE (unless user pinned a theme)
  window.addEventListener('message', (ev) => {
    if (ev.data && ev.data.type === 'theme-change' && !localStorage.getItem('cb_theme')) {
      const vars = (ev.data.payload && ev.data.payload.cssVariables) || {};
      const bg = vars['--background'] || vars['--vscode-editor-background'] || '';
      const m = bg.match(/#([0-9a-f]{6})/i);
      if (m) {
        const hex = m[1];
        const lum = 0.2126 * parseInt(hex.slice(0, 2), 16) + 0.7152 * parseInt(hex.slice(2, 4), 16) + 0.0722 * parseInt(hex.slice(4, 6), 16);
        applyTheme(lum < 128 ? 'dark' : 'light');
      }
    }
  });

  // ---------------------------------------------------------------- Tooltip
  function hideHover() {
    $('hover-card').classList.add('hidden');
  }

  function showHover(html, ev) {
    const hc = $('hover-card');
    hc.innerHTML = html;
    hc.classList.remove('hidden');
    const w = hc.offsetWidth || 220;
    const h = hc.offsetHeight || 96;
    let x = ev.clientX + 14;
    let y = ev.clientY - h - 10;
    if (x + w > window.innerWidth - 10) x = ev.clientX - w - 14;
    if (y < 10) y = ev.clientY + 14;
    hc.style.left = Math.max(8, x) + 'px';
    hc.style.top = Math.max(8, y) + 'px';
  }

  // ---------------------------------------------------------------- SVG Chart Builders
  function buildDonutSvg(models, totalTok) {
    const top = models.slice(0, 5);
    const restTok = models.slice(5).reduce((s, m) => s + (m.total || 0), 0);
    const restCost = models.slice(5).reduce((s, m) => s + (m.cost || 0), 0);
    const slices = top.map((m, i) => ({
      id: m.model,
      label: friendlyName(m),
      total: m.total || 0,
      cost: m.cost || 0,
      share: totalTok > 0 ? (m.total || 0) / totalTok : 0,
      color: PALETTE[i % PALETTE.length],
    }));
    if (restTok > 0) {
      slices.push({
        id: '__other__',
        label: `其他 ${models.length - 5} 个模型`,
        total: restTok,
        cost: restCost,
        share: totalTok > 0 ? restTok / totalTok : 0,
        color: '#64748b',
      });
    }

    const r = 60;
    const circ = 2 * Math.PI * r;
    const gap = slices.length > 1 ? 4 : 0;
    let offset = 0;

    const paths = slices
      .map((s, idx) => {
        const rawLen = s.share * circ;
        const dash = Math.max(2, rawLen - gap);
        const curOff = -offset;
        offset += rawLen;
        return `<circle class="donut-seg" data-didx="${idx}" cx="80" cy="80" r="${r}" fill="none" stroke="${s.color}" stroke-width="15" stroke-linecap="round" stroke-dasharray="${dash.toFixed(2)} ${(circ - dash).toFixed(2)}" stroke-dashoffset="${curOff.toFixed(2)}" transform="rotate(-90 80 80)"/>`;
      })
      .join('');

    const lead = slices[0];
    const centerPct = lead ? Math.round(lead.share * 100) + '%' : '0%';
    const centerLbl = lead ? lead.label : '暂无数据';

    const legend = slices
      .map(
        (s, idx) => `<div class="dleg-row" data-didx="${idx}" data-dmodel="${esc(s.id)}">
          <div class="dleg-l">
            <span class="dot" style="background:${s.color}"></span>
            <span class="dleg-name" title="${esc(s.label)}">${esc(s.label)}</span>
          </div>
          <div class="dleg-r">
            <span class="muted">${(s.share * 100).toFixed(1)}%</span>
            <span>${fmtTok(s.total)}</span>
          </div>
        </div>`
      )
      .join('');

    return {
      slices,
      html: `<div class="donut-layout">
        <div class="donut-box">
          <svg class="donut-svg" viewBox="0 0 160 160">
            <circle cx="80" cy="80" r="${r}" fill="none" stroke="var(--track)" stroke-width="15"/>
            ${paths}
          </svg>
          <div class="donut-center">
            <div class="donut-pct" id="donut-pct">${centerPct}</div>
            <div class="donut-lbl" id="donut-lbl">${esc(centerLbl)}</div>
          </div>
        </div>
        <div class="donut-legend">${legend || '<div class="muted">暂无模型调用记录</div>'}</div>
      </div>`,
    };
  }

  function weekBuckets(days) {
    const out = [];
    for (let i = 0; i < days.length; i += 7) {
      const slice = days.slice(i, i + 7);
      const agg = { date: slice[0].date, endDate: slice[slice.length - 1].date, total: 0, cost: 0, calls: 0, modelsMap: {} };
      for (const d of slice) {
        agg.total += d.total || 0;
        agg.cost += d.cost || 0;
        agg.calls += d.calls || 0;
        for (const m of d.models || []) {
          const cur = agg.modelsMap[m.model] || { model: m.model, label: friendlyName(m), family: m.family, total: 0, cost: 0, calls: 0 };
          cur.total += m.total || 0;
          cur.cost += m.cost || 0;
          cur.calls += m.calls || 0;
          agg.modelsMap[m.model] = cur;
        }
      }
      agg.models = Object.values(agg.modelsMap).sort((a, b) => b.total - a.total);
      out.push(agg);
    }
    return out;
  }

  function buildStackedSvg(days, topModels, metric, opts = {}) {
    const isWeekly = days.length > 62;
    const buckets = isWeekly ? weekBuckets(days) : days;
    const getVal = (o) => (metric === 'cost' ? o.cost || 0 : metric === 'calls' ? o.calls || 0 : o.total || 0);
    const fmtVal = (v) => (metric === 'cost' ? fmtUsd(v) : metric === 'calls' ? fmtTok(v) : fmtTok(v));

    const legendModels = topModels.slice(0, 6);
    const colorMap = {};
    legendModels.forEach((m, i) => {
      colorMap[m.model] = PALETTE[i % PALETTE.length];
    });

    const W = opts.width || 680;
    const H = opts.height || 205;
    const padL = 46;
    const padR = 14;
    const padT = 16;
    const padB = 26;
    const plotW = W - padL - padR;
    const plotH = H - padT - padB;

    const vals = buckets.map(getVal);
    const rawMax = Math.max(0, ...vals);
    const maxV = rawMax > 0 ? rawMax * 1.12 : 1;
    const nonZero = vals.filter((v) => v > 0);
    const avgV = nonZero.length ? nonZero.reduce((a, b) => a + b, 0) / nonZero.length : 0;

    // Grid lines + Y-axis labels
    const ticks = [0, 0.5, 1];
    const gridSvg = ticks
      .map((t) => {
        const y = padT + plotH * (1 - t);
        const lbl = t === 0 ? '0' : fmtVal(maxV * t);
        return `<line x1="${padL}" y1="${y.toFixed(1)}" x2="${W - padR}" y2="${y.toFixed(1)}" stroke="var(--grid-line)" stroke-dasharray="${t === 0 ? '' : '3 3'}"/>
                <text x="${padL - 8}" y="${(y + 3.5).toFixed(1)}" text-anchor="end" fill="var(--muted)" font-size="10" font-family="var(--font-mono)">${esc(lbl)}</text>`;
      })
      .join('');

    // Avg dashed line
    let avgSvg = '';
    if (avgV > 0) {
      const ay = padT + plotH * (1 - avgV / maxV);
      avgSvg = `<line x1="${padL}" y1="${ay.toFixed(1)}" x2="${W - padR}" y2="${ay.toFixed(1)}" stroke="var(--accent)" stroke-opacity="0.55" stroke-dasharray="4 4"/>
        <text x="${W - padR}" y="${(ay - 4).toFixed(1)}" text-anchor="end" fill="var(--accent)" font-size="9.5" font-family="var(--font-mono)">${isWeekly ? '周均' : '日均'} ${esc(fmtVal(avgV))}</text>`;
    }

    const n = Math.max(1, buckets.length);
    const slotW = plotW / n;
    const barW = Math.max(4, Math.min(34, slotW * 0.56));
    const xStep = n <= 8 ? 1 : Math.max(1, Math.ceil(n / 7));

    let colsSvg = '';
    let xLabelsSvg = '';

    buckets.forEach((b, idx) => {
      const cx = padL + idx * slotW + slotW / 2;
      const bx = cx - barW / 2;
      const models = (b.models || []).filter((m) => getVal(m) > 0);
      let yCur = padT + plotH;

      // Invisible hit zone for smooth hover/click
      colsSvg += `<g class="svg-bar-col" data-bidx="${idx}" style="cursor:pointer">
        <rect x="${(padL + idx * slotW).toFixed(1)}" y="${padT}" width="${slotW.toFixed(1)}" height="${plotH}" fill="transparent"/>`;

      models.forEach((m, mi) => {
        const v = getVal(m);
        const h = Math.max(2, (v / maxV) * plotH);
        const y0 = Math.max(padT, yCur - h);
        const segH = Math.max(1.5, yCur - y0);
        const col = colorMap[m.model] || '#64748b';
        const dimmed = focusModel && focusModel !== m.model;
        const rx = mi === models.length - 1 ? Math.min(4, barW / 2) : 0;
        colsSvg += `<rect x="${bx.toFixed(1)}" y="${y0.toFixed(1)}" width="${barW.toFixed(1)}" height="${segH.toFixed(1)}" rx="${rx}" fill="${col}" fill-opacity="${dimmed ? 0.16 : 0.92}"/>`;
        yCur = y0 - (models.length > 1 ? 0.8 : 0);
      });
      colsSvg += '</g>';

      if (idx === 0 || idx === n - 1 || idx % xStep === 0) {
        const lbl = b.is_today ? '今天' : b.date.slice(5);
        xLabelsSvg += `<text x="${cx.toFixed(1)}" y="${H - 6}" text-anchor="middle" fill="${b.is_today ? 'var(--accent)' : 'var(--muted)'}" font-size="10" font-family="var(--font-mono)" font-weight="${b.is_today ? '700' : '400'}">${esc(lbl)}</text>`;
      }
    });

    const svg = `<div class="svg-chart-wrap">
      <svg viewBox="0 0 ${W} ${H}">
        ${gridSvg}
        ${colsSvg}
        ${avgSvg}
        ${xLabelsSvg}
      </svg>
    </div>`;

    const legend = opts.showLegend
      ? `<div class="chart-legend-bar">${legendModels
          .map((m, i) => {
            const dim = focusModel && focusModel !== m.model ? 'dim' : '';
            return `<span class="cleg-item ${dim}" data-leg-model="${esc(m.model)}">
              <span class="cleg-swatch" style="background:${PALETTE[i % PALETTE.length]}"></span>
              <span>${esc(friendlyName(m))}</span>
              <span class="muted mono">${fmtVal(getVal(m))}</span>
            </span>`;
          })
          .join('')}</div>`
      : '';

    return { buckets, isWeekly, html: svg + legend, fmtVal, getVal };
  }

  function buildAreaSparkSvg(daily, color) {
    if (!daily || daily.length < 2) {
      return '<div class="muted" style="padding:18px 0;text-align:center;font-size:11.5px">该模型仅 1 天活跃记录</div>';
    }
    const pts = daily.slice(-30);
    const W = 420, H = 104, padL = 6, padR = 6, padT = 12, padB = 20;
    const pW = W - padL - padR, pH = H - padT - padB;
    const maxV = Math.max(1, ...pts.map((d) => d.total || 0));
    const coords = pts.map((d, i) => {
      const x = padL + (i / (pts.length - 1)) * pW;
      const y = padT + pH - ((d.total || 0) / maxV) * pH;
      return { x, y, d };
    });
    const lineD = coords.map((p, i) => `${i === 0 ? 'M' : 'L'}${p.x.toFixed(1)},${p.y.toFixed(1)}`).join(' ');
    const areaD = `${lineD} L${coords[coords.length - 1].x.toFixed(1)},${padT + pH} L${coords[0].x.toFixed(1)},${padT + pH} Z`;
    const gid = 'ag' + Math.random().toString(36).slice(2, 7);
    const dots = coords
      .map(
        (p) =>
          `<circle cx="${p.x.toFixed(1)}" cy="${p.y.toFixed(1)}" r="2.6" fill="${color}" stroke="var(--bg)" stroke-width="1.2"><title>${p.d.date}: ${fmtTok(p.d.total)} · ${fmtUsd(p.d.cost)} · ${p.d.calls}次</title></circle>`
      )
      .join('');

    return `<div class="svg-chart-wrap"><svg viewBox="0 0 ${W} ${H}">
      <defs>
        <linearGradient id="${gid}" x1="0" y1="0" x2="0" y2="1">
          <stop offset="0%" stop-color="${color}" stop-opacity="0.34"/>
          <stop offset="100%" stop-color="${color}" stop-opacity="0.02"/>
        </linearGradient>
      </defs>
      <path d="${areaD}" fill="url(#${gid})"/>
      <path d="${lineD}" fill="none" stroke="${color}" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/>
      ${dots}
      <text x="${padL}" y="${H - 4}" fill="var(--muted)" font-size="9.5" font-family="var(--font-mono)">${pts[0].date.slice(5)}</text>
      <text x="${W - padR}" y="${H - 4}" text-anchor="end" fill="var(--muted)" font-size="9.5" font-family="var(--font-mono)">${pts[pts.length - 1].date.slice(5)}</text>
    </svg></div>`;
  }

  // ---------------------------------------------------------------- Header & Controls
  function syncNav() {
    document.querySelectorAll('#range-seg button').forEach((b) => {
      b.classList.toggle('on', b.dataset.range === activeRange);
    });
    document.querySelectorAll('#tool-pills button').forEach((b) => {
      b.classList.toggle('on', b.dataset.tool === activeTool);
    });
    document.querySelectorAll('.nav-tab').forEach((b) => {
      b.classList.toggle('active', b.dataset.tab === activeTab);
    });
    ['overview', 'models', 'trends', 'settings'].forEach((t) => {
      $('panel-' + t).classList.toggle('hidden', activeTab !== t);
    });
    $('control-strip').classList.toggle('hidden', activeTab === 'settings');
  }

  function renderPreview() {
    const wrap = $('preview-wrap');
    wrap.classList.toggle('hidden', !showPreview);
    $('btn-toggle-preview').classList.toggle('on', showPreview);
    if (showPreview && barPayload && window.__codeburnBar) {
      window.__codeburnBar.renderInto($('bar-preview-host'), barPayload);
    }
  }

  function renderHeaderMeta() {
    if (!snap) return;
    const m = snap.meta || {};
    $('meta-text').textContent =
      m.backfill_state === 'running'
        ? `补算 ${m.backfill_done}/${m.backfill_total}`
        : `本地离线 · ${m.cached_files || 0} 文件`;
    $('models-count').textContent = String((snap.models || []).length);
  }

  // ---------------------------------------------------------------- Overview Tab
  function renderOverview() {
    if (!snap) return;
    const tot = snap.total || {};
    const quick = snap.quick || {};
    const models = snap.models || [];
    const tools = snap.tools || [];

    const totAll = Math.max(1, tot.total || 0);
    const pIn = ((tot.uncached_input || 0) / totAll) * 100;
    const pCw = ((tot.cache_write || 0) / totAll) * 100;
    const pCr = ((tot.cache_read || 0) / totAll) * 100;
    const pOut = ((tot.output || 0) / totAll) * 100;

    const costNote =
      tot.total > 0 && tot.priced_tokens === 0
        ? '未定价模型'
        : tot.priced_tokens < tot.total
          ? 'API 折算（含未定价项）'
          : '公开 API 标准价折算';

    const quickHtml = [
      ['today', '今日'],
      ['7d', '近 7 天'],
      ['month', '本月'],
    ]
      .map(([k, lbl]) => {
        const q = (quick[k] && quick[k].total) || {};
        return `<button type="button" class="quick-item ${activeRange === k ? 'on' : ''}" data-qrange="${k}">
          <div class="quick-k"><span>${lbl}</span><span class="mono">${(q.calls || 0).toLocaleString()}次</span></div>
          <div class="quick-v"><span>${fmtTok(q.total)}</span><span class="quick-c">${fmtUsd(q.cost)}</span></div>
        </button>`;
      })
      .join('');

    const donut = buildDonutSvg(models, tot.total || 0);

    // Trend chart in Overview: if viewing 'today', show last 7d trend so there's rich visual context
    const trendDays = activeRange === 'today' && snap7d ? snap7d.days : snap.days || [];
    const trendModels = activeRange === 'today' && snap7d ? snap7d.models : models;
    const trendTitle = activeRange === 'today' ? '近 7 天分模型趋势' : `${RANGE_LABELS[activeRange]}分模型趋势`;
    const stacked = buildStackedSvg(trendDays, trendModels, ovMetric, { width: 620, height: 190, showLegend: false });

    // Clean tools breakdown: highlight active tools, compact idle ones into a subtle footer note
    const usedTools = tools.filter((t) => t.total > 0);
    const idleTools = tools.filter((t) => t.total <= 0 && t.enabled);
    const maxT = Math.max(1, ...usedTools.map((x) => x.total));
    const toolRowsHtml =
      (usedTools.length
        ? usedTools
            .map((t) => {
              const w = Math.max(3, (t.total / maxT) * 100);
              const mainM = t.top_models && t.top_models[0] ? `${friendlyName(t.top_models[0])} ${fmtTok(t.top_models[0].total)}` : '';
              return `<div class="tool-row" data-pick-tool="${esc(t.tool)}">
                <div class="tool-row-top">
                  <div class="tool-row-l">
                    <span class="tool-bar-accent" style="background:${esc(t.color)}"></span>
                    <span class="tool-row-name">${esc(t.name)}</span>
                    ${activeTool === t.tool ? '<span class="tag" style="color:var(--accent)">筛选中</span>' : ''}
                  </div>
                  <div class="tool-row-r">
                    <strong>${fmtTok(t.total)}</strong>
                    <span class="c-cost">${fmtUsd(t.cost)}</span>
                  </div>
                </div>
                <div class="thin-track"><div class="thin-fill" style="width:${w.toFixed(1)}%;background:${esc(t.color)}"></div></div>
                <div class="tool-row-sub">
                  <span class="mono">${(t.calls || 0).toLocaleString()} 次 · 占比 ${fmtPct(t.token_share, 1)} · 命中 ${fmtPct(t.hit, 0)}</span>
                  <span>${esc(mainM)}</span>
                </div>
              </div>`;
            })
            .join('')
        : '<div class="muted" style="padding:18px 0;text-align:center">当前范围暂无工具调用记录</div>') +
      (idleTools.length
        ? `<div class="muted" style="margin-top:10px;padding-top:10px;border-top:1px solid var(--border);font-size:11.5px;display:flex;align-items:center;justify-content:space-between;gap:8px">
            <span>本期无调用</span>
            <span class="mono">${idleTools.map((t) => esc(t.name)).join(' · ')}</span>
          </div>`
        : '');

    // Top models clean precision table
    const topRows = models
      .slice(0, 8)
      .map((m, idx) => {
        const col = PALETTE[idx % PALETTE.length];
        const shareW = Math.max(3, (m.token_share || 0) * 100);
        const tBadges = (m.tools || [])
          .map((t) => `<span class="tag" style="color:${esc(t.color)}">${esc(t.short)}</span>`)
          .join(' ');
        return `<tr class="row-click" data-jump-model="${esc(m.model)}">
          <td class="mono muted">${idx + 1}</td>
          <td>
            <div class="model-cell">
              <span class="dot" style="background:${col}"></span>
              <div>
                <div class="model-name">${esc(friendlyName(m))}</div>
                <div class="model-id-sub">${esc(m.model)}</div>
              </div>
            </div>
          </td>
          <td>${tBadges}</td>
          <td>
            <div class="share-cell">
              <span class="share-bar"><i style="width:${shareW.toFixed(1)}%;background:${col}"></i></span>
              <span class="mono muted">${fmtPct(m.token_share, 1)}</span>
            </div>
          </td>
          <td class="num"><strong>${fmtTok(m.total)}</strong></td>
          <td class="num t2">${(m.calls || 0).toLocaleString()}</td>
          <td class="num c-cache">${fmtPct(m.hit, 0)}</td>
          <td class="num ${m.priced ? 'c-cost' : 'muted'}">${m.priced ? fmtUsd(m.cost) : '未定价'}</td>
        </tr>`;
      })
      .join('');

    $('panel-overview').innerHTML = `
      <div class="bento-hero">
        <div class="panel panel-hero">
          <div class="hero-top-row">
            <span class="panel-sub">${RANGE_LABELS[activeRange]}全局用量 · <span class="mono">${esc(snap.today)}</span></span>
            <span class="pill-badge cache">缓存命中 ${fmtPct(tot.hit, 1)}</span>
          </div>

          <div class="hero-numbers">
            <div class="hero-tok-wrap">
              <div class="hero-big">${fmtTok(tot.total)}</div>
              <div class="hero-meta-line">
                <span class="mono">${fmtTokCn(tot.total)} tokens</span>
                <span>·</span>
                <span class="mono">${(tot.calls || 0).toLocaleString()} 次调用</span>
                <span>·</span>
                <span class="mono">${models.length} 个模型</span>
              </div>
            </div>
            <div class="hero-cost-wrap">
              <div class="hero-cost">${fmtUsd(tot.cost)}</div>
              <div class="hero-cost-sub">${costNote}</div>
            </div>
          </div>

          <div>
            <div class="mix-track">
              ${pIn > 0 ? `<span class="mix-seg" style="width:${pIn.toFixed(2)}%;background:var(--c-in)" title="新增输入 ${pIn.toFixed(1)}%"></span>` : ''}
              ${pCw > 0 ? `<span class="mix-seg" style="width:${pCw.toFixed(2)}%;background:var(--c-cw)" title="缓存写入 ${pCw.toFixed(1)}%"></span>` : ''}
              ${pCr > 0 ? `<span class="mix-seg" style="width:${pCr.toFixed(2)}%;background:var(--c-cr)" title="缓存读取 ${pCr.toFixed(1)}%"></span>` : ''}
              ${pOut > 0 ? `<span class="mix-seg" style="width:${pOut.toFixed(2)}%;background:var(--c-out)" title="输出 ${pOut.toFixed(1)}%"></span>` : ''}
            </div>
            <div class="mix-legend">
              <div class="mix-cell"><span class="mix-cell-lbl"><i class="mix-dot" style="background:var(--c-in)"></i>新增输入</span><span class="mix-cell-val">${fmtTok(tot.uncached_input)}</span></div>
              <div class="mix-cell"><span class="mix-cell-lbl"><i class="mix-dot" style="background:var(--c-cw)"></i>缓存写入</span><span class="mix-cell-val">${fmtTok(tot.cache_write)}</span></div>
              <div class="mix-cell"><span class="mix-cell-lbl"><i class="mix-dot" style="background:var(--c-cr)"></i>缓存读取</span><span class="mix-cell-val">${fmtTok(tot.cache_read)}</span></div>
              <div class="mix-cell"><span class="mix-cell-lbl"><i class="mix-dot" style="background:var(--c-out)"></i>模型输出</span><span class="mix-cell-val">${fmtTok(tot.output)}</span></div>
            </div>
          </div>

          <div class="quick-strip">${quickHtml}</div>
        </div>

        <div class="panel">
          <div class="panel-hdr">
            <span class="panel-title">分模型占比</span>
            <span class="panel-sub">悬停查看明细</span>
          </div>
          ${donut.html}
        </div>
      </div>

      <div class="bento-mid">
        <div class="panel">
          <div class="panel-hdr">
            <span class="panel-title">${trendTitle}</span>
            <div class="segmented" style="padding:2px">
              <button type="button" class="${ovMetric === 'total' ? 'on' : ''}" data-ovm="total" style="padding:3px 8px;font-size:11px">Token</button>
              <button type="button" class="${ovMetric === 'cost' ? 'on' : ''}" data-ovm="cost" style="padding:3px 8px;font-size:11px">花费</button>
            </div>
          </div>
          ${stacked.html}
        </div>

        <div class="panel">
          <div class="panel-hdr">
            <span class="panel-title">按本地 AI 工具</span>
            <span class="panel-sub">点击过滤</span>
          </div>
          <div class="tool-rows">${toolRowsHtml}</div>
        </div>
      </div>

      <div class="panel">
        <div class="panel-hdr">
          <span class="panel-title">分模型核心排行 <span class="muted mono" style="font-weight:500">Top ${Math.min(8, models.length)} / ${models.length}</span></span>
          <button type="button" class="btn sm" id="btn-all-models">查看全部模型 →</button>
        </div>
        <div class="tbl-scroll">
          <table class="ptbl">
            <thead>
              <tr>
                <th style="width:28px">#</th>
                <th>模型</th>
                <th>工具</th>
                <th>占比</th>
                <th class="num">总 Token</th>
                <th class="num">调用</th>
                <th class="num">缓存命中</th>
                <th class="num">折算花费</th>
              </tr>
            </thead>
            <tbody>${topRows || '<tr><td colspan="8" class="muted" style="text-align:center;padding:24px">当前条件下暂无模型调用记录</td></tr>'}</tbody>
          </table>
        </div>
      </div>
    `;

    // Bind quick strip
    $('panel-overview').querySelectorAll('[data-qrange]').forEach((el) => {
      el.addEventListener('click', () => {
        activeRange = el.dataset.qrange;
        dayDetail = null;
        loadAll();
      });
    });

    // Bind donut interactive hover
    const dPct = $('donut-pct');
    const dLbl = $('donut-lbl');
    const lead = donut.slices[0];
    function setDonutFocus(idx) {
      const segs = $('panel-overview').querySelectorAll('.donut-seg');
      if (idx == null || !donut.slices[idx]) {
        segs.forEach((s) => { s.style.opacity = '1'; s.setAttribute('stroke-width', '15'); });
        if (dPct) dPct.textContent = lead ? Math.round(lead.share * 100) + '%' : '0%';
        if (dLbl) dLbl.textContent = lead ? lead.label : '暂无数据';
        return;
      }
      const s = donut.slices[idx];
      segs.forEach((el) => {
        const match = Number(el.dataset.didx) === idx;
        el.style.opacity = match ? '1' : '0.3';
        el.setAttribute('stroke-width', match ? '18' : '14');
      });
      if (dPct) dPct.textContent = (s.share * 100).toFixed(1) + '%';
      if (dLbl) dLbl.textContent = `${s.label} · ${fmtUsd(s.cost)}`;
    }
    $('panel-overview').querySelectorAll('[data-didx]').forEach((el) => {
      const idx = Number(el.dataset.didx);
      el.addEventListener('mouseenter', () => setDonutFocus(idx));
      el.addEventListener('mouseleave', () => setDonutFocus(null));
      el.addEventListener('click', () => {
        const m = donut.slices[idx] && donut.slices[idx].id;
        if (m && m !== '__other__') {
          expandedModel = m;
          activeTab = 'models';
          syncNav();
          renderActiveTab();
        }
      });
    });

    // Bind overview stacked bars tooltip & click
    $('panel-overview').querySelectorAll('[data-ovm]').forEach((b) => {
      b.addEventListener('click', () => {
        ovMetric = b.dataset.ovm;
        renderOverview();
      });
    });
    bindStackedCols($('panel-overview'), stacked);

    // Bind tool rows & model rows
    $('panel-overview').querySelectorAll('[data-pick-tool]').forEach((el) => {
      el.addEventListener('click', () => {
        const t = el.dataset.pickTool;
        activeTool = activeTool === t ? 'all' : t;
        dayDetail = null;
        loadAll();
      });
    });
    $('panel-overview').querySelectorAll('[data-jump-model]').forEach((tr) => {
      tr.addEventListener('click', () => {
        expandedModel = tr.dataset.jumpModel;
        activeTab = 'models';
        syncNav();
        renderActiveTab();
      });
    });
    const allBtn = $('btn-all-models');
    if (allBtn) {
      allBtn.addEventListener('click', () => {
        activeTab = 'models';
        syncNav();
        renderActiveTab();
      });
    }
  }

  function bindStackedCols(root, stacked) {
    root.querySelectorAll('.svg-bar-col').forEach((col) => {
      const idx = Number(col.dataset.bidx);
      const b = stacked.buckets[idx];
      if (!b) return;
      col.addEventListener('mousemove', (ev) => {
        const title = b.endDate ? `${b.date} ~ ${b.endDate}` : b.date;
        const rows = (b.models || [])
          .slice(0, 6)
          .map(
            (m) => `<div style="display:flex;justify-content:space-between;gap:12px;margin-top:3px">
              <span style="overflow:hidden;text-overflow:ellipsis;white-space:nowrap">${esc(friendlyName(m))}</span>
              <span class="mono">${stacked.fmtVal(stacked.getVal(m))}</span>
            </div>`
          )
          .join('');
        showHover(
          `<div style="display:flex;justify-content:space-between;gap:12px;padding-bottom:5px;border-bottom:1px solid var(--border)">
            <strong>${esc(title)}</strong>
            <span class="mono c-cost">${fmtTok(b.total)} · ${fmtUsd(b.cost)}</span>
          </div>${rows || '<div class="muted" style="margin-top:4px">无调用记录</div>'}
          ${!stacked.isWeekly ? '<div class="muted" style="margin-top:6px;font-size:10px">点击柱子查看当天完整明细</div>' : ''}`,
          ev
        );
      });
      col.addEventListener('mouseleave', hideHover);
      col.addEventListener('click', () => {
        if (!stacked.isWeekly && b.date) {
          activeTab = 'trends';
          syncNav();
          openDayDetail(b.date);
        }
      });
    });
  }

  // ---------------------------------------------------------------- Models Tab
  function renderModels() {
    if (!snap) return;
    const allModels = snap.models || [];
    const families = ['all', ...Array.from(new Set(allModels.map((m) => m.family)))];
    if (!families.includes(modelFamilyFilter)) modelFamilyFilter = 'all';

    // Family distribution strip
    const famMap = {};
    let famGrand = 0;
    for (const m of allModels) {
      const f = m.family || 'Other';
      if (!famMap[f]) famMap[f] = { family: f, total: 0, cost: 0, count: 0 };
      famMap[f].total += m.total || 0;
      famMap[f].cost += m.cost || 0;
      famMap[f].count += 1;
      famGrand += m.total || 0;
    }
    const famList = Object.values(famMap).sort((a, b) => b.total - a.total);
    const famTrack = famList
      .map((f) => {
        const pct = famGrand > 0 ? (f.total / famGrand) * 100 : 0;
        return `<span class="mix-seg" style="width:${pct.toFixed(2)}%;background:${FAMILY_COLORS[f.family] || '#94a3b8'}" title="${f.family} ${pct.toFixed(1)}%"></span>`;
      })
      .join('');
    const famBadges = famList
      .map(
        (f) => `<span class="mono" style="font-size:11.5px;display:inline-flex;align-items:center;gap:6px">
          <i class="dot" style="background:${FAMILY_COLORS[f.family] || '#94a3b8'}"></i>
          <span>${esc(f.family)}</span>
          <span class="muted">${famGrand > 0 ? ((f.total / famGrand) * 100).toFixed(1) : '0.0'}%</span>
          <span class="c-cost">${fmtUsd(f.cost)}</span>
        </span>`
      )
      .join('');

    let list = allModels.filter((m) => {
      if (modelFamilyFilter !== 'all' && m.family !== modelFamilyFilter) return false;
      if (modelSearch) {
        const q = modelSearch.toLowerCase();
        if (!m.model.toLowerCase().includes(q) && !friendlyName(m).toLowerCase().includes(q)) return false;
      }
      return true;
    });

    list = list.slice().sort((a, b) => {
      if (modelSort === 'cost') return (b.cost || 0) - (a.cost || 0);
      if (modelSort === 'calls') return (b.calls || 0) - (a.calls || 0);
      if (modelSort === 'output') return (b.output || 0) - (a.output || 0);
      if (modelSort === 'hit') return (b.hit || -1) - (a.hit || -1);
      return (b.total || 0) - (a.total || 0);
    });

    const famBtns = families
      .map(
        (f) =>
          `<button type="button" class="${modelFamilyFilter === f ? 'on' : ''}" data-fam="${esc(f)}">${f === 'all' ? '全部家族' : esc(f)}</button>`
      )
      .join('');

    const tbody = list
      .map((m, idx) => {
        const col = FAMILY_COLORS[m.family] || modelColor(m, idx);
        const shareW = Math.max(3, (m.token_share || 0) * 100);
        const isOpen = expandedModel === m.model;
        const tBadges = (m.tools || [])
          .map((t) => `<span class="tag" style="color:${esc(t.color)}">${esc(t.short)}</span>`)
          .join(' ');
        const unit = m.unit_price ? `$${m.unit_price.input}/$${m.unit_price.output}` : '未定价';

        let rowHtml = `<tr class="row-click" data-mrow="${esc(m.model)}">
          <td class="mono muted">${idx + 1}</td>
          <td>
            <div class="model-cell">
              <span class="dot" style="background:${col}"></span>
              <div>
                <div class="model-name">${esc(friendlyName(m))}</div>
                <div class="model-id-sub">${esc(m.model)}</div>
              </div>
            </div>
          </td>
          <td>${tBadges}</td>
          <td>
            <div class="share-cell">
              <span class="share-bar"><i style="width:${shareW.toFixed(1)}%;background:${col}"></i></span>
              <span class="mono muted">${fmtPct(m.token_share, 1)}</span>
            </div>
          </td>
          <td class="num"><strong>${fmtTok(m.total)}</strong></td>
          <td class="num t2">${fmtTok(m.output)}</td>
          <td class="num t2">${(m.calls || 0).toLocaleString()}</td>
          <td class="num c-cache">${fmtPct(m.hit, 0)}</td>
          <td class="num ${m.priced ? 'c-cost' : 'muted'}">${m.priced ? fmtUsd(m.cost) : '未定价'}</td>
          <td class="num muted">${isOpen ? '▴' : '▾'}</td>
        </tr>`;

        if (isOpen) {
          const toolTbl = (m.tools || [])
            .map(
              (t) => `<tr>
                <td><span class="dot" style="background:${esc(t.color)};display:inline-block;margin-right:6px"></span>${esc(t.name)}</td>
                <td class="num">${(t.calls || 0).toLocaleString()}</td>
                <td class="num">${fmtTok(t.total)}</td>
                <td class="num c-cache">${fmtPct(t.hit, 0)}</td>
                <td class="num c-cost">${fmtUsd(t.cost)}</td>
              </tr>`
            )
            .join('');

          rowHtml += `<tr class="detail-tr"><td colspan="10">
            <div class="detail-box">
              <div>
                <div class="panel-hdr" style="margin-bottom:8px">
                  <span class="panel-title">Token 构成与来源工具</span>
                  <span class="tag">${esc(unit)} / 1M</span>
                </div>
                <div class="mix-legend" style="margin-top:0;margin-bottom:10px">
                  <div class="mix-cell"><span class="mix-cell-lbl"><i class="mix-dot" style="background:var(--c-in)"></i>新增</span><span class="mix-cell-val">${fmtTok(m.uncached_input)}</span></div>
                  <div class="mix-cell"><span class="mix-cell-lbl"><i class="mix-dot" style="background:var(--c-cw)"></i>缓写</span><span class="mix-cell-val">${fmtTok(m.cache_write)}</span></div>
                  <div class="mix-cell"><span class="mix-cell-lbl"><i class="mix-dot" style="background:var(--c-cr)"></i>缓读</span><span class="mix-cell-val">${fmtTok(m.cache_read)}</span></div>
                  <div class="mix-cell"><span class="mix-cell-lbl"><i class="mix-dot" style="background:var(--c-out)"></i>输出</span><span class="mix-cell-val">${fmtTok(m.output)}</span></div>
                </div>
                <table class="ptbl" style="font-size:11.5px">
                  <thead><tr><th>来源工具</th><th class="num">调用</th><th class="num">Token</th><th class="num">命中</th><th class="num">花费</th></tr></thead>
                  <tbody>${toolTbl}</tbody>
                </table>
              </div>
              <div>
                <div class="panel-hdr" style="margin-bottom:4px">
                  <span class="panel-title">近 30 个活跃日消耗曲线</span>
                  <span class="panel-sub mono">${(m.daily || []).length} 天活跃</span>
                </div>
                ${buildAreaSparkSvg(m.daily || [], col)}
              </div>
            </div>
          </td></tr>`;
        }
        return rowHtml;
      })
      .join('');

    $('panel-models').innerHTML = `
      ${famList.length ? `<div class="panel" style="padding:14px 18px">
        <div class="panel-hdr" style="margin-bottom:8px">
          <span class="panel-title">模型家族分布</span>
          <span class="panel-sub">${RANGE_LABELS[activeRange]} · ${allModels.length} 个模型</span>
        </div>
        <div class="mix-track">${famTrack}</div>
        <div style="display:flex;flex-wrap:wrap;gap:10px 18px;margin-top:10px">${famBadges}</div>
      </div>` : ''}

      <div class="toolbar">
        <div class="search-box">
          <input id="model-search" type="text" placeholder="搜索模型名称或原始 ID…" value="${esc(modelSearch)}">
        </div>
        <div class="segmented">${famBtns}</div>
        <select id="model-sort" class="sel">
          <option value="total" ${modelSort === 'total' ? 'selected' : ''}>按总 Token 排序</option>
          <option value="cost" ${modelSort === 'cost' ? 'selected' : ''}>按折算花费排序</option>
          <option value="calls" ${modelSort === 'calls' ? 'selected' : ''}>按调用次数排序</option>
          <option value="output" ${modelSort === 'output' ? 'selected' : ''}>按输出 Token 排序</option>
          <option value="hit" ${modelSort === 'hit' ? 'selected' : ''}>按缓存命中率排序</option>
        </select>
        <button type="button" class="btn" id="btn-export-csv">导出 CSV</button>
        <button type="button" class="btn" id="btn-export-json">导出 JSON</button>
      </div>

      <div class="panel" style="padding:10px 16px">
        <div class="tbl-scroll">
          <table class="ptbl">
            <thead>
              <tr>
                <th style="width:28px">#</th>
                <th>模型</th>
                <th>工具</th>
                <th>占比</th>
                <th class="num">总 Token</th>
                <th class="num">输出</th>
                <th class="num">调用</th>
                <th class="num">命中率</th>
                <th class="num">折算花费</th>
                <th style="width:24px"></th>
              </tr>
            </thead>
            <tbody>${tbody || '<tr><td colspan="10" class="muted" style="text-align:center;padding:26px">没有匹配的模型记录</td></tr>'}</tbody>
          </table>
        </div>
      </div>
    `;

    const inp = $('model-search');
    inp.addEventListener('input', () => {
      modelSearch = inp.value.trim();
      renderModels();
      const again = $('model-search');
      if (again) {
        again.focus();
        again.setSelectionRange(again.value.length, again.value.length);
      }
    });
    $('model-sort').addEventListener('change', (e) => {
      modelSort = e.target.value;
      renderModels();
    });
    $('panel-models').querySelectorAll('[data-fam]').forEach((b) => {
      b.addEventListener('click', () => {
        modelFamilyFilter = b.dataset.fam;
        renderModels();
      });
    });
    $('panel-models').querySelectorAll('tr[data-mrow]').forEach((tr) => {
      tr.addEventListener('click', () => {
        const m = tr.dataset.mrow;
        expandedModel = expandedModel === m ? null : m;
        renderModels();
      });
    });
    $('btn-export-csv').addEventListener('click', () => {
      window.open(`/api/export?range=${encodeURIComponent(activeRange)}&tool=${encodeURIComponent(activeTool)}&format=csv`, '_blank');
    });
    $('btn-export-json').addEventListener('click', () => {
      window.open(`/api/export?range=${encodeURIComponent(activeRange)}&tool=${encodeURIComponent(activeTool)}&format=json`, '_blank');
    });
  }

  // ---------------------------------------------------------------- Trends & Heatmap Tab
  function renderDayDetailView() {
    const d = dayDetail;
    const tot = d.total || {};
    const mRows = (d.models || [])
      .map((m, idx) => {
        const col = PALETTE[idx % PALETTE.length];
        return `<tr>
          <td><div class="model-cell"><span class="dot" style="background:${col}"></span><div><div class="model-name">${esc(friendlyName(m))}</div><div class="model-id-sub">${esc(m.model)}</div></div></div></td>
          <td>${(m.tools || []).map((t) => `<span class="tag" style="color:${esc(t.color)}">${esc(t.short)}</span>`).join(' ')}</td>
          <td class="num">${(m.calls || 0).toLocaleString()}</td>
          <td class="num"><strong>${fmtTok(m.total)}</strong></td>
          <td class="num t2">${fmtTok(m.output)}</td>
          <td class="num c-cache">${fmtPct(m.hit, 0)}</td>
          <td class="num ${m.priced ? 'c-cost' : 'muted'}">${m.priced ? fmtUsd(m.cost) : '未定价'}</td>
        </tr>`;
      })
      .join('');

    const tRows = (d.tools || [])
      .filter((t) => t.total > 0)
      .map(
        (t) => `<tr>
          <td><span class="dot" style="background:${esc(t.color)};display:inline-block;margin-right:7px"></span><strong>${esc(t.name)}</strong></td>
          <td class="num">${(t.calls || 0).toLocaleString()}</td>
          <td class="num"><strong>${fmtTok(t.total)}</strong></td>
          <td class="num c-cache">${fmtPct(t.hit, 0)}</td>
          <td class="num c-cost">${fmtUsd(t.cost)}</td>
        </tr>`
      )
      .join('');

    $('panel-trends').innerHTML = `
      <div class="panel-hdr" style="margin-bottom:0">
        <button type="button" class="btn" id="btn-back-trends">← 返回趋势与热力图</button>
        <span class="panel-title mono">${esc(d.date)} 单日深度明细</span>
      </div>

      <div class="bento-2">
        <div class="panel panel-hero" style="gap:10px">
          <div class="hero-top-row">
            <span class="panel-sub mono">${esc(d.date)}</span>
            <span class="pill-badge cache">缓存命中 ${fmtPct(tot.hit, 1)}</span>
          </div>
          <div class="hero-numbers">
            <div class="hero-tok-wrap">
              <div class="hero-big" style="font-size:32px">${fmtTok(tot.total)}</div>
              <div class="hero-meta-line mono">${fmtTokCn(tot.total)} · ${(tot.calls || 0).toLocaleString()} 次调用</div>
            </div>
            <div class="hero-cost-wrap">
              <div class="hero-cost" style="font-size:26px">${fmtUsd(tot.cost)}</div>
            </div>
          </div>
        </div>

        <div class="panel">
          <div class="panel-hdr"><span class="panel-title">当日按工具拆解</span></div>
          <div class="tbl-scroll">
            <table class="ptbl">
              <thead><tr><th>工具</th><th class="num">调用</th><th class="num">Token</th><th class="num">命中</th><th class="num">花费</th></tr></thead>
              <tbody>${tRows || '<tr><td colspan="5" class="muted" style="text-align:center">当日无调用</td></tr>'}</tbody>
            </table>
          </div>
        </div>
      </div>

      <div class="panel">
        <div class="panel-hdr"><span class="panel-title">当日分模型明细</span></div>
        <div class="tbl-scroll">
          <table class="ptbl">
            <thead><tr><th>模型</th><th>工具</th><th class="num">调用</th><th class="num">总 Token</th><th class="num">输出</th><th class="num">命中</th><th class="num">花费</th></tr></thead>
            <tbody>${mRows || '<tr><td colspan="7" class="muted" style="text-align:center">当日无调用</td></tr>'}</tbody>
          </table>
        </div>
      </div>
    `;
    $('btn-back-trends').addEventListener('click', () => {
      dayDetail = null;
      renderTrends();
    });
  }

  async function openDayDetail(dateStr) {
    try {
      dayDetail = await apiGet(`/api/day?date=${encodeURIComponent(dateStr)}&tool=${encodeURIComponent(activeTool)}`);
      renderTrends();
    } catch (e) {
      showToast('加载单日明细失败：' + e.message);
    }
  }

  function buildHeatmap(heatmap, todayStr, metric) {
    const getVal = (o) => (metric === 'cost' ? o.cost || 0 : metric === 'calls' ? o.calls || 0 : o.total || 0);
    const hmMap = {};
    let peakDay = null;
    for (const h of heatmap || []) {
      hmMap[h.date] = h;
      if (!peakDay || getVal(h) > getVal(peakDay)) peakDay = h;
    }

    const todayD = new Date(todayStr + 'T12:00:00');
    const weeks = 32;
    const totalCells = weeks * 7;
    const endDow = (todayD.getDay() + 6) % 7; // Mon=0..Sun=6
    const startD = new Date(todayD);
    startD.setDate(todayD.getDate() - (totalCells - 1 - (6 - endDow)));

    // Calculate active streak ending today or yesterday
    let streak = 0;
    const chk = new Date(todayD);
    for (let i = 0; i < 365; i++) {
      const ds = chk.toISOString().slice(0, 10);
      if (hmMap[ds] && hmMap[ds].total > 0) {
        streak++;
      } else if (i > 0) {
        break;
      }
      chk.setDate(chk.getDate() - 1);
    }

    const vals = (heatmap || []).map(getVal).filter((v) => v > 0).sort((a, b) => a - b);
    const q = (p) => (vals.length ? vals[Math.min(vals.length - 1, Math.floor(vals.length * p))] : 0);
    const q1 = q(0.25), q2 = q(0.55), q3 = q(0.82);

    const monthLabels = [];
    let prevM = -1;
    const cells = [];

    for (let w = 0; w < weeks; w++) {
      const colDate = new Date(startD);
      colDate.setDate(startD.getDate() + w * 7);
      const m = colDate.getMonth();
      monthLabels.push(m !== prevM ? `${m + 1}月` : '');
      prevM = m;
    }

    for (let i = 0; i < totalCells; i++) {
      const cur = new Date(startD);
      cur.setDate(startD.getDate() + i);
      if (cur > todayD) {
        cells.push('<div class="hm-cell empty"></div>');
        continue;
      }
      const ds = cur.toISOString().slice(0, 10);
      const item = hmMap[ds];
      const v = item ? getVal(item) : 0;
      const lv = v <= 0 ? 0 : v <= q1 ? 1 : v <= q2 ? 2 : v <= q3 ? 3 : 4;
      cells.push(`<div class="hm-cell" data-lv="${lv}" data-hdate="${ds}"></div>`);
    }

    const monthHtml = monthLabels.map((m) => `<span>${m}</span>`).join('');
    return {
      hmMap,
      streak,
      peakDay,
      weeks,
      html: `<div class="hm-scroll"><div class="hm-outer">
        <div class="hm-months" style="grid-template-columns:repeat(${weeks},18px)">${monthHtml}</div>
        <div class="hm-dow"><span>一</span><span></span><span>三</span><span></span><span>五</span><span></span><span></span></div>
        <div class="hm-cells">${cells.join('')}</div>
      </div></div>
      <div class="hm-footer">
        <span>点击任意活跃格查看当日分模型明细</span>
        <span class="hm-scale">少 <i style="background:var(--hm-0)"></i><i style="background:var(--hm-1)"></i><i style="background:var(--hm-2)"></i><i style="background:var(--hm-3)"></i><i style="background:var(--hm-4)"></i> 多</span>
      </div>`,
    };
  }

  function renderTrends() {
    hideHover();
    if (!snap) return;
    if (dayDetail) {
      renderDayDetailView();
      return;
    }

    const days = activeRange === 'today' && snap7d ? snap7d.days : snap.days || [];
    const topModels = activeRange === 'today' && snap7d ? snap7d.models : snap.models || [];
    const stacked = buildStackedSvg(days, topModels, trendMetric, { width: 920, height: 220, showLegend: true });
    const hm = buildHeatmap(snap.heatmap || [], snap.today, trendMetric);

    const dailyRows = days
      .slice()
      .reverse()
      .filter((d) => d.total > 0 || d.is_today)
      .slice(0, 60)
      .map((d) => {
        const topM = d.models && d.models[0] ? friendlyName(d.models[0]) : '—';
        return `<tr class="row-click" data-ddate="${esc(d.date)}">
          <td class="mono">${d.is_today ? '<span class="c-accent" style="font-weight:700">今天</span>' : esc(d.date)}</td>
          <td class="num"><strong>${fmtTok(d.total)}</strong></td>
          <td class="num c-cost">${fmtUsd(d.cost)}</td>
          <td class="num t2">${(d.calls || 0).toLocaleString()}</td>
          <td class="num c-cache">${fmtPct(d.hit, 0)}</td>
          <td class="t2">${esc(topM)}</td>
        </tr>`;
      })
      .join('');

    $('panel-trends').innerHTML = `
      <div class="panel">
        <div class="panel-hdr">
          <span class="panel-title">分模型每日趋势 ${stacked.isWeekly ? '<span class="tag">按周合并</span>' : ''}</span>
          <div class="segmented" style="padding:2px">
            <button type="button" class="${trendMetric === 'total' ? 'on' : ''}" data-tm="total" style="padding:3px 9px;font-size:11.5px">Token</button>
            <button type="button" class="${trendMetric === 'cost' ? 'on' : ''}" data-tm="cost" style="padding:3px 9px;font-size:11.5px">花费</button>
            <button type="button" class="${trendMetric === 'calls' ? 'on' : ''}" data-tm="calls" style="padding:3px 9px;font-size:11.5px">调用</button>
          </div>
        </div>
        ${stacked.html}
      </div>

      <div class="panel">
        <div class="panel-hdr">
          <span class="panel-title">活跃度日历热力图（近 ${hm.weeks} 周）</span>
          <div class="hm-stats">
            <span>活跃 <b>${(snap.heatmap || []).length}</b> 天</span>
            <span>连续 <b>${hm.streak}</b> 天</span>
            ${hm.peakDay ? `<span>峰值 <b>${fmtTok(hm.peakDay.total)}</b> (${hm.peakDay.date.slice(5)})</span>` : ''}
          </div>
        </div>
        ${hm.html}
      </div>

      <div class="panel">
        <div class="panel-hdr">
          <span class="panel-title">每日用量账单</span>
          <span class="panel-sub">点击任意行下钻</span>
        </div>
        <div class="tbl-scroll">
          <table class="ptbl">
            <thead><tr><th>日期</th><th class="num">总 Token</th><th class="num">折算花费</th><th class="num">调用</th><th class="num">命中</th><th>主力模型</th></tr></thead>
            <tbody>${dailyRows || '<tr><td colspan="6" class="muted" style="text-align:center;padding:24px">暂无数据</td></tr>'}</tbody>
          </table>
        </div>
      </div>
    `;

    $('panel-trends').querySelectorAll('[data-tm]').forEach((b) => {
      b.addEventListener('click', () => {
        trendMetric = b.dataset.tm;
        renderTrends();
      });
    });

    // Legend spotlight
    $('panel-trends').querySelectorAll('[data-leg-model]').forEach((el) => {
      const m = el.dataset.legModel;
      el.addEventListener('click', () => {
        focusModel = focusModel === m ? null : m;
        renderTrends();
      });
    });

    bindStackedCols($('panel-trends'), stacked);

    $('panel-trends').querySelectorAll('.hm-cell[data-hdate]').forEach((cell) => {
      const ds = cell.dataset.hdate;
      const item = hm.hmMap[ds];
      cell.addEventListener('mousemove', (ev) => {
        if (!item) {
          showHover(`<div class="mono"><strong>${ds}</strong> · 无记录</div>`, ev);
          return;
        }
        const top = (item.top || []).map(([n, t]) => `<div style="display:flex;justify-content:space-between;gap:12px"><span>${esc(n === 'unknown' ? '其他/未标注' : n)}</span><span class="mono">${fmtTok(t)}</span></div>`).join('');
        showHover(
          `<div style="display:flex;justify-content:space-between;gap:12px;padding-bottom:4px;border-bottom:1px solid var(--border)"><strong>${ds}</strong><span class="mono c-cost">${fmtTok(item.total)} · ${fmtUsd(item.cost)}</span></div>
           <div style="margin-top:4px">${top}</div>`,
          ev
        );
      });
      cell.addEventListener('mouseleave', hideHover);
      cell.addEventListener('click', () => openDayDetail(ds));
    });

    $('panel-trends').querySelectorAll('tr[data-ddate]').forEach((tr) => {
      tr.addEventListener('click', () => openDayDetail(tr.dataset.ddate));
    });
  }

  // ---------------------------------------------------------------- Settings Tab
  function renderSettings() {
    if (!snap) return;
    const cfg = snap.config || {};
    const cdp = snap.cdp || {};
    const meta = snap.meta || {};
    const et = cfg.enabled_tools || {};
    const unpriced = (snap.models || []).filter((m) => !m.priced).map((m) => m.model);
    const webUrl = `http://127.0.0.1:${snap.port || 47829}/`;

    $('panel-settings').innerHTML = `
      <div class="bento-2">
        <div style="display:flex;flex-direction:column;gap:16px">
          <div class="panel">
            <div class="panel-hdr">
              <span class="panel-title">运行与缓存状态</span>
              <span class="pill-badge ${cdp.connected ? 'ok' : 'warn'}">${cdp.connected ? 'CDP 已连接 :' + cdp.port : '未连上调试端口'}</span>
            </div>
            <div class="set-desc" style="line-height:1.75;margin-bottom:12px">
              本地 Web 看板：<span class="mono t2">${esc(webUrl)}</span><br>
              本地 SQLite 缓存：<b>${meta.cached_files || 0}</b> 个文件 · 历史补算：<b>${meta.backfill_state === 'running' ? meta.backfill_done + '/' + meta.backfill_total : '已完成'}</b><br>
              ${cdp.error ? `<span class="c-accent">${esc(cdp.error)}</span>` : `输入框状态栏已注入：${esc(cdp.target_title || 'Antigravity')}`}
            </div>
            <div style="display:flex;gap:8px;flex-wrap:wrap">
              <button type="button" class="btn" id="btn-set-refresh">立即增量刷新</button>
              <button type="button" class="btn" id="btn-set-rebuild">重建本地缓存</button>
              <button type="button" class="btn" id="btn-copy-url">复制看板地址</button>
            </div>
          </div>

          <div class="panel">
            <div class="panel-hdr"><span class="panel-title">输入框上方全局状态栏</span></div>
            <div id="settings-bar-preview" style="margin-bottom:10px"></div>
            <div class="set-row">
              <div><div class="set-lbl">启用输入框上方状态栏</div><div class="set-desc">自动排在 agy-statusline 上方，互不冲突</div></div>
              <label class="switch"><input type="checkbox" id="cfg-bar-enabled" ${cfg.bar_enabled !== false ? 'checked' : ''}><span></span></label>
            </div>
            <div class="set-row">
              <div><div class="set-lbl">默认周期</div><div class="set-desc">点击状态栏左侧「🔥 今日」可随时循环切换</div></div>
              <select id="cfg-bar-period" class="sel">
                <option value="today" ${cfg.bar_period === 'today' ? 'selected' : ''}>今日</option>
                <option value="7d" ${cfg.bar_period === '7d' ? 'selected' : ''}>近 7 天</option>
                <option value="month" ${cfg.bar_period === 'month' ? 'selected' : ''}>本月</option>
              </select>
            </div>
            <div class="set-row">
              <div><div class="set-lbl">排版模式</div></div>
              <select id="cfg-bar-layout" class="sel">
                <option value="single" ${cfg.bar_layout === 'single' ? 'selected' : ''}>紧凑单行</option>
                <option value="double" ${cfg.bar_layout === 'double' ? 'selected' : ''}>完整双行</option>
              </select>
            </div>
            <div class="set-row">
              <div><div class="set-lbl">展示 Top 模型数</div></div>
              <select id="cfg-bar-top" class="sel">
                ${[1, 2, 3, 4, 5].map((n) => `<option value="${n}" ${cfg.bar_top_models === n ? 'selected' : ''}>Top ${n}</option>`).join('')}
              </select>
            </div>
            <div class="set-row">
              <div><div class="set-lbl">状态栏配色</div></div>
              <select id="cfg-bar-theme" class="sel">
                <option value="auto" ${cfg.bar_theme === 'auto' ? 'selected' : ''}>跟随宿主</option>
                <option value="amber" ${cfg.bar_theme === 'amber' ? 'selected' : ''}>琥珀火</option>
                <option value="catppuccin" ${cfg.bar_theme === 'catppuccin' ? 'selected' : ''}>Catppuccin</option>
                <option value="mono" ${cfg.bar_theme === 'mono' ? 'selected' : ''}>极简灰</option>
              </select>
            </div>
            <div class="set-row">
              <div><div class="set-lbl">显示工具简标（AGY / CC / CDX / WB）</div></div>
              <label class="switch"><input type="checkbox" id="cfg-bar-tools" ${cfg.bar_show_tools !== false ? 'checked' : ''}><span></span></label>
            </div>
            <div class="set-row">
              <div><div class="set-lbl">显示折算花费</div></div>
              <label class="switch"><input type="checkbox" id="cfg-bar-cost" ${cfg.bar_show_cost !== false ? 'checked' : ''}><span></span></label>
            </div>
            <div class="set-row">
              <div><div class="set-lbl">显示缓存命中率</div></div>
              <label class="switch"><input type="checkbox" id="cfg-bar-cache" ${cfg.bar_show_cache !== false ? 'checked' : ''}><span></span></label>
            </div>
          </div>
        </div>

        <div style="display:flex;flex-direction:column;gap:16px">
          <div class="panel">
            <div class="panel-hdr"><span class="panel-title">本地数据源开关</span></div>
            ${[
              ['antigravity', 'Antigravity', '~/.gemini/antigravity/brain/*/transcript.jsonl'],
              ['claude_code', 'Claude Code', '~/.claude/projects（主会话 + 子代理）'],
              ['codex', 'Codex', '~/.codex/sessions（.jsonl / .zst）+ archived_sessions'],
              ['workbuddy', 'WorkBuddy', '~/.workbuddy/projects（主会话 + 子代理）'],
            ]
              .map(
                ([k, name, desc]) => `<div class="set-row">
                  <div><div class="set-lbl">${name}</div><div class="set-desc mono">${desc}</div></div>
                  <label class="switch"><input type="checkbox" data-et="${k}" ${et[k] !== false ? 'checked' : ''}><span></span></label>
                </div>`
              )
              .join('')}
            <div class="set-row">
              <div><div class="set-lbl">恢复已删会话</div><div class="set-desc">从 state_5.sqlite 与 cc-switch.db 补齐</div></div>
              <label class="switch"><input type="checkbox" id="cfg-recover" ${cfg.recover_deleted !== false ? 'checked' : ''}><span></span></label>
            </div>
            <div class="set-row">
              <div><div class="set-lbl">历史补算范围</div></div>
              <select id="cfg-backfill-days" class="sel">
                ${[30, 90, 180, 365].map((d) => `<option value="${d}" ${cfg.backfill_days === d ? 'selected' : ''}>近 ${d} 天</option>`).join('')}
              </select>
            </div>
          </div>

          <div class="panel">
            <div class="panel-hdr">
              <span class="panel-title">自定义本地模型单价</span>
              ${unpriced.length ? `<button type="button" class="btn sm" id="btn-fill-unpriced">填入未定价 (${unpriced.length})</button>` : ''}
            </div>
            <div class="set-desc" style="margin-bottom:8px">单位：美元 / 百万 Token（input / output / cache_write / cache_read），纯本地保存立即重算。</div>
            <textarea id="cfg-pricing" class="code-area">${esc(JSON.stringify(cfg.custom_pricing || {}, null, 2))}</textarea>
            <div style="margin-top:10px;display:flex;justify-content:flex-end">
              <button type="button" class="btn primary" id="btn-save-pricing">保存自定义单价</button>
            </div>
          </div>
        </div>
      </div>
    `;

    if (barPayload && window.__codeburnBar) {
      window.__codeburnBar.renderInto($('settings-bar-preview'), barPayload);
    }

    async function patchCfg(patch) {
      try {
        await apiPost('/api/config', patch);
        showToast('已保存配置');
        await loadAll();
      } catch (e) {
        showToast('保存失败：' + e.message);
      }
    }

    $('cfg-bar-enabled').addEventListener('change', (e) => patchCfg({ bar_enabled: e.target.checked }));
    $('cfg-bar-period').addEventListener('change', (e) => patchCfg({ bar_period: e.target.value }));
    $('cfg-bar-layout').addEventListener('change', (e) => patchCfg({ bar_layout: e.target.value }));
    $('cfg-bar-top').addEventListener('change', (e) => patchCfg({ bar_top_models: Number(e.target.value) }));
    $('cfg-bar-theme').addEventListener('change', (e) => patchCfg({ bar_theme: e.target.value }));
    $('cfg-bar-tools').addEventListener('change', (e) => patchCfg({ bar_show_tools: e.target.checked }));
    $('cfg-bar-cost').addEventListener('change', (e) => patchCfg({ bar_show_cost: e.target.checked }));
    $('cfg-bar-cache').addEventListener('change', (e) => patchCfg({ bar_show_cache: e.target.checked }));
    $('cfg-recover').addEventListener('change', (e) => patchCfg({ recover_deleted: e.target.checked }));
    $('cfg-backfill-days').addEventListener('change', (e) => patchCfg({ backfill_days: Number(e.target.value) }));

    $('panel-settings').querySelectorAll('[data-et]').forEach((inp) => {
      inp.addEventListener('change', () => {
        const next = { ...(snap.config.enabled_tools || {}) };
        next[inp.dataset.et] = inp.checked;
        patchCfg({ enabled_tools: next });
      });
    });

    $('btn-set-refresh').addEventListener('click', async () => {
      showToast('正在增量刷新…');
      await apiPost('/api/refresh', { rebuild: false });
      await loadAll();
      showToast('刷新完成');
    });
    $('btn-set-rebuild').addEventListener('click', async () => {
      showToast('正在重建缓存…', 3500);
      await apiPost('/api/refresh', { rebuild: true });
      await loadAll();
      showToast('缓存已重建');
    });
    $('btn-copy-url').addEventListener('click', async () => {
      try {
        await navigator.clipboard.writeText(webUrl);
        showToast('已复制：' + webUrl);
      } catch (_) {
        showToast(webUrl);
      }
    });

    const fillBtn = $('btn-fill-unpriced');
    if (fillBtn) {
      fillBtn.addEventListener('click', () => {
        try {
          const cur = JSON.parse($('cfg-pricing').value || '{}');
          for (const m of unpriced) {
            if (!cur[m]) cur[m] = { input: 0, output: 0, cache_write: 0, cache_read: 0 };
          }
          $('cfg-pricing').value = JSON.stringify(cur, null, 2);
        } catch (e) {
          showToast('JSON 格式有误：' + e.message);
        }
      });
    }
    $('btn-save-pricing').addEventListener('click', async () => {
      try {
        const obj = JSON.parse($('cfg-pricing').value || '{}');
        await patchCfg({ custom_pricing: obj });
      } catch (e) {
        showToast('JSON 格式错误：' + e.message);
      }
    });
  }

  function renderActiveTab() {
    renderHeaderMeta();
    renderPreview();
    if (activeTab === 'overview') renderOverview();
    else if (activeTab === 'models') renderModels();
    else if (activeTab === 'trends') renderTrends();
    else if (activeTab === 'settings') renderSettings();
  }

  async function loadAll() {
    try {
      const reqs = [
        apiGet(`/api/snapshot?range=${encodeURIComponent(activeRange)}&tool=${encodeURIComponent(activeTool)}`),
        apiGet('/api/bar'),
      ];
      if (activeRange === 'today') {
        reqs.push(apiGet(`/api/snapshot?range=7d&tool=${encodeURIComponent(activeTool)}`));
      }
      const res = await Promise.all(reqs);
      snap = res[0];
      barPayload = res[1];
      if (activeRange === 'today') snap7d = res[2];
      syncNav();
      renderActiveTab();
    } catch (e) {
      showToast('连接本地服务失败：' + e.message);
    }
  }

  // Global bindings
  document.querySelectorAll('#range-seg button').forEach((b) => {
    b.addEventListener('click', () => {
      activeRange = b.dataset.range;
      dayDetail = null;
      loadAll();
    });
  });
  document.querySelectorAll('#tool-pills button').forEach((b) => {
    b.addEventListener('click', () => {
      activeTool = b.dataset.tool;
      dayDetail = null;
      loadAll();
    });
  });
  document.querySelectorAll('.nav-tab').forEach((b) => {
    b.addEventListener('click', () => {
      activeTab = b.dataset.tab;
      syncNav();
      renderActiveTab();
    });
  });
  $('btn-toggle-preview').addEventListener('click', () => {
    showPreview = !showPreview;
    renderPreview();
  });
  $('btn-theme').addEventListener('click', () => {
    const next = document.body.getAttribute('data-theme') === 'dark' ? 'light' : 'dark';
    localStorage.setItem('cb_theme', next);
    applyTheme(next);
  });
  $('btn-refresh').addEventListener('click', async () => {
    const btn = $('btn-refresh');
    btn.classList.add('spin');
    try {
      await apiPost('/api/refresh', { rebuild: false });
      await loadAll();
      showToast('已刷新本地统计');
    } catch (e) {
      showToast('刷新失败：' + e.message);
    } finally {
      setTimeout(() => btn.classList.remove('spin'), 400);
    }
  });

  function startPolling() {
    if (pollTimer) clearInterval(pollTimer);
    pollTimer = setInterval(() => {
      if (document.hidden || activeTab === 'settings') return;
      loadAll();
    }, 15000);
  }

  document.addEventListener('visibilitychange', () => {
    if (!document.hidden) loadAll();
  });

  initTheme();
  syncNav();
  loadAll().then(startPolling);
})();

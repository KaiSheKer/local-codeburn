// Global multi-tool CodeBurn statusbar injected above Antigravity chat inputs.
// Coexists cleanly with agy-statusline: always mounts BEFORE .agy-statusline-bar if present
// so agy-statusline's `box.previousElementSibling` check never conflicts.
// Uses signature-gated incremental updates + lightweight 1.5s interval (no full-tree MutationObserver).
(function () {
  'use strict';
  if (window.__codeburnBar) {
    try { window.__codeburnBar.destroy(); } catch (_) {}
  }

  const VER = window.__codeburnBarVersion || 'local';
  const BAR_CLS = 'cb-global-bar';
  const TIP_CLS = 'cb-global-tip';
  const STYLE_ID = 'cb-global-bar-style';
  const INPUT_SEL = '[data-testid="agent-input-box"]';
  const FLOATING_SEL = '[data-testid="aux-pane-floating-composer"]';
  const AGY_BAR_CLS = 'agy-statusline-bar';

  const PERIOD_ORDER = ['today', '7d', 'month'];
  const PERIOD_LABEL = { today: '今日', '7d': '7天', month: '本月' };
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

  let state = null;
  let stateSig = '';
  let pendingAction = null;
  let tickTimer = 0;

  const fmtTok = (n) => {
    n = Number(n) || 0;
    if (n >= 1e9) return (n / 1e9).toFixed(2) + 'B';
    if (n >= 1e6) return (n / 1e6).toFixed(n >= 1e8 ? 0 : 1) + 'M';
    if (n >= 1e3) return (n / 1e3).toFixed(n >= 1e5 ? 0 : 1) + 'K';
    return String(Math.round(n));
  };

  const fmtUsd = (c) => {
    c = Number(c) || 0;
    if (c >= 1000) return '$' + Math.round(c).toLocaleString();
    if (c >= 0.01) return '$' + c.toFixed(2);
    if (c > 0) return '$' + c.toFixed(3);
    return '$0.00';
  };

  const esc = (s) =>
    String(s == null ? '' : s)
      .replace(/&/g, '&amp;')
      .replace(/</g, '&lt;')
      .replace(/>/g, '&gt;')
      .replace(/"/g, '&quot;');

  const isDark = () => {
    const html = document.documentElement;
    if (html.classList.contains('dark') || (document.body && document.body.classList.contains('dark'))) return true;
    const bg = getComputedStyle(document.body || html).backgroundColor || '';
    const m = bg.match(/rgba?\((\d+),\s*(\d+),\s*(\d+)/);
    if (m) {
      const lum = 0.2126 * +m[1] + 0.7152 * +m[2] + 0.0722 * +m[3];
      return lum < 128;
    }
    return window.matchMedia && window.matchMedia('(prefers-color-scheme: dark)').matches;
  };

  const CSS = `
.${BAR_CLS} {
  --cb-bg: rgba(15, 23, 42, 0.045);
  --cb-border: rgba(15, 23, 42, 0.09);
  --cb-text: #1e293b;
  --cb-muted: #64748b;
  --cb-accent: #ea580c;
  --cb-pill-bg: rgba(234, 88, 12, 0.11);
  --cb-pill-hover: rgba(234, 88, 12, 0.19);
  --cb-chip-bg: rgba(15, 23, 42, 0.045);
  --cb-cost: #0f766e;
  --cb-cache: #0284c7;
  display: flex;
  flex-direction: column;
  gap: 3px;
  margin: 0 2px 4px 2px;
  padding: 4px 8px;
  border-radius: 8px;
  background: var(--cb-bg);
  border: 1px solid var(--cb-border);
  color: var(--cb-text);
  font-family: "Google Sans Code", "JetBrains Mono", ui-monospace, SFMono-Regular, Menlo, "PingFang SC", sans-serif;
  font-size: 11px;
  line-height: 1.45;
  user-select: none;
  box-sizing: border-box;
  width: calc(100% - 4px);
}
.${BAR_CLS}.dark {
  --cb-bg: rgba(255, 255, 255, 0.045);
  --cb-border: rgba(255, 255, 255, 0.09);
  --cb-text: #e2e8f0;
  --cb-muted: #94a3b8;
  --cb-accent: #fb923c;
  --cb-pill-bg: rgba(251, 146, 60, 0.14);
  --cb-pill-hover: rgba(251, 146, 60, 0.24);
  --cb-chip-bg: rgba(255, 255, 255, 0.055);
  --cb-cost: #34d399;
  --cb-cache: #38bdf8;
}
.${BAR_CLS}[data-theme="amber"] {
  --cb-bg: rgba(251, 146, 60, 0.08);
  --cb-border: rgba(251, 146, 60, 0.22);
}
.${BAR_CLS}[data-theme="mono"] {
  --cb-accent: var(--cb-text);
  --cb-cost: var(--cb-text);
  --cb-cache: var(--cb-muted);
  --cb-pill-bg: var(--cb-chip-bg);
}
.${BAR_CLS}[data-theme="catppuccin"].dark {
  --cb-bg: rgba(30, 30, 46, 0.85);
  --cb-border: rgba(180, 190, 254, 0.18);
  --cb-text: #cdd6f4;
  --cb-muted: #a6adc8;
  --cb-accent: #fab387;
  --cb-cost: #a6e3a1;
  --cb-cache: #89dceb;
}
.${BAR_CLS} .cb-row {
  display: flex;
  align-items: center;
  flex-wrap: wrap;
  gap: 5px 7px;
  min-width: 0;
}
.${BAR_CLS} .cb-period-btn {
  display: inline-flex;
  align-items: center;
  gap: 3px;
  padding: 1px 6px;
  border-radius: 999px;
  border: none;
  background: var(--cb-pill-bg);
  color: var(--cb-accent);
  font: inherit;
  font-weight: 600;
  cursor: pointer;
  transition: background 0.12s ease;
}
.${BAR_CLS} .cb-period-btn:hover {
  background: var(--cb-pill-hover);
}
.${BAR_CLS} .cb-total { font-weight: 600; color: var(--cb-text); }
.${BAR_CLS} .cb-cost { color: var(--cb-cost); font-weight: 600; }
.${BAR_CLS} .cb-cache { color: var(--cb-cache); }
.${BAR_CLS} .cb-sep { color: var(--cb-muted); opacity: 0.45; }
.${BAR_CLS} .cb-chip {
  display: inline-flex;
  align-items: center;
  gap: 4px;
  padding: 0 5px;
  border-radius: 5px;
  background: var(--cb-chip-bg);
  color: var(--cb-text);
  white-space: nowrap;
}
.${BAR_CLS} .cb-dot { width: 6px; height: 6px; border-radius: 50%; flex-shrink: 0; }
.${BAR_CLS} .cb-muted { color: var(--cb-muted); }
.${BAR_CLS} .cb-tools {
  display: inline-flex;
  align-items: center;
  gap: 5px;
  margin-left: auto;
  flex-wrap: wrap;
}
.${BAR_CLS} .cb-tool-tag {
  display: inline-flex;
  align-items: center;
  gap: 3px;
  color: var(--cb-muted);
  font-size: 10.5px;
}
.${BAR_CLS} .cb-tool-tag b { color: var(--cb-text); font-weight: 600; }
.${TIP_CLS} {
  position: fixed;
  z-index: 2147483647;
  pointer-events: none;
  min-width: 290px;
  max-width: 440px;
  padding: 10px 12px;
  border-radius: 10px;
  background: #ffffff;
  color: #0f172a;
  border: 1px solid rgba(15, 23, 42, 0.14);
  box-shadow: 0 12px 32px rgba(0, 0, 0, 0.16);
  font-family: "Google Sans Code", ui-monospace, SFMono-Regular, Menlo, "PingFang SC", sans-serif;
  font-size: 11px;
  line-height: 1.5;
  display: none;
}
.${TIP_CLS}.dark {
  background: #181a20;
  color: #e2e8f0;
  border-color: rgba(255, 255, 255, 0.14);
  box-shadow: 0 12px 32px rgba(0, 0, 0, 0.5);
}
.${TIP_CLS} .t-hdr {
  display: flex;
  justify-content: space-between;
  align-items: baseline;
  margin-bottom: 6px;
  padding-bottom: 5px;
  border-bottom: 1px solid rgba(128, 128, 128, 0.2);
  font-weight: 600;
}
.${TIP_CLS} .t-sec {
  margin-top: 7px;
  margin-bottom: 3px;
  font-size: 10px;
  text-transform: uppercase;
  letter-spacing: 0.04em;
  opacity: 0.65;
}
.${TIP_CLS} .t-row {
  display: grid;
  grid-template-columns: 1fr auto auto auto;
  gap: 8px;
  align-items: center;
  padding: 1.5px 0;
}
.${TIP_CLS} .t-name {
  display: flex;
  align-items: center;
  gap: 5px;
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}
.${TIP_CLS} .t-num { text-align: right; font-variant-numeric: tabular-nums; }
.${TIP_CLS} .t-sub { opacity: 0.68; font-size: 10px; }
`;

  function ensureStyle() {
    let st = document.getElementById(STYLE_ID);
    if (!st) {
      st = document.createElement('style');
      st.id = STYLE_ID;
      st.textContent = CSS;
      (document.head || document.documentElement).appendChild(st);
    }
  }

  let tipEl = null;
  function ensureTip() {
    if (!tipEl || !tipEl.isConnected) {
      tipEl = document.createElement('div');
      tipEl.className = TIP_CLS;
      tipEl.setAttribute('data-agy-no-i18n', '');
      document.body.appendChild(tipEl);
    }
    return tipEl;
  }

  function hideTip() {
    if (tipEl) tipEl.style.display = 'none';
  }

  function buildTipHtml(d, periodKey) {
    const p = d.periods && d.periods[periodKey];
    if (!p) return '';
    const tot = p.total || {};
    const hit = tot.hit != null ? Math.round(tot.hit * 100) + '%' : '—';
    const models = (p.models || []).slice(0, 8);
    const tools = p.tools || [];

    let html = `<div class="t-hdr"><span>🔥 CodeBurn 全局 · ${PERIOD_LABEL[periodKey] || periodKey}</span><span>${fmtTok(tot.total)} · ${fmtUsd(tot.cost)}</span></div>`;
    html += `<div class="t-sub">调用 ${(tot.calls || 0).toLocaleString()} 次 · 新增 ${fmtTok(tot.uncached_input)} · 缓写 ${fmtTok(tot.cache_write)} · 缓读 ${fmtTok(tot.cache_read)} (${hit}) · 输出 ${fmtTok(tot.output)}</div>`;

    if (models.length) {
      html += `<div class="t-sec">分模型明细 (Top ${models.length})</div>`;
      for (const m of models) {
        const col = FAMILY_COLORS[m.family] || FAMILY_COLORS.Other;
        const pct = Math.round((m.token_share || 0) * 1000) / 10;
        const src = (m.tools || []).join('/');
        html += `<div class="t-row">
          <span class="t-name"><span style="width:6px;height:6px;border-radius:50%;background:${col};display:inline-block;flex-shrink:0"></span>${esc(m.label)} <span class="t-sub">[${esc(src)}]</span></span>
          <span class="t-num">${fmtTok(m.total)}</span>
          <span class="t-num t-sub">${pct.toFixed(1)}%</span>
          <span class="t-num">${m.cost > 0 ? fmtUsd(m.cost) : '—'}</span>
        </div>`;
      }
    }

    if (tools.length) {
      html += `<div class="t-sec">按工具汇总</div>`;
      for (const t of tools) {
        html += `<div class="t-row">
          <span class="t-name"><span style="width:6px;height:6px;border-radius:50%;background:${esc(t.color)};display:inline-block;flex-shrink:0"></span>${esc(t.name)}</span>
          <span class="t-num">${fmtTok(t.total)}</span>
          <span class="t-num t-sub">${(t.calls || 0).toLocaleString()}次</span>
          <span class="t-num">${t.cost > 0 ? fmtUsd(t.cost) : '—'}</span>
        </div>`;
      }
    }

    html += `<div class="t-sub" style="margin-top:6px;padding-top:4px;border-top:1px solid rgba(128,128,128,0.18)">点击左侧「${PERIOD_LABEL[periodKey]}」切换周期 · 更新于 ${esc(d.updated_at || '')}</div>`;
    return html;
  }

  function showTipForBar(bar, ev) {
    if (!state) return;
    const opts = state.opts || {};
    const periodKey = opts.period || 'today';
    const tip = ensureTip();
    tip.classList.toggle('dark', isDark());
    tip.innerHTML = buildTipHtml(state, periodKey);
    tip.style.display = 'block';
    const rect = bar.getBoundingClientRect();
    const tw = tip.offsetWidth || 340;
    const th = tip.offsetHeight || 200;
    const left = Math.min(window.innerWidth - tw - 12, Math.max(12, ev.clientX - tw / 2));
    let top = rect.top - th - 8;
    if (top < 12) top = rect.bottom + 8;
    tip.style.left = left + 'px';
    tip.style.top = top + 'px';
  }

  function computeSig(d) {
    const opts = (d && d.opts) || {};
    const pk = opts.period || 'today';
    const p = (d && d.periods && d.periods[pk]) || {};
    const tot = p.total || {};
    const topModels = (p.models || []).slice(0, opts.top_models || 3).map((m) => `${m.model}:${m.total}:${Math.round((m.cost || 0) * 100)}`).join(',');
    const tools = (p.tools || []).map((t) => `${t.short}:${t.total}`).join(',');
    return `${pk}|${opts.enabled}|${opts.layout}|${opts.theme}|${opts.top_models}|${opts.show_tools}|${opts.show_cost}|${opts.show_cache}|${tot.total}|${Math.round((tot.cost || 0) * 100)}|${tot.calls}|${topModels}|${tools}`;
  }

  function renderBarContent(bar, d) {
    const opts = d.opts || {};
    const periodKey = opts.period || 'today';
    const p = (d.periods && d.periods[periodKey]) || {};
    const tot = p.total || {};
    const models = (p.models || []).slice(0, opts.top_models || 3);
    const tools = p.tools || [];
    const layout = opts.layout || 'single';
    const hit = tot.hit != null ? Math.round(tot.hit * 100) + '%' : '—';

    const periodBtnHtml = `<button type="button" class="cb-period-btn" title="点击切换统计周期（今日 / 7天 / 本月）">🔥 ${PERIOD_LABEL[periodKey] || periodKey}</button>`;
    const summaryParts = [periodBtnHtml, `<span class="cb-total">${fmtTok(tot.total)}</span>`];
    if (opts.show_cost !== false) {
      summaryParts.push(`<span class="cb-cost">${fmtUsd(tot.cost)}</span>`);
    }
    if (opts.show_cache !== false && tot.hit != null) {
      summaryParts.push(`<span class="cb-cache" title="全局缓存命中率">⚡${hit}</span>`);
    }

    const modelHtml = models
      .map((m) => {
        const col = FAMILY_COLORS[m.family] || FAMILY_COLORS.Other;
        const pct = Math.round((m.token_share || 0) * 100);
        const extra = layout === 'double' && m.cost > 0 ? ` <span class="cb-muted">${fmtUsd(m.cost)}</span>` : '';
        return `<span class="cb-chip"><span class="cb-dot" style="background:${col}"></span><span>${esc(m.label)}</span><span class="cb-muted">${fmtTok(m.total)} (${pct}%)</span>${extra}</span>`;
      })
      .join('');

    const toolsHtml =
      opts.show_tools !== false && tools.length
        ? `<span class="cb-tools">${tools
            .map(
              (t) =>
                `<span class="cb-tool-tag"><span class="cb-dot" style="background:${esc(t.color)}"></span><b>${esc(t.short)}</b> ${fmtTok(t.total)}</span>`
            )
            .join('')}</span>`
        : '';

    if (layout === 'double') {
      bar.innerHTML =
        `<div class="cb-row">${summaryParts.join('<span class="cb-sep">·</span>')}<span class="cb-muted">${(tot.calls || 0).toLocaleString()}次</span>${toolsHtml}</div>` +
        (modelHtml ? `<div class="cb-row">${modelHtml}</div>` : '');
    } else {
      bar.innerHTML = `<div class="cb-row">${summaryParts.join('')}${modelHtml ? '<span class="cb-sep">|</span>' + modelHtml : ''}${toolsHtml}</div>`;
    }

    const btn = bar.querySelector('.cb-period-btn');
    if (btn) {
      btn.addEventListener('click', (ev) => {
        ev.preventDefault();
        ev.stopPropagation();
        const curIdx = PERIOD_ORDER.indexOf(periodKey);
        const nextPeriod = PERIOD_ORDER[(curIdx + 1) % PERIOD_ORDER.length];
        if (state && state.opts) {
          state.opts.period = nextPeriod;
        }
        stateSig = computeSig(state);
        pendingAction = { bar_period: nextPeriod };
        mountAndRender(true);
      });
    }
  }

  function mountAndRender(force) {
    if (!document.body || !state) return;
    ensureStyle();
    const opts = state.opts || {};
    const enabled = opts.enabled !== false;
    const dark = isDark();
    const theme = opts.theme || 'auto';
    const renderKey = `${stateSig}|d:${dark ? 1 : 0}`;

    const boxes = Array.from(document.querySelectorAll(INPUT_SEL)).filter((box) => {
      if (box.closest(FLOATING_SEL)) {
        const parent = box.parentElement;
        if (parent) {
          const orphan = parent.querySelector(':scope > .' + BAR_CLS);
          if (orphan) orphan.remove();
        }
        return false;
      }
      return true;
    });

    for (const box of boxes) {
      const parent = box.parentElement;
      if (!parent) continue;
      let bar = parent.querySelector(':scope > .' + BAR_CLS);
      if (!enabled) {
        if (bar) bar.remove();
        continue;
      }
      if (!bar) {
        bar = document.createElement('div');
        bar.className = BAR_CLS;
        bar.setAttribute('data-agy-no-i18n', '');
        bar.addEventListener('mousemove', (ev) => showTipForBar(bar, ev));
        bar.addEventListener('mouseleave', hideTip);
      }
      // Keep .agy-statusline-bar as box.previousElementSibling if it exists
      const prev = box.previousElementSibling;
      const anchor = prev && prev.classList.contains(AGY_BAR_CLS) ? prev : box;
      if (bar.nextElementSibling !== anchor) {
        parent.insertBefore(bar, anchor);
      }
      if (!force && bar._renderKey === renderKey) {
        continue;
      }
      bar._renderKey = renderKey;
      bar.classList.toggle('dark', dark);
      bar.setAttribute('data-theme', theme);
      renderBarContent(bar, state);
    }
  }

  function startTimer() {
    if (!tickTimer) {
      tickTimer = window.setInterval(() => {
        try {
          if (state) mountAndRender(false);
        } catch (_) {}
      }, 1500);
    }
  }

  window.__codeburnBar = {
    v: VER,
    update(payload) {
      state = payload;
      stateSig = computeSig(payload);
      try {
        mountAndRender(false);
      } catch (_) {}
      startTimer();
    },
    renderInto(container, payload) {
      if (!container || !payload) return;
      ensureStyle();
      let bar = container.querySelector(':scope > .' + BAR_CLS);
      if (!bar) {
        bar = document.createElement('div');
        bar.className = BAR_CLS;
        bar.style.margin = '0';
        bar.style.width = '100%';
        container.replaceChildren(bar);
      }
      const opts = payload.opts || {};
      bar.classList.toggle('dark', isDark());
      bar.setAttribute('data-theme', opts.theme || 'auto');
      state = payload;
      stateSig = computeSig(payload);
      renderBarContent(bar, payload);
    },
    takeAction() {
      const a = pendingAction;
      pendingAction = null;
      return a;
    },
    destroy() {
      if (tickTimer) {
        window.clearInterval(tickTimer);
        tickTimer = 0;
      }
      hideTip();
      if (tipEl) tipEl.remove();
      document.querySelectorAll('.' + BAR_CLS).forEach((el) => el.remove());
      const st = document.getElementById(STYLE_ID);
      if (st) st.remove();
      delete window.__codeburnBar;
    },
  };

  startTimer();
})();

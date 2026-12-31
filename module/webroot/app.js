(() => {
  'use strict';

  const API_SH = '/data/adb/modules/hyper_trim/webui_api.sh';
  const HAS_KSU = typeof globalThis.ksu?.exec === 'function';
  const THEME_KEY = 'hypertrim_theme';
  const STATUS_CACHE_KEY = 'hypertrim_status_cache_v1';

  const SUGGEST_TRIM = new Set([
    'com.taobao.taobao',
    'com.xiaomi.market',
    'com.xiaomi.gamecenter.sdk.service',
    'com.miui.greenguard',
    'com.eg.android.AlipayGphone',
    'com.jingdong.app.mall',
    'com.xunmeng.pinduoduo',
    'com.sina.weibo',
    'com.ss.android.ugc.aweme',
    'com.miui.analytics',
  ]);

  const SUGGEST_KEEP = new Set([
    'com.tencent.mm',
    'com.tencent.mobileqq',
    'com.xiaomi.xmsf',
    'com.miui.home',
    'com.android.deskclock',
    'com.lbe.security.miui',
    'li.songe.gkd',
    'com.omarea.vtools',
    'com.sohu.inputmethod.sogou.xiaomi',
    'com.xiaomi.type',
    'com.baidu.input_mi',
    'com.tencent.wetype',
  ]);

  const state = {
    tab: 'overview',
    appSubtab: 'doze',
    status: null,
    doze: null,
    bg: null,
    dozeFilter: 'all',
    dozeSearch: '',
    bgFilter: 'all',
    bgSearch: '',
    appLabels: new Map(),
    logKind: 'run',
    theme: document.documentElement.dataset.theme || 'system',
  };

  // Edge-to-edge safe areas inside SukiSU / KSU WebView
  try {
    if (typeof globalThis.ksu?.enableEdgeToEdge === 'function') {
      globalThis.ksu.enableEdgeToEdge(true);
    } else if (typeof globalThis.ksu?.enableInsets === 'function') {
      globalThis.ksu.enableInsets(true);
    }
  } catch (_) {}

  // --- Theme switcher (system | light | dark) ---
  function applyTheme(mode) {
    const valid = mode === 'light' || mode === 'dark' ? mode : 'system';
    state.theme = valid;
    document.documentElement.dataset.theme = valid;
    try {
      localStorage.setItem(THEME_KEY, valid);
    } catch (_) {}
    for (const btn of document.querySelectorAll('#seg-theme .seg-btn')) {
      btn.classList.toggle('is-active', btn.dataset.theme === valid);
    }
  }

  // --- Mock data for local preview ---
  const mockStore = {
    config: {
      DOZE_TRIM: 1,
      DOZE_WATCH: 1,
      BG_RESTRICT: 1,
      AUTO_5G_FOLLOW_DATA: 1,
      DISABLE_SMART_DUAL_SIM: 1,
      IDLE_4G_MODE: 'off',
      SIM_DEBOUNCE_SEC: 3,
      WIFI_4G_DEBOUNCE_SEC: 10,
      STOP_PERFETTO: 1,
      STOP_MISIGHT: 1,
      DISABLE_WIFI_SCAN: 0,
      DISABLE_BLE_SCAN: 0,
      ENABLE_MGLRU: 0,
      MGLRU_MIN_TTL_MS: 1000,
    },
    trimmed: new Set([
      'com.taobao.taobao',
      'com.xiaomi.market',
      'com.xiaomi.gamecenter.sdk.service',
      'com.miui.greenguard',
      'com.eg.android.AlipayGphone',
    ]),
    bgRestricted: new Set(['com.taobao.taobao', 'com.jingdong.app.mall']),
    thirdParty: [
      'com.taobao.taobao',
      'com.eg.android.AlipayGphone',
      'com.jingdong.app.mall',
      'com.xunmeng.pinduoduo',
      'com.tencent.mm',
      'com.tencent.mobileqq',
      'com.dsharnessmobile.shell',
      'com.omarea.vtools',
      'li.songe.gkd',
    ],
    user: new Set([
      'com.tencent.mm',
      'com.tencent.mobileqq',
      'com.dsharnessmobile.shell',
      'com.miui.home',
      'com.android.deskclock',
      'com.xiaomi.xmsf',
      'com.omarea.vtools',
      'li.songe.gkd',
    ]),
    system: ['com.android.phone', 'com.android.systemui', 'com.xiaomi.joyose'],
    logs: {
      run: '[2026-12-27 00:45:12] [boot+120s] removed com.taobao.taobao\n[2026-12-27 00:45:12] [boot+120s] done (removed=5)\n[2026-12-27 00:45:13] [watcher] started pid=27288 targets=/data/system/users/0:y /data/system:y',
      sim: '[2026-12-27 00:45:13] [boot] slot=0 sub=2 (中国广电) STANDBY->4G mask 790528 -> 266240',
      telemetry: '[2026-12-27 00:45:13] [boot] perfetto: persist.traced.enable 1 -> 0',
    },
  };

  const mockLabels = {
    'com.taobao.taobao': '淘宝',
    'com.xiaomi.market': '应用商店',
    'com.xiaomi.gamecenter.sdk.service': '游戏服务',
    'com.miui.greenguard': '家人守护',
    'com.eg.android.AlipayGphone': '支付宝',
    'com.jingdong.app.mall': '京东',
    'com.xunmeng.pinduoduo': '拼多多',
    'com.tencent.mm': '微信',
    'com.tencent.mobileqq': 'QQ',
    'com.dsharnessmobile.shell': 'DeepCode',
    'com.miui.home': '系统桌面',
    'com.android.deskclock': '时钟',
    'com.xiaomi.xmsf': '小米服务框架',
    'com.omarea.vtools': 'Scene',
    'li.songe.gkd': 'GKD',
  };

  function mockStatus() {
    const idleBoth4g = mockStore.config.AUTO_5G_FOLLOW_DATA === 1 && mockStore.config.IDLE_4G_MODE !== 'off';
    const auto5g = mockStore.config.AUTO_5G_FOLLOW_DATA === 1;
    return {
      ok: true,
      module: {
        id: 'hyper_trim',
        name: 'HyperTrim',
        version: 'v2.3.5',
        versionCode: 235,
        enabled: true,
        updateJson: 'https://raw.githubusercontent.com/Ma6302/HyperTrim/main/update.json',
      },
      config: { ...mockStore.config },
      watcher: {
        running: true,
        pid: 27288,
        rssKb: 524,
        wifiWatchRunning: auto5g && mockStore.config.IDLE_4G_MODE === 'wifi_and_nodata',
        wifiWatchPid: auto5g && mockStore.config.IDLE_4G_MODE === 'wifi_and_nodata' ? 28102 : 0,
      },
      doze: {
        userCount: mockStore.user.size,
        trimmedCount: mockStore.trimmed.size,
        pendingCount: 0,
        systemCount: mockStore.system.length,
      },
      bg: {
        enabled: mockStore.config.BG_RESTRICT === 1,
        listCount: mockStore.bgRestricted.size,
        activeCount: mockStore.config.BG_RESTRICT === 1 ? mockStore.bgRestricted.size : 0,
        queryOk: true,
      },
      sim: {
        activeSub: '1',
        prefSub: '1',
        mobileData: '1',
        airplane: '0',
        wifiConnected: true,
        gsmNetworkType: idleBoth4g ? 'LTE,LTE' : (auto5g ? 'LTE,NR_SA' : 'NR_SA,NR_SA'),
        idleBoth4g,
        slots: [
          { subId: '2', slot: 0, name: '中国广电', mask: auto5g ? '266240' : '790528', orig: '790528', mode: auto5g ? '4G' : '5G', isData: false },
          { subId: '1', slot: 1, name: '中国移动', mask: idleBoth4g ? '381831' : '906119', orig: '906119', mode: idleBoth4g ? '4G' : '5G', isData: true },
        ],
        smartDual: {
          smart_dual_sim: mockStore.config.DISABLE_SMART_DUAL_SIM ? '0' : '1',
          dual_mobile_data: '0',
          application_dual_mobile_data: '0',
          vice_slot_volte_data_enabled: '0',
        },
      },
      telemetry: {
        tracedRunning: mockStore.config.STOP_PERFETTO === 0,
        tracedProp: String(mockStore.config.STOP_PERFETTO === 1 ? 0 : 1),
        misightSupported: true,
        misightRunning: mockStore.config.STOP_MISIGHT === 0,
        misightProp: String(mockStore.config.STOP_MISIGHT === 1 ? 0 : 1),
        wifiScanAlways: mockStore.config.DISABLE_WIFI_SCAN === 1 ? '0' : '1',
        bleScanAlways: mockStore.config.DISABLE_BLE_SCAN === 1 ? '0' : 'null',
      },
      mglru: {
        supported: true,
        enabled: mockStore.config.ENABLE_MGLRU === 1 ? '0x0003' : '0x0000',
        active: mockStore.config.ENABLE_MGLRU === 1,
        minTtlMs: mockStore.config.ENABLE_MGLRU === 1 ? String(mockStore.config.MGLRU_MIN_TTL_MS) : '0',
      },
      health: {
        dozeFuseActive: false,
        dozeFuseRemainSec: 0,
        misightFuseActive: false,
        misightFuseRemainSec: 0,
        coreCtlLocked: '',
      },
    };
  }

  function mockApi(args) {
    const [cmd, a1, a2] = args;
    if (cmd === 'status' || cmd === 'sync-now') return mockStatus();
    if (cmd === 'restore-sim') {
      mockStore.config.AUTO_5G_FOLLOW_DATA = 0;
      mockStore.config.DISABLE_SMART_DUAL_SIM = 0;
      return mockStatus();
    }
    if (cmd === 'restore-telemetry') {
      mockStore.config.STOP_PERFETTO = 0;
      mockStore.config.STOP_MISIGHT = 0;
      mockStore.config.DISABLE_WIFI_SCAN = 0;
      mockStore.config.DISABLE_BLE_SCAN = 0;
      mockStore.config.ENABLE_MGLRU = 0;
      return mockStatus();
    }
    if (cmd === 'set-config') {
      mockStore.config[a1] = a1 === 'IDLE_4G_MODE' ? a2 : Number(a2);
      return mockStatus();
    }
    if (cmd === 'doze-list') {
      const seen = Array.from(new Set([...mockStore.user, ...mockStore.trimmed])).sort();
      return {
        ok: true,
        user: Array.from(mockStore.user).sort(),
        trimmed: Array.from(mockStore.trimmed).sort(),
        seen,
        system: mockStore.system,
        protected: ['com.dsharnessmobile.shell'],
      };
    }
    if (cmd === 'doze-toggle') {
      if (a2 === 'trim') {
        mockStore.trimmed.add(a1);
        mockStore.user.delete(a1);
      } else {
        mockStore.trimmed.delete(a1);
        mockStore.user.add(a1);
      }
      return { ok: true, pkg: a1, action: a2 };
    }
    if (cmd === 'bg-list') {
      const apps = Array.from(new Set([...mockStore.thirdParty, ...mockStore.user, ...mockStore.trimmed, ...mockStore.bgRestricted])).sort();
      const restricted = Array.from(mockStore.bgRestricted).sort();
      return {
        ok: true,
        apps,
        thirdParty: [...mockStore.thirdParty].sort(),
        restricted,
        activeIgnored: mockStore.config.BG_RESTRICT === 1 ? restricted : [],
        queryOk: true,
        protected: ['com.dsharnessmobile.shell'],
      };
    }
    if (cmd === 'bg-toggle') {
      if (a2 === 'restrict') {
        mockStore.bgRestricted.add(a1);
        return { ok: true, pkg: a1, action: 'restrict', applied: mockStore.config.BG_RESTRICT === 1 };
      }
      mockStore.bgRestricted.delete(a1);
      return { ok: true, pkg: a1, action: 'restore', applied: false };
    }
    if (cmd === 'logs') return { ok: true, name: a1, content: mockStore.logs[a1] || '' };
    if (cmd === 'clear-logs') {
      mockStore.logs[a1] = '';
      return { ok: true, name: a1 };
    }
    return { ok: true };
  }

  function shQuote(s) {
    return `'${String(s).replace(/'/g, `'\\''`)}'`;
  }

  function ksuExec(command) {
    return new Promise((resolve, reject) => {
      const cbName = `__ht_cb_${Date.now()}_${Math.random().toString(36).slice(2, 8)}`;
      window[cbName] = (errno, stdout, stderr) => {
        delete window[cbName];
        resolve({ errno: Number(errno), stdout: String(stdout || ''), stderr: String(stderr || '') });
      };
      try {
        globalThis.ksu.exec(command, JSON.stringify({}), cbName);
      } catch (err) {
        delete window[cbName];
        reject(err);
      }
    });
  }

  async function apiCall(args) {
    if (!HAS_KSU) return mockApi(args);
    const cmd = `/system/bin/sh ${shQuote(API_SH)} ${args.map(shQuote).join(' ')}`;
    const res = await ksuExec(cmd);
    const out = res.stdout.trim();
    if (!out) throw new Error(res.stderr.trim() || `命令执行失败 (${res.errno})`);
    const data = JSON.parse(out);
    if (data && data.ok === false) {
      const err = new Error(data.error || '操作失败');
      err.configSaved = data.configSaved === true;
      throw err;
    }
    return data;
  }

  // Serialized config write queue so rapid clicks never race out of order
  let configQueue = Promise.resolve();
  function enqueueConfig(fn) {
    const next = configQueue.then(fn, fn);
    configQueue = next.catch(() => {});
    return next;
  }

  function resolveAppLabels(pkgs) {
    const missing = pkgs.filter((p) => !state.appLabels.has(p));
    if (missing.length === 0) return;

    if (!HAS_KSU) {
      for (const p of missing) {
        if (mockLabels[p]) state.appLabels.set(p, mockLabels[p]);
      }
      return;
    }

    if (typeof globalThis.ksu?.getPackagesInfo === 'function') {
      try {
        const raw = globalThis.ksu.getPackagesInfo(JSON.stringify(missing));
        const parsed = typeof raw === 'string' ? JSON.parse(raw) : raw;
        if (Array.isArray(parsed)) {
          for (const item of parsed) {
            const pkg = item?.packageName;
            const label = item?.appLabel || item?.label;
            if (pkg && label) state.appLabels.set(pkg, String(label));
          }
        }
      } catch (_) {}
    }
  }

  function formatFallbackName(pkg) {
    const parts = pkg.split('.');
    return parts[parts.length - 1] || pkg;
  }

  // --- Toast & Native Confirmation Dialog ---
  let toastTimer = null;
  function showToast(msg) {
    const el = document.getElementById('toast');
    el.textContent = msg;
    el.classList.remove('is-visible');
    void el.offsetWidth;
    el.classList.add('is-visible');
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => el.classList.remove('is-visible'), 2200);
  }

  function setBusy(el, busy) {
    if (!el) return;
    el.classList.toggle('is-busy', busy);
    el.disabled = busy;
    el.setAttribute('aria-busy', String(busy));
  }

  function replayEntryAnimation(el, className) {
    el.classList.remove(className);
    void el.offsetWidth;
    el.classList.add(className);
  }

  function confirmAction(title, desc, okText = '确认') {
    const dlg = document.getElementById('confirm-dialog');
    document.getElementById('confirm-title').textContent = title;
    document.getElementById('confirm-desc').textContent = desc;
    document.getElementById('confirm-ok-btn').textContent = okText;
    return new Promise((resolve) => {
      const onClose = () => {
        const val = dlg.returnValue;
        dlg.returnValue = '';
        resolve(val === 'confirm');
      };
      dlg.addEventListener('close', onClose, { once: true });
      dlg.showModal();
    });
  }

  if (!('closedBy' in HTMLDialogElement.prototype)) {
    const dlg = document.getElementById('confirm-dialog');
    const outside = (e) => {
      const r = dlg.getBoundingClientRect();
      return e.clientX < r.left || e.clientX > r.right || e.clientY < r.top || e.clientY > r.bottom;
    };
    let pressedOut = false;
    dlg.addEventListener('pointerdown', (e) => { pressedOut = outside(e); });
    dlg.addEventListener('pointerup', (e) => { if (pressedOut && outside(e)) dlg.close('cancel'); });
  }

  function finishBootReveal() {
    delete document.documentElement.dataset.booting;
  }

  function loadCachedStatus() {
    if (!HAS_KSU) return null;
    try {
      const raw = localStorage.getItem(STATUS_CACHE_KEY);
      if (!raw) return null;
      const parsed = JSON.parse(raw);
      return parsed && parsed.module && parsed.sim ? parsed : null;
    } catch (_) {
      return null;
    }
  }

  function saveCachedStatus(st) {
    if (!HAS_KSU || !st || !st.module) return;
    try {
      localStorage.setItem(STATUS_CACHE_KEY, JSON.stringify(st));
    } catch (_) {}
  }

  // --- Rendering ---
  function applyStatus(st, opts = {}) {
    if (!st || !st.module) return;
    state.status = st;
    if (!opts.fromCache) saveCachedStatus(st);
    renderOverview();
    renderTuning();
    finishBootReveal();
  }

  function renderOverview() {
    const st = state.status;
    if (!st) return;

    document.getElementById('header-version').textContent = st.module.version || 'v2.3.5';
    document.getElementById('about-version').textContent = `${st.module.version} (${st.module.versionCode})`;
    document.getElementById('preview-badge').hidden = HAS_KSU;
    document.getElementById('ov-gsm-net').textContent = st.sim.gsmNetworkType || '--';

    // Conditional health & fuse alert banner (hidden when everything is healthy)
    const health = st.health || {};
    const alerts = [];
    if (health.coreCtlLocked) {
      alerts.push(`检测到 core_ctl 节点被锁为只读（${health.coreCtlLocked}），可能由其他调优模块更新引入，易导致 PERFHAL 报错或核无法休眠。`);
    }
    if (health.dozeFuseActive) {
      const mins = Math.max(1, Math.ceil((Number(health.dozeFuseRemainSec) || 0) / 60));
      alerts.push(`Doze 防回写已触发熔断冷却（剩余约 ${mins} 分钟），点「立即全量同步」可重置。`);
    }
    if (health.misightFuseActive) {
      const mins = Math.max(1, Math.ceil((Number(health.misightFuseRemainSec) || 0) / 60));
      alerts.push(`MiSight 压制已触发熔断冷却（剩余约 ${mins} 分钟），点「立即全量同步」可重置。`);
    }
    const alertEl = document.getElementById('ov-health-alert');
    if (alerts.length > 0) {
      alertEl.textContent = alerts.join('\n');
      alertEl.hidden = false;
    } else {
      alertEl.textContent = '';
      alertEl.hidden = true;
    }

    const slots = st.sim.slots || [];
    document.getElementById('ov-rf-title').textContent = slots.length === 1 ? '单卡射频仪' : '双卡射频仪';
    const any5g = slots.some((s) => s.mode === '5G');
    document.getElementById('ov-rf-dot').classList.toggle('is-5g', any5g);

    const simList = document.getElementById('ov-sim-list');
    simList.textContent = '';
    if (slots.length === 0) {
      const empty = document.createElement('div');
      empty.className = 'empty-inline';
      empty.textContent = st.sim.airplane === '1' ? '飞行模式已开启' : '未检测到活跃 SIM 卡';
      simList.appendChild(empty);
    } else {
      for (const s of slots) {
        const item = document.createElement('div');
        item.className = 'sim-item';

        const info = document.createElement('div');
        info.className = 'sim-info';

        const head = document.createElement('div');
        head.className = 'sim-headline';

        const slotTag = document.createElement('span');
        slotTag.className = 'sim-slot-tag mono';
        slotTag.textContent = `SIM ${Number(s.slot) + 1}`;

        const nameEl = document.createElement('span');
        nameEl.className = 'sim-name';
        nameEl.textContent = s.name || `Sub ${s.subId}`;
        head.append(slotTag, nameEl);

        const roleLabel = st.sim.idleBoth4g
          ? '闲时省电'
          : (s.isData ? '主上网卡' : '副卡待机');
        const sub = document.createElement('div');
        sub.className = 'sim-sub mono';

        const mainMeta = document.createElement('span');
        mainMeta.textContent = `${roleLabel} · ${s.mask}`;
        sub.appendChild(mainMeta);

        if (s.orig && s.orig !== s.mask) {
          const origMeta = document.createElement('span');
          origMeta.className = 'sim-orig';
          origMeta.textContent = `(备份 ${s.orig})`;
          sub.appendChild(origMeta);
        }

        info.append(head, sub);

        const pill = document.createElement('span');
        pill.className = `signal-pill mono ${s.mode === '5G' ? 'is-5g' : 'is-4g'}`;
        pill.textContent = s.mode === '5G' ? '5G NR' : '4G LTE';

        item.append(info, pill);
        simList.appendChild(item);
      }
    }

    document.getElementById('ov-chip-wifi').textContent = st.sim.wifiConnected ? '已连接' : '未连接';
    document.getElementById('ov-chip-data').textContent = st.sim.mobileData === '1' ? '开启' : '关闭';
    const sd = st.sim.smartDual || {};
    const anySmartOn = Object.values(sd).some((v) => v === '1');
    document.getElementById('ov-chip-smart').textContent = anySmartOn ? '开启' : '已关';

    const wBadge = document.getElementById('ov-watcher-badge');
    const wSub = document.getElementById('ov-watcher-sub');
    if (st.watcher.running) {
      wBadge.textContent = `${st.watcher.rssKb} KB`;
      wBadge.className = 'status-badge is-ok mono';
      const wifiSuffix = st.watcher.wifiWatchRunning ? ` + ip monitor` : '';
      wSub.textContent = `inotifyd pid=${st.watcher.pid}${wifiSuffix}`;
    } else {
      wBadge.textContent = '未运行';
      wBadge.className = 'status-badge is-warn';
      wSub.textContent = '无启用中的实时监听项';
    }

    const dBadge = document.getElementById('ov-doze-badge');
    const dSub = document.getElementById('ov-doze-sub');
    dSub.textContent = `已精简 ${st.doze.trimmedCount} 项 · user 白名单 ${st.doze.userCount} 项`;
    if (health.dozeFuseActive) {
      dBadge.textContent = '熔断冷却';
      dBadge.className = 'status-badge is-warn';
    } else if (st.doze.pendingCount > 0) {
      dBadge.textContent = `待清理 ${st.doze.pendingCount}`;
      dBadge.className = 'status-badge is-warn';
    } else {
      dBadge.textContent = '洁净';
      dBadge.className = 'status-badge is-ok';
    }

    const bgInfo = st.bg || { enabled: Number(st.config?.BG_RESTRICT) === 1, listCount: 0, activeCount: 0, queryOk: true };
    const bgBadge = document.getElementById('ov-bg-badge');
    const bgSub = document.getElementById('ov-bg-sub');
    if (!bgInfo.enabled && bgInfo.activeCount > 0) {
      bgSub.textContent = `总开关已关，仍有 ${bgInfo.activeCount} 项 AppOps 备份待恢复`;
      bgBadge.textContent = '待恢复';
      bgBadge.className = 'status-badge is-warn';
    } else if (!bgInfo.enabled) {
      bgSub.textContent = bgInfo.listCount > 0
        ? `总开关已关（已保留 ${bgInfo.listCount} 项勾选）`
        : '总开关已关闭（AppOps 独立管控）';
      bgBadge.textContent = '已关闭';
      bgBadge.className = 'status-badge';
    } else if (bgInfo.listCount > 0 && (bgInfo.queryOk === false || bgInfo.activeCount == null)) {
      bgSub.textContent = `已勾选 ${bgInfo.listCount} 项 · AppOps 状态查询失败`;
      bgBadge.textContent = '查询失败';
      bgBadge.className = 'status-badge is-warn';
    } else if (bgInfo.listCount > 0) {
      bgSub.textContent = `已限制 ${bgInfo.activeCount}/${bgInfo.listCount} 项 · AppOps 独立管控`;
      bgBadge.textContent = `${bgInfo.activeCount} 项生效`;
      bgBadge.className = 'status-badge is-ok mono';
    } else {
      bgSub.textContent = '尚未勾选应用 · 可在「应用 → 后台限制」配置';
      bgBadge.textContent = '未配置';
      bgBadge.className = 'status-badge';
    }

    const tBadge = document.getElementById('ov-tele-badge');
    const tSub = document.getElementById('ov-tele-sub');
    const cfg = st.config || {};
    const pState = st.telemetry.tracedRunning ? '运行中' : '已停';
    const mState = !st.telemetry.misightSupported
      ? '无此服务'
      : (st.telemetry.misightRunning ? '运行中' : '已停');
    const scanOffParts = [];
    if (st.telemetry.wifiScanAlways === '0') scanOffParts.push('Wi-Fi');
    if (st.telemetry.bleScanAlways === '0') scanOffParts.push('BLE');
    const scanSuffix = scanOffParts.length > 0 ? ` · ${scanOffParts.join('/')}扫已关` : '';
    tSub.textContent = `Perfetto ${pState} · MiSight ${mState}${scanSuffix}`;

    const teleMismatch = (
      (Number(cfg.STOP_PERFETTO) === 1 && st.telemetry.tracedRunning) ||
      (Number(cfg.STOP_MISIGHT) === 1 && st.telemetry.misightSupported && st.telemetry.misightRunning) ||
      (Number(cfg.DISABLE_WIFI_SCAN) === 1 && st.telemetry.wifiScanAlways !== '0') ||
      (Number(cfg.DISABLE_BLE_SCAN) === 1 && st.telemetry.bleScanAlways !== '0') ||
      health.misightFuseActive
    );
    const anyTeleReduced = (
      !st.telemetry.tracedRunning ||
      (st.telemetry.misightSupported && !st.telemetry.misightRunning) ||
      st.telemetry.wifiScanAlways === '0' ||
      st.telemetry.bleScanAlways === '0'
    );
    if (teleMismatch) {
      tBadge.textContent = '需关注';
      tBadge.className = 'status-badge is-warn';
    } else if (anyTeleReduced) {
      tBadge.textContent = '已减负';
      tBadge.className = 'status-badge is-ok';
    } else {
      tBadge.textContent = '默认';
      tBadge.className = 'status-badge';
    }

    const mg = st.mglru || { supported: false, enabled: '', active: false, minTtlMs: '' };
    const mgBadge = document.getElementById('ov-mglru-badge');
    const mgSub = document.getElementById('ov-mglru-sub');
    if (mgBadge && mgSub) {
      if (!mg.supported) {
        mgSub.textContent = '当前内核未暴露 lru_gen 节点';
        mgBadge.textContent = '不支持';
        mgBadge.className = 'status-badge';
      } else if (mg.active) {
        mgSub.textContent = `enabled=${mg.enabled || 'y'} · min_ttl=${mg.minTtlMs || '0'}ms`;
        mgBadge.textContent = mg.enabled || '已启用';
        mgBadge.className = 'status-badge is-ok mono';
      } else if (Number(cfg.ENABLE_MGLRU) === 1) {
        mgSub.textContent = `配置已开但内核为 ${mg.enabled || '0x0000'}，点全量同步生效`;
        mgBadge.textContent = '待同步';
        mgBadge.className = 'status-badge is-warn';
      } else {
        mgSub.textContent = `传统 LRU（${mg.enabled || '0x0000'}）· 策略页可按需开启`;
        mgBadge.textContent = '默认';
        mgBadge.className = 'status-badge';
      }
    }
  }

  function renderTuning() {
    const st = state.status;
    if (!st) return;
    const cfg = st.config;

    for (const input of document.querySelectorAll('input[data-conf]')) {
      const k = input.dataset.conf;
      input.checked = Number(cfg[k]) === 1;
    }

    const misightToggle = document.getElementById('toggle-misight');
    const misightSub = document.getElementById('sub-misight');
    if (!st.telemetry.misightSupported) {
      misightToggle.disabled = true;
      misightSub.textContent = '当前系统无 MiSight 服务，已自动禁用';
    } else {
      misightToggle.disabled = false;
      misightSub.textContent = st.telemetry.misightRunning
        ? 'HyperOS MiSight 运行中，开启后零轮询监听压制'
        : 'HyperOS MiSight 已停止，卸载或关闭后自动恢复';
    }

    const wifiScanSub = document.getElementById('sub-wifi-scan');
    if (wifiScanSub) {
      const ws = st.telemetry.wifiScanAlways;
      wifiScanSub.textContent = ws === '0'
        ? '当前已关闭（wifi_scan_always_enabled=0），关闭开关或卸载还原'
        : `当前为系统默认（${ws || 'null'}），开启后减少待机扫描唤醒`;
    }
    const bleScanSub = document.getElementById('sub-ble-scan');
    if (bleScanSub) {
      const bs = st.telemetry.bleScanAlways;
      bleScanSub.textContent = bs === '0'
        ? '当前已关闭（ble_scan_always_enabled=0）；使用小米妙享/蓝牙近场解锁请关闭此项'
        : '关闭 ble_scan_always_enabled；使用小米妙享/蓝牙近场解锁请保持关闭';
    }

    const mg = st.mglru || { supported: false, enabled: '', active: false, minTtlMs: '' };
    const mglruToggle = document.getElementById('toggle-mglru');
    const mglruSub = document.getElementById('sub-mglru');
    if (mglruToggle && mglruSub) {
      if (!mg.supported) {
        mglruToggle.disabled = true;
        mglruSub.textContent = '当前内核无 lru_gen 节点，已自动禁用';
      } else {
        mglruToggle.disabled = false;
        mglruSub.textContent = mg.active
          ? `已生效（enabled=${mg.enabled} · min_ttl=${mg.minTtlMs || '0'}ms），降低内存阻塞与 kswapd 开销，关闭或卸载还原`
          : `当前为传统 LRU（${mg.enabled || '0x0000'}），开启后配 min_ttl=${cfg.MGLRU_MIN_TTL_MS ?? 1000}ms 防抖`;
      }
    }

    const mode = cfg.IDLE_4G_MODE || 'off';
    for (const btn of document.querySelectorAll('#seg-idle-4g .seg-btn')) {
      btn.classList.toggle('is-active', btn.dataset.mode === mode);
      btn.classList.remove('is-pending');
    }

    document.getElementById('val-sim-deb').textContent = `${cfg.SIM_DEBOUNCE_SEC}s`;
    document.getElementById('val-wifi-deb').textContent = `${cfg.WIFI_4G_DEBOUNCE_SEC}s`;

    const origSummary = (st.sim.slots || [])
      .map((s) => `SIM${Number(s.slot) + 1}(sub=${s.subId})=${s.orig || '未备份'}`)
      .join(' · ');
    document.getElementById('tuning-orig-masks').textContent = origSummary || '尚无掩码备份记录';
  }

  function renderDoze() {
    const dz = state.doze;
    if (!dz) return;

    const userSet = new Set(dz.user || []);
    const trimSet = new Set(dz.trimmed || []);
    const protSet = new Set(dz.protected || []);
    const allPkgs = Array.from(new Set([...(dz.user || []), ...(dz.trimmed || []), ...(dz.seen || [])]));

    resolveAppLabels(allPkgs);

    allPkgs.sort((a, b) => {
      const pa = protSet.has(a) ? 3 : (trimSet.has(a) ? 0 : (SUGGEST_TRIM.has(a) ? 1 : 2));
      const pb = protSet.has(b) ? 3 : (trimSet.has(b) ? 0 : (SUGGEST_TRIM.has(b) ? 1 : 2));
      if (pa !== pb) return pa - pb;
      const la = state.appLabels.get(a) || a;
      const lb = state.appLabels.get(b) || b;
      return la.localeCompare(lb, 'zh-Hans-CN');
    });

    document.getElementById('cnt-all').textContent = String(allPkgs.length);
    document.getElementById('cnt-trimmed').textContent = String(allPkgs.filter((p) => trimSet.has(p)).length);
    document.getElementById('cnt-exempt').textContent = String(allPkgs.filter((p) => userSet.has(p)).length);
    document.getElementById('cnt-system').textContent = String((dz.system || []).length);

    const q = state.dozeSearch.trim().toLowerCase();
    const filtered = allPkgs.filter((pkg) => {
      if (state.dozeFilter === 'trimmed' && !trimSet.has(pkg)) return false;
      if (state.dozeFilter === 'exempt' && !userSet.has(pkg)) return false;
      if (q) {
        const label = (state.appLabels.get(pkg) || '').toLowerCase();
        return pkg.toLowerCase().includes(q) || label.includes(q);
      }
      return true;
    });

    const listEl = document.getElementById('doze-app-list');
    listEl.textContent = '';

    if (filtered.length === 0) {
      const empty = document.createElement('div');
      empty.className = 'empty-inline';
      empty.textContent = q ? '没有匹配的应用' : '当前筛选下无应用';
      listEl.appendChild(empty);
    } else {
      for (const pkg of filtered) {
        const label = state.appLabels.get(pkg) || formatFallbackName(pkg);
        const isTrimmed = trimSet.has(pkg);
        const isProt = protSet.has(pkg);

        const row = document.createElement('div');
        row.className = 'app-row';

        const avatar = document.createElement('div');
        avatar.className = 'app-avatar';
        const fallbackChar = label.slice(0, 1).toUpperCase();
        if (HAS_KSU) {
          const img = document.createElement('img');
          img.src = `ksu://icon/${pkg}`;
          img.alt = '';
          img.loading = 'lazy';
          img.onerror = () => { avatar.textContent = fallbackChar; };
          avatar.appendChild(img);
        } else {
          avatar.textContent = fallbackChar;
        }

        const copy = document.createElement('div');
        copy.className = 'row-copy';

        const titleLine = document.createElement('div');
        titleLine.className = 'app-title-line';

        const nameSpan = document.createElement('span');
        nameSpan.className = 'app-name';
        nameSpan.textContent = label;
        titleLine.appendChild(nameSpan);

        if (isProt) {
          const t = document.createElement('span');
          t.className = 'tag tag-lock';
          t.textContent = 'sshd 强依赖';
          titleLine.appendChild(t);
        } else if (SUGGEST_TRIM.has(pkg)) {
          const t = document.createElement('span');
          t.className = 'tag tag-suggest';
          t.textContent = '建议清理';
          titleLine.appendChild(t);
        } else if (SUGGEST_KEEP.has(pkg)) {
          const t = document.createElement('span');
          t.className = 'tag tag-keep';
          t.textContent = '建议保留';
          titleLine.appendChild(t);
        }

        const pkgSpan = document.createElement('div');
        pkgSpan.className = 'app-pkg mono';
        pkgSpan.textContent = pkg;

        copy.append(titleLine, pkgSpan);
        row.append(avatar, copy);

        if (isProt) {
          const lockEl = document.createElement('span');
          lockEl.className = 'lock-mark';
          lockEl.textContent = '已保护';
          row.appendChild(lockEl);
        } else {
          const toggle = document.createElement('input');
          toggle.type = 'checkbox';
          toggle.setAttribute('switch', '');
          toggle.setAttribute('role', 'switch');
          toggle.className = 'toggle';
          toggle.checked = isTrimmed;
          toggle.setAttribute('aria-label', `${isTrimmed ? '恢复' : '移出'} ${label} Doze 白名单`);
          toggle.addEventListener('change', async () => {
            const wantTrim = toggle.checked;
            row.classList.add('is-busy');
            toggle.disabled = true;
            try {
              await apiCall(['doze-toggle', pkg, wantTrim ? 'trim' : 'restore']);
              // Local state update avoids 2 extra ksu.exec round-trips per tap
              const uSet = new Set(state.doze.user || []);
              const tSet = new Set(state.doze.trimmed || []);
              if (wantTrim) {
                tSet.add(pkg);
                uSet.delete(pkg);
              } else {
                tSet.delete(pkg);
                uSet.add(pkg);
              }
              state.doze.user = Array.from(uSet).sort();
              state.doze.trimmed = Array.from(tSet).sort();
              if (state.status?.doze) {
                state.status.doze.userCount = state.doze.user.length;
                state.status.doze.trimmedCount = state.doze.trimmed.length;
                state.status.doze.pendingCount = state.doze.trimmed.filter((p) => uSet.has(p)).length;
              }
              renderDoze();
              renderOverview();
              showToast(wantTrim ? `已移出「${label}」` : `已恢复「${label}」`);
            } catch (err) {
              toggle.checked = !wantTrim;
              showToast(`操作失败：${err.message}`);
            } finally {
              row.classList.remove('is-busy');
              toggle.disabled = false;
            }
          });
          row.appendChild(toggle);
        }

        listEl.appendChild(row);
      }
    }

    const sysEl = document.getElementById('doze-sys-list');
    sysEl.textContent = '';
    for (const sp of (dz.system || [])) {
      const div = document.createElement('div');
      div.className = 'sys-pkg mono';
      div.textContent = sp;
      sysEl.appendChild(div);
    }
  }

  function renderBg() {
    const bg = state.bg;
    if (!bg) return;

    const bgEnabled = Number(state.status?.config?.BG_RESTRICT ?? 1) === 1;
    const offNote = document.getElementById('bg-off-note');
    if (offNote) offNote.hidden = bgEnabled;
    const queryNote = document.getElementById('bg-query-note');
    if (queryNote) queryNote.hidden = bg.queryOk !== false;

    const restSet = new Set(bg.restricted || []);
    const thirdSet = new Set(bg.thirdParty || []);
    const ignoredSet = new Set(bg.activeIgnored || []);
    const protSet = new Set(bg.protected || []);
    const allApps = Array.from(new Set(bg.apps || []));

    resolveAppLabels(allApps);

    allApps.sort((a, b) => {
      const pa = protSet.has(a) ? 3 : (restSet.has(a) ? 0 : (SUGGEST_TRIM.has(a) ? 1 : 2));
      const pb = protSet.has(b) ? 3 : (restSet.has(b) ? 0 : (SUGGEST_TRIM.has(b) ? 1 : 2));
      if (pa !== pb) return pa - pb;
      const la = state.appLabels.get(a) || a;
      const lb = state.appLabels.get(b) || b;
      return la.localeCompare(lb, 'zh-Hans-CN');
    });

    document.getElementById('bg-cnt-all').textContent = String(allApps.length);
    document.getElementById('bg-cnt-restricted').textContent = String(allApps.filter((p) => restSet.has(p)).length);
    document.getElementById('bg-cnt-third').textContent = String(allApps.filter((p) => thirdSet.has(p)).length);

    const q = state.bgSearch.trim().toLowerCase();
    const filtered = allApps.filter((pkg) => {
      if (state.bgFilter === 'restricted' && !restSet.has(pkg)) return false;
      if (state.bgFilter === 'third' && !thirdSet.has(pkg)) return false;
      if (q) {
        const label = (state.appLabels.get(pkg) || '').toLowerCase();
        return pkg.toLowerCase().includes(q) || label.includes(q);
      }
      return true;
    });

    const listEl = document.getElementById('bg-app-list');
    listEl.textContent = '';

    if (filtered.length === 0) {
      const empty = document.createElement('div');
      empty.className = 'empty-inline';
      empty.textContent = q ? '没有匹配的应用' : '当前筛选下无应用';
      listEl.appendChild(empty);
      return;
    }

    const frag = document.createDocumentFragment();
    for (const pkg of filtered) {
      const label = state.appLabels.get(pkg) || formatFallbackName(pkg);
      const isRest = restSet.has(pkg);
      const isProt = protSet.has(pkg);
      const isExtIgnored = !isRest && ignoredSet.has(pkg);

      const row = document.createElement('div');
      row.className = 'app-row';

      const avatar = document.createElement('div');
      avatar.className = 'app-avatar';
      const fallbackChar = label.slice(0, 1).toUpperCase();
      if (HAS_KSU) {
        const img = document.createElement('img');
        img.src = `ksu://icon/${pkg}`;
        img.alt = '';
        img.loading = 'lazy';
        img.onerror = () => { avatar.textContent = fallbackChar; };
        avatar.appendChild(img);
      } else {
        avatar.textContent = fallbackChar;
      }

      const copy = document.createElement('div');
      copy.className = 'row-copy';

      const titleLine = document.createElement('div');
      titleLine.className = 'app-title-line';

      const nameSpan = document.createElement('span');
      nameSpan.className = 'app-name';
      nameSpan.textContent = label;
      titleLine.appendChild(nameSpan);

      if (isProt) {
        const t = document.createElement('span');
        t.className = 'tag tag-lock';
        t.textContent = 'sshd 强依赖';
        titleLine.appendChild(t);
      } else if (SUGGEST_TRIM.has(pkg)) {
        const t = document.createElement('span');
        t.className = 'tag tag-suggest';
        t.textContent = '建议限制';
        titleLine.appendChild(t);
      } else if (SUGGEST_KEEP.has(pkg)) {
        const t = document.createElement('span');
        t.className = 'tag tag-keep';
        t.textContent = '建议保留';
        titleLine.appendChild(t);
      }
      if (isExtIgnored) {
        const t = document.createElement('span');
        t.className = 'tag tag-bg';
        t.textContent = '外部已限';
        titleLine.appendChild(t);
      }

      const pkgSpan = document.createElement('div');
      pkgSpan.className = 'app-pkg mono';
      pkgSpan.textContent = pkg;

      copy.append(titleLine, pkgSpan);
      row.append(avatar, copy);

      if (isProt) {
        const lockEl = document.createElement('span');
        lockEl.className = 'lock-mark';
        lockEl.textContent = '已保护';
        row.appendChild(lockEl);
      } else {
        const toggle = document.createElement('input');
        toggle.type = 'checkbox';
        toggle.setAttribute('switch', '');
        toggle.setAttribute('role', 'switch');
        toggle.className = 'toggle';
        toggle.checked = isRest;
        toggle.setAttribute('aria-label', `${isRest ? '恢复' : '限制'} ${label} 后台运行`);
        toggle.addEventListener('change', async () => {
          const wantRest = toggle.checked;
          row.classList.add('is-busy');
          toggle.disabled = true;
          try {
            const res = await apiCall(['bg-toggle', pkg, wantRest ? 'restrict' : 'restore']).catch((err) => {
              if (!wantRest || !err.configSaved) throw err;
              return { applied: false, error: err.message };
            });
            const rSet = new Set(state.bg.restricted || []);
            const iSet = new Set(state.bg.activeIgnored || []);
            if (wantRest) {
              rSet.add(pkg);
              if (res.applied) iSet.add(pkg);
            } else {
              rSet.delete(pkg);
              iSet.delete(pkg);
            }
            state.bg.restricted = Array.from(rSet).sort();
            state.bg.activeIgnored = Array.from(iSet).sort();
            if (state.status?.bg) {
              const bg = state.status.bg;
              bg.listCount = rSet.size;
              if (bg.enabled) {
                if (state.bg.queryOk === false || bg.queryOk === false) {
                  bg.activeCount = null;
                  bg.queryOk = false;
                } else {
                  bg.activeCount = [...rSet].filter((p) => iSet.has(p)).length;
                }
              } else if (!wantRest && bg.activeCount > 0) {
                await loadStatus().catch(() => {});
              }
            }
            renderBg();
            renderOverview();
            if (!wantRest) showToast(`已恢复「${label}」后台权限`);
            else if (res.error) showToast(`已保存「${label}」勾选，但${res.error}`);
            else if (res.applied) showToast(`已限制「${label}」后台运行`);
            else showToast(`仅保存「${label}」勾选，未应用后台限制`);
          } catch (err) {
            toggle.checked = !wantRest;
            showToast(`操作失败：${err.message}`);
          } finally {
            row.classList.remove('is-busy');
            toggle.disabled = false;
          }
        });
        row.appendChild(toggle);
      }

      frag.appendChild(row);
    }
    listEl.appendChild(frag);
  }

  function renderLogLines(text) {
    const el = document.getElementById('log-content');
    el.textContent = '';
    const raw = (text || '').trim();
    if (!raw) {
      const empty = document.createElement('div');
      empty.className = 'empty-inline';
      empty.textContent = '暂无日志记录';
      el.appendChild(empty);
      return;
    }
    const lines = raw.split('\n');
    const frag = document.createDocumentFragment();
    for (const line of lines) {
      const row = document.createElement('div');
      row.className = 'log-line';
      const m = line.match(/^\[(\d{4}-\d{2}-\d{2}\s+\d{2}:\d{2}:\d{2})\]\s*(.*)$/);
      if (m) {
        const ts = document.createElement('span');
        ts.className = 'log-ts';
        ts.textContent = m[1].slice(5); // MM-DD HH:MM:SS
        const body = document.createElement('span');
        body.className = 'log-body';
        if (/FAILED|ERROR|-fail\b/i.test(m[2])) body.classList.add('is-err');
        else if (/removed|DATA->5G|STANDBY->4G|IDLE->4G|ctl\.stop|restore|mglru:/i.test(m[2])) body.classList.add('is-ok');
        body.textContent = m[2];
        row.append(ts, body);
      } else {
        row.textContent = line;
      }
      frag.appendChild(row);
    }
    el.appendChild(frag);
    el.scrollTop = el.scrollHeight;
  }

  // --- Data Loaders ---
  async function loadStatus() {
    applyStatus(await apiCall(['status']));
  }

  async function reportConfigError(err, action, key) {
    const message = err.configSaved ? `配置已保存，但${err.message}` : `${action}失败：${err.message}`;
    try {
      await loadStatus();
      if (key === 'BG_RESTRICT' && state.bg) await loadBg();
      showToast(message);
    } catch (_) {
      showToast(`${message}；状态刷新失败`);
    }
  }

  async function loadDoze() {
    state.doze = await apiCall(['doze-list']);
    renderDoze();
  }

  async function loadBg() {
    state.bg = await apiCall(['bg-list']);
    renderBg();
  }

  async function loadLogs() {
    try {
      const res = await apiCall(['logs', state.logKind]);
      renderLogLines(res.content || '');
    } catch (err) {
      renderLogLines(`日志读取失败：${err.message}`);
    }
  }

  async function refreshAll() {
    try {
      await loadStatus();
      if ((state.tab === 'doze' && state.appSubtab === 'doze') || state.doze) await loadDoze();
      if ((state.tab === 'doze' && state.appSubtab === 'bg') || state.bg) await loadBg();
      if (state.tab === 'logs') await loadLogs();
    } catch (err) {
      showToast(`刷新失败：${err.message}`);
    }
  }

  // --- Navigation ---
  function switchAppSubtab(sub) {
    state.appSubtab = sub === 'bg' ? 'bg' : 'doze';
    for (const btn of document.querySelectorAll('#seg-app-mode .seg-btn')) {
      const active = btn.dataset.subtab === state.appSubtab;
      btn.classList.toggle('is-active', active);
      btn.setAttribute('aria-selected', String(active));
    }
    const dozePanel = document.getElementById('subpanel-doze');
    const bgPanel = document.getElementById('subpanel-bg');
    dozePanel.hidden = state.appSubtab !== 'doze';
    bgPanel.hidden = state.appSubtab !== 'bg';
    if (state.appSubtab === 'doze') {
      bgPanel.classList.remove('is-entering');
      replayEntryAnimation(dozePanel, 'is-entering');
    } else {
      dozePanel.classList.remove('is-entering');
      replayEntryAnimation(bgPanel, 'is-entering');
    }
    document.getElementById('main-scroll').scrollTop = 0;

    if (state.appSubtab === 'doze' && !state.doze) loadDoze();
    if (state.appSubtab === 'bg') {
      if (!state.bg) loadBg();
      else renderBg();
    }
  }

  function switchTab(tab) {
    state.tab = tab;
    for (const btn of document.querySelectorAll('.nav-item')) {
      const active = btn.dataset.tab === tab;
      btn.classList.toggle('is-active', active);
      btn.setAttribute('aria-selected', String(active));
    }
    for (const panel of document.querySelectorAll('.tab-panel')) {
      const active = panel.id === `panel-${tab}`;
      panel.hidden = !active;
      if (active) replayEntryAnimation(panel, 'is-entering');
      else panel.classList.remove('is-entering');
    }
    document.getElementById('main-scroll').scrollTop = 0;

    if (tab === 'doze') {
      if (state.appSubtab === 'doze' && !state.doze) loadDoze();
      if (state.appSubtab === 'bg' && !state.bg) loadBg();
    }
    if (tab === 'logs') loadLogs();
  }

  // --- Event Bindings ---
  document.querySelectorAll('.nav-item').forEach((btn) => {
    btn.addEventListener('click', () => switchTab(btn.dataset.tab));
  });

  document.getElementById('btn-refresh').addEventListener('click', async (e) => {
    const btn = e?.currentTarget;
    setBusy(btn, true);
    try {
      await refreshAll();
      showToast('状态已刷新');
    } finally {
      setBusy(btn, false);
    }
  });

  document.getElementById('btn-sync-now').addEventListener('click', async (e) => {
    const btn = e?.currentTarget;
    setBusy(btn, true);
    try {
      const st = await apiCall(['sync-now']);
      applyStatus(st);
      if (state.doze) await loadDoze();
      if (state.bg) await loadBg();
      showToast('全量同步已完成');
    } catch (err) {
      showToast(`同步失败：${err.message}`);
    } finally {
      setBusy(btn, false);
    }
  });

  async function handleRestoreSim() {
    const ok = await confirmAction(
      '按备份恢复双卡设置？',
      '将关闭 5G 自动跟随和智能双卡联动，按备份恢复网络掩码与智能双卡设置，无记录的项会跳过。旧版备份可能已强制开启 5G 位，恢复后请核对系统设置。',
      '按备份恢复'
    );
    if (!ok) return;
    try {
      const st = await apiCall(['restore-sim']);
      applyStatus(st);
      showToast('双卡设置已按备份处理，无记录的项已跳过');
    } catch (err) {
      await reportConfigError(err, '恢复');
    }
  }

  document.getElementById('btn-restore-sim-ov').addEventListener('click', handleRestoreSim);
  document.getElementById('btn-restore-sim-tuning').addEventListener('click', handleRestoreSim);

  document.getElementById('btn-restore-telemetry').addEventListener('click', async () => {
    const ok = await confirmAction(
      '恢复采集、扫描与 MGLRU 原值？',
      '将关闭 Perfetto、MiSight、Wi-Fi/蓝牙静默扫描与内核 MGLRU 减负，并还原所有系统属性、服务、扫描设置与 lru_gen 原值。',
      '恢复原值'
    );
    if (!ok) return;
    try {
      const st = await apiCall(['restore-telemetry']);
      applyStatus(st);
      showToast('已恢复采集、扫描与 MGLRU 原值');
    } catch (err) {
      await reportConfigError(err, '恢复');
    }
  });

  // Doze & Background sub-tab switcher
  document.querySelectorAll('#seg-app-mode .seg-btn').forEach((btn) => {
    btn.addEventListener('click', () => switchAppSubtab(btn.dataset.subtab));
  });

  // Doze search & filter
  document.getElementById('doze-search').addEventListener('input', (e) => {
    state.dozeSearch = e.target.value;
    renderDoze();
  });

  document.querySelectorAll('#subpanel-doze .filter-pill').forEach((btn) => {
    btn.addEventListener('click', () => {
      state.dozeFilter = btn.dataset.filter;
      document.querySelectorAll('#subpanel-doze .filter-pill').forEach((b) => b.classList.toggle('is-active', b === btn));
      renderDoze();
    });
  });

  document.getElementById('btn-rescan-doze').addEventListener('click', async (e) => {
    const btn = e?.currentTarget;
    setBusy(btn, true);
    try {
      await Promise.all([loadDoze(), loadStatus()]);
      showToast('已重新扫描 Doze 白名单');
    } finally {
      setBusy(btn, false);
    }
  });

  // Background restriction search & filter
  document.getElementById('bg-search').addEventListener('input', (e) => {
    state.bgSearch = e.target.value;
    renderBg();
  });

  document.querySelectorAll('#bg-filter-row .filter-pill').forEach((btn) => {
    btn.addEventListener('click', () => {
      state.bgFilter = btn.dataset.bgFilter;
      document.querySelectorAll('#bg-filter-row .filter-pill').forEach((b) => b.classList.toggle('is-active', b === btn));
      renderBg();
    });
  });

  document.getElementById('btn-rescan-bg').addEventListener('click', async (e) => {
    const btn = e?.currentTarget;
    setBusy(btn, true);
    try {
      await Promise.all([loadBg(), loadStatus()]);
      showToast('已刷新后台限制列表');
    } finally {
      setBusy(btn, false);
    }
  });

  // Config switches (optimistic + single round-trip inline status)
  document.querySelectorAll('input[data-conf]').forEach((input) => {
    input.addEventListener('change', () => {
      const key = input.dataset.conf;
      const val = input.checked ? '1' : '0';
      enqueueConfig(async () => {
        try {
          const st = await apiCall(['set-config', key, val]);
          applyStatus(st);
          if (key === 'BG_RESTRICT' && state.bg) {
            state.bg = null;
          }
          showToast('已即时生效');
        } catch (err) {
          // 若刷新也失败，保留已写入的值或最近一次确认的配置，不盲目反转。
          input.checked = err.configSaved ? val === '1' : Number(state.status?.config?.[key]) === 1;
          await reportConfigError(err, '保存', key);
        }
      });
    });
  });

  // IDLE_4G_MODE segmented buttons (0ms optimistic highlight + serialized backend)
  document.querySelectorAll('#seg-idle-4g .seg-btn').forEach((btn) => {
    btn.addEventListener('click', () => {
      const mode = btn.dataset.mode;
      if (state.status?.config?.IDLE_4G_MODE === mode && !btn.classList.contains('is-pending')) return;
      // Instant visual feedback
      for (const b of document.querySelectorAll('#seg-idle-4g .seg-btn')) {
        b.classList.toggle('is-active', b === btn);
        b.classList.toggle('is-pending', b === btn);
      }
      if (state.status?.config) state.status.config.IDLE_4G_MODE = mode;

      enqueueConfig(async () => {
        try {
          const st = await apiCall(['set-config', 'IDLE_4G_MODE', mode]);
          applyStatus(st);
          showToast('闲时 4G 策略已即时生效');
        } catch (err) {
          await loadStatus().catch(() => {});
          showToast(`更新失败：${err.message}`);
        }
      });
    });
  });

  // Steppers (instant display + 220ms coalescing debounce for rapid taps)
  const stepTimers = new Map();
  document.querySelectorAll('.stepper').forEach((box) => {
    const key = box.dataset.conf;
    const min = Number(box.dataset.min);
    const max = Number(box.dataset.max);
    const valEl = box.querySelector('.step-val');
    box.querySelectorAll('.step-btn').forEach((btn) => {
      btn.addEventListener('click', () => {
        if (!state.status) return;
        const cur = Number(state.status.config[key]);
        const next = Math.min(max, Math.max(min, cur + Number(btn.dataset.delta)));
        if (next === cur) return;
        state.status.config[key] = next;
        valEl.textContent = `${next}s`;

        clearTimeout(stepTimers.get(key));
        stepTimers.set(key, setTimeout(() => {
          enqueueConfig(async () => {
            try {
              const st = await apiCall(['set-config', key, String(next)]);
              applyStatus(st);
              showToast(`防抖已设为 ${next}s`);
            } catch (err) {
              await loadStatus().catch(() => {});
              showToast(`保存失败：${err.message}`);
            }
          });
        }, 220));
      });
    });
  });

  // Theme segmented control
  document.querySelectorAll('#seg-theme .seg-btn').forEach((btn) => {
    btn.addEventListener('click', () => {
      applyTheme(btn.dataset.theme);
      const map = { system: '跟随系统', light: '浅色主题', dark: '深色主题' };
      showToast(`已切换为${map[btn.dataset.theme]}`);
    });
  });

  // Logs tabs & clear
  document.querySelectorAll('#seg-log-kind .seg-btn').forEach((btn) => {
    btn.addEventListener('click', () => {
      state.logKind = btn.dataset.log;
      document.querySelectorAll('#seg-log-kind .seg-btn').forEach((b) => b.classList.toggle('is-active', b === btn));
      loadLogs();
    });
  });

  document.getElementById('btn-clear-log').addEventListener('click', async () => {
    const ok = await confirmAction('清空当前日志？', '仅清空所选日志文件内容，不影响任何配置或备份。', '清空日志');
    if (!ok) return;
    try {
      await apiCall(['clear-logs', state.logKind]);
      await loadLogs();
      showToast('日志已清空');
    } catch (err) {
      showToast(`清空失败：${err.message}`);
    }
  });

  // Online update check
  document.getElementById('btn-check-update').addEventListener('click', async (e) => {
    const btn = e?.currentTarget;
    const badge = document.getElementById('about-update-badge');
    const detailBox = document.getElementById('update-detail-box');
    const detailText = document.getElementById('update-detail-text');
    const url = state.status?.module?.updateJson;
    if (!url) return;

    setBusy(btn, true);
    badge.textContent = '检查中';
    badge.className = 'status-badge';
    try {
      const resp = await fetch(`${url}?t=${Date.now()}`, { cache: 'no-store' });
      if (!resp.ok) throw new Error(`HTTP ${resp.status}`);
      const remote = await resp.json();
      const localCode = Number(state.status?.module?.versionCode || 0);
      const remoteCode = Number(remote.versionCode || 0);
      if (remoteCode > localCode) {
        badge.textContent = `发现 ${remote.version}`;
        badge.className = 'status-badge is-info';
        detailText.textContent = `检测到新版本 ${remote.version}（versionCode=${remoteCode}），请在 KernelSU / SukiSU 模块页点击「更新」在线升级并重启。`;
        detailBox.hidden = false;
      } else {
        badge.textContent = '已是最新';
        badge.className = 'status-badge is-ok';
        detailText.textContent = `当前版本 ${state.status.module.version} 已与远端最新一致。`;
        detailBox.hidden = false;
      }
    } catch (err) {
      badge.textContent = '检查失败';
      badge.className = 'status-badge is-warn';
      detailText.textContent = `无法读取 update.json（${err.message}），若尚未推送 GitHub 仓库属正常现象。`;
      detailBox.hidden = false;
    } finally {
      setBusy(btn, false);
    }
  });

  // Init: hydrate last status snapshot synchronously before first paint (0ms no-flash)
  applyTheme(state.theme);
  const cachedStatus = loadCachedStatus();
  if (cachedStatus) {
    applyStatus(cachedStatus, { fromCache: true });
  } else {
    setTimeout(finishBootReveal, 900);
  }
  refreshAll().finally(finishBootReveal);
})();

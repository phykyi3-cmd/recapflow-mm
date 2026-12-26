(() => {
  const LS_KEYS_POOL = 'recapflow_gemini_keys_pool_v2';
  const LS_LEGACY_KEY = 'recapflow_gemini_api_key';
  const LS_AAI_KEY = 'recapflow_aai_key';
  const LS_GROQ_KEY = 'recapflow_groq_key';
  const LS_LICENSE = 'recapflow_license_code';

  const $ = (id) => document.getElementById(id);

  const state = {
    view: 'home',
    history: [],
    keys: [],
    aaiKey: '',
    groqKey: '',
    licenseCode: '',
    adminPass: '',
    voices: [],
    voiceFilter: 'all',
    selectedVoice: 'edge:my-MM-ThihaNeural',
    studioMode: 'retell', // retell | translate | subtitle
    aspectRatio: 'original',
    subColor: '#FFE233',
    importSource: 'url',
    project: null,
    segments: [],
    pollTimer: null,
    blurBox: { manual: false, x_pct: 5, y_pct: 78, w_pct: 90, h_pct: 14 },
    logoXY: { custom: false, x_pct: 76, y_pct: 5 },
    logoUploaded: false,
  };

  if ('serviceWorker' in navigator) {
    navigator.serviceWorker.register('/sw.js').catch(() => {});
  }

  // ---------- NAVIGATION ----------
  function showView(name, pushHistory = true) {
    if (pushHistory && state.view !== name) state.history.push(state.view);
    state.view = name;
    document.querySelectorAll('.view').forEach((el) => el.classList.add('hidden'));
    const target = $(`view-${name}`);
    if (target) target.classList.remove('hidden');

    const titles = {
      home: ['RecapFlow', 'PRO 3.0', 'AI Movie Recap • Dubbing • Tools'],
      keys: ['API Keys Hub', 'APIS', 'AssemblyAI • Groq • Gemini Pool'],
      import: ['Import Video', 'STEP 1', 'Link သို့မဟုတ် ဖုန်းဗီဒီယို ထည့်ပါ'],
      studio: ['Render Studio', 'LIVE', 'Drag Blur Box • Voice • Subtitles'],
      progress: ['Auto Progress', 'RUNNING', 'Live Step-by-Step Pipeline'],
      script: ['Edit Script', 'SCRIPT', 'မြန်မာစာသားနဲ့ အချိန် ပြင်ဆင်ပါ'],
      manual: ['Manual AI', 'STEP 3', 'Copy Prompt → Paste JSON'],
      combine: ['Combine Clips', 'TOOL', 'ဗီဒီယို ၃၀ အထိ Lossless ပေါင်းမယ်'],
      downloader: ['Downloader', 'TOOL', 'TikTok • Bilibili • YouTube • FB'],
      splitter: ['Episode Maker', 'TOOL', 'ဗီဒီယိုရှည်များ အပိုင်းခွဲထုတ်မယ်'],
      thumbnail: ['Thumbnail AI', 'TOOL', 'Viral Burmese Thumbnail Maker'],
      vip: ['VIP Supporter', 'LICENSE', '5,000 MMK/mo • KBZPay / WavePay'],
      admin: ['Owner Admin', 'ADMIN', 'Keys Generator & VIP Approvals'],
    };
    const [t, badge, sub] = titles[name] || titles.home;
    $('navTitle').innerHTML = `${t} <span class="ver-pill">${badge}</span>`;
    $('navSub').textContent = sub;

    const isHome = name === 'home';
    $('backBtn').classList.toggle('hidden', isHome);
    $('brandMark').classList.toggle('hidden', !isHome);

    document.querySelectorAll('.dock-btn').forEach((b) => {
      const m = b.dataset.nav;
      const active =
        m === name ||
        (m === 'import' && ['studio', 'progress', 'script', 'manual'].includes(name)) ||
        (m === 'combine' && ['combine', 'downloader', 'splitter', 'thumbnail'].includes(name));
      b.classList.toggle('active', active);
    });
    window.scrollTo({ top: 0, behavior: 'instant' });
  }

  $('backBtn').addEventListener('click', () => {
    const prev = state.history.pop() || 'home';
    showView(prev, false);
  });
  document.querySelectorAll('[data-go]').forEach((btn) => btn.addEventListener('click', () => showView(btn.dataset.go)));
  document.querySelectorAll('.dock-btn').forEach((btn) => btn.addEventListener('click', () => showView(btn.dataset.nav)));
  $('topKeyBadge').addEventListener('click', () => showView('keys'));
  $('topVipBadge').addEventListener('click', () => showView('vip'));

  // ---------- KEYS & LICENSE PERSISTENCE ----------
  function maskKey(k) {
    return k.length >= 6 ? `••••${k.slice(-4)}` : '••••';
  }

  function loadSavedState() {
    try {
      const raw = localStorage.getItem(LS_KEYS_POOL);
      if (raw) state.keys = JSON.parse(raw).filter((x) => x && x.key);
      const legacy = (localStorage.getItem(LS_LEGACY_KEY) || '').trim();
      if (legacy && !state.keys.some((x) => x.key === legacy)) {
        state.keys.push({ key: legacy, status: 'ready', masked: maskKey(legacy) });
        localStorage.setItem(LS_KEYS_POOL, JSON.stringify(state.keys));
      }
      state.aaiKey = localStorage.getItem(LS_AAI_KEY) || '';
      state.groqKey = localStorage.getItem(LS_GROQ_KEY) || '';
      state.licenseCode = localStorage.getItem(LS_LICENSE) || '';
      $('aaiKeyInput').value = state.aaiKey;
      $('groqKeyInput').value = state.groqKey;
      $('licKeyInput').value = state.licenseCode;
    } catch {}
    renderKeysUI();
    refreshLicenseStatus();
  }

  function saveKeys() {
    localStorage.setItem(LS_KEYS_POOL, JSON.stringify(state.keys));
    renderKeysUI();
  }

  function renderKeysUI() {
    const ready = state.keys.filter((k) => k.status === 'ready').length;
    const cooling = state.keys.filter((k) => k.status === 'cooling').length;
    const bad = state.keys.filter((k) => k.status === 'unusable').length;

    $('statReady').textContent = ready;
    $('statCooling').textContent = cooling;
    $('statBad').textContent = bad;
    $('poolReadyLabel').textContent = `${ready}/${state.keys.length} Ready`;

    const badge = $('topKeyBadge');
    badge.classList.remove('pill-ok', 'pill-warn');
    if (ready > 0 || state.groqKey || state.aaiKey) {
      badge.classList.add('pill-ok');
      badge.textContent = `🔑 ${ready} Ready`;
    } else {
      badge.classList.add('pill-warn');
      badge.textContent = '🔑 Keys';
    }

    const list = $('keysList');
    list.innerHTML = '';
    state.keys.forEach((item, idx) => {
      const div = document.createElement('div');
      div.className = 'key-item';
      const stBadge =
        item.status === 'ready'
          ? '<span class="badge-ready">● Ready</span>'
          : item.status === 'cooling'
          ? '<span class="badge-bad" style="background:rgba(251,191,36,0.16);color:#fde68a;">● Cooling</span>'
          : '<span class="badge-bad">● Unusable</span>';
      div.innerHTML = `
        <div class="row"><span class="key-mask">${item.masked || maskKey(item.key)}</span>${stBadge}</div>
        <button type="button" class="secondary-btn" data-delkey="${idx}" style="padding:6px 10px;font-size:0.74rem;">✕</button>
      `;
      list.appendChild(div);
    });
    list.querySelectorAll('[data-delkey]').forEach((b) =>
      b.addEventListener('click', () => {
        state.keys.splice(Number(b.dataset.delkey), 1);
        saveKeys();
      })
    );
  }

  $('saveAaiBtn').addEventListener('click', async () => {
    const k = $('aaiKeyInput').value.trim();
    if (!k) {
      state.aaiKey = '';
      localStorage.removeItem(LS_AAI_KEY);
      $('trKeyMsg').textContent = 'AssemblyAI Key ဖျက်လိုက်ပါပြီ။';
      return;
    }
    $('trKeyMsg').textContent = 'AssemblyAI Key စစ်ဆေးနေပါတယ်...';
    const r = await fetch('/api/verify-assemblyai', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ api_key: k }) }).then((x) => x.json());
    if (r.ok) {
      state.aaiKey = k;
      localStorage.setItem(LS_AAI_KEY, k);
      $('trKeyMsg').textContent = `✅ AssemblyAI Ready (${r.masked})`;
      renderKeysUI();
    } else {
      $('trKeyMsg').textContent = `❌ ${r.error}`;
    }
  });

  $('saveGroqBtn').addEventListener('click', async () => {
    const k = $('groqKeyInput').value.trim();
    if (!k) {
      state.groqKey = '';
      localStorage.removeItem(LS_GROQ_KEY);
      $('trKeyMsg').textContent = 'Groq Key ဖျက်လိုက်ပါပြီ။';
      return;
    }
    $('trKeyMsg').textContent = 'Groq Whisper Key စစ်ဆေးနေပါတယ်...';
    const r = await fetch('/api/verify-groq', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ api_key: k }) }).then((x) => x.json());
    if (r.ok) {
      state.groqKey = k;
      localStorage.setItem(LS_GROQ_KEY, k);
      $('trKeyMsg').textContent = `✅ Groq Whisper-v3-Turbo Ready (${r.masked})`;
      renderKeysUI();
    } else {
      $('trKeyMsg').textContent = `❌ ${r.error}`;
    }
  });

  $('addKeyBtn').addEventListener('click', async () => {
    const val = $('newKeyInput').value.trim();
    if (!val) return;
    if (state.keys.some((k) => k.key === val)) {
      $('keysMsg').textContent = '⚠️ ဒီ Gemini Key ထည့်ပြီးသားပါ။';
      return;
    }
    $('keysMsg').textContent = 'Key စစ်ဆေးနေပါတယ်...';
    try {
      const data = await fetch('/api/verify-key', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ api_key: val }) }).then((r) => r.json());
      state.keys.push({ key: val, status: data.status || (data.ok ? 'ready' : 'unusable'), masked: maskKey(val) });
      $('newKeyInput').value = '';
      saveKeys();
      $('keysMsg').textContent = data.ok ? '✅ Gemini Key ထည့်သွင်းပြီးပါပြီ!' : `⚠️ ${data.error || 'Key မမှန်ပါ'}`;
    } catch (e) {
      $('keysMsg').textContent = `❌ ${e.message}`;
    }
  });

  $('checkAllKeysBtn').addEventListener('click', async () => {
    if (!state.keys.length) return;
    $('keysMsg').textContent = 'Key အားလုံး စစ်ဆေးနေပါတယ်...';
    const data = await fetch('/api/verify-keys', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ api_keys: state.keys.map((x) => x.key) }) }).then((r) => r.json());
    (data.results || []).forEach((res, i) => {
      if (state.keys[i]) state.keys[i].status = res.status;
    });
    saveKeys();
    $('keysMsg').textContent = `✅ စစ်ဆေးပြီးပါပြီ (${data.counts.ready}/${data.total} Ready)`;
  });

  function getActiveKeyList() {
    const readyFirst = state.keys.filter((k) => k.status === 'ready').map((k) => k.key);
    const others = state.keys.filter((k) => k.status !== 'ready').map((k) => k.key);
    return [...readyFirst, ...others];
  }

  // ---------- CONFIG & VIP LICENSE ----------
  async function loadConfig() {
    try {
      const cfg = await fetch('/api/config').then((r) => r.json());
      state.voices = cfg.voices || [];
      if (cfg.announcement) $('homeAnnouncement').textContent = cfg.announcement;
      const pi = cfg.payment_info || {};
      $('payInfoBox').innerHTML = `
        <div><b>KBZPay:</b> ${pi.kbzpay || '-'}</div>
        <div><b>WavePay:</b> ${pi.wavepay || '-'}</div>
        <div><b>AYAPay:</b> ${pi.ayapay || '-'}</div>
        <div><b>Support:</b> ${pi.telegram_support || '-'}</div>
      `;
      renderVoices();
    } catch {}
  }

  async function refreshLicenseStatus() {
    try {
      const st = await fetch('/api/license/status', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ code: state.licenseCode }),
      }).then((r) => r.json());
      $('licStatusBanner').textContent = `${st.tier === 'vip' ? '👑' : '🆓'} ${st.message}`;
      const pill = $('topVipBadge');
      pill.classList.toggle('pill-ok', st.tier === 'vip');
      pill.textContent = st.tier === 'vip' ? (st.gate_enabled ? `👑 ${st.days_left}d` : '👑 VIP') : '💎 Basic';
      $('homeVipSub').textContent = st.message;
    } catch {}
  }

  $('activateLicBtn').addEventListener('click', async () => {
    const code = $('licKeyInput').value.trim().toUpperCase();
    if (!code) return;
    const r = await fetch('/api/license/activate', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ code }),
    });
    const d = await r.json();
    if (!r.ok) {
      $('licStatusBanner').textContent = `❌ ${d.detail || 'Invalid Key'}`;
      return;
    }
    state.licenseCode = code;
    localStorage.setItem(LS_LICENSE, code);
    refreshLicenseStatus();
  });

  $('vipSlipInput').addEventListener('change', (e) => {
    const f = e.target.files?.[0];
    if (f) $('vipSlipLabel').textContent = `✅ ${f.name}`;
  });

  $('submitVipPayBtn').addEventListener('click', async () => {
    const fd = new FormData();
    fd.append('license_code', $('licKeyInput').value.trim() || state.licenseCode);
    fd.append('plan_id', $('vipPlanSelect').value);
    fd.append('payment_method', $('vipMethodSelect').value);
    fd.append('payer_name', $('vipPayerName').value.trim());
    const f = $('vipSlipInput').files?.[0];
    if (f) fd.append('screenshot', f);
    $('vipPayMsg').textContent = 'တင်သွင်းနေပါတယ်...';
    const d = await fetch('/api/support/submit', { method: 'POST', body: fd }).then((r) => r.json());
    if (d.ok) {
      state.licenseCode = d.license_code;
      localStorage.setItem(LS_LICENSE, d.license_code);
      $('licKeyInput').value = d.license_code;
      $('vipPayMsg').textContent = `✅ တင်သွင်းပြီးပါပြီ! သင့် License Key: ${d.license_code} ကို သိမ်းထားပါ — Admin Approve လုပ်တာနဲ့ VIP ရက် အလိုအလျောက် တိုးသွားပါမယ်။`;
    }
  });

  // ---------- OWNER ADMIN PANEL ----------
  async function loadAdminOverview() {
    const r = await fetch('/api/admin/overview', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ passcode: state.adminPass }),
    });
    const d = await r.json();
    if (!r.ok) throw new Error(d.detail || 'Unauthorized');

    $('adminLoginCard').classList.add('hidden');
    $('adminDash').classList.remove('hidden');

    const s = d.settings || {};
    $('admGateCheck').checked = s.license_gate_enabled === 'true';
    $('admKbz').value = s.kbzpay_info || '';
    $('admWave').value = s.wavepay_info || '';
    $('admAya').value = s.ayapay_info || '';
    $('admAnn').value = s.announcement || '';

    const plist = $('admPayList');
    plist.innerHTML = '';
    if (!(d.payments || []).length) {
      plist.innerHTML = '<p class="hint">ငွေလွှဲတင်သွင်းမှု မရှိသေးပါ။</p>';
      return;
    }
    d.payments.forEach((p) => {
      const slipFile = p.screenshot_path ? p.screenshot_path.split('/').pop() : '';
      const row = document.createElement('div');
      row.className = 'card';
      row.style.background = 'var(--surface-2)';
      row.innerHTML = `
        <div class="row" style="justify-content:space-between; margin-bottom:4px;">
          <strong>${p.license_code} • ${p.amount_mmk} MMK (${p.plan_id})</strong>
          <span class="${p.status === 'approved' ? 'badge-ready' : 'badge-bad'}">${p.status}</span>
        </div>
        <p class="hint">${p.payment_method} • ${p.payer_name || 'Anonymous'}</p>
        ${slipFile ? `<a href="/api/admin/screenshot/${slipFile}?passcode=${encodeURIComponent(state.adminPass)}" target="_blank" style="color:var(--cyan);font-size:0.76rem;">📸 View Payment Slip ↗</a>` : ''}
        ${
          p.status === 'pending'
            ? `<div class="row" style="margin-top:8px;">
                <button type="button" class="primary-btn" style="padding:8px;font-size:0.78rem;" data-app="${p.id}">✅ Approve VIP</button>
                <button type="button" class="secondary-btn" style="padding:8px;font-size:0.78rem;" data-rej="${p.id}">✕ Reject</button>
              </div>`
            : ''
        }
      `;
      plist.appendChild(row);
    });
    plist.querySelectorAll('[data-app]').forEach((b) =>
      b.addEventListener('click', async () => {
        await fetch('/api/admin/review-payment', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({ passcode: state.adminPass, payment_id: b.dataset.app, approve: true }),
        });
        loadAdminOverview();
      })
    );
    plist.querySelectorAll('[data-rej]').forEach((b) =>
      b.addEventListener('click', async () => {
        await fetch('/api/admin/review-payment', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({ passcode: state.adminPass, payment_id: b.dataset.rej, approve: false }),
        });
        loadAdminOverview();
      })
    );
  }

  $('adminLoginBtn').addEventListener('click', async () => {
    state.adminPass = $('adminPassInput').value.trim();
    $('adminErr').classList.add('hidden');
    try {
      await loadAdminOverview();
    } catch (e) {
      $('adminErr').textContent = e.message;
      $('adminErr').classList.remove('hidden');
    }
  });
  $('admRefreshBtn').addEventListener('click', () => loadAdminOverview().catch(() => {}));

  $('admGenKeysBtn').addEventListener('click', async () => {
    const d = await fetch('/api/admin/generate-keys', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({
        passcode: state.adminPass,
        prefix: $('admPrefix').value.trim() || 'FREE',
        days: parseInt($('admDays').value || '3', 10),
        count: parseInt($('admCount').value || '10', 10),
      }),
    }).then((r) => r.json());
    const ta = $('admGenOut');
    ta.value = (d.codes || []).join('\n');
    ta.classList.remove('hidden');
  });

  $('admSaveSetBtn').addEventListener('click', async () => {
    await fetch('/api/admin/settings', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({
        passcode: state.adminPass,
        updates: {
          license_gate_enabled: String($('admGateCheck').checked),
          kbzpay_info: $('admKbz').value.trim(),
          wavepay_info: $('admWave').value.trim(),
          ayapay_info: $('admAya').value.trim(),
          announcement: $('admAnn').value.trim(),
        },
      }),
    });
    alert('✅ Settings Saved!');
    loadConfig();
    refreshLicenseStatus();
  });

  // ---------- VOICE LIST ----------
  function renderVoices() {
    const list = $('voiceList');
    list.innerHTML = '';
    state.voices
      .filter((v) => state.voiceFilter === 'all' || v.gender === state.voiceFilter)
      .forEach((v) => {
        const row = document.createElement('div');
        row.className = `voice-row ${state.selectedVoice === v.id ? 'active' : ''}`;
        row.innerHTML = `
          <div class="voice-info">
            <strong>${v.name} <span class="voice-badge">${v.badge}</span></strong>
            <span>${v.subtitle}</span>
          </div>
          <button type="button" class="voice-play-btn" title="Preview">▶</button>
        `;
        row.addEventListener('click', (e) => {
          if (e.target.closest('.voice-play-btn')) return;
          state.selectedVoice = v.id;
          renderVoices();
        });
        row.querySelector('.voice-play-btn').addEventListener('click', async (e) => {
          const btn = e.currentTarget;
          btn.textContent = '…';
          try {
            const r = await fetch('/api/voice-preview', {
              method: 'POST',
              headers: { 'Content-Type': 'application/json' },
              body: JSON.stringify({
                voice_spec: v.id,
                speed: parseFloat($('stSpeed').value || '1.2'),
                pitch_hz: parseInt($('stPitch').value || '0', 10),
                api_keys: getActiveKeyList(),
              }),
            });
            if (!r.ok) throw new Error('Preview unavailable');
            const blob = await r.blob();
            const audio = $('previewAudioEl');
            audio.src = URL.createObjectURL(blob);
            await audio.play();
          } catch (err) {
            alert('အသံနမူနာ ဖွင့်မရပါ: ' + err.message);
          } finally {
            btn.textContent = '▶';
          }
        });
        list.appendChild(row);
      });
  }

  document.querySelectorAll('[data-vfilter]').forEach((b) =>
    b.addEventListener('click', () => {
      state.voiceFilter = b.dataset.vfilter;
      document.querySelectorAll('[data-vfilter]').forEach((x) => x.classList.toggle('active', x === b));
      renderVoices();
    })
  );

  // ---------- IMPORT VIDEO ----------
  document.querySelectorAll('[data-imp]').forEach((b) =>
    b.addEventListener('click', () => {
      state.importSource = b.dataset.imp;
      document.querySelectorAll('[data-imp]').forEach((x) => x.classList.toggle('active', x === b));
      $('impUrlBox').classList.toggle('hidden', state.importSource !== 'url');
      $('impFileBox').classList.toggle('hidden', state.importSource !== 'file');
    })
  );
  $('pasteImpBtn').addEventListener('click', async () => {
    try {
      const t = await navigator.clipboard.readText();
      if (t) $('impUrlInput').value = t.trim();
    } catch {}
  });
  $('impFileInput').addEventListener('change', (e) => {
    const f = e.target.files?.[0];
    if (f) $('impFileLabel').textContent = `✅ ${f.name} (${(f.size / 1048576).toFixed(1)} MB)`;
  });

  function fmtTime(sec) {
    sec = Math.max(0, Math.round(sec || 0));
    return `${Math.floor(sec / 60)}:${String(sec % 60).padStart(2, '0')}`;
  }

  $('doImportBtn').addEventListener('click', async () => {
    const errBox = $('impErrBox');
    errBox.classList.add('hidden');
    const urlVal = $('impUrlInput').value.trim();
    const fileObj = $('impFileInput').files?.[0];
    if (state.importSource === 'url' && !urlVal) {
      errBox.textContent = 'ဗီဒီယို Link ထည့်ပေးပါ။';
      errBox.classList.remove('hidden');
      return;
    }
    if (state.importSource === 'file' && !fileObj) {
      errBox.textContent = 'ဖုန်းထဲက ဗီဒီယိုဖိုင် ရွေးပေးပါ။';
      errBox.classList.remove('hidden');
      return;
    }

    const btn = $('doImportBtn');
    btn.disabled = true;
    btn.textContent = '⏳ ဗီဒီယို Import လုပ်နေပါတယ်...';
    try {
      const fd = new FormData();
      if (state.importSource === 'url') fd.append('video_url', urlVal);
      else fd.append('video_file', fileObj);
      if ($('impProjectName').value.trim()) fd.append('project_name', $('impProjectName').value.trim());
      if ($('impStartSec').value.trim()) fd.append('clip_start', $('impStartSec').value.trim());
      if ($('impEndSec').value.trim()) fd.append('clip_end', $('impEndSec').value.trim());
      if (state.licenseCode) fd.append('license_code', state.licenseCode);

      const r = await fetch('/api/projects/import', { method: 'POST', body: fd });
      const data = await r.json();
      if (!r.ok) throw new Error(data.detail || 'Import failed');

      state.project = data;
      state.segments = [];
      state.logoUploaded = false;
      const m = data.source_meta || {};
      $('impReadyTitle').textContent = data.title || 'Project';
      $('mDur').textContent = fmtTime(m.duration);
      $('mRes').textContent = `${m.width || 0}×${m.height || 0}`;
      $('mMb').textContent = `${m.size_mb || 0} MB`;
      $('mAud').textContent = m.has_audio ? 'Yes' : 'No';
      $('importedReadyCard').classList.remove('hidden');

      loadProjectIntoStudio(data);
      showView('studio');
    } catch (e) {
      errBox.textContent = e.message;
      errBox.classList.remove('hidden');
    } finally {
      btn.disabled = false;
      btn.textContent = '📥 ဗီဒီယို Import လုပ်ပြီး Studio ဖွင့်မယ် →';
    }
  });
  $('openStudioBtn').addEventListener('click', () => state.project && showView('studio'));

  // ---------- LIVE STUDIO STAGE ----------
  const stageVideo = $('stageVideo');
  const stageViewport = $('stageViewport');
  const liveBlurBox = $('liveBlurBox');
  const liveSubPreview = $('liveSubPreview');
  const liveLogoOverlay = $('liveLogoOverlay');

  function loadProjectIntoStudio(proj) {
    stageVideo.src = `${proj.source_url}?t=${Date.now()}`;
    stageVideo.load();
    $('stagePlayBtn').textContent = '▶';
    updateStageVisuals();
  }
  stageVideo.addEventListener('loadedmetadata', () => {
    $('stageScrubber').max = stageVideo.duration || 100;
    $('stageTime').textContent = `0:00 / ${fmtTime(stageVideo.duration)}`;
  });
  stageVideo.addEventListener('timeupdate', () => {
    $('stageScrubber').value = stageVideo.currentTime || 0;
    $('stageTime').textContent = `${fmtTime(stageVideo.currentTime)} / ${fmtTime(stageVideo.duration)}`;
  });
  $('stagePlayBtn').addEventListener('click', () => {
    if (stageVideo.paused) {
      stageVideo.play();
      $('stagePlayBtn').textContent = '❚❚';
    } else {
      stageVideo.pause();
      $('stagePlayBtn').textContent = '▶';
    }
  });
  $('stageScrubber').addEventListener('input', (e) => (stageVideo.currentTime = parseFloat(e.target.value || '0')));

  document.querySelectorAll('.tool-tab').forEach((tab) =>
    tab.addEventListener('click', () => {
      document.querySelectorAll('.tool-tab').forEach((t) => t.classList.toggle('active', t === tab));
      document.querySelectorAll('.studio-panel').forEach((p) => p.classList.add('hidden'));
      $(`panel-${tab.dataset.tab}`).classList.remove('hidden');
    })
  );

  document.querySelectorAll('[data-studio-mode]').forEach((b) =>
    b.addEventListener('click', () => {
      state.studioMode = b.dataset.studioMode;
      document.querySelectorAll('[data-studio-mode]').forEach((x) => x.classList.toggle('active', x === b));
    })
  );

  document.querySelectorAll('.ratio-btn').forEach((b) =>
    b.addEventListener('click', () => {
      state.aspectRatio = b.dataset.ratio;
      document.querySelectorAll('.ratio-btn').forEach((x) => x.classList.toggle('active', x === b));
      updateStageVisuals();
    })
  );

  function updateStageVisuals() {
    stageViewport.className = 'stage-viewport';
    if (state.aspectRatio === 'tiktok_9_16') stageViewport.classList.add('ratio-9-16');
    else if (state.aspectRatio === 'square_1_1') stageViewport.classList.add('ratio-1-1');
    else if (state.aspectRatio === 'portrait_4_5') stageViewport.classList.add('ratio-4-5');
    else if (state.aspectRatio === 'portrait_3_4') stageViewport.classList.add('ratio-3-4');

    const z = parseFloat($('stZoom').value || '1');
    const flip = $('stMirror').checked ? -1 : 1;
    stageVideo.style.transform = `scale(${z * flip}, ${z})`;

    const filterMap = {
      none: 'none',
      copyright_safe: 'contrast(1.05) saturate(1.06)',
      cinema: 'contrast(1.08) saturate(1.06)',
      vivid: 'contrast(1.08) saturate(1.22) brightness(1.03)',
      moody: 'contrast(1.14) saturate(0.85) brightness(0.95)',
    };
    stageVideo.style.filter = filterMap[$('stLook').value] || 'none';

    const manualBlur = $('stManualBlur').checked;
    state.blurBox.manual = manualBlur;
    liveBlurBox.classList.toggle('hidden', !manualBlur);
    $('blurStrengthWrap').classList.toggle('hidden', !manualBlur);
    const bStr = parseInt($('stBlurStrength').value || '14', 10);
    liveBlurBox.style.left = `${state.blurBox.x_pct}%`;
    liveBlurBox.style.top = `${state.blurBox.y_pct}%`;
    liveBlurBox.style.width = `${state.blurBox.w_pct}%`;
    liveBlurBox.style.height = `${state.blurBox.h_pct}%`;
    liveBlurBox.style.backdropFilter = `blur(${Math.round(bStr * 0.7)}px)`;
    liveBlurBox.style.webkitBackdropFilter = `blur(${Math.round(bStr * 0.7)}px)`;

    const subOn = $('stSubsEnabled').checked;
    liveSubPreview.classList.toggle('hidden', !subOn);
    liveSubPreview.style.fontSize = `${Math.round(13.5 * (parseInt($('stSubSize').value || '100', 10) / 100))}px`;
    liveSubPreview.style.top = `${parseInt($('stSubY').value || '86', 10)}%`;
    liveSubPreview.style.color = state.subColor;
    liveSubPreview.classList.toggle('pill-bg', $('stSubBlackBox').checked);

    const logoOn = $('stCustomLogo').checked && state.logoUploaded;
    liveLogoOverlay.classList.toggle('hidden', !logoOn);
    if (logoOn) {
      liveLogoOverlay.style.width = { small: '13%', medium: '18%', large: '25%' }[$('stLogoSize').value] || '18%';
      liveLogoOverlay.style.opacity = $('stLogoOpacity').value || '0.88';
      liveLogoOverlay.style.left = `${state.logoXY.x_pct}%`;
      liveLogoOverlay.style.top = `${state.logoXY.y_pct}%`;
    }
  }

  $('stSpeed').addEventListener('input', (e) => ($('speedVal').textContent = `${parseFloat(e.target.value).toFixed(2)}x`));
  $('stPitch').addEventListener('input', (e) => {
    const v = parseInt(e.target.value, 10);
    $('pitchVal').textContent = `${v >= 0 ? '+' : ''}${v} Hz`;
  });
  $('stOrigVol').addEventListener('input', (e) => {
    const v = parseInt(e.target.value, 10);
    $('origVolVal').textContent = v === 0 ? '0% (Mute)' : `${v}%`;
  });
  $('stZoom').addEventListener('input', (e) => {
    $('zoomVal').textContent = `${parseFloat(e.target.value).toFixed(2)}x`;
    updateStageVisuals();
  });
  $('stBlurStrength').addEventListener('input', (e) => {
    $('blurStrVal').textContent = e.target.value;
    updateStageVisuals();
  });
  $('stSubSize').addEventListener('input', (e) => {
    $('subSizeVal').textContent = `${e.target.value}%`;
    updateStageVisuals();
  });
  $('stSubY').addEventListener('input', (e) => {
    $('subYVal').textContent = `${e.target.value}%`;
    updateStageVisuals();
  });
  ['stLook', 'stMirror', 'stManualBlur', 'stSubsEnabled', 'stSubBlackBox', 'stLogoSize', 'stLogoOpacity'].forEach((id) =>
    $(id).addEventListener('change', updateStageVisuals)
  );

  document.querySelectorAll('#colorSwatches .swatch').forEach((sw) =>
    sw.addEventListener('click', () => {
      state.subColor = sw.dataset.color;
      document.querySelectorAll('#colorSwatches .swatch').forEach((s) => s.classList.toggle('active', s === sw));
      updateStageVisuals();
    })
  );

  $('stCustomLogo').addEventListener('change', (e) => {
    $('customLogoPanel').classList.toggle('hidden', !e.target.checked);
    updateStageVisuals();
  });

  $('stLogoFile').addEventListener('change', async (e) => {
    const f = e.target.files?.[0];
    if (!f || !state.project) return;
    $('stLogoLabel').textContent = `⏳ Uploading ${f.name}...`;
    const fd = new FormData();
    fd.append('custom_logo_file', f);
    const r = await fetch(`/api/projects/${state.project.id}/logo`, { method: 'POST', body: fd });
    if (r.ok) {
      $('stLogoLabel').textContent = `✅ ${f.name} (ဗီဒီယိုပေါ် ဆွဲရွှေ့နိုင်)`;
      $('liveLogoImg').src = URL.createObjectURL(f);
      state.logoUploaded = true;
      state.logoXY.custom = true;
      updateStageVisuals();
    }
  });

  $('stFontFile').addEventListener('change', async (e) => {
    const f = e.target.files?.[0];
    if (!f || !state.project) return;
    $('stFontLabel').textContent = 'Uploading...';
    const fd = new FormData();
    fd.append('font_file', f);
    const r = await fetch(`/api/projects/${state.project.id}/font`, { method: 'POST', body: fd });
    const d = await r.json();
    $('stFontLabel').textContent = r.ok ? `✅ ${d.font_name.slice(0, 12)}` : 'Failed';
  });

  // Touch & Mouse Dragging
  function attachDrag(el, onMove) {
    let dragging = false, sx = 0, sy = 0;
    const down = (e) => {
      if (e.target.id === 'blurResizeHandle') return;
      dragging = true;
      const pt = e.touches ? e.touches[0] : e;
      sx = pt.clientX; sy = pt.clientY;
      e.preventDefault();
    };
    const move = (e) => {
      if (!dragging) return;
      const pt = e.touches ? e.touches[0] : e;
      const rect = stageViewport.getBoundingClientRect();
      onMove(((pt.clientX - sx) / rect.width) * 100, ((pt.clientY - sy) / rect.height) * 100);
      sx = pt.clientX; sy = pt.clientY;
      updateStageVisuals();
    };
    const up = () => (dragging = false);
    el.addEventListener('mousedown', down);
    el.addEventListener('touchstart', down, { passive: false });
    window.addEventListener('mousemove', move);
    window.addEventListener('touchmove', move, { passive: false });
    window.addEventListener('mouseup', up);
    window.addEventListener('touchend', up);
  }
  attachDrag(liveBlurBox, (dx, dy) => {
    state.blurBox.x_pct = Math.max(0, Math.min(100 - state.blurBox.w_pct, state.blurBox.x_pct + dx));
    state.blurBox.y_pct = Math.max(0, Math.min(100 - state.blurBox.h_pct, state.blurBox.y_pct + dy));
  });
  (() => {
    const handle = $('blurResizeHandle');
    let resizing = false, sx = 0, sy = 0;
    const down = (e) => {
      resizing = true;
      const pt = e.touches ? e.touches[0] : e;
      sx = pt.clientX; sy = pt.clientY;
      e.stopPropagation(); e.preventDefault();
    };
    const move = (e) => {
      if (!resizing) return;
      const pt = e.touches ? e.touches[0] : e;
      const rect = stageViewport.getBoundingClientRect();
      state.blurBox.w_pct = Math.max(15, Math.min(100 - state.blurBox.x_pct, state.blurBox.w_pct + ((pt.clientX - sx) / rect.width) * 100));
      state.blurBox.h_pct = Math.max(6, Math.min(60, state.blurBox.h_pct + ((pt.clientY - sy) / rect.height) * 100));
      sx = pt.clientX; sy = pt.clientY;
      updateStageVisuals();
    };
    const up = () => (resizing = false);
    handle.addEventListener('mousedown', down);
    handle.addEventListener('touchstart', down, { passive: false });
    window.addEventListener('mousemove', move);
    window.addEventListener('touchmove', move, { passive: false });
    window.addEventListener('mouseup', up);
    window.addEventListener('touchend', up);
  })();
  attachDrag(liveLogoOverlay, (dx, dy) => {
    state.logoXY.custom = true;
    state.logoXY.x_pct = Math.max(0, Math.min(88, state.logoXY.x_pct + dx));
    state.logoXY.y_pct = Math.max(0, Math.min(88, state.logoXY.y_pct + dy));
  });

  // ---------- RUN PIPELINE ----------
  function buildRunPayload(overrideSegments = null) {
    const mode = state.studioMode === 'subtitle' ? 'subtitles_only' : 'burmese_dub_recap';
    const dubStyle = state.studioMode === 'translate' ? 'dub' : 'recap';
    return {
      api_keys: getActiveKeyList(),
      assemblyai_key: state.aaiKey,
      groq_key: state.groqKey,
      transcribe_engine: $('stTranscribeEngine').value,
      license_code: state.licenseCode,
      review_script_first: overrideSegments ? false : $('stReviewFirst').checked,
      manual_translate_mode: overrideSegments ? false : $('stManualPaste').checked,
      segments: overrideSegments,
      mode,
      target_language: $('stTargetLang').value,
      dub_style: dubStyle,
      narration_tone: $('stTone').value,
      custom_instruction: $('stCustomInst').value.trim(),
      voice_spec: state.selectedVoice,
      voice_speed: parseFloat($('stSpeed').value || '1.20'),
      voice_pitch_hz: parseInt($('stPitch').value || '0', 10),
      pause_between_lines: $('stPauseLines').checked,
      allow_edge_fallback: true,
      fallback_edge_voice: 'my-MM-ThihaNeural',
      original_audio_volume: parseInt($('stOrigVol').value || '0', 10) / 100.0,
      sfx_ducking: $('stSfxDuck').checked,
      fast_render: $('stFastRender').checked,
      aspect_ratio: state.aspectRatio,
      video_zoom: parseFloat($('stZoom').value || '1.0'),
      video_look: $('stLook').value,
      mirror_video: $('stMirror').checked,
      subtitles_enabled: $('stSubsEnabled').checked,
      subtitle_black_box: $('stSubBlackBox').checked,
      caption_style: $('stSubBlackBox').checked ? 'cinema_clean' : 'viral_yellow',
      caption_color: state.subColor,
      subtitle_y_pct: parseFloat($('stSubY').value || '86'),
      caption_size_pct: parseInt($('stSubSize').value || '100', 10),
      chunk_mode: $('stChunkMode').value,
      remove_logo: $('stRemoveLogo').checked,
      logo_region: $('stLogoRegion').value,
      blur_existing_subs: $('stAutoClean').checked || state.blurBox.manual,
      sub_blur_zone: 'auto',
      blur_strength: parseInt($('stBlurStrength').value || '14', 10),
      manual_blur_box: state.blurBox.manual ? { ...state.blurBox } : null,
      custom_logo_enabled: $('stCustomLogo').checked && state.logoUploaded,
      custom_logo_position: 'top_right',
      custom_logo_xy: state.logoXY.custom ? [state.logoXY.x_pct, state.logoXY.y_pct] : null,
      custom_logo_size: $('stLogoSize').value,
      custom_logo_opacity: parseFloat($('stLogoOpacity').value || '0.88'),
    };
  }

  function renderSettingsSummary(payload) {
    const vObj = state.voices.find((v) => v.id === payload.voice_spec);
    const items = [
      ['Mode', state.studioMode.toUpperCase()],
      ['Voice', payload.mode === 'subtitles_only' ? 'Original' : `${vObj ? vObj.name : 'Voice'} ${payload.voice_speed}x`],
      ['KOV SFX', payload.sfx_ducking ? 'On' : 'Off'],
      ['Subtitles', payload.subtitles_enabled ? (payload.subtitle_black_box ? 'Black Box' : 'On') : 'Off'],
      ['Blur Box', payload.manual_blur_box ? 'Manual' : (payload.blur_existing_subs ? 'AI Auto' : 'Off')],
      ['Fast Render', payload.fast_render ? 'On' : 'Normal'],
    ];
    $('progSettingsGrid').innerHTML = items.map(([k, v]) => `<div class="summary-item"><span>${k}</span><strong>${v}</strong></div>`).join('');
  }

  function updateChecklist(job) {
    const order = ['transcribe', 'translate', 'voiceover', 'render'];
    const active = job.active_step || 'transcribe';
    const timers = job.step_timers || {};
    const doneAll = job.status === 'done';

    order.forEach((step, idx) => {
      const row = $(`chk-${step}`);
      const dot = row.querySelector('.check-dot');
      const sub = row.querySelector('span');
      dot.classList.remove('done', 'active');
      const curIdx = doneAll ? 99 : order.indexOf(active);
      if (timers[step] !== undefined || idx < curIdx || doneAll) {
        dot.classList.add('done');
        dot.textContent = '✓';
        sub.textContent = timers[step] !== undefined ? `✓ ${fmtTime(timers[step])}` : 'Done';
      } else if (idx === curIdx && !['error', 'cancelled'].includes(job.status)) {
        dot.classList.add('active');
        dot.textContent = String(idx + 1);
        sub.textContent = job.message || 'Processing...';
      } else {
        dot.textContent = String(idx + 1);
        sub.textContent = 'Waiting';
      }
    });
  }

  async function launchRun(overrideSegments = null) {
    if (!state.project) return;
    const payload = buildRunPayload(overrideSegments);
    if (!overrideSegments && !payload.manual_translate_mode && !getActiveKeyList().length) {
      alert('Gemini API Key ထည့်ပါ သို့မဟုတ် Manual Copy-Paste Mode ဖွင့်ပါ။');
      showView('keys');
      return;
    }

    stageVideo.pause();
    $('progThumb').src = state.project.thumb_url || '/static/icon.svg';
    $('progTitle').textContent = state.project.title || 'Project';
    $('progStatusLine').textContent = 'Auto Pipeline • Running';
    $('progErrBox').classList.add('hidden');
    $('finalOutputCard').classList.add('hidden');
    $('stopJobBtn').classList.remove('hidden');
    renderSettingsSummary(payload);
    showView('progress');

    try {
      const r = await fetch(`/api/projects/${state.project.id}/run`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify(payload),
      });
      const data = await r.json();
      if (!r.ok) throw new Error(data.detail || 'Run failed');
      pollJob(state.project.id);
    } catch (e) {
      $('progErrBox').textContent = e.message;
      $('progErrBox').classList.remove('hidden');
      $('stopJobBtn').classList.add('hidden');
    }
  }

  function pollJob(jobId) {
    if (state.pollTimer) clearInterval(state.pollTimer);
    state.pollTimer = setInterval(async () => {
      try {
        const r = await fetch(`/api/jobs/${jobId}`);
        if (!r.ok) return;
        const job = await r.json();
        updateChecklist(job);

        $('progTotalPct').textContent = `${job.progress || 0}%`;
        $('progBarFill').style.width = `${job.progress || 0}%`;
        $('progDetailMsg').textContent = job.message || '';
        const tot = (job.step_timers || {}).total;
        if (tot) $('progTotalTime').textContent = fmtTime(tot);

        if (job.status === 'awaiting_manual_paste') {
          clearInterval(state.pollTimer);
          $('manualPromptOut').value = job.manual_prompt || '';
          $('manualErrBox').classList.add('hidden');
          showView('manual');
        } else if (job.status === 'awaiting_review') {
          clearInterval(state.pollTimer);
          state.segments = (job.segments || []).map((s) => ({ ...s }));
          openScriptEditor(job);
        } else if (job.status === 'done') {
          clearInterval(state.pollTimer);
          state.segments = (job.segments || []).map((s) => ({ ...s }));
          $('progStatusLine').textContent = 'Auto Pipeline • Done ✓';
          $('stopJobBtn').classList.add('hidden');
          const v = $('finalVideoPlayer');
          v.src = `${job.video_url}?t=${Date.now()}`;
          v.load();
          $('finalDownloadMp4').href = `${job.video_url}?download=1`;
          $('finalDownloadSrt').href = job.srt_url;
          $('finalOutputCard').classList.remove('hidden');
        } else if (job.status === 'error' || job.status === 'cancelled') {
          clearInterval(state.pollTimer);
          $('progStatusLine').textContent = job.status === 'cancelled' ? 'Stopped' : 'Error';
          $('stopJobBtn').classList.add('hidden');
          if (job.error) {
            $('progErrBox').textContent = job.error;
            $('progErrBox').classList.remove('hidden');
          }
        }
      } catch {}
    }, 1400);
  }

  $('startRenderBtn').addEventListener('click', () => launchRun(null));
  $('stopJobBtn').addEventListener('click', async () => {
    if (!state.project) return;
    await fetch(`/api/projects/${state.project.id}/cancel`, { method: 'POST' });
    if (state.pollTimer) clearInterval(state.pollTimer);
    $('stopJobBtn').classList.add('hidden');
    $('progStatusLine').textContent = 'Stopped';
  });

  // Manual Copy-Paste AI Handlers
  $('copyManualPromptBtn').addEventListener('click', async () => {
    try {
      await navigator.clipboard.writeText($('manualPromptOut').value);
      $('copyManualPromptBtn').textContent = 'Copied ✓';
      setTimeout(() => ($('copyManualPromptBtn').textContent = '📋 Copy Prompt'), 1500);
    } catch {}
  });
  $('applyManualJsonBtn').addEventListener('click', () => {
    const err = $('manualErrBox');
    err.classList.add('hidden');
    try {
      let raw = $('manualJsonIn').value.trim();
      raw = raw.replace(/^```(?:json)?\s*/i, '').replace(/\s*```$/, '');
      const parsed = JSON.parse(raw);
      const segs = Array.isArray(parsed) ? parsed : parsed.segments;
      if (!Array.isArray(segs) || !segs.length) throw new Error('segments array မပါဝင်ပါ');
      state.segments = segs;
      launchRun(segs);
    } catch (e) {
      err.textContent = `JSON ပုံစံ မမှန်ပါ: ${e.message}`;
      err.classList.remove('hidden');
    }
  });

  // Script Editor
  function openScriptEditor(job) {
    const an = job.analysis || {};
    $('edTitle').textContent = an.title_mm || 'Script Editor';
    $('edSummary').textContent = an.summary_mm || '';
    const list = $('edSegList');
    list.innerHTML = '';
    state.segments.forEach((seg, idx) => {
      const card = document.createElement('div');
      card.className = 'seg-card';
      card.innerHTML = `
        <div class="seg-times">
          <span>#${idx + 1}</span>
          <input type="number" step="0.1" value="${seg.start_sec}" data-i="${idx}" data-f="start_sec" />
          <span>→</span>
          <input type="number" step="0.1" value="${seg.end_sec}" data-i="${idx}" data-f="end_sec" />
          <span>s</span>
        </div>
        ${seg.original_text ? `<span class="hint">${seg.original_text}</span>` : ''}
        <textarea rows="2" data-i="${idx}" data-f="burmese_text">${seg.burmese_text}</textarea>
      `;
      list.appendChild(card);
    });
    list.querySelectorAll('input, textarea').forEach((el) =>
      el.addEventListener('input', () => {
        const i = Number(el.dataset.i);
        const f = el.dataset.f;
        state.segments[i][f] = f === 'burmese_text' ? el.value : parseFloat(el.value || '0');
      })
    );
    showView('script');
  }
  $('editScriptAfterBtn').addEventListener('click', () => state.segments.length && openScriptEditor({ segments: state.segments }));
  $('renderEditedBtn').addEventListener('click', () => state.segments.length && launchRun(state.segments));

  // ---------- PRO CREATOR TOOLS ----------
  // 1. Combine Clips (up to 30)
  $('cbFilesInput').addEventListener('change', (e) => {
    const n = e.target.files?.length || 0;
    if (n) $('cbFilesLabel').textContent = `✅ ဗီဒီယို ${n} ဖိုင် ရွေးပြီးပါပြီ`;
  });
  $('cbRunBtn').addEventListener('click', async () => {
    const files = $('cbFilesInput').files;
    if (!files || files.length < 2) {
      $('cbErr').textContent = 'ပေါင်းမယ့် ဗီဒီယို အနည်းဆုံး ၂ ဖိုင် ရွေးပေးပါ။';
      $('cbErr').classList.remove('hidden');
      return;
    }
    $('cbErr').classList.add('hidden');
    $('cbResult').classList.add('hidden');
    const btn = $('cbRunBtn');
    btn.disabled = true;
    btn.textContent = `⏳ Merging ${files.length} clips...`;
    try {
      const fd = new FormData();
      for (let i = 0; i < files.length; i++) fd.append('files', files[i]);
      const r = await fetch('/api/tools/combine', { method: 'POST', body: fd });
      const d = await r.json();
      if (!r.ok) throw new Error(d.detail || 'Merge failed');
      $('cbMeta').textContent = `✅ ${d.clip_count} Clips Merged (${d.mode}) • ${fmtTime(d.duration)} • ${d.size_mb} MB`;
      $('cbDownloadLink').href = d.download_url;
      $('cbResult').classList.remove('hidden');
    } catch (e) {
      $('cbErr').textContent = e.message;
      $('cbErr').classList.remove('hidden');
    } finally {
      btn.disabled = false;
      btn.textContent = '⚡ Combine Clips Now';
    }
  });

  // 2. Link Downloader
  $('dlToolPaste').addEventListener('click', async () => {
    try {
      const t = await navigator.clipboard.readText();
      if (t) $('dlToolUrl').value = t.trim();
    } catch {}
  });
  $('dlToolRunBtn').addEventListener('click', async () => {
    const url = $('dlToolUrl').value.trim();
    if (!url) return;
    $('dlToolErr').classList.add('hidden');
    $('dlToolResult').classList.add('hidden');
    const btn = $('dlToolRunBtn');
    btn.disabled = true;
    btn.textContent = '⏳ Fetching MP4...';
    try {
      const r = await fetch('/api/tools/download', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ video_url: url }) });
      const d = await r.json();
      if (!r.ok) throw new Error(d.detail || 'Download failed');
      $('dlToolMeta').textContent = `${d.title} • ${d.width}×${d.height} • ${fmtTime(d.duration)} • ${d.size_mb} MB`;
      $('dlToolSaveLink').href = d.download_url;
      $('dlToolResult').classList.remove('hidden');
    } catch (e) {
      $('dlToolErr').textContent = e.message;
      $('dlToolErr').classList.remove('hidden');
    } finally {
      btn.disabled = false;
      btn.textContent = '⬇️ Fetch HD MP4';
    }
  });

  // 3. Episode Maker
  $('spToolFile').addEventListener('change', (e) => {
    const f = e.target.files?.[0];
    if (f) $('spToolFileLabel').textContent = `✅ ${f.name}`;
  });
  $('spRunBtn').addEventListener('click', async () => {
    $('spErr').classList.add('hidden');
    $('spResults').innerHTML = '';
    const fd = new FormData();
    const u = $('spToolUrl').value.trim();
    const f = $('spToolFile').files?.[0];
    if (!u && !f) return;
    if (u) fd.append('video_url', u);
    if (f) fd.append('video_file', f);
    fd.append('episode_seconds', $('spSecSelect').value);
    const btn = $('spRunBtn');
    btn.disabled = true;
    btn.textContent = '⏳ Splitting Episodes...';
    try {
      const r = await fetch('/api/tools/split', { method: 'POST', body: fd });
      const d = await r.json();
      if (!r.ok) throw new Error(d.detail || 'Split failed');
      (d.parts || []).forEach((p) => {
        const a = document.createElement('a');
        a.className = 'action-card';
        a.href = p.download_url;
        a.download = `part_${p.part}.mp4`;
        a.innerHTML = `<div class="action-icon">🎞️</div><div class="action-copy"><strong>Part ${p.part} (${fmtTime(p.start_sec)} – ${fmtTime(p.end_sec)})</strong><span>${p.size_mb} MB • Tap to Save MP4</span></div><span class="action-arrow">⬇️</span>`;
        $('spResults').appendChild(a);
      });
    } catch (e) {
      $('spErr').textContent = e.message;
      $('spErr').classList.remove('hidden');
    } finally {
      btn.disabled = false;
      btn.textContent = '✂️ Split Episodes';
    }
  });

  // 4. AI Thumbnail Maker
  $('thRefFile').addEventListener('change', (e) => {
    const f = e.target.files?.[0];
    if (f) $('thRefLabel').textContent = `✅ ${f.name.slice(0, 12)}`;
  });
  $('thRunBtn').addEventListener('click', async () => {
    const topic = $('thTopicInput').value.trim();
    const head = $('thHeadlineInput').value.trim();
    if (!topic && !head) return;
    $('thErr').classList.add('hidden');
    $('thResult').classList.add('hidden');
    const btn = $('thRunBtn');
    btn.disabled = true;
    btn.textContent = '⏳ Generating AI Thumbnail...';
    try {
      const fd = new FormData();
      fd.append('topic', topic || head);
      fd.append('headline_mm', head || topic);
      fd.append('aspect_ratio', $('thRatioSelect').value);
      fd.append('api_keys', JSON.stringify(getActiveKeyList()));
      const rf = $('thRefFile').files?.[0];
      if (rf) fd.append('ref_image', rf);
      const r = await fetch('/api/tools/thumbnail', { method: 'POST', body: fd });
      const d = await r.json();
      if (!r.ok) throw new Error(d.detail || 'Thumbnail failed');
      $('thPreviewImg').src = `${d.image_url}?t=${Date.now()}`;
      $('thHashtags').textContent = `${d.engine} • ${d.hashtags}`;
      $('thDownloadBtn').href = d.image_url;
      $('thResult').classList.remove('hidden');
    } catch (e) {
      $('thErr').textContent = e.message;
      $('thErr').classList.remove('hidden');
    } finally {
      btn.disabled = false;
      btn.textContent = '✨ Generate Viral Thumbnail';
    }
  });

  loadSavedState();
  loadConfig();
})();

(() => {
  const LS_KEYS_POOL = 'recapflow_gemini_keys_pool_v2';
  const LS_LEGACY_KEY = 'recapflow_gemini_api_key';

  const $ = (id) => document.getElementById(id);

  // App State
  const state = {
    view: 'home',
    history: [],
    keys: [], // [{key, status:'ready'|'cooling'|'unusable'|'unknown', masked}]
    voices: [],
    voiceFilter: 'all',
    selectedVoice: 'edge:my-MM-ThihaNeural',
    mode: 'burmese_dub_recap',
    aspectRatio: 'original',
    subColor: '#FFE233',
    importSource: 'url',
    project: null, // imported project object from /api/projects/import
    segments: [],
    pollTimer: null,
    // Interactive draggable coordinates (%)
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
      home: ['RecapFlow', 'STUDIO', 'AI Movie Recap • Dubbing • Live Blur'],
      keys: ['API Keys Pool', 'GEMINI', 'Multi-Key Auto Rotation'],
      import: ['Import Video', 'STEP 1', 'Link သို့မဟုတ် ဖုန်းဗီဒီယို ထည့်ပါ'],
      studio: ['Render Studio', 'LIVE', 'Drag Blur Box • Voice • Subtitles'],
      progress: ['Auto Progress', 'RUNNING', 'Live Step-by-Step Pipeline'],
      script: ['Edit Script', 'SCRIPT', 'မြန်မာစာသားနဲ့ အချိန် ပြင်ဆင်ပါ'],
      downloader: ['Downloader', 'TOOL', 'TikTok • YouTube • Bilibili • FB'],
      splitter: ['Episode Maker', 'TOOL', 'ဗီဒီယိုရှည်များ အပိုင်းခွဲထုတ်မယ်'],
    };
    const [t, badge, sub] = titles[name] || titles.home;
    $('navTitle').innerHTML = `${t} <span class="ver-pill">${badge}</span>`;
    $('navSub').textContent = sub;

    const isHome = name === 'home';
    $('backBtn').classList.toggle('hidden', isHome);
    $('brandMark').classList.toggle('hidden', !isHome);

    document.querySelectorAll('.dock-btn').forEach((b) => {
      const m = b.dataset.nav;
      const active = m === name || (m === 'import' && ['studio', 'progress', 'script'].includes(name)) || (m === 'downloader' && name === 'splitter');
      b.classList.toggle('active', active);
    });
    window.scrollTo({ top: 0, behavior: 'instant' });
  }

  $('backBtn').addEventListener('click', () => {
    const prev = state.history.pop() || 'home';
    showView(prev, false);
  });

  document.querySelectorAll('[data-go]').forEach((btn) => {
    btn.addEventListener('click', () => showView(btn.dataset.go));
  });

  document.querySelectorAll('.dock-btn').forEach((btn) => {
    btn.addEventListener('click', () => showView(btn.dataset.nav));
  });

  // ---------- MULTI-KEY POOL ----------
  function maskKey(k) {
    return k.length >= 6 ? `••••${k.slice(-4)}` : '••••';
  }

  function loadSavedKeys() {
    try {
      const raw = localStorage.getItem(LS_KEYS_POOL);
      if (raw) {
        const arr = JSON.parse(raw);
        if (Array.isArray(arr)) {
          state.keys = arr.filter((x) => x && x.key);
        }
      }
      // Migrate legacy single key automatically
      const legacy = (localStorage.getItem(LS_LEGACY_KEY) || '').trim();
      if (legacy && !state.keys.some((x) => x.key === legacy)) {
        state.keys.push({ key: legacy, status: 'ready', masked: maskKey(legacy) });
        saveKeys();
      }
    } catch {}
    renderKeysUI();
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
    if (ready > 0) {
      badge.classList.add('pill-ok');
      badge.textContent = `🔑 ${ready} Ready`;
      $('homeKeySub').textContent = `Gemini Key ${ready} ခု အသင့်ဖြစ်နေပါပြီ (Auto-Rotate Active)`;
    } else {
      badge.classList.add('pill-warn');
      badge.textContent = state.keys.length ? `🔑 ${state.keys.length} Keys` : '🔑 Add Key';
      $('homeKeySub').textContent = 'Google AI Studio Key ၁ ခုထက်ပိုထည့်ပြီး Auto-Rotate သုံးနိုင်ပါတယ်';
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
        <div class="row">
          <span class="key-mask">${item.masked || maskKey(item.key)}</span>
          ${stBadge}
        </div>
        <button type="button" class="secondary-btn" data-delkey="${idx}" style="padding:6px 10px;font-size:0.74rem;">✕</button>
      `;
      list.appendChild(div);
    });

    list.querySelectorAll('[data-delkey]').forEach((b) => {
      b.addEventListener('click', () => {
        state.keys.splice(Number(b.dataset.delkey), 1);
        saveKeys();
      });
    });
  }

  $('topKeyBadge').addEventListener('click', () => showView('keys'));

  $('addKeyBtn').addEventListener('click', async () => {
    const val = $('newKeyInput').value.trim();
    if (!val) return;
    if (state.keys.some((k) => k.key === val)) {
      $('keysMsg').textContent = '⚠️ ဒီ API Key ကို ထည့်ပြီးသားပါ။';
      return;
    }
    $('keysMsg').textContent = 'Key စစ်ဆေးနေပါတယ်...';
    try {
      const r = await fetch('/api/verify-key', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ api_key: val }),
      });
      const data = await r.json();
      state.keys.push({ key: val, status: data.status || (data.ok ? 'ready' : 'unusable'), masked: maskKey(val) });
      $('newKeyInput').value = '';
      saveKeys();
      $('keysMsg').textContent = data.ok ? '✅ Key အောင်မြင်စွာ ထည့်သွင်းပြီးပါပြီ!' : `⚠️ ${data.error || 'Key မမှန်ပါ'}`;
    } catch (e) {
      $('keysMsg').textContent = `❌ ${e.message}`;
    }
  });

  $('checkAllKeysBtn').addEventListener('click', async () => {
    if (!state.keys.length) return;
    $('keysMsg').textContent = 'Key အားလုံး စစ်ဆေးနေပါတယ်...';
    try {
      const r = await fetch('/api/verify-keys', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ api_keys: state.keys.map((x) => x.key) }),
      });
      const data = await r.json();
      (data.results || []).forEach((res, i) => {
        if (state.keys[i]) state.keys[i].status = res.status;
      });
      saveKeys();
      $('keysMsg').textContent = `✅ စစ်ဆေးပြီးပါပြီ (${data.counts.ready}/${data.total} Ready)`;
    } catch (e) {
      $('keysMsg').textContent = `❌ ${e.message}`;
    }
  });

  function getActiveKeyList() {
    const readyFirst = state.keys.filter((k) => k.status === 'ready').map((k) => k.key);
    const others = state.keys.filter((k) => k.status !== 'ready').map((k) => k.key);
    return [...readyFirst, ...others];
  }

  // ---------- LOAD CONFIG & VOICE CATALOG ----------
  async function loadConfig() {
    try {
      const r = await fetch('/api/config');
      const cfg = await r.json();
      state.voices = cfg.voices || [];
      renderVoices();
    } catch {}
  }

  function renderVoices() {
    const list = $('voiceList');
    list.innerHTML = '';
    const filtered = state.voices.filter((v) => state.voiceFilter === 'all' || v.gender === state.voiceFilter);
    filtered.forEach((v) => {
      const row = document.createElement('div');
      row.className = `voice-row ${state.selectedVoice === v.id ? 'active' : ''}`;
      row.innerHTML = `
        <div class="voice-info">
          <strong>${v.name} <span class="voice-badge">${v.badge}</span></strong>
          <span>${v.subtitle}</span>
        </div>
        <button type="button" class="voice-play-btn" title="Preview Voice">▶</button>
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

  document.querySelectorAll('[data-vfilter]').forEach((b) => {
    b.addEventListener('click', () => {
      state.voiceFilter = b.dataset.vfilter;
      document.querySelectorAll('[data-vfilter]').forEach((x) => x.classList.toggle('active', x === b));
      renderVoices();
    });
  });

  // ---------- IMPORT VIDEO ----------
  document.querySelectorAll('[data-imp]').forEach((b) => {
    b.addEventListener('click', () => {
      state.importSource = b.dataset.imp;
      document.querySelectorAll('[data-imp]').forEach((x) => x.classList.toggle('active', x === b));
      $('impUrlBox').classList.toggle('hidden', state.importSource !== 'url');
      $('impFileBox').classList.toggle('hidden', state.importSource !== 'file');
    });
  });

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
    const m = Math.floor(sec / 60);
    const s = sec % 60;
    return `${m}:${String(s).padStart(2, '0')}`;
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

      // Load immediately into Live Render Studio video stage!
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

  $('openStudioBtn').addEventListener('click', () => {
    if (state.project) showView('studio');
  });

  // ---------- LIVE INTERACTIVE RENDER STUDIO ----------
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

  $('stageScrubber').addEventListener('input', (e) => {
    stageVideo.currentTime = parseFloat(e.target.value || '0');
  });

  // Studio Tool Tabs
  document.querySelectorAll('.tool-tab').forEach((tab) => {
    tab.addEventListener('click', () => {
      document.querySelectorAll('.tool-tab').forEach((t) => t.classList.toggle('active', t === tab));
      document.querySelectorAll('.studio-panel').forEach((p) => p.classList.add('hidden'));
      $(`panel-${tab.dataset.tab}`).classList.remove('hidden');
    });
  });

  // Mode toggle
  document.querySelectorAll('[data-mode]').forEach((b) => {
    b.addEventListener('click', () => {
      state.mode = b.dataset.mode;
      document.querySelectorAll('[data-mode]').forEach((x) => x.classList.toggle('active', x === b));
    });
  });

  // Ratio buttons
  document.querySelectorAll('.ratio-btn').forEach((b) => {
    b.addEventListener('click', () => {
      state.aspectRatio = b.dataset.ratio;
      document.querySelectorAll('.ratio-btn').forEach((x) => x.classList.toggle('active', x === b));
      updateStageVisuals();
    });
  });

  // Live visual sync for Zoom, Mirror, Look, Blur Box, Subtitles, Logo!
  function updateStageVisuals() {
    stageViewport.className = 'stage-viewport';
    if (state.aspectRatio === 'tiktok_9_16') stageViewport.classList.add('ratio-9-16');
    else if (state.aspectRatio === 'square_1_1') stageViewport.classList.add('ratio-1-1');
    else if (state.aspectRatio === 'portrait_4_5') stageViewport.classList.add('ratio-4-5');
    else if (state.aspectRatio === 'portrait_3_4') stageViewport.classList.add('ratio-3-4');

    const z = parseFloat($('stZoom').value || '1');
    const flip = $('stMirror').checked ? -1 : 1;
    stageVideo.style.transform = `scale(${z * flip}, ${z})`;

    const look = $('stLook').value;
    const filterMap = {
      none: 'none',
      copyright_safe: 'contrast(1.05) saturate(1.06)',
      cinema: 'contrast(1.08) saturate(1.06)',
      vivid: 'contrast(1.08) saturate(1.22) brightness(1.03)',
      moody: 'contrast(1.14) saturate(0.85) brightness(0.95)',
    };
    stageVideo.style.filter = filterMap[look] || 'none';

    // Blur Box live preview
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

    // Live Subtitle preview
    const subOn = $('stSubsEnabled').checked;
    liveSubPreview.classList.toggle('hidden', !subOn);
    const sz = parseInt($('stSubSize').value || '100', 10);
    const yPct = parseInt($('stSubY').value || '86', 10);
    liveSubPreview.style.fontSize = `${Math.round(13.5 * (sz / 100))}px`;
    liveSubPreview.style.top = `${yPct}%`;
    liveSubPreview.style.color = state.subColor;
    liveSubPreview.classList.toggle('pill-bg', $('stSubStyle').value === 'cinema_clean');

    // Live Custom Logo preview
    const logoOn = $('stCustomLogo').checked && state.logoUploaded;
    liveLogoOverlay.classList.toggle('hidden', !logoOn);
    if (logoOn) {
      const szMap = { small: '13%', medium: '18%', large: '25%' };
      liveLogoOverlay.style.width = szMap[$('stLogoSize').value] || '18%';
      liveLogoOverlay.style.opacity = $('stLogoOpacity').value || '0.88';
      liveLogoOverlay.style.left = `${state.logoXY.x_pct}%`;
      liveLogoOverlay.style.top = `${state.logoXY.y_pct}%`;
    }
  }

  // Bind sliders & controls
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
  ['stLook', 'stMirror', 'stManualBlur', 'stSubsEnabled', 'stSubStyle', 'stLogoSize', 'stLogoOpacity'].forEach((id) => {
    $(id).addEventListener('change', updateStageVisuals);
  });

  document.querySelectorAll('#colorSwatches .swatch').forEach((sw) => {
    sw.addEventListener('click', () => {
      state.subColor = sw.dataset.color;
      document.querySelectorAll('#colorSwatches .swatch').forEach((s) => s.classList.toggle('active', s === sw));
      updateStageVisuals();
    });
  });

  // Custom Logo Upload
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
    try {
      const r = await fetch(`/api/projects/${state.project.id}/logo`, { method: 'POST', body: fd });
      if (!r.ok) throw new Error('Logo upload failed');
      $('stLogoLabel').textContent = `✅ ${f.name} (ဗီဒီယိုပေါ်မှာ လက်နဲ့ဆွဲရွှေ့နိုင်ပါတယ်)`;
      $('liveLogoImg').src = URL.createObjectURL(f);
      state.logoUploaded = true;
      state.logoXY.custom = true;
      updateStageVisuals();
    } catch (err) {
      $('stLogoLabel').textContent = `❌ ${err.message}`;
    }
  });

  // Touch & Mouse Dragging for Blur Box + Resize Handle + Custom Logo!
  function attachDrag(el, onMove) {
    let dragging = false;
    let startX = 0, startY = 0;
    const down = (e) => {
      if (e.target.id === 'blurResizeHandle') return;
      dragging = true;
      const pt = e.touches ? e.touches[0] : e;
      startX = pt.clientX;
      startY = pt.clientY;
      e.preventDefault();
    };
    const move = (e) => {
      if (!dragging) return;
      const pt = e.touches ? e.touches[0] : e;
      const rect = stageViewport.getBoundingClientRect();
      const dxPct = ((pt.clientX - startX) / rect.width) * 100;
      const dyPct = ((pt.clientY - startY) / rect.height) * 100;
      startX = pt.clientX;
      startY = pt.clientY;
      onMove(dxPct, dyPct);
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

  // Resize handle for Blur Box
  (() => {
    const handle = $('blurResizeHandle');
    let resizing = false, sx = 0, sy = 0;
    const down = (e) => {
      resizing = true;
      const pt = e.touches ? e.touches[0] : e;
      sx = pt.clientX; sy = pt.clientY;
      e.stopPropagation();
      e.preventDefault();
    };
    const move = (e) => {
      if (!resizing) return;
      const pt = e.touches ? e.touches[0] : e;
      const rect = stageViewport.getBoundingClientRect();
      const dx = ((pt.clientX - sx) / rect.width) * 100;
      const dy = ((pt.clientY - sy) / rect.height) * 100;
      sx = pt.clientX; sy = pt.clientY;
      state.blurBox.w_pct = Math.max(15, Math.min(100 - state.blurBox.x_pct, state.blurBox.w_pct + dx));
      state.blurBox.h_pct = Math.max(6, Math.min(60, state.blurBox.h_pct + dy));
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

  // ---------- RUN PIPELINE + AUTO PROGRESS SCREEN ----------
  function buildRunPayload(overrideSegments = null) {
    return {
      api_keys: getActiveKeyList(),
      review_script_first: overrideSegments ? false : $('stReviewFirst').checked,
      segments: overrideSegments,
      mode: state.mode,
      target_language: $('stTargetLang').value,
      dub_style: $('stDubStyle').value,
      narration_tone: $('stTone').value,
      custom_instruction: $('stCustomInst').value.trim(),
      voice_spec: state.selectedVoice,
      voice_speed: parseFloat($('stSpeed').value || '1.20'),
      voice_pitch_hz: parseInt($('stPitch').value || '0', 10),
      pause_between_lines: $('stPauseLines').checked,
      allow_edge_fallback: true,
      fallback_edge_voice: 'my-MM-ThihaNeural',
      original_audio_volume: parseInt($('stOrigVol').value || '0', 10) / 100.0,
      aspect_ratio: state.aspectRatio,
      video_zoom: parseFloat($('stZoom').value || '1.0'),
      video_look: $('stLook').value,
      mirror_video: $('stMirror').checked,
      subtitles_enabled: $('stSubsEnabled').checked,
      caption_style: $('stSubStyle').value,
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
      ['Voice', payload.mode === 'subtitles_only' ? 'Original' : `${vObj ? vObj.name : 'Voice'} • ${payload.voice_speed}x`],
      ['Ratio', payload.aspect_ratio.replace('tiktok_', '').replace('youtube_', '').toUpperCase()],
      ['Subtitles', payload.subtitles_enabled ? 'On' : 'Off'],
      ['Blur Box', payload.manual_blur_box ? 'Manual' : (payload.blur_existing_subs ? 'AI Auto' : 'Off')],
      ['Logo Clean', payload.remove_logo ? 'Auto AI' : 'Off'],
      ['Custom Logo', payload.custom_logo_enabled ? 'On' : 'Off'],
    ];
    $('progSettingsGrid').innerHTML = items
      .map(([k, v]) => `<div class="summary-item"><span>${k}</span><strong>${v}</strong></div>`)
      .join('');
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
      } else if (idx === curIdx && job.status !== 'error' && job.status !== 'cancelled') {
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
    if (!overrideSegments && !getActiveKeyList().length) {
      alert('Google AI Studio API Key အနည်းဆုံး ၁ ခု ထည့်ပေးပါ။');
      showView('keys');
      return;
    }

    const payload = buildRunPayload(overrideSegments);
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

        if (job.status === 'awaiting_review') {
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

  // ---------- SCRIPT EDITOR ----------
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
    list.querySelectorAll('input, textarea').forEach((el) => {
      el.addEventListener('input', () => {
        const i = Number(el.dataset.i);
        const f = el.dataset.f;
        state.segments[i][f] = f === 'burmese_text' ? el.value : parseFloat(el.value || '0');
      });
    });
    showView('script');
  }

  $('editScriptAfterBtn').addEventListener('click', () => {
    if (state.segments.length) openScriptEditor({ segments: state.segments });
  });

  $('renderEditedBtn').addEventListener('click', () => {
    if (state.segments.length) launchRun(state.segments);
  });

  // ---------- HOME TOOLS: DOWNLOADER & EPISODE SPLITTER ----------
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
      const r = await fetch('/api/tools/download', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ video_url: url }),
      });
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
        a.innerHTML = `
          <div class="action-icon">🎞️</div>
          <div class="action-copy">
            <strong>Part ${p.part} (${fmtTime(p.start_sec)} – ${fmtTime(p.end_sec)})</strong>
            <span>${p.size_mb} MB • Tap to Save MP4</span>
          </div>
          <span class="action-arrow">⬇️</span>
        `;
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

  loadSavedKeys();
  loadConfig();
})();

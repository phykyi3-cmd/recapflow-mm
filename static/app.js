(() => {
  const LS_KEY = 'recapflow_gemini_api_key';
  let sourceType = 'url';
  let selectedMode = 'burmese_dub_recap';
  let currentJobId = null;
  let pollTimer = null;
  let currentSegments = [];

  const $ = (id) => document.getElementById(id);

  const apiKeyInput = $('apiKeyInput');
  const keyStatusPill = $('keyStatusPill');
  const keyFeedback = $('keyFeedback');
  const apiKeyBody = $('apiKeyBody');

  // Register Service Worker for PWA install
  if ('serviceWorker' in navigator) {
    navigator.serviceWorker.register('/sw.js').catch(() => {});
  }

  async function loadConfig() {
    try {
      const res = await fetch('/api/config');
      const cfg = await res.json();
      $('lanUrlText').textContent = cfg.lan_url || window.location.origin;

      const voiceSel = $('voiceSelect');
      voiceSel.innerHTML = '';
      (cfg.voices || []).forEach((v) => {
        const opt = document.createElement('option');
        opt.value = v.id;
        opt.textContent = v.label;
        voiceSel.appendChild(opt);
      });
    } catch (e) {
      $('lanUrlText').textContent = window.location.origin;
    }
  }

  function updateKeyPill(ok, text) {
    keyStatusPill.classList.remove('status-ok', 'status-warn');
    keyStatusPill.classList.add(ok ? 'status-ok' : 'status-warn');
    keyStatusPill.textContent = text;
  }

  function restoreSavedKey() {
    const saved = localStorage.getItem(LS_KEY) || '';
    if (saved) {
      apiKeyInput.value = saved;
      updateKeyPill(true, '🔑 Key Ready');
      apiKeyBody.classList.add('hidden');
    }
  }

  $('toggleKeyCardBtn').addEventListener('click', () => {
    apiKeyBody.classList.toggle('hidden');
  });

  keyStatusPill.addEventListener('click', () => {
    apiKeyBody.classList.remove('hidden');
    apiKeyInput.focus();
  });

  $('showKeyBtn').addEventListener('click', () => {
    apiKeyInput.type = apiKeyInput.type === 'password' ? 'text' : 'password';
  });

  $('verifyKeyBtn').addEventListener('click', async () => {
    const key = apiKeyInput.value.trim();
    if (!key) {
      keyFeedback.textContent = '⚠️ Google AI Studio API Key အရင်ထည့်ပါ။';
      return;
    }
    keyFeedback.textContent = 'API Key စစ်ဆေးနေပါတယ်...';
    try {
      const res = await fetch('/api/verify-key', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ api_key: key }),
      });
      const data = await res.json();
      if (data.ok) {
        localStorage.setItem(LS_KEY, key);
        const ttsTag = data.has_tts_38 ? 'Gemini 3.8 TTS ✓' : (data.has_tts_25 ? 'Gemini 2.5 TTS ✓' : 'Gemini Vision ✓');
        keyFeedback.textContent = `✅ API Key အသုံးပြုလို့ရပါတယ်! (${ttsTag})`;
        updateKeyPill(true, '🔑 Verified');
        setTimeout(() => apiKeyBody.classList.add('hidden'), 1200);
      } else {
        updateKeyPill(false, '🔑 Invalid');
        keyFeedback.textContent = `❌ ${data.error || 'Key မမှန်ပါ။'}`;
      }
    } catch (err) {
      keyFeedback.textContent = `❌ စစ်ဆေးမှု မအောင်မြင်ပါ: ${err.message}`;
    }
  });

  // Source switcher (Link vs File)
  document.querySelectorAll('.seg-btn').forEach((btn) => {
    btn.addEventListener('click', () => {
      sourceType = btn.dataset.source;
      document.querySelectorAll('.seg-btn').forEach((b) => b.classList.toggle('active', b === btn));
      $('sourceUrlPanel').classList.toggle('hidden', sourceType !== 'url');
      $('sourceFilePanel').classList.toggle('hidden', sourceType !== 'file');
    });
  });

  $('pasteUrlBtn').addEventListener('click', async () => {
    try {
      const txt = await navigator.clipboard.readText();
      if (txt) $('videoUrlInput').value = txt.trim();
    } catch {
      $('videoUrlInput').focus();
    }
  });

  $('videoFileInput').addEventListener('change', (e) => {
    const f = e.target.files?.[0];
    if (f) {
      const mb = (f.size / (1024 * 1024)).toFixed(1);
      $('fileLabel').textContent = `✅ ${f.name} (${mb} MB)`;
    }
  });

  // Mode cards (Subtitles Only vs Burmese Voiceover + Captions)
  document.querySelectorAll('.mode-card').forEach((card) => {
    card.addEventListener('click', () => {
      selectedMode = card.dataset.mode;
      document.querySelectorAll('.mode-card').forEach((c) => c.classList.toggle('active', c === card));
      $('dubOptionsBox').classList.toggle('hidden', selectedMode !== 'burmese_dub_recap');
    });
  });

  // Progressive-disclosure cleanup & branding switches
  $('removeLogoCheck').addEventListener('change', (e) => {
    const el = $('removeLogoOpts');
    if (el) el.classList.toggle('hidden', !e.target.checked && !$('blurOldSubsCheck').checked);
  });
  $('blurOldSubsCheck').addEventListener('change', (e) => {
    const el = $('removeLogoOpts');
    if (el) el.classList.toggle('hidden', !e.target.checked && !$('removeLogoCheck').checked);
  });
  $('customLogoCheck').addEventListener('change', (e) => {
    $('customLogoOpts').classList.toggle('hidden', !e.target.checked);
  });
  $('customLogoFileInput').addEventListener('change', (e) => {
    const f = e.target.files?.[0];
    if (f) {
      $('customLogoFileName').textContent = `✅ ${f.name}`;
      const preview = $('customLogoPreview');
      preview.src = URL.createObjectURL(f);
      preview.classList.remove('hidden');
    }
  });

  // Phone link modal
  $('phoneLinkBtn').addEventListener('click', () => $('phoneModal').classList.remove('hidden'));
  $('closePhoneModal').addEventListener('click', () => $('phoneModal').classList.add('hidden'));
  $('phoneModal').addEventListener('click', (e) => {
    if (e.target === $('phoneModal')) $('phoneModal').classList.add('hidden');
  });
  $('copyLanBtn').addEventListener('click', async () => {
    try {
      await navigator.clipboard.writeText($('lanUrlText').textContent);
      $('copyLanBtn').textContent = 'Copied ✓';
      setTimeout(() => ($('copyLanBtn').textContent = 'Copy'), 1500);
    } catch {}
  });

  function setBusy(busy) {
    $('autoCreateBtn').disabled = busy;
    $('analyzeOnlyBtn').disabled = busy;
    $('renderFromEditorBtn').disabled = busy;
  }

  function showProgress(pct, title, msg, err = '') {
    $('progressCard').classList.remove('hidden');
    $('progressTitle').textContent = title;
    $('progressMessage').textContent = msg;
    $('progressPct').textContent = `${pct}%`;
    $('progressBarFill').style.width = `${pct}%`;
    $('progressSpinner').classList.toggle('hidden', !!err || pct >= 100);
    const errEl = $('errorBanner');
    if (err) {
      errEl.textContent = err;
      errEl.classList.remove('hidden');
    } else {
      errEl.classList.add('hidden');
    }
  }

  function renderSegmentsEditor(job) {
    const analysis = job.analysis || {};
    currentSegments = (job.segments || []).map((s) => ({ ...s }));
    $('analysisTitle').textContent = analysis.title_mm || 'မြန်မာ Script စစ်ဆေးပြင်ဆင်ပါ';
    $('analysisSummary').textContent = analysis.summary_mm || '';

    const chips = $('metaChips');
    chips.innerHTML = '';
    const metaItems = [
      `🌐 ဘာသာစကား: ${analysis.detected_language || 'Auto'}`,
      `🎞️ အပိုင်း: ${currentSegments.length} ခု`,
      job.source_meta ? `⏱️ ${Math.round(job.source_meta.duration)}s` : '',
      selectedMode === 'subtitles_only' ? '💬 စာတန်းထိုး Mode' : '🎙️ မြန်မာအသံ + စာတန်း Mode',
      (analysis.detected_logos || []).length ? `🧹 Logo ${analysis.detected_logos.length} ခု တွေ့ရှိ` : '',
      analysis.detected_subtitle_band?.has_burned_subtitles ? '🌫️ မူရင်းစာတန်း တွေ့ရှိ' : '',
    ].filter(Boolean);
    metaItems.forEach((m) => {
      const span = document.createElement('span');
      span.className = 'chip';
      span.textContent = m;
      chips.appendChild(span);
    });

    const list = $('segmentsList');
    list.innerHTML = '';
    currentSegments.forEach((seg, idx) => {
      const row = document.createElement('div');
      row.className = 'seg-item';
      row.innerHTML = `
        <div class="seg-top">
          <span>#${idx + 1}</span>
          <input type="number" step="0.1" value="${seg.start_sec}" data-idx="${idx}" data-field="start_sec" />
          <span>→</span>
          <input type="number" step="0.1" value="${seg.end_sec}" data-idx="${idx}" data-field="end_sec" />
          <span>sec</span>
        </div>
        ${seg.original_text ? `<div class="seg-orig">${seg.original_text}</div>` : ''}
        <textarea rows="2" data-idx="${idx}" data-field="burmese_text">${seg.burmese_text}</textarea>
      `;
      list.appendChild(row);
    });

    list.querySelectorAll('input, textarea').forEach((el) => {
      el.addEventListener('input', () => {
        const i = Number(el.dataset.idx);
        const f = el.dataset.field;
        currentSegments[i][f] = f === 'burmese_text' ? el.value : parseFloat(el.value || '0');
      });
    });

    $('scriptEditorCard').classList.remove('hidden');
    $('scriptEditorCard').scrollIntoView({ behavior: 'smooth', block: 'start' });
  }

  function showResult(job) {
    const out = job.output || {};
    const engines = (out.tts_engines_used || []).join(', ');
    const metaParts = [
      `${out.width || ''}x${out.height || ''}`,
      `${Math.round(out.duration || 0)}s`,
      `${out.size_mb || 0} MB`,
      engines ? `Voice: ${engines}` : 'Original Audio + Burmese Captions',
      out.removed_logo_count ? `Logo Removed (${out.removed_logo_count})` : '',
      out.blurred_old_subs ? 'Old Subs Blurred' : '',
      out.custom_logo_applied ? 'Custom Logo Added' : '',
    ].filter(Boolean);
    $('resultMetaText').textContent = metaParts.join(' • ');

    const vUrl = `${job.video_url}?t=${Date.now()}`;
    const videoEl = $('resultVideo');
    videoEl.src = vUrl;
    videoEl.load();

    $('downloadMp4Btn').href = `${job.video_url}?download=1`;
    $('downloadSrtBtn').href = job.srt_url;

    $('resultCard').classList.remove('hidden');
    $('resultCard').scrollIntoView({ behavior: 'smooth', block: 'start' });
  }

  function startPolling(jobId) {
    if (pollTimer) clearInterval(pollTimer);
    pollTimer = setInterval(async () => {
      try {
        const res = await fetch(`/api/jobs/${jobId}`);
        if (!res.ok) return;
        const job = await res.json();

        const titleMap = {
          queued: 'စတင်နေပါတယ်...',
          downloading: 'ဗီဒီယို ရယူနေပါတယ်...',
          analyzing: 'Gemini AI ဗီဒီယိုကြည့်နေပါတယ်...',
          rendering: 'မြန်မာအသံ & စာတန်း Render ထုတ်နေပါတယ်...',
          awaiting_review: 'Script အဆင်သင့် ဖြစ်ပါပြီ!',
          done: 'ဗီဒီယို ပြီးစီးပါပြီ!',
          error: 'အမှား ဖြစ်သွားပါတယ်',
        };

        showProgress(job.progress || 0, titleMap[job.status] || 'လုပ်ဆောင်နေပါတယ်...', job.message || '', job.error || '');

        if (job.status === 'awaiting_review') {
          clearInterval(pollTimer);
          setBusy(false);
          renderSegmentsEditor(job);
        } else if (job.status === 'done') {
          clearInterval(pollTimer);
          setBusy(false);
          if (job.segments?.length) renderSegmentsEditor(job);
          showResult(job);
        } else if (job.status === 'error') {
          clearInterval(pollTimer);
          setBusy(false);
        }
      } catch (e) {
        // transient network hiccup; keep polling
      }
    }, 1300);
  }

  async function submitJob(autoRender) {
    const apiKey = apiKeyInput.value.trim();
    if (!apiKey) {
      apiKeyBody.classList.remove('hidden');
      apiKeyInput.focus();
      keyFeedback.textContent = '⚠️ Google AI Studio API Key အရင်ထည့်ပေးပါ။';
      return;
    }
    localStorage.setItem(LS_KEY, apiKey);

    const urlVal = $('videoUrlInput').value.trim();
    const fileObj = $('videoFileInput').files?.[0];
    if (sourceType === 'url' && !urlVal) {
      alert('ဗီဒီယို Link ထည့်ပေးပါ။');
      $('videoUrlInput').focus();
      return;
    }
    if (sourceType === 'file' && !fileObj) {
      alert('ဖုန်းထဲက ဗီဒီယိုဖိုင် ရွေးပေးပါ။');
      return;
    }

    const fd = new FormData();
    fd.append('api_key', apiKey);
    fd.append('auto_render', String(autoRender));
    fd.append('mode', selectedMode);
    fd.append('dub_style', $('dubStyleSelect').value);
    fd.append('narration_tone', $('toneSelect').value);
    fd.append('voice', $('voiceSelect').value || 'Puck');
    fd.append('tts_engine', $('ttsEngineSelect').value);
    fd.append('edge_voice', $('edgeVoiceSelect').value);
    fd.append('allow_edge_fallback', String($('edgeFallbackCheck').checked));
    fd.append('original_audio_volume', $('origVolumeSelect').value);
    fd.append('caption_style', $('captionStyleSelect').value);
    fd.append('caption_position', $('captionPosSelect').value);
    fd.append('caption_size', $('captionSizeSelect').value);
    fd.append('aspect_ratio', $('aspectRatioSelect').value);
    fd.append('copyright_safe', String($('copyrightSafeCheck').checked));
    fd.append('mirror_video', String($('mirrorVideoCheck').checked));
    fd.append('remove_logo', String($('removeLogoCheck').checked));
    fd.append('logo_region', $('logoRegionSelect').value);
    fd.append('blur_existing_subs', String($('blurOldSubsCheck').checked));
    fd.append('sub_blur_zone', $('subBlurZoneSelect').value);
    fd.append('custom_logo_position', $('customLogoPosSelect').value);
    fd.append('custom_logo_size', $('customLogoSizeSelect').value);
    fd.append('custom_logo_opacity', $('customLogoOpacitySelect').value);
    fd.append('custom_instruction', $('customInstructionInput').value.trim());

    const logoFile = $('customLogoCheck').checked ? $('customLogoFileInput').files?.[0] : null;
    if (logoFile) {
      fd.append('custom_logo_file', logoFile);
    }

    const cStart = $('clipStartInput').value.trim();
    const cEnd = $('clipEndInput').value.trim();
    if (cStart) fd.append('clip_start', cStart);
    if (cEnd) fd.append('clip_end', cEnd);

    if (sourceType === 'url') {
      fd.append('video_url', urlVal);
    } else {
      fd.append('video_file', fileObj);
    }

    setBusy(true);
    $('resultCard').classList.add('hidden');
    $('scriptEditorCard').classList.add('hidden');
    showProgress(4, 'စတင်နေပါတယ်...', 'Server ဆီ ပို့နေပါတယ်...');
    $('progressCard').scrollIntoView({ behavior: 'smooth', block: 'center' });

    try {
      const res = await fetch('/api/jobs/start', { method: 'POST', body: fd });
      const data = await res.json();
      if (!res.ok) {
        throw new Error(data.detail || 'Job စတင်မှု မအောင်မြင်ပါ');
      }
      currentJobId = data.job_id;
      startPolling(currentJobId);
    } catch (err) {
      setBusy(false);
      showProgress(0, 'အမှား ဖြစ်သွားပါတယ်', '', err.message);
    }
  }

  $('autoCreateBtn').addEventListener('click', () => submitJob(true));
  $('analyzeOnlyBtn').addEventListener('click', () => submitJob(false));

  $('renderFromEditorBtn').addEventListener('click', async () => {
    if (!currentJobId || !currentSegments.length) return;
    const apiKey = apiKeyInput.value.trim();
    setBusy(true);
    $('resultCard').classList.add('hidden');
    showProgress(6, 'Render စတင်နေပါတယ်...', 'ပြင်ဆင်ထားတဲ့ Script နဲ့ ဗီဒီယို ဖန်တီးနေပါတယ်...');
    $('progressCard').scrollIntoView({ behavior: 'smooth', block: 'center' });

    try {
      const logoFile = $('customLogoCheck').checked ? $('customLogoFileInput').files?.[0] : null;
      if (logoFile) {
        const lfd = new FormData();
        lfd.append('custom_logo_file', logoFile);
        const lr = await fetch(`/api/jobs/${currentJobId}/logo`, { method: 'POST', body: lfd });
        if (!lr.ok) throw new Error('Logo upload failed');
      }

      const res = await fetch(`/api/jobs/${currentJobId}/render`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          api_key: apiKey,
          mode: selectedMode,
          segments: currentSegments,
          voice: $('voiceSelect').value || 'Puck',
          tts_engine: $('ttsEngineSelect').value,
          edge_voice: $('edgeVoiceSelect').value,
          allow_edge_fallback: $('edgeFallbackCheck').checked,
          original_audio_volume: parseFloat($('origVolumeSelect').value || '0'),
          caption_style: $('captionStyleSelect').value,
          caption_position: $('captionPosSelect').value,
          caption_size: $('captionSizeSelect').value,
          aspect_ratio: $('aspectRatioSelect').value,
          copyright_safe: $('copyrightSafeCheck').checked,
          mirror_video: $('mirrorVideoCheck').checked,
          remove_logo: $('removeLogoCheck').checked,
          logo_region: $('logoRegionSelect').value,
          blur_existing_subs: $('blurOldSubsCheck').checked,
          sub_blur_zone: $('subBlurZoneSelect').value,
          custom_logo_enabled: $('customLogoCheck').checked,
          custom_logo_position: $('customLogoPosSelect').value,
          custom_logo_size: $('customLogoSizeSelect').value,
          custom_logo_opacity: parseFloat($('customLogoOpacitySelect').value || '0.88'),
        }),
      });
      const data = await res.json();
      if (!res.ok) throw new Error(data.detail || 'Render error');
      startPolling(currentJobId);
    } catch (err) {
      setBusy(false);
      showProgress(0, 'Render အမှား', '', err.message);
    }
  });

  loadConfig();
  restoreSavedKey();
})();

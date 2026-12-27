"""RecapFlow Studio 3.0 Pro — All-in-One Mobile AI Movie Recap, Dubbing, Tools & VIP License Server."""
from __future__ import annotations

import hashlib
import json
import math
import os
import re
import shutil
import socket
import subprocess
import threading
import time
import uuid
from pathlib import Path
from typing import Any, Dict, List, Optional

from fastapi import FastAPI, File, Form, Header, HTTPException, Request, UploadFile
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import FileResponse, HTMLResponse, StreamingResponse
import httpx
from fastapi.staticfiles import StaticFiles
from pydantic import BaseModel

from .gemini_engine import (
    TONE_PROMPTS,
    VOICE_CATALOG,
    analyze_video_with_key_pool,
    parse_api_keys,
    synthesize_segment_voice,
    verify_gemini_api_key,
)
from .licensing import (
    ADMIN_PASSCODE,
    PLANS,
    activate_or_create_user_license,
    check_license_status,
    generate_license_batch,
    get_all_settings,
    init_db,
    list_admin_overview,
    review_payment,
    submit_payment,
    update_settings,
)
from .render_engine import render_final_video
from .tools_engine import combine_video_clips, generate_ai_thumbnail
from .transcribe_engine import (
    build_manual_translation_prompt,
    extract_speech_mp3,
    transcribe_with_assemblyai,
    transcribe_with_groq_whisper,
    translate_transcript_with_gemini_pool,
    verify_assemblyai_key,
    verify_groq_key,
)
from .video_downloader import (
    IS_RENDER,
    download_video_url,
    find_ffmpeg,
    prepare_analysis_proxy,
    probe_video,
    trim_video_if_needed,
)

ROOT_DIR = Path(__file__).resolve().parent.parent
STATIC_DIR = ROOT_DIR / "static"
WORKSPACE_DIR = ROOT_DIR / "workspace"
PREVIEW_CACHE_DIR = WORKSPACE_DIR / "_voice_previews"
PAYMENTS_DIR = WORKSPACE_DIR / "_payments"
WORKSPACE_DIR.mkdir(parents=True, exist_ok=True)
PREVIEW_CACHE_DIR.mkdir(parents=True, exist_ok=True)
PAYMENTS_DIR.mkdir(parents=True, exist_ok=True)

app = FastAPI(title="RecapFlow Studio 3.0 Pro", version="3.0.0")
app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"],
    allow_methods=["*"],
    allow_headers=["*"],
)
app.mount("/static", StaticFiles(directory=str(STATIC_DIR)), name="static")

JOBS: Dict[str, Dict[str, Any]] = {}
CANCEL_FLAGS: Dict[str, bool] = {}
JOBS_LOCK = threading.Lock()
JOB_TTL_SECONDS = 3 * 3600


def _cleanup_old_jobs_loop() -> None:
    while True:
        try:
            now = time.time()
            for child in WORKSPACE_DIR.iterdir():
                if not child.is_dir() or child.name.startswith("_"):
                    continue
                if now - child.stat().st_mtime > JOB_TTL_SECONDS:
                    shutil.rmtree(child, ignore_errors=True)
                    with JOBS_LOCK:
                        JOBS.pop(child.name, None)
                        CANCEL_FLAGS.pop(child.name, None)
        except Exception:
            pass
        time.sleep(900)


@app.on_event("startup")
def _on_startup():
    init_db()
    threading.Thread(target=_cleanup_old_jobs_loop, daemon=True).start()


def _get_lan_ip() -> str:
    try:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.connect(("8.8.8.8", 80))
        ip = s.getsockname()[0]
        s.close()
        return ip
    except Exception:
        return "127.0.0.1"


def _safe_filename(name: str, fallback: str = "RecapFlow") -> str:
    clean = re.sub(r"[^\w\-\u1000-\u109F ]+", "", (name or "").strip()).strip().replace(" ", "_")
    return (clean or fallback)[:48]


def _set_job(job_id: str, **updates) -> None:
    with JOBS_LOCK:
        job = JOBS.get(job_id, {})
        job.update(updates)
        job["updated_at"] = round(time.time(), 2)
        JOBS[job_id] = job
        job_dir = WORKSPACE_DIR / job_id
        if job_dir.exists():
            safe_copy = {k: v for k, v in job.items() if k not in ("api_key", "api_keys", "assemblyai_key", "groq_key")}
            try:
                (job_dir / "state.json").write_text(json.dumps(safe_copy, ensure_ascii=False, indent=2), encoding="utf-8")
            except Exception:
                pass


def _get_job(job_id: str) -> Optional[Dict[str, Any]]:
    with JOBS_LOCK:
        if job_id in JOBS:
            return {k: v for k, v in JOBS[job_id].items() if k not in ("api_key", "api_keys", "assemblyai_key", "groq_key")}
    state_file = WORKSPACE_DIR / job_id / "state.json"
    if state_file.exists():
        try:
            data = json.loads(state_file.read_text(encoding="utf-8"))
            with JOBS_LOCK:
                JOBS[job_id] = data
            return data
        except Exception:
            return None
    return None


def _is_cancelled(job_id: str) -> bool:
    with JOBS_LOCK:
        return bool(CANCEL_FLAGS.get(job_id, False))


def _make_thumb(video_path: Path, thumb_path: Path) -> Optional[Path]:
    try:
        subprocess.run(
            [find_ffmpeg(), "-y", "-ss", "1.0", "-i", str(video_path), "-frames:v", "1", "-vf", "scale='min(480,iw)':-2", str(thumb_path)],
            capture_output=True,
            text=True,
            check=True,
        )
        return thumb_path if thumb_path.exists() else None
    except Exception:
        return None


def _extract_server_default_keys() -> List[str]:
    raw = os.environ.get("DEFAULT_GEMINI_API_KEYS") or os.environ.get("DEFAULT_GEMINI_API_KEY") or ""
    return parse_api_keys(raw)


def _check_admin(passcode: str) -> None:
    if (passcode or "").strip() != ADMIN_PASSCODE:
        raise HTTPException(status_code=401, detail="Admin Passcode မမှန်ပါ။")


class VerifyKeyRequest(BaseModel):
    api_key: str


class VerifyKeysPoolRequest(BaseModel):
    api_keys: List[str]


class LicenseCheckRequest(BaseModel):
    code: str = ""


class VoicePreviewRequest(BaseModel):
    voice_spec: str = "edge:my-MM-ThihaNeural"
    speed: float = 1.20
    pitch_hz: int = 0
    api_keys: List[str] = []
    text: str = "မင်္ဂလာပါ၊ ဒီဇာတ်ကားထဲမှာ ဘယ်သူမှ မထင်မှတ်ထားတဲ့ လျှို့ဝှက်ချက်ကြီးတစ်ခု ရှိနေပါတယ်။"


class ProjectRunRequest(BaseModel):
    api_keys: List[str] = []
    assemblyai_key: str = ""
    groq_key: str = ""
    transcribe_engine: str = "auto"  # auto | groq | assemblyai | gemini
    license_code: str = ""
    review_script_first: bool = False
    manual_translate_mode: bool = False
    segments: Optional[List[Dict[str, Any]]] = None
    # Step 3: Translation / Script
    mode: str = "burmese_dub_recap"  # subtitles_only | burmese_dub_recap
    target_language: str = "myanmar"
    dub_style: str = "recap"  # recap | dub
    narration_tone: str = "viral_recap"
    custom_instruction: str = ""
    # Step 4: Voice Over
    voice_spec: str = "edge:my-MM-ThihaNeural"
    voice_speed: float = 1.20
    voice_pitch_hz: int = 0
    pause_between_lines: bool = True
    allow_edge_fallback: bool = True
    fallback_edge_voice: str = "my-MM-ThihaNeural"
    original_audio_volume: float = 0.0
    sfx_ducking: bool = False
    # Step 5: Interactive Render Studio
    fast_render: bool = False
    aspect_ratio: str = "original"
    video_zoom: float = 1.0
    video_look: str = "none"
    mirror_video: bool = False
    subtitles_enabled: bool = True
    subtitle_black_box: bool = False
    caption_style: str = "viral_yellow"
    caption_color: str = "#FFE233"
    caption_position: str = "bottom"
    subtitle_y_pct: Optional[float] = 86.0
    caption_size_pct: int = 100
    chunk_mode: str = "short"
    remove_logo: bool = True
    logo_region: str = "auto"
    blur_existing_subs: bool = True
    sub_blur_zone: str = "auto"
    blur_strength: int = 14
    manual_blur_box: Optional[Dict[str, Any]] = None
    custom_logo_enabled: bool = False
    custom_logo_position: str = "top_right"
    custom_logo_xy: Optional[List[float]] = None
    custom_logo_size: str = "medium"
    custom_logo_opacity: float = 0.9


class ToolDownloadRequest(BaseModel):
    video_url: str


class AdminAuthReq(BaseModel):
    passcode: str


class AdminGenKeysReq(BaseModel):
    passcode: str
    prefix: str = "FREE"
    days: int = 3
    count: int = 10
    max_uses: int = 1
    note: str = ""


class AdminReviewPaymentReq(BaseModel):
    passcode: str
    payment_id: str
    approve: bool = True


class AdminSettingsReq(BaseModel):
    passcode: str
    updates: Dict[str, str]


@app.get("/", response_class=HTMLResponse)
def index():
    return FileResponse(STATIC_DIR / "index.html")


@app.get("/manifest.json")
def manifest():
    return FileResponse(STATIC_DIR / "manifest.json", media_type="application/manifest+json")


@app.get("/sw.js")
def service_worker():
    return FileResponse(STATIC_DIR / "sw.js", media_type="application/javascript")


@app.get("/api/health")
def health():
    return {"ok": True, "service": "recapflow-studio", "version": "3.0.0"}


@app.get("/api/config")
def get_config(request: Request):
    host = request.headers.get("host") or ""
    proto = request.headers.get("x-forwarded-proto") or request.url.scheme or "http"
    is_local = host.startswith(("127.0.0.1", "localhost", "192.168.", "10."))
    if host and not is_local:
        share_url = f"{proto}://{host}"
    else:
        port = request.url.port or int(os.environ.get("PORT", "8890"))
        share_url = f"http://{_get_lan_ip()}:{port}"

    settings = get_all_settings()
    return {
        "app_name": "RecapFlow Studio",
        "version": "3.0.0",
        "lan_url": share_url,
        "is_public": not is_local,
        "has_server_default_key": bool(_extract_server_default_keys()),
        "voices": VOICE_CATALOG,
        "tones": list(TONE_PROMPTS.keys()),
        "plans": PLANS,
        "announcement": settings.get("announcement", ""),
        "license_gate_enabled": settings.get("license_gate_enabled", "false") == "true",
        "payment_info": {
            "kbzpay": settings.get("kbzpay_info", ""),
            "wavepay": settings.get("wavepay_info", ""),
            "ayapay": settings.get("ayapay_info", ""),
            "telegram_support": settings.get("telegram_support", ""),
        },
    }


# ---------- API KEY VERIFICATION ----------

@app.post("/api/verify-key")
def api_verify_key(req: VerifyKeyRequest):
    return verify_gemini_api_key(req.api_key)


@app.post("/api/verify-assemblyai")
def api_verify_assemblyai(req: VerifyKeyRequest):
    return verify_assemblyai_key(req.api_key)


@app.post("/api/verify-groq")
def api_verify_groq(req: VerifyKeyRequest):
    return verify_groq_key(req.api_key)


@app.post("/api/verify-keys")
def api_verify_keys(req: VerifyKeysPoolRequest):
    keys = parse_api_keys(req.api_keys)
    results = []
    counts = {"ready": 0, "cooling": 0, "daily": 0, "unusable": 0}
    for k in keys:
        r = verify_gemini_api_key(k)
        st = r.get("status", "unusable")
        counts[st] = counts.get(st, 0) + 1
        results.append(
            {
                "masked": f"••••{k[-4:]}" if len(k) >= 6 else "••••",
                "status": st,
                "ok": r.get("ok", False),
                "has_tts_38": r.get("has_tts_38", False),
                "has_tts_25": r.get("has_tts_25", False),
                "error": r.get("error", ""),
            }
        )
    return {"total": len(keys), "counts": counts, "results": results}


# ---------- LICENSE KEY & VIP SUPPORTER ----------

@app.post("/api/license/status")
def api_license_status(req: LicenseCheckRequest):
    return check_license_status(req.code)


@app.post("/api/license/activate")
def api_license_activate(req: LicenseCheckRequest):
    res = activate_or_create_user_license(req.code)
    if not res.get("ok"):
        raise HTTPException(status_code=400, detail=res.get("error") or "Invalid License Key")
    return res


@app.post("/api/support/submit")
async def api_support_submit(
    license_code: str = Form(""),
    plan_id: str = Form("1m"),
    payment_method: str = Form("KBZPay"),
    payer_name: str = Form(""),
    screenshot: Optional[UploadFile] = File(None),
):
    saved_path = ""
    if screenshot and screenshot.filename:
        ext = Path(screenshot.filename).suffix.lower() or ".jpg"
        if ext not in (".jpg", ".jpeg", ".png", ".webp"):
            ext = ".jpg"
        p = PAYMENTS_DIR / f"slip_{uuid.uuid4().hex[:10]}{ext}"
        with p.open("wb") as f:
            shutil.copyfileobj(screenshot.file, f)
        saved_path = str(p)

    return submit_payment(
        license_code=license_code,
        plan_id=plan_id,
        payment_method=payment_method,
        payer_name=payer_name.strip(),
        screenshot_path=saved_path,
    )


# ---------- OWNER ADMIN PANEL ----------

@app.post("/api/admin/overview")
def api_admin_overview(req: AdminAuthReq):
    _check_admin(req.passcode)
    return list_admin_overview()


@app.post("/api/admin/generate-keys")
def api_admin_gen_keys(req: AdminGenKeysReq):
    _check_admin(req.passcode)
    codes = generate_license_batch(prefix=req.prefix, days=req.days, count=req.count, max_uses=req.max_uses, note=req.note)
    return {"ok": True, "count": len(codes), "codes": codes}


@app.post("/api/admin/review-payment")
def api_admin_review_payment(req: AdminReviewPaymentReq):
    _check_admin(req.passcode)
    res = review_payment(req.payment_id, req.approve)
    if not res.get("ok"):
        raise HTTPException(status_code=404, detail=res.get("error"))
    return res


@app.post("/api/admin/settings")
def api_admin_settings(req: AdminSettingsReq):
    _check_admin(req.passcode)
    return {"ok": True, "settings": update_settings(req.updates)}


@app.get("/api/admin/screenshot/{filename}")
def api_admin_screenshot(filename: str, passcode: str = ""):
    _check_admin(passcode)
    if "/" in filename or ".." in filename:
        raise HTTPException(status_code=400, detail="Invalid filename")
    p = PAYMENTS_DIR / filename
    if not p.exists():
        raise HTTPException(status_code=404, detail="Screenshot not found")
    return FileResponse(p)


# ---------- VOICE PREVIEW ----------

@app.post("/api/voice-preview")
def api_voice_preview(req: VoicePreviewRequest):
    keys = parse_api_keys(req.api_keys) or _extract_server_default_keys()
    cache_key = hashlib.sha1(f"{req.voice_spec}|{req.speed:.2f}|{req.pitch_hz}|{req.text[:60]}".encode("utf-8")).hexdigest()[:16]
    out_mp3 = PREVIEW_CACHE_DIR / f"prev_{cache_key}.mp3"
    if not out_mp3.exists():
        tmp_wav = PREVIEW_CACHE_DIR / f"prev_{cache_key}.wav"
        try:
            synthesize_segment_voice(
                api_keys=keys,
                text=req.text,
                voice_spec=req.voice_spec,
                style="Engaging friendly movie recap host",
                out_wav=tmp_wav,
                speed=req.speed,
                pitch_hz=req.pitch_hz,
                allow_edge_fallback=True,
                fallback_edge_voice="my-MM-ThihaNeural",
                target_sr=24000,
                target_ch=1,
            )
            subprocess.run([find_ffmpeg(), "-y", "-i", str(tmp_wav), "-c:a", "libmp3lame", "-b:a", "96k", str(out_mp3)], capture_output=True, text=True, check=True)
        finally:
            tmp_wav.unlink(missing_ok=True)
    return FileResponse(out_mp3, media_type="audio/mpeg")


# ---------- PROJECT IMPORT & STUDIO PIPELINE ----------

@app.post("/api/projects/import")
async def import_project(
    video_url: str = Form(""),
    video_file: Optional[UploadFile] = File(None),
    project_name: str = Form(""),
    clip_start: Optional[str] = Form(None),
    clip_end: Optional[str] = Form(None),
    license_code: str = Form(""),
):
    if not video_url.strip() and not video_file:
        raise HTTPException(status_code=400, detail="ဗီဒီယို Link ထည့်ပါ သို့မဟုတ် ဖုန်းထဲက ဗီဒီယို တင်ပေးပါ။")

    lic = check_license_status(license_code)
    proj_id = uuid.uuid4().hex[:10]
    proj_dir = WORKSPACE_DIR / proj_id
    proj_dir.mkdir(parents=True, exist_ok=True)

    def _opt_float(v: Optional[str]) -> Optional[float]:
        if v is None or not str(v).strip():
            return None
        try:
            return float(v)
        except Exception:
            return None

    cs, ce = _opt_float(clip_start), _opt_float(clip_end)

    try:
        if video_file and video_file.filename:
            ext = Path(video_file.filename).suffix.lower() or ".mp4"
            if ext not in (".mp4", ".mov", ".mkv", ".webm", ".m4v"):
                ext = ".mp4"
            raw_path = proj_dir / f"source{ext}"
            with raw_path.open("wb") as out_f:
                shutil.copyfileobj(video_file.file, out_f)
            if ext != ".mp4":
                mp4_path = proj_dir / "source.mp4"
                subprocess.run(
                    [find_ffmpeg(), "-y", "-i", str(raw_path), "-threads", "2", "-c:v", "libx264", "-preset", "ultrafast", "-crf", "22", "-c:a", "aac", "-movflags", "+faststart", str(mp4_path)],
                    capture_output=True,
                    text=True,
                    check=True,
                )
                src_video = mp4_path
            else:
                src_video = raw_path
            meta = probe_video(src_video)
            meta["title"] = project_name.strip() or Path(video_file.filename).stem
        else:
            src_video, meta = download_video_url(video_url.strip(), proj_dir, clip_start=cs, clip_end=ce)
            if project_name.strip():
                meta["title"] = project_name.strip()

        if (cs is not None or ce is not None) and not meta.get("already_trimmed"):
            trimmed = proj_dir / "source_trimmed.mp4"
            src_video = trim_video_if_needed(src_video, trimmed, clip_start=cs, clip_end=ce)
            meta = probe_video(src_video)
            if project_name.strip():
                meta["title"] = project_name.strip()

        if lic.get("gate_enabled") and meta["duration"] > lic.get("max_duration_sec", 1200):
            raise RuntimeError(f"Basic Plan မှာ အများဆုံး {lic['max_duration_sec']//60} မိနစ်အထိပဲ ရပါတယ်။ VIP License Key ထည့်ပြီး ၃ နာရီခွဲအထိ သုံးနိုင်ပါတယ်!")

        thumb = _make_thumb(src_video, proj_dir / "thumb.jpg")
        title = (project_name.strip() or meta.get("title") or f"Project-{proj_id[:6]}")[:70]

        _set_job(
            proj_id,
            id=proj_id,
            title=title,
            status="imported",
            progress=100,
            message="ဗီဒီယို Import ပြီးပါပြီ!",
            source_video=str(src_video),
            source_meta=meta,
            source_url=f"/api/projects/{proj_id}/source",
            thumb_url=f"/api/projects/{proj_id}/thumb" if thumb else None,
            step_timers={},
            created_at=round(time.time(), 2),
        )
        return _get_job(proj_id)
    except Exception as exc:
        shutil.rmtree(proj_dir, ignore_errors=True)
        raise HTTPException(status_code=400, detail=str(exc))


@app.get("/api/projects/{proj_id}/source")
def get_project_source(proj_id: str):
    job = _get_job(proj_id)
    if not job or not job.get("source_video"):
        raise HTTPException(status_code=404, detail="Source video not found")
    p = Path(job["source_video"])
    if not p.exists():
        raise HTTPException(status_code=404, detail="Source video missing")
    return FileResponse(p, media_type="video/mp4")


@app.get("/api/projects/{proj_id}/thumb")
def get_project_thumb(proj_id: str):
    p = WORKSPACE_DIR / proj_id / "thumb.jpg"
    if not p.exists():
        raise HTTPException(status_code=404, detail="Thumb not found")
    return FileResponse(p, media_type="image/jpeg")


@app.post("/api/projects/{proj_id}/logo")
async def upload_project_logo(proj_id: str, custom_logo_file: UploadFile = File(...)):
    job = _get_job(proj_id)
    if not job:
        raise HTTPException(status_code=404, detail="Project not found")
    proj_dir = WORKSPACE_DIR / proj_id
    lext = Path(custom_logo_file.filename or "logo.png").suffix.lower() or ".png"
    if lext not in (".png", ".jpg", ".jpeg", ".webp"):
        lext = ".png"
    logo_path = proj_dir / f"custom_logo{lext}"
    with logo_path.open("wb") as lf:
        shutil.copyfileobj(custom_logo_file.file, lf)
    _set_job(proj_id, custom_logo_path=str(logo_path))
    return {"ok": True, "filename": logo_path.name}


@app.post("/api/projects/{proj_id}/font")
async def upload_project_font(proj_id: str, font_file: UploadFile = File(...), font_name: str = Form("")):
    job = _get_job(proj_id)
    if not job:
        raise HTTPException(status_code=404, detail="Project not found")
    proj_dir = WORKSPACE_DIR / proj_id
    fext = Path(font_file.filename or "custom.ttf").suffix.lower() or ".ttf"
    if fext not in (".ttf", ".otf"):
        raise HTTPException(status_code=400, detail="TTF သို့မဟုတ် OTF Font ဖိုင်ပဲ တင်လို့ရပါတယ်။")
    fpath = proj_dir / f"custom_font{fext}"
    with fpath.open("wb") as ff:
        shutil.copyfileobj(font_file.file, ff)
    inferred = font_name.strip() or Path(font_file.filename or "CustomFont").stem.replace("-", " ").replace("_", " ")
    _set_job(proj_id, custom_font_path=str(fpath), custom_font_name=inferred)
    return {"ok": True, "font_name": inferred}


@app.post("/api/projects/{proj_id}/cancel")
def cancel_project(proj_id: str):
    with JOBS_LOCK:
        CANCEL_FLAGS[proj_id] = True
    _set_job(proj_id, status="cancelled", message="လုပ်ငန်းကို ရပ်တန့်လိုက်ပါပြီ။")
    return {"ok": True}


def _run_project_worker(proj_id: str, req: ProjectRunRequest) -> None:
    proj_dir = WORKSPACE_DIR / proj_id
    t_total0 = time.time()
    timers: Dict[str, Any] = {}

    try:
        state = _get_job(proj_id)
        if not state or not state.get("source_video"):
            raise RuntimeError("Project source video not found.")
        src_video = Path(state["source_video"])
        meta = state.get("source_meta") or probe_video(src_video)

        keys = parse_api_keys(req.api_keys) or _extract_server_default_keys()
        segments = req.segments
        analysis = state.get("analysis") or {}

        # Steps 2 & 3: Transcribe (Groq Whisper / AssemblyAI / Gemini Direct) + Translate/Retell
        if not segments:
            t_tr0 = time.time()
            use_groq = bool(req.groq_key.strip()) and req.transcribe_engine in ("auto", "groq")
            use_aai = (not use_groq) and bool(req.assemblyai_key.strip()) and req.transcribe_engine in ("auto", "assemblyai")

            if (use_groq or use_aai) and meta.get("has_audio"):
                _set_job(proj_id, status="transcribing", active_step="transcribe", progress=12, message="အသံဖိုင် ခွဲထုတ်နေပါတယ်...", step_timers=timers)
                speech_mp3 = extract_speech_mp3(src_video, proj_dir / "speech.mp3")
                if _is_cancelled(proj_id):
                    return

                def _tr_cb(msg: str):
                    _set_job(proj_id, status="transcribing", active_step="transcribe", progress=24, message=msg, step_timers=dict(timers))

                if use_groq:
                    tr_res = transcribe_with_groq_whisper(req.groq_key, speech_mp3, progress_cb=_tr_cb)
                else:
                    tr_res = transcribe_with_assemblyai(req.assemblyai_key, speech_mp3, progress_cb=_tr_cb)

                timers["transcribe"] = round(time.time() - t_tr0, 1)
                raw_segs = tr_res["segments"]
                det_lang = tr_res["language"]

                if req.manual_translate_mode:
                    prompt_txt = build_manual_translation_prompt(
                        transcript_segments=raw_segs,
                        mode=req.mode,
                        dub_style=req.dub_style,
                        target_language=req.target_language,
                        narration_tone=req.narration_tone,
                        custom_instruction=req.custom_instruction,
                    )
                    _set_job(
                        proj_id,
                        status="awaiting_manual_paste",
                        active_step="translate",
                        progress=50,
                        manual_prompt=prompt_txt,
                        transcript_engine=tr_res["engine"],
                        step_timers=dict(timers),
                        message=f"{tr_res['engine']} ပြီးပါပြီ! Prompt ကို Copy ယူပြီး AI မှာ ဘာသာပြန်ကာ JSON ပြန်ထည့်ပါ။",
                    )
                    return

                if not keys:
                    raise RuntimeError("ဘာသာပြန်ဖို့ Gemini API Key ထည့်ပါ သို့မဟုတ် Manual Copy-Paste Mode ကို ရွေးပါ။")

                t_tl0 = time.time()
                _set_job(proj_id, status="translating", active_step="translate", progress=40, message=f"{tr_res['engine']} ✓ — Gemini နဲ့ ဘာသာပြန်နေပါတယ်...", step_timers=dict(timers))
                analysis = translate_transcript_with_gemini_pool(
                    api_keys=keys,
                    transcript_segments=raw_segs,
                    duration_sec=meta["duration"],
                    detected_language=det_lang,
                    mode=req.mode,
                    dub_style=req.dub_style,
                    narration_tone=req.narration_tone,
                    target_language=req.target_language,
                    custom_instruction=req.custom_instruction,
                    progress_cb=lambda m: _set_job(proj_id, status="translating", active_step="translate", progress=46, message=m, step_timers=dict(timers)),
                )
                analysis["transcript_engine"] = tr_res["engine"]
                timers["translate"] = round(time.time() - t_tl0, 1)
                segments = analysis["segments"]
            else:
                if not keys:
                    raise RuntimeError("Google AI Studio (Gemini) API Key အနည်းဆုံး ၁ ခု ထည့်ပေးပါ (Keys စာမျက်နှာတွင် ထည့်နိုင်ပါတယ်)။")

                _set_job(proj_id, status="transcribing", active_step="transcribe", progress=12, message="Gemini AI ဆီ ဗီဒီယို ပို့နေပါတယ်...", step_timers=timers)
                proxy = prepare_analysis_proxy(src_video, proj_dir)
                if _is_cancelled(proj_id):
                    return

                def _gem_cb(msg: str):
                    step_now = "translate" if ("Script" in msg or "ဘာသာပြန်" in msg) else "transcribe"
                    if step_now == "translate" and "transcribe" not in timers:
                        timers["transcribe"] = round(time.time() - t_tr0, 1)
                    _set_job(proj_id, status="translating" if step_now == "translate" else "transcribing", active_step=step_now, progress=42 if step_now == "translate" else 24, message=msg, step_timers=dict(timers))

                analysis = analyze_video_with_key_pool(
                    api_keys=keys,
                    proxy_video=proxy,
                    duration_sec=meta["duration"],
                    mode=req.mode,
                    dub_style=req.dub_style,
                    narration_tone=req.narration_tone,
                    target_language=req.target_language,
                    custom_instruction=req.custom_instruction,
                    progress_cb=_gem_cb,
                )
                if "transcribe" not in timers:
                    timers["transcribe"] = round((time.time() - t_tr0) * 0.45, 1)
                timers["translate"] = round(max(1.0, (time.time() - t_tr0) - timers["transcribe"]), 1)
                segments = analysis["segments"]

            _set_job(proj_id, analysis=analysis, segments=segments, step_timers=dict(timers))

            if req.review_script_first:
                _set_job(proj_id, status="awaiting_review", active_step="translate", progress=100, message="Script အဆင်သင့် ဖြစ်ပါပြီ — စစ်ဆေးပြင်ဆင်ပြီး Render ဆက်ထုတ်နိုင်ပါပြီ!", step_timers=dict(timers))
                return

        if _is_cancelled(proj_id):
            return

        # Steps 4 & 5: Voice Over + Interactive Render
        t_vo0 = time.time()
        t_ren0: Optional[float] = None
        saved_logo = state.get("custom_logo_path")
        logo_path = Path(saved_logo) if (req.custom_logo_enabled and saved_logo and Path(saved_logo).exists()) else None
        logo_xy = (float(req.custom_logo_xy[0]), float(req.custom_logo_xy[1])) if (req.custom_logo_xy and len(req.custom_logo_xy) == 2) else None
        saved_font = state.get("custom_font_path")
        font_path = Path(saved_font) if (saved_font and Path(saved_font).exists()) else None
        font_name = state.get("custom_font_name") or "Noto Sans Myanmar"

        def _ren_cb(pct: int, msg: str):
            nonlocal t_ren0
            if pct < 70:
                step_now = "voiceover" if req.mode == "burmese_dub_recap" else "render"
                mapped = int(50 + (pct * 0.25))
            else:
                if t_ren0 is None:
                    t_ren0 = time.time()
                    if req.mode == "burmese_dub_recap":
                        timers["voiceover"] = round(t_ren0 - t_vo0, 1)
                step_now = "render"
                mapped = int(75 + ((pct - 70) / 30.0) * 24)
            _set_job(proj_id, status="rendering" if step_now == "render" else "voicing", active_step=step_now, progress=min(99, mapped), message=msg, step_timers=dict(timers))

        result = render_final_video(
            source_video=src_video,
            segments=segments,
            work_dir=proj_dir,
            mode=req.mode,
            api_keys=keys,
            voice_spec=req.voice_spec,
            voice_speed=req.voice_speed,
            voice_pitch_hz=req.voice_pitch_hz,
            pause_between_lines=req.pause_between_lines,
            allow_edge_fallback=req.allow_edge_fallback,
            fallback_edge_voice=req.fallback_edge_voice,
            original_audio_volume=req.original_audio_volume,
            sfx_ducking=req.sfx_ducking,
            fast_render=req.fast_render,
            subtitles_enabled=req.subtitles_enabled,
            subtitle_black_box=req.subtitle_black_box,
            custom_font_path=font_path,
            custom_font_name=font_name,
            caption_style=req.caption_style,
            caption_color=req.caption_color,
            caption_position=req.caption_position,
            subtitle_y_pct=req.subtitle_y_pct,
            caption_size_pct=req.caption_size_pct,
            chunk_mode=req.chunk_mode,
            aspect_ratio=req.aspect_ratio,
            video_zoom=req.video_zoom,
            video_look=req.video_look,
            mirror_video=req.mirror_video,
            remove_logo=req.remove_logo,
            logo_region=req.logo_region,
            detected_logos=analysis.get("detected_logos"),
            blur_existing_subs=req.blur_existing_subs,
            sub_blur_zone=req.sub_blur_zone,
            blur_strength=req.blur_strength,
            manual_blur_box=req.manual_blur_box,
            detected_subtitle_band=analysis.get("detected_subtitle_band"),
            custom_logo_path=logo_path,
            custom_logo_position=req.custom_logo_position,
            custom_logo_xy=logo_xy,
            custom_logo_size=req.custom_logo_size,
            custom_logo_opacity=req.custom_logo_opacity,
            cancel_check=lambda: _is_cancelled(proj_id),
            progress_cb=_ren_cb,
        )

        timers["render"] = round(time.time() - (t_ren0 or t_vo0), 1)
        timers["total"] = round(time.time() - t_total0, 1)

        _set_job(
            proj_id,
            status="done",
            active_step="done",
            progress=100,
            message="ဗီဒီယို အဆင်သင့် ဖြစ်ပါပြီ!",
            segments=result["segments"],
            output=result,
            step_timers=dict(timers),
            video_url=f"/api/jobs/{proj_id}/video",
            srt_url=f"/api/jobs/{proj_id}/srt",
        )
    except Exception as exc:
        if _is_cancelled(proj_id):
            _set_job(proj_id, status="cancelled", message="လုပ်ငန်းကို ရပ်တန့်လိုက်ပါပြီ။")
        else:
            _set_job(proj_id, status="error", error=str(exc), message=f"အမှား: {exc}")


@app.post("/api/projects/{proj_id}/run")
def run_project(proj_id: str, req: ProjectRunRequest):
    job = _get_job(proj_id)
    if not job:
        raise HTTPException(status_code=404, detail="Project not found")
    with JOBS_LOCK:
        CANCEL_FLAGS[proj_id] = False
    _set_job(proj_id, status="queued", active_step="transcribe", progress=5, error=None, message="Auto Pipeline စတင်နေပါပြီ...", mode=req.mode)
    threading.Thread(target=_run_project_worker, args=(proj_id, req), daemon=True).start()
    return {"job_id": proj_id, "status": "queued"}


@app.get("/api/jobs/{job_id}")
def get_job_status(job_id: str):
    job = _get_job(job_id)
    if not job:
        raise HTTPException(status_code=404, detail="Job not found")
    return job


@app.get("/api/jobs/{job_id}/video")
def get_job_video(job_id: str, download: int = 0):
    mp4 = WORKSPACE_DIR / job_id / "final_output.mp4"
    if not mp4.exists():
        raise HTTPException(status_code=404, detail="Rendered video not ready yet.")
    job = _get_job(job_id) or {}
    fname = f"RecapFlow_{_safe_filename(job.get('title') or job_id)}.mp4"
    headers = {"Content-Disposition": f'attachment; filename="{fname}"'} if download else {}
    return FileResponse(mp4, media_type="video/mp4", headers=headers)


@app.get("/api/jobs/{job_id}/srt")
def get_job_srt(job_id: str):
    srt = WORKSPACE_DIR / job_id / "captions.srt"
    if not srt.exists():
        raise HTTPException(status_code=404, detail="SRT not ready yet.")
    job = _get_job(job_id) or {}
    fname = f"RecapFlow_{_safe_filename(job.get('title') or job_id)}.srt"
    return FileResponse(srt, media_type="text/plain; charset=utf-8", headers={"Content-Disposition": f'attachment; filename="{fname}"'})


# ---------- PRO CREATOR TOOLS ----------

@app.post("/api/tools/download")
def tool_download_link(req: ToolDownloadRequest):
    dl_id = "dl_" + uuid.uuid4().hex[:8]
    dl_dir = WORKSPACE_DIR / dl_id
    try:
        mp4, meta = download_video_url(req.video_url.strip(), dl_dir)
        return {
            "ok": True,
            "id": dl_id,
            "title": meta.get("title") or "Video",
            "duration": meta["duration"],
            "width": meta["width"],
            "height": meta["height"],
            "size_mb": meta["size_mb"],
            "download_url": f"/api/tools/file/{dl_id}/{mp4.name}",
        }
    except Exception as exc:
        shutil.rmtree(dl_dir, ignore_errors=True)
        raise HTTPException(status_code=400, detail=str(exc))


@app.post("/api/tools/split")
async def tool_split_episodes(
    video_url: str = Form(""),
    video_file: Optional[UploadFile] = File(None),
    episode_seconds: int = Form(60),
):
    ep_sec = max(15, min(3600, int(episode_seconds)))
    sp_id = "ep_" + uuid.uuid4().hex[:8]
    sp_dir = WORKSPACE_DIR / sp_id
    sp_dir.mkdir(parents=True, exist_ok=True)
    try:
        if video_file and video_file.filename:
            src = sp_dir / "source.mp4"
            with src.open("wb") as f:
                shutil.copyfileobj(video_file.file, f)
            meta = probe_video(src)
        elif video_url.strip():
            src, meta = download_video_url(video_url.strip(), sp_dir)
        else:
            raise RuntimeError("ဗီဒီယို Link သို့မဟုတ် ဖိုင် ထည့်ပေးပါ။")

        dur = meta["duration"]
        num_parts = min(20, max(1, int(math.ceil(dur / ep_sec))))
        parts = []
        for i in range(num_parts):
            s0 = i * ep_sec
            if s0 >= dur - 0.5:
                break
            part_file = sp_dir / f"part_{i + 1:02d}.mp4"
            # Fast stream copy split first!
            res = subprocess.run(
                [find_ffmpeg(), "-y", "-ss", f"{s0:.2f}", "-i", str(src), "-t", f"{ep_sec:.2f}", "-c", "copy", "-movflags", "+faststart", str(part_file)],
                capture_output=True,
                text=True,
            )
            if res.returncode != 0 or not part_file.exists() or part_file.stat().st_size < 5000:
                subprocess.run(
                    [find_ffmpeg(), "-y", "-ss", f"{s0:.2f}", "-i", str(src), "-t", f"{ep_sec:.2f}", "-threads", "2", "-c:v", "libx264", "-preset", "ultrafast", "-crf", "22", "-c:a", "aac", "-movflags", "+faststart", str(part_file)],
                    capture_output=True,
                    text=True,
                    check=True,
                )
            parts.append(
                {
                    "part": i + 1,
                    "start_sec": s0,
                    "end_sec": round(min(dur, s0 + ep_sec), 1),
                    "size_mb": round(part_file.stat().st_size / (1024 * 1024), 2),
                    "download_url": f"/api/tools/file/{sp_id}/{part_file.name}",
                }
            )
        return {"ok": True, "id": sp_id, "total_duration": dur, "parts": parts}
    except Exception as exc:
        shutil.rmtree(sp_dir, ignore_errors=True)
        raise HTTPException(status_code=400, detail=str(exc))


@app.post("/api/tools/combine")
async def tool_combine_clips(files: List[UploadFile] = File(...)):
    """Lossless fast-merge of up to 30 video clips (faster than CapCut!)."""
    if len(files) < 2:
        raise HTTPException(status_code=400, detail="ပေါင်းမယ့် ဗီဒီယို အနည်းဆုံး ၂ ဖိုင် ရွေးပေးပါ။")
    if len(files) > 30:
        raise HTTPException(status_code=400, detail="အများဆုံး ဗီဒီယို ၃၀ ဖိုင်အထိ ပေါင်းနိုင်ပါတယ်။")

    cid = "cb_" + uuid.uuid4().hex[:8]
    cdir = WORKSPACE_DIR / cid
    cdir.mkdir(parents=True, exist_ok=True)
    try:
        saved: List[Path] = []
        for idx, uf in enumerate(files):
            ext = Path(uf.filename or f"clip_{idx}.mp4").suffix.lower() or ".mp4"
            p = cdir / f"clip_{idx:02d}{ext}"
            with p.open("wb") as out_f:
                shutil.copyfileobj(uf.file, out_f)
            saved.append(p)
        out_mp4 = cdir / "RecapFlow_Combined.mp4"
        info = combine_video_clips(saved, out_mp4, cdir)
        info["download_url"] = f"/api/tools/file/{cid}/{out_mp4.name}"
        return info
    except Exception as exc:
        shutil.rmtree(cdir, ignore_errors=True)
        raise HTTPException(status_code=400, detail=str(exc))


@app.post("/api/tools/thumbnail")
async def tool_thumbnail_maker(
    topic: str = Form(...),
    headline_mm: str = Form(""),
    aspect_ratio: str = Form("16:9"),
    api_keys: str = Form("[]"),
    ref_image: Optional[UploadFile] = File(None),
):
    tid = "th_" + uuid.uuid4().hex[:8]
    tdir = WORKSPACE_DIR / tid
    tdir.mkdir(parents=True, exist_ok=True)
    try:
        ref_path: Optional[Path] = None
        if ref_image and ref_image.filename:
            ref_path = tdir / "ref.jpg"
            with ref_path.open("wb") as f:
                shutil.copyfileobj(ref_image.file, f)
        keys = parse_api_keys(api_keys) or _extract_server_default_keys()
        res = generate_ai_thumbnail(
            api_keys=keys,
            topic=topic.strip(),
            headline_mm=headline_mm.strip(),
            aspect_ratio=aspect_ratio,
            out_dir=tdir,
            ref_frame=ref_path,
        )
        res["image_url"] = f"/api/tools/file/{tid}/thumbnail.jpg"
        return res
    except Exception as exc:
        shutil.rmtree(tdir, ignore_errors=True)
        raise HTTPException(status_code=400, detail=str(exc))


@app.get("/api/tools/file/{folder}/{filename}")
def get_tool_file(folder: str, filename: str):
    if "/" in folder or "\\" in folder or ".." in folder or "/" in filename or ".." in filename:
        raise HTTPException(status_code=400, detail="Invalid path")
    p = WORKSPACE_DIR / folder / filename
    if not p.exists():
        raise HTTPException(status_code=404, detail="File not found")
    media = "image/jpeg" if filename.endswith(".jpg") else "video/mp4"
    return FileResponse(p, media_type=media, headers={"Content-Disposition": f'attachment; filename="{filename}"'})


# ── 24/7 Public APK Download Portal & Streaming Proxy (Works on all ISPs without GitHub CDN blocks) ──
GITHUB_REPO = "phykyi3-cmd/recapflow-mm"
FALLBACK_APK_VERSION = "3.2.4"
_RELEASE_CACHE: Dict[str, Any] = {"ts": 0.0, "data": None}


async def _get_latest_apk_release() -> Dict[str, Any]:
    now = time.time()
    if _RELEASE_CACHE["data"] and now - _RELEASE_CACHE["ts"] < 300:
        return _RELEASE_CACHE["data"]
    fallback = {
        "tag": f"v{FALLBACK_APK_VERSION}-android",
        "version": FALLBACK_APK_VERSION,
        "name": f"RecapFlow Studio {FALLBACK_APK_VERSION} Pro",
        "arm64_name": f"RecapFlow-Studio-{FALLBACK_APK_VERSION}-arm64.apk",
        "arm64_url": f"https://github.com/{GITHUB_REPO}/releases/download/v{FALLBACK_APK_VERSION}-android/RecapFlow-Studio-{FALLBACK_APK_VERSION}-arm64.apk",
        "arm64_size_mb": 93.0,
        "universal_name": f"RecapFlow-Studio-{FALLBACK_APK_VERSION}-universal.apk",
        "universal_url": f"https://github.com/{GITHUB_REPO}/releases/download/v{FALLBACK_APK_VERSION}-android/RecapFlow-Studio-{FALLBACK_APK_VERSION}-universal.apk",
        "universal_size_mb": 269.2,
        "release_url": f"https://github.com/{GITHUB_REPO}/releases/tag/v{FALLBACK_APK_VERSION}-android",
    }
    try:
        async with httpx.AsyncClient(timeout=10.0, follow_redirects=True) as client:
            r = await client.get(
                f"https://api.github.com/repos/{GITHUB_REPO}/releases/latest",
                headers={"Accept": "application/vnd.github+json", "User-Agent": "RecapFlow-Cloud/3.2"},
            )
            if r.status_code == 200:
                j = r.json()
                tag = j.get("tag_name") or fallback["tag"]
                ver = re.sub(r"^v|-android$", "", tag) or FALLBACK_APK_VERSION
                info = dict(fallback)
                info["tag"] = tag
                info["version"] = ver
                info["name"] = j.get("name") or f"RecapFlow Studio {ver} Pro"
                info["release_url"] = j.get("html_url") or fallback["release_url"]
                for a in j.get("assets") or []:
                    aname = str(a.get("name") or "")
                    aurl = str(a.get("browser_download_url") or "")
                    asize = round((a.get("size") or 0) / (1024 * 1024), 1)
                    if aname.endswith("arm64.apk") and aurl:
                        info["arm64_name"] = aname
                        info["arm64_url"] = aurl
                        if asize > 0:
                            info["arm64_size_mb"] = asize
                    elif aname.endswith("universal.apk") and aurl:
                        info["universal_name"] = aname
                        info["universal_url"] = aurl
                        if asize > 0:
                            info["universal_size_mb"] = asize
                _RELEASE_CACHE["ts"] = now
                _RELEASE_CACHE["data"] = info
                return info
    except Exception:
        pass
    return fallback


@app.get("/download", response_class=HTMLResponse)
async def public_apk_download_page():
    rel = await _get_latest_apk_release()
    html = f"""<!doctype html>
<html lang="my">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1" />
  <title>Download RecapFlow Studio v{rel['version']} Pro (Android APK)</title>
  <style>
    * {{ box-sizing: border-box; }}
    body {{
      margin: 0; min-height: 100vh; font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif;
      background: radial-gradient(circle at top, #10203a 0%, #070b16 65%); color: #f3f7ff;
      display: flex; align-items: center; justify-content: center; padding: 20px;
    }}
    .card {{
      width: 100%; max-width: 460px; background: rgba(16, 24, 46, 0.92);
      border: 1px solid rgba(0, 229, 255, 0.28); border-radius: 24px; padding: 28px 22px;
      box-shadow: 0 24px 60px rgba(0, 0, 0, 0.55); text-align: center;
    }}
    .badge {{
      display: inline-block; padding: 6px 14px; border-radius: 999px; font-size: 12px; font-weight: 700;
      background: rgba(0, 229, 255, 0.14); color: #38f2ff; border: 1px solid rgba(0, 229, 255, 0.35);
      margin-bottom: 14px;
    }}
    h1 {{ margin: 0 0 8px; font-size: 24px; letter-spacing: -0.3px; }}
    .sub {{ color: #9db2d6; font-size: 14px; line-height: 1.6; margin: 0 0 22px; }}
    .btn {{
      display: block; width: 100%; padding: 16px 18px; border-radius: 14px; text-decoration: none;
      font-weight: 800; font-size: 16px; margin-bottom: 12px; transition: transform .12s ease;
    }}
    .btn:active {{ transform: scale(0.98); }}
    .btn-primary {{
      background: linear-gradient(135deg, #00e5ff, #00b8d4); color: #04101f;
      box-shadow: 0 10px 26px rgba(0, 229, 255, 0.32);
    }}
    .btn-secondary {{
      background: rgba(255, 255, 255, 0.07); color: #e2ecff; border: 1px solid rgba(255, 255, 255, 0.16);
      font-size: 14px; font-weight: 700;
    }}
    .btn-ghost {{
      background: transparent; color: #7cdfff; border: 1px dashed rgba(0, 229, 255, 0.35);
      font-size: 13px; font-weight: 600;
    }}
    .features {{
      text-align: left; background: rgba(255, 255, 255, 0.04); border-radius: 14px;
      padding: 14px 16px; margin: 18px 0 6px; font-size: 13px; line-height: 1.7; color: #cfe0ff;
    }}
    .note {{ font-size: 12px; color: #8ea4ca; margin-top: 14px; line-height: 1.5; }}
  </style>
</head>
<body>
  <div class="card">
    <div class="badge">⚡ 100% On-Device Android • v{rel['version']} Pro</div>
    <h1>RecapFlow Studio</h1>
    <p class="sub">မြန်မာ Movie Recap • Nara Offline AI Voice • On-Device FFmpeg Render</p>

    <a class="btn btn-primary" href="/download/apk?arch=arm64">
      ⬇ Download APK (Cloud Direct • {rel['arm64_size_mb']} MB)
    </a>
    <a class="btn btn-secondary" href="{rel['arm64_url']}">
      🐙 GitHub Direct Mirror (arm64)
    </a>
    <a class="btn btn-ghost" href="/download/apk?arch=universal">
      📱 Universal APK (ဖုန်းအဟောင်း / 32-bit • {rel['universal_size_mb']} MB)
    </a>

    <div class="features">
      • 🎙 <strong>Nara Offline Burmese AI Voice</strong> — API Key မလိုဘဲ ကြည်လင်ပြတ်သားတဲ့ မြန်မာအသံ<br/>
      • ⚡ <strong>Turbo 10-Min Parallel Pipeline</strong> — ၁ နာရီကျော် ဗီဒီယိုများ ဖုန်းထဲမှာတင် မြန်မြန်ထုတ်နိုင်<br/>
      • 🔐 <strong>1-Tap Update</strong> — အရင်ဗားရှင်း မဖျက်ဘဲ API Key မပျက်ဘဲ တန်း Update တင်နိုင်
    </div>
    <p class="note">
      Install လုပ်တဲ့အခါ "Install unknown apps" တောင်းရင် <strong>Allow</strong> နှိပ်ပေးပါ။<br/>
      Download မစရင် ညာဘက်အပေါ် ⋮ နှိပ်ပြီး <strong>Open in Chrome</strong> ရွေးပေးပါ။
    </p>
  </div>
</body>
</html>"""
    return HTMLResponse(content=html)


@app.api_route("/download/apk", methods=["GET", "HEAD"])
async def public_apk_stream_proxy(request: Request, arch: str = "arm64"):
    """24/7 Cloud streaming proxy for latest Android APK (bypasses ISP GitHub CDN blocks)."""
    rel = await _get_latest_apk_release()
    is_univ = arch.lower() == "universal"
    target_url = rel["universal_url"] if is_univ else rel["arm64_url"]
    filename = rel["universal_name"] if is_univ else rel["arm64_name"]

    fwd_headers = {"User-Agent": "RecapFlow-Cloud/3.2"}
    if "range" in request.headers:
        fwd_headers["Range"] = request.headers["range"]

    client = httpx.AsyncClient(timeout=httpx.Timeout(30.0, read=300.0), follow_redirects=True)
    req = client.build_request("HEAD" if request.method == "HEAD" else "GET", target_url, headers=fwd_headers)
    resp = await client.send(req, stream=True)
    if resp.status_code not in (200, 206):
        await resp.aclose()
        await client.aclose()
        raise HTTPException(status_code=502, detail=f"Upstream APK download error HTTP {resp.status_code}")

    out_headers = {
        "Content-Disposition": f'attachment; filename="{filename}"',
        "Accept-Ranges": "bytes",
        "Cache-Control": "public, max-age=300",
    }
    for h in ("content-length", "content-range"):
        if h in resp.headers:
            out_headers[h.title()] = resp.headers[h]

    if request.method == "HEAD":
        await resp.aclose()
        await client.aclose()
        return StreamingResponse(
            iter(()),
            status_code=resp.status_code,
            media_type="application/vnd.android.package-archive",
            headers=out_headers,
        )

    async def body_iter():
        try:
            async for chunk in resp.aiter_bytes(chunk_size=131072):
                yield chunk
        finally:
            await resp.aclose()
            await client.aclose()

    return StreamingResponse(
        body_iter(),
        status_code=resp.status_code,
        media_type="application/vnd.android.package-archive",
        headers=out_headers,
    )

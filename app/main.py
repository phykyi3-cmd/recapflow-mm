"""RecapFlow MM — Mobile-First AI Movie Recap, Burmese Dubbing & Subtitling FastAPI Server."""
from __future__ import annotations

import json
import os
import shutil
import socket
import threading
import time
import uuid
from pathlib import Path
from typing import Any, Dict, List, Optional

from fastapi import FastAPI, File, Form, HTTPException, Request, UploadFile
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import FileResponse, HTMLResponse, JSONResponse
from fastapi.staticfiles import StaticFiles
from pydantic import BaseModel

from .gemini_engine import GEMINI_VOICES, TONE_PROMPTS, analyze_video_with_gemini, verify_gemini_api_key
from .render_engine import render_final_video
from .video_downloader import download_video_url, prepare_analysis_proxy, probe_video, trim_video_if_needed

ROOT_DIR = Path(__file__).resolve().parent.parent
STATIC_DIR = ROOT_DIR / "static"
WORKSPACE_DIR = ROOT_DIR / "workspace"
WORKSPACE_DIR.mkdir(parents=True, exist_ok=True)

app = FastAPI(title="RecapFlow MM Studio", version="1.0.0")
app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"],
    allow_methods=["*"],
    allow_headers=["*"],
)
app.mount("/static", StaticFiles(directory=str(STATIC_DIR)), name="static")

JOBS: Dict[str, Dict[str, Any]] = {}
JOBS_LOCK = threading.Lock()
JOB_TTL_SECONDS = 2 * 3600  # Auto-clean public user temp files after 2 hours


def _cleanup_old_jobs_loop() -> None:
    while True:
        try:
            now = time.time()
            for child in WORKSPACE_DIR.iterdir():
                if not child.is_dir():
                    continue
                age = now - child.stat().st_mtime
                if age > JOB_TTL_SECONDS:
                    shutil.rmtree(child, ignore_errors=True)
                    with JOBS_LOCK:
                        JOBS.pop(child.name, None)
        except Exception:
            pass
        time.sleep(900)


@app.on_event("startup")
def _start_cleanup_thread():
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


def _set_job(job_id: str, **updates) -> None:
    with JOBS_LOCK:
        job = JOBS.get(job_id, {})
        job.update(updates)
        job["updated_at"] = round(time.time(), 2)
        JOBS[job_id] = job
        # Persist lightweight job state JSON (without API key!)
        job_dir = WORKSPACE_DIR / job_id
        if job_dir.exists():
            safe_copy = {k: v for k, v in job.items() if k != "api_key"}
            try:
                (job_dir / "state.json").write_text(json.dumps(safe_copy, ensure_ascii=False, indent=2), encoding="utf-8")
            except Exception:
                pass


def _get_job(job_id: str) -> Optional[Dict[str, Any]]:
    with JOBS_LOCK:
        if job_id in JOBS:
            return {k: v for k, v in JOBS[job_id].items() if k != "api_key"}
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


class VerifyKeyRequest(BaseModel):
    api_key: str


class RenderJobRequest(BaseModel):
    api_key: str = ""
    mode: str = "burmese_dub_recap"
    segments: List[Dict[str, Any]]
    voice: str = "Puck"
    tts_engine: str = "gemini"
    edge_voice: str = "my-MM-ThihaNeural"
    allow_edge_fallback: bool = True
    original_audio_volume: float = 0.0
    caption_style: str = "viral_yellow"
    caption_position: str = "bottom"
    caption_size: str = "medium"
    aspect_ratio: str = "original"
    copyright_safe: bool = False
    mirror_video: bool = False
    remove_logo: bool = False
    logo_region: str = "auto"
    blur_existing_subs: bool = False
    sub_blur_zone: str = "auto"
    custom_logo_enabled: bool = False
    custom_logo_position: str = "top_right"
    custom_logo_size: str = "medium"
    custom_logo_opacity: float = 0.9


@app.get("/", response_class=HTMLResponse)
def index():
    return FileResponse(STATIC_DIR / "index.html")


@app.get("/manifest.json")
def manifest():
    return FileResponse(STATIC_DIR / "manifest.json", media_type="application/manifest+json")


@app.get("/sw.js")
def service_worker():
    return FileResponse(STATIC_DIR / "sw.js", media_type="application/javascript")


@app.get("/api/config")
def get_config(request: Request):
    host = request.headers.get("host") or ""
    proto = request.headers.get("x-forwarded-proto") or request.url.scheme or "http"
    is_local = host.startswith("127.0.0.1") or host.startswith("localhost") or host.startswith("192.168.") or host.startswith("10.")
    if host and not is_local:
        share_url = f"{proto}://{host}"
    else:
        port = request.url.port or int(os.environ.get("PORT", "8890"))
        share_url = f"http://{_get_lan_ip()}:{port}"
    return {
        "app_name": "RecapFlow MM",
        "lan_url": share_url,
        "is_public": not is_local,
        "voices": GEMINI_VOICES,
        "tones": list(TONE_PROMPTS.keys()),
        "edge_voices": [
            {"id": "my-MM-ThihaNeural", "label": "Thiha — မြန်မာ အမျိုးသားအသံ (Free Edge-TTS)"},
            {"id": "my-MM-NilarNeural", "label": "Nilar — မြန်မာ အမျိုးသမီးအသံ (Free Edge-TTS)"},
        ],
    }


@app.post("/api/verify-key")
def api_verify_key(req: VerifyKeyRequest):
    return verify_gemini_api_key(req.api_key)


def _run_pipeline_worker(
    job_id: str,
    api_key: str,
    video_url: str,
    uploaded_path: Optional[Path],
    auto_render: bool,
    mode: str,
    dub_style: str,
    narration_tone: str,
    analysis_model: str,
    custom_instruction: str,
    clip_start: Optional[float],
    clip_end: Optional[float],
    voice: str,
    tts_engine: str,
    edge_voice: str,
    allow_edge_fallback: bool,
    original_audio_volume: float,
    caption_style: str,
    caption_position: str,
    caption_size: str,
    aspect_ratio: str,
    copyright_safe: bool,
    mirror_video: bool,
    remove_logo: bool,
    logo_region: str,
    blur_existing_subs: bool,
    sub_blur_zone: str,
    custom_logo_path: Optional[Path],
    custom_logo_position: str,
    custom_logo_size: str,
    custom_logo_opacity: float,
) -> None:
    job_dir = WORKSPACE_DIR / job_id
    try:
        # Step 1: Acquire video (URL download or Uploaded file)
        if uploaded_path and uploaded_path.exists():
            _set_job(job_id, status="downloading", progress=12, message="တင်လိုက်တဲ့ ဗီဒီယိုဖိုင်ကို စစ်ဆေးနေပါတယ်...")
            src_video = uploaded_path
            meta = probe_video(src_video)
            meta["title"] = uploaded_path.stem
        else:
            _set_job(job_id, status="downloading", progress=8, message="ဗီဒီယို Link မှ ဒေါင်းလုဒ်ဆွဲနေပါတယ်...")

            def _dl_cb(pct: int, msg: str):
                mapped = int(8 + (pct * 0.22))
                _set_job(job_id, status="downloading", progress=mapped, message=msg)

            src_video, meta = download_video_url(video_url, job_dir, progress_cb=_dl_cb)

        # Optional clip trim
        if clip_start is not None or clip_end is not None:
            _set_job(job_id, status="downloading", progress=32, message="ရွေးထားတဲ့ အချိန်ပိုင်းကို ဖြတ်ထုတ်နေပါတယ်...")
            trimmed = job_dir / "source_trimmed.mp4"
            src_video = trim_video_if_needed(src_video, trimmed, clip_start=clip_start, clip_end=clip_end)
            meta = probe_video(src_video)

        _set_job(
            job_id,
            source_video=str(src_video),
            source_meta=meta,
            status="analyzing",
            progress=36,
            message="Gemini AI ကြည့်ရှုဖို့ ဗီဒီယို ပြင်ဆင်နေပါတယ်...",
        )

        # Step 2: Fast proxy + Gemini multimodal video & audio analysis
        proxy_video = prepare_analysis_proxy(src_video, job_dir)

        def _gem_cb(msg: str):
            cur = JOBS.get(job_id, {}).get("progress", 42)
            _set_job(job_id, status="analyzing", progress=min(62, cur + 8), message=msg)

        analysis = analyze_video_with_gemini(
            api_key=api_key,
            proxy_video=proxy_video,
            duration_sec=meta["duration"],
            mode=mode,
            dub_style=dub_style,
            narration_tone=narration_tone,
            analysis_model=analysis_model,
            custom_instruction=custom_instruction,
            progress_cb=_gem_cb,
        )

        _set_job(
            job_id,
            analysis=analysis,
            segments=analysis["segments"],
            progress=65 if auto_render else 100,
            status="rendering" if auto_render else "awaiting_review",
            message=(
                "Script ရပါပြီ! အသံထုတ်ပြီး ဗီဒီယို Render ဆက်လုပ်နေပါတယ်..."
                if auto_render
                else "AI ခွဲခြမ်းစိတ်ဖြာပြီးပါပြီ! စာသားတွေကို စစ်ဆေးပြင်ဆင်ပြီး Render ထုတ်နိုင်ပါပြီ။"
            ),
        )

        if not auto_render:
            return

        # Step 3: Render final MP4 (Mode 1 Subtitles OR Mode 2 Burmese Voiceover + Captions)
        def _ren_cb(pct: int, msg: str):
            mapped = int(65 + (pct * 0.35))
            _set_job(job_id, status="rendering", progress=min(99, mapped), message=msg)

        result = render_final_video(
            source_video=src_video,
            segments=analysis["segments"],
            work_dir=job_dir,
            mode=mode,
            api_key=api_key,
            voice=voice,
            tts_engine=tts_engine,
            edge_voice=edge_voice,
            allow_edge_fallback=allow_edge_fallback,
            original_audio_volume=original_audio_volume,
            caption_style=caption_style,
            caption_position=caption_position,
            caption_size=caption_size,
            aspect_ratio=aspect_ratio,
            copyright_safe=copyright_safe,
            mirror_video=mirror_video,
            remove_logo=remove_logo,
            logo_region=logo_region,
            detected_logos=analysis.get("detected_logos"),
            blur_existing_subs=blur_existing_subs,
            sub_blur_zone=sub_blur_zone,
            detected_subtitle_band=analysis.get("detected_subtitle_band"),
            custom_logo_path=custom_logo_path,
            custom_logo_position=custom_logo_position,
            custom_logo_size=custom_logo_size,
            custom_logo_opacity=custom_logo_opacity,
            progress_cb=_ren_cb,
        )

        _set_job(
            job_id,
            status="done",
            progress=100,
            message="ဗီဒီယို အဆင်သင့် ဖြစ်ပါပြီ!",
            segments=result["segments"],
            output=result,
            video_url=f"/api/jobs/{job_id}/video",
            srt_url=f"/api/jobs/{job_id}/srt",
        )
    except Exception as exc:
        _set_job(
            job_id,
            status="error",
            error=str(exc),
            message=f"အမှားတစ်ခု ဖြစ်သွားပါတယ်: {exc}",
        )


def _run_render_only_worker(job_id: str, req: RenderJobRequest) -> None:
    job_dir = WORKSPACE_DIR / job_id
    try:
        state = _get_job(job_id)
        if not state or not state.get("source_video"):
            raise RuntimeError("Source video not found for this job.")
        src_video = Path(state["source_video"])
        if not src_video.exists():
            raise RuntimeError("Source video file is missing on disk.")

        def _ren_cb(pct: int, msg: str):
            _set_job(job_id, status="rendering", progress=min(99, max(5, pct)), message=msg)

        analysis = state.get("analysis") or {}
        saved_logo = state.get("custom_logo_path")
        logo_path = Path(saved_logo) if (req.custom_logo_enabled and saved_logo and Path(saved_logo).exists()) else None

        result = render_final_video(
            source_video=src_video,
            segments=req.segments,
            work_dir=job_dir,
            mode=req.mode,
            api_key=req.api_key,
            voice=req.voice,
            tts_engine=req.tts_engine,
            edge_voice=req.edge_voice,
            allow_edge_fallback=req.allow_edge_fallback,
            original_audio_volume=req.original_audio_volume,
            caption_style=req.caption_style,
            caption_position=req.caption_position,
            caption_size=req.caption_size,
            aspect_ratio=req.aspect_ratio,
            copyright_safe=req.copyright_safe,
            mirror_video=req.mirror_video,
            remove_logo=req.remove_logo,
            logo_region=req.logo_region,
            detected_logos=analysis.get("detected_logos"),
            blur_existing_subs=req.blur_existing_subs,
            sub_blur_zone=req.sub_blur_zone,
            detected_subtitle_band=analysis.get("detected_subtitle_band"),
            custom_logo_path=logo_path,
            custom_logo_position=req.custom_logo_position,
            custom_logo_size=req.custom_logo_size,
            custom_logo_opacity=req.custom_logo_opacity,
            progress_cb=_ren_cb,
        )

        _set_job(
            job_id,
            status="done",
            progress=100,
            message="ဗီဒီယို Render ပြီးစီးပါပြီ!",
            segments=result["segments"],
            output=result,
            video_url=f"/api/jobs/{job_id}/video",
            srt_url=f"/api/jobs/{job_id}/srt",
        )
    except Exception as exc:
        _set_job(
            job_id,
            status="error",
            error=str(exc),
            message=f"Render အမှား: {exc}",
        )


@app.post("/api/jobs/start")
async def start_job(
    api_key: str = Form(...),
    video_url: str = Form(""),
    video_file: Optional[UploadFile] = File(None),
    auto_render: bool = Form(True),
    mode: str = Form("burmese_dub_recap"),
    dub_style: str = Form("recap"),
    narration_tone: str = Form("viral_recap"),
    analysis_model: str = Form("gemini-2.5-flash"),
    custom_instruction: str = Form(""),
    clip_start: Optional[str] = Form(None),
    clip_end: Optional[str] = Form(None),
    voice: str = Form("Puck"),
    tts_engine: str = Form("gemini"),
    edge_voice: str = Form("my-MM-ThihaNeural"),
    allow_edge_fallback: bool = Form(True),
    original_audio_volume: float = Form(0.0),
    caption_style: str = Form("viral_yellow"),
    caption_position: str = Form("bottom"),
    caption_size: str = Form("medium"),
    aspect_ratio: str = Form("original"),
    copyright_safe: bool = Form(False),
    mirror_video: bool = Form(False),
    remove_logo: bool = Form(False),
    logo_region: str = Form("auto"),
    blur_existing_subs: bool = Form(False),
    sub_blur_zone: str = Form("auto"),
    custom_logo_file: Optional[UploadFile] = File(None),
    custom_logo_position: str = Form("top_right"),
    custom_logo_size: str = Form("medium"),
    custom_logo_opacity: float = Form(0.9),
):
    api_key = api_key.strip()
    if not api_key:
        raise HTTPException(status_code=400, detail="Google AI Studio API Key ထည့်ပေးပါ။")
    if not video_url.strip() and not video_file:
        raise HTTPException(status_code=400, detail="ဗီဒီယို Link ထည့်ပါ သို့မဟုတ် ဗီဒီယိုဖိုင် တင်ပေးပါ။")

    job_id = uuid.uuid4().hex[:10]
    job_dir = WORKSPACE_DIR / job_id
    job_dir.mkdir(parents=True, exist_ok=True)

    uploaded_path: Optional[Path] = None
    if video_file and video_file.filename:
        ext = Path(video_file.filename).suffix.lower() or ".mp4"
        if ext not in (".mp4", ".mov", ".mkv", ".webm", ".m4v"):
            ext = ".mp4"
        uploaded_path = job_dir / f"uploaded{ext}"
        with uploaded_path.open("wb") as out_f:
            shutil.copyfileobj(video_file.file, out_f)

    custom_logo_path: Optional[Path] = None
    if custom_logo_file and custom_logo_file.filename:
        lext = Path(custom_logo_file.filename).suffix.lower() or ".png"
        if lext not in (".png", ".jpg", ".jpeg", ".webp"):
            lext = ".png"
        custom_logo_path = job_dir / f"custom_logo{lext}"
        with custom_logo_path.open("wb") as lf:
            shutil.copyfileobj(custom_logo_file.file, lf)

    def _opt_float(val: Optional[str]) -> Optional[float]:
        if val is None or not str(val).strip():
            return None
        try:
            return float(val)
        except Exception:
            return None

    _set_job(
        job_id,
        id=job_id,
        mode=mode,
        dub_style=dub_style,
        status="queued",
        progress=3,
        message="လုပ်ငန်း စတင်နေပါပြီ...",
        custom_logo_path=str(custom_logo_path) if custom_logo_path else None,
        created_at=round(time.time(), 2),
    )

    t = threading.Thread(
        target=_run_pipeline_worker,
        kwargs={
            "job_id": job_id,
            "api_key": api_key,
            "video_url": video_url.strip(),
            "uploaded_path": uploaded_path,
            "auto_render": auto_render,
            "mode": mode,
            "dub_style": dub_style,
            "narration_tone": narration_tone,
            "analysis_model": analysis_model,
            "custom_instruction": custom_instruction,
            "clip_start": _opt_float(clip_start),
            "clip_end": _opt_float(clip_end),
            "voice": voice,
            "tts_engine": tts_engine,
            "edge_voice": edge_voice,
            "allow_edge_fallback": allow_edge_fallback,
            "original_audio_volume": original_audio_volume,
            "caption_style": caption_style,
            "caption_position": caption_position,
            "caption_size": caption_size,
            "aspect_ratio": aspect_ratio,
            "copyright_safe": copyright_safe,
            "mirror_video": mirror_video,
            "remove_logo": remove_logo,
            "logo_region": logo_region,
            "blur_existing_subs": blur_existing_subs,
            "sub_blur_zone": sub_blur_zone,
            "custom_logo_path": custom_logo_path,
            "custom_logo_position": custom_logo_position,
            "custom_logo_size": custom_logo_size,
            "custom_logo_opacity": custom_logo_opacity,
        },
        daemon=True,
    )
    t.start()
    return {"job_id": job_id, "status": "queued"}


@app.post("/api/jobs/{job_id}/logo")
async def upload_job_logo(job_id: str, custom_logo_file: UploadFile = File(...)):
    job = _get_job(job_id)
    if not job:
        raise HTTPException(status_code=404, detail="Job not found")
    job_dir = WORKSPACE_DIR / job_id
    job_dir.mkdir(parents=True, exist_ok=True)
    lext = Path(custom_logo_file.filename or "logo.png").suffix.lower() or ".png"
    if lext not in (".png", ".jpg", ".jpeg", ".webp"):
        lext = ".png"
    logo_path = job_dir / f"custom_logo{lext}"
    with logo_path.open("wb") as lf:
        shutil.copyfileobj(custom_logo_file.file, lf)
    _set_job(job_id, custom_logo_path=str(logo_path))
    return {"ok": True, "filename": logo_path.name}


@app.post("/api/jobs/{job_id}/render")
def render_existing_job(job_id: str, req: RenderJobRequest):
    job = _get_job(job_id)
    if not job:
        raise HTTPException(status_code=404, detail="Job not found")
    if req.mode == "burmese_dub_recap" and req.tts_engine == "gemini" and not req.api_key.strip():
        raise HTTPException(status_code=400, detail="Gemini အသံထုတ်ဖို့ API Key ထည့်ပေးပါ။")

    _set_job(job_id, status="rendering", progress=5, message="ပြင်ဆင်ထားတဲ့ Script နဲ့ ဗီဒီယို Render စတင်နေပါပြီ...", mode=req.mode)
    t = threading.Thread(target=_run_render_only_worker, args=(job_id, req), daemon=True)
    t.start()
    return {"job_id": job_id, "status": "rendering"}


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
    headers = {}
    if download:
        headers["Content-Disposition"] = f'attachment; filename="recapflow_{job_id}.mp4"'
    return FileResponse(mp4, media_type="video/mp4", headers=headers)


@app.get("/api/jobs/{job_id}/srt")
def get_job_srt(job_id: str):
    srt = WORKSPACE_DIR / job_id / "captions.srt"
    if not srt.exists():
        raise HTTPException(status_code=404, detail="SRT file not ready yet.")
    return FileResponse(
        srt,
        media_type="text/plain; charset=utf-8",
        headers={"Content-Disposition": f'attachment; filename="recapflow_{job_id}.srt"'},
    )


@app.get("/api/health")
def health():
    return {"ok": True, "service": "recapflow-mm"}

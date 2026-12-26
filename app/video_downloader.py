"""Video Link Downloader (TikTok Cloud Resolver + yt-dlp) + FFprobe Metadata + Fast Analysis Proxy."""
from __future__ import annotations

import json
import os
import shutil
import subprocess
from pathlib import Path
from typing import Callable, Optional
from urllib.parse import urlparse

import httpx
import yt_dlp

IS_RENDER = bool(os.environ.get("RENDER"))


def find_ffmpeg() -> str:
    for cand in (
        str(Path.home() / "bin/ffmpeg"),
        "/opt/homebrew/bin/ffmpeg",
        "/usr/local/bin/ffmpeg",
        shutil.which("ffmpeg") or "",
    ):
        if cand and os.path.exists(cand):
            return cand
    return "ffmpeg"


def find_ffprobe() -> str:
    for cand in (
        str(Path.home() / "bin/ffprobe"),
        "/opt/homebrew/bin/ffprobe",
        "/usr/local/bin/ffprobe",
        shutil.which("ffprobe") or "",
    ):
        if cand and os.path.exists(cand):
            return cand
    return "ffprobe"


def probe_video(video_path: Path) -> dict:
    """Return video duration, resolution, fps, audio presence, and file size."""
    cmd = [
        find_ffprobe(),
        "-v",
        "error",
        "-show_format",
        "-show_streams",
        "-of",
        "json",
        str(video_path),
    ]
    res = subprocess.run(cmd, capture_output=True, text=True, check=True)
    data = json.loads(res.stdout or "{}")
    streams = data.get("streams", [])
    fmt = data.get("format", {})

    v_stream = next((s for s in streams if s.get("codec_type") == "video"), None)
    a_stream = next((s for s in streams if s.get("codec_type") == "audio"), None)
    if not v_stream:
        raise RuntimeError("တင်လိုက်တဲ့ ဖိုင်ထဲမှာ ဗီဒီယို stream မပါဝင်ပါ။")

    width = int(v_stream.get("width", 1280))
    height = int(v_stream.get("height", 720))

    rotation = 0
    for sd in v_stream.get("side_data_list", []):
        if "rotation" in sd:
            try:
                rotation = int(float(sd["rotation"]))
            except Exception:
                pass
    tags = v_stream.get("tags", {}) or {}
    if "rotate" in tags:
        try:
            rotation = int(float(tags["rotate"]))
        except Exception:
            pass
    if abs(rotation) in (90, 270):
        width, height = height, width

    fps = 30.0
    r_fps = v_stream.get("avg_frame_rate") or v_stream.get("r_frame_rate") or "30/1"
    if "/" in r_fps:
        num, den = r_fps.split("/", 1)
        try:
            if float(den) > 0:
                fps = round(float(num) / float(den), 3)
        except Exception:
            fps = 30.0

    duration = float(fmt.get("duration") or v_stream.get("duration") or 0.0)
    size_mb = round(video_path.stat().st_size / (1024 * 1024), 2)

    return {
        "duration": round(duration, 3),
        "width": width,
        "height": height,
        "fps": fps if 1 <= fps <= 120 else 30.0,
        "has_audio": a_stream is not None,
        "size_mb": size_mb,
        "orientation": "vertical" if height > width else ("square" if width == height else "horizontal"),
    }


def trim_video_if_needed(
    video_path: Path,
    out_path: Path,
    clip_start: Optional[float] = None,
    clip_end: Optional[float] = None,
) -> Path:
    """Optionally trim a long movie/video link down to the requested time window."""
    if clip_start is None and clip_end is None:
        return video_path
    start = max(0.0, float(clip_start or 0.0))
    cmd = [find_ffmpeg(), "-y", "-ss", f"{start:.3f}", "-i", str(video_path)]
    if clip_end is not None and float(clip_end) > start:
        cmd += ["-t", f"{float(clip_end) - start:.3f}"]
    cmd += [
        "-threads",
        "2",
        "-c:v",
        "libx264",
        "-preset",
        "ultrafast" if IS_RENDER else "veryfast",
        "-crf",
        "21",
        "-c:a",
        "aac",
        "-b:a",
        "128k",
        "-movflags",
        "+faststart",
        str(out_path),
    ]
    subprocess.run(cmd, capture_output=True, text=True, check=True)
    return out_path


def _is_tiktok_url(url: str) -> bool:
    host = (urlparse(url).hostname or "").lower()
    return any(h in host for h in ("tiktok.com", "douyin.com"))


def _download_tiktok_via_tikwm(
    url: str,
    dest_mp4: Path,
    progress_cb: Optional[Callable[[int, str], None]] = None,
) -> str:
    """Cloud-safe watermark-free TikTok downloader via tikwm.com API (streams to disk)."""
    if progress_cb:
        progress_cb(12, "TikTok ဗီဒီယို Link ကို ချိတ်ဆက်နေပါတယ်...")

    with httpx.Client(timeout=45.0, follow_redirects=True) as client:
        r = client.post(
            "https://www.tikwm.com/api/",
            data={"url": url, "hd": "1"},
            headers={"User-Agent": "Mozilla/5.0 (compatible; RecapFlowMM/1.0)"},
        )
        r.raise_for_status()
        payload = r.json()
        if payload.get("code") != 0 or not payload.get("data"):
            raise RuntimeError(f"TikWM API error: {payload.get('msg') or 'Video unavailable'}")

        data = payload["data"]
        title = str(data.get("title") or "TikTok Video").strip()
        # Prefer standard play on Render Free (lower RAM/faster), HD play locally
        media_url = (data.get("play") or data.get("hdplay")) if IS_RENDER else (data.get("hdplay") or data.get("play"))
        if not media_url:
            raise RuntimeError("TikTok ဗီဒီယို MP4 URL ရှာမတွေ့ပါ (Photo slideshow ဖြစ်နေနိုင်ပါတယ်)။")
        if media_url.startswith("/"):
            media_url = "https://www.tikwm.com" + media_url

        if progress_cb:
            progress_cb(25, "TikTok ဗီဒီယို ဒေါင်းလုဒ်ဆွဲနေပါတယ်...")

        with client.stream("GET", media_url, timeout=120.0) as sr:
            sr.raise_for_status()
            total = int(sr.headers.get("content-length") or 0)
            done = 0
            with dest_mp4.open("wb") as out_f:
                for chunk in sr.iter_bytes(chunk_size=131072):
                    if not chunk:
                        continue
                    out_f.write(chunk)
                    done += len(chunk)
                    if total and progress_cb:
                        pct = int(25 + (done / total) * 70)
                        progress_cb(min(96, pct), f"TikTok ဗီဒီယို ဒေါင်းလုဒ်ဆွဲနေပါတယ် ({min(99, int(done * 100 / total))}%)...")

    if not dest_mp4.exists() or dest_mp4.stat().st_size < 10_000:
        raise RuntimeError("Downloaded TikTok file is empty or corrupted.")
    return title


def _download_direct_mp4(
    url: str,
    dest_mp4: Path,
    progress_cb: Optional[Callable[[int, str], None]] = None,
) -> Optional[str]:
    path_lower = (urlparse(url).path or "").lower()
    if not path_lower.endswith((".mp4", ".mov", ".m4v", ".webm")):
        return None
    with httpx.Client(timeout=120.0, follow_redirects=True) as client:
        with client.stream("GET", url) as sr:
            sr.raise_for_status()
            total = int(sr.headers.get("content-length") or 0)
            done = 0
            with dest_mp4.open("wb") as out_f:
                for chunk in sr.iter_bytes(chunk_size=131072):
                    if not chunk:
                        continue
                    out_f.write(chunk)
                    done += len(chunk)
                    if total and progress_cb:
                        pct = int(15 + (done / total) * 80)
                        progress_cb(min(96, pct), f"ဗီဒီယို ဒေါင်းလုဒ်ဆွဲနေပါတယ် ({min(99, int(done * 100 / total))}%)...")
    return Path(urlparse(url).path).stem or "Direct Video"


def download_video_url(
    url: str,
    out_dir: Path,
    progress_cb: Optional[Callable[[int, str], None]] = None,
    clip_start: Optional[float] = None,
    clip_end: Optional[float] = None,
) -> tuple[Path, dict]:
    """Download video from TikTok, YouTube, Facebook, Instagram, X, or direct MP4 URL."""
    url = url.strip()
    parsed = urlparse(url)
    if parsed.scheme not in ("http", "https"):
        raise ValueError("ဗီဒီယို Link မမှန်ပါ။ http:// သို့မဟုတ် https:// Link ထည့်ပေးပါ။")

    out_dir.mkdir(parents=True, exist_ok=True)
    final_src = out_dir / "source.mp4"

    # Strategy 0: Direct MP4 link
    try:
        direct_title = _download_direct_mp4(url, final_src, progress_cb=progress_cb)
        if direct_title:
            meta = probe_video(final_src)
            meta["title"] = direct_title
            meta["source_url"] = url
            return final_src, meta
    except Exception:
        final_src.unlink(missing_ok=True)

    # Strategy 1: Cloud-safe TikTok resolver (bypasses datacenter IP blocks cleanly!)
    tikwm_err = None
    if _is_tiktok_url(url):
        try:
            title = _download_tiktok_via_tikwm(url, final_src, progress_cb=progress_cb)
            meta = probe_video(final_src)
            meta["title"] = title
            meta["source_url"] = url
            return final_src, meta
        except Exception as exc:
            tikwm_err = str(exc)
            final_src.unlink(missing_ok=True)

    # Strategy 2: yt-dlp with clean default extractor + fallback clients (no deprecated android/ios override!)
    out_tmpl = str(out_dir / "source_video.%(ext)s")
    ffmpeg_dir = str(Path(find_ffmpeg()).parent)
    max_h = 720 if IS_RENDER else 1080

    def _hook(d: dict):
        if not progress_cb:
            return
        if d.get("status") == "downloading":
            total = d.get("total_bytes") or d.get("total_bytes_estimate") or 0
            done = d.get("downloaded_bytes") or 0
            pct = int((done / total) * 100) if total else 35
            progress_cb(min(95, max(5, pct)), f"ဗီဒီယို ဒေါင်းလုဒ်ဆွဲနေပါတယ် ({pct}%)...")
        elif d.get("status") == "finished":
            progress_cb(98, "ဗီဒီယို ဖိုင်ပေါင်းစည်းနေပါတယ်...")

    base_opts = {
        "format": (
            f"bestvideo[height<={max_h}][ext=mp4]+bestaudio[ext=m4a]/"
            f"best[height<={max_h}][ext=mp4]/"
            f"bestvideo[height<={max_h}]+bestaudio/"
            f"best[height<={max_h}]/best"
        ),
        "merge_output_format": "mp4",
        "outtmpl": out_tmpl,
        "ffmpeg_location": ffmpeg_dir,
        "noplaylist": True,
        "quiet": True,
        "no_warnings": True,
        "progress_hooks": [_hook],
        "socket_timeout": 30,
        "retries": 3,
    }
    # Fast partial range download when user specifies Start/End seconds (prevents downloading a 2.5-hr YouTube movie!)
    used_range_trim = False
    if clip_start is not None or clip_end is not None:
        s0 = max(0.0, float(clip_start or 0.0))
        s1 = float(clip_end) if (clip_end is not None and float(clip_end) > s0) else (s0 + 600.0)
        base_opts["download_ranges"] = yt_dlp.utils.download_range_func(None, [(s0, s1)])
        base_opts["force_keyframes_at_cuts"] = True
        used_range_trim = True

    client_profiles = [
        ("default", {}),
        ("android_vr", {"extractor_args": {"youtube": {"player_client": ["android_vr", "tv"]}}}),
        ("web_safari", {"extractor_args": {"youtube": {"player_client": ["web_safari", "mweb"]}}}),
    ]

    info = None
    last_exc = None
    for prof_name, extra in client_profiles:
        # Clean partial files between attempts
        for old in out_dir.glob("source_video.*"):
            old.unlink(missing_ok=True)
        opts = {**base_opts, **extra}
        try:
            with yt_dlp.YoutubeDL(opts) as ydl:
                info = ydl.extract_info(url, download=True)
                break
        except Exception as exc:
            last_exc = exc
            err_l = str(exc).lower()
            # Stop immediately if YouTube explicitly requests human/bot verification on cloud IP
            if "confirm you" in err_l and "not a bot" in err_l:
                break

    if info is None:
        extra = f" (TikTok fallback: {tikwm_err})" if tikwm_err else ""
        err_s = str(last_exc or "")
        if "confirm you" in err_s.lower() or "content isn’t available" in err_s.lower() or "content isn't available" in err_s.lower():
            raise RuntimeError(
                "YouTube က Cloud Server IP တွေကနေ တိုက်ရိုက်ဒေါင်းလုဒ်ဆွဲတာကို ကန့်သတ်ထားပါတယ်။ "
                "ဖုန်းထဲမှာ ဗီဒီယိုကို အရင် Save ပြီး '📱 ဖုန်းထဲမှ တင်မယ်' ကနေ တင်သုံးပါ (သို့မဟုတ် TikTok / Bilibili Link တွေက တိုက်ရိုက်ရပါတယ်)။"
            )
        raise RuntimeError(
            f"ဒီ Link ကို ဒေါင်းလုဒ်ဆွဲမရပါ — ဖုန်းထဲ အရင် Save ပြီး '📱 ဖုန်းထဲမှ တင်မယ်' tab ကနေ တင်သုံးနိုင်ပါတယ်။ ({err_s}{extra})"
        )
    title = (info or {}).get("title") or "Movie Clip"

    candidates = sorted(out_dir.glob("source_video.*"), key=lambda p: p.stat().st_size, reverse=True)
    video_file = next((p for p in candidates if p.suffix.lower() in (".mp4", ".mkv", ".webm", ".mov")), None)
    if not video_file or not video_file.exists():
        raise RuntimeError("ဗီဒီယိုဖိုင် ဒေါင်းလုဒ်မအောင်မြင်ပါ — ဖုန်းထဲမှ တိုက်ရိုက်တင်ကြည့်ပါ။")

    if video_file.suffix.lower() != ".mp4":
        subprocess.run(
            [
                find_ffmpeg(),
                "-y",
                "-i",
                str(video_file),
                "-threads",
                "2",
                "-c:v",
                "libx264",
                "-preset",
                "ultrafast" if IS_RENDER else "veryfast",
                "-crf",
                "22",
                "-c:a",
                "aac",
                "-b:a",
                "128k",
                "-movflags",
                "+faststart",
                str(final_src),
            ],
            capture_output=True,
            text=True,
            check=True,
        )
    else:
        if video_file != final_src:
            shutil.move(str(video_file), str(final_src))

    meta = probe_video(final_src)
    meta["title"] = title
    meta["source_url"] = url
    meta["already_trimmed"] = used_range_trim
    return final_src, meta


def prepare_analysis_proxy(video_path: Path, out_dir: Path) -> Path:
    """Skip slow CPU proxy re-encoding when file can upload directly to Gemini Files API (2GB limit)."""
    meta = probe_video(video_path)
    # Cloud servers (Render) have gigabit upload to Google; uploading 85MB directly takes ~3s vs 5+ min CPU re-encode!
    direct_limit_mb = 180.0 if IS_RENDER else 35.0
    if meta["size_mb"] <= direct_limit_mb and video_path.suffix.lower() == ".mp4":
        return video_path

    proxy = out_dir / "gemini_proxy.mp4"
    scale_filter = "scale='min(480,iw)':-2" if meta["width"] >= meta["height"] else "scale=-2:'min(480,ih)'"
    cmd = [
        find_ffmpeg(),
        "-y",
        "-i",
        str(video_path),
        "-threads",
        "2",
        "-vf",
        scale_filter,
        "-r",
        "2" if meta["duration"] > 120 else "6",
        "-c:v",
        "libx264",
        "-preset",
        "ultrafast",
        "-crf",
        "34",
        "-c:a",
        "aac",
        "-ac",
        "1",
        "-ar",
        "16000",
        "-b:a",
        "48k",
        "-movflags",
        "+faststart",
        str(proxy),
    ]
    subprocess.run(cmd, capture_output=True, text=True, check=True)
    return proxy

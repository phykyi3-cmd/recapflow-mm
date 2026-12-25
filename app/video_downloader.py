"""Video Link Downloader (yt-dlp) + FFprobe Metadata + Fast Analysis Proxy."""
from __future__ import annotations

import json
import os
import shutil
import subprocess
from pathlib import Path
from typing import Callable, Optional
from urllib.parse import urlparse

import yt_dlp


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
        raise RuntimeError("Uploaded/downloaded file does not contain a valid video stream.")

    width = int(v_stream.get("width", 1280))
    height = int(v_stream.get("height", 720))

    # Respect rotation metadata (common for iPhone/Android vertical videos)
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
        "-c:v",
        "libx264",
        "-preset",
        "veryfast",
        "-crf",
        "20",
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


def download_video_url(
    url: str,
    out_dir: Path,
    progress_cb: Optional[Callable[[int, str], None]] = None,
) -> tuple[Path, dict]:
    """Download video from YouTube, TikTok, Facebook, Instagram, X, or direct MP4 URL."""
    url = url.strip()
    parsed = urlparse(url)
    if parsed.scheme not in ("http", "https"):
        raise ValueError("Invalid video URL. Please paste a valid http:// or https:// link.")

    out_dir.mkdir(parents=True, exist_ok=True)
    out_tmpl = str(out_dir / "source_video.%(ext)s")
    ffmpeg_dir = str(Path(find_ffmpeg()).parent)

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

    ydl_opts = {
        "format": (
            "bestvideo[height<=1080][ext=mp4]+bestaudio[ext=m4a]/"
            "best[height<=1080][ext=mp4]/"
            "bestvideo[height<=1080]+bestaudio/"
            "best[height<=1080]/best"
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
        "http_headers": {
            "User-Agent": (
                "Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) "
                "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1"
            )
        },
    }

    with yt_dlp.YoutubeDL(ydl_opts) as ydl:
        info = ydl.extract_info(url, download=True)
        title = (info or {}).get("title") or "Movie Clip"

    candidates = sorted(out_dir.glob("source_video.*"), key=lambda p: p.stat().st_size, reverse=True)
    video_file = next((p for p in candidates if p.suffix.lower() in (".mp4", ".mkv", ".webm", ".mov")), None)
    if not video_file or not video_file.exists():
        raise RuntimeError("Could not download a playable video from that link. Try uploading the MP4 directly.")

    # Normalize non-mp4 to mp4 for universal mobile compatibility
    final_src = out_dir / "source.mp4"
    if video_file.suffix.lower() != ".mp4":
        subprocess.run(
            [
                find_ffmpeg(),
                "-y",
                "-i",
                str(video_file),
                "-c:v",
                "libx264",
                "-preset",
                "veryfast",
                "-crf",
                "21",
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
    return final_src, meta


def prepare_analysis_proxy(video_path: Path, out_dir: Path) -> Path:
    """Create a lightweight 480p MP4 proxy so Gemini Files API uploads 5-10x faster."""
    proxy = out_dir / "gemini_proxy.mp4"
    meta = probe_video(video_path)
    # If already small (< 12 MB), use directly
    if meta["size_mb"] <= 12.0 and video_path.suffix.lower() == ".mp4":
        return video_path

    scale_filter = "scale='min(640,iw)':-2" if meta["width"] >= meta["height"] else "scale=-2:'min(640,ih)'"
    cmd = [
        find_ffmpeg(),
        "-y",
        "-i",
        str(video_path),
        "-vf",
        scale_filter,
        "-r",
        "12",
        "-c:v",
        "libx264",
        "-preset",
        "ultrafast",
        "-crf",
        "30",
        "-c:a",
        "aac",
        "-ac",
        "1",
        "-ar",
        "24000",
        "-b:a",
        "64k",
        "-movflags",
        "+faststart",
        str(proxy),
    ]
    subprocess.run(cmd, capture_output=True, text=True, check=True)
    return proxy

"""Extra Pro Creator Tools: Lossless Combine Clips (up to 30) & AI Movie Recap Thumbnail Maker."""
from __future__ import annotations

import base64
import json
import subprocess
from pathlib import Path
from typing import Dict, List, Optional

import httpx

from .gemini_engine import GEMINI_BASE
from .video_downloader import IS_RENDER, find_ffmpeg, probe_video

FONTS_DIR = Path(__file__).resolve().parent.parent / "assets" / "fonts"


def combine_video_clips(clip_paths: List[Path], out_mp4: Path, work_dir: Path) -> Dict:
    """Fast-merge up to 30 video clips without re-rendering when compatible, with safe fallback."""
    if not clip_paths:
        raise ValueError("ပေါင်းမယ့် ဗီဒီယိုဖိုင် အနည်းဆုံး ၂ ဖိုင် ရွေးပေးပါ။")
    if len(clip_paths) > 30:
        raise ValueError("တစ်ခါတည်း အများဆုံး ဗီဒီယို ၃၀ ဖိုင်အထိ ပေါင်းနိုင်ပါတယ်။")

    list_file = work_dir / "concat_list.txt"
    lines = []
    for p in clip_paths:
        safe = str(p.resolve()).replace("'", "'\\''")
        lines.append(f"file '{safe}'")
    list_file.write_text("\n".join(lines) + "\n", encoding="utf-8")

    # Attempt 1: Ultra-fast lossless stream copy (0 re-encoding — faster than CapCut!)
    fast_cmd = [
        find_ffmpeg(),
        "-y",
        "-f",
        "concat",
        "-safe",
        "0",
        "-i",
        str(list_file),
        "-c",
        "copy",
        "-movflags",
        "+faststart",
        str(out_mp4),
    ]
    res = subprocess.run(fast_cmd, capture_output=True, text=True)
    mode_used = "lossless_copy"

    if res.returncode != 0 or not out_mp4.exists() or out_mp4.stat().st_size < 10_000:
        # Fallback: Normalize mixed resolutions/codecs cleanly into uniform MP4
        mode_used = "normalized_merge"
        first_meta = probe_video(clip_paths[0])
        tw = min(1280 if IS_RENDER else 1920, (first_meta["width"] // 2) * 2)
        th = min(1280 if IS_RENDER else 1920, (first_meta["height"] // 2) * 2)
        norm_paths: List[Path] = []
        for idx, p in enumerate(clip_paths):
            m = probe_video(p)
            np = work_dir / f"norm_{idx:02d}.mp4"
            cmd = [find_ffmpeg(), "-y", "-i", str(p)]
            if not m["has_audio"]:
                cmd += ["-f", "lavfi", "-i", "anullsrc=channel_layout=stereo:sample_rate=48000"]
            cmd += [
                "-vf",
                f"scale={tw}:{th}:force_original_aspect_ratio=decrease,pad={tw}:{th}:(ow-iw)/2:(oh-ih)/2:black,setsar=1,fps=30,format=yuv420p",
                "-map",
                "0:v:0",
                "-map",
                "0:a:0" if m["has_audio"] else "1:a:0",
                "-shortest",
                "-threads",
                "2",
                "-c:v",
                "libx264",
                "-preset",
                "ultrafast",
                "-crf",
                "23",
                "-c:a",
                "aac",
                "-ar",
                "48000",
                "-ac",
                "2",
                str(np),
            ]
            subprocess.run(cmd, capture_output=True, text=True, check=True)
            norm_paths.append(np)

        list_file.write_text("\n".join(f"file '{str(p.resolve())}'" for p in norm_paths) + "\n", encoding="utf-8")
        subprocess.run(fast_cmd, capture_output=True, text=True, check=True)

    meta = probe_video(out_mp4)
    return {
        "ok": True,
        "mode": mode_used,
        "clip_count": len(clip_paths),
        "duration": meta["duration"],
        "width": meta["width"],
        "height": meta["height"],
        "size_mb": meta["size_mb"],
    }


def generate_ai_thumbnail(
    api_keys: List[str],
    topic: str,
    headline_mm: str,
    aspect_ratio: str,
    out_dir: Path,
    ref_frame: Optional[Path] = None,
) -> Dict:
    """Generate a high-CTR Movie Recap thumbnail image + viral title/hashtag pack using Gemini API."""
    out_dir.mkdir(parents=True, exist_ok=True)
    raw_img = out_dir / "thumb_raw.png"
    final_img = out_dir / "thumbnail.jpg"

    is_vert = aspect_ratio == "9:16"
    tw, th = (1080, 1920) if is_vert else (1280, 720)
    generated_by = "cinema_frame"

    # 1. Try Gemini Image Generation if user provided Gemini API key(s)
    img_prompt = (
        f"High-CTR dramatic cinematic movie recap YouTube thumbnail artwork for: {topic}. "
        f"Ultra-sharp intense lighting, teal and amber cinema color grade, dramatic expression, "
        f"clean negative space at bottom for bold Burmese title, NO text or letters inside the artwork, photorealistic movie still."
    )
    if api_keys:
        img_models = ["gemini-2.5-flash-image", "gemini-3.1-flash-image-preview", "gemini-3.1-flash-lite-image"]
        parts: List[Dict] = [{"text": img_prompt}]
        if ref_frame and ref_frame.exists():
            parts.insert(
                0,
                {
                    "inline_data": {
                        "mime_type": "image/jpeg",
                        "data": base64.b64encode(ref_frame.read_bytes()).decode("ascii"),
                    }
                },
            )
        payload = {
            "contents": [{"role": "user", "parts": parts}],
            "generationConfig": {"responseModalities": ["IMAGE", "TEXT"]},
        }
        with httpx.Client(timeout=90.0) as client:
            for k in api_keys[:3]:
                for m in img_models:
                    try:
                        r = client.post(
                            f"{GEMINI_BASE}/v1beta/models/{m}:generateContent",
                            headers={"Content-Type": "application/json", "x-goog-api-key": k},
                            json=payload,
                        )
                        if r.status_code != 200:
                            continue
                        for cand in r.json().get("candidates", []):
                            for part in cand.get("content", {}).get("parts", []):
                                inl = part.get("inlineData") or part.get("inline_data")
                                if inl and inl.get("data"):
                                    raw_img.write_bytes(base64.b64decode(inl["data"]))
                                    generated_by = m
                                    break
                            if raw_img.exists():
                                break
                    except Exception:
                        continue
                    if raw_img.exists():
                        break
                if raw_img.exists():
                    break

    # Fallback base image if no Gemini key or image quota unavailable
    if not raw_img.exists():
        if ref_frame and ref_frame.exists():
            raw_img = ref_frame
            generated_by = "source_frame_graded"
        else:
            subprocess.run(
                [
                    find_ffmpeg(),
                    "-y",
                    "-f",
                    "lavfi",
                    "-i",
                    f"color=c=#0b162a:s={tw}x{th}:d=0.1",
                    "-frames:v",
                    "1",
                    str(raw_img),
                ],
                capture_output=True,
                check=True,
            )
            generated_by = "studio_backdrop"

    # 2. Burn crisp HarfBuzz Burmese viral headline onto the thumbnail via libass!
    local_fonts = out_dir / "fonts"
    if not local_fonts.exists():
        import shutil
        shutil.copytree(FONTS_DIR, local_fonts)

    ass_file = out_dir / "thumb_text.ass"
    text_clean = (headline_mm or topic or "MOVIE RECAP").strip()[:48].replace("\n", "\\N")
    fs = 78 if not is_vert else 74
    ass_file.write_text(
        f"""[Script Info]
ScriptType: v4.00+
PlayResX: {tw}
PlayResY: {th}
WrapStyle: 1
ScaledBorderAndShadow: yes

[V4+ Styles]
Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
Style: Head,Noto Sans Myanmar,{fs},&H0033E2FF,&H00FFFFFF,&H00080A10,&H80000000,1,0,0,0,100,100,0,0,1,6,4,2,50,50,{int(th * 0.08)},1

[Events]
Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
Dialogue: 0,0:00:00.00,0:00:05.00,Head,,0,0,0,,{text_clean}
""",
        encoding="utf-8",
    )

    vf = (
        f"scale={tw}:{th}:force_original_aspect_ratio=increase,crop={tw}:{th},"
        f"eq=contrast=1.10:saturation=1.14,vignette=PI/4,"
        f"ass=thumb_text.ass:fontsdir=fonts"
    )
    subprocess.run(
        [find_ffmpeg(), "-y", "-i", str(raw_img.resolve()), "-vf", vf, "-frames:v", "1", "-q:v", "2", str(final_img.name)],
        cwd=str(out_dir),
        capture_output=True,
        text=True,
        check=True,
    )

    return {
        "ok": True,
        "engine": generated_by,
        "width": tw,
        "height": th,
        "headline": headline_mm or topic,
        "hashtags": "#MovieRecapMM #MyanmarMovieRecap #RecapFlow #ဇာတ်ကားအကျဉ်း #TikTokMM",
    }

"""FFmpeg + libass Myanmar Caption & Burmese Voiceover Dubbing/Recap Render Engine."""
from __future__ import annotations

import math
import shutil
import subprocess
from pathlib import Path
from typing import Callable, Dict, List, Optional, Tuple

import numpy as np
import soundfile as sf

from .gemini_engine import synthesize_segment_voice
from .video_downloader import IS_RENDER, find_ffmpeg, probe_video

SR = 24000 if IS_RENDER else 48000
CH = 1 if IS_RENDER else 2
FONTS_DIR = Path(__file__).resolve().parent.parent / "assets" / "fonts"


def _ass_time(sec: float) -> str:
    sec = max(0.0, float(sec))
    h = int(sec // 3600)
    m = int((sec % 3600) // 60)
    s = int(sec % 60)
    cs = int(round((sec - math.floor(sec)) * 100))
    if cs >= 100:
        cs = 99
    return f"{h}:{m:02d}:{s:02d}.{cs:02d}"


def _srt_time(sec: float) -> str:
    sec = max(0.0, float(sec))
    h = int(sec // 3600)
    m = int((sec % 3600) // 60)
    s = int(sec % 60)
    ms = int(round((sec - math.floor(sec)) * 1000))
    if ms >= 1000:
        ms = 999
    return f"{h:02d}:{m:02d}:{s:02d},{ms:03d}"


def _escape_ass(text: str) -> str:
    return text.replace("\\", "\\\\").replace("{", "\\{").replace("}", "\\}").replace("\n", "\\N")


def _wrap_burmese_caption(text: str, max_chars: int) -> List[str]:
    """Split a long Burmese segment into balanced readable caption chunks."""
    text = " ".join(text.strip().split())
    if not text:
        return []
    if len(text) <= max_chars:
        return [text]

    chunks: List[str] = []
    cur = text
    while len(cur) > max_chars:
        cut = -1
        for i in range(min(len(cur) - 1, max_chars), max(10, max_chars // 2), -1):
            if cur[i] in ("။", "၊", " ", ".", ",", "?", "!"):
                cut = i + (0 if cur[i] == " " else 1)
                break
        if cut <= 0:
            cut = max_chars
        part = cur[:cut].strip()
        if part:
            chunks.append(part)
        cur = cur[cut:].strip()
    if cur:
        chunks.append(cur)
    return chunks


def _format_two_lines(chunk: str, line_len: int) -> str:
    """Wrap a single subtitle chunk cleanly into at most 2 visual lines."""
    if len(chunk) <= line_len:
        return chunk
    mid = len(chunk) // 2
    best = -1
    for dist in range(0, max(6, line_len // 2)):
        for cand in (mid - dist, mid + dist):
            if 6 <= cand < len(chunk) - 4 and chunk[cand] in (" ", "၊", "။"):
                best = cand + (0 if chunk[cand] == " " else 1)
                break
        if best > 0:
            break
    if best > 0:
        return chunk[:best].strip() + "\n" + chunk[best:].strip()
    return chunk


def build_subtitles_files(
    segments: List[Dict],
    out_ass: Path,
    out_srt: Path,
    width: int,
    height: int,
    caption_style: str = "viral_yellow",
    caption_position: str = "bottom",
    caption_size: str = "medium",
) -> Tuple[Path, Path]:
    """Generate both .ass (HarfBuzz Myanmar burn-in) and .srt (downloadable)."""
    is_vertical = height > width
    base_dim = min(width, height)

    size_mult = {"small": 0.84, "medium": 1.0, "large": 1.2}.get(caption_size, 1.0)
    font_size = int(round((base_dim * (0.048 if is_vertical else 0.052)) * size_mult))
    font_size = max(28, min(78, font_size))

    align = {"bottom": 2, "center": 5, "top": 8}.get(caption_position, 2)
    margin_v = int(height * (0.14 if is_vertical else 0.075))
    if caption_position == "center":
        margin_v = 0
    margin_lr = int(width * 0.065)

    # ASS colours are &HAABBGGRR (AA=00 opaque, FF transparent)
    if caption_style == "cinema_clean":
        primary = "&H00FFFFFF"
        outline_col = "&H38080A10"
        back_col = "&H00000000"
        border_style = 3  # Opaque/semi-transparent box pill
        outline = 14
        shadow = 0
    elif caption_style == "dark_box":
        primary = "&H0066E8FF"  # Soft warm gold-yellow on dark box
        outline_col = "&H240A0C12"
        back_col = "&H00000000"
        border_style = 3
        outline = 16
        shadow = 0
    else:  # viral_yellow
        primary = "&H0033E2FF"  # Vivid cinema yellow (#FFE233 in BGR)
        outline_col = "&H00101014"
        back_col = "&H70000000"
        border_style = 1
        outline = max(3, int(font_size * 0.09))
        shadow = 3

    header = f"""[Script Info]
ScriptType: v4.00+
PlayResX: {width}
PlayResY: {height}
WrapStyle: 1
ScaledBorderAndShadow: yes

[V4+ Styles]
Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
Style: Sub,Noto Sans Myanmar,{font_size},{primary},&H00FFFFFF,{outline_col},{back_col},1,0,0,0,100,100,0,0,{border_style},{outline},{shadow},{align},{margin_lr},{margin_lr},{margin_v},1

[Events]
Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
"""
    ass_lines = [header]
    srt_blocks: List[str] = []
    srt_idx = 1

    max_chunk_chars = 56 if is_vertical else 78
    line_len = 28 if is_vertical else 42

    for seg in segments:
        txt = str(seg.get("burmese_text") or "").strip()
        if not txt:
            continue
        s0 = float(seg.get("start_sec", 0.0))
        s1 = max(s0 + 0.4, float(seg.get("end_sec", s0 + 2.5)))

        chunks = _wrap_burmese_caption(txt, max_chars=max_chunk_chars)
        total_len = sum(max(1, len(c)) for c in chunks)
        cur_t = s0

        for ci, ch in enumerate(chunks):
            frac = max(1, len(ch)) / total_len
            ch_end = s1 if ci == len(chunks) - 1 else min(s1, cur_t + (s1 - s0) * frac)
            if ch_end <= cur_t + 0.15:
                ch_end = min(s1, cur_t + 0.35)

            wrapped = _format_two_lines(ch, line_len=line_len)
            ass_text = _escape_ass(wrapped)
            ass_lines.append(
                f"Dialogue: 0,{_ass_time(cur_t)},{_ass_time(ch_end)},Sub,,0,0,0,,{{\\fad(90,80)}}{ass_text}\n"
            )
            srt_blocks.append(f"{srt_idx}\n{_srt_time(cur_t)} --> {_srt_time(ch_end)}\n{wrapped}\n")
            srt_idx += 1
            cur_t = ch_end

    out_ass.write_text("".join(ass_lines), encoding="utf-8")
    out_srt.write_text("\n".join(srt_blocks), encoding="utf-8")
    return out_ass, out_srt


def _time_stretch_wav(in_wav: Path, out_wav: Path, speed: float) -> Path:
    speed = max(0.75, min(1.38, speed))
    subprocess.run(
        [
            find_ffmpeg(),
            "-y",
            "-i",
            str(in_wav),
            "-af",
            f"atempo={speed:.4f}",
            "-ar",
            str(SR),
            "-ac",
            str(CH),
            str(out_wav),
        ],
        capture_output=True,
        text=True,
        check=True,
    )
    return out_wav


def synthesize_and_assemble_burmese_track(
    api_key: str,
    segments: List[Dict],
    video_duration: float,
    work_dir: Path,
    voice: str = "Puck",
    tts_engine: str = "gemini",
    edge_voice: str = "my-MM-ThihaNeural",
    allow_edge_fallback: bool = True,
    progress_cb: Optional[Callable[[int, str], None]] = None,
) -> Tuple[Path, List[Dict], float, List[str]]:
    """Synthesize every Burmese segment and place cleanly on a synced master 48kHz stereo WAV."""
    tts_dir = work_dir / "tts_segments"
    tts_dir.mkdir(parents=True, exist_ok=True)

    synthesized: List[Tuple[Dict, Path]] = []
    engines_used: List[str] = []

    total = len(segments)
    for idx, seg in enumerate(segments):
        if progress_cb:
            pct = int(10 + ((idx / max(1, total)) * 55))
            progress_cb(pct, f"မြန်မာအသံ ထုတ်နေပါတယ် ({idx + 1}/{total})...")

        seg_wav = tts_dir / f"seg_{idx + 1:03d}.wav"
        _, used_engine = synthesize_segment_voice(
            api_key=api_key,
            text=seg["burmese_text"],
            voice=voice,
            style=seg.get("delivery_style") or "Engaging Burmese movie recap narrator",
            out_wav=seg_wav,
            tts_engine=tts_engine,
            edge_voice=edge_voice,
            allow_edge_fallback=allow_edge_fallback,
            batch_idx=idx,
        )
        if used_engine not in engines_used:
            engines_used.append(used_engine)
        synthesized.append((seg, seg_wav))

    # Arrange on timeline with zero overlap + gentle speed-fit
    placements: List[Tuple[float, np.ndarray, Dict]] = []
    cursor_end = 0.0

    for i, (seg, wav_path) in enumerate(synthesized):
        data, sr = sf.read(str(wav_path), dtype="float32", always_2d=True)
        if sr != SR or data.shape[1] != CH:
            resampled = wav_path.with_suffix(".sr.wav")
            subprocess.run(
                [find_ffmpeg(), "-y", "-i", str(wav_path), "-ar", str(SR), "-ac", str(CH), str(resampled)],
                capture_output=True,
                text=True,
                check=True,
            )
            data, _ = sf.read(str(resampled), dtype="float32", always_2d=True)
            resampled.unlink(missing_ok=True)

        seg_dur = len(data) / SR
        desired_start = max(float(seg["start_sec"]), cursor_end + 0.08)

        if i + 1 < len(synthesized):
            next_start = float(synthesized[i + 1][0]["start_sec"])
            available_slot = max(0.0, next_start - desired_start - 0.08)
        else:
            available_slot = max(0.0, (video_duration + 1.5) - desired_start)

        # Smoothly speed up slightly (up to 1.32x) if Burmese speech runs slightly longer than scene slot
        if available_slot >= 1.0 and seg_dur > available_slot * 1.04:
            ratio = min(1.32, seg_dur / available_slot)
            if ratio > 1.04:
                fast_wav = wav_path.with_suffix(".fit.wav")
                _time_stretch_wav(wav_path, fast_wav, ratio)
                data, _ = sf.read(str(fast_wav), dtype="float32", always_2d=True)
                seg_dur = len(data) / SR

        actual_start = desired_start
        actual_end = actual_start + seg_dur
        cursor_end = actual_end

        synced_seg = dict(seg)
        synced_seg["start_sec"] = round(actual_start, 2)
        synced_seg["end_sec"] = round(actual_end, 2)
        placements.append((actual_start, data, synced_seg))

    final_duration = max(video_duration, cursor_end + 0.35)
    total_samples = int(math.ceil(final_duration * SR))
    master = np.zeros((total_samples, CH), dtype=np.float32)

    for start_t, audio_arr, _ in placements:
        s_idx = int(round(start_t * SR))
        e_idx = min(total_samples, s_idx + len(audio_arr))
        if e_idx > s_idx:
            master[s_idx:e_idx] += audio_arr[: e_idx - s_idx, :CH]

    # Soft peak safety
    peak = float(np.max(np.abs(master))) if len(master) else 0.0
    if peak > 0.94:
        master = master * (0.94 / peak)

    master_wav = work_dir / "burmese_voiceover_master.wav"
    sf.write(str(master_wav), master, SR, subtype="PCM_16")
    synced_segments = [p[2] for p in placements]
    return master_wav, synced_segments, final_duration, engines_used


def _compute_target_dims(src_w: int, src_h: int, aspect_ratio: str) -> Tuple[int, int]:
    if aspect_ratio == "tiktok_9_16":
        return (720, 1280) if IS_RENDER else (1080, 1920)
    if aspect_ratio == "youtube_16_9":
        return (1280, 720) if IS_RENDER else (1920, 1080)
    # Keep original aspect ratio, capped cleanly at 720p on Render Free (512MB RAM) or 1080p locally
    w, h = src_w, src_h
    max_edge = max(w, h)
    cap_edge = 1280 if IS_RENDER else 1920
    if max_edge > cap_edge:
        scale = cap_edge / max_edge
        w = int(w * scale)
        h = int(h * scale)
    w = max(320, (w // 2) * 2)
    h = max(320, (h // 2) * 2)
    return w, h


def _resolve_logo_boxes(
    src_w: int,
    src_h: int,
    logo_region: str,
    detected_logos: Optional[List[Dict]],
) -> List[Tuple[int, int, int, int]]:
    """Compute safe pixel bounding boxes (x, y, w, h) for FFmpeg delogo."""
    pct_boxes: List[Tuple[float, float, float, float]] = []

    if logo_region == "auto":
        for lg in (detected_logos or [])[:5]:
            # Expand slightly (+1.5%) so anti-aliased watermark edges are cleanly removed
            xp = max(0.5, float(lg.get("x_pct", 0.0)) - 1.2)
            yp = max(0.5, float(lg.get("y_pct", 0.0)) - 1.2)
            wp = float(lg.get("w_pct", 12.0)) + 2.4
            hp = float(lg.get("h_pct", 8.0)) + 2.4
            pct_boxes.append((xp, yp, wp, hp))
    elif logo_region == "top_right":
        pct_boxes.append((78.0, 2.0, 20.0, 12.0))
    elif logo_region == "top_left":
        pct_boxes.append((2.0, 2.0, 20.0, 12.0))
    elif logo_region == "bottom_right":
        pct_boxes.append((78.0, 86.0, 20.0, 12.0))
    elif logo_region == "bottom_left":
        pct_boxes.append((2.0, 86.0, 20.0, 12.0))
    elif logo_region == "top_both":
        pct_boxes.append((2.0, 2.0, 20.0, 12.0))
        pct_boxes.append((78.0, 2.0, 20.0, 12.0))

    pixel_boxes: List[Tuple[int, int, int, int]] = []
    for xp, yp, wp, hp in pct_boxes:
        x = max(2, int(round(src_w * (xp / 100.0))))
        y = max(2, int(round(src_h * (yp / 100.0))))
        w = max(16, int(round(src_w * (wp / 100.0))))
        h = max(16, int(round(src_h * (hp / 100.0))))
        if x + w > src_w - 2:
            w = max(16, src_w - 2 - x)
        if y + h > src_h - 2:
            h = max(16, src_h - 2 - y)
        if x + w <= src_w - 2 and y + h <= src_h - 2 and w >= 16 and h >= 16:
            pixel_boxes.append((x, y, w, h))
    return pixel_boxes


def _resolve_sub_blur_band(
    src_h: int,
    sub_blur_zone: str,
    detected_subtitle_band: Optional[Dict],
) -> Optional[Tuple[int, int]]:
    """Compute safe (y, h) strip to blur old hardcoded subtitles, or None if AI detects none in auto mode."""
    presets = {
        "bottom_standard": (81.0, 15.0),
        "bottom_wide": (75.0, 21.0),
        "bottom_slim": (86.0, 11.0),
        "lower_mid": (67.0, 17.0),
    }
    if sub_blur_zone == "auto":
        if not detected_subtitle_band or not detected_subtitle_band.get("has_burned_subtitles"):
            return None
        yp = max(45.0, float(detected_subtitle_band.get("y_pct", 81.0)) - 1.5)
        hp = min(30.0, float(detected_subtitle_band.get("h_pct", 14.0)) + 3.0)
    else:
        yp, hp = presets.get(sub_blur_zone, presets["bottom_standard"])

    by = max(0, int(round(src_h * (yp / 100.0))))
    bh = max(24, int(round(src_h * (hp / 100.0))))
    if by + bh > src_h:
        bh = max(24, src_h - by)
    by = (by // 2) * 2
    bh = max(24, (bh // 2) * 2)
    if by + bh > src_h:
        by = max(0, src_h - bh)
    return by, bh


def render_final_video(
    source_video: Path,
    segments: List[Dict],
    work_dir: Path,
    mode: str,
    api_key: str = "",
    voice: str = "Puck",
    tts_engine: str = "gemini",
    edge_voice: str = "my-MM-ThihaNeural",
    allow_edge_fallback: bool = True,
    original_audio_volume: float = 0.0,
    caption_style: str = "viral_yellow",
    caption_position: str = "bottom",
    caption_size: str = "medium",
    aspect_ratio: str = "original",
    copyright_safe: bool = False,
    mirror_video: bool = False,
    remove_logo: bool = False,
    logo_region: str = "auto",
    detected_logos: Optional[List[Dict]] = None,
    blur_existing_subs: bool = False,
    sub_blur_zone: str = "auto",
    detected_subtitle_band: Optional[Dict] = None,
    custom_logo_path: Optional[Path] = None,
    custom_logo_position: str = "top_right",
    custom_logo_size: str = "medium",
    custom_logo_opacity: float = 0.9,
    progress_cb: Optional[Callable[[int, str], None]] = None,
) -> Dict:
    """Render the final mobile-ready MP4 for either Mode 1 (Subtitles) or Mode 2 (Burmese Voice + Captions)."""
    work_dir.mkdir(parents=True, exist_ok=True)
    meta = probe_video(source_video)
    src_w, src_h = meta["width"], meta["height"]
    src_dur = meta["duration"]
    has_orig_audio = meta["has_audio"]

    target_w, target_h = _compute_target_dims(src_w, src_h, aspect_ratio)

    voiceover_wav: Optional[Path] = None
    final_segments = segments
    final_duration = src_dur
    engines_used: List[str] = []

    if mode == "burmese_dub_recap":
        voiceover_wav, final_segments, final_duration, engines_used = synthesize_and_assemble_burmese_track(
            api_key=api_key,
            segments=segments,
            video_duration=src_dur,
            work_dir=work_dir,
            voice=voice,
            tts_engine=tts_engine,
            edge_voice=edge_voice,
            allow_edge_fallback=allow_edge_fallback,
            progress_cb=progress_cb,
        )
    else:
        if progress_cb:
            progress_cb(35, "မြန်မာစာတန်း ဖိုင် ပြင်ဆင်နေပါတယ်...")

    if progress_cb:
        progress_cb(72, "မြန်မာစာတန်း (HarfBuzz Unicode) ဖန်တီးနေပါတယ်...")

    # Copy bundled Myanmar fonts into local work_dir/fonts so FFmpeg ass filter never trips over spaces in parent paths
    local_fonts = work_dir / "fonts"
    if not local_fonts.exists():
        shutil.copytree(FONTS_DIR, local_fonts)

    ass_path = work_dir / "captions.ass"
    srt_path = work_dir / "captions.srt"
    build_subtitles_files(
        segments=final_segments,
        out_ass=ass_path,
        out_srt=srt_path,
        width=target_w,
        height=target_h,
        caption_style=caption_style,
        caption_position=caption_position,
        caption_size=caption_size,
    )

    if progress_cb:
        progress_cb(82, "ဗီဒီယိုနဲ့ စာတန်းကို FFmpeg ဖြင့် Render ထုတ်နေပါတယ်...")

    # Build clean modular filtergraph (executed with cwd=work_dir)
    filter_parts: List[str] = []
    cur_v = "[0:v]"

    # 1. Auto-Logo / Watermark Removal (on source frame before flip/scale so coords match 100%)
    removed_logo_count = 0
    if remove_logo:
        boxes = _resolve_logo_boxes(src_w, src_h, logo_region, detected_logos)
        if boxes:
            delogo_chain = ",".join(f"delogo=x={x}:y={y}:w={w}:h={h}" for (x, y, w, h) in boxes)
            filter_parts.append(f"{cur_v}{delogo_chain}[v_delogo]")
            cur_v = "[v_delogo]"
            removed_logo_count = len(boxes)

    # 2. Smart Auto-Blur Existing Hardcoded Subtitles (only blurs when AI detects burned subs or manual preset chosen)
    blurred_old_subs_applied = False
    if blur_existing_subs:
        band = _resolve_sub_blur_band(src_h, sub_blur_zone, detected_subtitle_band)
        if band is not None:
            by, bh = band
            blur_radius = max(8, min(20, bh // 4))
            filter_parts.append(
                f"{cur_v}split=2[sub_base][sub_strip_src];"
                f"[sub_strip_src]crop=iw:{bh}:0:{by},boxblur={blur_radius}:2[sub_strip_blur];"
                f"[sub_base][sub_strip_blur]overlay=0:{by}[v_subblur]"
            )
            cur_v = "[v_subblur]"
            blurred_old_subs_applied = True

    # 3. Mirror, Copyright-Safe Polish, and Tail Frame Pad
    post_clean_filters: List[str] = []
    if mirror_video:
        post_clean_filters.append("hflip")
    if copyright_safe:
        post_clean_filters.append("crop=iw*0.95:ih*0.95,eq=contrast=1.04:saturation=1.06")

    extra_pad = max(0.0, final_duration - src_dur)
    if extra_pad > 0.15:
        post_clean_filters.append(f"tpad=stop_mode=clone:stop_duration={extra_pad:.3f}")

    if post_clean_filters:
        filter_parts.append(f"{cur_v}{','.join(post_clean_filters)}[v_pre]")
        cur_v = "[v_pre]"

    # 4. Aspect Ratio Layout + Burn Myanmar Captions (placed right on top of the blurred subtitle zone!)
    if aspect_ratio in ("tiktok_9_16", "youtube_16_9") and (
        abs((src_w / max(1, src_h)) - (target_w / max(1, target_h))) > 0.08
    ):
        filter_parts.append(
            f"{cur_v}split=2[bg_raw][fg_raw];"
            f"[bg_raw]scale={target_w}:{target_h}:force_original_aspect_ratio=increase,"
            f"crop={target_w}:{target_h},boxblur=22:2,eq=brightness=-0.16[bg];"
            f"[fg_raw]scale={target_w}:{target_h}:force_original_aspect_ratio=decrease[fg];"
            f"[bg][fg]overlay=(W-w)/2:(H-h)/2,ass=captions.ass:fontsdir=fonts[v_captioned]"
        )
    else:
        filter_parts.append(
            f"{cur_v}scale={target_w}:{target_h}:force_original_aspect_ratio=decrease,"
            f"pad={target_w}:{target_h}:(ow-iw)/2:(oh-ih)/2:black,"
            f"ass=captions.ass:fontsdir=fonts[v_captioned]"
        )
    cur_v = "[v_captioned]"

    out_mp4 = work_dir / "final_output.mp4"
    cmd = [find_ffmpeg(), "-y", "-i", str(source_video.resolve())]
    next_in_idx = 1

    vo_in_idx: Optional[int] = None
    if mode == "burmese_dub_recap" and voiceover_wav is not None:
        cmd += ["-i", str(voiceover_wav.resolve())]
        vo_in_idx = next_in_idx
        next_in_idx += 1

    # 5. Optional Custom Channel Logo Overlay
    has_custom_logo = bool(custom_logo_path and Path(custom_logo_path).exists())
    if has_custom_logo:
        cmd += ["-i", str(Path(custom_logo_path).resolve())]
        logo_in_idx = next_in_idx
        next_in_idx += 1

        size_frac = {"small": 0.10, "medium": 0.15, "large": 0.22}.get(custom_logo_size, 0.15)
        logo_w = max(48, int(round(min(target_w, target_h) * size_frac * (1.25 if target_w >= target_h else 1.15))))
        opacity = max(0.25, min(1.0, float(custom_logo_opacity)))
        pad_px = max(14, int(round(min(target_w, target_h) * 0.032)))
        pos_expr = {
            "top_right": f"W-w-{pad_px}:{pad_px}",
            "top_left": f"{pad_px}:{pad_px}",
            "bottom_right": f"W-w-{pad_px}:H-h-{pad_px}",
            "bottom_left": f"{pad_px}:H-h-{pad_px}",
        }.get(custom_logo_position, f"W-w-{pad_px}:{pad_px}")

        filter_parts.append(
            f"[{logo_in_idx}:v]scale={logo_w}:-1:flags=lanczos,format=rgba,"
            f"colorchannelmixer=aa={opacity:.2f}[logo_rgba];"
            f"{cur_v}[logo_rgba]overlay={pos_expr},format=yuv420p[vout]"
        )
    else:
        filter_parts.append(f"{cur_v}format=yuv420p[vout]")

    # 6. Audio Mix / Map
    if mode == "burmese_dub_recap" and vo_in_idx is not None:
        orig_vol = max(0.0, min(0.5, float(original_audio_volume)))
        if has_orig_audio and orig_vol > 0.01:
            filter_parts.append(
                f"[0:a]volume={orig_vol:.3f},aresample={SR}[orig_a];"
                f"[{vo_in_idx}:a]volume=1.08,aresample={SR}[vo_a];"
                f"[orig_a][vo_a]amix=inputs=2:duration=longest:dropout_transition=2,alimiter=limit=0.95[aout]"
            )
            map_audio = "[aout]"
        else:
            map_audio = f"{vo_in_idx}:a"

        cmd += [
            "-filter_complex",
            ";".join(filter_parts),
            "-map",
            "[vout]",
            "-map",
            map_audio,
            "-threads",
            "2" if IS_RENDER else "0",
            "-c:v",
            "libx264",
            "-preset",
            "ultrafast" if IS_RENDER else "fast",
            "-crf",
            "23" if IS_RENDER else "21",
            "-c:a",
            "aac",
            "-b:a",
            "160k" if IS_RENDER else "192k",
            "-ar",
            str(SR),
            "-movflags",
            "+faststart",
            str(out_mp4.name),
        ]
    else:
        cmd += ["-filter_complex", ";".join(filter_parts), "-map", "[vout]"]
        if has_orig_audio:
            cmd += ["-map", "0:a", "-c:a", "aac", "-b:a", "160k" if IS_RENDER else "192k"]
        else:
            cmd += ["-an"]
        cmd += [
            "-threads",
            "2" if IS_RENDER else "0",
            "-c:v",
            "libx264",
            "-preset",
            "ultrafast" if IS_RENDER else "fast",
            "-crf",
            "23" if IS_RENDER else "21",
            "-movflags",
            "+faststart",
            str(out_mp4.name),
        ]

    res = subprocess.run(cmd, cwd=str(work_dir), capture_output=True, text=True)
    if res.returncode != 0:
        raise RuntimeError(f"FFmpeg render failed:\n{res.stderr[-1200:]}")

    out_meta = probe_video(out_mp4)
    if progress_cb:
        progress_cb(100, "ဗီဒီယို ဖန်တီးပြီးစီးပါပြီ!")

    return {
        "video_path": str(out_mp4),
        "srt_path": str(srt_path),
        "ass_path": str(ass_path),
        "segments": final_segments,
        "duration": out_meta["duration"],
        "width": out_meta["width"],
        "height": out_meta["height"],
        "size_mb": out_meta["size_mb"],
        "tts_engines_used": engines_used,
        "removed_logo_count": removed_logo_count,
        "blurred_old_subs": blurred_old_subs_applied,
        "custom_logo_applied": has_custom_logo,
    }

"""FFmpeg + libass Interactive Studio Render Engine (Blur Box, Live Subtitles, Zoom, Custom Logo, Voice Speed/Pitch)."""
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


def _hex_to_ass_bgr(hex_color: str) -> str:
    h = (hex_color or "#FFE233").lstrip("#").strip()
    if len(h) != 6:
        h = "FFE233"
    r, g, b = h[0:2], h[2:4], h[4:6]
    return f"&H00{b.upper()}{g.upper()}{r.upper()}"


def _wrap_burmese_caption(text: str, max_chars: int) -> List[str]:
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
    caption_color: str = "",
    caption_position: str = "bottom",
    subtitle_y_pct: Optional[float] = None,
    caption_size_pct: int = 100,
    chunk_mode: str = "short",
    subtitle_black_box: bool = False,
    font_name: str = "Noto Sans Myanmar",
) -> Tuple[Path, Path]:
    """Generate both .ass (HarfBuzz Myanmar burn-in) and .srt (downloadable)."""
    is_vertical = height > width
    base_dim = min(width, height)

    size_mult = max(0.60, min(1.65, float(caption_size_pct or 100) / 100.0))
    font_size = int(round((base_dim * (0.048 if is_vertical else 0.052)) * size_mult))
    font_size = max(24, min(88, font_size))

    margin_lr = int(width * 0.06)

    # Exact Y positioning from interactive studio slider/drag OR standard position preset
    if subtitle_y_pct is not None:
        yp = max(8.0, min(94.0, float(subtitle_y_pct)))
        align = 2  # bottom-centered, MarginV measured from bottom edge
        margin_v = max(12, int(round(height * ((100.0 - yp) / 100.0))))
    else:
        align = {"bottom": 2, "center": 5, "top": 8}.get(caption_position, 2)
        margin_v = int(height * (0.14 if is_vertical else 0.075))
        if caption_position == "center":
            margin_v = 0

    if caption_color and caption_color.startswith("#") and len(caption_color) == 7:
        primary = _hex_to_ass_bgr(caption_color)
        if subtitle_black_box or caption_style == "cinema_clean":
            outline_col = "&H3405070C"
            back_col = "&H00000000"
            border_style = 3
            outline = 14
            shadow = 0
        else:
            outline_col = "&H00090C12"
            back_col = "&H70000000"
            border_style = 1
            outline = max(3, int(font_size * 0.09))
            shadow = 3
    elif subtitle_black_box or caption_style == "cinema_clean":
        primary = "&H00FFFFFF"
        outline_col = "&H3405070C"
        back_col = "&H00000000"
        border_style = 3
        outline = 14
        shadow = 0
    elif caption_style == "dark_box":
        primary = "&H0066E8FF"
        outline_col = "&H240A0C12"
        back_col = "&H00000000"
        border_style = 3
        outline = 16
        shadow = 0
    else:
        primary = "&H0033E2FF"
        outline_col = "&H000A0C12"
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
Style: Sub,{font_name},{font_size},{primary},&H00FFFFFF,{outline_col},{back_col},1,0,0,0,100,100,0,0,{border_style},{outline},{shadow},{align},{margin_lr},{margin_lr},{margin_v},1

[Events]
Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
"""
    ass_lines = [header]
    srt_blocks: List[str] = []
    srt_idx = 1

    if chunk_mode == "whole":
        max_chunk_chars = 96 if is_vertical else 130
        line_len = 30 if is_vertical else 46
    else:
        max_chunk_chars = 46 if is_vertical else 68
        line_len = 26 if is_vertical else 40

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
                f"Dialogue: 0,{_ass_time(cur_t)},{_ass_time(ch_end)},Sub,,0,0,0,,{{\\fad(80,70)}}{ass_text}\n"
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
    api_keys: List[str],
    segments: List[Dict],
    video_duration: float,
    work_dir: Path,
    voice_spec: str = "edge:my-MM-ThihaNeural",
    voice_speed: float = 1.18,
    voice_pitch_hz: int = 0,
    pause_between_lines: bool = True,
    allow_edge_fallback: bool = True,
    fallback_edge_voice: str = "my-MM-ThihaNeural",
    cancel_check: Optional[Callable[[], bool]] = None,
    progress_cb: Optional[Callable[[int, str], None]] = None,
) -> Tuple[Path, List[Dict], float, List[str]]:
    """Synthesize every segment and assemble onto a synced low-RAM master WAV."""
    tts_dir = work_dir / "tts_segments"
    tts_dir.mkdir(parents=True, exist_ok=True)

    synthesized: List[Tuple[Dict, Path]] = []
    engines_used: List[str] = []
    total = len(segments)

    for idx, seg in enumerate(segments):
        if cancel_check and cancel_check():
            raise RuntimeError("လုပ်ငန်းကို ရပ်တန့်လိုက်ပါပြီ (Cancelled)။")
        if progress_cb:
            pct = int(10 + ((idx / max(1, total)) * 55))
            progress_cb(pct, f"အသံထုတ်နေပါတယ် ({idx + 1}/{total})...")

        seg_wav = tts_dir / f"seg_{idx + 1:03d}.wav"
        _, used_engine = synthesize_segment_voice(
            api_keys=api_keys,
            text=seg["burmese_text"],
            voice_spec=voice_spec,
            style=seg.get("delivery_style") or "Engaging movie recap narrator",
            out_wav=seg_wav,
            speed=voice_speed,
            pitch_hz=voice_pitch_hz,
            allow_edge_fallback=allow_edge_fallback,
            fallback_edge_voice=fallback_edge_voice,
            batch_idx=idx,
            target_sr=SR,
            target_ch=CH,
        )
        if used_engine not in engines_used:
            engines_used.append(used_engine)
        synthesized.append((seg, seg_wav))

    gap_sec = 0.14 if pause_between_lines else 0.04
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
        desired_start = max(float(seg["start_sec"]), cursor_end + gap_sec)

        if i + 1 < len(synthesized):
            next_start = float(synthesized[i + 1][0]["start_sec"])
            available_slot = max(0.0, next_start - desired_start - gap_sec)
        else:
            available_slot = max(0.0, (video_duration + 1.5) - desired_start)

        if available_slot >= 1.0 and seg_dur > available_slot * 1.05:
            ratio = min(1.30, seg_dur / available_slot)
            if ratio > 1.05:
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

    peak = float(np.max(np.abs(master))) if len(master) else 0.0
    if peak > 0.94:
        master = master * (0.94 / peak)

    master_wav = work_dir / "burmese_voiceover_master.wav"
    sf.write(str(master_wav), master, SR, subtype="PCM_16")
    synced_segments = [p[2] for p in placements]
    return master_wav, synced_segments, final_duration, engines_used


def _compute_target_dims(src_w: int, src_h: int, aspect_ratio: str, duration_sec: float = 0.0) -> Tuple[int, int]:
    long_cloud = IS_RENDER and duration_sec > 240.0
    ratio_map = {
        "tiktok_9_16": (540, 960) if long_cloud else ((720, 1280) if IS_RENDER else (1080, 1920)),
        "youtube_16_9": (960, 540) if long_cloud else ((1280, 720) if IS_RENDER else (1920, 1080)),
        "square_1_1": (640, 640) if long_cloud else ((720, 720) if IS_RENDER else (1080, 1080)),
        "portrait_4_5": (640, 800) if long_cloud else ((720, 900) if IS_RENDER else (1080, 1350)),
        "portrait_3_4": (600, 800) if long_cloud else ((720, 960) if IS_RENDER else (1080, 1440)),
    }
    if aspect_ratio in ratio_map:
        return ratio_map[aspect_ratio]
    w, h = src_w, src_h
    max_edge = max(w, h)
    cap_edge = 960 if long_cloud else (1280 if IS_RENDER else 1920)
    if max_edge > cap_edge:
        scale = cap_edge / max_edge
        w = int(w * scale)
        h = int(h * scale)
    return max(320, (w // 2) * 2), max(320, (h // 2) * 2)


def _resolve_logo_boxes(
    src_w: int,
    src_h: int,
    logo_region: str,
    detected_logos: Optional[List[Dict]],
) -> List[Tuple[int, int, int, int]]:
    pct_boxes: List[Tuple[float, float, float, float]] = []
    if logo_region == "auto":
        for lg in (detected_logos or [])[:5]:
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


def _resolve_blur_box(
    target_w: int,
    target_h: int,
    sub_blur_zone: str,
    detected_subtitle_band: Optional[Dict],
    manual_box: Optional[Dict],
) -> Optional[Tuple[int, int, int, int]]:
    """Return exact (x, y, w, h) pixels for blur box (supports interactive dragged box OR AI auto-detect)."""
    if manual_box and manual_box.get("manual"):
        xp = max(0.0, min(90.0, float(manual_box.get("x_pct", 5.0))))
        yp = max(0.0, min(92.0, float(manual_box.get("y_pct", 80.0))))
        wp = max(10.0, min(100.0 - xp, float(manual_box.get("w_pct", 90.0))))
        hp = max(4.0, min(100.0 - yp, float(manual_box.get("h_pct", 14.0))))
    elif sub_blur_zone == "auto":
        if not detected_subtitle_band or not detected_subtitle_band.get("has_burned_subtitles"):
            return None
        xp, wp = 2.0, 96.0
        yp = max(45.0, float(detected_subtitle_band.get("y_pct", 81.0)) - 1.5)
        hp = min(30.0, float(detected_subtitle_band.get("h_pct", 14.0)) + 3.0)
    else:
        presets = {
            "bottom_standard": (2.0, 81.0, 96.0, 15.0),
            "bottom_wide": (2.0, 75.0, 96.0, 21.0),
            "bottom_slim": (2.0, 86.0, 96.0, 11.0),
            "lower_mid": (2.0, 67.0, 96.0, 17.0),
        }
        xp, yp, wp, hp = presets.get(sub_blur_zone, presets["bottom_standard"])

    bx = max(0, (int(round(target_w * (xp / 100.0))) // 2) * 2)
    by = max(0, (int(round(target_h * (yp / 100.0))) // 2) * 2)
    bw = max(24, (int(round(target_w * (wp / 100.0))) // 2) * 2)
    bh = max(20, (int(round(target_h * (hp / 100.0))) // 2) * 2)
    if bx + bw > target_w:
        bw = max(24, ((target_w - bx) // 2) * 2)
    if by + bh > target_h:
        bh = max(20, ((target_h - by) // 2) * 2)
    return bx, by, bw, bh


def render_final_video(
    source_video: Path,
    segments: List[Dict],
    work_dir: Path,
    mode: str,
    api_keys: Optional[List[str]] = None,
    voice_spec: str = "edge:my-MM-ThihaNeural",
    voice_speed: float = 1.18,
    voice_pitch_hz: int = 0,
    pause_between_lines: bool = True,
    allow_edge_fallback: bool = True,
    fallback_edge_voice: str = "my-MM-ThihaNeural",
    original_audio_volume: float = 0.0,
    sfx_ducking: bool = False,
    fast_render: bool = False,
    subtitles_enabled: bool = True,
    subtitle_black_box: bool = False,
    custom_font_path: Optional[Path] = None,
    custom_font_name: str = "Noto Sans Myanmar",
    caption_style: str = "viral_yellow",
    caption_color: str = "",
    caption_position: str = "bottom",
    subtitle_y_pct: Optional[float] = None,
    caption_size_pct: int = 100,
    chunk_mode: str = "short",
    aspect_ratio: str = "original",
    video_zoom: float = 1.0,
    video_look: str = "none",
    mirror_video: bool = False,
    remove_logo: bool = True,
    logo_region: str = "auto",
    detected_logos: Optional[List[Dict]] = None,
    blur_existing_subs: bool = True,
    sub_blur_zone: str = "auto",
    blur_strength: int = 14,
    manual_blur_box: Optional[Dict] = None,
    detected_subtitle_band: Optional[Dict] = None,
    custom_logo_path: Optional[Path] = None,
    custom_logo_position: str = "top_right",
    custom_logo_xy: Optional[Tuple[float, float]] = None,
    custom_logo_size: str = "medium",
    custom_logo_opacity: float = 0.9,
    cancel_check: Optional[Callable[[], bool]] = None,
    progress_cb: Optional[Callable[[int, str], None]] = None,
) -> Dict:
    """Render the final mobile-ready MP4 with all interactive Studio controls."""
    work_dir.mkdir(parents=True, exist_ok=True)
    meta = probe_video(source_video)
    src_w, src_h = meta["width"], meta["height"]
    src_dur = meta["duration"]
    has_orig_audio = meta["has_audio"]

    target_w, target_h = _compute_target_dims(src_w, src_h, aspect_ratio, duration_sec=src_dur)

    voiceover_wav: Optional[Path] = None
    final_segments = segments
    final_duration = src_dur
    engines_used: List[str] = []

    if mode == "burmese_dub_recap":
        voiceover_wav, final_segments, final_duration, engines_used = synthesize_and_assemble_burmese_track(
            api_keys=api_keys or [],
            segments=segments,
            video_duration=src_dur,
            work_dir=work_dir,
            voice_spec=voice_spec,
            voice_speed=voice_speed,
            voice_pitch_hz=voice_pitch_hz,
            pause_between_lines=pause_between_lines,
            allow_edge_fallback=allow_edge_fallback,
            fallback_edge_voice=fallback_edge_voice,
            cancel_check=cancel_check,
            progress_cb=progress_cb,
        )
    else:
        if progress_cb:
            progress_cb(35, "စာတန်းဖိုင် ပြင်ဆင်နေပါတယ်...")

    if cancel_check and cancel_check():
        raise RuntimeError("လုပ်ငန်းကို ရပ်တန့်လိုက်ပါပြီ (Cancelled)။")

    if progress_cb:
        progress_cb(72, "မြန်မာစာတန်း (HarfBuzz Unicode) ဖန်တီးနေပါတယ်...")

    local_fonts = work_dir / "fonts"
    if not local_fonts.exists():
        shutil.copytree(FONTS_DIR, local_fonts)
    active_font_name = "Noto Sans Myanmar"
    if custom_font_path and Path(custom_font_path).exists():
        dest_font = local_fonts / Path(custom_font_path).name
        if not dest_font.exists():
            shutil.copy2(custom_font_path, dest_font)
        if custom_font_name.strip():
            active_font_name = custom_font_name.strip()

    ass_path = work_dir / "captions.ass"
    srt_path = work_dir / "captions.srt"
    build_subtitles_files(
        segments=final_segments,
        out_ass=ass_path,
        out_srt=srt_path,
        width=target_w,
        height=target_h,
        caption_style=caption_style,
        caption_color=caption_color,
        caption_position=caption_position,
        subtitle_y_pct=subtitle_y_pct,
        caption_size_pct=caption_size_pct,
        chunk_mode=chunk_mode,
        subtitle_black_box=subtitle_black_box,
        font_name=active_font_name,
    )

    if progress_cb:
        progress_cb(82, "ဗီဒီယိုနဲ့ စာတန်းကို FFmpeg ဖြင့် Render ထုတ်နေပါတယ်...")

    filter_parts: List[str] = []
    cur_v = "[0:v]"

    # 1. Auto-Logo Removal on original source coordinates
    removed_logo_count = 0
    if remove_logo:
        boxes = _resolve_logo_boxes(src_w, src_h, logo_region, detected_logos)
        if boxes:
            delogo_chain = ",".join(f"delogo=x={x}:y={y}:w={w}:h={h}" for (x, y, w, h) in boxes)
            filter_parts.append(f"{cur_v}{delogo_chain}[v_delogo]")
            cur_v = "[v_delogo]"
            removed_logo_count = len(boxes)

    # 1b. AI Auto-Clean Subtitle Blur on SOURCE frame (so it blurs old subs accurately even in 9:16 letterbox!)
    blurred_old_subs_applied = False
    use_manual_blur = bool(manual_blur_box and manual_blur_box.get("manual"))
    if blur_existing_subs and not use_manual_blur:
        auto_box = _resolve_blur_box(src_w, src_h, sub_blur_zone, detected_subtitle_band, None)
        if auto_box is not None:
            bx, by, bw, bh = auto_box
            max_rad = max(2, min(bw // 4, bh // 4, 24))
            rad = max(2, min(max_rad, int(blur_strength or 14)))
            filter_parts.append(
                f"{cur_v}split=2[asub_base][asub_crop];"
                f"[asub_crop]crop={bw}:{bh}:{bx}:{by},boxblur={rad}:2[asub_blur];"
                f"[asub_base][asub_blur]overlay={bx}:{by}[v_autoblur]"
            )
            cur_v = "[v_autoblur]"
            blurred_old_subs_applied = True

    # 2. Mirror, Zoom, Color Look, and Tail Frame Pad
    post_filters: List[str] = []
    if mirror_video:
        post_filters.append("hflip")

    z = max(1.0, min(1.45, float(video_zoom or 1.0)))
    if video_look == "copyright_safe" and z < 1.05:
        z = 1.05
    if z > 1.005:
        inv = 1.0 / z
        post_filters.append(f"crop=iw*{inv:.4f}:ih*{inv:.4f}")

    if video_look in ("copyright_safe", "cinema"):
        post_filters.append("eq=contrast=1.05:saturation=1.06")
    elif video_look == "vivid":
        post_filters.append("eq=contrast=1.08:saturation=1.18:brightness=0.02")
    elif video_look == "moody":
        post_filters.append("eq=contrast=1.12:saturation=0.88:brightness=-0.03")

    extra_pad = max(0.0, final_duration - src_dur)
    if extra_pad > 0.15:
        post_filters.append(f"tpad=stop_mode=clone:stop_duration={extra_pad:.3f}")

    if post_filters:
        filter_parts.append(f"{cur_v}{','.join(post_filters)}[v_pre]")
        cur_v = "[v_pre]"

    # 3. Aspect Ratio Canvas Layout
    if aspect_ratio != "original" and (
        abs((src_w / max(1, src_h)) - (target_w / max(1, target_h))) > 0.08
    ):
        filter_parts.append(
            f"{cur_v}split=2[bg_raw][fg_raw];"
            f"[bg_raw]scale={target_w}:{target_h}:force_original_aspect_ratio=increase,"
            f"crop={target_w}:{target_h},boxblur=22:2,eq=brightness=-0.16[bg];"
            f"[fg_raw]scale={target_w}:{target_h}:force_original_aspect_ratio=decrease[fg];"
            f"[bg][fg]overlay=(W-w)/2:(H-h)/2[v_canvas]"
        )
    else:
        filter_parts.append(
            f"{cur_v}scale={target_w}:{target_h}:force_original_aspect_ratio=decrease,"
            f"pad={target_w}:{target_h}:(ow-iw)/2:(oh-ih)/2:black[v_canvas]"
        )
    cur_v = "[v_canvas]"

    # 4. Manual Interactive Dragged Blur Box on final canvas (matches exact user drag on live preview!)
    if use_manual_blur:
        bbox = _resolve_blur_box(target_w, target_h, sub_blur_zone, detected_subtitle_band, manual_blur_box)
        if bbox is not None:
            bx, by, bw, bh = bbox
            max_rad = max(2, min(bw // 4, bh // 4, 24))
            rad = max(2, min(max_rad, int(blur_strength or 14)))
            filter_parts.append(
                f"{cur_v}split=2[blur_base][blur_crop_src];"
                f"[blur_crop_src]crop={bw}:{bh}:{bx}:{by},boxblur={rad}:2[blur_patch];"
                f"[blur_base][blur_patch]overlay={bx}:{by}[v_blurred]"
            )
            cur_v = "[v_blurred]"
            blurred_old_subs_applied = True

    # 5. Burn Myanmar Subtitles right over the cleaned/blurred frame
    if subtitles_enabled:
        filter_parts.append(f"{cur_v}ass=captions.ass:fontsdir=fonts[v_captioned]")
        cur_v = "[v_captioned]"

    out_mp4 = work_dir / "final_output.mp4"
    cmd = [find_ffmpeg(), "-y", "-i", str(source_video.resolve())]
    next_in_idx = 1

    vo_in_idx: Optional[int] = None
    if mode == "burmese_dub_recap" and voiceover_wav is not None:
        cmd += ["-i", str(voiceover_wav.resolve())]
        vo_in_idx = next_in_idx
        next_in_idx += 1

    # 6. Optional Custom Channel Logo Overlay (supports dragged XY OR corner preset)
    has_custom_logo = bool(custom_logo_path and Path(custom_logo_path).exists())
    if has_custom_logo:
        cmd += ["-i", str(Path(custom_logo_path).resolve())]
        logo_in_idx = next_in_idx
        next_in_idx += 1

        size_frac = {"small": 0.10, "medium": 0.15, "large": 0.22}.get(custom_logo_size, 0.15)
        logo_w = max(48, int(round(min(target_w, target_h) * size_frac * (1.25 if target_w >= target_h else 1.15))))
        opacity = max(0.25, min(1.0, float(custom_logo_opacity)))
        pad_px = max(14, int(round(min(target_w, target_h) * 0.032)))

        if custom_logo_xy is not None:
            lx = max(0, int(round(target_w * (max(0.0, min(92.0, custom_logo_xy[0])) / 100.0))))
            ly = max(0, int(round(target_h * (max(0.0, min(92.0, custom_logo_xy[1])) / 100.0))))
            pos_expr = f"x='min({lx},W-w)':y='min({ly},H-h)'"
        else:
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

    # 7. Audio Mix / Map (supports KOV Smart SFX Ducking + Fast Render preset!)
    enc_preset = "ultrafast" if (IS_RENDER or fast_render) else "fast"
    enc_crf = "24" if (IS_RENDER or fast_render) else "21"

    if mode == "burmese_dub_recap" and vo_in_idx is not None:
        orig_vol = max(0.0, min(0.5, float(original_audio_volume)))
        if has_orig_audio and sfx_ducking:
            # Smart KOV SFX Ducking: original movie SFX/BGM stays crisp during pauses, ducks cleanly under Burmese narration!
            filter_parts.append(
                f"[{vo_in_idx}:a]aresample={SR},asplit=2[vo_main][vo_sc];"
                f"[0:a]aresample={SR},volume=0.72[orig_raw];"
                f"[orig_raw][vo_sc]sidechaincompress=threshold=0.025:ratio=9:attack=15:release=320[orig_ducked];"
                f"[orig_ducked][vo_main]amix=inputs=2:duration=longest:dropout_transition=2,alimiter=limit=0.95[aout]"
            )
            map_audio = "[aout]"
        elif has_orig_audio and orig_vol > 0.01:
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
            enc_preset,
            "-crf",
            enc_crf,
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
            enc_preset,
            "-crf",
            enc_crf,
            "-movflags",
            "+faststart",
            str(out_mp4.name),
        ]

    # Run FFmpeg with live progress pipe (stderr written to file to prevent pipe buffer deadlock on long renders!)
    cmd_with_prog = [cmd[0], "-progress", "pipe:1", "-nostats"] + cmd[1:]
    err_log = work_dir / "ffmpeg_render.log"
    with err_log.open("w", encoding="utf-8", errors="ignore") as err_f:
        proc = subprocess.Popen(
            cmd_with_prog,
            cwd=str(work_dir),
            stdout=subprocess.PIPE,
            stderr=err_f,
            text=True,
            bufsize=1,
        )
        last_pct = 82
        assert proc.stdout is not None
        for line in proc.stdout:
            if cancel_check and cancel_check():
                proc.terminate()
                raise RuntimeError("လုပ်ငန်းကို ရပ်တန့်လိုက်ပါပြီ (Cancelled)။")
            if line.startswith("out_time_us=") or line.startswith("out_time_ms="):
                try:
                    val = int(line.split("=", 1)[1].strip())
                    sec_done = val / 1_000_000.0
                    frac = max(0.0, min(1.0, sec_done / max(1.0, final_duration)))
                    new_pct = int(82 + frac * 17)
                    if new_pct > last_pct and progress_cb:
                        last_pct = new_pct
                        progress_cb(new_pct, f"ဗီဒီယို Render ထုတ်နေပါတယ် ({int(frac * 100)}%)...")
                except Exception:
                    pass
        ret = proc.wait()
    if ret != 0:
        stderr_out = err_log.read_text(encoding="utf-8", errors="ignore")[-1200:]
        raise RuntimeError(f"FFmpeg render failed:\n{stderr_out}")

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

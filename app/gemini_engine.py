"""Google AI Studio (Gemini) Multi-Key Pool, Multimodal Video Analyzer & Voiceover TTS Engine."""
from __future__ import annotations

import asyncio
import base64
import json
import re
import subprocess
import time
import wave
from pathlib import Path
from typing import Callable, Dict, List, Optional, Tuple

import edge_tts
import httpx

from .video_downloader import find_ffmpeg

GEMINI_BASE = "https://generativelanguage.googleapis.com"

STUDIO_AF = (
    "highpass=f=78,"
    "equalizer=f=150:width_type=o:width=1.0:g=2.0,"
    "equalizer=f=3200:width_type=o:width=1.2:g=2.0,"
    "acompressor=threshold=-17dB:ratio=2.4:attack=8:release=105,"
    "alimiter=limit=0.94"
)

VOICE_CATALOG = [
    # Native Unlimited Burmese Neural Voices (Edge-TTS — crisp, fast, zero quota!)
    {
        "id": "edge:my-MM-ThihaNeural",
        "name": "ကိုအာကာ",
        "subtitle": "Male • Native Myanmar (Unlimited)",
        "gender": "male",
        "engine": "edge",
        "voice_id": "my-MM-ThihaNeural",
        "badge": "Native",
    },
    {
        "id": "edge:my-MM-NilarNeural",
        "name": "မအိမ့်ချမ်း",
        "subtitle": "Female • Native Myanmar (Unlimited)",
        "gender": "female",
        "engine": "edge",
        "voice_id": "my-MM-NilarNeural",
        "badge": "Native",
    },
    # Expressive Gemini AI Studio Voices (powered by User's Gemini API Key Pool!)
    {
        "id": "gemini:Puck",
        "name": "ကိုမင်းခန့် (Puck)",
        "subtitle": "Male • Energetic Movie Recap (Gemini AI)",
        "gender": "male",
        "engine": "gemini",
        "voice_id": "Puck",
        "badge": "Gemini AI",
    },
    {
        "id": "gemini:Charon",
        "name": "ဦးကျော်ဇင် (Charon)",
        "subtitle": "Male • Deep Suspense Narrator (Gemini AI)",
        "gender": "male",
        "engine": "gemini",
        "voice_id": "Charon",
        "badge": "Gemini AI",
    },
    {
        "id": "gemini:Fenrir",
        "name": "ကိုသက်ပိုင် (Fenrir)",
        "subtitle": "Male • Action & Intense Drama (Gemini AI)",
        "gender": "male",
        "engine": "gemini",
        "voice_id": "Fenrir",
        "badge": "Gemini AI",
    },
    {
        "id": "gemini:Algenib",
        "name": "ဦးမင်းသိုက် (Algenib)",
        "subtitle": "Male • Documentary Baritone (Gemini AI)",
        "gender": "male",
        "engine": "gemini",
        "voice_id": "Algenib",
        "badge": "Gemini AI",
    },
    {
        "id": "gemini:Kore",
        "name": "မနှင်းဝေ (Kore)",
        "subtitle": "Female • Clear Storyteller (Gemini AI)",
        "gender": "female",
        "engine": "gemini",
        "voice_id": "Kore",
        "badge": "Gemini AI",
    },
    {
        "id": "gemini:Aoede",
        "name": "မရွှေရည် (Aoede)",
        "subtitle": "Female • Warm & Friendly (Gemini AI)",
        "gender": "female",
        "engine": "gemini",
        "voice_id": "Aoede",
        "badge": "Gemini AI",
    },
    {
        "id": "gemini:Sulafat",
        "name": "မမေသက် (Sulafat)",
        "subtitle": "Female • Soft Cinema Narrator (Gemini AI)",
        "gender": "female",
        "engine": "gemini",
        "voice_id": "Sulafat",
        "badge": "Gemini AI",
    },
]

TONE_PROMPTS = {
    "viral_recap": "Engaging, dramatic, fast-paced Myanmar Movie Recap YouTube/TikTok narrator with natural Yangon storytelling rhythm",
    "funny_casual": "Witty, funny, energetic Myanmar YouTuber explaining a crazy movie scene with lively slang and humor",
    "suspense_thriller": "Tense, gripping, mysterious Myanmar thriller narrator building suspense step by step",
    "calm_documentary": "Warm, clear, calm Myanmar documentary narrator with smooth articulate pacing",
}

TARGET_LANG_NAMES = {
    "myanmar": "natural colloquial Myanmar (Burmese Unicode — မြန်မာစကားပြော, NEVER Zawgyi)",
    "english": "punchy, natural conversational English",
    "thai": "natural conversational Thai (ภาษาไทย)",
}


def parse_api_keys(raw_keys: str | List[str]) -> List[str]:
    """Accept a single key, comma/newline separated keys, or JSON array of keys."""
    if isinstance(raw_keys, list):
        items = raw_keys
    else:
        s = (raw_keys or "").strip()
        if s.startswith("["):
            try:
                parsed = json.loads(s)
                items = parsed if isinstance(parsed, list) else [s]
            except Exception:
                items = re.split(r"[\n,;]+", s)
        else:
            items = re.split(r"[\n,;]+", s)
    seen: List[str] = []
    for k in items:
        kk = str(k or "").strip()
        if kk and kk not in seen:
            seen.append(kk)
    return seen


def verify_gemini_api_key(api_key: str) -> dict:
    """Verify one Google AI Studio API key and return status (ready / daily / unusable)."""
    api_key = (api_key or "").strip()
    if not api_key:
        return {"ok": False, "status": "unusable", "error": "API Key ထည့်ပေးပါ။"}

    try:
        with httpx.Client(timeout=18.0) as client:
            r = client.get(
                f"{GEMINI_BASE}/v1beta/models",
                params={"pageSize": 100},
                headers={"x-goog-api-key": api_key},
            )
            if r.status_code == 429:
                return {"ok": False, "status": "cooling", "error": "Quota ခဏပြည့်နေပါတယ် (429)"}
            if r.status_code != 200:
                return {
                    "ok": False,
                    "status": "unusable",
                    "error": f"Key မမှန်ပါ (HTTP {r.status_code})",
                }
            models = [m.get("name", "").replace("models/", "") for m in r.json().get("models", [])]
            return {
                "ok": True,
                "status": "ready",
                "masked": f"••••{api_key[-4:]}" if len(api_key) >= 6 else "••••",
                "model_count": len(models),
                "has_tts_38": "gemini-3.8-flash-tts" in models or "gemini-3.8-flash-lite-tts" in models,
                "has_tts_25": "gemini-2.5-flash-preview-tts" in models or "gemini-2.5-pro-preview-tts" in models,
            }
    except Exception as exc:
        return {"ok": False, "status": "unusable", "error": f"ချိတ်ဆက်မှု မအောင်မြင်ပါ: {exc}"}


def upload_video_to_gemini(
    api_key: str,
    file_path: Path,
    progress_cb: Optional[Callable[[str], None]] = None,
) -> dict:
    """Stream MP4 video via Gemini Files API resumable upload and wait until ACTIVE."""
    file_size = file_path.stat().st_size
    mime_type = "video/mp4"

    with httpx.Client(timeout=180.0) as client:
        if progress_cb:
            progress_cb("Gemini AI ဆီ ဗီဒီယို ပို့နေပါတယ်...")

        init_resp = client.post(
            f"{GEMINI_BASE}/upload/v1beta/files",
            headers={
                "x-goog-api-key": api_key,
                "X-Goog-Upload-Protocol": "resumable",
                "X-Goog-Upload-Command": "start",
                "X-Goog-Upload-Header-Content-Length": str(file_size),
                "X-Goog-Upload-Header-Content-Type": mime_type,
                "Content-Type": "application/json",
            },
            json={"file": {"display_name": file_path.name}},
        )
        if init_resp.status_code not in (200, 201):
            raise RuntimeError(f"HTTP {init_resp.status_code}: {init_resp.text[:240]}")

        upload_url = init_resp.headers.get("x-goog-upload-url")
        if not upload_url:
            raise RuntimeError("Gemini Files API did not return upload URL")

        def _iter_file(path: Path, chunk_size: int = 262144):
            with path.open("rb") as fh:
                while True:
                    chunk = fh.read(chunk_size)
                    if not chunk:
                        break
                    yield chunk

        up_resp = client.post(
            upload_url,
            headers={
                "Content-Length": str(file_size),
                "X-Goog-Upload-Offset": "0",
                "X-Goog-Upload-Command": "upload, finalize",
            },
            content=_iter_file(file_path),
        )
        if up_resp.status_code not in (200, 201):
            raise RuntimeError(f"HTTP {up_resp.status_code}: {up_resp.text[:240]}")

        file_info = up_resp.json().get("file", {})
        file_name = file_info.get("name")
        if not file_name:
            raise RuntimeError("Missing file name from Gemini Files API")

        if progress_cb:
            progress_cb("Gemini AI က ဗီဒီယိုနဲ့ အသံကို စစ်ဆေးနေပါတယ်...")

        for _ in range(90):
            st_resp = client.get(
                f"{GEMINI_BASE}/v1beta/{file_name}",
                headers={"x-goog-api-key": api_key},
            )
            if st_resp.status_code == 200:
                st = st_resp.json()
                if st.get("state") == "ACTIVE":
                    return st
                if st.get("state") == "FAILED":
                    raise RuntimeError(f"Gemini video processing failed: {st}")
            time.sleep(2.0)

        raise RuntimeError("Timed out waiting for Gemini video indexing")


def delete_gemini_file(api_key: str, file_name: str) -> None:
    try:
        with httpx.Client(timeout=15.0) as client:
            client.delete(f"{GEMINI_BASE}/v1beta/{file_name}", headers={"x-goog-api-key": api_key})
    except Exception:
        pass


def _extract_json_block(text: str) -> dict:
    text = text.strip()
    if text.startswith("```"):
        text = re.sub(r"^```(?:json)?\s*", "", text)
        text = re.sub(r"\s*```$", "", text)
    try:
        return json.loads(text)
    except json.JSONDecodeError:
        m = re.search(r"\{.*\}", text, flags=re.DOTALL)
        if m:
            return json.loads(m.group(0))
        raise


def _sanitize_segments(raw_segments: list, duration_sec: float) -> List[Dict]:
    cleaned: List[Dict] = []
    for idx, seg in enumerate(raw_segments or [], start=1):
        if not isinstance(seg, dict):
            continue
        mm_text = str(seg.get("burmese_text") or seg.get("translated_text") or "").strip()
        if not mm_text:
            continue
        try:
            s0 = float(seg.get("start_sec", 0.0))
            s1 = float(seg.get("end_sec", s0 + 3.0))
        except Exception:
            s0, s1 = 0.0, 3.0
        s0 = max(0.0, min(s0, max(0.0, duration_sec - 0.4)))
        s1 = max(s0 + 0.5, min(s1, duration_sec))
        cleaned.append(
            {
                "id": idx,
                "start_sec": round(s0, 2),
                "end_sec": round(s1, 2),
                "original_text": str(seg.get("original_text") or "").strip(),
                "burmese_text": mm_text,
                "delivery_style": str(seg.get("delivery_style") or "Natural expressive storytelling").strip(),
            }
        )

    cleaned.sort(key=lambda x: x["start_sec"])
    for i, item in enumerate(cleaned):
        item["id"] = i + 1
        if i + 1 < len(cleaned) and item["end_sec"] > cleaned[i + 1]["start_sec"]:
            item["end_sec"] = round(max(item["start_sec"] + 0.4, cleaned[i + 1]["start_sec"] - 0.05), 2)
    return cleaned


def _analyze_with_single_key(
    api_key: str,
    proxy_video: Path,
    duration_sec: float,
    mode: str,
    dub_style: str,
    narration_tone: str,
    target_language: str,
    analysis_model: str,
    custom_instruction: str,
    progress_cb: Optional[Callable[[str], None]] = None,
) -> dict:
    uploaded = upload_video_to_gemini(api_key, proxy_video, progress_cb=progress_cb)
    file_name = uploaded["name"]
    file_uri = uploaded["uri"]

    tone_desc = TONE_PROMPTS.get(narration_tone, TONE_PROMPTS["viral_recap"])
    lang_desc = TARGET_LANG_NAMES.get(target_language, TARGET_LANG_NAMES["myanmar"])

    if mode == "subtitles_only":
        task_prompt = f"""You are an expert film translator and subtitle timing specialist.
Watch the ENTIRE video and listen closely to ALL spoken audio from 0.0s to {duration_sec:.2f}s.

GOAL: Keep the original audio and create accurate, time-synced subtitles in {lang_desc}.
RULES:
1. Detect the spoken language(s) accurately.
2. Transcribe EVERY spoken line with precise `start_sec` and `end_sec`.
3. Translate into crisp, natural, fluent spoken {lang_desc} (short & readable on mobile screens, 2–5s per segment).
4. If the video is silent or music-only, write concise visual-story captions in {lang_desc} describing key moments.
5. Cover the entire timeline cleanly up to {duration_sec:.2f}s."""
    elif dub_style == "dub":
        task_prompt = f"""You are a professional movie dubbing director & voice script adapter.
Watch the ENTIRE video and listen to ALL original speech from 0.0s to {duration_sec:.2f}s.

GOAL: Replace original speech with natural dubbed voiceover + synced captions in {lang_desc}.
VOICE TONE: {tone_desc}
RULES:
1. Match each segment's `start_sec` and `end_sec` closely to the original speech & scene rhythm.
2. Translate and adapt into vivid, natural spoken {lang_desc} that sounds awesome read aloud.
3. CRITICAL PACING: Keep sentence length comfortably speakable within `(end_sec - start_sec)` seconds.
4. Put ONLY clean spoken words in `burmese_text` (no brackets, no emojis, no stage directions).
5. Cover the full video up to {duration_sec:.2f}s."""
    else:
        beat_rule = (
            "each 8 to 15 seconds long (max ~35 cohesive beats)"
            if duration_sec > 120
            else "each 3.5 to 7.5 seconds long"
        )
        task_prompt = f"""You are Myanmar's #1 viral Movie Recap YouTube/TikTok storyteller.
Watch EVERY visual scene AND listen to all dialogue/context across the ENTIRE video from 0.0s to {duration_sec:.2f}s.

GOAL: Narrate the story as an authentic, addictive 3RD-PERSON MYANMAR MOVIE RECAP in {lang_desc}, synced directly to the visual scenes!
VOICE TONE: {tone_desc}
STRICT RECAP LAWS (NEVER VIOLATE):
1. ALWAYS narrate in 3RD-PERSON STORYTELLER VOICE ("မင်းသားက...", "မင်းသမီးလေးက...", "အဲ့ဒီအချိန်မှာပဲ...", "မထင်မှတ်ထားဘဲ..."). NEVER copy 1st-person character dialogue literally!
2. Start with an explosive curiosity-gap hook in the first segment (0.0s–4.5s) ("ဇာတ်လမ်းအစမှာတင်...").
3. Break the full {duration_sec:.2f}s video into tight, continuous storytelling beats ({beat_rule}) explaining what happens, why it matters, and dramatic twists with lively Yangon transitions ("ဒါပေမဲ့...", "အဲ့ဒီနောက်မှာတော့...", "တကယ်တမ်းကျတော့...").
4. NEVER output Chinese/Korean/Japanese characters or awkward literal foreign names — refer to characters cleanly as "မင်းသား", "မင်းသမီး", "သူ့ယောက်ျား", "ယောက္ခမကြီး", "သူဌေးလေး", etc.
5. CRITICAL PACING: Keep each segment comfortably speakable within `(end_sec - start_sec)` seconds.
6. Put ONLY clean spoken Myanmar Unicode in `burmese_text` (no brackets, no emojis, no Zawgyi).
7. Cover the entire video cleanly up to {duration_sec:.2f}s."""

    if custom_instruction.strip():
        task_prompt += f"\n\nUSER EXTRA INSTRUCTION:\n{custom_instruction.strip()}\n"

    schema_prompt = """
ALSO inspect the video visually for:
- Any visible channel logos, TV corner bugs, studio watermarks, TikTok/Douyin/Bilibili IDs (`detected_logos`). Give each bounding box in normalized 0..100 percentages (`x_pct`, `y_pct` = top-left corner, `w_pct`, `h_pct` = width & height). Return `[]` if none.
- Any hardcoded/burned-in foreign subtitles already printed on the video (`detected_subtitle_band`: `has_burned_subtitles`, `y_pct` top edge 0..100, `h_pct` band height 0..100).

Return ONLY valid JSON:
{
  "title_mm": "Short catchy title",
  "detected_language": "e.g. Chinese / English / Korean / Music Only",
  "has_speech": true,
  "summary_mm": "1-2 sentence summary",
  "detected_logos": [
    {"label": "Top-right logo", "x_pct": 80.0, "y_pct": 3.0, "w_pct": 16.0, "h_pct": 10.0}
  ],
  "detected_subtitle_band": {
    "has_burned_subtitles": false,
    "y_pct": 82.0,
    "h_pct": 13.0
  },
  "segments": [
    {
      "id": 1,
      "start_sec": 0.0,
      "end_sec": 4.2,
      "original_text": "Original spoken line or scene cue",
      "burmese_text": "သဘာဝကျတဲ့ စာသား",
      "delivery_style": "Engaging dramatic movie recap narrator"
    }
  ]
}
"""

    payload = {
        "contents": [
            {
                "role": "user",
                "parts": [
                    {"file_data": {"mime_type": "video/mp4", "file_uri": file_uri}},
                    {"text": task_prompt + "\n" + schema_prompt},
                ],
            }
        ],
        "generationConfig": {
            "temperature": 0.45 if mode == "subtitles_only" else 0.72,
            "responseMimeType": "application/json",
        },
    }

    try:
        if progress_cb:
            progress_cb("ဘာသာပြန် & ဇာတ်လမ်း Script ဖန်တီးနေပါတယ်...")

        models_to_try = ["gemini-flash-lite-latest", "gemini-3.5-flash-lite", "gemini-3.1-flash-lite", analysis_model]
        for fb in ("gemini-3.5-flash", "gemini-3.8-flash"):
            if fb not in models_to_try:
                models_to_try.append(fb)

        last_err = None
        resp_json = None
        with httpx.Client(timeout=240.0) as client:
            for model_name in models_to_try:
                for attempt in range(2):
                    r = client.post(
                        f"{GEMINI_BASE}/v1beta/models/{model_name}:generateContent",
                        headers={"Content-Type": "application/json", "x-goog-api-key": api_key},
                        json=payload,
                    )
                    if r.status_code == 200:
                        resp_json = r.json()
                        analysis_model = model_name
                        break
                    last_err = f"HTTP {r.status_code} ({model_name}): {r.text[:240]}"
                    if r.status_code in (429, 500, 503, 504) and attempt == 0:
                        time.sleep(2.0)
                        continue
                    break
                if resp_json:
                    break
                if "HTTP 401" in (last_err or "") or "HTTP 403" in (last_err or ""):
                    break

        if not resp_json:
            raise RuntimeError(f"Gemini video analysis failed: {last_err}")

        cands = resp_json.get("candidates") or []
        if not cands:
            raise RuntimeError(f"Gemini returned no candidates: {resp_json}")
        parts = cands[0].get("content", {}).get("parts", [])
        raw_text = "".join(p.get("text", "") for p in parts if isinstance(p, dict))
        parsed = _extract_json_block(raw_text)

        segments = _sanitize_segments(parsed.get("segments", []), duration_sec)
        if not segments:
            raise RuntimeError("Gemini did not produce valid timed segments.")

        clean_logos: List[Dict] = []
        for lg in (parsed.get("detected_logos") or [])[:6]:
            if not isinstance(lg, dict):
                continue
            try:
                xp = max(0.0, min(95.0, float(lg.get("x_pct", 0.0))))
                yp = max(0.0, min(95.0, float(lg.get("y_pct", 0.0))))
                wp = max(2.0, min(45.0, float(lg.get("w_pct", 12.0))))
                hp = max(2.0, min(30.0, float(lg.get("h_pct", 8.0))))
                if xp + wp > 99.0:
                    wp = max(2.0, 99.0 - xp)
                if yp + hp > 99.0:
                    hp = max(2.0, 99.0 - yp)
                clean_logos.append(
                    {"label": str(lg.get("label") or "Logo").strip(), "x_pct": round(xp, 1), "y_pct": round(yp, 1), "w_pct": round(wp, 1), "h_pct": round(hp, 1)}
                )
            except Exception:
                continue

        raw_band = parsed.get("detected_subtitle_band") or {}
        try:
            band_y = max(45.0, min(92.0, float(raw_band.get("y_pct", 82.0))))
            band_h = max(6.0, min(28.0, float(raw_band.get("h_pct", 13.0))))
            if band_y + band_h > 99.0:
                band_h = max(6.0, 99.0 - band_y)
            sub_band = {"has_burned_subtitles": bool(raw_band.get("has_burned_subtitles", False)), "y_pct": round(band_y, 1), "h_pct": round(band_h, 1)}
        except Exception:
            sub_band = {"has_burned_subtitles": False, "y_pct": 82.0, "h_pct": 13.0}

        return {
            "analysis_model": analysis_model,
            "title_mm": str(parsed.get("title_mm") or "Movie Recap").strip(),
            "detected_language": str(parsed.get("detected_language") or "Unknown").strip(),
            "has_speech": bool(parsed.get("has_speech", True)),
            "summary_mm": str(parsed.get("summary_mm") or "").strip(),
            "detected_logos": clean_logos,
            "detected_subtitle_band": sub_band,
            "segments": segments,
        }
    finally:
        delete_gemini_file(api_key, file_name)


def analyze_video_with_key_pool(
    api_keys: List[str],
    proxy_video: Path,
    duration_sec: float,
    mode: str,
    dub_style: str = "recap",
    narration_tone: str = "viral_recap",
    target_language: str = "myanmar",
    analysis_model: str = "gemini-2.5-flash",
    custom_instruction: str = "",
    progress_cb: Optional[Callable[[str], None]] = None,
) -> dict:
    """Try each key in the user's Gemini Key Pool automatically until one succeeds."""
    if not api_keys:
        raise RuntimeError("Google AI Studio API Key အနည်းဆုံး ၁ ခု ထည့်ပေးပါ။")
    errors: List[str] = []
    for idx, key in enumerate(api_keys):
        try:
            if idx > 0 and progress_cb:
                progress_cb(f"Key #{idx + 1} သို့ အလိုအလျောက် ပြောင်းလဲ ချိတ်ဆက်နေပါတယ်...")
            return _analyze_with_single_key(
                api_key=key,
                proxy_video=proxy_video,
                duration_sec=duration_sec,
                mode=mode,
                dub_style=dub_style,
                narration_tone=narration_tone,
                target_language=target_language,
                analysis_model=analysis_model,
                custom_instruction=custom_instruction,
                progress_cb=progress_cb,
            )
        except Exception as exc:
            errors.append(f"Key#{idx + 1}: {exc}")
    raise RuntimeError("Gemini Key Pool အားလုံး မအောင်မြင်ပါ: " + " | ".join(errors))


def _pcm_to_wav(pcm_bytes: bytes, out_wav: Path, sample_rate: int = 24000, channels: int = 1) -> None:
    with wave.open(str(out_wav), "wb") as wf:
        wf.setnchannels(channels)
        wf.setsampwidth(2)
        wf.setframerate(sample_rate)
        wf.writeframes(pcm_bytes)


def _polish_wav(
    raw_audio: Path,
    out_wav: Path,
    speed: float = 1.0,
    pitch_hz: int = 0,
    target_sr: int = 48000,
    target_ch: int = 2,
) -> Path:
    """Apply studio vocal polish + optional speed (0.85..1.50x) & pitch shift (-10..+15 Hz)."""
    speed = max(0.80, min(1.55, float(speed)))
    pitch_hz = max(-15, min(20, int(pitch_hz)))

    filters = [
        "silenceremove=start_periods=1:start_duration=0.02:start_threshold=-45dB",
        "areverse",
        "silenceremove=start_periods=1:start_duration=0.02:start_threshold=-45dB",
        "areverse",
    ]

    # Pitch shift via sample-rate shift + compensating atempo (preserves natural timbre cleanly!)
    pitch_factor = 1.0 + (pitch_hz * 0.008)  # +10Hz -> ~+8% crisp brighter pitch
    effective_atempo = speed
    if abs(pitch_hz) >= 1:
        filters.append(f"aresample=48000")
        filters.append(f"asetrate={int(round(48000 * pitch_factor))}")
        filters.append(f"aresample={target_sr}")
        effective_atempo = speed / pitch_factor

    # Chain atempo cleanly within [0.5, 2.0]
    if abs(effective_atempo - 1.0) > 0.01:
        effective_atempo = max(0.55, min(1.85, effective_atempo))
        filters.append(f"atempo={effective_atempo:.4f}")

    filters.append(STUDIO_AF)
    af = ",".join(filters)

    cmd = [find_ffmpeg(), "-y", "-i", str(raw_audio), "-af", af, "-ar", str(target_sr), "-ac", str(target_ch), str(out_wav)]
    res = subprocess.run(cmd, capture_output=True, text=True)
    if res.returncode != 0 or not out_wav.exists() or out_wav.stat().st_size < 1000:
        fallback_af = f"atempo={max(0.6, min(1.6, speed)):.4f},{STUDIO_AF}"
        subprocess.run(
            [find_ffmpeg(), "-y", "-i", str(raw_audio), "-af", fallback_af, "-ar", str(target_sr), "-ac", str(target_ch), str(out_wav)],
            capture_output=True,
            text=True,
            check=True,
        )
    return out_wav


def _tts_gemini_38_interactions(api_key: str, text: str, voice: str, style: str, model: str, raw_out: Path) -> Path:
    payload = {
        "model": model,
        "input": [
            {
                "type": "user_input",
                "content": [
                    {
                        "type": "text",
                        "text": text,
                        "annotations": [{"type": "speech_metadata", "style": style or "Natural expressive Burmese storytelling"}],
                    }
                ],
            }
        ],
        "response_format": {"type": "audio"},
        "generation_config": {"speech_config": [{"voice": voice}]},
    }
    with httpx.Client(timeout=120.0) as client:
        r = client.post(
            f"{GEMINI_BASE}/v1beta/interactions",
            headers={"Content-Type": "application/json", "x-goog-api-key": api_key},
            json=payload,
        )
        if r.status_code != 200:
            raise RuntimeError(f"HTTP {r.status_code}: {r.text[:220]}")
        body = r.json()
        audio_b64, mime = None, "audio/wav"
        for st in body.get("steps", []):
            for c in st.get("content", []):
                if isinstance(c, dict) and c.get("type") == "audio":
                    audio_b64, mime = c.get("data"), c.get("mime_type", mime)
                    break
        if not audio_b64:
            for out in body.get("outputs", []):
                if isinstance(out, dict) and out.get("type") == "audio":
                    audio_b64, mime = out.get("data"), out.get("mime_type", mime)
                    break
        if not audio_b64:
            raise RuntimeError("No audio data returned by Gemini 3.8 TTS")
        raw_bytes = base64.b64decode(audio_b64)
        if "pcm" in mime.lower() or "l16" in mime.lower():
            _pcm_to_wav(raw_bytes, raw_out, sample_rate=24000)
        else:
            raw_out.write_bytes(raw_bytes)
        return raw_out


def _tts_gemini_25_generate_content(api_key: str, text: str, voice: str, style: str, raw_out: Path) -> Path:
    prompt_text = f"Speak the following text naturally and expressively ({style}). Speak ONLY the text:\n{text}"
    payload = {
        "contents": [{"parts": [{"text": prompt_text}]}],
        "generationConfig": {
            "responseModalities": ["AUDIO"],
            "speechConfig": {"voiceConfig": {"prebuiltVoiceConfig": {"voiceName": voice}}},
        },
    }
    with httpx.Client(timeout=120.0) as client:
        r = client.post(
            f"{GEMINI_BASE}/v1beta/models/gemini-2.5-flash-preview-tts:generateContent",
            headers={"Content-Type": "application/json", "x-goog-api-key": api_key},
            json=payload,
        )
        if r.status_code != 200:
            raise RuntimeError(f"HTTP {r.status_code}: {r.text[:220]}")
        body = r.json()
        for cand in body.get("candidates", []):
            for part in cand.get("content", {}).get("parts", []):
                inline = part.get("inlineData") or part.get("inline_data")
                if inline and inline.get("data"):
                    raw_bytes = base64.b64decode(inline["data"])
                    mime = inline.get("mimeType") or inline.get("mime_type") or "audio/L16;rate=24000"
                    if "l16" in mime.lower() or "pcm" in mime.lower():
                        m = re.search(r"rate=(\d+)", mime)
                        sr = int(m.group(1)) if m else 24000
                        _pcm_to_wav(raw_bytes, raw_out, sample_rate=sr)
                    else:
                        raw_out.write_bytes(raw_bytes)
                    return raw_out
        raise RuntimeError("No audio inlineData from gemini-2.5-flash-preview-tts")


def _tts_edge(text: str, edge_voice: str, raw_out: Path, rate_pct: int = 0) -> Path:
    rate_str = f"{'+' if rate_pct >= 0 else ''}{rate_pct}%"

    async def _run():
        comm = edge_tts.Communicate(text=text, voice=edge_voice, rate=rate_str)
        await comm.save(str(raw_out))

    asyncio.run(_run())
    return raw_out


def resolve_voice_choice(voice_spec: str) -> Tuple[str, str]:
    """Parse voice spec like 'edge:my-MM-ThihaNeural' or 'gemini:Puck'."""
    if ":" in voice_spec:
        eng, vid = voice_spec.split(":", 1)
        return eng.strip(), vid.strip()
    if voice_spec.startswith("my-") or voice_spec.startswith("en-") or voice_spec.startswith("th-"):
        return "edge", voice_spec
    return "gemini", voice_spec or "Puck"


def synthesize_segment_voice(
    api_keys: List[str],
    text: str,
    voice_spec: str,
    style: str,
    out_wav: Path,
    speed: float = 1.15,
    pitch_hz: int = 0,
    allow_edge_fallback: bool = True,
    fallback_edge_voice: str = "my-MM-ThihaNeural",
    batch_idx: int = 0,
    target_sr: int = 48000,
    target_ch: int = 2,
) -> Tuple[Path, str]:
    """Synthesize a Burmese/multilingual voiceover line using selected voice + multi-key rotation."""
    engine, vid = resolve_voice_choice(voice_spec)
    raw_tmp = out_wav.with_suffix(".raw.wav")
    raw_mp3 = out_wav.with_suffix(".raw.mp3")

    if engine == "edge":
        _tts_edge(text, vid, raw_mp3, rate_pct=0)
        _polish_wav(raw_mp3, out_wav, speed=speed, pitch_hz=pitch_hz, target_sr=target_sr, target_ch=target_ch)
        raw_mp3.unlink(missing_ok=True)
        return out_wav, f"Edge ({vid})"

    # Gemini TTS with multi-key rotation + model cascade!
    errors: List[str] = []
    if api_keys:
        # Rotate starting key across segments to spread load evenly across all keys in pool!
        ordered_keys = [api_keys[(batch_idx + offset) % len(api_keys)] for offset in range(len(api_keys))]
        primary_38 = "gemini-3.8-flash-tts" if batch_idx % 2 == 0 else "gemini-3.8-flash-lite-tts"
        secondary_38 = "gemini-3.8-flash-lite-tts" if primary_38 == "gemini-3.8-flash-tts" else "gemini-3.8-flash-tts"

        for k in ordered_keys:
            for model_38 in (primary_38, secondary_38):
                try:
                    _tts_gemini_38_interactions(k, text, vid, style, model_38, raw_tmp)
                    _polish_wav(raw_tmp, out_wav, speed=speed, pitch_hz=pitch_hz, target_sr=target_sr, target_ch=target_ch)
                    raw_tmp.unlink(missing_ok=True)
                    return out_wav, f"{model_38} ({vid})"
                except Exception as exc:
                    errors.append(f"{model_38}: {exc}")

            try:
                _tts_gemini_25_generate_content(k, text, vid, style, raw_tmp)
                _polish_wav(raw_tmp, out_wav, speed=speed, pitch_hz=pitch_hz, target_sr=target_sr, target_ch=target_ch)
                raw_tmp.unlink(missing_ok=True)
                return out_wav, f"gemini-2.5-tts ({vid})"
            except Exception as exc:
                errors.append(f"2.5-tts: {exc}")

    if allow_edge_fallback:
        _tts_edge(text, fallback_edge_voice, raw_mp3, rate_pct=0)
        _polish_wav(raw_mp3, out_wav, speed=speed, pitch_hz=pitch_hz, target_sr=target_sr, target_ch=target_ch)
        raw_mp3.unlink(missing_ok=True)
        return out_wav, f"Edge-Fallback ({fallback_edge_voice})"

    raise RuntimeError("Gemini TTS failed across key pool: " + " | ".join(errors[:3]))

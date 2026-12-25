"""Google AI Studio (Gemini) Multimodal Video Analyzer & Burmese Voiceover TTS Engine."""
from __future__ import annotations

import asyncio
import base64
import json
import os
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

GEMINI_VOICES = [
    {"id": "Puck", "label": "Puck — သွက်လက် ရုပ်ရှင်ပြန်ပြော (Male)", "gender": "male"},
    {"id": "Charon", "label": "Charon — တည်ငြိမ် လေးနက် (Male Deep)", "gender": "male"},
    {"id": "Fenrir", "label": "Fenrir — စိတ်လှုပ်ရှား အက်ရှင် (Male Intense)", "gender": "male"},
    {"id": "Kore", "label": "Kore — ကြည်လင် ရှင်းလင်း (Female Clear)", "gender": "female"},
    {"id": "Aoede", "label": "Aoede — နွေးထွေး ဖော်ရွေ (Female Warm)", "gender": "female"},
    {"id": "Algenib", "label": "Algenib — သြဇာရှိ Documentary (Male Gravelly)", "gender": "male"},
    {"id": "Sulafat", "label": "Sulafat — ချိုသာ ပုံပြော (Female Storytelling)", "gender": "female"},
]

TONE_PROMPTS = {
    "viral_recap": "Engaging, dramatic, fast-paced Myanmar Movie Recap YouTube/TikTok narrator with natural Yangon storytelling rhythm",
    "funny_casual": "Witty, funny, energetic Myanmar YouTuber explaining a crazy movie scene with lively slang and humor",
    "suspense_thriller": "Tense, gripping, mysterious Myanmar thriller narrator building suspense step by step",
    "calm_documentary": "Warm, clear, calm Myanmar documentary narrator with smooth articulate pacing",
}


def verify_gemini_api_key(api_key: str) -> dict:
    """Verify a Google AI Studio API key and inspect available vision/TTS models."""
    api_key = (api_key or "").strip()
    if not api_key:
        return {"ok": False, "error": "Google AI Studio API Key ထည့်ပေးပါ။"}

    try:
        with httpx.Client(timeout=20.0) as client:
            r = client.get(
                f"{GEMINI_BASE}/v1beta/models",
                params={"pageSize": 100},
                headers={"x-goog-api-key": api_key},
            )
            if r.status_code != 200:
                msg = r.text[:240]
                return {"ok": False, "error": f"API Key မမှန်ပါ သို့မဟုတ် အသုံးပြုခွင့်မရှိပါ (HTTP {r.status_code}): {msg}"}
            models = [m.get("name", "").replace("models/", "") for m in r.json().get("models", [])]
            return {
                "ok": True,
                "model_count": len(models),
                "has_tts_38": "gemini-3.8-flash-tts" in models or "gemini-3.8-flash-lite-tts" in models,
                "has_tts_25": "gemini-2.5-flash-preview-tts" in models or "gemini-2.5-pro-preview-tts" in models,
                "recommended_analysis": "gemini-2.5-flash" if "gemini-2.5-flash" in models else (models[0] if models else "gemini-2.5-flash"),
            }
    except Exception as exc:
        return {"ok": False, "error": f"ချိတ်ဆက်မှု မအောင်မြင်ပါ: {exc}"}


def upload_video_to_gemini(
    api_key: str,
    file_path: Path,
    progress_cb: Optional[Callable[[str], None]] = None,
) -> dict:
    """Upload MP4 video using Gemini Files API resumable upload and wait until ACTIVE."""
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
            raise RuntimeError(f"Gemini file upload init failed (HTTP {init_resp.status_code}): {init_resp.text[:300]}")

        upload_url = init_resp.headers.get("x-goog-upload-url")
        if not upload_url:
            raise RuntimeError("Gemini Files API did not return an upload URL.")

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
            raise RuntimeError(f"Gemini file upload failed (HTTP {up_resp.status_code}): {up_resp.text[:300]}")

        file_info = up_resp.json().get("file", {})
        file_name = file_info.get("name")
        if not file_name:
            raise RuntimeError(f"Unexpected Gemini upload response: {up_resp.text[:300]}")

        # Wait until Gemini finishes video frame/audio indexing
        if progress_cb:
            progress_cb("Gemini AI က ဗီဒီယိုကို သေချာကြည့်ရှု စစ်ဆေးနေပါတယ်...")

        for _ in range(90):
            st_resp = client.get(
                f"{GEMINI_BASE}/v1beta/{file_name}",
                headers={"x-goog-api-key": api_key},
            )
            if st_resp.status_code == 200:
                st = st_resp.json()
                state = st.get("state")
                if state == "ACTIVE":
                    return st
                if state == "FAILED":
                    raise RuntimeError(f"Gemini video processing failed: {st}")
            time.sleep(2.0)

        raise RuntimeError("Timed out waiting for Gemini to process the uploaded video.")


def delete_gemini_file(api_key: str, file_name: str) -> None:
    try:
        with httpx.Client(timeout=15.0) as client:
            client.delete(
                f"{GEMINI_BASE}/v1beta/{file_name}",
                headers={"x-goog-api-key": api_key},
            )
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
        mm_text = str(seg.get("burmese_text") or "").strip()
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
                "delivery_style": str(seg.get("delivery_style") or "Natural expressive Burmese").strip(),
            }
        )

    cleaned.sort(key=lambda x: x["start_sec"])
    for i, item in enumerate(cleaned):
        item["id"] = i + 1
        if i + 1 < len(cleaned) and item["end_sec"] > cleaned[i + 1]["start_sec"]:
            item["end_sec"] = round(max(item["start_sec"] + 0.4, cleaned[i + 1]["start_sec"] - 0.05), 2)
    return cleaned


def analyze_video_with_gemini(
    api_key: str,
    proxy_video: Path,
    duration_sec: float,
    mode: str,
    dub_style: str = "recap",
    narration_tone: str = "viral_recap",
    analysis_model: str = "gemini-2.5-flash",
    custom_instruction: str = "",
    progress_cb: Optional[Callable[[str], None]] = None,
) -> dict:
    """Upload video to Gemini, watch/listen carefully, and generate timed Burmese script/captions."""
    uploaded = upload_video_to_gemini(api_key, proxy_video, progress_cb=progress_cb)
    file_name = uploaded["name"]
    file_uri = uploaded["uri"]

    tone_desc = TONE_PROMPTS.get(narration_tone, TONE_PROMPTS["viral_recap"])

    if mode == "subtitles_only":
        task_prompt = f"""You are an expert Myanmar film translator and subtitle timing specialist.
Carefully watch the ENTIRE video and listen closely to ALL spoken audio from 0.0 seconds to {duration_sec:.2f} seconds.

GOAL: Keep the original audio and create accurate, time-synced, natural spoken Burmese (မြန်မာစကားပြော) subtitles.

RULES:
1. Detect the spoken language(s) in the video accurately.
2. Transcribe EVERY spoken line / narration sentence with precise `start_sec` and `end_sec` matching when the voice actually speaks.
3. Translate each line into crisp, natural, fluent colloquial Burmese Unicode (NOT stiff literal textbook translation).
4. Keep each subtitle segment concise (ideally 2–5 seconds long, max ~18–26 words) so it reads effortlessly on a mobile phone screen.
5. If there is NO spoken dialogue (silent or music-only clip), write short visual-story Burmese captions describing the key scenes across the timeline.
6. NEVER skip parts of the video; cover the full timeline up to {duration_sec:.2f}s.
7. Use proper Myanmar Unicode (Pyidaungsu / Noto Sans Myanmar standard), NEVER Zawgyi."""
    elif dub_style == "dub":
        task_prompt = f"""You are a professional Myanmar movie dubbing director & voice script adapter.
Carefully watch the ENTIRE video and listen to ALL original speech from 0.0 seconds to {duration_sec:.2f} seconds.

GOAL: Mute the original foreign speech and replace it with natural Burmese voiceover dubbing + synced Burmese captions.
VOICE TONE: {tone_desc}

RULES:
1. Match each spoken segment's `start_sec` and `end_sec` closely to the video's scenes and dialogue rhythm.
2. Translate and adapt every line into vivid, natural spoken Myanmar (မြန်မာစကားပြော) that sounds awesome when spoken aloud by a Burmese voice actor.
3. CRITICAL PACING: Keep the Burmese sentence length comfortably speakable within `(end_sec - start_sec)` seconds (roughly 2.5–3.2 Burmese syllables per second) so the dubbed audio fits smoothly without rushing.
4. For each segment, include a short English `delivery_style` acting cue (e.g., "Urgent whisper", "Excited movie host", "Shocked reaction").
5. Do NOT include stage brackets like [laugh] or (pause) inside `burmese_text` — write pure clean spoken Burmese Unicode only.
6. Cover the full video from start to {duration_sec:.2f}s."""
    else:  # burmese_dub_recap + recap
        task_prompt = f"""You are a viral Myanmar Movie Recap YouTube/TikTok storyteller (like top Burmese Movie Recap channels).
Carefully watch EVERY visual scene AND listen to the dialogue/context across the ENTIRE video from 0.0 seconds to {duration_sec:.2f} seconds.

GOAL: Create a gripping, binge-worthy Burmese Movie Recap narration script synced directly to the scenes on screen! The original audio will be muted/ducked, replaced by your Burmese narration + burned-in Burmese captions.
VOICE TONE: {tone_desc}

RULES:
1. Start with a punchy, curiosity-gap hook in the very first segment (0.0s–4.5s) that makes mobile viewers stop scrolling!
2. Break the full {duration_sec:.2f}s video into tight, flowing narration beats ({'each 8 to 15 seconds long, max ~35 beats' if duration_sec > 120 else 'each 3.5 to 7.5 seconds long'}) so EVERY visual moment matches what the narrator is explaining.
3. Write in super natural, engaging spoken Myanmar (ရန်ကုန်/မြန်မာ စကားပြော ဇာတ်လမ်းပြန်ပြောစတိုင်) — e.g., lively transitions, clear character actions, emotional tension, zero robotic formal phrasing.
4. CRITICAL PACING: Each segment's `burmese_text` MUST fit comfortably inside `(end_sec - start_sec)` seconds when spoken aloud (~10–22 short words per 4–6 second beat). Never write overly long paragraphs for a 3-second scene!
5. Give each beat a short English `delivery_style` cue for the TTS voice actor (e.g. "Dramatic suspenseful movie recap hook", "Fast exciting action narration", "Shocking plot twist reveal").
6. Pure clean Myanmar Unicode ONLY inside `burmese_text` (NO brackets, NO emojis, NO English stage directions, NO Zawgyi).
7. Cover the entire video cleanly up to {duration_sec:.2f}s without leaving huge silent gaps."""

    if custom_instruction.strip():
        task_prompt += f"\n\nUSER EXTRA INSTRUCTION:\n{custom_instruction.strip()}\n"

    schema_prompt = """
ALSO inspect the video visually for:
- Any visible channel logos, TV corner bugs, studio watermarks, TikTok/Douyin/Reels IDs (`detected_logos`). Give each bounding box in normalized 0..100 percentages (`x_pct`, `y_pct` = top-left corner, `w_pct`, `h_pct` = width & height). Return `[]` if none are visible.
- Any hardcoded/burned-in foreign subtitles already printed on the video (`detected_subtitle_band`: `has_burned_subtitles`, `y_pct` top edge 0..100, `h_pct` band height 0..100).

Return ONLY valid JSON matching this exact structure:
{
  "title_mm": "Short catchy Burmese title for this recap/clip",
  "detected_language": "e.g. English / Korean / Chinese / Music Only",
  "has_speech": true,
  "summary_mm": "1-2 sentence Burmese summary of what happens in this video",
  "detected_logos": [
    {"label": "Top-right channel logo", "x_pct": 80.0, "y_pct": 3.0, "w_pct": 16.0, "h_pct": 10.0}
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
      "original_text": "Original spoken line or brief visual note",
      "burmese_text": "သဘာဝကျတဲ့ မြန်မာစာသား",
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
            progress_cb("မြန်မာစာတန်းနဲ့ ဇာတ်လမ်း Script ဖန်တီးနေပါတယ်...")

        models_to_try = [analysis_model]
        for fallback in (
            "gemini-2.5-flash",
            "gemini-3.5-flash",
            "gemini-3.8-flash",
            "gemini-2.5-flash-lite",
            "gemini-flash-lite-latest",
        ):
            if fallback not in models_to_try:
                models_to_try.append(fallback)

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
                    last_err = f"HTTP {r.status_code} ({model_name}): {r.text[:280]}"
                    if r.status_code in (429, 500, 503, 504) and attempt == 0:
                        time.sleep(2.0)
                        continue
                    break
                if resp_json:
                    break
                # Stop immediately on auth error (401/403)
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
            raise RuntimeError("Gemini did not produce any valid timed Burmese segments.")

        # Sanitize detected logos (0..100 pct boxes)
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
                    {
                        "label": str(lg.get("label") or "Logo").strip(),
                        "x_pct": round(xp, 1),
                        "y_pct": round(yp, 1),
                        "w_pct": round(wp, 1),
                        "h_pct": round(hp, 1),
                    }
                )
            except Exception:
                continue

        raw_band = parsed.get("detected_subtitle_band") or {}
        try:
            band_y = max(50.0, min(92.0, float(raw_band.get("y_pct", 82.0))))
            band_h = max(6.0, min(28.0, float(raw_band.get("h_pct", 13.0))))
            if band_y + band_h > 99.0:
                band_h = max(6.0, 99.0 - band_y)
            sub_band = {
                "has_burned_subtitles": bool(raw_band.get("has_burned_subtitles", False)),
                "y_pct": round(band_y, 1),
                "h_pct": round(band_h, 1),
            }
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


def _pcm_to_wav(pcm_bytes: bytes, out_wav: Path, sample_rate: int = 24000, channels: int = 1) -> None:
    with wave.open(str(out_wav), "wb") as wf:
        wf.setnchannels(channels)
        wf.setsampwidth(2)  # 16-bit PCM
        wf.setframerate(sample_rate)
        wf.writeframes(pcm_bytes)


def _polish_wav_to_48k(raw_audio: Path, out_wav: Path) -> Path:
    """Convert any audio to clean 48kHz stereo broadcast-polished WAV with trimmed dead edges."""
    af = (
        "silenceremove=start_periods=1:start_duration=0.02:start_threshold=-45dB,"
        "areverse,silenceremove=start_periods=1:start_duration=0.02:start_threshold=-45dB,areverse,"
        + STUDIO_AF
    )
    cmd = [
        find_ffmpeg(),
        "-y",
        "-i",
        str(raw_audio),
        "-af",
        af,
        "-ar",
        "48000",
        "-ac",
        "2",
        str(out_wav),
    ]
    res = subprocess.run(cmd, capture_output=True, text=True)
    if res.returncode != 0 or not out_wav.exists() or out_wav.stat().st_size < 1000:
        # Fallback without silenceremove in case clip was ultra-short
        subprocess.run(
            [find_ffmpeg(), "-y", "-i", str(raw_audio), "-af", STUDIO_AF, "-ar", "48000", "-ac", "2", str(out_wav)],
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
                        "annotations": [
                            {
                                "type": "speech_metadata",
                                "style": style or "Natural expressive Burmese storytelling",
                            }
                        ],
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
            raise RuntimeError(f"HTTP {r.status_code}: {r.text[:240]}")
        body = r.json()
        audio_b64 = None
        mime = "audio/wav"
        for st in body.get("steps", []):
            for c in st.get("content", []):
                if isinstance(c, dict) and c.get("type") == "audio":
                    audio_b64 = c.get("data")
                    mime = c.get("mime_type", mime)
                    break
        if not audio_b64:
            for out in body.get("outputs", []):
                if isinstance(out, dict) and out.get("type") == "audio":
                    audio_b64 = out.get("data")
                    mime = out.get("mime_type", mime)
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
    prompt_text = f"Speak the following Burmese text naturally and expressively ({style}). Speak ONLY the Burmese text:\n{text}"
    payload = {
        "contents": [{"parts": [{"text": prompt_text}]}],
        "generationConfig": {
            "responseModalities": ["AUDIO"],
            "speechConfig": {
                "voiceConfig": {
                    "prebuiltVoiceConfig": {"voiceName": voice}
                }
            },
        },
    }
    with httpx.Client(timeout=120.0) as client:
        r = client.post(
            f"{GEMINI_BASE}/v1beta/models/gemini-2.5-flash-preview-tts:generateContent",
            headers={"Content-Type": "application/json", "x-goog-api-key": api_key},
            json=payload,
        )
        if r.status_code != 200:
            raise RuntimeError(f"HTTP {r.status_code}: {r.text[:240]}")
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
        raise RuntimeError("No audio inlineData returned by gemini-2.5-flash-preview-tts")


def _tts_edge_burmese(text: str, edge_voice: str, raw_out: Path) -> Path:
    async def _run():
        comm = edge_tts.Communicate(text=text, voice=edge_voice, rate="+4%")
        await comm.save(str(raw_out))

    asyncio.run(_run())
    return raw_out


def synthesize_segment_voice(
    api_key: str,
    text: str,
    voice: str,
    style: str,
    out_wav: Path,
    tts_engine: str = "gemini",
    edge_voice: str = "my-MM-ThihaNeural",
    allow_edge_fallback: bool = True,
    batch_idx: int = 0,
) -> Tuple[Path, str]:
    """Synthesize a single Burmese voiceover line using Gemini AI Studio TTS (with resilient fallback)."""
    raw_tmp = out_wav.with_suffix(".raw.wav")
    raw_mp3 = out_wav.with_suffix(".raw.mp3")

    if tts_engine == "edge":
        _tts_edge_burmese(text, edge_voice, raw_mp3)
        _polish_wav_to_48k(raw_mp3, out_wav)
        raw_mp3.unlink(missing_ok=True)
        return out_wav, f"edge-tts ({edge_voice})"

    # Alternate 3.8 flash and 3.8 flash-lite to double free-tier daily quota, then fallback to 2.5 preview TTS!
    primary_38 = "gemini-3.8-flash-tts" if batch_idx % 2 == 0 else "gemini-3.8-flash-lite-tts"
    secondary_38 = "gemini-3.8-flash-lite-tts" if primary_38 == "gemini-3.8-flash-tts" else "gemini-3.8-flash-tts"

    errors: List[str] = []
    for model_38 in (primary_38, secondary_38):
        try:
            _tts_gemini_38_interactions(api_key, text, voice, style, model_38, raw_tmp)
            _polish_wav_to_48k(raw_tmp, out_wav)
            raw_tmp.unlink(missing_ok=True)
            return out_wav, model_38
        except Exception as exc:
            errors.append(f"{model_38}: {exc}")
            if "429" in str(exc):
                time.sleep(1.5)

    # Universal Gemini 2.5 Flash Preview TTS fallback (available on standard AI Studio keys)
    try:
        _tts_gemini_25_generate_content(api_key, text, voice, style, raw_tmp)
        _polish_wav_to_48k(raw_tmp, out_wav)
        raw_tmp.unlink(missing_ok=True)
        return out_wav, "gemini-2.5-flash-preview-tts"
    except Exception as exc:
        errors.append(f"gemini-2.5-flash-preview-tts: {exc}")

    if allow_edge_fallback:
        _tts_edge_burmese(text, edge_voice, raw_mp3)
        _polish_wav_to_48k(raw_mp3, out_wav)
        raw_mp3.unlink(missing_ok=True)
        return out_wav, f"edge-tts-fallback ({edge_voice})"

    raise RuntimeError("Gemini TTS failed across all models: " + " | ".join(errors))

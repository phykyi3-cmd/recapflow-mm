"""Ultra-Fast Audio Transcription (AssemblyAI & Groq Whisper) + Text-Only Gemini Translate/Retell."""
from __future__ import annotations

import json
import re
import subprocess
import time
from pathlib import Path
from typing import Callable, Dict, List, Optional

import httpx

from .gemini_engine import GEMINI_BASE, TARGET_LANG_NAMES, TONE_PROMPTS, _extract_json_block, _sanitize_segments
from .video_downloader import find_ffmpeg


def extract_speech_mp3(video_path: Path, out_mp3: Path) -> Path:
    """Extract lightweight 16kHz mono MP3 audio from any video in 1-3 seconds."""
    subprocess.run(
        [
            find_ffmpeg(),
            "-y",
            "-i",
            str(video_path),
            "-vn",
            "-ac",
            "1",
            "-ar",
            "16000",
            "-b:a",
            "48k",
            str(out_mp3),
        ],
        capture_output=True,
        text=True,
        check=True,
    )
    return out_mp3


def verify_assemblyai_key(api_key: str) -> dict:
    api_key = (api_key or "").strip()
    if not api_key:
        return {"ok": False, "error": "AssemblyAI API Key ထည့်ပါ။"}
    try:
        with httpx.Client(timeout=15.0) as c:
            r = c.get("https://api.assemblyai.com/v2/transcript?limit=1", headers={"authorization": api_key})
            if r.status_code == 200:
                return {"ok": True, "masked": f"••••{api_key[-4:]}" if len(api_key) >= 6 else "••••"}
            return {"ok": False, "error": f"AssemblyAI Key မမှန်ပါ (HTTP {r.status_code})"}
    except Exception as exc:
        return {"ok": False, "error": str(exc)}


def verify_groq_key(api_key: str) -> dict:
    api_key = (api_key or "").strip()
    if not api_key:
        return {"ok": False, "error": "Groq API Key ထည့်ပါ။"}
    try:
        with httpx.Client(timeout=15.0) as c:
            r = c.get("https://api.groq.com/openai/v1/models", headers={"Authorization": f"Bearer {api_key}"})
            if r.status_code == 200:
                return {"ok": True, "masked": f"••••{api_key[-4:]}" if len(api_key) >= 6 else "••••"}
            return {"ok": False, "error": f"Groq Key မမှန်ပါ (HTTP {r.status_code})"}
    except Exception as exc:
        return {"ok": False, "error": str(exc)}


def transcribe_with_assemblyai(
    api_key: str,
    audio_mp3: Path,
    progress_cb: Optional[Callable[[str], None]] = None,
) -> Dict:
    """Upload audio to AssemblyAI and return timestamped sentence segments."""
    headers = {"authorization": api_key.strip()}
    with httpx.Client(timeout=180.0) as client:
        if progress_cb:
            progress_cb("AssemblyAI ဆီ အသံဖိုင် ပို့နေပါတယ်...")
        with audio_mp3.open("rb") as f:
            up = client.post("https://api.assemblyai.com/v2/upload", headers=headers, content=f.read())
        if up.status_code != 200:
            raise RuntimeError(f"AssemblyAI upload error (HTTP {up.status_code}): {up.text[:200]}")
        upload_url = up.json()["upload_url"]

        if progress_cb:
            progress_cb("AssemblyAI က အသံကို စာသားပြောင်းနေပါတယ်...")
        tr = client.post(
            "https://api.assemblyai.com/v2/transcript",
            headers={**headers, "content-type": "application/json"},
            json={"audio_url": upload_url, "language_detection": True, "punctuate": True},
        )
        if tr.status_code not in (200, 201):
            raise RuntimeError(f"AssemblyAI transcript start failed: {tr.text[:200]}")
        tid = tr.json()["id"]

        for _ in range(180):
            st = client.get(f"https://api.assemblyai.com/v2/transcript/{tid}", headers=headers).json()
            status = st.get("status")
            if status == "completed":
                lang = st.get("language_code") or "auto"
                # Fetch sentence-level timings
                sent_r = client.get(f"https://api.assemblyai.com/v2/transcript/{tid}/sentences", headers=headers)
                segments = []
                if sent_r.status_code == 200:
                    for idx, s in enumerate(sent_r.json().get("sentences", []), start=1):
                        segments.append(
                            {
                                "id": idx,
                                "start_sec": round(float(s.get("start", 0)) / 1000.0, 2),
                                "end_sec": round(float(s.get("end", 1000)) / 1000.0, 2),
                                "text": str(s.get("text") or "").strip(),
                            }
                        )
                if not segments and st.get("text"):
                    segments.append({"id": 1, "start_sec": 0.0, "end_sec": float(st.get("audio_duration") or 10.0), "text": st["text"]})
                return {"engine": "AssemblyAI", "language": lang, "segments": segments}
            if status == "error":
                raise RuntimeError(f"AssemblyAI failed: {st.get('error')}")
            time.sleep(2.5)
        raise RuntimeError("AssemblyAI transcription timed out.")


def transcribe_with_groq_whisper(
    api_key: str,
    audio_mp3: Path,
    progress_cb: Optional[Callable[[str], None]] = None,
) -> Dict:
    """Blazing-fast Whisper-Large-v3-Turbo via Groq API (great for Chinese, English, Korean, Japanese)."""
    if progress_cb:
        progress_cb("Groq Whisper AI က အသံကို အမြန်ဆုံး စာသားပြောင်းနေပါတယ်...")

    with httpx.Client(timeout=180.0) as client:
        with audio_mp3.open("rb") as f:
            r = client.post(
                "https://api.groq.com/openai/v1/audio/transcriptions",
                headers={"Authorization": f"Bearer {api_key.strip()}"},
                data={"model": "whisper-large-v3-turbo", "response_format": "verbose_json"},
                files={"file": (audio_mp3.name, f, "audio/mpeg")},
            )
        if r.status_code != 200:
            raise RuntimeError(f"Groq Whisper failed (HTTP {r.status_code}): {r.text[:240]}")
        body = r.json()
        lang = str(body.get("language") or "auto")
        segments = []
        for idx, seg in enumerate(body.get("segments") or [], start=1):
            txt = str(seg.get("text") or "").strip()
            if not txt:
                continue
            segments.append(
                {
                    "id": idx,
                    "start_sec": round(float(seg.get("start", 0.0)), 2),
                    "end_sec": round(float(seg.get("end", 1.0)), 2),
                    "text": txt,
                }
            )
        if not segments and body.get("text"):
            segments.append({"id": 1, "start_sec": 0.0, "end_sec": float(body.get("duration") or 10.0), "text": body["text"]})
        return {"engine": "Groq Whisper-v3-Turbo", "language": lang, "segments": segments}


def build_manual_translation_prompt(
    transcript_segments: List[Dict],
    mode: str,
    dub_style: str,
    target_language: str = "myanmar",
    narration_tone: str = "viral_recap",
    custom_instruction: str = "",
) -> str:
    """Generate clean copy-paste prompt for users who want Manual AI translation in Google AI Studio / ChatGPT."""
    lang_desc = TARGET_LANG_NAMES.get(target_language, TARGET_LANG_NAMES["myanmar"])
    tone_desc = TONE_PROMPTS.get(narration_tone, TONE_PROMPTS["viral_recap"])
    compact = [{"id": s["id"], "start_sec": s["start_sec"], "end_sec": s["end_sec"], "text": s.get("text") or s.get("original_text", "")} for s in transcript_segments]

    if mode == "subtitles_only":
        goal = f"Translate every line into natural spoken {lang_desc} subtitles keeping exact start_sec/end_sec."
    elif dub_style == "dub":
        goal = f"Adapt every line into vivid spoken {lang_desc} movie dubbing matching start_sec/end_sec timing. Tone: {tone_desc}."
    else:
        goal = (
            f"Rewrite the ENTIRE story into an authentic, addictive 3RD-PERSON VIRAL MYANMAR MOVIE RECAP narration in {lang_desc} "
            f"(Tone: {tone_desc}). STRICT RECAP LAWS: ALWAYS narrate in 3rd-person storyteller voice "
            f"('မင်းသားက...', 'မင်းသမီးလေးက...', 'အဲ့ဒီအချိန်မှာပဲ...', 'ဒါပေမဲ့ မထင်မှတ်ထားဘဲ...'). "
            f"NEVER copy 1st-person character dialogue literally! Start with an explosive opening hook, replace foreign names with natural Burmese roles "
            f"(မင်းသား/မင်းသမီး/သူ့ယောက်ျား/ယောက္ခမကြီး), ZERO Chinese/Korean/Japanese characters, smooth 4–8s beats."
        )

    extra = f"\nEXTRA INSTRUCTION: {custom_instruction.strip()}\n" if custom_instruction.strip() else ""
    return (
        f"You are an expert Myanmar Movie Recap & Film Translation specialist.\n"
        f"GOAL: {goal}\n"
        f"RULES: Use clean Unicode ONLY (never Zawgyi, no brackets/emojis inside spoken text). Keep timing speakable.\n"
        f"{extra}\n"
        f"SOURCE TRANSCRIPT JSON:\n{json.dumps(compact, ensure_ascii=False)}\n\n"
        f'Return ONLY valid JSON: {{"title_mm":"...","summary_mm":"...","segments":[{{"id":1,"start_sec":0.0,"end_sec":4.0,"original_text":"...","burmese_text":"...","delivery_style":"..."}}]}}'
    )


def translate_transcript_with_gemini_pool(
    api_keys: List[str],
    transcript_segments: List[Dict],
    duration_sec: float,
    detected_language: str,
    mode: str,
    dub_style: str = "recap",
    narration_tone: str = "viral_recap",
    target_language: str = "myanmar",
    custom_instruction: str = "",
    progress_cb: Optional[Callable[[str], None]] = None,
) -> Dict:
    """Fast text-only translation/retell using Gemini Key Pool (5-10 seconds even for long movies!)."""
    prompt = build_manual_translation_prompt(
        transcript_segments=transcript_segments,
        mode=mode,
        dub_style=dub_style,
        target_language=target_language,
        narration_tone=narration_tone,
        custom_instruction=custom_instruction,
    )
    payload = {
        "contents": [{"role": "user", "parts": [{"text": prompt}]}],
        "generationConfig": {"temperature": 0.45 if mode == "subtitles_only" else 0.72, "responseMimeType": "application/json"},
    }
    models = ["gemini-flash-lite-latest", "gemini-3.5-flash-lite", "gemini-3.1-flash-lite", "gemini-3.5-flash", "gemini-3.8-flash"]
    errors: List[str] = []

    with httpx.Client(timeout=180.0) as client:
        for k_idx, key in enumerate(api_keys):
            if k_idx > 0 and progress_cb:
                progress_cb(f"Key #{k_idx + 1} ဖြင့် ဘာသာပြန်နေပါတယ်...")
            for m_name in models:
                try:
                    r = client.post(
                        f"{GEMINI_BASE}/v1beta/models/{m_name}:generateContent",
                        headers={"Content-Type": "application/json", "x-goog-api-key": key},
                        json=payload,
                    )
                    if r.status_code == 200:
                        cands = r.json().get("candidates") or []
                        parts = cands[0].get("content", {}).get("parts", []) if cands else []
                        raw_txt = "".join(p.get("text", "") for p in parts if isinstance(p, dict))
                        parsed = _extract_json_block(raw_txt)
                        segs = _sanitize_segments(parsed.get("segments", []), duration_sec)
                        if segs:
                            return {
                                "analysis_model": m_name,
                                "title_mm": str(parsed.get("title_mm") or "Movie Recap").strip(),
                                "detected_language": detected_language,
                                "has_speech": True,
                                "summary_mm": str(parsed.get("summary_mm") or "").strip(),
                                "detected_logos": [],
                                "detected_subtitle_band": {"has_burned_subtitles": False, "y_pct": 82.0, "h_pct": 13.0},
                                "segments": segs,
                            }
                    errors.append(f"{m_name}: HTTP {r.status_code}")
                    if r.status_code in (401, 403):
                        break
                except Exception as exc:
                    errors.append(f"{m_name}: {exc}")

    raise RuntimeError("Gemini text translation failed across key pool: " + " | ".join(errors[:4]))

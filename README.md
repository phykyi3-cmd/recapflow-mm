# RecapFlow MM — Mobile AI Movie Recap, Burmese Dubbing & Subtitling Studio

[![Deploy to Render](https://render.com/images/deploy-to-render-button.svg)](https://render.com/deploy?repo=https://github.com/phykyi3-cmd/recapflow-mm)

Mobile-first PWA + FastAPI + FFmpeg studio that lets anyone on **iPhone, Android, or Desktop** turn any video link (YouTube, TikTok, Facebook, Instagram Reels, MP4) or phone gallery video into:

1. **မူရင်းအသံ + မြန်မာစာတန်းထိုး (Original Audio + Burmese Captions)** — Keeps original foreign speech and burns HarfBuzz-shaped Myanmar Unicode captions (`Noto Sans Myanmar`).
2. **မြန်မာအသံ + မြန်မာစာတန်းထိုး (Burmese Recap / Dub + Captions)** — Mutes (or lowers) original voice, generates natural Burmese Movie Recap or Dubbed voiceover using each user's own **Google AI Studio (Gemini) API Key**, and burns synced Myanmar captions.
3. **Smart Cleanup & Branding:**
   - **Auto-Logo Removal** (Gemini Vision detects watermarks/channel bugs + FFmpeg `delogo`)
   - **Blur Existing Subtitles** (frosted blur strip over old hardcoded captions before burning crisp Burmese captions on top)
   - **Custom Channel Logo Overlay** (upload PNG/JPG logo with corner position, size & opacity)

## 1-Click 24/7 Cloud Deploy (Free)
Click the **Deploy to Render** button above (or visit `https://render.com/deploy?repo=https://github.com/phykyi3-cmd/recapflow-mm`). Render automatically reads `render.yaml` and builds the `Dockerfile` with FFmpeg, Myanmar fonts, and yt-dlp.

## Run Locally (Mac + Phone)
```bash
bash start.sh           # Local Wi-Fi (Phone + Mac)
bash start.sh --public  # Instant Public HTTPS URL via Cloudflare Tunnel
```

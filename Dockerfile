FROM python:3.12-slim

RUN apt-get update && apt-get install -y --no-install-recommends \
    ffmpeg \
    libsndfile1 \
    fontconfig \
    ca-certificates \
    nodejs \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

COPY app ./app
COPY static ./static
COPY assets ./assets
RUN mkdir -p /usr/local/share/fonts/myanmar /app/workspace \
    && cp /app/assets/fonts/*.ttf /usr/local/share/fonts/myanmar/ \
    && fc-cache -fv

ENV PORT=8890
EXPOSE 8890
CMD ["sh", "-c", "uvicorn app.main:app --host 0.0.0.0 --port ${PORT:-8890}"]

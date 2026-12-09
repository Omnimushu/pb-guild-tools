# PB Guild Tools Discord bot. Build from the bot/ folder
# (on Railway: Settings -> Root Directory = bot).
FROM python:3.12-slim

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    DATABASE_PATH=/data/pbguildtools.db

WORKDIR /bot
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

COPY app ./app

# The database lives in /data: attach a persistent volume there (Railway: add a
# Volume with mount path /data). No VOLUME line, because Railway refuses it, and no
# separate user, because a non-root user can't write to Railway's volumes.
CMD ["python", "-m", "app"]

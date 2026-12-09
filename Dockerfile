# PB Guild Tools Discord bot, built from the top of the repository (Railway finds
# this file on its own). bot/Dockerfile is the same thing for building inside bot/.
FROM python:3.12-slim

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    DATABASE_PATH=/data/pbguildtools.db

WORKDIR /bot
COPY bot/requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

COPY bot/app ./app

# The database lives in /data: attach a persistent volume there (Railway: add a
# Volume with mount path /data).
CMD ["python", "-m", "app"]

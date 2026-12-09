# PB Guild Tools Discord bot. Build from the bot/ folder.
FROM python:3.12-slim

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    DATABASE_PATH=/data/pbguildtools.db

WORKDIR /bot
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

COPY app ./app

# Run as a normal user, not root.
RUN useradd --create-home pbgt && mkdir -p /data && chown pbgt /data
USER pbgt

# The database lives here: mount a persistent volume at /data.
VOLUME ["/data"]

CMD ["python", "-m", "app"]

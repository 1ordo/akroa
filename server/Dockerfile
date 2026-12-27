# SPDX-License-Identifier: LicenseRef-Akroa
FROM python:3.13-slim

ENV PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1 PIP_NO_CACHE_DIR=1 PIP_DISABLE_PIP_VERSION_CHECK=1

# A fixed id, so the data folder on the host can be given to it.
RUN useradd --uid 10001 --user-group --no-create-home --shell /usr/sbin/nologin akroa \
 && mkdir /data && chown akroa:akroa /data

WORKDIR /srv
# Every package is pinned with its hash. Refresh with:
#   uv export --no-dev --format requirements-txt --no-emit-project -o requirements.txt
COPY requirements.txt .
RUN pip install --require-hashes -r requirements.txt
COPY app ./app

USER akroa
ENV AKROA_DATA_DIR=/data
VOLUME /data
EXPOSE 8000

HEALTHCHECK --interval=30s --timeout=5s --start-period=20s --retries=3 \
  CMD ["python", "-c", "import urllib.request as u; u.urlopen('http://127.0.0.1:8000/healthz', timeout=4)"]

# One process on purpose: the worker lives in it and there must be only one.
CMD ["uvicorn", "app.main:app_from_env", "--factory", "--host", "0.0.0.0", "--port", "8000", "--workers", "1", "--no-server-header"]

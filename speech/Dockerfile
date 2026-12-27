# SPDX-License-Identifier: LicenseRef-Akroa
# The Nemotron speaker splitter is in sherpa-onnx's source but in no release
# yet (the newest is 2.0.4). SHERPA_ONNX_REF names the commit to build from.
# Build with --build-arg SHERPA_ONNX_REF= (empty) to skip the build and use
# the released package with the older splitter.
ARG SHERPA_ONNX_REF=ad851e937bf70b2f8fa6eb6d94aa52c1989d86e4

FROM python:3.12-slim AS sherpa
ARG SHERPA_ONNX_REF
RUN mkdir /wheels
RUN if [ -n "$SHERPA_ONNX_REF" ]; then \
      apt-get update \
      && apt-get install -y --no-install-recommends build-essential cmake git ca-certificates \
      && rm -rf /var/lib/apt/lists/* \
      && pip wheel --no-cache-dir --no-deps -w /wheels \
           "git+https://github.com/k2-fsa/sherpa-onnx@${SHERPA_ONNX_REF}"; \
    fi

FROM python:3.12-slim
RUN apt-get update \
 && apt-get install -y --no-install-recommends ffmpeg \
 && rm -rf /var/lib/apt/lists/*
WORKDIR /srv
COPY requirements.lock .
RUN pip install --no-cache-dir -r requirements.lock
COPY --from=sherpa /wheels /wheels
# The source build replaces the released package when there is one.
RUN if ls /wheels/*.whl >/dev/null 2>&1; then \
      pip install --no-cache-dir --no-deps --force-reinstall /wheels/*.whl; \
    fi
COPY app ./app
RUN useradd --uid 10001 --no-create-home svc
USER 10001
ENV PYTHONUNBUFFERED=1 PYTHONDONTWRITEBYTECODE=1
EXPOSE 9000

HEALTHCHECK --interval=30s --timeout=8s --start-period=30s --retries=3 \
  CMD ["python", "-c", "import urllib.request as u; u.urlopen('http://127.0.0.1:9000/health', timeout=6)"]

# No access log: hint words travel in the query string and may be people's names.
CMD ["uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "9000", "--workers", "1", "--no-access-log", "--no-server-header"]

# ---- Xray build stage -------------------------------------------------------
# The repository ships a prebuilt Xray binary whose Go modules are outdated.
# Rebuild it from the pinned upstream release with the patched modules so the
# runtime image only contains current code.
FROM golang:1.26-alpine AS xray-build

ENV CGO_ENABLED=0 \
    GOFLAGS=-mod=mod

RUN apk upgrade --no-cache && apk add --no-cache git ca-certificates

WORKDIR /src
RUN git clone --depth 1 --branch v1.260327.0 https://github.com/XTLS/Xray-core.git . \
 && go get golang.org/x/crypto@v0.60.0 \
          github.com/klauspost/compress@v1.20.2 \
          google.golang.org/grpc@v1.83.2 \
 && go mod tidy \
 && go build -trimpath -buildvcs=false -ldflags="-s -w" -o /out/xray ./main \
 && /out/xray version

# ---- Runtime image ----------------------------------------------------------
FROM python:3.13-alpine

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PIP_NO_CACHE_DIR=1 \
    DATA_DIR=/app/data

WORKDIR /app

# Refresh OS packages and install the toolchain used to build MTProxy.
RUN echo "os-refresh 2026-12-01" && apk upgrade --no-cache \
    && apk add --no-cache \
       build-base \
       git \
       curl \
       ca-certificates \
       openssl \
       openssl-dev \
       zlib-dev \
       linux-headers

# Detect the target architecture and build MTProxy where supported.
RUN set -eux; \
    arch="$(uname -m)"; \
    case "$arch" in \
      x86_64|amd64) \
        git clone --depth 1 \
          https://github.com/TelegramMessenger/MTProxy.git /tmp/MTProxy; \
        if make -C /tmp/MTProxy; then \
          install -m 0755 \
            /tmp/MTProxy/objs/bin/mtproto-proxy \
            /usr/local/bin/mtproto-proxy; \
        else \
          echo "WARNING: MTProxy compilation failed; the panel runs without it."; \
        fi; \
        rm -rf /tmp/MTProxy \
        ;; \
      aarch64|arm64) \
        echo "ARM64 detected: upstream MTProxy build skipped."; \
        echo "The panel will build, but MTProxy is not available."; \
        ;; \
      *) \
        echo "Unsupported architecture for MTProxy: $arch"; \
        ;; \
    esac

# Python dependencies
COPY requirements.txt ./
RUN pip install --no-cache-dir -r requirements.txt

# Application source
COPY . .

# Use the freshly built Xray binary instead of the checked-in one.
COPY --from=xray-build /out/xray /app/xray/xray
RUN chmod 0755 /app/xray/xray

# Fail early if the main Python modules contain syntax errors.
RUN python -m py_compile main.py vercel_relay.py relays.py

# Runtime user and writable state directory
RUN addgroup -S app && adduser -S -G app app \
    && mkdir -p /app/data \
    && chown -R app:app /app

USER app

EXPOSE 8080
EXPOSE 443

CMD ["uvicorn", "main:app", "--host", "0.0.0.0", "--port", "8080"]

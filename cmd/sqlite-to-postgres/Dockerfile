# Stage 1: Build environment
FROM golang:1.26-bookworm AS builder

WORKDIR /src

# go-sqlite3 requires a C compiler.
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        gcc=4:12.2.0-3 \
        libc6-dev=2.36-9+deb12u14 \
    && rm -rf /var/lib/apt/lists/*

COPY go.mod go.sum ./
RUN go mod download

COPY cmd/sqlite-to-postgres ./cmd/sqlite-to-postgres
COPY internal/dataimport ./internal/dataimport

ENV CGO_ENABLED=1
RUN go build -o /out/sqlite-to-postgres ./cmd/sqlite-to-postgres


# Stage 2: Runtime environment
FROM debian:bookworm-slim

WORKDIR /app

# TLS certificates and an unprivileged user.
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        ca-certificates=20250419~deb12u2 \
    && rm -rf /var/lib/apt/lists/* \
    && groupadd --system --gid 10001 ascendingmonk \
    && useradd --system --uid 10001 \
       --gid ascendingmonk \
       --no-create-home ascendingmonk \
    && mkdir -p /data

COPY --from=builder /out/sqlite-to-postgres /app/sqlite-to-postgres

USER 10001:10001

ENTRYPOINT ["/app/sqlite-to-postgres"]

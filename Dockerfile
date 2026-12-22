# syntax=docker/dockerfile:1
#
# forensiclens-server: the ForensicLens REST API (see README.md, "REST API &
# Docker").
#
#   docker build -t forensiclens-server .
#   docker run --rm -p 127.0.0.1:8080:8080 forensiclens-server
#
# Inside the container the server listens on all interfaces (it has to, for
# a published port to reach it); publish the port on 127.0.0.1, as above and
# in docker-compose.yml, so it's still reachable from this machine only.
# It's not a hardened internet-facing service: no TLS, no rate limiting.

# ---- Build -----------------------------------------------------------------
# The same Swift release CI tests on Linux.
FROM swift:6.3-noble AS build
WORKDIR /build

# Dependencies first, so editing the sources doesn't refetch them.
COPY Package.swift Package.resolved ./
RUN swift package resolve

COPY Sources ./Sources
COPY Tests ./Tests
# Package.swift declares the example plugin's target, so its sources must be
# here for the package to load, though the server doesn't use them.
COPY Examples ./Examples
# The Swift runtime and Foundation are linked in statically, so the runtime
# image needs no Swift toolchain.
RUN swift build -c release --product forensiclens-server --static-swift-stdlib \
    && mkdir /staging \
    && cp "$(swift build -c release --show-bin-path)/forensiclens-server" /staging/

# ---- Run -------------------------------------------------------------------
FROM ubuntu:24.04

# FFmpeg (ffmpeg and ffprobe) for video and audio; libheif, with its HEVC
# decoder plugin, and libwebp for HEIF/HEIC and WebP images. ForensicLens
# runs or loads all of them at run time, as it does outside Docker.
RUN apt-get update \
    && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        ca-certificates tzdata ffmpeg libheif1 libheif-plugin-libde265 libwebp7 \
    && rm -rf /var/lib/apt/lists/*

# Never run as root.
RUN useradd --system --create-home --home-dir /app --shell /usr/sbin/nologin forensiclens
WORKDIR /app
COPY --from=build /staging/forensiclens-server /app/forensiclens-server
COPY forensiclens.yaml /app/forensiclens.yaml
USER forensiclens

ENV FORENSICLENS_HOST=0.0.0.0 \
    FORENSICLENS_PORT=8080
EXPOSE 8080
ENTRYPOINT ["/app/forensiclens-server"]

ARG BASE_IMAGE=cgr.dev/chainguard/wolfi-base:latest

#=============#
# Build Stage #
#=============#
FROM ${BASE_IMAGE} AS build_flood
LABEL stage=build

WORKDIR /build

RUN --mount=type=cache,target=/var/cache,sharing=locked apk upgrade && apk add bash ca-certificates curl jq nodejs-26 pnpm tzdata

SHELL ["/bin/bash", "-c"]

# Fetch, extract (and patch, if that's ever necessary).
RUN --mount=type=bind,source=patches,target=/mnt/patches \
    --mount=type=bind,source=.github/dependency-versions.json,target=/build/dv.json \
    --mount=type=bind,source=scripts/fetch-dep.sh,target=/usr/local/bin/fetch-dep <<ENDRUN
set -uex
umask 0022
fetch-dep flood
ENDRUN

RUN <<ENDRUN
set -uex
umask 0022
cd flood
sed -i -e 's/npm run/pnpm run/g' package.json
export HUSKY=0 CI=true
pnpm install --ignore-pnpmfile --ignore-scripts --no-hoist --frozen-lockfile --no-runtime
pnpm run build
pnpm pack
unset HUSKY CI
mv flood-*.tgz /build/flood.tgz
ENDRUN

#===============#
# Runtime Stage #
#===============#
FROM ${BASE_IMAGE} AS flood
ARG SOURCE_DATE_EPOCH=0
RUN --mount=type=cache,target=/var/cache,sharing=locked \
    --mount=type=bind,from=build_flood,source=/build,target=/mnt/build \
    --mount=type=bind,source=files,target=/mnt/files <<ENDRUN
set -uex
umask 0022
apk add --no-interactive bash coreutils curl libcurl-minimal mediainfo nodejs-26 pnpm tzdata
export PNPM_HOME=/opt PATH="/opt/bin:$PATH"
pnpm install --global --ignore-pnpmfile --ignore-scripts --ignore-workspace --no-hoist --no-lockfile --no-optional --offline --production /mnt/build/flood.tgz
cp -a /mnt/files/. /
find /entry.d -type f -regex '.*\.\(sh\|envsh\)$' -print0 | xargs -r0 chmod +x
chmod +x /entry.sh
find / -xdev -exec touch -hd "@${SOURCE_DATE_EPOCH}" {} + || true
ENDRUN

ENV APP_BIN=flood \
    PATH="/opt/bin:$PATH"
HEALTHCHECK --interval=30s --timeout=5s --start-period=90s --retries=5 \
  CMD [ "curl", "-fsSgk", "-o", "/dev/null", "--max-time", "2", "-K", "/tmp/healthcheck.curl" ]
VOLUME [ "/flood", "/ipc/flood", "/ipc/rtorrent", "/downloads" ]
USER nonroot
ENTRYPOINT [ "/entry.sh" ]
CMD [ "flood", "--rundir=/flood", "--allowedpath=/downloads", "--allowedpath=/ipc/rtorrent", "--port=/ipc/flood/flood.sock", "--baseuri=/flood" ]

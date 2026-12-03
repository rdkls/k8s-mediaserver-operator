# The peers-first *arr images: the stock linuxserver image with one file
# replaced, the Core.dll built from nick's fork branch whose only change is
# the download-decision comparer ranking torrent releases by peers first.
# Swapping one DLL (instead of building the whole app) keeps everything else,
# s6 init and the UI included, exactly the linuxserver release it is based on;
# the base tag must be the same app version the fork branch is built from.
ARG BASE
FROM ${BASE}
ARG APP
ARG DLL
COPY ${DLL} /app/${APP}/bin/${DLL}

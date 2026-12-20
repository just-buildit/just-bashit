# bats, bats-support and bats-assert at exactly the commits
# scripts/fetch-bats.sh pins, each tree with its .pin: that script's fallback
# when GitHub's archive download fails. Nothing else is in it.
#
# Built from the trees fetch-bats.sh has already verified by sha256, never
# from a fresh download, and checked against them before it is published:
#
#   make bats-image    # build, then fetch-bats.sh --check-image
#
# FROM scratch: there is nothing to run. fetch-bats.sh only creates a
# container of it and copies the trees out.
FROM scratch
LABEL org.opencontainers.image.source="https://github.com/just-buildit/just-bashit"
LABEL org.opencontainers.image.description="Pinned bats-core, bats-support and bats-assert for just-bashit's fetch-bats.sh fallback"
LABEL org.opencontainers.image.licenses="MIT"
COPY bats-core /bats-core
COPY bats-support /bats-support
COPY bats-assert /bats-assert

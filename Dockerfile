FROM node:24-trixie-slim@sha256:ab7098609c8cae66ca95e00e2c3b535cf5993d3e0755da2ff62a7c08b1e24183
ENV PLAYWRIGHT_BROWSERS_PATH=/opt/browsers NODE_PATH=/opt/browser/node_modules \
    PATH=/opt/browser/node_modules/.bin:$PATH LANG=C.UTF-8
WORKDIR /opt/browser
COPY package.json package-lock.json ./
ARG SNAPSHOT=20261215T000000Z
RUN set -eux; \
    apt-get -o Acquire::Retries=3 update; \
    apt-get install -y --no-install-recommends ca-certificates; \
    rm -f /etc/apt/sources.list.d/debian.sources; \
    echo "deb [check-valid-until=no] https://snapshot.debian.org/archive/debian/$SNAPSHOT/ trixie main" >/etc/apt/sources.list; \
    echo "deb [check-valid-until=no] https://snapshot.debian.org/archive/debian-security/$SNAPSHOT/ trixie-security main" >>/etc/apt/sources.list; \
    echo 'Acquire::Retries "4";' >/etc/apt/apt.conf.d/80-retries; \
    apt-get update --error-on=any; \
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
      python3 python3-venv git openssh-server openssh-client openssh-sftp-server curl \
      ripgrep jq sqlite3 zip unzip file procps tini qrencode fonts-noto-cjk; \
    rm -f /etc/ssh/ssh_host_*; mkdir -p /run/sshd; \
    npm ci --ignore-scripts --no-fund --no-audit; \
    playwright install --with-deps --only-shell chromium; \
    chmod -R a+rX /opt/browsers; npm cache clean --force; \
    rm -rf /var/lib/apt/lists/* /var/cache/apt/archives/*; \
    dpkg-query -W > /opt/debian-packages.txt
COPY dist/ /opt/cli/node_modules/@openai/
COPY runtime/sshd_config /etc/ssh/sshd_config
COPY --chmod=755 runtime/codex-shell runtime/codex-pair runtime/entrypoint runtime/start-codex runtime/health /usr/local/bin/
RUN set -eux; ln -s /opt/cli/node_modules/@openai/codex/bin/codex.js /usr/local/bin/codex; \
    useradd -u 99 -g 100 -M -l -d /home/codex -s /usr/local/bin/codex-shell -p '*' codex; \
    install -d -m 700 -o 99 -g 100 /home/codex; \
    install -d -o 99 -g 100 /workspace; touch /etc/ssh/codex_authorized_keys
ENV HOME=/home/codex CODEX_HOME=/home/codex/.codex CODEX_WORKDIR=/workspace
USER 99:100
WORKDIR /workspace
EXPOSE 2222
HEALTHCHECK --interval=30s --timeout=10s --start-period=30s --retries=3 CMD ["health"]
ENTRYPOINT ["/usr/bin/tini","-g","--","/usr/local/bin/entrypoint"]
CMD ["serve"]

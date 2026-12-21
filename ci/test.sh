#!/bin/bash
set -euo pipefail
image=$1
version=$2
scratch=$(mktemp -d)
volume=$(docker volume create)
offline=$(docker volume create)
name="smoke-$RANDOM"
cleanup() {
    rc=$?
    if (( rc )); then docker logs --tail 30 "$name" 2>&1 || true; fi
    docker rm -f "$name" >/dev/null 2>&1 || true
    docker volume rm "$volume" "$offline" >/dev/null
    rm -rf "$scratch"
}
trap cleanup EXIT
common=(--read-only --cap-drop=ALL --security-opt=no-new-privileges
    --tmpfs /tmp:rw,nosuid,nodev,mode=1777 --user 99:100)
ssh-keygen -q -t ed25519 -C '' -N '' -f "$scratch/id"
sudo chown root:root "$scratch/id.pub"
chmod 600 "$scratch/id"
work='/workspace/test space'
mkdir "$scratch/dir"
chmod 755 "$scratch" "$scratch/dir"
docker run -d --name "$name" "${common[@]}" -v "$volume:/home/codex" \
    -v "$scratch/id.pub:/etc/ssh/codex_authorized_keys:ro" -v "$scratch/dir:$work:ro" \
    -e CODEX_WORKDIR="$work" -e CODEX_DAEMON_UMASK=000 -p 127.0.0.1::2222 "$image" >/dev/null
dc() { docker exec "$name" "$@"; }
ready() {
    for i in {1..35}; do
        if dc health >/dev/null 2>&1; then return; fi
        sleep 1
    done
    return 1
}
ready
dc bash -ec '
    test "$(id -u)" = 99 && test "$(id -g)" = 100 && test "$(id -un)" = codex
    test "$HOME" = /home/codex && test "$CODEX_HOME" = /home/codex/.codex
    test "$(stat -c %a "$CODEX_HOME/config.toml" "$HOME/.ssh/ssh_host_ed25519_key" | sort -u)" = 600
    for mask in "" 0 777 008 0000; do
        if err=$(CODEX_DAEMON_UMASK="$mask" start-codex 2>&1); then exit 1; fi
        [[ $err == *"invalid CODEX_DAEMON_UMASK"* ]]
    done
    grep -Eq "^CapEff:[[:space:]]+0+$" /proc/1/status
    grep -Eq "^NoNewPrivs:[[:space:]]+1$" /proc/1/status
    if touch /etc/ssh/codex_authorized_keys 2>/dev/null; then exit 1; fi
    test -z "$(find /etc/ssh -name ssh_host_\\*)"
    test -x /usr/bin/tini
    for app in python3 node ssh sftp git curl rg jq sqlite3 zip unzip file ps qrencode playwright; do command -v "$app"; done
    python3 -m venv /tmp/check
    grep -q "^approval_policy = \"on-request\"" "$CODEX_HOME/config.toml"
    grep -q "^sandbox_mode = \"workspace-write\"" "$CODEX_HOME/config.toml"
    grep -q "^network_access = false" "$CODEX_HOME/config.toml"
    grep -q "^check_for_update_on_startup = false" "$CODEX_HOME/config.toml"
    node -v | grep "^v24\."
    /usr/sbin/sshd -T | grep -E "^(allowstreamlocalforwarding|allowtcpforwarding|permitrootlogin|passwordauthentication|allowagentforwarding|x11forwarding) "
'
test "$(dc codex --version)" = "codex-cli $version"
if dc codex login status >/dev/null 2>&1 || dc codex-pair >/dev/null 2>&1; then exit 1; fi
docker logs "$name" 2>&1 | grep -q 'Waiting for interactive login'
echo "PASS restricted runtime, anonymous startup, CLI $version, no unattended pairing"
port=$(docker port "$name" 2222/tcp | cut -d: -f2)
opts=(-F /dev/null -o "Port=$port" -o IdentitiesOnly=yes -i "$scratch/id" -o BatchMode=yes
      -o "UserKnownHostsFile=$scratch/known" -o StrictHostKeyChecking=accept-new -o ConnectTimeout=5)
remote() { ssh "${opts[@]}" codex@127.0.0.1 "$@"; }
test "$(remote pwd)" = "$work"
test "$(remote 'echo "$CODEX_DAEMON_UMASK"')" = 000
test "$(remote 'codex --version')" = "codex-cli $version"
if ssh "${opts[@]}" -o PubkeyAuthentication=no -o PreferredAuthentications=password \
    codex@127.0.0.1 true 2>"$scratch/deny"; then exit 1; fi
grep -F 'Permission denied (publickey)' "$scratch/deny"
if ssh "${opts[@]}" root@127.0.0.1 true 2>/dev/null; then exit 1; fi
head -c 256 /dev/urandom >"$scratch/sample"
printf 'put %s /tmp/upload\nget /tmp/upload %s\n' "$scratch/sample" "$scratch/result" |
    sftp -q -b - "${opts[@]}" codex@127.0.0.1
cmp "$scratch/sample" "$scratch/result"
echo 'PASS key SSH, password and root rejection, spaced workdir, SFTP round trip'
dc node -e '
(async()=> {
  const browser=await require("playwright").chromium.launch({headless:true});
  const page=await browser.newPage();
  await page.setContent("<h1>测试</h1>");
  if(await page.textContent("h1")!=="测试") throw Error("render");
  console.log("PASS Playwright Chromium headless shell",browser.version());
  await browser.close();
})().catch(e=>{console.error(e);process.exit(1)})'
remote 'echo "# preserve" >> "$CODEX_HOME/config.toml"; mkdir -p "$CODEX_HOME/sessions"; head -c 32 /dev/urandom >"$CODEX_HOME/sessions/sample"'
fingerprint() { dc sha256sum /home/codex/{.ssh/ssh_host_ed25519_key,.codex/config.toml,.codex/sessions/sample}; }
before=$(fingerprint)
docker restart -t 3 "$name" >/dev/null
ready
test "$before" = "$(fingerprint)"
port=$(docker port "$name" 2222/tcp | cut -d: -f2)
opts[3]="Port=$port"
remote true
echo 'PASS restart preserved SSH identity, config and sample'
if [[ ${3:-} == offline ]]; then
    docker run --rm "${common[@]}" --network none -v "$offline:/home/codex" \
        -v "$PWD/old/codex-linux-x64/vendor/x86_64-unknown-linux-musl:/opt/old:ro" \
        "$image" bash -euc '
        check_mask() {
            found=0
            for f in /proc/[0-9]*/exe; do
                [[ $f -ef "$CODEX_HOME/packages/app-server-daemon/current/bin/codex" ]] || continue
                grep -Eq "^Umask:[[:space:]]+0${1}$" "${f%exe}status" || return 1
                found=1
            done
            test "$found" = 1
        }
        mkdir -p /tmp/codex-run/cold
        echo "Checking cold start on an empty offline volume"
        start-codex --cold || {
            df -h /home/codex
            codex app-server daemon version || true
            codex app-server daemon start
            exit 1
        }
        check_mask 077
        codex app-server daemon stop >/dev/null 2>&1
        export CODEX_HOME=/home/codex/previous
        mkdir -p "$CODEX_HOME" /tmp/codex-run/cold
        export CODEX_DAEMON_UMASK=000
        echo "Preparing previous release"
        /opt/old/bin/codex app-server daemon start
        /opt/old/bin/codex app-server daemon version | jq -e ".appServerVersion == \"0.177.0\""
        /opt/old/bin/codex app-server daemon stop >/dev/null 2>&1
        start-codex --cold || {
            df -h /home/codex
            codex app-server daemon version || true
            codex app-server daemon start
            exit 1
        }
        codex app-server daemon version | jq -e ".cliVersion == .appServerVersion"
        check_mask 000
        test "$(stat -c %a /tmp/codex-run/active)" = 600
        codex app-server daemon start >/dev/null 2>&1
        codex app-server daemon version | jq -e ".status == \"running\" and .cliVersion == .appServerVersion"
        codex app-server daemon stop >/dev/null 2>&1
        echo "PASS offline upgrade and idempotent restart"'
fi

# Root daemon opt-in. SSH remains a different account, even with extra groups.
docker rm -f "$name" >/dev/null
root_opts=(--network none --read-only --cap-drop ALL --cap-add DAC_OVERRIDE
    --cap-add SETUID --cap-add SETGID --cap-add KILL --security-opt=no-new-privileges
    --user 0:100 --group-add 42424 --tmpfs /tmp:rw,nosuid,nodev,mode=1777
    --tmpfs /root:rw,exec,nosuid,nodev,mode=0700,size=1g
    --tmpfs /home/codex:rw,nosuid,nodev,mode=0700,uid=99,gid=100
    -e HOME=/root -e CODEX_HOME=/root/.codex -e CODEX_DAEMON_UMASK=000)
if docker run --rm "${root_opts[@]}" "$image" true; then exit 1; fi
if docker run --rm "${root_opts[@]}" -e CODEX_ROOT_SERVICE=1 -e HOME=/home/codex "$image" true; then exit 1; fi
docker run -d --name "$name" "${root_opts[@]}" -e CODEX_ROOT_SERVICE=1 \
    -v "$scratch/id.pub:/etc/ssh/codex_authorized_keys:ro" "$image" >/dev/null
ready
docker exec -i "$name" bash -ec 'umask 077; cat >/tmp/lab_key' <"$scratch/id"
dc bash -euc '
    test "$(id -u):$(id -g)" = 0:100
    test "$(stat -c %u:%a /root/.codex/config.toml)" = 0:600
    test "$(stat -c %u:%a /home/codex/.ssh/ssh_host_ed25519_key)" = 99:600
    pid=$(cat /tmp/codex-ssh/sshd.pid)
    grep -Eq "^Uid:[[:space:]]+99[[:space:]]" "/proc/$pid/status"
    grep -Eq "^Groups:[[:space:]]*$" "/proc/$pid/status"
    grep -Eq "^CapEff:[[:space:]]+0+$" "/proc/$pid/status"
    args=(-F /dev/null -o BatchMode=yes -o StrictHostKeyChecking=accept-new -i /tmp/lab_key -p 2222)
    if ssh "${args[@]}" root@127.0.0.1 true 2>/dev/null; then exit 1; fi
    test "$(ssh "${args[@]}" codex@127.0.0.1 "test ! -r /root/.codex/config.toml && id -u")" = 99
    mkdir /tmp/codex-run/cold
    start-codex --cold
    health
    count=0
    for exe in /proc/[0-9]*/exe; do
        [[ $exe -ef "$CODEX_HOME/packages/app-server-daemon/current/bin/codex" ]] || continue
        status=${exe%exe}status
        grep -Eq "^Uid:[[:space:]]+0[[:space:]]" "$status"
        grep -Eq "^Gid:[[:space:]]+100[[:space:]]" "$status"
        grep -Eq "^Umask:[[:space:]]+0000$" "$status"
        count=$((count+1))
    done
    test "$count" -gt 0
    codex app-server daemon stop >/dev/null 2>&1
    echo "PASS root daemon, separate non-root SSH and isolated homes"'

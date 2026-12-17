"""Match the release to the current registry state without pulling image layers."""
import base64
import hashlib
import json
import os
import pathlib
import re
import subprocess
import sys
import urllib.error
import urllib.request

from release import STABLE, require, resolve, download, DEST

REPO = "countott/codex-cli-docker"
SOURCE = "https://github.com/" + REPO
REGISTRY = "https://ghcr.io/"
PREFIX = "org.opencontainers.image."
INPUT = "io.github.countott.build-input"
MANIFEST = "application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.v2+json"


def sha(content):
    return "sha256:" + hashlib.sha256(content).hexdigest()


def registry():
    auth = os.environ["GITHUB_ACTOR"] + ":" + os.environ["GH_TOKEN"]
    req = urllib.request.Request(REGISTRY + "token?service=ghcr.io&scope=repository:" + REPO + ":pull,push",
                                 headers={"Authorization": "Basic " + base64.b64encode(auth.encode()).decode()})
    token = json.load(urllib.request.urlopen(req, timeout=30))["token"]

    def fetch(path):
        req = urllib.request.Request(REGISTRY + "v2/" + REPO + "/" + path,
                                     headers={"Authorization": "Bearer " + token, "Accept": MANIFEST})
        # Do not forward the registry credential on signed blob redirects.
        class Redirect(urllib.request.HTTPRedirectHandler):
            def redirect_request(self, *args):
                redirected = super().redirect_request(*args)
                if redirected:
                    require(redirected.full_url.startswith("https://"), "redirect protocol")
                    redirected.remove_header("Authorization")
                return redirected
        return urllib.request.build_opener(Redirect).open(req, timeout=40).read()

    try:
        manifest = fetch("manifests/latest")
    except urllib.error.HTTPError as err:
        if err.code != 404:
            raise
        try:
            tags = json.loads(fetch("tags/list"))["tags"]
        except urllib.error.HTTPError as missing:
            if missing.code != 404:
                raise
            tags = []
        require(not tags, "tags exist without latest, inspect manually")
        return None
    digest = json.loads(manifest)["config"]["digest"]
    config = fetch("blobs/" + digest)
    require(sha(config) == digest, "remote config hash")
    labels = json.loads(config)["config"]["Labels"]
    require(labels[PREFIX + "source"] == SOURCE, "existing source")
    return sha(manifest), labels


def output(**kwargs):
    with open(os.environ["GITHUB_OUTPUT"], "a") as f:
        for k, v in kwargs.items():
            print(f"{k}={v}", file=f)


def plan():
    version, packages = resolve()
    require(tuple(map(int, version.split("."))) >= (0, 178, 0), "stable version floor")
    files = subprocess.check_output(["git", "ls-files", "-s", "--", ".", ":!README.md"])
    key = sha(files + json.dumps(packages, sort_keys=True).encode())
    print("Stable CLI", version, "build input", key, flush=True)
    pr = os.environ["GITHUB_EVENT_NAME"] == "pull_request"
    previous = None if pr else registry()
    if previous:
        digest, labels = previous
        old = labels[PREFIX + "version"]
        require(re.fullmatch(STABLE, old) and tuple(map(int, old.split("."))) <=
                tuple(map(int, version.split("."))), "automatic downgrade refused")
        if old == version and labels[INPUT] == key:
            output(build="no", digest=digest, version=version, tag=labels["io.github.countott.tag"])
            print("Verified existing inputs. Skipping image build:", digest)
            return
    output(build="yes", version=version, key=key,
           tag=f"{version}-r{os.environ['GITHUB_RUN_NUMBER']}.{os.environ['GITHUB_RUN_ATTEMPT']}",
           previous=previous[0] if previous else "none")
    download(version, packages, DEST)
    download(*resolve("0.177.0"), pathlib.Path("old"))


if __name__ == "__main__":
    if sys.argv[1:] == ["guard"]:
        current = registry()
        require((current[0] if current else "none") == os.environ["PREVIOUS"], "latest moved")
    else:
        plan()

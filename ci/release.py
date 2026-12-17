"""Resolve only matching stable GitHub and npm releases. Never execute unverified downloads."""
import base64
import hashlib
import json
import os
import pathlib
import re
import subprocess
import sys
import tarfile

API = "https://api.github.com/repos/openai/codex/releases/"
REG = "https://registry.npmjs.org/"
TARGET = "x86_64-unknown-linux-musl"
STABLE = r"(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)"
DEST = pathlib.Path("dist")


def require(ok, what):
    if not ok:
        raise SystemExit("verification failed: " + what)


def get(url):
    if url.startswith(API) and os.getenv("GH_TOKEN"):
        return subprocess.check_output(["gh", "api", url])
    return subprocess.check_output(["curl", "-fsSL", "--proto", "=https", "--retry",
                                    "4", "--max-time", "300", url])


def resolve(requested=None):
    if requested:
        require(re.fullmatch(STABLE, requested), "release version")
    release = json.loads(get(API + ("tags/rust-v" + requested if requested else "latest")))
    v = release["tag_name"].removeprefix("rust-v")
    require(re.fullmatch(STABLE, v) and release["tag_name"] == "rust-v" + v
            and not release["draft"] and not release["prerelease"]
            and (not requested or requested == v), "stable GitHub release")
    files = {}
    for suffix in ("", "-linux-x64"):
        ver = v + suffix
        data = json.loads(get(REG + "@openai%2fcodex/" + (ver if requested or suffix else "latest")))
        require(data["name"] == "@openai/codex" and data["version"] == ver
                and data["repository"]["url"] == "git+https://github.com/openai/codex.git", ver)
        if suffix:
            require(data["os"] == ["linux"] and data["cpu"] == ["x64"], "architecture")
        else:
            require(data["optionalDependencies"]["@openai/codex-linux-x64"] ==
                    "npm:@openai/codex@" + v + "-linux-x64", "npm alias")
        filename = f"codex-npm{suffix}-{v}.tgz"
        asset, = [a for a in release["assets"] if a["name"] == filename]
        url = REG + "@openai/codex/-/codex-" + ver + ".tgz"
        require(asset["browser_download_url"] ==
                f"https://github.com/openai/codex/releases/download/rust-v{v}/{filename}"
                and re.fullmatch("sha256:[0-9a-f]{64}", asset["digest"])
                and data["dist"]["tarball"] == url, filename)
        files[suffix] = [url, asset["digest"], data["dist"]["integrity"]]
    return v, files


def download(v, files, root):
    for suffix, (url, sha, sri) in files.items():
        blob = get(url)
        require("sha256:" + hashlib.sha256(blob).hexdigest() == sha and
                "sha512-" + base64.b64encode(hashlib.sha512(blob).digest()).decode() == sri, url)
        print(url, sha, "npm SRI OK")
        target = root / ("codex" + suffix)
        target.mkdir(parents=True)
        archive = root / "download.tgz"
        archive.write_bytes(blob)
        with tarfile.open(archive) as tar:
            names = set()
            for f in tar:
                p = pathlib.PurePosixPath(f.name)
                require(f.isfile() and p.parts[0] == "package" and ".." not in p.parts
                        and p not in names and not f.mode & 0o7000, f.name)
                names.add(p)
                out = target.joinpath(*p.parts[1:])
                out.parent.mkdir(parents=True, exist_ok=True)
                out.write_bytes(tar.extractfile(f).read())
                out.chmod(0o755 if f.mode & 0o111 else 0o644)
        archive.unlink()
        meta = json.loads((target / "package.json").read_bytes())
        require(meta["name"] == "@openai/codex" and meta["version"] == v + suffix, "manifest")
    vendor = root / "codex-linux-x64/vendor" / TARGET
    expected = dict(layoutVersion=1, version=v, target=TARGET, variant="codex",
                    entrypoint="bin/codex", resourcesDir="codex-resources", pathDir="codex-path")
    require(json.loads((vendor / "codex-package.json").read_bytes()) == expected, "layout")
    require(os.access(root / "codex/bin/codex.js", os.X_OK), "npm launcher")
    for name in ("bin/codex", "bin/codex-code-mode-host", "codex-resources/bwrap",
                 "codex-path/rg", "codex-resources/voice/bin/codex-voice-host"):
        require(os.access(vendor / name, os.X_OK), name)
    for doc in ("LICENSE", "NOTICE"):
        (root / "codex" / doc).write_bytes(get(f"https://raw.githubusercontent.com/openai/codex/rust-v{v}/{doc}"))


if __name__ == "__main__":
    version, packages = resolve(*sys.argv[1:])
    download(version, packages, DEST)
    print("Verified", version)

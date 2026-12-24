"""Build from a clean checkout. Only the tag workflow calls the draft uploader."""
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
from xml.etree import ElementTree as ET
from zipfile import ZipFile, ZipInfo, ZIP_DEFLATED

PACKAGE = "FS25_DM_MobilePhone.zip"
GUIDE = "Derwen-Mobile-Phone-Player-Guide.pdf"
OUT = Path("release-assets")


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


def digest(path):
    return "sha256:" + hashlib.sha256(path.read_bytes()).hexdigest()


def metadata():
    root = ET.parse("modDesc.xml").getroot()
    version = root.findtext("version", "").strip()
    require(root.tag == "modDesc" and re.fullmatch(r"\d+\.\d+\.\d+\.\d+", version), "Invalid descriptor/version")
    tag = "v" + version
    if os.environ.get("GITHUB_REF_TYPE") == "tag":
        require(os.environ["GITHUB_REF_NAME"] == tag, f"Expected tag {tag}")
    title = root.findtext("title/en", "").strip()
    require(title, "Missing English mod title")
    return root, tag, title


def runtime_files(tracked):
    # RFA imports four runtime modules from tools/. Follow its Lua dependency graph.
    if PACKAGE == "FS25_DM_RealisticFarmFinance.zip":
        with tempfile.TemporaryDirectory() as tmp:
            subprocess.run(["pwsh", "-NoProfile", "-File", ".github/scripts/Build-RfaPackage.ps1",
                            "-Source", str(Path.cwd()), "-OutputDirectory", tmp], check=True)
            with ZipFile(Path(tmp) / PACKAGE) as archive:
                return set(archive.namelist())
    extensions = {".xml", ".lua", ".dds", ".i3d", ".shapes", ".png", ".ogg", ".wav"}
    return {name for name in tracked if name.split("/")[0] not in ("tests", "docs", "tools")
            and not name.startswith(".") and Path(name).suffix.lower() in extensions}


def validate(files, root):
    require("modDesc.xml" in files, "No root modDesc.xml")
    require(len({n.casefold() for n in files}) == len(files), "Case collision")
    refs = [root.findtext("iconFilename")]
    for node in root.iter():
        for key in ("filename", "xmlFilename"):
            ref = node.get(key)
            if ref and not ref.startswith("$"):
                refs.append(ref)
        if node.tag == "sourceFile":
            require(node.get("filename"), "Empty sourceFile")
        if node.tag == "l10n" and node.get("filenamePrefix"):
            refs.append(node.get("filenamePrefix") + "_en.xml")
    for ref in refs:
        require(ref in files, f"Missing descriptor resource (case sensitive): {ref}")
    for name in files:
        if name.endswith((".xml", ".i3d")):
            ET.parse(name)
        require(Path(name).stat().st_size, f"Empty file: {name}")
    license_text = Path("LICENSE.txt").read_text(encoding="utf-8-sig").strip()
    require(license_text and license_text in Path("modDesc.xml").read_text(encoding="utf-8-sig"),
            "Embedded licence differs from LICENSE.txt")


def build():
    root, tag, title = metadata()
    tracked = set(subprocess.check_output(["git", "ls-files", "-z"]).decode().split("\0")[:-1])
    for name in tracked:
        require(not Path(name).is_symlink(), f"Linked file: {name}")
    files = runtime_files(tracked)
    require(files <= tracked, "Untracked runtime files")
    validate(files, root)
    guides = sorted(n for n in tracked if n.startswith("docs/") and n.lower().endswith("player-guide.pdf"))
    if GUIDE:
        require("docs/" + GUIDE in guides, f"Missing player guide: {GUIDE}")
    for guide in guides:
        data = Path(guide).read_bytes()
        require(data.startswith(b"%PDF-") and b"%%EOF" in data[-1024:], f"Invalid PDF: {guide}")
    OUT.mkdir()
    # Stable metadata allows a failed upload to be retried without replacing assets.
    with ZipFile(OUT / PACKAGE, "w") as archive:
        for name in sorted(files):
            archive.writestr(ZipInfo(name), Path(name).read_bytes(), compress_type=ZIP_DEFLATED)
    with ZipFile(OUT / PACKAGE) as archive:
        require(archive.namelist() == sorted(files) and archive.testzip() is None, "Bad ZIP")
        for name in files:
            require(archive.read(name) == Path(name).read_bytes(), f"ZIP mismatch: {name}")
    for guide in guides:
        target = OUT / Path(guide).name
        require(not target.exists(), "Duplicate guide filename")
        shutil.copyfile(guide, target)
    print(title, tag, len(files), "runtime files")
    for path in sorted(OUT.iterdir()):
        print(path.name, digest(path))


def api(endpoint, payload=None, asset=None, pages=False):
    args = ["gh", "api", endpoint]
    body = None
    if pages:
        args.extend(["--paginate", "--slurp"])
    if payload is not None:
        args.extend(["--method", "POST", "--input", "-"])
        body = json.dumps(payload).encode()
    if asset:
        args.extend(["--method", "POST", "--input", str(asset), "-H", "Content-Type: application/octet-stream"])
    return json.loads(subprocess.check_output(args, input=body))


def draft():
    env = os.environ
    require(env["GITHUB_EVENT_NAME"] == "push" and env["GITHUB_REF_TYPE"] == "tag", "Tag push required")
    _, tag, title = metadata()
    base = "repos/" + env["GITHUB_REPOSITORY"]
    commit = subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip()
    def check_tag():
        require(api(f"{base}/commits/refs/tags/{tag}")["sha"] == commit, "Tag moved")

    check_tag()
    assets = {p.name: p for p in OUT.iterdir()}
    require(PACKAGE in assets and (not GUIDE or GUIDE in assets), "Incomplete build")
    for name in assets:
        require(name == PACKAGE or re.fullmatch(r"[\w.-]+-Player-Guide\.pdf", name), "Unexpected asset")
    matches = [r for page in api(base + "/releases?per_page=100", pages=True)
               for r in page if r["tag_name"] == tag]
    require(len(matches) <= 1, "Multiple matching releases")
    if matches:
        release = matches[0]
    else:
        notes = ("**Mod for Farming Simulator** · FS25 · PC · Derwen Modding\n\n"
                 f"Download `{PACKAGE}` from Assets. Keep the ZIP intact in your mods folder. "
                 "Keep any player guide outside the mods folder. Back up your save before updating.\n\n"
                 "See the Derwen Modding Licence at the end of modDesc.xml.\n\n"
                 "<!-- Review changes, upgrade guidance and GIANTS Test Runner results before publication. -->")
        release = api(base + "/releases", payload={"tag_name": tag, "target_commitish": commit,
                      "name": f"{title} {tag}", "draft": True, "body": notes})
    # GitHub may return a branch as target_commitish when a tag already exists.
    def check_draft(record):
        require(record["draft"] and record["tag_name"] == tag,
                "Existing release is published or has a different tag. No replacement allowed.")
        check_tag()

    check_draft(release)
    endpoint = f"{base}/releases/{release['id']}"
    existing = {a["name"]: a for a in release["assets"]}
    for name, item in existing.items():
        require(name in assets and item.get("digest") == digest(assets[name]), f"Conflicting asset: {name}")
    for name, path in assets.items():
        if name not in existing:
            check_draft(api(endpoint))
            api(f"https://uploads.github.com/{endpoint}/assets?name={name}", asset=path)
    final = api(endpoint)
    check_draft(final)
    require({a["name"]: a.get("digest") for a in final["assets"]} ==
            {name: digest(p) for name, p in assets.items()}, "Draft asset verification failed")
    print("Verified draft", final["html_url"])


if __name__ == "__main__":
    {"build": build, "draft": draft}[sys.argv[1]]()

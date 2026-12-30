"""Select comparison data for pr and release. Never put a PR's files in the checkout."""
import hashlib
import json
import os
from pathlib import Path
import re
import stat
import struct
import subprocess
import sys
import tempfile
import zipfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "proof"))
import proof

LIST = "tools/android/apksim_storybook/expected-changes.txt"
CACHE = Path(".ci/apksim-main")
MAX_ZIP = 128 << 20


def require(ok, message):
    if not ok:
        raise ValueError(message)


def git(*args):
    return subprocess.check_output(["git", *args]).decode().strip()


def api(path, out=None):
    cmd = ["gh", "api", "repos/" + os.environ["GITHUB_REPOSITORY"] + "/" + path]
    if out is None:
        return json.loads(subprocess.check_output(cmd))
    subprocess.run(cmd, stdout=out, check=True)


def expected(base, head, dest):
    # Compare the committed blobs. Neither a previous PR's list nor edits
    # left in the checkout by a build count as this PR's expectations.
    def blob(rev):
        entry = git("ls-tree", rev, "--", LIST)
        if not entry:
            return None
        mode, kind, oid, _ = entry.split()
        require(mode == "100644" and kind == "blob", LIST + " must be a regular text file")
        return oid

    old, new = blob(base), blob(head)
    dest.write_bytes(subprocess.check_output(["git", "cat-file", "blob", new]) if new and old != new else b"")


def story_ids(base):
    # The base can have a different set than the checkout. Give the proof's
    # sidebar reader only the base's Swift sources, never the PR's manifest.
    with tempfile.TemporaryDirectory() as tmp:
        path = "examples/isomer/storybook"
        files = git("ls-tree", "-r", "--name-only", base, "--", path + "/stories").splitlines()
        for name in [path + "/Story.swift"] + [f for f in files if f.endswith(".swift")]:
            dst = Path(tmp, name)
            dst.parent.mkdir(parents=True, exist_ok=True)
            dst.write_bytes(subprocess.check_output(["git", "show", base + ":" + name]))
        old = proof.EXAMPLES
        try:
            proof.EXAMPLES = str(Path(tmp, "examples"))
            ids = {key for key, _ in proof.stories()}
        finally:
            proof.EXAMPLES = old
        require(ids and all(re.fullmatch(r"[a-z]+\.[a-z]+", key) for key in ids), "bad Storybook index")
        return ids


def artifact(base, tree):
    # The artifact name is a lookup hint. Check that main merged this PR,
    # that its head had the very same tree, and that pr actually ran and passed.
    repo = int(os.environ["GITHUB_REPOSITORY_ID"])
    name = "apksim-tree-" + tree
    candidates = api("actions/artifacts?name=" + name + "&per_page=100")["artifacts"]
    heads = {p["head"]["sha"] for p in api("commits/" + base + "/pulls")
             if p["merged_at"] and p["merge_commit_sha"] == base
             and p["base"]["ref"] == "main" and p["base"]["repo"]["id"] == repo
             and (p["head"]["repo"] or {}).get("id") == repo}
    for item in candidates:
        source = item.get("workflow_run") or {}
        if (item["name"] != name or item["expired"] or source.get("repository_id") != repo
                or source.get("head_repository_id") != repo or source.get("head_sha") not in heads):
            continue
        run_path = "actions/runs/" + str(source["id"])
        run = api(run_path)
        if (run["event"] != "pull_request" or run["path"] != ".github/workflows/build.yml"
                or run["conclusion"] != "success" or run["head_sha"] != source["head_sha"]
                or run["repository"]["id"] != repo or (run["head_repository"] or {}).get("id") != repo):
            continue
        jobs = api(run_path + "/jobs?filter=latest&per_page=100")["jobs"]
        if not any(j["name"] == "pr" and j["conclusion"] == "success"
                   and j["started_at"] <= item["created_at"] <= j["completed_at"] for j in jobs):
            continue
        if api("git/commits/" + run["head_sha"])["tree"]["sha"] == tree:
            return item
    raise ValueError("no successful merged PR has pictures of tree " + tree)


def unpack(archive, tree, ids, dest):
    # No extractall, paths, links, arbitrary names, or executable files.
    names = {"android-" + key + ".png" for key in ids} | {"commit.txt", "unsettled.txt"}
    with zipfile.ZipFile(archive) as z:
        require(len(z.infolist()) == len(names) and set(z.namelist()) == names, "incomplete or extra files")
        for entry in z.infolist():
            name = entry.filename
            mode = stat.S_IFMT(entry.external_attr >> 16)
            require(entry.orig_filename == name and mode in (0, stat.S_IFREG), "not a plain file: " + name)
            picture = name.endswith(".png")
            require(entry.file_size <= (8 << 20 if picture else 65536), "oversize " + name)
            data = z.read(entry)
            if picture:
                # apksim's Storybook surface, also checked for blank shots by the Swift tool.
                require(len(data) >= 20000 and data[:16] == b"\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR"
                        and struct.unpack(">II", data[16:24]) == (822, 1782), "bad picture " + name)
            elif name == "commit.txt":
                require(data == (tree + "\n").encode(), "wrong tree marker")
            else:
                require(set(data.decode().splitlines()) <= ids, "unknown unsettled stories")
            with (dest / name).open("xb") as f:
                f.write(data)


def resolve(base, tree, temp):
    if os.environ["CACHE_HIT"] == "true":
        require((CACHE / "commit.txt").read_text().strip() == base, "wrong main commit")
        return CACHE.resolve(), base
    item = artifact(base, tree)
    require(0 < item["size_in_bytes"] <= MAX_ZIP, "bad artifact size")
    dest = Path(tempfile.mkdtemp(dir=temp))
    with tempfile.TemporaryFile(dir=temp) as archive:
        api("actions/artifacts/" + str(item["id"]) + "/zip", archive)
        require(archive.tell() == item["size_in_bytes"], "wrong download size")
        archive.seek(0)
        checksum = hashlib.sha256()
        for chunk in iter(lambda: archive.read(1 << 20), b""):
            checksum.update(chunk)
        require("sha256:" + checksum.hexdigest() == item["digest"],
                "artifact digest mismatch")
        unpack(archive, tree, story_ids(base), dest)
    print("Comparison only, PR run", item["workflow_run"]["id"], "tree", tree)
    return dest, tree


def main():
    base = os.environ["BASE"]
    head = os.environ["GITHUB_SHA"]
    temp = Path(os.environ["RUNNER_TEMP"])
    if os.environ["GITHUB_EVENT_NAME"] == "pull_request":
        require(git("rev-parse", head + "^1") == base, "PR base changed")
        expected(base, head, temp / "expected-changes.txt")
    else:
        require(base == head, "release must compare its own commit")
    tree = git("rev-parse", base + "^{tree}")
    folder, marker = resolve(base, tree, temp)
    with open(os.environ["GITHUB_OUTPUT"], "a") as out:
        print("folder=" + str(folder), file=out)
        print("marker=" + marker, file=out)
        print("tree=" + git("rev-parse", head + "^{tree}"), file=out)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, KeyError, subprocess.CalledProcessError, zipfile.BadZipFile) as error:
        print("::error::NOT COMPARED. No verified pictures for " + os.environ["BASE"] +
              ". Check the log, rebuild main's pictures for the base commit, then retry.")
        sys.exit(str(error))

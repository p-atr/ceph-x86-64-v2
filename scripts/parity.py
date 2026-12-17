#!/usr/bin/env python3
"""Check that our image is a drop-in replacement for the official one.

    scripts/parity.py ceph|cephcsi OUR_IMAGE [OFFICIAL_IMAGE]

Compares: every command the official image's packages add on top of its base image
(same path, or same name elsewhere on PATH) and the plugins of the source-built components, Ceph version and commit, cephcsi commit,
ceph uid/gid, mgr modules, and the versions of the components we build from source.
Differences must be explained in upstream/parity-allow.txt. Needs an x86-64-v3 host.
The same file runs inside the images ("--inside") to collect the facts.
"""
import json, os, pwd, re, shutil, subprocess, sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
EXEC_DIRS = ("/usr/bin/", "/usr/sbin/", "/usr/libexec/")
SOURCE_BUILT = ("nfs-ganesha", "tcmu-runner")  # we build these: also compare their plugins


def sh(cmd):
    return subprocess.run(cmd, shell=True, capture_output=True, text=True).stdout


# inside an image
def facts(kind, base_pkgs):
    f = {"ceph_version": sh("ceph --version 2>/dev/null").strip()}
    try:
        u = pwd.getpwnam("ceph"); f["ceph_user"] = f"{u.pw_uid}:{u.pw_gid}"
    except KeyError:
        f["ceph_user"] = None
    if os.path.isdir("/var/lib/ceph"):
        st = os.stat("/var/lib/ceph"); f["var_lib_ceph"] = f"{st.st_uid}:{st.st_gid}"
    if kind == "ceph":
        mgr = "/usr/share/ceph/mgr"
        f["mgr_modules"] = sorted(d for d in os.listdir(mgr) if os.path.isdir(f"{mgr}/{d}") and d[0] != "_")
    else:
        f["cephcsi"] = sh("/usr/local/bin/cephcsi --version 2>&1")
    if shutil.which("rpm") and base_pkgs is not None:  # official image: commands + components
        cmds = {}
        for pkg in sorted(set(sh("rpm -qa --qf '%{NAME}\\n'").split()) - set(base_pkgs)):
            for p in sh(f"rpm -ql {pkg}").splitlines():
                p = "/usr" + p if p.startswith(("/bin/", "/sbin/")) else p
                cmd = p.startswith(EXEC_DIRS) and os.access(p, os.X_OK)
                plugin = pkg.startswith(SOURCE_BUILT) and p.endswith(".so")  # FSALs, tcmu handlers
                if (cmd or plugin) and os.path.isfile(p):
                    cmds[p] = pkg
        f["commands"] = cmds
        rel = lambda n: sh(f"rpm -q --qf '%{{VERSION}} %{{RELEASE}}' {n} 2>/dev/null").split()
        g = rel("nfs-ganesha")
        f["GANESHA_VERSION"] = f"V{g[0]}" if g else ""
        for n, var in (("tcmu-runner", "TCMU_RUNNER_COMMIT"), ("ceph-iscsi", "CEPH_ISCSI_COMMIT")):
            m = re.search(r"\.g([0-9a-f]{7,40})", " ".join(rel(n)))
            f[var] = m.group(1) if m else ""
    return f


def present(paths):
    """For each official command path: where our image has it ('' if nowhere)."""
    out = {}
    for p in paths:
        name = os.path.basename(p)
        if os.path.exists(p):
            out[p] = p
        elif p.startswith(("/usr/bin/", "/usr/sbin/")):
            out[p] = shutil.which(name, path="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin") or ""
        else:  # libexec helpers and plugins live under /usr/lib/<pkg> or an arch triplet on Debian
            out[p] = next((os.path.join(d, name) for r in ("/usr/libexec", "/usr/lib")
                           for d, _, fs in os.walk(r) if name in fs), "")
    return out


# on the host
def in_image(engine, image, *args, stdin=None):
    cmd = [engine, "run", "--rm", "-i", "--network", "none", "--entrypoint", "",
           "-v", f"{ROOT}/scripts:/t:ro", image, "python3", "/t/parity.py", "--inside", *args]
    return json.loads(subprocess.run(cmd, input=stdin, capture_output=True, text=True, check=True).stdout)


def main(kind, ours, official=None):
    env = dict(l.strip().split("=", 1) for l in open(f"{ROOT}/versions.env") if re.match(r"[A-Z_]+=", l))
    engine = os.environ.get("ENGINE") or ("podman" if shutil.which("podman") else "docker")
    official = official or (f"quay.io/ceph/ceph:v{env['CEPH_VERSION']}" if kind == "ceph"
                            else f"quay.io/cephcsi/cephcsi:{env['CEPHCSI_VERSION']}")
    subprocess.run([engine, "pull", "-q", official], check=True, capture_output=True)
    if kind == "ceph":
        base = sh(f"{engine} inspect --format '{{{{index .Config.Labels \"FROM_IMAGE\"}}}}' {official}").strip()
    else:
        base = re.search(r'ARG FINAL_BASE_IMAGE="(.*)"', open(f"{ROOT}/upstream/cephcsi-Dockerfile").read())[1]
    base_pkgs = subprocess.run([engine, "run", "--rm", "--entrypoint", "", base, "rpm", "-qa", "--qf", "%{NAME}\\n"],
                               capture_output=True, text=True, check=True).stdout.split()
    off = in_image(engine, official, "facts", kind, stdin=json.dumps(base_pkgs))
    mine = in_image(engine, ours, "facts", kind, stdin="null")
    found = in_image(engine, ours, "present", stdin=json.dumps(sorted(off["commands"])))

    allow = {}
    for line in open(f"{ROOT}/upstream/parity-allow.txt"):
        body, _, reason = line.partition("#")
        f = body.split()
        if len(f) >= 3 and f[0] in (kind, "all"):
            allow[(f[1], f[2])] = reason.strip()

    problems, explained = [], []
    def check(cat, name, detail=""):
        (explained if (cat, name) in allow else problems).append(f"{cat} {name} {detail}".rstrip())

    print(f"official: {official} (base {base})\nours:     {ours}")
    print(f"official commands: {len(off['commands'])}, at another path in ours: "
          f"{sum(1 for p, w in found.items() if w and w != p)}")
    for path, pkg in sorted(off["commands"].items()):
        if not found[path]:
            check("missing-package" if ("missing-package", pkg) in allow else "missing-command",
                  pkg if ("missing-package", pkg) in allow else path, f"[{pkg}: {path}]")

    vo, vf = (re.search(r"ceph version (\S+) \(([0-9a-f]{40})\)", x["ceph_version"]) for x in (mine, off))
    if kind == "ceph" and (not vo or not vf or vo.groups() != vf.groups()):
        problems.append(f"ceph version: ours {mine['ceph_version']!r}, official {off['ceph_version']!r}")
    if kind == "cephcsi":
        co, cf = (re.search(r"Git Commit: (\S+)", x["cephcsi"]) for x in (mine, off))
        if not co or not cf or co[1] != cf[1]:
            problems.append("cephcsi git commit differs")
    for k in ("ceph_user", "var_lib_ceph"):
        if mine.get(k) != off.get(k):
            problems.append(f"{k}: ours {mine.get(k)}, official {off.get(k)}")
    if kind == "ceph":
        for m in sorted(set(off["mgr_modules"]) - set(mine["mgr_modules"])):
            check("missing-mgr-module", m)
        for var in ("GANESHA_VERSION", "TCMU_RUNNER_COMMIT", "CEPH_ISCSI_COMMIT"):
            if not off[var] or not env[var].startswith(off[var]):
                problems.append(f"{var}: versions.env {env[var]}, official {off[var] or '?'}")

    print(f"\nexplained differences: {len(explained)}")
    print(f"unexplained differences: {len(problems)}")
    for p in problems:
        print("  ", p)
    print("== PARITY OK" if not problems else "== PARITY FAILED")
    return 1 if problems else 0


if __name__ == "__main__":
    if sys.argv[1:2] == ["--inside"]:
        data = json.load(sys.stdin)
        print(json.dumps(facts(sys.argv[3], data) if sys.argv[2] == "facts" else present(data)))
    elif len(sys.argv) in (3, 4) and sys.argv[1] in ("ceph", "cephcsi"):
        sys.exit(main(*sys.argv[1:]))
    else:
        sys.exit(__doc__)

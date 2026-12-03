#!/usr/bin/env python3
"""
Modular patch dispatcher for TUIC v2.1.0-turbo (quiche + wind + tuic).

1. Verifies sibling work directories (`quiche`, `wind`, `tuic`) and locked HEAD commits.
2. Scans `patches/{quiche,wind,tuic}/*.patch` in lexical order, runs `git apply --check`
   before each `git apply` sequentially per repository, and rolls back touched repositories
   on failure.
3. Idempotently injects sibling local-path `[patch]` overrides into `tuic/Cargo.toml`
   (and `wind/Cargo.toml` for standalone `wind` unit tests).
4. Prints `git diff --stat` for all three repositories for CI/local auditability.
"""

from __future__ import annotations

import argparse
import pathlib
import re
import subprocess
import sys

EXPECTED_REVS: dict[str, str] = {
    "quiche": "4a75e1e0781812cec88aa4d0dd300d2b13546448",
    "wind": "5ca876ae0e96ba2efc3cc2fe7b0d7d7daafb0966",
    "tuic": "d1f0ca833dd77f2036063d6761870773a79f3b4c",
}

REPO_ORDER: tuple[str, ...] = ("quiche", "wind", "tuic")

QUICHE_PATCH_BLOCK = """[patch.crates-io]
quiche = { path = "../quiche/quiche" }
datagram-socket = { path = "../quiche/datagram-socket" }
tokio-quiche = { path = "../quiche/tokio-quiche" }"""

WIND_PATCH_BLOCK = """[patch."https://github.com/rust-proxy/wind"]
wind-core = { path = "../wind/crates/wind-core" }
wind-base = { path = "../wind/crates/wind-base" }
wind-dns = { path = "../wind/crates/wind-dns" }
wind-socks = { path = "../wind/crates/wind-socks" }
wind-tuic = { path = "../wind/crates/wind-tuic" }
wind-quic = { path = "../wind/crates/wind-quic" }
wind-acme = { path = "../wind/crates/wind-acme" }
wind-acl = { path = "../wind/crates/wind-acl" }
wind-geodata = { path = "../wind/crates/wind-geodata" }"""

PATCH_CRATES_IO_RE = re.compile(
    r"\[patch\.crates-io\]\n"
    r"(?:#[^\n]*\n)*"
    r'quiche\s*=\s*\{\s*git\s*=\s*"https://github\.com/rust-proxy/quiche",\s*rev\s*=\s*"4a75e1e0781812cec88aa4d0dd300d2b13546448"\s*\}\n'
    r'datagram-socket\s*=\s*\{\s*git\s*=\s*"https://github\.com/rust-proxy/quiche",\s*rev\s*=\s*"4a75e1e0781812cec88aa4d0dd300d2b13546448"\s*\}\n'
    r'tokio-quiche\s*=\s*\{\s*git\s*=\s*"https://github\.com/rust-proxy/quiche",\s*rev\s*=\s*"4a75e1e0781812cec88aa4d0dd300d2b13546448"\s*\}',
    re.MULTILINE,
)


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    default_patches_dir = pathlib.Path(__file__).resolve().parent.parent / "patches"
    parser = argparse.ArgumentParser(
        description="Apply modular .patch series and inject Cargo [patch] overrides for TUIC v2.1.0-turbo."
    )
    parser.add_argument(
        "tuic_work_dir",
        type=pathlib.Path,
        help="Path to the tuic checkout directory (expects sibling ../wind and ../quiche).",
    )
    parser.add_argument(
        "--patches-dir",
        type=pathlib.Path,
        default=default_patches_dir,
        help=f"Directory containing quiche/, wind/, tuic/ patch subdirectories (default: {default_patches_dir}).",
    )
    parser.add_argument(
        "--skip-rev-check",
        action="store_true",
        help="Skip verifying git HEAD commit hashes against locked v2.1.0 upstream revisions.",
    )
    return parser.parse_args(argv)


def is_git_repo(repo_dir: pathlib.Path) -> bool:
    if (repo_dir / ".git").exists():
        return True
    res = subprocess.run(
        ["git", "-C", str(repo_dir), "rev-parse", "--show-toplevel"],
        capture_output=True,
        text=True,
        check=False,
    )
    if res.returncode != 0:
        return False
    return pathlib.Path(res.stdout.strip()).resolve() == repo_dir.resolve()


def verify_repo_rev(name: str, repo_dir: pathlib.Path, expected_rev: str) -> None:
    if not is_git_repo(repo_dir):
        print(f"  [WARN] {name} ({repo_dir}) is not a git repo; skipping HEAD rev check.")
        return
    res = subprocess.run(
        ["git", "-C", str(repo_dir), "rev-parse", "HEAD"],
        capture_output=True,
        text=True,
        check=False,
    )
    if res.returncode != 0:
        raise RuntimeError(
            f"[{name}] Failed to read git HEAD in {repo_dir}: {res.stderr.strip()}"
        )
    actual_rev = res.stdout.strip()
    if actual_rev != expected_rev:
        raise RuntimeError(
            f"[{name}] HEAD mismatch in {repo_dir}: expected {expected_rev}, got {actual_rev}"
        )
    print(f"  [OK] {name} HEAD == {actual_rev[:12]}")


def collect_patches(patches_dir: pathlib.Path) -> dict[str, list[pathlib.Path]]:
    collected: dict[str, list[pathlib.Path]] = {}
    for name in REPO_ORDER:
        subdir = patches_dir / name
        if subdir.is_dir():
            collected[name] = sorted(p.resolve() for p in subdir.glob("*.patch") if p.is_file())
        else:
            collected[name] = []
    return collected


def apply_patches_sequentially(
    name: str,
    repo_dir: pathlib.Path,
    patches: list[pathlib.Path],
    touched: list[str],
) -> None:
    """Apply dependent patch series one-by-one (`--check` then `apply`) so later patches see earlier context."""
    for p in patches:
        check_cmd = ["git", "-C", str(repo_dir), "apply", "--check", str(p)]
        check_res = subprocess.run(check_cmd, capture_output=True, text=True, check=False)
        if check_res.returncode != 0:
            raise RuntimeError(
                f"git apply --check failed in {repo_dir} for {p.name}:\n{check_res.stderr.strip()}"
            )

        if name not in touched:
            touched.append(name)

        apply_cmd = ["git", "-C", str(repo_dir), "apply", str(p)]
        apply_res = subprocess.run(apply_cmd, capture_output=True, text=True, check=False)
        if apply_res.returncode != 0:
            raise RuntimeError(
                f"git apply failed in {repo_dir} for {p.name}:\n{apply_res.stderr.strip()}"
            )
        print(f"  [APPLIED] {name}/{p.name}")


def rollback_repos(repos: dict[str, pathlib.Path], touched: list[str]) -> None:
    for name in touched:
        repo_dir = repos[name]
        if is_git_repo(repo_dir):
            print(f"  [ROLLBACK] Resetting {name} ({repo_dir}) to clean HEAD...", file=sys.stderr)
            subprocess.run(["git", "-C", str(repo_dir), "checkout", "-f", "HEAD"], check=False)
            subprocess.run(["git", "-C", str(repo_dir), "clean", "-fdq"], check=False)


def inject_tuic_cargo_patches(tuic_cargo: pathlib.Path) -> bool:
    if not tuic_cargo.is_file():
        raise RuntimeError(f"Missing Cargo.toml at {tuic_cargo}")
    text = tuic_cargo.read_text(encoding="utf-8")
    normalized = text.replace("\r\n", "\n")

    has_quiche_local = 'quiche = { path = "../quiche/quiche" }' in normalized
    has_wind_local = '[patch."https://github.com/rust-proxy/wind"]' in normalized
    if has_quiche_local and has_wind_local:
        print(f"  [SKIP] {tuic_cargo} already contains sibling [patch] overrides.")
        return False

    replacement = f"{QUICHE_PATCH_BLOCK}\n\n{WIND_PATCH_BLOCK}"
    updated, count = PATCH_CRATES_IO_RE.subn(replacement, normalized, count=1)
    if count != 1:
        raise RuntimeError(
            f"Expected exactly 1 v2.1.0 [patch.crates-io] block in {tuic_cargo}, matched {count}."
        )
    tuic_cargo.write_text(updated, encoding="utf-8", newline="\n")
    print(f"  [OK] Injected sibling quiche + wind [patch] overrides -> {tuic_cargo}")
    return True


def inject_wind_cargo_patches(wind_cargo: pathlib.Path) -> bool:
    if not wind_cargo.is_file():
        return False
    text = wind_cargo.read_text(encoding="utf-8")
    normalized = text.replace("\r\n", "\n")

    if 'quiche = { path = "../quiche/quiche" }' in normalized:
        print(f"  [SKIP] {wind_cargo} already contains sibling quiche [patch] overrides.")
        return False

    updated, count = PATCH_CRATES_IO_RE.subn(QUICHE_PATCH_BLOCK, normalized, count=1)
    if count != 1:
        raise RuntimeError(
            f"Expected exactly 1 v2.1.0 [patch.crates-io] block in {wind_cargo}, matched {count}."
        )
    wind_cargo.write_text(updated, encoding="utf-8", newline="\n")
    print(f"  [OK] Injected sibling quiche [patch] overrides -> {wind_cargo}")
    return True


def print_diff_stats(repos: dict[str, pathlib.Path]) -> None:
    for name in REPO_ORDER:
        repo_dir = repos[name]
        print(f"\n=== git diff --stat ({name}) ===", flush=True)
        if not is_git_repo(repo_dir):
            print("  (not a git repository)", flush=True)
            continue
        subprocess.run(["git", "-C", str(repo_dir), "diff", "--stat"], check=True)


def main(argv: list[str] | None = None) -> int:
    args = parse_args(argv)
    tuic_dir = args.tuic_work_dir.resolve()
    wind_dir = (tuic_dir.parent / "wind").resolve()
    quiche_dir = (tuic_dir.parent / "quiche").resolve()
    patches_dir = args.patches_dir.resolve()

    repos: dict[str, pathlib.Path] = {
        "quiche": quiche_dir,
        "wind": wind_dir,
        "tuic": tuic_dir,
    }

    for name, repo_dir in repos.items():
        if not repo_dir.is_dir():
            raise RuntimeError(f"Missing required {name} directory: {repo_dir}")
    if not patches_dir.is_dir():
        raise RuntimeError(f"Missing patches directory: {patches_dir}")

    print("=== 1. Verifying target directories and upstream commits ===")
    for name in REPO_ORDER:
        if args.skip_rev_check:
            print(f"  [SKIP] {name} rev check skipped (--skip-rev-check)")
        else:
            verify_repo_rev(name, repos[name], EXPECTED_REVS[name])

    patches_by_repo = collect_patches(patches_dir)
    total_patches = sum(len(v) for v in patches_by_repo.values())
    print(f"\n=== 2. Applying patch series sequentially ({total_patches} patches from {patches_dir}) ===")
    touched: list[str] = []
    try:
        for name in REPO_ORDER:
            patches = patches_by_repo[name]
            if not patches:
                print(f"  [INFO] {name}: 0 patches")
                continue
            apply_patches_sequentially(name, repos[name], patches, touched)

        print("\n=== 3. Injecting Cargo.toml sibling [patch] overrides ===")
        if inject_tuic_cargo_patches(tuic_dir / "Cargo.toml") and "tuic" not in touched:
            touched.append("tuic")
        if inject_wind_cargo_patches(wind_dir / "Cargo.toml") and "wind" not in touched:
            touched.append("wind")
    except Exception:
        rollback_repos(repos, touched)
        raise

    print_diff_stats(repos)
    print("\nAll TUIC v2.1.0-turbo patches applied cleanly.")
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception as exc:  # noqa: BLE001
        print(f"ERROR: {exc}", file=sys.stderr)
        sys.exit(1)

#!/usr/bin/env python3
"""Build the four bgg-tui release archives, their checksum manifest and Homebrew formula."""
import argparse
import gzip
import hashlib
from pathlib import Path
import re
import subprocess
import tarfile
import tempfile

PROJECT = Path(__file__).resolve().parents[1]
TARGETS = {
    ("darwin", "amd64"): "x86_64-macos.12.0",
    ("darwin", "arm64"): "aarch64-macos.12.0",
    ("linux", "amd64"): "x86_64-linux-musl",
    ("linux", "arm64"): "aarch64-linux-musl",
}


def archive(path, binary):
    with path.open("wb") as out, gzip.GzipFile(filename="", fileobj=out, mode="wb", mtime=0) as compressed:
        with tarfile.open(fileobj=compressed, mode="w", format=tarfile.USTAR_FORMAT) as tar:
            for source in (PROJECT / "LICENSE", PROJECT / "README.md", binary):
                info = tar.gettarinfo(str(source), arcname=source.name)
                info.uid = info.gid = info.mtime = 0
                info.uname = info.gname = ""
                info.mode = 0o755 if source == binary else 0o644
                with source.open("rb") as content:
                    tar.addfile(info, content)
    digest = hashlib.sha256()
    with path.open("rb") as content:
        for chunk in iter(lambda: content.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def formula(version, checksums):
    release = "https://github.com/hiroaqii/bgg-tui/releases/download/v#{version}"
    lines = [
        "class BggTui < Formula",
        '  desc "TUI application for BoardGameGeek"',
        '  homepage "https://github.com/hiroaqii/bgg-tui"',
        f'  version "{version}"',
        '  license "MIT"',
    ]
    for system, stanza in (("darwin", "macos"), ("linux", "linux")):
        lines += ["", f"  on_{stanza} do"]
        if system == "darwin":
            lines += ["    depends_on macos: :monterey", ""]
        for arch, cpu in (("amd64", "intel"), ("arm64", "arm")):
            filename = f"bgg-tui_{system}_{arch}.tar.gz"
            lines += [
                f"    on_{cpu} do",
                f'      url "{release}/{filename}"',
                f'      sha256 "{checksums[filename]}"',
                "    end",
            ]
        lines.append("  end")
    lines += [
        "",
        "  def install",
        '    bin.install "bgg-tui"',
        "  end",
        "",
        "  test do",
        "    if OS.mac?",
        '      attributes = shell_output("/usr/bin/xattr #{bin}/bgg-tui").lines.map(&:strip)',
        '      refute_includes attributes, "com.apple.quarantine"',
        "    end",
        '    assert_equal version.to_s, shell_output("#{bin}/bgg-tui --version").strip',
        "  end",
        "end",
        "",
    ]
    return "\n".join(lines)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("version", help="release version without the v prefix")
    parser.add_argument("--output", type=Path, default=PROJECT / "dist")
    parser.add_argument("--zig", default="zig", help="Zig 0.17.1 executable")
    parser.add_argument("--macos-sdk", type=Path, help="Apple SDK used for Darwin targets when cross-compiling on Linux")
    args = parser.parse_args()
    if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.-]+)?(?:\+[0-9A-Za-z.-]+)?", args.version):
        parser.error("expected a release version such as 0.4.0 or 0.4.0-rc.1")
    dest = args.output.resolve()
    dest.mkdir(parents=True, exist_ok=True)
    # Build into an isolated prefix. Publish output files after all four builds succeed.
    with tempfile.TemporaryDirectory(prefix=".package-", dir=dest) as work:
        work = Path(work)
        checksums = {}
        for (system, arch), target in TARGETS.items():
            prefix = work / target
            cmd = [args.zig, "build", f"-Dtarget={target}", "-Doptimize=ReleaseFast",
                   f"-Dversion={args.version}", "--prefix", str(prefix)]
            if system == "darwin" and args.macos_sdk:
                cmd.append(f"-Dmacos-sdk={args.macos_sdk.resolve()}")
            subprocess.run(cmd, cwd=PROJECT, check=True)
            filename = f"bgg-tui_{system}_{arch}.tar.gz"
            checksums[filename] = archive(work / filename, prefix / "bin" / "bgg-tui")
        manifest = f"bgg-tui_{args.version}_checksums.txt"
        (work / manifest).write_text("".join(f"{sha}  {name}\n" for name, sha in sorted(checksums.items())))
        (work / "bgg-tui.rb").write_text(formula(args.version, checksums))
        for name in (*checksums, manifest, "bgg-tui.rb"):
            (work / name).replace(dest / name)
            print(dest / name)


if __name__ == "__main__":
    main()

#!/usr/bin/env python3
"""Build the local accounting scanner against a separately supplied libzstd."""
import argparse
import os
from pathlib import Path
import shutil
import subprocess
import tempfile


DYLIB = "libzstd.1.dylib"


def find_zstd():
    configured = os.environ.get("ZSTD_LIBRARY")
    if configured:
        library = Path(configured).expanduser().resolve()
        if not library.is_file() or library.suffix not in {".a", ".dylib"}:
            raise SystemExit("ZSTD_LIBRARY must name an existing libzstd .a or .dylib")
        return library
    brew = shutil.which("brew")
    if brew:
        result = subprocess.run([brew, "--prefix", "zstd"], capture_output=True, text=True)
        if result.returncode == 0:
            directory = Path(result.stdout.strip()) / "lib"
            for filename in ("libzstd.a", DYLIB):
                library = directory / filename
                if library.is_file():
                    return library.resolve()
    raise SystemExit("Install zstd with 'brew install zstd', or set ZSTD_LIBRARY to libzstd.a or libzstd.1.dylib.")


def build(output, frameworks):
    library = find_zstd()
    output.parent.mkdir(parents=True, exist_ok=True)
    frameworks.mkdir(parents=True, exist_ok=True)
    source = Path(__file__).resolve().parent / "src/scan.cpp"
    with tempfile.TemporaryDirectory(dir=output.parent) as build_dir, tempfile.TemporaryDirectory(dir=frameworks) as lib_dir:
        executable = Path(build_dir) / "token-scan"
        flags = []
        if library.suffix == ".dylib":
            # Only the private build copy gets a relocatable install name and signature.
            private_copy = Path(lib_dir) / DYLIB
            shutil.copyfile(library, private_copy)
            subprocess.run(["xcrun", "install_name_tool", "-id", "@rpath/" + DYLIB, str(private_copy)], check=True)
            subprocess.run(["codesign", "--force", "--sign", "-", "--timestamp=none", str(private_copy)], check=True)
            library = private_copy
            flags = ["-Wl,-rpath,@executable_path/Frameworks", "-Wl,-rpath,@executable_path/../Frameworks"]
        subprocess.run(["xcrun", "clang++", "-std=c++17", "-O2", "-mmacosx-version-min=14.0",
                        str(source), str(library), *flags, "-o", str(executable)], check=True)
        if library.suffix == ".dylib":
            library.replace(frameworks / DYLIB)
        executable.replace(output)
        if library.suffix == ".a":
            (frameworks / DYLIB).unlink(missing_ok=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--frameworks", type=Path, required=True)
    args = parser.parse_args()
    build(args.output.resolve(), args.frameworks.resolve())

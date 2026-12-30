#!/usr/bin/env python3
"""Patch external/harfbuzz/ExternalProject_harfbuzz.mk for the native toolchain.

Cygwin meson + native MSVC cl.exe is irreconcilable (POSIX /tmp test files,
pthread, ':' vs ';' paths). Drive harfbuzz with native Windows meson/ninja/
pkgconf instead, per docs/WINDOWS-BUILD.md section 4.

Requires env vars (Windows-style paths, forward slashes):
  NATIVE_MESON     e.g. D:/python313/Scripts/meson.exe
  NATIVE_TOOLS_WIN e.g. D:/nativetools  (holds pkgconf-2.4.3.exe + ninja.exe)

Fails loudly (exit 1) if the expected upstream text is not found. Idempotent:
a file already carrying the EUNIFYER-HARFBUZZ-NATIVE marker is left alone.
"""
import os
import sys

MARKER = "EUNIFYER-HARFBUZZ-NATIVE"


def fail(msg):
    print(f"ERROR: patch_harfbuzz: {msg}", file=sys.stderr)
    sys.exit(1)


def main(argv):
    if len(argv) != 2:
        fail("usage: patch_harfbuzz.py <ExternalProject_harfbuzz.mk>")
    path = argv[1]
    if not os.path.isfile(path):
        fail(f"{path} not found")
    meson_win = os.environ.get("NATIVE_MESON", "")
    tools_win = os.environ.get("NATIVE_TOOLS_WIN", "")
    if not meson_win or not tools_win:
        fail("NATIVE_MESON and NATIVE_TOOLS_WIN must be set (Windows-style paths)")
    meson_cyg = meson_win.replace("\\", "/")
    if not meson_cyg.startswith(("C:/", "D:/")):
        # Cygwin form: D:/x -> /cygdrive/d/x
        fail(f"NATIVE_MESON must be an absolute Windows path, got {meson_win!r}")
    meson_cyg = "/cygdrive/" + meson_cyg[0].lower() + meson_cyg[2:]
    _tools = tools_win.replace("\\", "/")
    tools_cyg = "/cygdrive/" + _tools[0].lower() + _tools[2:]

    text = open(path, encoding="utf-8").read()
    if MARKER in text:
        print(">> harfbuzz already patched (native meson) — leaving as-is")
        return 0

    setup_anchor = "$(MESON) setup --wrap-mode nofallback builddir"
    compile_anchor = "$(MESON) compile -C builddir libs"
    pkgpath_anchor = "PKG_CONFIG_PATH="
    cross_anchor = "--cross-file cross-file.txt"
    for anchor in (setup_anchor, compile_anchor, pkgpath_anchor, cross_anchor):
        if text.count(anchor) != 1:
            fail(f"expected exactly one occurrence of {anchor!r}, found {text.count(anchor)}")

    # Drop the cross-file line entirely: native meson on Windows already
    # targets Windows correctly, and the generated cross-file points at
    # Cygwin-style compilers.
    lines = text.splitlines(keepends=True)
    out = []
    for line in lines:
        if cross_anchor in line:
            # The cross-file line also carries the '&& \' joining setup to
            # compile; keep the join, drop only the flag.
            out.append("\t\t&& \\\n")
            continue
        out.append(line)
    text = "".join(out)

    # Replace the PKG_CONFIG_PATH / PYTHONWARNINGS / $(MESON) setup preamble
    # with the native-toolchain preamble. The three lines are consecutive
    # continuations of the gb_ExternalProject_run call.
    setup_idx = next(i for i, l in enumerate(out) if setup_anchor in l)
    if setup_idx < 2 or pkgpath_anchor not in out[setup_idx - 2] or "PYTHONWARNINGS=" not in out[setup_idx - 1]:
        fail("PKG_CONFIG_PATH/PYTHONWARNINGS lines not directly above $(MESON) setup")
    preamble = (
        # Not find -exec: Cygwin's find refuses that with a large environment.
        # Not chmod -R: on Cygwin it exits 1 here without printing anything.
        # The trace and exit code end up in build.log; without them a crashing
        # tool fails this step without any message.
        f"\t\ttrap 'echo harfbuzz step exit code: $$?' EXIT && set -x && "
        f'chmod a+x $$(find . -name "*.py") && export PATH="{tools_cyg}:$$PATH:/usr/bin" '
        f'&& export CC=cl && export CXX=cl && export INCLUDE="$(gb_ExternalProject_INCLUDE)" '
        f'&& export PKG_CONFIG={tools_win.replace(chr(92), "/")}/pkgconf-2.4.3.exe '
        f'&& export PKG_CONFIG_PATH="$$(/usr/bin/cygpath -m $(gb_UnpackedTarball_workdir)/graphite);$$(/usr/bin/cygpath -m $(gb_UnpackedTarball_workdir)/icu)" && \\\n'
        f'\t\t{meson_cyg} setup --vsenv --wrap-mode nofallback builddir \\\n'
    )
    out[setup_idx - 2:setup_idx + 1] = [preamble]
    text = "".join(out)

    if text.count(compile_anchor) != 1:
        fail("compile anchor not unique after setup replacement")
    text = text.replace(compile_anchor, f"{meson_cyg} compile -C builddir libs")

    # At the end of the file: a comment inside the recipe would cut the call short.
    text = text.rstrip("\n") + f"\n\n# {MARKER}: native Windows meson/ninja/pkgconf (docs/WINDOWS-BUILD.md, section 4)\n"
    if MARKER not in text or "$(MESON) setup" in text:
        fail("post-patch sanity check failed")
    with open(path, "w", encoding="utf-8", newline="\n") as fh:
        fh.write(text)
    print(f">> Patched harfbuzz to native meson ({meson_cyg}), tools in {tools_cyg}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))

# build-mesa

Builds [Mesa](https://mesa3d.org)'s [llvmpipe](https://docs.mesa3d.org/drivers/llvmpipe.html) software OpenGL
rasterizer for Windows as a single, self-contained `opengl32.dll`, **with matching PDB debug symbols**, for use by
[apitrace](https://github.com/apitrace/apitrace)'s continuous integration (via `TRACE_LIBGL`) and for debugging.

* Compiled with MSVC; LLVM and the C runtime are statically linked, so `opengl32.dll` depends only on system DLLs.
* Mesa is compiled with `--buildtype=debugoptimized -Db_ndebug=true` (optimized, no assertions, with debug info).
  LLVM is compiled without debug info, to keep the PDB small, so LLVM frames show only the nearest public symbol.
* Desktop OpenGL plus OpenGL ES contexts (via `WGL_EXT_create_context_es2_profile`); no EGL, GLES or Vulkan DLLs.
* x64, x86, and arm64 (cross-compiled from x64).

## Releases

Each release is tagged with the Mesa version (plus `-N` for rebuilds of the same version), and contains, per
architecture:

| Asset | Contents |
|-------|----------|
| `mesa-llvmpipe-<arch>-<version>.7z` | `opengl32.dll` |
| `mesa-llvmpipe-<arch>-<version>-pdb.7z` | `opengl32.pdb` |
| `SHA256SUMS` | SHA-256 digests of the above |

Put `opengl32.pdb` next to `opengl32.dll` for debuggers and DbgHelp to find it.

To use it, either point `TRACE_LIBGL` at it (apitrace), copy it next to an application's executable, or install it as
described in [Mesa's documentation](https://docs.mesa3d.org/drivers/llvmpipe.html#windows).

## Building locally

Requires Visual Studio 2026 or later with the C++ x86/x64 tools (plus the C++ ARM64 tools, for arm64), Python
3.9+, Git, CMake, and 7-Zip (`7z` on `PATH`).  Everything else (Meson, Ninja, WinFlexBison, the
Mako/MarkupSafe/PyYAML/packaging Python modules, and Mesa and LLVM sources) is downloaded, from GitHub and
archive.mesa3d.org only (no PyPI), and checked against pinned SHA-256 digests.

```powershell
pwsh build.ps1 -Arch x64
pwsh build.ps1 -Arch x86
pwsh build.ps1 -Arch arm64
```

Results go to `dist\`. Building LLVM takes most of the time; it is reused by later builds. `-Clean` starts over
(needed, e.g., after changing LLVM's build options or the patches).

arm64 is cross-compiled on an x64 machine: LLVM's TableGen tools are first built for x64, and Mesa finds the arm64
LLVM through its CMake package rather than `llvm-config`.

To bump versions, change the defaults of `-MesaVersion` / `-LlvmVersion` in `build.ps1`, and add the new tarballs'
SHA-256 digests to `$digests`. Mesa's digests are listed in its release notes (`docs/relnotes/<version>.rst`).

## Patches

`patches\*.patch` are applied to Mesa's source before building:

* `0001-wgl-single-dll.patch`: builds `libgallium_wgl` as a static library linked into `opengl32.dll`, rather than as a
  separate DLL.

## License

The build scripts are MIT licensed (see `LICENSE`). Mesa and LLVM binaries are subject to their own licenses (mostly
MIT, and Apache-2.0 with LLVM exceptions, respectively).

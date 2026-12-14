# Builds Mesa's llvmpipe as a single, self-contained opengl32.dll (statically
# linked LLVM and CRT), with a matching opengl32.pdb, using MSVC.
#
# Usage:
#
#   pwsh build.ps1 [-Arch x64|x86|arm64] [-MesaVersion X.Y.Z] [-LlvmVersion X.Y.Z] [-Clean]
#
# Outputs into dist\:
#
#   mesa-llvmpipe-<arch>-<mesa-version>.7z       opengl32.dll
#   mesa-llvmpipe-<arch>-<mesa-version>-pdb.7z   opengl32.pdb

param (
    [ValidateSet('x64', 'x86', 'arm64')][string]$Arch = 'x64',
    [string]$MesaVersion = '26.3.1',
    [string]$LlvmVersion = '23.1.5',
    [switch]$Clean
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true

# SHA-256 digests of all downloads, keyed by the name they are saved as.  Add
# an entry here when bumping versions.
$digests = @{
    "mesa-26.3.1.tar.xz" = '4e4e438eac7b840a9383988cbb7c08dad8041da544b9319fc26d319fa7348961'
    "llvm-project-23.1.5.src.tar.xz" = 'fb50b1eac93ddeb3aa8dab4cfe324dff74f4a9c2bdee6160c9e36188f8d06a6e'
    "win_flex_bison-2.5.26.zip" = 'd6b348e63ef2a1101298ace92f70db4ce917af9ac85afd4e822bea9aa7f9e18a'
    "meson-1.12.1.tar.gz" = 'ab0a6ca09f8ef70c564c8241fb5a23957886a0b53fb58412b5e07eaf07dba743'
    "ninja-1.13.2-win.zip" = '07fc8261b42b20e71d1720b39068c2e14ffcee6396b76fb7a795fb460b78dc65'
    "mako-1.3.10.tar.gz" = 'e8f1334904611d5cb357b6396790fd4375ac21ad901f4314d222d5d5758979b9'
    "markupsafe-3.0.2.tar.gz" = 'cd182103704bfafefce25369fd27f14a5f578f078b7f3ddd1ce2cb940b86403a'
    "pyyaml-6.0.2.tar.gz" = '9377c381ac3fccad8df73d96b5139ef8b1a2c57a0d913e95ab0a2275d66b5caa'
    "packaging-25.0.tar.gz" = '15b6ba95eb12d8f99dcf215ea37cbea16812ef28358e8ef3d9344acb827acac1'
}

# Pure-Python modules needed by Mesa's build (mako, and its markupsafe
# dependency; pyyaml; packaging), taken from GitHub source archives rather than
# PyPI, as files.pythonhosted.org isn't reachable from every network.  Each
# entry is: saved name, URL, and the package's directory inside the archive.
$pythonModules = @(
    ,@('mako-1.3.10.tar.gz', 'https://github.com/sqlalchemy/mako/archive/refs/tags/rel_1_3_10.tar.gz', 'mako-rel_1_3_10/mako')
    ,@('markupsafe-3.0.2.tar.gz', 'https://github.com/pallets/markupsafe/archive/refs/tags/3.0.2.tar.gz', 'markupsafe-3.0.2/src/markupsafe')
    ,@('pyyaml-6.0.2.tar.gz', 'https://github.com/yaml/pyyaml/archive/refs/tags/6.0.2.tar.gz', 'pyyaml-6.0.2/lib/yaml')
    ,@('packaging-25.0.tar.gz', 'https://github.com/pypa/packaging/archive/refs/tags/25.0.tar.gz', 'packaging-25.0/src/packaging')
)

$root = $PSScriptRoot
$downloadsDir = "$root\downloads"
$srcDir = "$root\src"
$buildDir = "$root\build\$Arch"
$installDir = "$root\install"
$distDir = "$root\dist"
$llvmInstallDir = "$installDir\llvm-$Arch"
$mesaInstallDir = "$installDir\mesa-$Arch"
# arm64 is cross-compiled from x64.
$crossCompiling = $Arch -eq 'arm64'

function Exec {
    param([Parameter(Position = 0, Mandatory = 1)][scriptblock]$cmd)
    Write-Host ("> " + $cmd.ToString().Trim())
    & $cmd
    if ($LastExitCode -ne 0) {
        throw "Command failed with exit code ${LastExitCode}: $cmd"
    }
}

function Get-Download {
    param([string]$url, [string]$name = $url.Split('/')[-1])
    $path = "$downloadsDir\$name"
    $expected = $digests[$name]
    if (!$expected) {
        throw "No SHA-256 digest for $name"
    }
    if (!(Test-Path $path -PathType Leaf)) {
        New-Item -ItemType Directory -Force $downloadsDir | Out-Null
        Write-Host "Downloading $url ..."
        Invoke-WebRequest -Uri $url -OutFile "$path.tmp"
        Move-Item -Force "$path.tmp" $path
    }
    $actual = (Get-FileHash $path -Algorithm SHA256).Hash.ToLower()
    if ($actual -ne $expected) {
        Remove-Item $path
        throw "SHA-256 mismatch for ${name}: expected $expected, got $actual"
    }
    return $path
}

# Extracts a tarball with Python's tarfile, rather than tar.exe, because
# Mesa's and LLVM's tarballs contain symlinks, which can't be created on Windows
# without special privileges.  Symlinks are skipped (none are needed for this
# build).  Optional prefixes restrict extraction to those subdirectories.
function Expand-Tarball {
    param([string]$path, [string]$destination, [string[]]$prefixes = @())
    Write-Host "Extracting $path ..."
    New-Item -ItemType Directory -Force $destination | Out-Null
    $script = @'
import sys, tarfile
path, dest, prefixes = sys.argv[1], sys.argv[2], tuple(sys.argv[3:])
def keep(member, dest_path):
    if member.issym() or member.islnk():
        return None
    if prefixes and not member.name.startswith(prefixes):
        return None
    return tarfile.data_filter(member, dest_path)
with tarfile.open(path) as tar:
    tar.extractall(dest, filter=keep)
'@
    Exec { & $python -I -c $script $path $destination @prefixes }
}

if ($Clean) {
    # Includes the (patched) Mesa source, but not the pristine LLVM source.
    foreach ($dir in @($buildDir, $llvmInstallDir, $mesaInstallDir, "$srcDir\mesa-$MesaVersion")) {
        if (Test-Path $dir) {
            Write-Host "Removing $dir ..."
            Remove-Item -Recurse -Force $dir
        }
    }
}

#
# Toolchain
#

$python = (Get-Command python).Source
Exec { & $python -c "import sys; assert sys.version_info >= (3, 9), sys.version" }

# Meson, run straight from its source tree.
$mesonVersion = '1.12.1'
$mesonPy = "$root\build\meson-$mesonVersion\meson.py"
if (!(Test-Path $mesonPy -PathType Leaf)) {
    $archive = Get-Download "https://github.com/mesonbuild/meson/releases/download/$mesonVersion/meson-$mesonVersion.tar.gz"
    Expand-Tarball $archive "$root\build"
}
function Invoke-Meson {
    Write-Host "> meson $args"
    & $python $mesonPy @args
    if ($LastExitCode -ne 0) {
        throw "meson failed with exit code ${LastExitCode}"
    }
}

# Ninja
$ninjaVersion = '1.13.2'
$ninjaDir = "$root\build\ninja-$ninjaVersion"
if (!(Test-Path "$ninjaDir\ninja.exe" -PathType Leaf)) {
    $archive = Get-Download "https://github.com/ninja-build/ninja/releases/download/v$ninjaVersion/ninja-win.zip" "ninja-$ninjaVersion-win.zip"
    Expand-Archive -Force $archive $ninjaDir
}
$Env:Path = "$ninjaDir;$Env:Path"

# Python modules, made available through PYTHONPATH (inherited by the Python
# scripts that Mesa's build runs).
$pythonLibDir = "$root\build\pylib"
foreach ($module in $pythonModules) {
    $name, $url, $packagePath = $module
    $packageName = Split-Path -Leaf $packagePath
    $stamp = "$pythonLibDir\$name.stamp"
    if (!(Test-Path $stamp -PathType Leaf)) {
        $archive = Get-Download $url $name
        $tmpDir = "$root\build\pylib.tmp"
        if (Test-Path $tmpDir) {
            Remove-Item -Recurse -Force $tmpDir
        }
        Expand-Tarball $archive $tmpDir "$packagePath/"
        New-Item -ItemType Directory -Force $pythonLibDir | Out-Null
        if (Test-Path "$pythonLibDir\$packageName") {
            Remove-Item -Recurse -Force "$pythonLibDir\$packageName"
        }
        Move-Item "$tmpDir\$packagePath" "$pythonLibDir\$packageName"
        Remove-Item -Recurse -Force $tmpDir
        New-Item -ItemType File $stamp | Out-Null
    }
}
$Env:PYTHONPATH = $pythonLibDir
Exec { & $python -c "import mako, markupsafe, yaml, packaging; print('mako', mako.__version__)" }

# Flex and bison, needed for Mesa's GLSL compiler.
$winFlexBisonDir = "$root\build\win_flex_bison"
if (!(Test-Path "$winFlexBisonDir\win_bison.exe" -PathType Leaf)) {
    $archive = Get-Download 'https://github.com/lexxmark/winflexbison/releases/download/v2.5.26/win_flex_bison-2.5.26.zip'
    Expand-Archive -Force $archive $winFlexBisonDir
}
$Env:Path = "$winFlexBisonDir;$Env:Path"

#
# Sources
#

$mesaSrcDir = "$srcDir\mesa-$MesaVersion"
if (!(Test-Path "$mesaSrcDir\meson.build" -PathType Leaf)) {
    $tarball = Get-Download "https://archive.mesa3d.org/mesa-$MesaVersion.tar.xz"
    Expand-Tarball $tarball "$srcDir\mesa-$MesaVersion.tmp"
    # Apply patches in a throwaway repository of its own: inside an enclosing
    # repository (such as this one), git apply resolves paths relative to that
    # repository's root, and silently skips the patches.
    $tmpMesaSrcDir = "$srcDir\mesa-$MesaVersion.tmp\mesa-$MesaVersion"
    Exec { git -C $tmpMesaSrcDir init --quiet }
    foreach ($patch in Get-ChildItem "$root\patches\*.patch" | Sort-Object Name) {
        Write-Host "Applying $($patch.Name) ..."
        Exec { git -C $tmpMesaSrcDir apply --verbose --whitespace=nowarn $patch.FullName }
    }
    Remove-Item -Recurse -Force "$tmpMesaSrcDir\.git"
    Move-Item "$srcDir\mesa-$MesaVersion.tmp\mesa-$MesaVersion" $mesaSrcDir
    Remove-Item -Recurse "$srcDir\mesa-$MesaVersion.tmp"
}

#
# MSVC
#

# https://github.com/microsoft/vswhere/wiki/Find-VC#powershell
$vswhere = "${Env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
$vsComponents = @('Microsoft.VisualStudio.Component.VC.Tools.x86.x64')
if ($crossCompiling) {
    $vsComponents += 'Microsoft.VisualStudio.Component.VC.Tools.ARM64'
}
$vsPath = & $vswhere -latest -products '*' -requires @vsComponents -property installationPath
if (!$vsPath) {
    throw "Visual Studio with $($vsComponents -join ', ') not found"
}
# VsDevCmd.bat itself invokes vswhere.exe, expecting it on the PATH.
$Env:Path = "$(Split-Path $vswhere);$Env:Path"
$vsDevShell = "$vsPath\Common7\Tools\Microsoft.VisualStudio.DevShell.dll"

#
# LLVM (static, release, no debug info)
#

$llvmSrcName = "llvm-project-$LlvmVersion.src"
$llvmSrcDir = "$srcDir\$llvmSrcName"
$llvmConfig = "$llvmInstallDir\bin\llvm-config.exe"
# When cross-compiling, Mesa finds LLVM through its CMake package instead of
# llvm-config, which would have to run on the build machine.
$llvmCMakeConfig = "$llvmInstallDir\lib\cmake\llvm\LLVMConfig.cmake"
$llvmStamp = if ($crossCompiling) { $llvmCMakeConfig } else { $llvmConfig }
$buildLlvm = !(Test-Path $llvmStamp -PathType Leaf)

if ($buildLlvm -and !(Test-Path "$llvmSrcDir\llvm\CMakeLists.txt" -PathType Leaf)) {
    $tarball = Get-Download "https://github.com/llvm/llvm-project/releases/download/llvmorg-$LlvmVersion/$llvmSrcName.tar.xz"
    Expand-Tarball $tarball "$srcDir\$llvmSrcName.tmp" "$llvmSrcName/llvm/", "$llvmSrcName/cmake/", "$llvmSrcName/libc/", "$llvmSrcName/third-party/"
    Move-Item "$srcDir\$llvmSrcName.tmp\$llvmSrcName" $llvmSrcDir
    Remove-Item -Recurse "$srcDir\$llvmSrcName.tmp"
}

$llvmOptions = @(
    "-DCMAKE_MAKE_PROGRAM=$ninjaDir\ninja.exe"
    '-DCMAKE_BUILD_TYPE=Release'
    '-DLLVM_ENABLE_PROJECTS='
    '-DLLVM_ENABLE_ASSERTIONS=OFF'
    '-DLLVM_ENABLE_BINDINGS=OFF'
    '-DLLVM_ENABLE_DIA_SDK=OFF'
    '-DLLVM_ENABLE_LIBXML2=OFF'
    '-DLLVM_ENABLE_ZLIB=OFF'
    '-DLLVM_ENABLE_ZSTD=OFF'
    '-DLLVM_BUILD_TOOLS=OFF'
    '-DLLVM_BUILD_LLVM_C_DYLIB=OFF'
    '-DLLVM_TOOL_LTO_BUILD=OFF'
    '-DLLVM_TOOL_REMARKS_SHLIB_BUILD=OFF'
    '-DLLVM_BUILD_UTILS=OFF'
    '-DLLVM_INCLUDE_BENCHMARKS=OFF'
    '-DLLVM_INCLUDE_DOCS=OFF'
    '-DLLVM_INCLUDE_EXAMPLES=OFF'
    '-DLLVM_INCLUDE_TESTS=OFF'
)

# Cross-compiling LLVM needs TableGen tools that run on the build machine, so
# build those first, for x64, in a child process with an x64 environment of
# its own (hence before entering the target's environment below).
$llvmHostToolsBuildDir = "$buildDir\llvm-host-tools"
$llvmHostTools = @('llvm-tblgen', 'llvm-min-tblgen')
if ($buildLlvm -and $crossCompiling) {
    $hostToolsScript = {
        param([string]$vsDevShell, [string]$vsPath, [string]$buildDir, [string]$targets, [string[]]$cmakeArgs)
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        $PSNativeCommandUseErrorActionPreference = $true
        Import-Module $vsDevShell
        Enter-VsDevShell -VsInstallPath $vsPath -SkipAutomaticLocation -DevCmdArguments '-arch=amd64 -host_arch=amd64 -no_logo'
        Write-Host "> cmake -B $buildDir $cmakeArgs"
        cmake -B $buildDir @cmakeArgs
        cmake --build $buildDir --target ($targets -split ',')
    }
    $hostToolsArgs = @('-G', 'Ninja', '-S', "$llvmSrcDir\llvm", '-DLLVM_TARGETS_TO_BUILD=AArch64') + $llvmOptions
    Exec { pwsh -NoProfile -NonInteractive -Command $hostToolsScript -args $vsDevShell, $vsPath, $llvmHostToolsBuildDir, ($llvmHostTools -join ','), $hostToolsArgs }
}

Import-Module $vsDevShell
$vsArch = @{ x64 = 'amd64'; x86 = 'x86'; arm64 = 'arm64' }[$Arch]
Enter-VsDevShell -VsInstallPath $vsPath -SkipAutomaticLocation -DevCmdArguments "-arch=$vsArch -host_arch=amd64 -no_logo"
Write-Host "Using $(Split-Path -Leaf $Env:VCToolsInstallDir) MSVC tools from $vsPath"

if ($buildLlvm) {
    $llvmOptions += @(
        "-DCMAKE_INSTALL_PREFIX=$llvmInstallDir"
        '-DCMAKE_MSVC_RUNTIME_LIBRARY=MultiThreaded'
    )
    if ($crossCompiling) {
        $llvmOptions += @(
            '-DCMAKE_SYSTEM_NAME=Windows'
            '-DCMAKE_SYSTEM_PROCESSOR=ARM64'
            '-DLLVM_HOST_TRIPLE=aarch64-pc-windows-msvc'
            '-DLLVM_TARGETS_TO_BUILD=AArch64'
            "-DLLVM_NATIVE_TOOL_DIR=$llvmHostToolsBuildDir\bin"
        )
        $llvmTargets = @('install-llvm-libraries', 'install-llvm-headers')
    } else {
        $llvmOptions += '-DLLVM_TARGETS_TO_BUILD=X86'
        $llvmTargets = @('install-llvm-libraries', 'install-llvm-headers', 'llvm-config')
    }
    Exec { cmake -G Ninja -S "$llvmSrcDir\llvm" -B "$buildDir\llvm" @llvmOptions }
    Exec { cmake --build "$buildDir\llvm" --target @llvmTargets }
    if ($crossCompiling) {
        # Separately, and last, as LLVMConfig.cmake marks LLVM as built.
        Exec { cmake --build "$buildDir\llvm" --target install-cmake-exports }
    } else {
        # With LLVM_BUILD_TOOLS=OFF there's no install target for llvm-config,
        # which finds the libraries and headers relative to its own location.
        New-Item -ItemType Directory -Force "$llvmInstallDir\bin" | Out-Null
        Copy-Item "$buildDir\llvm\bin\llvm-config.exe" "$llvmInstallDir\bin\"
    }
}

#
# Mesa
#

$mesaBuildDir = "$buildDir\mesa"

# /OPT:REF,ICF because /DEBUG would otherwise disable them, bloating the DLL;
# /PDBALTPATH so that only the PDB file name, rather than its full build path,
# is embedded in the DLL.
$linkArgs = "['/OPT:REF', '/OPT:ICF', '/PDBALTPATH:%_PDB%']"
$machineFile = "$buildDir\machine.ini"
New-Item -ItemType Directory -Force $buildDir | Out-Null
if ($crossCompiling) {
    $machineFileOption = '--cross-file'
    $machineFileContent = @"
[binaries]
c = 'cl'
cpp = 'cl'
ar = 'lib'
windres = 'rc'
# To find LLVM through its CMake package.
cmake = 'cmake'

[built-in options]
c_link_args = $linkArgs
cpp_link_args = $linkArgs
cmake_prefix_path = '$($llvmInstallDir -replace '\\', '/')'

[host_machine]
system = 'windows'
cpu_family = 'aarch64'
cpu = 'aarch64'
endian = 'little'
"@
} else {
    $machineFileOption = '--native-file'
    $machineFileContent = @"
[binaries]
llvm-config = '$($llvmConfig -replace '\\', '/')'

[built-in options]
c_link_args = $linkArgs
cpp_link_args = $linkArgs
"@
}
$machineFileContent | Set-Content -Encoding utf8NoBOM $machineFile

$mesaOptions = @(
    "--prefix=$mesaInstallDir"
    '--buildtype=debugoptimized'
    '-Db_ndebug=true'
    '-Db_vscrt=mt'
    '--default-library=static'
    '-Dplatforms=windows'
    '-Dgallium-drivers=llvmpipe'
    '-Dvulkan-drivers='
    '-Dllvm=enabled'
    '-Dshared-llvm=disabled'
    # EGL and GLX disabled means no libEGL/libGLES*.dll, but GLES support is
    # still needed for WGL_EXT_create_context_es2_profile.
    '-Degl=disabled'
    '-Dglx=disabled'
    '-Dgles1=enabled'
    '-Dgles2=enabled'
    '-Dbuild-tests=false'
)
if (Test-Path "$mesaBuildDir\build.ninja" -PathType Leaf) {
    # Pick up any option changes
    Invoke-Meson setup --reconfigure $mesaBuildDir $mesaSrcDir @mesaOptions
} else {
    Invoke-Meson setup $mesaBuildDir $mesaSrcDir $machineFileOption $machineFile @mesaOptions
}
Invoke-Meson compile -C $mesaBuildDir
Invoke-Meson install -C $mesaBuildDir --quiet

#
# Package
#

$dll = "$mesaInstallDir\bin\opengl32.dll"
$pdb = "$mesaInstallDir\bin\opengl32.pdb"
foreach ($file in @($dll, $pdb)) {
    if (!(Test-Path $file -PathType Leaf)) {
        throw "$file not found"
    }
}
$dependents = & dumpbin /nologo /dependents $dll | Out-String
if ($dependents -match '(?im)^\s+(libgallium_wgl|libglapi)\S*\.dll') {
    throw "opengl32.dll unexpectedly depends on $($Matches[0].Trim())"
}

New-Item -ItemType Directory -Force $distDir | Out-Null
$baseName = "mesa-llvmpipe-$Arch-$MesaVersion"
foreach ($item in @(@("$distDir\$baseName.7z", $dll), @("$distDir\$baseName-pdb.7z", $pdb))) {
    $archive, $file = $item
    if (Test-Path $archive) {
        Remove-Item $archive
    }
    Exec { 7z a -mx=9 $archive $file | Out-Null }
    $hash = (Get-FileHash $archive -Algorithm SHA256).Hash.ToLower()
    Write-Host "$hash  $(Split-Path -Leaf $archive)"
}

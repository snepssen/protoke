@echo off
rem Builds Protoke from this checkout and opens it. Needs Swift 6.2, Rust 1.91 and the .NET 10 SDK.
setlocal
cd /d "%~dp0.."
for %%P in (swift cargo dotnet) do (
  where %%P >nul 2>&1 || (echo Install %%P first. See windows\README.md. & exit /b 1)
)

set "TOOLS=%CD%\windows\tools\App"
if not exist "%TOOLS%" mkdir "%TOOLS%"
for %%P in (protoke protokealign) do (
  swift build --package-path macos -c release --product %%P || exit /b 1
)
for /f "delims=" %%D in ('swift build --package-path macos -c release --show-bin-path') do set "BUILT=%%D"
for %%P in (protoke protokealign) do copy /y "%BUILT%\%%P.exe" "%TOOLS%" >nul || exit /b 1

set "CARGO_TARGET_DIR=%CD%\portable\target"
cargo build --manifest-path portable\Cargo.toml --release --locked || exit /b 1
copy /y "%CARGO_TARGET_DIR%\release\protoke-render.exe" "%TOOLS%" >nul || exit /b 1

if defined PROTOKE_ONNX_LIBRARY (
  if not exist "%TOOLS%\..\lib" mkdir "%TOOLS%\..\lib"
  copy /y "%PROTOKE_ONNX_LIBRARY%" "%TOOLS%\..\lib\onnxruntime.dll" >nul || exit /b 1
) else if not exist "%TOOLS%\..\lib\onnxruntime.dll" (
  echo Lyrics cannot be recognised in this build. See windows\README.md for ONNX Runtime.
)

set "PROTOKE_TOOL=%TOOLS%\protoke.exe"
dotnet run --project windows\Protoke.Windows\Protoke.Windows.csproj --configuration Release -- %*
exit /b %errorlevel%

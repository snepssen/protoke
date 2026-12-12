@echo off
setlocal
cd /d "%~dp0.."
if not defined PROTOKE_BACKEND set "PROTOKE_BACKEND=%CD%"

where dotnet >nul 2>&1
if errorlevel 1 (
  echo Install the .NET 10 SDK to build the native Windows studio.
  exit /b 1
)

if not defined PROTOKE_PYTHON if exist ".venv\Scripts\python.exe" set "PROTOKE_PYTHON=%CD%\.venv\Scripts\python.exe"
if not defined PROTOKE_PYTHON (
  where py >nul 2>&1 && set "PROTOKE_PYTHON=py.exe"
)
if not defined PROTOKE_PYTHON (
  where python >nul 2>&1 && set "PROTOKE_PYTHON=python.exe"
)
if not defined PROTOKE_PYTHON (
  echo Python 3.10 or newer is required. Install it or set PROTOKE_PYTHON.
  exit /b 1
)

where cargo >nul 2>&1
if not errorlevel 1 if not defined PROTOKE_PORTABLE_RENDER (
  set "CARGO_TARGET_DIR=%CD%\portable\target"
  cargo build --manifest-path portable\Cargo.toml --release --locked
  if exist "portable\target\release\protoke-render.exe" set "PROTOKE_PORTABLE_RENDER=%CD%\portable\target\release\protoke-render.exe"
)

dotnet run --project windows\Protoke.Windows\Protoke.Windows.csproj --configuration Release -- %*
exit /b %errorlevel%

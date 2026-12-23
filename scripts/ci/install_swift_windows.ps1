# Installs the pinned Swift toolchain on a hosted Windows runner and passes its settings on.
$ErrorActionPreference = "Stop"
$version = "6.2.4"
$setup = "$env:RUNNER_TEMP\swift-$version.exe"
Invoke-WebRequest "https://download.swift.org/swift-$version-release/windows10/swift-$version-RELEASE/swift-$version-RELEASE-windows10.exe" -OutFile $setup
$signature = Get-AuthenticodeSignature $setup
if ($signature.Status -ne "Valid") { throw "The Swift installer is not signed: $($signature.StatusMessage)" }
Write-Host "Signed by $($signature.SignerCertificate.Subject)"
$done = Start-Process $setup -ArgumentList "/install", "/quiet", "/norestart" -Wait -PassThru
if ($done.ExitCode -notin 0, 3010) { throw "The Swift installer ended with $($done.ExitCode)." }
# The installer writes to the registry, which running programs do not see.
$known = $env:Path -split ";"
foreach ($scope in "Machine", "User") {
  [Environment]::GetEnvironmentVariable("Path", $scope) -split ";" | Where-Object { $_ -and $_ -notin $known } | ForEach-Object {
    Add-Content $env:GITHUB_PATH $_
    $env:Path = "$_;$env:Path"
  }
  $sdk = [Environment]::GetEnvironmentVariable("SDKROOT", $scope)
  if ($sdk) { Add-Content $env:GITHUB_ENV "SDKROOT=$sdk"; $env:SDKROOT = $sdk }
}
swift --version
if ($LASTEXITCODE -ne 0) { throw "Swift does not run." }

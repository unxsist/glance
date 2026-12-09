# Swift for Windows on a GitHub runner, installed as on a desk: winget's
# Swift.Toolchain, then the PATH entries and SDKROOT it set for the user
# handed to the steps that follow.
param([string]$Version = '6.4.3')
$ErrorActionPreference = 'Stop'
winget install --id Swift.Toolchain -e --version $Version --silent --disable-interactivity `
    --accept-package-agreements --accept-source-agreements
if ($LASTEXITCODE -ne 0) { throw "winget could not install Swift $Version (exit $LASTEXITCODE)" }
foreach ($scope in 'User', 'Machine') {
    $entries = [Environment]::GetEnvironmentVariable('Path', $scope) -split ';' | Where-Object { $_ -match '\\Swift\\' }
    foreach ($entry in $entries) { Add-Content -Path $env:GITHUB_PATH -Value $entry -Encoding utf8 }
    $sdk = [Environment]::GetEnvironmentVariable('SDKROOT', $scope)
    if ($sdk) { Add-Content -Path $env:GITHUB_ENV -Value "SDKROOT=$sdk" -Encoding utf8 }
}

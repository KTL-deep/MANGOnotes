param(
  [string]$OutFile = "$PSScriptRoot\mangonotes-release.jks",
  [string]$Alias = "mangonotes"
)
$ErrorActionPreference = 'Stop'
if (Test-Path $OutFile) {
  throw "Keystore already exists at $OutFile. Keep your existing key so Android updates install seamlessly over older versions!"
}
$keytool = Get-Command keytool -ErrorAction SilentlyContinue
if (!$keytool) {
  throw "JDK keytool not found in PATH. Install JDK 17+ or add JDK bin/ to PATH."
}
$storePass = Read-Host -Prompt "Enter keystore password (min 6 chars)"
if ($storePass.Length -lt 6) { throw "Password must be at least 6 characters." }

& keytool -genkeypair -v `
  -keystore $OutFile `
  -alias $Alias `
  -keyalg RSA `
  -keysize 2048 `
  -validity 10000 `
  -storepass $storePass `
  -keypass $storePass `
  -dname "CN=MANGOnotes, OU=Mobile, O=MANGOnotes, C=US"
if ($LASTEXITCODE -ne 0) { throw "keytool failed." }

$b64 = [Convert]::ToBase64String([IO.File]::ReadAllBytes($OutFile))
Write-Host ""
Write-Host "Keystore generated: $OutFile (DO NOT COMMIT THIS FILE!)" -ForegroundColor Green
Write-Host "Add these 4 GitHub Actions Secrets in Repository Settings -> Secrets and variables -> Actions:" -ForegroundColor Cyan
Write-Host "  ANDROID_KEYSTORE_BASE64   = (copied to clipboard below / printed)"
Write-Host "  ANDROID_KEYSTORE_PASSWORD = $storePass"
Write-Host "  ANDROID_KEY_ALIAS         = $Alias"
Write-Host "  ANDROID_KEY_PASSWORD      = $storePass"
Write-Host ""
Write-Host "Base64 value (first 64 chars): $($b64.Substring(0, [Math]::Min(64, $b64.Length)))..."
Set-Clipboard -Value $b64
Write-Host "Full ANDROID_KEYSTORE_BASE64 copied to clipboard." -ForegroundColor Yellow

param(
  [string]$OutFile = "$PSScriptRoot\mangonotes-release.jks",
  [string]$Alias = "mangonotes"
)
$ErrorActionPreference = 'Stop'
if (Test-Path $OutFile) {
  throw "Keystore already exists at $OutFile. Keep your existing key so Android updates install seamlessly over older versions!"
}

function Find-Keytool {
  $cmd = Get-Command keytool -ErrorAction SilentlyContinue
  if ($cmd) { return $cmd.Source }
  $roots = @(
    $env:JAVA_HOME,
    "C:\Program Files\Android\Android Studio\jbr",
    "C:\Program Files\Java",
    "C:\Program Files\Eclipse Adoptium",
    "C:\Program Files\Microsoft",
    "C:\Program Files\Zulu"
  ) | Where-Object { $_ -and (Test-Path $_) }
  foreach ($r in $roots) {
    $hit = Get-ChildItem -Path $r -Filter "keytool.exe" -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($hit) { return $hit.FullName }
  }
  return $null
}

$storePass = Read-Host -Prompt "Enter keystore password (min 6 chars)"
if ($storePass.Length -lt 6) { throw "Password must be at least 6 characters." }

$keytoolPath = Find-Keytool
if ($keytoolPath) {
  Write-Host "Using keytool: $keytoolPath" -ForegroundColor DarkGray
  & $keytoolPath -genkeypair -v `
    -storetype PKCS12 `
    -keystore $OutFile `
    -alias $Alias `
    -keyalg RSA `
    -keysize 2048 `
    -validity 10000 `
    -storepass $storePass `
    -keypass $storePass `
    -dname "CN=MANGOnotes, OU=Mobile, O=MANGOnotes, C=US"
  if ($LASTEXITCODE -ne 0) { throw "keytool failed." }
} else {
  Write-Host "JDK keytool not found; generating standard PKCS#12 Android release keystore via Windows Crypto API..." -ForegroundColor DarkGray
  $cert = New-SelfSignedCertificate `
    -Type CodeSigningCert `
    -Subject "CN=MANGOnotes, OU=Mobile, O=MANGOnotes, C=US" `
    -FriendlyName $Alias `
    -KeyAlgorithm RSA `
    -KeyLength 2048 `
    -HashAlgorithm SHA256 `
    -KeyExportPolicy Exportable `
    -CertStoreLocation "Cert:\CurrentUser\My" `
    -NotAfter (Get-Date).AddYears(27)
  try {
    $sec = ConvertTo-SecureString -String $storePass -AsPlainText -Force
    Export-PfxCertificate -Cert $cert -FilePath $OutFile -Password $sec | Out-Null
  } finally {
    Remove-Item -Path $cert.PSPath -Force -ErrorAction SilentlyContinue
  }
}

$b64 = [Convert]::ToBase64String([IO.File]::ReadAllBytes($OutFile))
Write-Host ""
Write-Host "Keystore generated: $OutFile (DO NOT COMMIT THIS FILE!)" -ForegroundColor Green
Write-Host "Add these 4 GitHub Actions Secrets in Repository Settings -> Secrets and variables -> Actions:" -ForegroundColor Cyan
Write-Host "  ANDROID_KEYSTORE_BASE64   = (copied to clipboard below)"
Write-Host "  ANDROID_KEYSTORE_PASSWORD = $storePass"
Write-Host "  ANDROID_KEY_ALIAS         = $Alias"
Write-Host "  ANDROID_KEY_PASSWORD      = $storePass"
Write-Host ""
Write-Host "Base64 value (first 64 chars): $($b64.Substring(0, [Math]::Min(64, $b64.Length)))..."
Set-Clipboard -Value $b64
Write-Host "Full ANDROID_KEYSTORE_BASE64 copied to clipboard." -ForegroundColor Yellow

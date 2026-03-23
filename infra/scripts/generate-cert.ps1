# generate-cert.ps1 - Generates a self-signed PFX certificate for App Gateway TLS termination
param(
    [Parameter(Mandatory = $false)]
    [string]$DnsName = "sbdemo-appgw",
    
    [Parameter(Mandatory = $false)]
    [string]$OutputPath = "$PSScriptRoot\..\..\appgw-cert.pfx",
    
    [Parameter(Mandatory = $false)]
    [string]$CertPassword = "DemoP@ss123!"
)

$cert = New-SelfSignedCertificate `
    -DnsName $DnsName `
    -CertStoreLocation "Cert:\CurrentUser\My" `
    -KeyLength 2048 `
    -KeyAlgorithm RSA `
    -HashAlgorithm SHA256 `
    -NotAfter (Get-Date).AddYears(1) `
    -KeyExportPolicy Exportable

$securePassword = ConvertTo-SecureString -String $CertPassword -Force -AsPlainText
Export-PfxCertificate -Cert $cert -FilePath $OutputPath -Password $securePassword | Out-Null

# Also export a .cer (public key only) for easy use with --cert flag
$cerPath = $OutputPath -replace '\.pfx$', '.cer'
Export-Certificate -Cert $cert -FilePath $cerPath | Out-Null

# Clean up from cert store
Remove-Item "Cert:\CurrentUser\My\$($cert.Thumbprint)" -ErrorAction SilentlyContinue

Write-Host "Certificate generated: $OutputPath"
Write-Host "Public key exported:   $cerPath"
Write-Host "Thumbprint: $($cert.Thumbprint)"

# Return values for the deploy script
@{
    PfxPath = (Resolve-Path $OutputPath).Path
    CerPath = (Resolve-Path $cerPath).Path
    Password = $CertPassword
    Thumbprint = $cert.Thumbprint
}

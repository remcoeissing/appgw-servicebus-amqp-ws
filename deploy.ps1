<#
.SYNOPSIS
    Deploys the Azure Service Bus behind Application Gateway demo environment.
.DESCRIPTION
    Orchestrates: prerequisite checks, self-signed cert generation, Bicep deployment,
    and prints connection info for the producer/consumer apps.
.PARAMETER ResourceGroupName
    Name of the Azure resource group (default: rg-sbdemo)
.PARAMETER Location
    Azure region (default: eastus2)
.PARAMETER ProjectName
    Project name prefix for resources (default: sbdemo)
.PARAMETER Destroy
    Tear down all resources by deleting the resource group
.EXAMPLE
    .\deploy.ps1
    .\deploy.ps1 -Destroy
#>
[CmdletBinding()]
param(
    [string]$ResourceGroupName = "rg-sbdemo",
    [string]$Location = "swedencentral",
    [string]$ProjectName = "sbdemo",
    [switch]$Destroy
)

$ErrorActionPreference = "Stop"

# ── Destroy mode ──
if ($Destroy) {
    Write-Host "`n⚠️  DESTROYING resource group '$ResourceGroupName'..." -ForegroundColor Red
    Write-Host "This will delete ALL resources including Service Bus Premium (~`$668/mo)." -ForegroundColor Yellow
    $confirm = Read-Host "Type 'yes' to confirm"
    if ($confirm -ne 'yes') {
        Write-Host "Aborted." -ForegroundColor Yellow
        exit 0
    }
    az group delete --name $ResourceGroupName --yes --no-wait
    Write-Host "✅ Resource group deletion initiated (async). Check Azure portal for status." -ForegroundColor Green

    # Clean up the self-signed certificate files
    $pfxFile = "$PSScriptRoot\appgw-cert.pfx"
    if (Test-Path $pfxFile) {
        # Remove certificate from the certificate stores before deleting the file
        $cert = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2($pfxFile, "DemoP@ss123!")
        foreach ($storeName in @("My", "Root")) {
            $store = New-Object System.Security.Cryptography.X509Certificates.X509Store($storeName, "CurrentUser")
            $store.Open("ReadWrite")
            $store.Remove($cert)
            $store.Close()
        }
        Write-Host "✅ Certificate removed from Personal and Root stores." -ForegroundColor Green

        Remove-Item $pfxFile -Force
        Write-Host "✅ Certificate file '$pfxFile' deleted." -ForegroundColor Green
    }

    exit 0
}

# ── Prerequisites ──
Write-Host "`n🔍 Checking prerequisites..." -ForegroundColor Cyan

# Check Azure CLI
if (-not (Get-Command az -ErrorAction SilentlyContinue)) {
    Write-Error "Azure CLI not found. Install from https://aka.ms/install-azure-cli"
}
Write-Host "  ✅ Azure CLI $(az version --query '\"azure-cli\"' -o tsv)"

# Check Bicep
$bicepVersion = az bicep version 2>&1
if ($LASTEXITCODE -ne 0) {
    Write-Host "  ⏳ Installing Bicep CLI..." -ForegroundColor Yellow
    az bicep install
}
Write-Host "  ✅ Bicep CLI installed"

# Check .NET SDK
if (-not (Get-Command dotnet -ErrorAction SilentlyContinue)) {
    Write-Error ".NET SDK not found. Install from https://dot.net"
}
$dotnetVersion = dotnet --version
Write-Host "  ✅ .NET SDK $dotnetVersion"

# Check logged in
$account = az account show 2>&1
if ($LASTEXITCODE -ne 0) {
    Write-Error "Not logged into Azure. Run 'az login' first."
}
$subscriptionName = ($account | ConvertFrom-Json).name
Write-Host "  ✅ Logged in to subscription: $subscriptionName"

# ── Generate self-signed certificate ──
Write-Host "`n🔐 Generating self-signed certificate..." -ForegroundColor Cyan
$certPassword = "DemoP@ss123!"
$certResult = & "$PSScriptRoot\infra\scripts\generate-cert.ps1" `
    -DnsName "$ProjectName-appgw-remco.$Location.cloudapp.azure.com" `
    -OutputPath "$PSScriptRoot\appgw-cert.pfx" `
    -CertPassword $certPassword

$pfxPath = $certResult.PfxPath
Write-Host "  ✅ Certificate: $pfxPath"

# Convert PFX to base64 for Bicep
$certBase64 = [Convert]::ToBase64String([IO.File]::ReadAllBytes($pfxPath))

# ── Create resource group ──
Write-Host "`n📦 Creating resource group '$ResourceGroupName' in '$Location'..." -ForegroundColor Cyan
az group create --name $ResourceGroupName --location $Location --output none
Write-Host "  ✅ Resource group ready"

# ── Deploy Bicep ──
Write-Host "`n🚀 Deploying infrastructure (this takes 15-20 minutes)..." -ForegroundColor Cyan
Write-Host "   ⚠️  Service Bus Premium costs ~`$668/month. Run '.\deploy.ps1 -Destroy' when done!" -ForegroundColor Yellow

$deployment = az deployment group create `
    --resource-group $ResourceGroupName `
    --template-file "$PSScriptRoot\infra\main.bicep" `
    --parameters projectName=$ProjectName `
                 sslCertificateData=$certBase64 `
                 sslCertificatePassword=$certPassword `
    --output json | ConvertFrom-Json

if ($LASTEXITCODE -ne 0) {
    Write-Error "Deployment failed. Check the Azure portal for details."
}

# ── Extract outputs ──
$outputs = $deployment.properties.outputs
$appGwIp = $outputs.appGatewayPublicIp.value
$appGwFqdn = $outputs.appGatewayFqdn.value
$sbNamespace = $outputs.serviceBusFqdn.value
$sbNamespaceId = $outputs.serviceBusNamespaceId.value
$queueName = $outputs.queueName.value
$identityClientId = $outputs.managedIdentityClientId.value

# ── Print results ──
Write-Host ""
Write-Host (("=" * 60)) -ForegroundColor Green
Write-Host "✅ DEPLOYMENT COMPLETE" -ForegroundColor Green
Write-Host (("=" * 60)) -ForegroundColor Green
Write-Host ""
Write-Host "Application Gateway IP:    $appGwIp"
Write-Host "Application Gateway FQDN:  $appGwFqdn"
Write-Host "Service Bus Namespace:     $sbNamespace"
Write-Host "Service Bus Resource ID:   $sbNamespaceId"
Write-Host "Queue Name:                $queueName"
Write-Host "Managed Identity Client:   $identityClientId"
Write-Host ""
Write-Host "── Run the Producer (native AMQP via L4 proxy) ──" -ForegroundColor Cyan
Write-Host "  cd src\Producer"
Write-Host "  dotnet run -- --gateway $appGwFqdn --namespace $sbNamespace --transport amqp --count 5"
Write-Host ""
Write-Host "── Run the Producer (WebSockets via L7 proxy) ──" -ForegroundColor Cyan
Write-Host "  cd src\Producer"
Write-Host "  dotnet run -- --gateway $appGwFqdn --namespace $sbNamespace --transport websocket --count 5"
Write-Host ""
Write-Host "── Run the Consumer ──" -ForegroundColor Cyan
Write-Host "  cd src\Consumer"
Write-Host "  dotnet run -- --gateway $appGwFqdn --namespace $sbNamespace --transport amqp"
Write-Host ""
Write-Host "── Tear Down ──" -ForegroundColor Red
Write-Host "  .\deploy.ps1 -Destroy"
Write-Host ""
Write-Host "⚠️  Remember: Service Bus Premium costs ~`$668/month!" -ForegroundColor Yellow

# Clean up PFX file
#Remove-Item $pfxPath -ErrorAction SilentlyContinue
$cert = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2($pfxPath, $certPassword)
foreach ($storeName in @("My", "Root")) {
    $store = New-Object System.Security.Cryptography.X509Certificates.X509Store($storeName, "CurrentUser")
    $store.Open("ReadWrite")
    $store.Add($cert)
    $store.Close()
}
Write-Host ""
Write-Host "Certificate imported into CurrentUser\Personal and CurrentUser\Trusted Root Certification Authorities." -ForegroundColor Green
#Write-Host "Certificate file cleaned up." -ForegroundColor DarkGray

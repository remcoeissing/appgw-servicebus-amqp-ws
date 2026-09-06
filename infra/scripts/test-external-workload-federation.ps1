<#
.SYNOPSIS
    Smoke-tests the external-tenant Service Bus producer and consumer samples.
.DESCRIPTION
    Builds both external projects, sends messages through the Application Gateway,
    and runs the external consumer for a bounded interval.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$Gateway,

    [Parameter(Mandatory = $true)]
    [string]$Namespace,

    [Parameter(Mandatory = $true)]
    [string]$TenantId,

    [Parameter(Mandatory = $true)]
    [string]$ProducerClientId,

    [Parameter(Mandatory = $true)]
    [string]$ConsumerClientId,

    [Parameter(Mandatory = $true)]
    [string]$ProducerFederatedTokenFile,

    [Parameter(Mandatory = $true)]
    [string]$ConsumerFederatedTokenFile,

    [string]$Queue = "demo-queue",

    [ValidateSet("amqp", "websocket")]
    [string]$Transport = "amqp",

    [int]$Count = 1,

    [int]$ReceiveSeconds = 20
)

$ErrorActionPreference = "Stop"

if (-not (Test-Path $ProducerFederatedTokenFile)) {
    throw "Producer federated token file was not found: $ProducerFederatedTokenFile"
}

if (-not (Test-Path $ConsumerFederatedTokenFile)) {
    throw "Consumer federated token file was not found: $ConsumerFederatedTokenFile"
}

$repoRoot = Resolve-Path (Join-Path $PSScriptRoot "..\..")
$producerProject = Join-Path $repoRoot "src\ExternalProducer\ExternalProducer.csproj"
$consumerProject = Join-Path $repoRoot "src\ExternalConsumer\ExternalConsumer.csproj"

Write-Host "Building external workload projects..." -ForegroundColor Cyan
dotnet build $producerProject
if ($LASTEXITCODE -ne 0) { throw "ExternalProducer build failed." }

dotnet build $consumerProject
if ($LASTEXITCODE -ne 0) { throw "ExternalConsumer build failed." }

Write-Host "Sending $Count message(s) through Application Gateway..." -ForegroundColor Cyan
dotnet run --project $producerProject -- `
    --gateway $Gateway `
    --namespace $Namespace `
    --queue $Queue `
    --transport $Transport `
    --count $Count `
    --tenant-id $TenantId `
    --client-id $ProducerClientId `
    --federated-token-file $ProducerFederatedTokenFile
if ($LASTEXITCODE -ne 0) { throw "ExternalProducer send failed." }

Write-Host "Starting consumer for $ReceiveSeconds second(s)..." -ForegroundColor Cyan
$consumerArgs = @(
    "run", "--project", $consumerProject, "--",
    "--gateway", $Gateway,
    "--namespace", $Namespace,
    "--queue", $Queue,
    "--transport", $Transport,
    "--tenant-id", $TenantId,
    "--client-id", $ConsumerClientId,
    "--federated-token-file", $ConsumerFederatedTokenFile
)

$consumerProcess = Start-Process -FilePath "dotnet" -ArgumentList $consumerArgs -NoNewWindow -PassThru
try {
    if (-not $consumerProcess.WaitForExit($ReceiveSeconds * 1000)) {
        Write-Host "Stopping consumer after bounded receive window..." -ForegroundColor Yellow
        $consumerProcess.Kill($true)
        $consumerProcess.WaitForExit()
    }

    if ($consumerProcess.ExitCode -ne 0 -and $consumerProcess.ExitCode -ne $null) {
        throw "ExternalConsumer exited with code $($consumerProcess.ExitCode)."
    }
}
finally {
    if (-not $consumerProcess.HasExited) {
        $consumerProcess.Kill($true)
    }
}

Write-Host "External workload federation smoke test completed." -ForegroundColor Green

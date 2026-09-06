<#
.SYNOPSIS
    Sets up external-tenant Microsoft Entra workload federation for the external
    Service Bus producer and consumer samples.
.DESCRIPTION
    Creates or reuses two app registrations in an external tenant, adds
    federated identity credentials, ensures service principals exist in the
    resource tenant, and assigns least-privilege Service Bus RBAC roles at the
    namespace scope.
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [Parameter(Mandatory = $true)]
    [string]$ExternalTenantId,

    [Parameter(Mandatory = $true)]
    [string]$ResourceTenantId,

    [Parameter(Mandatory = $true)]
    [string]$SubscriptionId,

    [Parameter(Mandatory = $true, ParameterSetName = "ById")]
    [string]$ServiceBusNamespaceId,

    [Parameter(Mandatory = $true, ParameterSetName = "ByName")]
    [string]$ResourceGroupName,

    [Parameter(Mandatory = $true, ParameterSetName = "ByName")]
    [string]$ServiceBusNamespaceName,

    [string]$ProducerAppName = "external-servicebus-producer",

    [string]$ConsumerAppName = "external-servicebus-consumer",

    [Parameter(Mandatory = $true)]
    [string]$Issuer,

    [Parameter(Mandatory = $true)]
    [string]$ProducerSubject,

    [Parameter(Mandatory = $true)]
    [string]$ConsumerSubject,

    [string]$Audience = "api://AzureADTokenExchange"
)

$ErrorActionPreference = "Stop"

$senderRoleName = "Azure Service Bus Data Sender"
$receiverRoleName = "Azure Service Bus Data Receiver"

function Invoke-AzJson {
    param(
        [Parameter(Mandatory = $true)]
        [string[]]$Arguments,

        [switch]$AllowEmpty
    )

    $output = & az @Arguments --output json 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "az $($Arguments -join ' ') failed: $output"
    }

    if ([string]::IsNullOrWhiteSpace($output)) {
        if ($AllowEmpty) {
            return $null
        }

        throw "az $($Arguments -join ' ') returned no JSON output."
    }

    return $output | ConvertFrom-Json
}

function Invoke-AzNone {
    param(
        [Parameter(Mandatory = $true)]
        [string[]]$Arguments
    )

    $output = & az @Arguments --output none 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "az $($Arguments -join ' ') failed: $output"
    }
}

function Set-AzTenantContext {
    param(
        [Parameter(Mandatory = $true)]
        [string]$TenantId,

        [string]$Subscription
    )

    Write-Host "Selecting tenant $TenantId..."
    if ($Subscription) {
        Invoke-AzNone -Arguments @("account", "set", "--subscription", $Subscription)
    }
    else {
        $accounts = Invoke-AzJson -Arguments @("account", "list", "--all", "--query", "[?tenantId=='$TenantId']")
        if (-not $accounts -or $accounts.Count -eq 0) {
            Write-Host "No cached Azure CLI account found for tenant $TenantId. Starting tenant login..."
            Invoke-AzNone -Arguments @("login", "--tenant", $TenantId, "--allow-no-subscriptions")
        }

        $account = Invoke-AzJson -Arguments @("account", "list", "--all", "--query", "[?tenantId=='$TenantId'] | [0]")
        if (-not $account) {
            throw "Unable to select tenant $TenantId. Run 'az login --tenant $TenantId --allow-no-subscriptions' and retry."
        }

        Invoke-AzNone -Arguments @("account", "set", "--subscription", $account.id)
    }
}

function Get-ServiceBusNamespaceScope {
    if ($PSCmdlet.ParameterSetName -eq "ById") {
        return $ServiceBusNamespaceId
    }

    Set-AzTenantContext -TenantId $ResourceTenantId -Subscription $SubscriptionId
    $namespace = Invoke-AzJson -Arguments @(
        "servicebus", "namespace", "show",
        "--resource-group", $ResourceGroupName,
        "--name", $ServiceBusNamespaceName
    )

    return $namespace.id
}

function Get-OrCreate-AppRegistration {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string]$DisplayName
    )

    $apps = Invoke-AzJson -Arguments @("ad", "app", "list", "--display-name", $DisplayName)
    $app = @($apps)[0]
    if ($app) {
        Write-Host "Reusing app registration '$DisplayName' ($($app.appId))."
        return $app
    }

    if (-not $PSCmdlet.ShouldProcess("external tenant $ExternalTenantId", "Create app registration '$DisplayName'")) {
        return [pscustomobject]@{
            appId = "<created-client-id-for-$DisplayName>"
            id = "<created-object-id-for-$DisplayName>"
            displayName = $DisplayName
        }
    }

    Write-Host "Creating app registration '$DisplayName'..."
    return Invoke-AzJson -Arguments @(
        "ad", "app", "create",
        "--display-name", $DisplayName,
        "--sign-in-audience", "AzureADMultipleOrgs"
    )
}

function Set-FederatedCredential {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [object]$App,

        [Parameter(Mandatory = $true)]
        [string]$Name,

        [Parameter(Mandatory = $true)]
        [string]$Subject
    )

    $existing = Invoke-AzJson -Arguments @("ad", "app", "federated-credential", "list", "--id", $App.id)
    $credential = @($existing | Where-Object { $_.name -eq $Name })[0]
    if ($credential) {
        Write-Host "Reusing federated credential '$Name' on '$($App.displayName)'."
        return
    }

    if (-not $PSCmdlet.ShouldProcess($App.displayName, "Create federated credential '$Name'")) {
        Write-Host "Would create federated credential '$Name' with subject '$Subject'."
        return
    }

    $credentialDefinition = [pscustomobject]@{
        name = $Name
        issuer = $Issuer
        subject = $Subject
        audiences = @($Audience)
        description = "External Service Bus sample workload federation"
    }

    $tempFile = New-TemporaryFile
    try {
        $credentialDefinition | ConvertTo-Json -Depth 5 | Set-Content -Path $tempFile -Encoding utf8
        Invoke-AzNone -Arguments @(
            "ad", "app", "federated-credential", "create",
            "--id", $App.id,
            "--parameters", $tempFile.FullName
        )
        Write-Host "Created federated credential '$Name' on '$($App.displayName)'."
    }
    finally {
        Remove-Item $tempFile -Force -ErrorAction SilentlyContinue
    }
}

function Set-ServicePrincipal {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string]$AppId
    )

    $servicePrincipal = Invoke-AzJson -Arguments @("ad", "sp", "list", "--filter", "appId eq '$AppId'", "--query", "[0]") -AllowEmpty
    if ($servicePrincipal) {
        Write-Host "Reusing service principal for app $AppId ($($servicePrincipal.id))."
        return $servicePrincipal
    }

    if (-not $PSCmdlet.ShouldProcess("resource tenant $ResourceTenantId", "Create service principal for app $AppId")) {
        return [pscustomobject]@{
            appId = $AppId
            id = "<created-service-principal-object-id-for-$AppId>"
        }
    }

    Write-Host "Creating service principal for app $AppId in resource tenant..."
    return Invoke-AzJson -Arguments @("ad", "sp", "create", "--id", $AppId)
}

function Set-RoleAssignment {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string]$PrincipalObjectId,

        [Parameter(Mandatory = $true)]
        [string]$RoleName,

        [Parameter(Mandatory = $true)]
        [string]$Scope
    )

    $existing = Invoke-AzJson -Arguments @(
        "role", "assignment", "list",
        "--assignee-object-id", $PrincipalObjectId,
        "--scope", $Scope,
        "--query", "[?roleDefinitionName=='$RoleName'] | [0]"
    ) -AllowEmpty

    if ($existing) {
        Write-Host "Reusing role assignment '$RoleName' for principal $PrincipalObjectId."
        return
    }

    if (-not $PSCmdlet.ShouldProcess($Scope, "Assign '$RoleName' to principal $PrincipalObjectId")) {
        Write-Host "Would assign '$RoleName' to principal $PrincipalObjectId at $Scope."
        return
    }

    Invoke-AzNone -Arguments @(
        "role", "assignment", "create",
        "--assignee-object-id", $PrincipalObjectId,
        "--assignee-principal-type", "ServicePrincipal",
        "--role", $RoleName,
        "--scope", $Scope
    )
    Write-Host "Assigned '$RoleName' to principal $PrincipalObjectId."
}

Write-Host "Resolving Service Bus namespace scope..."
$namespaceScope = Get-ServiceBusNamespaceScope
Write-Host "Service Bus namespace scope: $namespaceScope"

Set-AzTenantContext -TenantId $ExternalTenantId
$producerApp = Get-OrCreate-AppRegistration -DisplayName $ProducerAppName
$consumerApp = Get-OrCreate-AppRegistration -DisplayName $ConsumerAppName

Set-FederatedCredential -App $producerApp -Name "external-producer" -Subject $ProducerSubject
Set-FederatedCredential -App $consumerApp -Name "external-consumer" -Subject $ConsumerSubject

Set-AzTenantContext -TenantId $ResourceTenantId -Subscription $SubscriptionId
$producerSp = Set-ServicePrincipal -AppId $producerApp.appId
$consumerSp = Set-ServicePrincipal -AppId $consumerApp.appId

Set-RoleAssignment -PrincipalObjectId $producerSp.id -RoleName $senderRoleName -Scope $namespaceScope
Set-RoleAssignment -PrincipalObjectId $consumerSp.id -RoleName $receiverRoleName -Scope $namespaceScope

Write-Host ""
Write-Host "External workload federation setup complete."
Write-Host ""
Write-Host "Producer client ID: $($producerApp.appId)"
Write-Host "Consumer client ID: $($consumerApp.appId)"
Write-Host "External tenant ID: $ExternalTenantId"
Write-Host "Audience: $Audience"
Write-Host ""
Write-Host "Run ExternalProducer:"
Write-Host "  dotnet run --project src\ExternalProducer -- --gateway <appgw-fqdn> --namespace <servicebus-fqdn> --tenant-id $ExternalTenantId --client-id $($producerApp.appId) --federated-token-file <token-file> --transport amqp --count 5"
Write-Host ""
Write-Host "Run ExternalConsumer:"
Write-Host "  dotnet run --project src\ExternalConsumer -- --gateway <appgw-fqdn> --namespace <servicebus-fqdn> --tenant-id $ExternalTenantId --client-id $($consumerApp.appId) --federated-token-file <token-file> --transport amqp"

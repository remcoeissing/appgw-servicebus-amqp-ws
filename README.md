# Azure Service Bus behind Application Gateway

A demo project showing how to route Azure Service Bus traffic through an Azure Application Gateway using two protocol paths:
- **Native AMQP (port 5671)** via App Gateway's Layer 4 TCP/TLS proxy
- **AMQP-over-WebSockets (port 443)** via App Gateway's Layer 7 HTTPS proxy

## Architecture

```
                    ┌──────────────────────────────────────┐
                    │      Application Gateway v2          │
Producer ──────────►│  Port 443  (L7 HTTPS/WebSocket)      │──────► Service Bus Premium
  (.NET 10)         │  Port 5671 (L4 TCP/TLS proxy)        │        (Private Endpoint)
                    └──────────────────────────────────────┘            │
                                                                        ▼
Consumer ◄─────────────────────────────────────────────────────── demo-queue
  (.NET 10)
```

## ⚠️ Cost Warning

This demo deploys **Service Bus Premium** (~$668/month) and **Application Gateway v2**. Run `.\deploy.ps1 -Destroy` immediately when you're done testing.

## Prerequisites

- Azure CLI (2.50+)
- .NET 10 SDK
- Azure subscription with permissions to create resources
- PowerShell 7+

## Quick Start

```powershell
# Deploy infrastructure
.\deploy.ps1

# Send messages via native AMQP (L4 TCP/TLS proxy on port 5671)
cd src\Producer
dotnet run -- --gateway <appgw-fqdn> --namespace <sb-fqdn> --transport amqp --count 5

# Send messages via WebSockets (L7 HTTPS proxy on port 443)
dotnet run -- --gateway <appgw-fqdn> --namespace <sb-fqdn> --transport websocket --count 5

# Receive messages
cd ..\Consumer
dotnet run -- --gateway <appgw-fqdn> --namespace <sb-fqdn> --transport amqp

# Tear down when done
.\deploy.ps1 -Destroy
```

## External Tenant Workload Federation

The repository also includes cloned producer and consumer apps for workloads that live in a separate Microsoft Entra tenant. These apps still send Service Bus traffic through the Application Gateway, but authenticate with external-tenant workload identity federation.

The setup uses two external app registrations:

| App | Service Bus role | Scope |
|-----|------------------|-------|
| ExternalProducer | Azure Service Bus Data Sender | Service Bus namespace |
| ExternalConsumer | Azure Service Bus Data Receiver | Service Bus namespace |

### Tenant and Identity Model

- **Resource tenant**: The tenant that owns the Azure subscription, Application Gateway, and Service Bus namespace.
- **External tenant**: The tenant that owns the external workload app registrations.
- **Federated issuer and subject**: The OIDC token issuer and subject for the workload runtime. Microsoft Entra ID exchanges that token for an access token using the configured federated identity credential.
- **Authorization**: The resource tenant contains service principals for the external apps and grants Service Bus RBAC to those service principal object IDs.

### Prerequisites

- The base infrastructure has been deployed with `.\deploy.ps1`.
- Azure CLI is logged in and can access both tenants.
- External tenant permissions to create app registrations and federated credentials, such as Application Administrator or Cloud Application Administrator.
- Resource tenant/subscription permissions to create service principals if missing and assign RBAC roles, such as User Access Administrator or Owner.
- The workload runtime can provide an OIDC token file compatible with Entra workload identity federation.

### Setup Script

Run the setup script with the external tenant ID, resource tenant/subscription, Service Bus namespace resource ID, and the workload issuer/subject values:

```powershell
.\infra\scripts\setup-external-workload-federation.ps1 `
  -ExternalTenantId <external-tenant-id> `
  -ResourceTenantId <resource-tenant-id> `
  -SubscriptionId <subscription-id> `
  -ServiceBusNamespaceId <service-bus-namespace-resource-id> `
  -Issuer <oidc-issuer-url> `
  -ProducerSubject <producer-subject> `
  -ConsumerSubject <consumer-subject>
```

By default, the federated credential audience is `api://AzureADTokenExchange`. Use `-WhatIf` to preview create/assign operations where the script can model them.

The script outputs the producer and consumer client IDs used by the cloned apps.

### Run the External Apps

Native AMQP through the L4 Application Gateway listener:

```powershell
dotnet run --project src\ExternalProducer -- `
  --gateway <appgw-fqdn> `
  --namespace <sb-fqdn> `
  --tenant-id <external-tenant-id> `
  --client-id <producer-client-id> `
  --federated-token-file <producer-token-file> `
  --transport amqp `
  --count 5

dotnet run --project src\ExternalConsumer -- `
  --gateway <appgw-fqdn> `
  --namespace <sb-fqdn> `
  --tenant-id <external-tenant-id> `
  --client-id <consumer-client-id> `
  --federated-token-file <consumer-token-file> `
  --transport amqp
```

Use `--transport websocket` for AMQP-over-WebSockets through the L7 HTTPS listener.

The external apps use `DefaultAzureCredential` configured with the selected tenant and client ID. When running under workload federation, the same values can also come from `AZURE_TENANT_ID`, `AZURE_CLIENT_ID`, and `AZURE_FEDERATED_TOKEN_FILE`.

For a portal-first setup path, see [docs/manual-entra-workload-federation.md](docs/manual-entra-workload-federation.md).

### Smoke Test Helper

After setup, run a bounded local smoke test:

```powershell
.\infra\scripts\test-external-workload-federation.ps1 `
  -Gateway <appgw-fqdn> `
  -Namespace <sb-fqdn> `
  -TenantId <external-tenant-id> `
  -ProducerClientId <producer-client-id> `
  -ConsumerClientId <consumer-client-id> `
  -ProducerFederatedTokenFile <producer-token-file> `
  -ConsumerFederatedTokenFile <consumer-token-file> `
  -Transport amqp
```

## How It Works

### Dual-Protocol App Gateway

The Application Gateway is configured with two listener paths on the same instance:

| Path | Port | Protocol | App Gateway Feature | Use Case |
|------|------|----------|-------------------|----------|
| Native AMQP | 5671 | TLS | L4 TCP/TLS Proxy | Best performance, direct AMQP |
| AMQP-over-WebSockets | 443 | HTTPS | L7 HTTP/WebSocket | Works through HTTP-only firewalls |

### Key Configuration

- **Service Bus Premium** is required for VNet integration and Private Endpoints
- **`CustomEndpointAddress`** on `ServiceBusClient` routes traffic through App Gateway while authenticating to Service Bus
- **Self-signed certificate** is generated during deployment for App Gateway TLS termination
- **Managed Identity** (`DefaultAzureCredential`) handles Service Bus authentication
- **Health probe** uses `/$namespaceinfo` endpoint for L7 path; TCP probe for L4 path

### TLS Certificates

The deployment generates a self-signed certificate for demo purposes. For production:
- Use Azure Key Vault integration for certificate management
- Use certificates from a trusted CA

#### Self-Signed Certificate Handling

Both the Producer and Consumer bypass TLS certificate validation via `ServicePointManager.ServerCertificateValidationCallback` so the self-signed certificate on the Application Gateway is accepted automatically. No extra flags are needed — just run the apps as shown above.

> **Warning:** This disables certificate validation for all connections in the process. Do **not** use this approach in production.

## Project Structure

```
├── infra/
│   ├── main.bicep              # Orchestrator
│   ├── main.bicepparam         # Parameters
│   └── modules/
│       ├── vnet.bicep          # VNet + subnets
│       ├── servicebus.bicep    # Service Bus Premium + Private Endpoint
│       ├── appgateway.bicep    # App Gateway (L4 + L7)
│       └── identity.bicep      # Managed Identity + RBAC
├── src/
│   ├── Producer/               # Sends messages via App Gateway
│   ├── Consumer/               # Receives messages via App Gateway
│   ├── ExternalProducer/       # External-tenant workload federation producer
│   └── ExternalConsumer/       # External-tenant workload federation consumer
├── deploy.ps1                  # One-click deploy & destroy
└── README.md
```

## References

- [App Gateway TCP/TLS Proxy Overview](https://learn.microsoft.com/en-us/azure/application-gateway/tcp-tls-proxy-overview)
- [App Gateway WebSocket Support](https://learn.microsoft.com/en-us/azure/application-gateway/application-gateway-websocket)
- [Service Bus AMQP-over-WebSockets](https://learn.microsoft.com/en-us/azure/service-bus-messaging/service-bus-amqp-protocol-guide)
- [ServiceBusClient CustomEndpointAddress](https://github.com/Azure/azure-sdk-for-net/blob/main/sdk/servicebus/Azure.Messaging.ServiceBus/samples/Sample13_AdvancedConfiguration.md)

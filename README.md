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
│   └── Consumer/               # Receives messages via App Gateway
├── deploy.ps1                  # One-click deploy & destroy
└── README.md
```

## References

- [App Gateway TCP/TLS Proxy Overview](https://learn.microsoft.com/en-us/azure/application-gateway/tcp-tls-proxy-overview)
- [App Gateway WebSocket Support](https://learn.microsoft.com/en-us/azure/application-gateway/application-gateway-websocket)
- [Service Bus AMQP-over-WebSockets](https://learn.microsoft.com/en-us/azure/service-bus-messaging/service-bus-amqp-protocol-guide)
- [ServiceBusClient CustomEndpointAddress](https://github.com/Azure/azure-sdk-for-net/blob/main/sdk/servicebus/Azure.Messaging.ServiceBus/samples/Sample13_AdvancedConfiguration.md)

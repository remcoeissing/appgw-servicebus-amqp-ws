# Copilot Instructions for appgateway-servicebus

## Architecture

This is a demo project routing Azure Service Bus traffic through Azure Application Gateway using two protocol paths:

- **L4 TCP/TLS proxy (port 5671)**: Native AMQP — App Gateway terminates TLS and opens a new TCP connection to Service Bus on port 5671
- **L7 HTTPS proxy (port 443)**: AMQP-over-WebSockets — App Gateway proxies wss:// traffic to Service Bus on port 443

Service Bus Premium with Private Endpoint sits in a VNet. App Gateway is the only public entry point.

## Build & Run

```powershell
# Deploy all infrastructure
.\deploy.ps1

# Tear down (IMPORTANT — SB Premium costs ~$668/mo)
.\deploy.ps1 -Destroy

# Producer
cd src\Producer
dotnet run -- --gateway <fqdn> --namespace <ns> --transport amqp --count 5

# Consumer
cd src\Consumer
dotnet run -- --gateway <fqdn> --namespace <ns> --transport amqp
```

## Key Conventions

- **Bicep modules** are in `infra/modules/`, orchestrated by `infra/main.bicep`
- **`CustomEndpointAddress`** is how the SDK routes through App Gateway while authenticating to the real Service Bus namespace
- Transport flag `--transport amqp|websocket` switches between L4 (5671) and L7 (443) paths
- Auth uses `DefaultAzureCredential` (Managed Identity in Azure, local dev creds locally)
- Self-signed cert is for demo only — production should use Key Vault + trusted CA
- Health probe for L7 uses `/$namespaceinfo`; L4 uses TCP probe on 5671

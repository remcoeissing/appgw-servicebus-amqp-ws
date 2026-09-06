// ---------------------------------------------------------------------------
// ExternalProducer - sends messages to Azure Service Bus via an Application
//                    Gateway using external-tenant workload federation.
// ---------------------------------------------------------------------------

using Azure.Core;
using Azure.Identity;
using Azure.Messaging.ServiceBus;

string? gateway = null;
string? ns = null;
string queue = "demo-queue";
string transport = "amqp";
string? tenantId = Environment.GetEnvironmentVariable("AZURE_TENANT_ID");
string? clientId = Environment.GetEnvironmentVariable("AZURE_CLIENT_ID");
string? clientSecret = Environment.GetEnvironmentVariable("AZURE_CLIENT_SECRET");
string? federatedTokenFile = Environment.GetEnvironmentVariable("AZURE_FEDERATED_TOKEN_FILE");
int count = 10;

for (int a = 0; a < args.Length; a++)
{
    switch (args[a])
    {
        case "--gateway" when a + 1 < args.Length:
            gateway = args[++a];
            break;
        case "--namespace" when a + 1 < args.Length:
            ns = args[++a];
            break;
        case "--queue" when a + 1 < args.Length:
            queue = args[++a];
            break;
        case "--transport" when a + 1 < args.Length:
            transport = args[++a].ToLowerInvariant();
            break;
        case "--count" when a + 1 < args.Length:
            count = int.Parse(args[++a]);
            break;
        case "--tenant-id" when a + 1 < args.Length:
            tenantId = args[++a];
            break;
        case "--client-id" when a + 1 < args.Length:
            clientId = args[++a];
            break;
        case "--client-secret" when a + 1 < args.Length:
            clientSecret = args[++a];
            break;
        case "--federated-token-file" when a + 1 < args.Length:
            federatedTokenFile = args[++a];
            break;
    }
}

if (string.IsNullOrWhiteSpace(gateway) || string.IsNullOrWhiteSpace(ns))
{
    Console.Error.WriteLine("Usage: ExternalProducer --gateway <ip-or-fqdn> --namespace <sb-namespace-fqdn> [--queue <name>] [--transport amqp|websocket] [--count <n>] --tenant-id <external-tenant-id> --client-id <app-client-id> [--client-secret <app-client-secret>] [--federated-token-file <path>]");

    return 1;
}

if (transport is not ("amqp" or "websocket"))
{
    Console.Error.WriteLine("Error: --transport must be 'amqp' or 'websocket'.");
    return 1;
}

if (string.IsNullOrWhiteSpace(tenantId))
{
    Console.Error.WriteLine("Error: provide --tenant-id or set AZURE_TENANT_ID.");
    return 1;
}

if (string.IsNullOrWhiteSpace(clientId))
{
    Console.Error.WriteLine("Error: provide --client-id or set AZURE_CLIENT_ID.");
    return 1;
}

if (!string.IsNullOrWhiteSpace(federatedTokenFile) && !File.Exists(federatedTokenFile))
{
    Console.Error.WriteLine($"Error: federated token file was not found: {federatedTokenFile}");
    return 1;
}

ConfigureWorkloadIdentityEnvironment(tenantId, clientId, federatedTokenFile);

Console.WriteLine("=== External Tenant Service Bus Producer ===");
Console.WriteLine($"  Gateway              : {gateway}");
Console.WriteLine($"  Namespace            : {ns}");
Console.WriteLine($"  Queue                : {queue}");
Console.WriteLine($"  Transport            : {transport}");
Console.WriteLine($"  Count                : {count}");
Console.WriteLine($"  Tenant ID            : {tenantId}");
Console.WriteLine($"  Client ID            : {clientId}");
Console.WriteLine($"  Client Secret        : {(string.IsNullOrWhiteSpace(clientSecret) ? "<not set>" : "<set>")}");
Console.WriteLine($"  Federated token file : {(string.IsNullOrWhiteSpace(federatedTokenFile) ? "<not set>" : federatedTokenFile)}");
Console.WriteLine();

var options = new ServiceBusClientOptions();
if (transport == "websocket")
{
    options.TransportType = ServiceBusTransportType.AmqpWebSockets;
    options.CustomEndpointAddress = new Uri($"https://{gateway}");
}
else
{
    options.TransportType = ServiceBusTransportType.AmqpTcp;
    options.CustomEndpointAddress = new Uri($"amqps://{gateway}:5671");
}

TokenCredential credential = CreateCredential(tenantId, clientId, clientSecret);
await using var client = new ServiceBusClient(ns, credential, options);
await using var sender = client.CreateSender(queue);

Console.WriteLine($"Sending {count} message(s) to '{queue}'...");
Console.WriteLine();

int sent = 0;

for (int i = 1; i <= count; i++)
{
    string body = $"External tenant message {i} sent at {DateTime.UtcNow:O} via {transport}";
    var message = new ServiceBusMessage(body);

    await sender.SendMessageAsync(message);
    sent++;

    Console.WriteLine($"  [{i}/{count}] Sent: {body}");
}

Console.WriteLine();
Console.WriteLine($"Done. {sent}/{count} message(s) sent successfully.");

return 0;

static TokenCredential CreateCredential(string tenantId, string clientId, string? clientSecret)
{
    var credentialOptions = new DefaultAzureCredentialOptions
    {
        TenantId = tenantId,
        ManagedIdentityClientId = clientId

    };
    if (!string.IsNullOrWhiteSpace(clientSecret))
    {
        // credentialOptions.AdditionalTenantIds.Add(tenantId);
        return new ClientSecretCredential(tenantId, clientId, clientSecret);
    }
    credentialOptions.AdditionallyAllowedTenants.Add(tenantId);

    return new DefaultAzureCredential(credentialOptions);
}

static void ConfigureWorkloadIdentityEnvironment(string tenantId, string clientId, string? federatedTokenFile)
{
    Environment.SetEnvironmentVariable("AZURE_TENANT_ID", tenantId);
    Environment.SetEnvironmentVariable("AZURE_CLIENT_ID", clientId);

    if (!string.IsNullOrWhiteSpace(federatedTokenFile))
    {
        Environment.SetEnvironmentVariable("AZURE_FEDERATED_TOKEN_FILE", federatedTokenFile);
    }
}

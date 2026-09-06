// ---------------------------------------------------------------------------
// ExternalConsumer - receives messages from Azure Service Bus via an
//                    Application Gateway using external-tenant workload
//                    federation.
// ---------------------------------------------------------------------------

using System.Net;
using Azure.Core;
using Azure.Identity;
using Azure.Messaging.ServiceBus;

string? gateway = null;
string? ns = null;
string queue = "demo-queue";
string transport = "amqp";
string? tenantId = Environment.GetEnvironmentVariable("AZURE_TENANT_ID");
string? clientId = Environment.GetEnvironmentVariable("AZURE_CLIENT_ID");
string? federatedTokenFile = Environment.GetEnvironmentVariable("AZURE_FEDERATED_TOKEN_FILE");

for (int i = 0; i < args.Length; i++)
{
    switch (args[i])
    {
        case "--gateway" when i + 1 < args.Length:
            gateway = args[++i];
            break;
        case "--namespace" when i + 1 < args.Length:
            ns = args[++i];
            break;
        case "--queue" when i + 1 < args.Length:
            queue = args[++i];
            break;
        case "--transport" when i + 1 < args.Length:
            transport = args[++i].ToLowerInvariant();
            break;
        case "--tenant-id" when i + 1 < args.Length:
            tenantId = args[++i];
            break;
        case "--client-id" when i + 1 < args.Length:
            clientId = args[++i];
            break;
        case "--federated-token-file" when i + 1 < args.Length:
            federatedTokenFile = args[++i];
            break;
    }
}

if (string.IsNullOrWhiteSpace(gateway) || string.IsNullOrWhiteSpace(ns))
{
    Console.Error.WriteLine("Usage: ExternalConsumer --gateway <ip-or-fqdn> --namespace <sb-namespace-fqdn> [--queue <name>] [--transport amqp|websocket] --tenant-id <external-tenant-id> --client-id <app-client-id> [--federated-token-file <path>]");
    return 1;
}

if (transport is not ("amqp" or "websocket"))
{
    Console.Error.WriteLine($"Invalid transport '{transport}'. Must be 'amqp' or 'websocket'.");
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

Console.WriteLine("=== External Tenant Service Bus Consumer ===");
Console.WriteLine($"  Gateway              : {gateway}");
Console.WriteLine($"  Namespace            : {ns}");
Console.WriteLine($"  Queue                : {queue}");
Console.WriteLine($"  Transport            : {transport}");
Console.WriteLine($"  Tenant ID            : {tenantId}");
Console.WriteLine($"  Client ID            : {clientId}");
Console.WriteLine($"  Federated token file : {(string.IsNullOrWhiteSpace(federatedTokenFile) ? "<not set>" : federatedTokenFile)}");
Console.WriteLine();

#pragma warning disable CA5359, SYSLIB0014
ServicePointManager.ServerCertificateValidationCallback = (_, _, _, _) => true;
#pragma warning restore CA5359, SYSLIB0014

var options = new ServiceBusClientOptions();

if (transport == "amqp")
{
    options.TransportType = ServiceBusTransportType.AmqpTcp;
    options.CustomEndpointAddress = new Uri($"amqps://{gateway}:5671");
}
else
{
    options.TransportType = ServiceBusTransportType.AmqpWebSockets;
    options.CustomEndpointAddress = new Uri($"https://{gateway}");
}

TokenCredential credential = CreateCredential(tenantId, clientId);
await using var client = new ServiceBusClient(ns, credential, options);

var processorOptions = new ServiceBusProcessorOptions
{
    MaxConcurrentCalls = 1,
    AutoCompleteMessages = false
};

await using var processor = client.CreateProcessor(queue, processorOptions);
using var cts = new CancellationTokenSource();

Console.CancelKeyPress += (_, e) =>
{
    e.Cancel = true;
    cts.Cancel();
};

processor.ProcessMessageAsync += async eventArgs =>
{
    string body = eventArgs.Message.Body.ToString();
    Console.WriteLine($"[Received] SequenceNumber={eventArgs.Message.SequenceNumber}  Body={body}");

    await eventArgs.CompleteMessageAsync(eventArgs.Message, eventArgs.CancellationToken);
};

processor.ProcessErrorAsync += eventArgs =>
{
    Console.Error.WriteLine($"[Error] Source={eventArgs.ErrorSource}  Exception={eventArgs.Exception.Message}");
    return Task.CompletedTask;
};

await processor.StartProcessingAsync(cts.Token);
Console.WriteLine("Listening for messages. Press Ctrl+C to stop.");

try
{
    await Task.Delay(Timeout.Infinite, cts.Token);
}
catch (OperationCanceledException)
{
}

Console.WriteLine();
Console.WriteLine("Shutting down...");
await processor.StopProcessingAsync();
Console.WriteLine("Goodbye.");

return 0;

static TokenCredential CreateCredential(string tenantId, string clientId)
{
    var credentialOptions = new DefaultAzureCredentialOptions
    {
        TenantId = tenantId,
        ManagedIdentityClientId = clientId
    };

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

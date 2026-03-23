// ---------------------------------------------------------------------------
// Producer – sends messages to Azure Service Bus via an Application Gateway
// ---------------------------------------------------------------------------

using System.Net;
using Azure.Identity;
using Azure.Messaging.ServiceBus;

// ── CLI argument parsing ───────────────────────────────────────────────────

string? gateway = null;
string? ns = null;
string queue = "demo-queue";
string transport = "amqp";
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
    }
}

if (string.IsNullOrEmpty(gateway) || string.IsNullOrEmpty(ns))
{
    Console.Error.WriteLine("Usage: Producer --gateway <ip-or-fqdn> --namespace <sb-namespace-fqdn> [--queue <name>] [--transport amqp|websocket] [--count <n>]");
    return 1;
}

if (transport is not ("amqp" or "websocket"))
{
    Console.Error.WriteLine("Error: --transport must be 'amqp' or 'websocket'.");
    return 1;
}

// ── Print configuration summary ────────────────────────────────────────────

Console.WriteLine("=== Service Bus Producer ===");
Console.WriteLine($"  Gateway   : {gateway}");
Console.WriteLine($"  Namespace : {ns}");
Console.WriteLine($"  Queue     : {queue}");
Console.WriteLine($"  Transport : {transport}");
Console.WriteLine($"  Count     : {count}");
Console.WriteLine();

// ── Ignore self-signed certificate errors (demo only) ─────────────────────
// The Application Gateway uses a self-signed TLS certificate. Bypass
// certificate validation so the SDK does not reject the connection.
// Do NOT do this in production — use a trusted CA certificate instead.
#pragma warning disable CA5359, SYSLIB0014
// ServicePointManager.ServerCertificateValidationCallback = (_, _, _, _) => true;
#pragma warning restore CA5359, SYSLIB0014

// ── Build ServiceBusClient options ─────────────────────────────────────────

var options = new ServiceBusClientOptions();
// options.CertificateValidationCallback = (_, _, _, _) => true; // For Azure.Messaging.ServiceBus v7.11.0+ which added its own TLS validation callback
if (transport == "websocket")
{
    // Route AMQP-over-WebSockets through the Application Gateway (HTTPS/443)
    options.TransportType = ServiceBusTransportType.AmqpWebSockets;
    options.CustomEndpointAddress = new Uri($"https://{gateway}");
    // options.CertificateValidationCallback = (_, _, _, _) => {
    //     Console.WriteLine("Bypassing TLS certificate validation for demo purposes. Do NOT do this in production.");
    //     return true;
    //  };
    // For Azure.Messaging.ServiceBus v7.11.0+ which added its own TLS validation callback
    // options.WebSocketOptions = new ServiceBusWebSocketOptions
    // {
    //     ConnectAsync = async (uri, cancellationToken) =>
    //     {
    //         var ws = new System.Net.WebSockets.ClientWebSocket();
    //         ws.Options.RemoteCertificateValidationCallback = (_, _, _, _) => true;
    //         await ws.ConnectAsync(uri, cancellationToken);
    //         return ws;
    //     }
    // };
    //     var handler = new SocketsHttpHandler
    // {
    //     SslOptions = new System.Net.Security.SslClientAuthenticationOptions
    //     {
    //         RemoteCertificateValidationCallback = (_, _, _, _) => true
    //     }
    // };
    // options.WebProxy = null; // ensure no proxy interferes
    
    // // Inject the custom handler via the connection's underlying HTTP pipeline
    // Environment.SetEnvironmentVariable("DOTNET_SYSTEM_NET_HTTP_SOCKETSHTTPHANDLER_HTTP2SUPPORT", "true");
}
else
{
    // Route native AMQP through the Application Gateway (AMQPS/5671)
    options.TransportType = ServiceBusTransportType.AmqpTcp;
    options.CustomEndpointAddress = new Uri($"amqps://{gateway}:5671");
}

// ── Create client, sender, and send messages ───────────────────────────────

await using var client = new ServiceBusClient(ns, new DefaultAzureCredential(), options);
await using var sender = client.CreateSender(queue);

Console.WriteLine($"Sending {count} message(s) to '{queue}'...");
Console.WriteLine();

int sent = 0;

for (int i = 1; i <= count; i++)
{
    string body = $"Message {i} sent at {DateTime.UtcNow:O} via {transport}";
    var message = new ServiceBusMessage(body);

    await sender.SendMessageAsync(message);
    sent++;

    Console.WriteLine($"  [{i}/{count}] Sent: {body}");
}

Console.WriteLine();
Console.WriteLine($"Done. {sent}/{count} message(s) sent successfully.");

return 0;

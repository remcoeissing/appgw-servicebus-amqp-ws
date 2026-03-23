using System.Net;
using Azure.Identity;
using Azure.Messaging.ServiceBus;

// ---------------------------------------------------------------------------
// Consumer – receives messages from Azure Service Bus, optionally via an
//            Application Gateway (Layer-4 or WebSocket reverse-proxy).
// ---------------------------------------------------------------------------

// ── Parse CLI arguments ────────────────────────────────────────────────────
string? gateway = null;
string? ns = null;
string queue = "demo-queue";
string transport = "amqp";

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
    }
}

if (string.IsNullOrEmpty(gateway) || string.IsNullOrEmpty(ns))
{
    Console.Error.WriteLine("Usage: Consumer --gateway <ip-or-fqdn> --namespace <sb-namespace-fqdn> [--queue <name>] [--transport amqp|websocket]");
    return 1;
}

if (transport is not ("amqp" or "websocket"))
{
    Console.Error.WriteLine($"Invalid transport '{transport}'. Must be 'amqp' or 'websocket'.");
    return 1;
}

// ── Print configuration summary ────────────────────────────────────────────
Console.WriteLine("== Consumer Configuration ==");
Console.WriteLine($"  Gateway:   {gateway}");
Console.WriteLine($"  Namespace: {ns}");
Console.WriteLine($"  Queue:     {queue}");
Console.WriteLine($"  Transport: {transport}");
Console.WriteLine();

// ── Ignore self-signed certificate errors (demo only) ─────────────────────
// See Producer for detailed comments.
#pragma warning disable CA5359, SYSLIB0014
ServicePointManager.ServerCertificateValidationCallback = (_, _, _, _) => true;
#pragma warning restore CA5359, SYSLIB0014

var options = new ServiceBusClientOptions();

if (transport == "amqp")
{
    // AMQP-TCP via Application Gateway (Layer-4 / port 5671)
    options.TransportType = ServiceBusTransportType.AmqpTcp;
    options.CustomEndpointAddress = new Uri($"amqps://{gateway}:5671");
}
else
{
    // AMQP-over-WebSockets via Application Gateway (Layer-7 / HTTPS)
    options.TransportType = ServiceBusTransportType.AmqpWebSockets;
    options.CustomEndpointAddress = new Uri($"https://{gateway}");
}

// ── Create client & processor ──────────────────────────────────────────────
await using var client = new ServiceBusClient(ns, new DefaultAzureCredential(), options);

var processorOptions = new ServiceBusProcessorOptions
{
    MaxConcurrentCalls = 1,
    AutoCompleteMessages = false
};

await using var processor = client.CreateProcessor(queue, processorOptions);

// ── Set up cancellation on Ctrl+C ──────────────────────────────────────────
using var cts = new CancellationTokenSource();

Console.CancelKeyPress += (_, e) =>
{
    e.Cancel = true;          // Prevent immediate process termination
    cts.Cancel();
};

// ── Message handler ────────────────────────────────────────────────────────
processor.ProcessMessageAsync += async eventArgs =>
{
    string body = eventArgs.Message.Body.ToString();
    Console.WriteLine($"[Received] SequenceNumber={eventArgs.Message.SequenceNumber}  Body={body}");

    // Complete the message so it is removed from the queue
    await eventArgs.CompleteMessageAsync(eventArgs.Message, eventArgs.CancellationToken);
};

// ── Error handler ──────────────────────────────────────────────────────────
processor.ProcessErrorAsync += eventArgs =>
{
    Console.Error.WriteLine($"[Error] Source={eventArgs.ErrorSource}  Exception={eventArgs.Exception.Message}");
    return Task.CompletedTask;
};

// ── Start processing ───────────────────────────────────────────────────────
await processor.StartProcessingAsync(cts.Token);
Console.WriteLine("Listening for messages. Press Ctrl+C to stop.");

// ── Wait for cancellation signal ───────────────────────────────────────────
try
{
    await Task.Delay(Timeout.Infinite, cts.Token);
}
catch (OperationCanceledException)
{
    // Expected when Ctrl+C is pressed
}

// ── Graceful shutdown ──────────────────────────────────────────────────────
Console.WriteLine();
Console.WriteLine("Shutting down...");
await processor.StopProcessingAsync();
Console.WriteLine("Goodbye.");

return 0;

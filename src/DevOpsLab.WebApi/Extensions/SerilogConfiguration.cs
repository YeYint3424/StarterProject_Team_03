using DevOpsLab.WebApi.Observability;
using Serilog;
using Serilog.Events;
using Serilog.Templates;

namespace DevOpsLab.WebApi.Extensions;

/// <summary>
/// One JSON object per line, with the SAME field names on every line - so a
/// machine can filter, count and join them. Fields that an event does not have
/// are left out, not written as null.
/// </summary>
public static class SerilogConfiguration
{
    private const string JsonLine =
        "{ {timestamp: @t, level: @l, message: @m, exception: @x, " +
        "service: service, version: version, environment: environment, colour: colour, " +
        "correlationId: correlationId, endpoint: endpoint, method: RequestMethod, path: RequestPath, " +
        "statusCode: StatusCode, durationMs: Elapsed, source: SourceContext, ..rest()} }\n";

    public static void ConfigureSerilog(this IHostBuilder host)
    {
        host.UseSerilog((context, services, configuration) => configuration
            .ReadFrom.Configuration(context.Configuration)
            .ReadFrom.Services(services)
            .Enrich.FromLogContext()
            // The same four values on every line, written once, here.
            .Enrich.WithProperty("service", "devopslab-webapi")
            .Enrich.WithProperty("version", ObservabilityExtensions.ApplicationVersion)
            .Enrich.WithProperty("environment", context.HostingEnvironment.EnvironmentName)
            .Enrich.WithProperty("colour", context.Configuration["Deployment:Colour"] ?? "none")
            .MinimumLevel.Information()
            .MinimumLevel.Override("Microsoft.AspNetCore", LogEventLevel.Warning)
            .MinimumLevel.Override("Microsoft.EntityFrameworkCore.Database.Command", LogEventLevel.Warning)
            .WriteTo.Console(new ExpressionTemplate(JsonLine)));
    }
}
